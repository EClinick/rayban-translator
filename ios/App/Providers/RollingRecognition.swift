import Foundation

/// Turns a series of limited server requests into one conversation.
///
/// Apple ends a request after about a minute, and gives final text only once a request has ended.
/// So each pause in speech ends the request, and the next one starts in that silence. Speech without
/// a pause is cut with an overlap that both requests hear, and `OverlapJoin` removes the repetition.
///
/// Apple also ends a request with an error as soon as the app starts another one. So the next one
/// waits for the final text, usually a fraction of a second, and then catches up on the audio.
///
/// It runs on one task and takes its time from the audio, so tests can drive it step by step.
final class RollingRecognition {
    struct Policy: Sendable {
        /// Safely below Apple's one minute.
        var longestRequest = 50.0
        /// From this age a short gap is enough to end a request.
        var acceptsShortGapAfter = 8.0
        var shortGap = 0.2
        /// Text that has not changed for this long is finished, even if noise hides the pause.
        var patience = 1.2
        /// Heard by both requests where there is no silence to cut in.
        var overlap = 1.5
        /// How long to wait for the final text after the audio of a request ended.
        var finalTimeout = 4.0
        /// Apple allows 1000 requests an hour. Above `busyHour`, requests last at least `busyRequest`.
        var busyHour = 700
        var busyRequest = 10.0
        /// How much missed speech is recognized after an outage.
        var replay = 10.0
        /// False reports the first problem instead of trying again.
        var retries = true
        /// False keeps a short recording in one request.
        var rollsAtPauses = true
    }

    private enum Join { case none, afterKept, overHeld }

    private struct Request {
        /// Changes with every attempt, so that late answers to an earlier one are ignored.
        var id = 0
        /// Seconds of audio since the start. `end` is nil while it still listens.
        var start: Double
        var end: Double?
        var join = Join.none
        var connection: (any ServerSpeechRequest)?
        var openedAt = 0.0
        var closedAt = 0.0
        var changedAt: Double?
        var attempts = 0
        var words: [RecognizedWord] = []
        /// Text that later updates of this request no longer repeat.
        var pieces: [RecognizedWord] = []
        var isDone = false
        var endsUtterance = false
        var speechEnd: Double?
    }

    /// The most audio kept for a request that has to wait, in seconds. About 20 MB.
    private static let memory = 300.0

    private let service: any ServerSpeechService
    private let language: Language
    private let policy: Policy
    private let update: @Sendable (Int, ServerSpeechUpdate) -> Void
    private let emit: (RecognitionEvent) -> Void

    private var assembler: UtteranceAssembler
    private var pauses = PauseDetector()
    private var gaps: PauseDetector
    private var requests: [Request] = []
    private var lastID = 0
    private(set) var rolls = 0

    private var audio: [Float] = []
    private var audioStart = 0
    private var rate = 16_000.0
    private var now = -Double.infinity
    private var origin = 0.0
    private var hasEnded = false

    /// The end of the text already sent on, and text waiting to be joined with the next request.
    private var sent: [RecognizedWord] = []
    private var held: [RecognizedWord] = []

    private var isOnline = true
    private var failures = 0
    private var retryAt = -Double.infinity
    private var openings: [Double] = []
    private static let lostSpeech = "Some speech was lost."
    /// Speech waited longer than `memory` during the current problem.
    private var hasLostSpeech = false
    private var status: String? {
        didSet {
            if status == nil { hasLostSpeech = false }
            if status != oldValue { emit(.status(status)) }
        }
    }

    /// `update` receives what the service reports. It has to come back through `handle(_:_:)`.
    init(service: any ServerSpeechService, language: Language, policy: Policy = Policy(),
         update: @escaping @Sendable (Int, ServerSpeechUpdate) -> Void, emit: @escaping (RecognitionEvent) -> Void) {
        self.service = service
        self.language = language
        self.policy = policy
        self.update = update
        self.emit = emit
        assembler = UtteranceAssembler(language: language)
        gaps = PauseDetector(silence: policy.shortGap)
    }

