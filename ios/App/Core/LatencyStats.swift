import Foundation

struct LatencyStats: Sendable {
    struct Row: Identifiable, Equatable, Sendable {
        let stage: LatencyStage
        let count: Int
        let median: Double
        let p90: Double
        var id: LatencyStage { stage }
    }

    let rows: [Row]
    let utterances: Int
    let failures: Int
    let requests: Int
    let inputTokens: Int
    let outputTokens: Int

    init(_ records: [LatencyRecord]) {
        let good = records.filter { $0.error == nil }
        utterances = good.count
        failures = records.count - good.count
        rows = LatencyStage.allCases.compactMap { stage in
            let values = good.compactMap { $0.stages[stage.rawValue] }
            guard let median = Self.median(values), let p90 = Self.p90(values) else { return nil }
            return Row(stage: stage, count: values.count, median: median, p90: p90)
        }
        let usage = records.compactMap(\.usage)
        requests = usage.count
        inputTokens = usage.reduce(0) { $0 + $1.inputTokens }
        outputTokens = usage.reduce(0) { $0 + $1.outputTokens }
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    /// Nearest rank: the smallest value that at least 90% of the values do not exceed.
    static func p90(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        // Integer arithmetic, because 0.9 * count can land just above a whole number.
        return values.sorted()[(values.count * 9 + 9) / 10 - 1]
    }
}
