import Foundation
import Testing
@testable import RayBanTranslator

struct LatencyTests {
    private func timing(endToEnd: Double = 1.5) -> UtteranceTiming {
        UtteranceTiming(source: .thai, target: .english, speechStart: 10, speechEnd: 12, sttFinal: 12.4,
                        firstToken: 12.9, translationDone: 13.1, ttsStart: 13, ttsFirstAudio: 13.02,
                        audioOut: 12 + endToEnd, usage: TokenUsage(model: "m", inputTokens: 90, outputTokens: 10),
                        translator: "chatgpt")
    }

    @Test func median() {
        #expect(LatencyStats.median([]) == nil)
        #expect(LatencyStats.median([3, 1, 2]) == 2)
        #expect(LatencyStats.median([4, 1, 3, 2]) == 2.5)
    }

    @Test func p90IsNearestRank() {
        #expect(LatencyStats.p90([]) == nil)
        #expect(LatencyStats.p90([7]) == 7)
        #expect(LatencyStats.p90((1...10).map(Double.init).shuffled()) == 9)
        #expect(LatencyStats.p90((1...11).map(Double.init)) == 10)
        #expect(LatencyStats.p90((1...100).map(Double.init)) == 90)
    }

    @Test func stagesAreMeasuredFromTheRightEvents() {
        let timing = timing()
        #expect(timing.milliseconds(.sttFinal) == 400)
        #expect(timing.milliseconds(.firstToken) == 500)
        #expect(timing.milliseconds(.fullTranslation) == 700)
        #expect(timing.milliseconds(.ttsFirstAudio) == 20)
        #expect(timing.milliseconds(.endToEnd) == 1500)
        #expect(UtteranceTiming(source: .thai, target: .english).milliseconds(.endToEnd) == nil)
    }

    @Test func statsLeaveOutFailuresButCountTheirTokens() {
        var failed = timing(endToEnd: 60)
        failed.error = "TranslationFailure"
        let records = [timing(endToEnd: 1), timing(endToEnd: 2), failed].map { LatencyRecord($0, run: [:]) }
        let stats = LatencyStats(records)
        #expect(stats.utterances == 2)
        #expect(stats.failures == 1)
        #expect(stats.inputTokens == 270)
        #expect(stats.rows.first { $0.stage == .endToEnd }?.median == 1500)
        #expect(stats.rows.first { $0.stage == .endToEnd }?.p90 == 2000)
    }

    @Test func logRoundTripsWithoutTranscriptText() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = LatencyLog(folder: folder)
        try await log.append(LatencyRecord(timing(), run: ["stt": "apple-speech", "translator": "x"]))
        try await log.append(LatencyRecord(timing(), run: [:]))
        let files = await log.files()
        #expect(files.count == 1)
        let records = await log.records(in: files)
        #expect(records.count == 2)
        #expect(records[0].stages["end_to_end"] == 1500)
        #expect(records[0].run["translator"] == "chatgpt")
        let raw = try String(contentsOf: files[0], encoding: .utf8)
        #expect(!raw.contains("\"text\""))
        #expect(raw.contains("\"stages_ms\"") && raw.contains("\"input_tokens\":90"))
    }
}