    var isFinished: Bool { hasEnded && requests.isEmpty }

    private var isConnected: Bool { requests.contains { $0.connection != nil } }
    private var position: Double { Double(audioStart + audio.count) / rate }

    // MARK: Input

    func hear(_ chunk: AudioChunk) throws {
        rate = chunk.sampleRate
        audio += chunk.samples
        // Trimmed in blocks, because removing from the front copies the rest.
        let oldest = requests.first { !$0.isDone }?.start ?? position
        let needed = max(position - Self.memory, min(oldest, position - policy.replay))
        let spare = Int(needed * rate) - audioStart
        if spare > Int(10 * rate) {
            audio.removeFirst(spare)
            audioStart += spare
        }
        origin = chunk.endTime - position
        if requests.isEmpty { requests.append(Request(start: 0)) }
        requests.last?.connection?.append(chunk)
        let pause = pauses.add(chunk.samples, sampleRate: rate)
        let gap = gaps.add(chunk.samples, sampleRate: rate)
        try advance(to: chunk.endTime)
        try rollIfNeeded(pause, gap)
    }

    /// Lets waiting requests start and late ones give up.
    func advance(to time: TimeInterval) throws {
        now = max(now, time)
        for index in requests.indices where requests[index].connection == nil && !requests[index].isDone {
            guard requests[index].end != nil else {
                requests[index].start = max(requests[index].start, position - policy.replay)
                continue
            }
            if hasEnded && (!isOnline || status != nil) {
                requests[index].isDone = true
            } else if Int(requests[index].start * rate) < audioStart {
                requests[index].isDone = true
                if !hasLostSpeech { status = (status.map { "\($0) " } ?? "") + Self.lostSpeech }
                hasLostSpeech = true
            }
        }
        while isOnline, now >= retryAt, !isConnected,
              let index = requests.firstIndex(where: { $0.connection == nil && !$0.isDone }) {
            try open(index)
        }
        if let index = requests.firstIndex(where: {
            $0.connection != nil && $0.end != nil && now - $0.closedAt > policy.finalTimeout
        }) {
            try fail(index, .other("The final text did not arrive."))
        }
        // An accepted request in silence brings no text to show that the problem is over.
        if status != nil, let last = requests.last, last.connection != nil, now - last.openedAt > 3 { status = nil }
        commit()
    }

    func handle(_ id: Int, _ update: ServerSpeechUpdate) throws {
        guard let index = requests.firstIndex(where: { $0.id == id && $0.connection != nil && !$0.isDone }) else { return }
        switch update {
        case .failed(let failure): try fail(index, failure)
        case .text(let words, let endsPiece, let isFinal):
            receive(words, endsPiece, at: index)
            if !requests[index].words.isEmpty {
                failures = 0
                status = nil
            }
            if isFinal { complete(index) }
        }
        if !isConnected { try advance(to: now) }
        commit()
        showPartial()
    }

    func setOnline(_ online: Bool) throws {
        guard online != isOnline else { return }
        isOnline = online
        if online {
            failures = 0
            status = nil
            retryAt = now
            if now.isFinite { try advance(to: now) }
            return
        }
        status = statusText(.offline, delay: nil)
        guard policy.retries else { throw ServerSpeechError(failure: .offline, language: language) }
        while let index = requests.firstIndex(where: { $0.connection != nil }) { try fail(index, .offline) }
        commit()
    }

    /// No more audio comes. Text may still follow until `isFinished`.
    func finish() {
        hasEnded = true
        guard let index = requests.indices.last, requests[index].end == nil else { return }
        close(index, endsUtterance: true)
        commit()
    }

    func cancel() {
        for request in requests { request.connection?.cancel() }
        requests = []
    }

    // MARK: Requests

