import Foundation
import Testing
@testable import RayBanTranslator

@Suite(.timeLimit(.minutes(1)))
struct LiveTranscriptTests {
    @Test func clearDropsLatePartialsFromThePhraseOnScreen() {
        var live = LiveTranscript()
        live.applyPartial("สวัสดี")
        live.clear()
        #expect(live.lines.isEmpty)
        #expect(live.partial.isEmpty)

        live.applyPartial("สวัสดีครับ")
        #expect(live.partial.isEmpty, "A leftover partial must not bring the old text back")

        live.applyHeard(pipelineID: 1, text: "สวัสดีครับ ยินดีที่ได้รู้จัก")
        #expect(live.lines.map(\.source) == ["สวัสดีครับ ยินดีที่ได้รู้จัก"])

        live.applyPartial("สถานี")
        #expect(live.partial == "สถานี")
    }

    @Test func clearKeepsALateTranslationFromComingBack() {
        var live = LiveTranscript()
        live.applyHeard(pipelineID: 1, text: "หนึ่ง")
        live.applyTranslated(pipelineID: 1, text: "The first")
        live.clear()
        live.applyTranslated(pipelineID: 1, text: "The first sentence is here.")
        #expect(live.lines.isEmpty)
        #expect(live.partial.isEmpty)

        live.applyHeard(pipelineID: 2, text: "สอง")
        live.applyTranslated(pipelineID: 2, text: "Second.")
        #expect(live.lines.map(\.source) == ["สอง"])
        #expect(live.lines.map(\.translation) == ["Second."])
    }

    @Test func textAfterClearStartsFresh() {
        var live = LiveTranscript()
        live.applyHeard(pipelineID: 1, text: "หนึ่ง")
        live.clear()
        live.applyHeard(pipelineID: 2, text: "สอง")
        #expect(live.lines.map(\.source) == ["สอง"])
        #expect(live.lines[0].id == live.displayID(for: 2))
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SessionStoreTests {
    @Test func newSessionSplitsTheRunWithoutLosingTheFirst() {
        let store = SessionStore()
        store.beginPipeline()
        store.begin(pair: LanguagePair.all[0], isReversed: false, at: Date(timeIntervalSince1970: 100))
        store.heard(pipelineID: 1, text: "หนึ่ง", displayID: 1)
        store.translated(pipelineID: 1, text: "First.")
        store.split(pair: LanguagePair.all[0], isReversed: true, at: Date(timeIntervalSince1970: 200))
        store.heard(pipelineID: 2, text: "Hello", displayID: 2)
        store.translated(pipelineID: 2, text: "สวัสดี")
        store.translated(pipelineID: 1, text: "The first sentence.")

        #expect(store.sessions.count == 2)
        #expect(store.sessions[0].endedAt == Date(timeIntervalSince1970: 200))
        #expect(store.sessions[0].lines.map(\.source) == ["หนึ่ง"])
        #expect(store.sessions[0].lines.map(\.translation) == ["The first sentence."])
        #expect(store.sessions[1].isOpen)
        #expect(store.sessions[1].isReversed)
        #expect(store.sessions[1].lines.map(\.source) == ["Hello"])
        #expect(store.sessions[1].languagePairLabel == "English → Thai")
    }

    @Test func sessionKeepsStartTimeLanguagePairAndTranscript() {
        let store = SessionStore()
        let started = Date(timeIntervalSince1970: 1_700_000_000)
        store.beginPipeline()
        store.begin(pair: LanguagePair.all[1], isReversed: false, at: started)
        store.heard(pipelineID: 1, text: "Hola", displayID: 1)
        store.translated(pipelineID: 1, text: "Hello")
        store.endCurrent(at: started.addingTimeInterval(30))

        let session = store.sessions[0]
        #expect(session.startedAt == started)
        #expect(session.endedAt == started.addingTimeInterval(30))
        #expect(session.pair == LanguagePair.all[1])
        #expect(session.languagePairLabel == "Spanish → English")
        #expect(session.lines.map(\.source) == ["Hola"])
        #expect(session.shareText.contains("Hola"))
        #expect(session.shareText.contains("Hello"))
        #expect(session.shareText.contains("Spanish → English"))
    }

    @Test func resumeAfterAPairOrDirectionChangeStartsANewSession() {
        let store = SessionStore()
        store.beginPipeline()
        store.begin(pair: LanguagePair.all[0], isReversed: false, at: Date(timeIntervalSince1970: 100))
        store.heard(pipelineID: 1, text: "หนึ่ง", displayID: 1)
        store.translated(pipelineID: 1, text: "First.")

        // An interruption leaves the session open. Resume starts another pipeline.
        store.beginPipeline()
        store.begin(pair: LanguagePair.all[0], isReversed: false, at: Date(timeIntervalSince1970: 150))
        #expect(store.sessions.count == 1)
        #expect(store.current?.id == store.sessions[0].id)

        store.beginPipeline()
        store.begin(pair: LanguagePair.all[1], isReversed: false, at: Date(timeIntervalSince1970: 200))
        store.heard(pipelineID: 1, text: "Hola", displayID: 2)
        store.translated(pipelineID: 1, text: "Hello")

        #expect(store.sessions.count == 2)
        #expect(store.sessions[0].endedAt == Date(timeIntervalSince1970: 200))
        #expect(store.sessions[0].pair == LanguagePair.all[0])
        #expect(store.sessions[0].lines.map(\.source) == ["หนึ่ง"])
        #expect(store.sessions[1].isOpen)
        #expect(store.sessions[1].pair == LanguagePair.all[1])
        #expect(store.sessions[1].isReversed == false)
        #expect(store.sessions[1].languagePairLabel == "Spanish → English")
        #expect(store.sessions[1].lines.map(\.source) == ["Hola"])
        #expect(store.sessions[1].shareText.contains("Spanish → English"))
        #expect(!store.sessions[1].shareText.contains("Thai"))

        store.beginPipeline()
        store.begin(pair: LanguagePair.all[1], isReversed: true, at: Date(timeIntervalSince1970: 300))
        store.heard(pipelineID: 1, text: "Hello", displayID: 3)

        #expect(store.sessions.count == 3)
        #expect(store.sessions[1].endedAt == Date(timeIntervalSince1970: 300))
        #expect(store.sessions[1].lines.map(\.source) == ["Hola"])
        #expect(store.sessions[2].isOpen)
        #expect(store.sessions[2].isReversed)
        #expect(store.sessions[2].languagePairLabel == "English → Spanish")
        #expect(store.sessions[2].lines.map(\.source) == ["Hello"])
        #expect(store.sessions[2].shareText.contains("English → Spanish"))
    }

    @Test func aFreshStoreHasNoSessions() {
        let first = SessionStore()
        first.begin(pair: LanguagePair.all[0], isReversed: false)
        first.heard(pipelineID: 1, text: "kept only here", displayID: 1)
        #expect(!first.sessions.isEmpty)

        let second = SessionStore()
        #expect(second.sessions.isEmpty)
        #expect(second.current == nil)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SessionModelTests {
    @Test func clearDuringAnActiveStreamDoesNotResurrectOldPartials() async throws {
        let model = AppModel()
        var resets = 0
        model.onTranscriptReset = { resets += 1 }
        Demo.$isOn.withValue(true) { model.start() }
        try await waitUntil { !model.partial.isEmpty || !model.lines.isEmpty }
        let stalePartial = model.partial
        let clearedSources = Set(model.lines.map(\.source))
        model.clearTranscript()
        #expect(model.lines.isEmpty)
        #expect(model.partial.isEmpty)
        #expect(resets == 1)
        #expect(model.state == .running || model.state == .starting)

        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(40))
            for line in model.lines {
                #expect(!clearedSources.contains(line.source), "Cleared line came back: \(line.source)")
            }
            if model.lines.isEmpty, !stalePartial.isEmpty, !model.partial.isEmpty {
                #expect(!model.partial.hasPrefix(stalePartial) && !stalePartial.hasPrefix(model.partial),
                        "Stale partial \(stalePartial) came back as \(model.partial)")
            }
        }
        #expect(model.state == .running)
        model.stop()
        await model.conversation?.value
    }

