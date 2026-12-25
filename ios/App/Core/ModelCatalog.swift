import Foundation

/// The models a ChatGPT account may use in apps, and the choice of the fastest one.
/// Same rules as `pick_model` and `lowest_effort` in translator/translate.py.
struct ModelCatalog: Decodable, Sendable {
    struct Model: Decodable, Sendable {
        struct Level: Decodable, Sendable { let effort: String? }

        let slug: String
        var visibility: String?
        var supportedReasoningLevels: [Level]?

        enum CodingKeys: String, CodingKey {
            case slug, visibility
            case supportedReasoningLevels = "supported_reasoning_levels"
        }
    }

    private static let smallTiers = ["luna", "nano", "mini"]
    private static let efforts = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    let models: [Model]

    var listed: [Model] { models.filter { $0.visibility == "list" } }

    /// Newest model of the small, fast tier; otherwise the account's first model.
    var fastest: Model? {
        let small = listed.filter { model in Self.smallTiers.contains { model.slug.contains($0) } }
        return small.max { Self.rank($0.slug).lexicographicallyPrecedes(Self.rank($1.slug)) } ?? listed.first
    }

    static func lowestEffort(of model: Model) -> String? {
        let offered = Set((model.supportedReasoningLevels ?? []).compactMap(\.effort))
        return efforts.first(where: offered.contains)
    }

    /// Major, minor, then whether it is the "-fast" variant.
    private static func rank(_ slug: String) -> [Int] {
        let parts = slug.split(separator: "-")
        let version = parts.count > 1 ? parts[1].split(separator: ".").compactMap { Int($0) } : []
        return [version.first ?? -1, version.dropFirst().first ?? -1, slug.hasSuffix("-fast") ? 1 : 0]
    }
}