    private func rollIfNeeded(_ pause: PauseDetector.Pause?, _ gap: PauseDetector.Pause?) throws {
        // During an outage everything stays in one request, so that recovery needs only one.
        guard let index = requests.indices.last, isConnected, requests[index].end == nil else { return }
        let request = requests[index]
        let age = position - request.start
        openings.removeAll { now - $0 > 3600 }
        let mayRoll = policy.rollsAtPauses && age >= (openings.count > policy.busyHour ? policy.busyRequest : 0)
        // Silence that follows speech from an earlier request is not a reason to end this one.
        let silence = [pause, age > policy.acceptsShortGapAfter ? gap : nil].compactMap { $0 }
            .first { $0.speechEnd > request.start + 0.05 }
        if mayRoll, let silence {
            close(index, endsUtterance: true, speechEnd: silence.speechEnd)
            requests.append(Request(start: max(silence.speechEnd, position - 0.3)))
        } else if mayRoll, let changed = request.changedAt, now - changed > policy.patience {
            close(index, endsUtterance: true)
            requests.append(Request(start: max(request.start, position - policy.overlap), join: .afterKept))
        } else if age >= policy.longestRequest {
            close(index, endsUtterance: false)
            requests.append(Request(start: position - policy.overlap, join: .overHeld))
        } else {
            return
        }
        rolls += 1
        try advance(to: now)
    }

    private func close(_ index: Int, endsUtterance: Bool, speechEnd: Double? = nil) {
        requests[index].end = position
        requests[index].closedAt = now
        requests[index].endsUtterance = endsUtterance
        requests[index].speechEnd = speechEnd
        requests[index].connection?.finish()
    }

    private func open(_ index: Int) throws {
        lastID += 1
        let id = lastID
        requests[index].id = id
        openings.append(now)
        let connection: any ServerSpeechRequest
        do {
            connection = try service.open(language) { [update] in update(id, $0) }
        } catch {
            return try fail(index, error)
        }
        let first = max(0, Int(requests[index].start * rate) - audioStart)
        let last = min(audio.count, requests[index].end.map { Int($0 * rate) - audioStart } ?? audio.count)
        if first < last {
            connection.append(AudioChunk(samples: Array(audio[first..<last]), sampleRate: rate,
                                         endTime: origin + Double(audioStart + last) / rate))
        }
        requests[index].connection = connection
        requests[index].openedAt = now
        requests[index].changedAt = nil
        requests[index].pieces = []
        if requests[index].end != nil {
            requests[index].closedAt = now
            connection.finish()
        }
    }

    private func receive(_ words: [RecognizedWord], _ endsPiece: Bool, at index: Int) {
        var request = requests[index]
        let words = words.map { word in
            var word = word
            word.start = word.start.map { $0 + request.start }
            word.end = word.end.map { $0 + request.start }
            return word
        }
        let earlier = Self.text(request.pieces)
        // Some iOS versions start over after a pause, others keep repeating everything.
        let repeats = Self.text(words).commonPrefix(with: earlier).count * 2 >= earlier.count
        let all = words.isEmpty ? request.words : repeats ? words : request.pieces + words
        if Self.text(all) != Self.text(request.words) { request.changedAt = now }
        request.words = all
        if endsPiece { request.pieces = all }
        requests[index] = request
    }

    /// The final text is there. If the service ended the request by itself, the next one takes over.
    private func complete(_ index: Int) {
        requests[index].isDone = true
        requests[index].connection = nil
        guard requests[index].end == nil else { return }
        requests[index].end = position
        requests[index].endsUtterance = true
        guard !hasEnded else { return }
        rolls += 1
        // Partial text has no times, and trails the speech by about a second.
        let heard = requests[index].words.last?.end
            ?? position - (now - (requests[index].changedAt ?? now)) - policy.overlap
        let start = max(requests[index].start, position - policy.replay, min(heard, position))
        requests.append(Request(start: start, join: .afterKept))
        // Keeps a service that ends every request at once from being called in a loop.
        retryAt = max(retryAt, requests[index].openedAt + 1)
    }