    @Test func newSessionSplitsWhileTheMicrophoneKeepsRunning() async throws {
        let model = AppModel()
        var resets = 0
        model.onTranscriptReset = { resets += 1 }
        Demo.$isOn.withValue(true) { model.start() }
        try await waitUntil { model.sessions.current != nil && !model.lines.isEmpty }
        let firstID = try #require(model.sessions.current?.id)
        let firstCount = model.sessions.current?.lines.count ?? 0
        #expect(firstCount >= 1)

        model.startNewSession()
        #expect(resets == 1)
        #expect(model.state == .running)
        #expect(model.lines.isEmpty)
        #expect(model.sessions.sessions.count == 2)
        #expect(model.sessions.sessions[0].id == firstID)
        #expect(model.sessions.sessions[0].endedAt != nil)
        #expect(model.sessions.current?.id != firstID)
        #expect(model.sessions.current?.lines.isEmpty == true)

        try await waitUntil { !(model.sessions.current?.lines.isEmpty ?? true) }
        #expect(model.sessions.sessions[0].lines.count == firstCount)
        #expect(!(model.sessions.current?.lines.isEmpty ?? true))
        model.stop()
        await model.conversation?.value
        #expect(model.sessions.sessions.count == 2)
        #expect(model.sessions.sessions.allSatisfy { $0.endedAt != nil })
    }

    @Test func startToStopRecordsMetadataAndAFreshModelIsEmpty() async throws {
        let keysBefore = Set(UserDefaults.standard.dictionaryRepresentation().keys)
        let model = AppModel()
        let before = Date()
        Demo.$isOn.withValue(true) { model.start() }
        try await waitUntil { model.sessions.current != nil && !model.lines.isEmpty }
        let session = try #require(model.sessions.current)
        #expect(session.startedAt >= before.addingTimeInterval(-1))
        #expect(session.pair == model.pair)
        #expect(session.isReversed == model.isReversed)
        #expect(session.languagePairLabel == "\(model.source.name) → \(model.target.name)")
        #expect(!session.lines.isEmpty)
        model.stop()
        await model.conversation?.value

        #expect(model.sessions.sessions.count == 1)
        #expect(model.sessions.sessions[0].endedAt != nil)
        #expect(!model.sessions.sessions[0].lines.isEmpty)

        let keysAfter = Set(UserDefaults.standard.dictionaryRepresentation().keys)
        #expect(keysAfter.subtracting(keysBefore).allSatisfy { !$0.localizedCaseInsensitiveContains("session") })

        let fresh = AppModel()
        #expect(fresh.sessions.sessions.isEmpty)
        #expect(fresh.lines.isEmpty)
        #expect(fresh.partial.isEmpty)
    }
}

@MainActor
private func waitUntil(_ condition: @escaping () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(12)
    while !condition() {
        if ContinuousClock.now > deadline {
            Issue.record("Timed out waiting for the conversation")
            return
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}
