import AVFAudio
import Observation
import Speech
import SwiftUI

@MainActor
@Observable
final class AppModel {
    enum State: Equatable {
        case stopped
        case starting
        case running
        /// A call, Siri or another app took the microphone.
        case interrupted
    }

    enum TranslatorChoice: String, CaseIterable, Identifiable {
        case chatGPT
        case apple

        var id: String { rawValue }
        var name: String {
            switch self {
            case .chatGPT: "ChatGPT plan"
            case .apple: "Apple Translation (offline)"
            }
        }
    }

    struct Line: Identifiable, Equatable {
        let id: Int
        var source: String
        var translation = ""
    }

    let route: AudioRoute
    let models = SpeechModels()
    let offline = OfflineLanguages()
    let log = LatencyLog()
    let sessions = SessionStore()

    private(set) var state = State.stopped
    private(set) var lines: [Line] = []
    private(set) var partial = ""
    private(set) var notice: String?
    /// Why recognition is waiting. It goes away by itself.
    private(set) var recognitionStatus: String?
    private(set) var lastLatency: Double?
    private(set) var account: String?
    private(set) var isSigningIn = false
    private(set) var modelDescription: String?
    var showsPlanWelcome = false
    /// Captions seam. See `TranscriptReset.swift`. Clear and New session call this.
    var onTranscriptReset: (() -> Void)?

    var pair: LanguagePair { didSet { save(); if pair != oldValue { restart() } } }
    var translatorChoice: TranslatorChoice { didSet { save(); if translatorChoice != oldValue { restart() } } }
    var prefersPhoneSpeaker: Bool { didSet { save(); if prefersPhoneSpeaker != oldValue { restart() } } }
    var logsText: Bool { didSet { save() } }

    var source: Language {
        get { pair.first }
        set { pair = pair.speaking(newValue) }
    }
    var target: Language {
        get { pair.second }
        set { pair = pair.hearing(newValue) }
    }
    /// The other person's voice leaves the iPhone while this is true.
    var isRecognizedOnline: Bool { models.mode(for: source) == .server }
    /// ChatGPT is not chosen or cannot answer, so nothing translates without Apple's languages.
    var needsOfflineLanguages: Bool { translatorChoice == .apple || account == nil }
    var isActive: Bool { state != .stopped }

    private let auth: ChatGPTAuth
    private let chatGPT: ChatGPTTranslator
    private let voice = SystemVoice()
    private let microphone = MicCapture()
    private let gate = EchoGate()
    private let defaults = UserDefaults.standard
    private(set) var conversation: Task<Void, Never>?
    private var signIn: WebSignIn?
    /// Line IDs keep growing across restarts, while each pipeline counts from 1.
    private var live = LiveTranscript()

    init(route: AudioRoute = AudioRoute()) {
        self.route = route
        auth = ChatGPTAuth()
        chatGPT = ChatGPTTranslator(auth: auth)
        pair = LanguagePair(savedIn: .standard)
        translatorChoice = defaults.string(forKey: "translator").flatMap(TranslatorChoice.init) ?? .chatGPT
        prefersPhoneSpeaker = defaults.bool(forKey: "phoneSpeaker")
        logsText = defaults.bool(forKey: "logText")
        Task { [weak self, route] in
            for await event in route.interruptions { self?.handle(event) }
        }
    }

    private func save() {
        pair.save(in: defaults)
        defaults.set(translatorChoice.rawValue, forKey: "translator")
        defaults.set(prefersPhoneSpeaker, forKey: "phoneSpeaker")
        defaults.set(logsText, forKey: "logText")
    }

    func refresh() async {
        account = await auth.account()
        await models.check(pair.first)
        await models.check(pair.second)
        await offline.check(pair)
    }

    func dismissNotice() { notice = nil }

    private func publishLive() {
        lines = live.lines
        partial = live.partial
    }

    // MARK: Conversation

    func start() {
        guard state != .starting, state != .running else { return }
        state = .starting
        notice = nil
        conversation = Task { [weak self] in await self?.converse() }
    }

