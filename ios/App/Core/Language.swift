import Foundation

/// The raw values are in saved settings and latency logs, so they must not change.
enum Language: String, Codable, CaseIterable, Sendable, Identifiable {
    case english = "en"
    case french = "fr"
    case german = "de"
    case indonesian = "id"
    case italian = "it"
    case japanese = "ja"
    case korean = "ko"
    case chinese = "zh"
    case portuguese = "pt"
    case spanish = "es"
    case thai = "th"
    case vietnamese = "vi"

    enum Spacing: Sendable {
        case words
        /// Thai puts spaces between phrases, not words, and rarely uses sentence punctuation.
        case phrases
        /// Chinese and Japanese use punctuation without any spaces.
        case none
    }

    var id: String { rawValue }

    var name: String {
        switch self {
        case .english: "English"
        case .french: "French"
        case .german: "German"
        case .indonesian: "Indonesian"
        case .italian: "Italian"
        case .japanese: "Japanese"
        case .korean: "Korean"
        case .chinese: "Mandarin Chinese"
        case .portuguese: "Portuguese (Brazil)"
        case .spanish: "Spanish"
        case .thai: "Thai"
        case .vietnamese: "Vietnamese"
        }
    }

    /// The name used in translation prompts, where the variety and script matter.
    var promptName: String {
        switch self {
        case .chinese: "Mandarin Chinese (Simplified)"
        case .portuguese: "Brazilian Portuguese"
        default: name
        }
    }

    var locale: Locale {
        switch self {
        case .english: Locale(identifier: "en-US")
        case .french: Locale(identifier: "fr-FR")
        case .german: Locale(identifier: "de-DE")
        case .indonesian: Locale(identifier: "id-ID")
        case .italian: Locale(identifier: "it-IT")
        case .japanese: Locale(identifier: "ja-JP")
        case .korean: Locale(identifier: "ko-KR")
        case .chinese: Locale(identifier: "zh-CN")
        case .portuguese: Locale(identifier: "pt-BR")
        case .spanish: Locale(identifier: "es-MX")
        case .thai: Locale(identifier: "th-TH")
        case .vietnamese: Locale(identifier: "vi-VN")
        }
    }

    /// Whether a voice from another region will not do: a "zh" voice may speak Cantonese.
    var needsExactRegion: Bool { self == .chinese || self == .portuguese }

    var spacing: Spacing {
        switch self {
        case .thai: .phrases
        case .chinese, .japanese: .none
        default: .words
        }
    }

    var separatesWords: Bool { spacing == .words }
}

/// What is spoken and what it is translated to. Always two different languages.
struct LanguagePair: Hashable, Sendable {
    private(set) var first: Language
    private(set) var second: Language

    static let standard = LanguagePair(first: .thai, second: .english)

    private init(first: Language, second: Language) {
        self.first = first
        self.second = second
    }

    init?(_ first: Language, _ second: Language) {
        guard first != second else { return nil }
        self.init(first: first, second: second)
    }

    init?(id: String) {
        let languages = id.split(separator: "-", omittingEmptySubsequences: false).map { Language(rawValue: String($0)) }
        guard languages.count == 2, let first = languages[0], let second = languages[1] else { return nil }
        self.init(first, second)
    }

    var id: String { "\(first.rawValue)-\(second.rawValue)" }
    var languages: Set<Language> { [first, second] }
    var swapped: LanguagePair { LanguagePair(first: second, second: first) }

    /// Choosing the language of the other side swaps the two.
    func speaking(_ language: Language) -> LanguagePair { LanguagePair(language, second) ?? swapped }
    func hearing(_ language: Language) -> LanguagePair { LanguagePair(first, language) ?? swapped }
}

extension LanguagePair {
    private static let key = "direction"

    /// Earlier versions saved one of two fixed pairs and whether it was reversed. Those values stay
    /// in place, so that an earlier version still finds them.
    init(savedIn defaults: UserDefaults) {
        if let pair = defaults.string(forKey: Self.key).flatMap(LanguagePair.init(id:)) {
            self = pair
        } else {
            let old = defaults.string(forKey: "pair").flatMap(LanguagePair.init(id:)) ?? .standard
            self = defaults.bool(forKey: "reversed") ? old.swapped : old
        }
    }

    func save(in defaults: UserDefaults) { defaults.set(id, forKey: Self.key) }
}
