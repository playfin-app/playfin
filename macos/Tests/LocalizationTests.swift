import XCTest
@testable import Playfin

/// French texts of the interface.
@MainActor
final class LocalizationTests: XCTestCase {
    private func texts(_ language: String) throws -> [String: String] {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language))
        return try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
    }

    /// A number in the place of a text would crash the app.
    func testTheTranslationsKeepTheValuesOfTheTexts() throws {
        let french = try texts("fr")
        XCTAssertGreaterThan(french.count, 600)
        let format = try NSRegularExpression(pattern: "%(?:[0-9]+\\$)?(lld|llu|[@duf])")
        func values(_ text: String) -> [String] {
            format.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
                Range(match.range(at: 1), in: text).map { String(text[$0]) }
            }
        }
        for (key, value) in french {
            XCTAssertFalse(value.isEmpty, key)
            // In the same order: no text gives its values with their numbers.
            XCTAssertEqual(values(key), values(value), key)
        }
    }

    func testTheTestsRunInEnglish() {
        XCTAssertEqual(InterfaceLanguage.current, "en")
        XCTAssertEqual(tr("Next episode"), "Next episode")
        XCTAssertEqual(ServerAddress(url: "x", label: "Home", priority: 1, isLocal: true).shownLabel, "Home")
        XCTAssertEqual(ServerAddress(url: "x", label: "Chez moi", priority: 1, isLocal: true).shownLabel, "Chez moi", "the user's own name")
    }

    func testTheChosenLanguageIsThePreferenceThatMacOSReads() throws {
        let domain = "jn-language-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        XCTAssertEqual(InterfaceLanguage.chosen(in: defaults, domain: domain), .system, "the languages of the Mac are not a choice")
        InterfaceLanguage.french.save(in: defaults)
        XCTAssertEqual(defaults.persistentDomain(forName: domain)?["AppleLanguages"] as? [String], ["fr"])
        XCTAssertEqual(InterfaceLanguage.chosen(in: defaults, domain: domain), .french)
        InterfaceLanguage.system.save(in: defaults)
        XCTAssertEqual(InterfaceLanguage.chosen(in: defaults, domain: domain), .system)
    }
}
