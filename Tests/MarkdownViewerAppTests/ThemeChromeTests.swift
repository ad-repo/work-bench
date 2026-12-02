import MarkdownViewerKit
import SwiftUI
import Testing
@testable import MarkdownViewer

/// Covers the chrome colors derived from the reading-pane theme: the fallback
/// to stock chrome when no theme is selected, that each chrome color carries
/// the matching theme palette entry at the expected strength, and that every
/// catalog theme derives resolvable colors.
@Suite("Theme chrome")
@MainActor
struct ThemeChromeTests {

    /// sRGB components of a SwiftUI color, or nil when it cannot be resolved.
    private func components(_ color: Color) -> (red: Double, green: Double, blue: Double, alpha: Double)? {
        guard let nsColor = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        return (nsColor.redComponent, nsColor.greenComponent, nsColor.blueComponent, nsColor.alphaComponent)
    }

    /// Expects `color` to be `hex` at the given opacity, within rounding
    /// tolerance.
    private func expect(_ color: Color, fromHex hex: String, opacity: Double,
                        fileID: String = #fileID, filePath: String = #filePath,
                        line: Int = #line, column: Int = #column) throws {
        let location = SourceLocation(fileID: fileID, filePath: filePath,
                                      line: line, column: column)
        let actual = try #require(components(color), sourceLocation: location)
        let expected = try #require(HexColor.components(hex), sourceLocation: location)
        #expect(abs(actual.alpha - opacity) < 0.005,
                "alpha \(actual.alpha) ≠ \(opacity)",
                sourceLocation: location)
        #expect(abs(actual.red - expected.red) < 0.01
                && abs(actual.green - expected.green) < 0.01
                && abs(actual.blue - expected.blue) < 0.01,
                "components \(actual) ≠ hex \(hex)",
                sourceLocation: location)
    }

    @Test("no theme leaves the chrome stock")
    func noThemeIsTransparent() throws {
        let wash = try #require(components(ThemeChrome.wash(nil)))
        #expect(wash.alpha == 0)
        let barWash = try #require(components(ThemeChrome.barWash(nil)))
        #expect(barWash.alpha == 0)
        #expect(ThemeChrome.accent(nil) == nil)

        // The stock hairline is the system separator color — translucent by
        // design, like a plain Divider.
        let hairline = try #require(components(ThemeChrome.hairline(nil)))
        let separator = try #require(components(Color(nsColor: .separatorColor)))
        #expect(abs(hairline.alpha - separator.alpha) < 0.005
                && abs(hairline.red - separator.red) < 0.01
                && abs(hairline.green - separator.green) < 0.01
                && abs(hairline.blue - separator.blue) < 0.01)
    }

    @Test("the wash tints chrome with the theme background")
    func washUsesThemeBackground() throws {
        let theme = try #require(ColorThemeCatalog.themes.first)
        try expect(ThemeChrome.wash(theme),
                   fromHex: theme.background,
                   opacity: ThemeChrome.washOpacity)
    }

    @Test("the bar wash uses the theme surface")
    func barWashUsesThemeSurface() throws {
        let theme = try #require(ColorThemeCatalog.themes.first)
        try expect(ThemeChrome.barWash(theme),
                   fromHex: theme.surface,
                   opacity: ThemeChrome.barWashOpacity)
    }

    @Test("the hairline uses the theme border")
    func hairlineUsesThemeBorder() throws {
        let theme = try #require(ColorThemeCatalog.themes.first)
        try expect(ThemeChrome.hairline(theme),
                   fromHex: theme.border,
                   opacity: ThemeChrome.hairlineOpacity)
    }

    @Test("the accent uses the theme accent at full strength")
    func accentUsesThemeAccent() throws {
        let theme = try #require(ColorThemeCatalog.themes.first)
        try expect(try #require(ThemeChrome.accent(theme)),
                   fromHex: theme.accent,
                   opacity: 1)
    }

    @Test("every catalog theme derives resolvable chrome colors")
    func everyThemeResolves() {
        for theme in ColorThemeCatalog.themes {
            #expect(components(ThemeChrome.wash(theme)) != nil, "wash did not resolve for \(theme.name)")
            #expect(components(ThemeChrome.barWash(theme)) != nil, "bar wash did not resolve for \(theme.name)")
            #expect(components(ThemeChrome.hairline(theme)) != nil, "hairline did not resolve for \(theme.name)")
            #expect(components(ThemeChrome.accent(theme) ?? Color.clear) != nil, "accent did not resolve for \(theme.name)")
        }
    }
}
