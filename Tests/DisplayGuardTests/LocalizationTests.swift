@testable import DisplayGuardApp
@testable import DisplayGuardCore
import XCTest

final class LanguageResolutionTests: XCTestCase {
    func testExplicitChoiceWins() {
        XCTAssertEqual(AppLanguage.en.resolve(preferredLanguages: ["ja-JP"]), .en)
        XCTAssertEqual(AppLanguage.zhHans.resolve(preferredLanguages: ["en-US"]), .zhHans)
        XCTAssertEqual(AppLanguage.ja.resolve(preferredLanguages: []), .ja)
    }

    func testSystemUsesFirstSupportedPreference() {
        let cases: [([String], ResolvedLanguage)] = [
            (["en-US"], .en),
            (["zh-Hans-CN", "en-US"], .zhHans),
            (["zh-Hant-TW"], .zhHans),
            (["ja-JP", "zh-Hans"], .ja),
            (["fr-FR", "ja-JP", "en"], .ja),
            (["de-DE", "fr-FR"], .en),
            (["de-DE", "zh-Hans", "en"], .zhHans),
            (["EN-GB"], .en),
            ([], .en),
        ]
        for (preferred, expected) in cases {
            XCTAssertEqual(AppLanguage.system.resolve(preferredLanguages: preferred), expected, "\(preferred)")
        }
    }

    func testLanguageRawValues() throws {
        XCTAssertEqual(AppLanguage.allCases.map(\.rawValue), ["system", "en", "zh-Hans", "ja"])
        let config = try DisplayGuardConfig.decode(Data(#"{"language":"zh-Hans","displays":[]}"#.utf8))
        XCTAssertEqual(config.language, .zhHans)
        XCTAssertThrowsError(try DisplayGuardConfig.decode(Data(#"{"language":"fr","displays":[]}"#.utf8)))
    }

    func testOldConfigWithoutNewFieldsStillDecodes() throws {
        // A 0.1 config: no guardEnabled, no language.
        let json = """
        {"retryDelaysSeconds":[1.5,4,8],"displays":[{"uuid":"\(Fixture.directUUID)","width":2560,"height":1440,"hidpi":true,"refreshRate":75,"retrainOnConnect":true}]}
        """
        let config = try DisplayGuardConfig.decode(Data(json.utf8))
        XCTAssertEqual(config.language, .system)
        XCTAssertTrue(config.guardEnabled)
        XCTAssertTrue(config.displays[0].retrainOnConnect)
        let roundTrip = try DisplayGuardConfig.decode(try config.encoded())
        XCTAssertEqual(roundTrip, config)
        XCTAssertTrue(String(decoding: try config.encoded(), as: UTF8.self).contains(#""language" : "system""#))
    }
}

final class L10nTests: XCTestCase {
    func testEveryKeyIsTranslatedInEveryLanguage() {
        for key in L10nKey.allCases {
            let t = L10n.table(key)
            for (language, text) in [("en", t.en), ("zh-Hans", t.zh), ("ja", t.ja)] {
                XCTAssertFalse(text.trimmingCharacters(in: .whitespaces).isEmpty, "\(key) is empty in \(language)")
            }
            let placeholders = [t.en, t.zh, t.ja].map { $0.components(separatedBy: "%d").count }
            XCTAssertEqual(Set(placeholders).count, 1, "\(key) placeholders differ between languages")
        }
    }

    func testEnglishTableHasNoCJK() {
        for key in L10nKey.allCases {
            let english = L10n.table(key).en
            XCTAssertFalse(english.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }, "\(key): \(english)")
        }
    }

    func testRenderingStructuredState() {
        let en = L10n(language: .en)
        let zh = L10n(language: .zhHans)
        let ja = L10n(language: .ja)
        XCTAssertEqual(en.status(.issues(2)), "2 off target")
        XCTAssertEqual(zh.status(.issues(2)), "2 台异常")
        XCTAssertEqual(ja.status(.issues(2)), "2 台に異常")
        XCTAssertEqual(en.status(.allCompliant), "All on target")

        let issue = DeviationIssue.color(current: "8-bit YCbCr 4:4:4 Limited", target: "8-bit RGB Full")
        XCTAssertEqual(en.issue(issue), "Color: 8-bit YCbCr 4:4:4 Limited → 8-bit RGB Full")
        XCTAssertEqual(zh.issue(issue), "色彩：8-bit YCbCr 4:4:4 Limited → 8-bit RGB Full")
        XCTAssertEqual(ja.issue(.resolutionUnreadable), "解像度を取得できません")
        XCTAssertEqual(en.group(.standard), "Standard (1x)")
        XCTAssertEqual(zh.presence(.offline), "离线")
        XCTAssertEqual(L10n.languageNames.map(\.1), ["English", "简体中文", "日本語"])
    }
}
