import Foundation

enum Language: String, Codable, CaseIterable, Sendable, Identifiable {
    case thai = "th"
    case english = "en"
    case spanish = "es"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .thai: "Thai"
        case .english: "English"
        case .spanish: "Spanish"
        }
    }

    var locale: Locale {
        switch self {
        case .thai: Locale(identifier: "th-TH")
        case .english: Locale(identifier: "en-US")
        case .spanish: Locale(identifier: "es-MX")
        }
    }

    /// Thai puts spaces between phrases, not words, and rarely uses sentence punctuation.
    var separatesWords: Bool { self != .thai }
}

struct LanguagePair: Hashable, Sendable, Identifiable {
    let first: Language
    let second: Language

    var id: String { "\(first.rawValue)-\(second.rawValue)" }
    var name: String { "\(first.name) \u{2194} \(second.name)" }

    static let all = [
        LanguagePair(first: .thai, second: .english),
        LanguagePair(first: .spanish, second: .english),
    ]
}
