import Foundation

/// Speech recognition, translation and speech output joined, with every stage timed.
///
/// The stages run at the same time: the next phrase is translated while the previous one is still
/// being spoken, and each clause is spoken as soon as it is complete.
struct LocalPipeline: SpeechToSpeech {
    private enum SpeechJob: Sendable {
        case clause(String)
        case end(id: Int, timing: UtteranceTiming)
    }

    let speechToText: any SpeechToText
    let translator: any Translator
    let textToSpeech: any TextToSpeech
    var outputLatency: @Sendable () async -> TimeInterval = { 0 }

    var details: [String: String] {
        ["backend": "local-pipeline", "stt": speechToText.name, "stt_mode": speechToText.mode.rawValue,
         "translator": translator.name, "tts": textToSpeech.name]
    }

    func run(audio: AsyncStream<AudioChunk>, from source: Language, to target: Language)
        -> AsyncThrowingStream<ConversationEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.converse(audio, source, target) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func converse(_ audio: AsyncStream<AudioChunk>, _ source: Language, _ target: Language,
                          emit: @escaping @Sendable (ConversationEvent) -> Void) async throws {
        let (heard, hear) = AsyncStream<(Transcript, TimeInterval)>.makeStream()
        let (jobs, enqueue) = AsyncStream<SpeechJob>.makeStream()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                defer { hear.finish() }
                for try await event in speechToText.events(from: audio, language: source) {
                    switch event {
                    case .transcript(let transcript) where transcript.isFinal: hear.yield((transcript, uptime()))
                    case .transcript(let transcript): emit(.partial(transcript.text))
                    case .status(let text): emit(.recognitionStatus(text))
                    }
                }
            }
            group.addTask {
                defer { enqueue.finish() }
                var id = 0
                for await (transcript, time) in heard {
                    id += 1
                    emit(.heard(id: id, text: transcript.text))
                    let timing = UtteranceTiming(source: source, target: target, speechStart: transcript.speechStart,
                                                 speechEnd: transcript.speechEnd, sttFinal: time,
                                                 sttRolls: transcript.rolls)
                    await translate(transcript.text, id, timing, enqueue, emit)
                }
            }
            group.addTask { try await speak(jobs, target, emit) }
            try await group.waitForAll()
        }
    }

    private func translate(_ text: String, _ id: Int, _ initial: UtteranceTiming,
                           _ jobs: AsyncStream<SpeechJob>.Continuation,
                           _ emit: @Sendable (ConversationEvent) -> Void) async {
        var timing = initial
        var clauses = TextSegmenter(.spoken(timing.target))
        var translation = ""
        do {
            for try await event in translator.translate(text, from: timing.source, to: timing.target) {
                switch event {
                case .serving(let name, let reason):
                    timing.translator = name
                    if let reason { emit(.notice("Using Apple Translation. \(reason)")) }
                case .usage(let usage):
                    timing.usage = usage
                case .delta(let delta):
                    translation += delta
                    guard !translation.allSatisfy(\.isWhitespace) else { continue }
                    if timing.firstToken == nil { timing.firstToken = uptime() }
                    emit(.translated(id: id, text: translation))
                    for clause in clauses.add(delta) { jobs.yield(.clause(clause.text)) }
                }
            }
            timing.translationDone = uptime()
            if let rest = clauses.flush() { jobs.yield(.clause(rest.text)) }
        } catch {
            // One failed phrase must not end the conversation.
            timing.error = "\(type(of: error))"
            if !Task.isCancelled { emit(.notice(error.localizedDescription)) }
        }
        jobs.yield(.end(id: id, timing: timing))
    }

    private func speak(_ jobs: AsyncStream<SpeechJob>, _ language: Language,
                       _ emit: @Sendable (ConversationEvent) -> Void) async throws {
        var started: TimeInterval?
        var firstAudio: TimeInterval?
        var delay: TimeInterval = 0
        var failure: String?
        for await job in jobs {
            switch job {
            case .clause(let text):
                if started == nil { started = uptime() }
                emit(.speaking(true))
                do {
                    for try await event in textToSpeech.speak(text, language: language) {
                        guard case .started(let time) = event, firstAudio == nil else { continue }
                        firstAudio = time
                        delay = await outputLatency()
                    }
                } catch {
                    failure = "\(type(of: error))"
                    emit(.notice(error.localizedDescription))
                }
                emit(.speaking(false))
                try Task.checkCancellation()
            case .end(let id, var timing):
                timing.ttsStart = started
                timing.ttsFirstAudio = firstAudio
                timing.audioOut = firstAudio.map { $0 + delay }
                timing.error = timing.error ?? failure
                emit(.finished(id: id, timing: timing))
                (started, firstAudio, failure) = (nil, nil, nil)
            }
        }
    }
}