    private func fail(_ index: Int, _ failure: ServerSpeechFailure) throws {
        let connection = requests[index].connection
        requests[index].connection = nil
        requests[index].id = 0
        connection?.cancel()
        let wasQuick = now - requests[index].openedAt < 1
        if requests[index].end != nil {
            requests[index].attempts += 1
            let hasText = !requests[index].words.isEmpty
            // Partial text lacks the last words, so the whole request is sent once more before it has to do.
            let isLost = requests[index].attempts > (hasText ? 1 : 3) && failure != .offline && failure != .rateLimited
            if failure == .noSpeech || isLost || (hasText && !policy.retries) {
                requests[index].isDone = true
                return
            }
        } else if !requests[index].words.isEmpty {
            complete(index)
        } else if failure == .noSpeech {
            requests[index].start = max(requests[index].start, position - policy.overlap)
        }
        if failure == .noSpeech {
            if wasQuick { retryAt = max(retryAt, now + 1) }
            return
        }
        guard policy.retries, !failure.isPermanent else { throw ServerSpeechError(failure: failure, language: language) }
        // Requests that fail together count once.
        guard now >= retryAt else { return }
        failures += 1
        let (first, most) = failure == .rateLimited ? (15.0, 300.0) : (0.5, 30.0)
        let delay = min(first * pow(2, Double(failures - 1)), most)
        retryAt = now + delay
        // A single dropped request recovers before anyone could read about it.
        if failures > 1 || failure == .rateLimited || failure == .offline { status = statusText(failure, delay: delay) }
    }

    private func statusText(_ failure: ServerSpeechFailure, delay: Double?) -> String {
        let next = if failure == .offline { "It continues when the connection returns." } else {
            "Trying again in \(Int((delay ?? 1).rounded(.up))) s."
        }
        return "\(failure.message(language)) \(next)\(hasLostSpeech ? " \(Self.lostSpeech)" : "")"
    }

    // MARK: Output

    /// Sends finished text on, in the order it was said.
    private func commit() {
        while let request = requests.first, request.isDone {
            var (words, pending) = joined(request)
            if !pending.isEmpty { words = pending + words }
            pending = []
            requests.removeFirst()
            if let next = requests.first, next.join == .overHeld,
               let index = words.firstIndex(where: { ($0.end ?? .infinity) > next.start }) {
                pending = Array(words[index...])
                words.removeSubrange(index...)
            }
            held = pending
            let runs = words.map {
                UtteranceAssembler.Run(text: $0.text, start: $0.start ?? request.start,
                                       end: $0.end ?? request.end ?? position, confidence: $0.confidence)
            }
            for utterance in assembler.append(runs) { send(utterance) }
            sent = words
            if request.endsUtterance, let utterance = assembler.flush(speechEnd: request.speechEnd) { send(utterance) }
        }
    }

    /// The request's text without what the one before it already has, and the held text before it.
    private func joined(_ request: Request) -> (words: [RecognizedWord], held: [RecognizedWord]) {
        let shared = request.start...max(request.start, request.start + policy.overlap)
        switch request.join {
        case .none: return (request.words, held)
        case .afterKept:
            return (OverlapJoin.join(sent, request.words, shared: shared, keepsOld: true,
                                     separatesWords: language.separatesWords).new, held)
        case .overHeld:
            let result = OverlapJoin.join(held, request.words, shared: shared, keepsOld: false,
                                          separatesWords: language.separatesWords)
            return (result.new, result.old)
        }
    }

    private func showPartial() {
        var parts = [assembler.pendingText]
        if let first = requests.first {
            let (words, held) = joined(first)
            parts += [Self.text(held), Self.text(words)]
        }
        parts += requests.dropFirst().map { Self.text($0.words) }
        emit(.transcript(Transcript(
            text: parts.filter { !$0.isEmpty }.joined(separator: language.separatesWords ? " " : ""), isFinal: false)))
    }

    private func send(_ utterance: UtteranceAssembler.Utterance) {
        guard utterance.text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        emit(.transcript(Transcript(
            text: utterance.text, isFinal: true, speechStart: origin + utterance.start,
            speechEnd: origin + utterance.end, confidence: utterance.confidence, rolls: rolls)))
    }

    private static func text(_ words: [RecognizedWord]) -> String { words.map(\.text).joined() }
}
