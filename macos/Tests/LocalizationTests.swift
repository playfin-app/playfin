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
        let format = try NSRegularExpression(pattern: "%(?:([0-9]+)\\$)?[-+ 0#]*[0-9]*(?:\\.[0-9]+)?(lld|llu|ld|lu|lf|[@dufs])")
        // The kind of each value, by its place: "%2$@ %1$lld" and "%lld %@" have the same ones.
        func values(_ original: String) -> [Int: Set<String>] {
            let text = original.replacingOccurrences(of: "%%", with: "")
            var found: [Int: Set<String>] = [:]
            for (order, match) in format.matches(in: text, range: NSRange(text.startIndex..., in: text)).enumerated() {
                let place = Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) } ?? order + 1
                if let kind = Range(match.range(at: 2), in: text) { found[place, default: []].insert(String(text[kind])) }
            }
            return found
        }
        XCTAssertEqual(values("%2$@ à %1$lld %%"), values("%lld %% at %@"))
        XCTAssertNotEqual(values("%1$@ %1$lld"), values("%lld"))
        XCTAssertNotEqual(values("%@"), values("%lf"))
        for (key, value) in french {
            XCTAssertFalse(value.isEmpty, key)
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
