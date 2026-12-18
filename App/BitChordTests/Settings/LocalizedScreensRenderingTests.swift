import BitChordCore
import SwiftUI
import XCTest

@testable import BitChord

/// Localization audit: the screens in the audit's scope must read from the generated `L10n`
/// catalog rather than shipping English literals. These render a couple of them under the German
/// override and look for the translated text in what was drawn.
@MainActor
final class LocalizedScreensRenderingTests: XCTestCase {
    private var savedOverride: String?

    @MainActor
    override func setUp() async throws {
        savedOverride = LanguageBundle.override
    }

    @MainActor
    override func tearDown() async throws {
        LanguageBundle.override = savedOverride
    }

    /// Every string UIKit actually put on screen — navigation titles, field placeholders and
    /// accessibility labels. (Bare SwiftUI `Text` is drawn into a display list, not a `UILabel`,
    /// so the navigation title is the reliable probe for which language a screen rendered in.)
    private func renderedText(in view: UIView) -> [String] {
        var found: [String] = []
        func walk(_ element: UIView) {
            if let label = element as? UILabel, let text = label.text, !text.isEmpty { found.append(text) }
            if let field = element as? UITextField {
                if let text = field.text, !text.isEmpty { found.append(text) }
                if let placeholder = field.placeholder, !placeholder.isEmpty { found.append(placeholder) }
            }
            if let label = element.accessibilityLabel, !label.isEmpty { found.append(label) }
            element.subviews.forEach(walk)
        }
        walk(view)
        return found
    }

    /// Settings is built entirely from `L10n` rows; under German its title comes out translated.
    func testSettingsScreenRendersGerman() async {
        LanguageBundle.override = "de"
        // The audit's expectation: the catalog really does translate these.
        XCTAssertEqual(tr(.settings), "Einstellungen")
        XCTAssertNotEqual(tr(.settings), "Settings")
        XCTAssertEqual(tr(.crossfade), "Überblendung")

        let settings = makeSettingsTestSettings()
        let app = makeSettingsTestApp(settings: settings)
        let controller = await host(SettingsScreen(), model: app)

        let text = renderedText(in: controller.view)
        XCTAssertTrue(text.contains("Einstellungen"), text.description)
    }

    /// The crossfade row's value reads through `seconds_short`, so under Japanese it comes out as
    /// "12秒" (German and English both say "12 s", which could not tell a translated row from an
    /// English one).
    func testTheCrossfadeValueIsTranslated() async {
        LanguageBundle.override = "ja"
        XCTAssertEqual(tr(.secondsShort(12)), "12秒")
        await enableAccessibilityTree()

        let settings = makeSettingsTestSettings()
        settings.crossfadeSeconds = 12
        let app = makeSettingsTestApp(settings: settings)
        let controller = settingsHostAndLayOut(
            NavigationStack { SettingsCategoryScreen(category: .audioAndAutomix) }.settingsTestEnvironment(app),
            size: CGSize(width: 393, height: 1_800))
        addTeardownBlock { @MainActor in controller.view.window?.isHidden = true }

        let values = await settledRenderedValues(controller, until: "12秒")
        XCTAssertTrue(values.contains("12秒"), values.description)
    }

    func testSettingsHubAndCategoryScreenRenderVietnamese() async {
        LanguageBundle.override = "vi"
        XCTAssertEqual(tr(.settings), "Cài đặt")
        XCTAssertEqual(SettingsCategoryID.audioAndAutomix.title, "Âm thanh & Automix")

        let settings = makeSettingsTestSettings()
        let app = makeSettingsTestApp(settings: settings)
        let hub = await host(SettingsScreen(), model: app)
        let hubText = renderedText(in: hub.view)
        XCTAssertTrue(hubText.contains("Cài đặt"), hubText.description)

        let category = await host(SettingsCategoryScreen(category: .audioAndAutomix), model: app)
        let categoryText = renderedText(in: category.view)
        XCTAssertTrue(categoryText.contains("Âm thanh & Automix"), categoryText.description)
    }

    /// The Equalizer screen renders under the override with its catalog title, not the English one.
    /// French, because German spells it "Equalizer" too and so could not tell the two apart.
    func testEqualizerScreenRendersUnderFrench() async {
        LanguageBundle.override = "fr"
        XCTAssertEqual(tr(.equalizer), "Égaliseur")
        let settings = makeSettingsTestSettings()
        let app = makeSettingsTestApp(settings: settings)
        let controller = await host(EqualizerScreen(), model: app)

        let text = renderedText(in: controller.view)
        XCTAssertTrue(text.contains("Égaliseur"), text.description)
    }

    /// The Library screen's title comes from the same catalog.
    func testLibraryScreenRendersGerman() async {
        LanguageBundle.override = "de"
        XCTAssertEqual(tr(.library), "Bibliothek")

        let (app, _, _) = makeCollectionsTestModel(self)
        let controller = await host(LibraryScreen(), model: app)

        let text = renderedText(in: controller.view)
        XCTAssertTrue(text.contains("Bibliothek"), text.description)
    }
}