    func stop() {
        conversation?.cancel()
        conversation = nil
        endAudio()
        route.deactivate()
        sessions.endCurrent()
        state = .stopped
    }

    /// Wipes the on-screen transcript. Listening and translation in flight keep going.
    func clearTranscript() {
        live.clear()
        publishLive()
        notifyTranscriptReset()
    }

    /// Starts a fresh session without stopping the microphone. The previous one stays in the list.
    func startNewSession() {
        guard state == .starting || state == .running else { return }
        sessions.split(pair: pair)
        live.clear()
        publishLive()
        notifyTranscriptReset()
    }

    private func restart() {
        guard state == .starting || state == .running else { return }
        stop()
        start()
    }

    private func endAudio() {
        microphone.stop()
        gate.setSpeaking(false)
        live.clearPartial()
        publishLive()
        recognitionStatus = nil
    }

    private func converse() async {
        do {
            let (pipeline, audio) = try await prepare()
            try Task.checkCancellation()
            state = .running
            live.beginPipeline()
            sessions.beginPipeline()
            sessions.begin(pair: pair)
            var run = pipeline.details
            run["kind"] = "iphone"
            for try await event in pipeline.run(audio: audio, from: source, to: target) {
                try Task.checkCancellation()
                await handle(event, run)
            }
            try Task.checkCancellation()
            throw microphone.failure ?? MicUnavailable(.noInput)
        } catch {
            // Cancelled means stop() or an interruption already set the new state.
            guard !Task.isCancelled else { return }
            stop()
            if let problem = error as? SpeechModelProblem { models.reportMissing(problem) }
            notice = error.localizedDescription
        }
    }

    /// Checks for cancellation after every wait, so that a stopped start never turns audio on.
    private func prepare() async throws -> (any SpeechToSpeech, AsyncStream<AudioChunk>) {
        try Task.checkCancellation()
        #if DEBUG
        if let demo = Demo.pipeline(voice) {
            try route.activate(.phoneMic, preferPhoneSpeaker: prefersPhoneSpeaker)
            return (demo, AsyncStream { _ in })
        }
        #endif
        guard await AVAudioApplication.requestRecordPermission() else {
            throw MicUnavailable(.denied)
        }
        try Task.checkCancellation()
        guard await Self.requestSpeechPermission() else {
            throw SetupError("Speech recognition is off. Turn it on in Settings > Apps > Live Translator.")
        }
        try Task.checkCancellation()
        await models.check(source)
        try Task.checkCancellation()
        guard let recognition = models.mode(for: source) else {
            throw SpeechModelProblem(source, models.status[source] == .unsupported ? .unsupported : .notInstalled)
        }
        let translator: any Translator = translatorChoice == .apple ? appleTranslator()
            : FallbackTranslator(chatGPT, backup: appleTranslator())
        try await translator.prepare(from: source, to: target)
        try Task.checkCancellation()
        modelDescription = await chatGPT.modelDescription
        try Task.checkCancellation()

        try route.activate(.phoneMic, preferPhoneSpeaker: prefersPhoneSpeaker)
        guard route.hasInput else { throw MicUnavailable(.noInput) }
        gate.setPhoneSpeaker(route.outputIsPhoneSpeaker)
        await voice.prepare(target)
        try Task.checkCancellation()
        let pipeline = LocalPipeline(speechToText: recognition.appleRecognizer(), translator: translator, textToSpeech: voice,
                                     outputLatency: { [route] in await route.outputLatency })
        let audio = try microphone.start(gate: gate)
        if Task.isCancelled {
            endAudio()
            route.deactivate()
            throw CancellationError()
        }
        return (pipeline, audio)
    }

    private func appleTranslator() -> AppleTranslator {
        AppleTranslator { [offline] source, target in
            guard let pair = LanguagePair(source, target) else { return }
            Task { @MainActor in
                offline.reportMissing(pair)
                // Forgets the report if iOS lists the pair as missing too, so that a later download counts.
                await offline.check(pair)
            }
        }
    }

