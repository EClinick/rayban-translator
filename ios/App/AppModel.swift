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

    let route = AudioRoute()
    let models = SpeechModels()
    let log = LatencyLog()
    let captions: CaptionController
    #if DEBUG
    let simulatedGlasses: SimulatedGlasses
    #endif
    let sessions = SessionStore()

    private(set) var state = State.stopped {
        didSet { if !isRestarting { captions.setTranslating(state == .starting || state == .running) } }
    }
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
    /// False translates from the pair's first language to its second.
    var isReversed: Bool { didSet { save(); if isReversed != oldValue { restart() } } }
    var translatorChoice: TranslatorChoice { didSet { save(); if translatorChoice != oldValue { restart() } } }
    var prefersPhoneSpeaker: Bool { didSet { save(); if prefersPhoneSpeaker != oldValue { restart() } } }
    var logsText: Bool { didSet { save() } }

    var source: Language { isReversed ? pair.second : pair.first }
    var target: Language { isReversed ? pair.first : pair.second }
    /// The other person's voice leaves the iPhone while this is true.
    var isRecognizedOnline: Bool { models.mode(for: source) == .server }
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
    /// Keeps the captions open while the conversation starts again with new settings.
    private var isRestarting = false

    init(captions: CaptionController? = nil) {
        self.captions = captions ?? CaptionController(display: CaptionConfiguration().makeDisplay())
        #if DEBUG
        simulatedGlasses = SimulatedGlasses(captions: self.captions)
        #endif
        auth = ChatGPTAuth()
        chatGPT = ChatGPTTranslator(auth: auth)
        pair = LanguagePair.all.first { $0.id == UserDefaults.standard.string(forKey: "pair") } ?? LanguagePair.all[0]
        isReversed = defaults.bool(forKey: "reversed")
        translatorChoice = defaults.string(forKey: "translator").flatMap(TranslatorChoice.init) ?? .chatGPT
        prefersPhoneSpeaker = defaults.bool(forKey: "phoneSpeaker")
        logsText = defaults.bool(forKey: "logText")
        onTranscriptReset = { [weak self] in self?.captions.blank() }
        Task { [weak self, route] in
            for await event in route.interruptions { self?.handle(event) }
        }
    }

    func disconnectFromMetaAI() async {
        #if DEBUG
        // The connection is simulated too, and goes away with the glasses.
        if simulatedGlasses.isOn || simulatedGlasses.isChanging { return await simulatedGlasses.setOn(false) }
        #endif
        await captions.disconnect()
    }

    private func save() {
        defaults.set(pair.id, forKey: "pair")
        defaults.set(isReversed, forKey: "reversed")
        defaults.set(translatorChoice.rawValue, forKey: "translator")
        defaults.set(prefersPhoneSpeaker, forKey: "phoneSpeaker")
        defaults.set(logsText, forKey: "logText")
    }

    func refresh() async {
        account = await auth.account()
        await models.check(pair.first)
        await models.check(pair.second)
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
        sessions.split(pair: pair, isReversed: isReversed)
        live.clear()
        publishLive()
        notifyTranscriptReset()
    }

    private func restart() {
        guard state == .starting || state == .running else { return }
        isRestarting = true
        defer { isRestarting = false }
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
            sessions.begin(pair: pair, isReversed: isReversed)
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
        let translator: any Translator = translatorChoice == .apple ? AppleTranslator()
            : FallbackTranslator(chatGPT, backup: AppleTranslator())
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
            if let line = live.applyHeard(pipelineID: id, text: text) { captions.heard(line.id, text) }
            publishLive()
            sessions.heard(pipelineID: id, text: text, displayID: live.displayID(for: id))
        case .translated(let id, let text):
            live.applyTranslated(pipelineID: id, text: text)
            publishLive()
            sessions.translated(pipelineID: id, text: text)
            // Ignores phrases that Clear removed.
            captions.translated(live.displayID(for: id), text)
        case .speaking(let speaking):
            gate.setPhoneSpeaker(route.outputIsPhoneSpeaker)
            gate.setSpeaking(speaking)
        case .notice(let text):
            notice = text
        case .recognitionStatus(let text):
            recognitionStatus = text
        case .finished(let id, var timing):
            timing.captionShown = captions.takeShownTime(live.displayID(for: id))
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
