import XCTest
@testable import Kernfield___Open_Engineering_Workbench

/// Guards the DE/EN localization: every catalog entry must carry a German
/// translation, and `L()` must resolve against Kernfield's own language
/// setting rather than the macOS language.
final class LocalizationTests: XCTestCase {
    private var catalogURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Kernfield - Open Engineering Workbench/Localizable.xcstrings")
    }

    func testEveryCatalogEntryHasAGermanTranslation() throws {
        let data = try Data(contentsOf: catalogURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["sourceLanguage"] as? String, "en")
        let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])
        XCTAssertGreaterThan(strings.count, 1_000)
        var untranslated: [String] = []
        for (key, entry) in strings {
            if (entry["shouldTranslate"] as? Bool) == false { continue }
            let localizations = entry["localizations"] as? [String: Any]
            let german = localizations?["de"] as? [String: Any]
            let unit = german?["stringUnit"] as? [String: Any]
            if unit?["state"] as? String != "translated" || unit?["value"] == nil {
                untranslated.append(key)
            }
        }
        XCTAssertTrue(untranslated.isEmpty, "Missing German translations: \(untranslated.sorted().prefix(20))")
    }

    func testLResolvesTheSelectedLanguage() {
        XCTAssertEqual(L("Stable", language: .english), "Stable")
        XCTAssertEqual(L("Stable", language: .german), "Stabil")
        XCTAssertEqual(L("\(3) loads", language: .english), "3 loads")
        XCTAssertEqual(L("\(3) loads", language: .german), "3 Lasten")
    }

    func testLiteralWithoutArgumentsIsNotFormatted() {
        // A plain literal containing "%" must come back unchanged, so that
        // String(format: L("…%.1f…"), value) keeps working.
        XCTAssertEqual(L("%.2f MPa", language: .english), "%.2f MPa")
        XCTAssertEqual(String(format: L("%.2f MPa", language: .german), 1.5), "1.50 MPa")
    }
}