    struct SetupError: Error, LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Not isolated, because Speech answers on a background thread.
    nonisolated static func requestSpeechPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    private func handle(_ event: ConversationEvent, _ run: [String: String]) async {
        switch event {
        case .partial(let text):
            live.applyPartial(text)
            publishLive()
        case .heard(let id, let text):
            live.applyHeard(pipelineID: id, text: text)
            publishLive()
            sessions.heard(pipelineID: id, text: text, displayID: live.displayID(for: id))
        case .translated(let id, let text):
            live.applyTranslated(pipelineID: id, text: text)
            publishLive()
            sessions.translated(pipelineID: id, text: text)
        case .speaking(let speaking):
            gate.setPhoneSpeaker(route.outputIsPhoneSpeaker)
            gate.setSpeaking(speaking)
        case .notice(let text):
            notice = text
        case .recognitionStatus(let text):
            recognitionStatus = text
        case .finished(let id, let timing):
            if let latency = timing.milliseconds(.endToEnd) { lastLatency = latency }
            var run = run
            run["output"] = route.outputIsBluetooth ? "bluetooth" : route.outputIsPhoneSpeaker ? "iphone-speaker" : "other"
            let line = live.line(for: id) ?? sessions.line(pipelineID: id)
            let text = logsText ? line.map { ["source": $0.source, "target": $0.translation] } : nil
            do { try await log.append(LatencyRecord(timing, run: run, text: text)) } catch {
                notice = "Could not write the latency log. \(error.localizedDescription)"
            }
        }
    }

    // MARK: Language check

    /// The engines of a conversation, with ChatGPT checked next to Apple rather than instead of it.
    func languageChecker() -> LanguageChecker {
        LanguageChecker(recognize: { [models] audio, language in
            // Online recognition needs it, and this may run before the first conversation asked.
            _ = await Self.requestSpeechPermission()
            try Task.checkCancellation()
            do { return try await MicTest.recognize(audio, language) } catch {
                if let problem = SpeechModelProblem(error, language) { await models.reportMissing(problem) }
                throw error
            }
        }, translators: [appleTranslator()] + (account == nil ? [] : [chatGPT])) { @MainActor [route, voice, prefersPhoneSpeaker] text, language in
            // On the main actor, so that no cancellation fits between this and turning audio on.
            try Task.checkCancellation()
            try route.activate(.phoneMic, preferPhoneSpeaker: prefersPhoneSpeaker)
            for try await _ in voice.speak(text, language: language) {}
            try Task.checkCancellation()
        }
    }

    /// A cancelled check can end after the next conversation has started, which then owns the audio.
    func languageCheckEnded() {
        if !isActive { route.deactivate() }
    }

    // MARK: Interruptions

    private func handle(_ event: AudioRoute.Interruption) {
        switch event {
        case .began, .servicesReset:
            guard state == .running || state == .starting else { return }
            conversation?.cancel()
            endAudio()
            state = .interrupted
            if event == .servicesReset { start() }
        case .ended(let shouldResume):
            // Without shouldResume the Resume button stays on screen.
            if state == .interrupted, shouldResume { start() }
        }
    }

    // MARK: ChatGPT

    func signInWithChatGPT() async {
        guard !isSigningIn else { return }
        isSigningIn = true
        defer { isSigningIn = false }
        let signIn = WebSignIn(auth: auth)
        self.signIn = signIn
        do {
            try await signIn.run()
            account = await auth.account()
            await chatGPT.forgetModel()
            if !defaults.bool(forKey: "sawPlanWelcome") {
                defaults.set(true, forKey: "sawPlanWelcome")
                showsPlanWelcome = true
            }
        } catch is CancellationError {
        } catch {
            notice = error.localizedDescription
        }
        self.signIn = nil
    }

    func signOut(forget: Bool = false) async {
        stop()
        do {
            if try await !auth.signOut(forget: forget) {
                notice = "Signed out here, but OpenAI did not confirm it. You can also disconnect the app in ChatGPT settings."
            }
        } catch {
            notice = error.localizedDescription
        }
        account = await auth.account()
        await chatGPT.forgetModel()
        modelDescription = nil
    }
}
