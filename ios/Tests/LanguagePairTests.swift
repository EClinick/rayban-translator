import Foundation
import Testing
@testable import RayBanTranslator

struct LanguagePairTests {
    /// Settings of their own, so that the test host's stay as they are.
    private func withDefaults(_ values: [String: Any], _ body: (UserDefaults) throws -> Void) throws {
        let name = "test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for (key, value) in values { defaults.set(value, forKey: key) }
        try body(defaults)
    }

    @Test(arguments: [
        ("th-en", false, Language.thai, Language.english), ("th-en", true, .english, .thai),
        ("es-en", false, .spanish, .english), ("es-en", true, .english, .spanish),
    ])
    func pairsSavedByEarlierVersionsLoad(id: String, reversed: Bool, source: Language, target: Language) throws {
        try withDefaults(["pair": id, "reversed": reversed]) { defaults in
            #expect(LanguagePair(savedIn: defaults) == LanguagePair(source, target))
            // Saving keeps the direction, and an earlier version still finds its own values.
            LanguagePair(savedIn: defaults).save(in: defaults)
            #expect(LanguagePair(savedIn: defaults) == LanguagePair(source, target))
            #expect(defaults.string(forKey: "pair") == id)
            #expect(defaults.bool(forKey: "reversed") == reversed)
        }
    }

    @Test func aNewChoiceWinsOverAnOldOne() throws {
        try withDefaults(["pair": "es-en", "reversed": true]) { defaults in
            LanguagePair(.thai, .japanese)?.save(in: defaults)
            #expect(LanguagePair(savedIn: defaults) == LanguagePair(.thai, .japanese))
        }
    }

    @Test(arguments: ["", "th", "th-xx", "th-th", "th-en-ja", "en--th"])
    func unusableSettingsFallBackToTheStandardPair(id: String) throws {
        #expect(LanguagePair(id: id) == nil)
        try withDefaults(["direction": id, "pair": id]) { #expect(LanguagePair(savedIn: $0) == .standard) }
        try withDefaults([:]) { #expect(LanguagePair(savedIn: $0) == .standard) }
    }

    @Test func everyPairCanBeChosenAndSaved() throws {
        try withDefaults([:]) { defaults in
            for source in Language.allCases {
                for target in Language.allCases where target != source {
                    let pair = LanguagePair.standard.speaking(source).hearing(target)
                    // Standard is Thai to English, so choosing English to speak swaps first.
                    #expect(pair == LanguagePair(source, target))
                    pair.save(in: defaults)
                    #expect(LanguagePair(savedIn: defaults) == pair)
                }
            }
        }
    }

    @Test func choosingTheOtherSidesLanguageSwaps() throws {
        let pair = try #require(LanguagePair(.japanese, .korean))
        #expect(pair.speaking(.korean) == pair.swapped)
        #expect(pair.hearing(.japanese) == pair.swapped)
        #expect(pair.swapped == LanguagePair(.korean, .japanese))
    }
}
