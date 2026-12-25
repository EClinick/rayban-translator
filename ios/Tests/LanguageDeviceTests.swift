import XCTest
@testable import RayBanTranslator

/// The Language check with the real engines, for an iPhone on a cable. Silent: the voice is only
/// rendered. Download the languages in the app first, because a test cannot answer Apple's sheet.
final class LanguageDeviceTests: XCTestCase {
    override func setUp() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Apple Translation does not run in the simulator, so this needs an iPhone.")
        #else
        let isAllowed = await AppModel.requestSpeechPermission()
        XCTAssertTrue(isAllowed, "Allow speech recognition on the iPhone, then run this again.")
        #endif
    }

    func testEnglish() async throws { try await check(.english) }
    func testFrench() async throws { try await check(.french) }
    func testGerman() async throws { try await check(.german) }
    func testIndonesian() async throws { try await check(.indonesian) }
    func testItalian() async throws { try await check(.italian) }
    func testJapanese() async throws { try await check(.japanese) }
    func testKorean() async throws { try await check(.korean) }
    func testChinese() async throws { try await check(.chinese) }
    func testPortuguese() async throws { try await check(.portuguese) }
    func testSpanish() async throws { try await check(.spanish) }
    func testThai() async throws { try await check(.thai) }
    func testVietnamese() async throws { try await check(.vietnamese) }

    private func check(_ language: Language) async throws {
        var lines: [String] = []
        for try await step in LanguageChecker().steps(language) {
            let line = "\(language.name), \(step.kind.rawValue), \(step.engine): \(step.passed ? "pass" : "FAIL") "
                + "in \(step.milliseconds) ms. \(step.text ?? "") \(step.error ?? "") \(step.code ?? "")"
            lines.append(line)
            XCTAssertTrue(step.passed, line)
        }
        print(lines.joined(separator: "\n"))
        let attachment = XCTAttachment(string: lines.joined(separator: "\n"))
        attachment.name = language.name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
