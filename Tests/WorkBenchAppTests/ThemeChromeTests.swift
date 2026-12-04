import MarkdownViewerKit
import SwiftUI
import Testing
@testable import WorkBench

/// Covers the chrome colors derived from the reading-pane theme: the fallback
/// to stock chrome when no theme is selected, that each chrome color carries
/// the matching theme palette entry at full strength, and that every catalog
/// theme derives resolvable colors.
@Suite("Theme chrome")
@MainActor
struct ThemeChromeTests {

    /// sRGB components of a SwiftUI color, or nil when it cannot be resolved.
    private func components(_ color: Color) -> (red: Double, green: Double, blue: Double, alpha: Double)? {
        guard let nsColor = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        return (Double(nsColor.redComponent), Double(nsColor.greenComponent), Double(nsColor.blueComponent), Double(nsColor.alphaComponent))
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
        let surface = try #require(components(ThemeChrome.surface(nil)))
        #expect(surface.alpha == 0)
        let barSurface = try #require(components(ThemeChrome.barSurface(nil)))
        #expect(barSurface.alpha == 0)
        #expect(ThemeChrome.accent(nil) == nil)
        #expect(ThemeChrome.text(nil) == nil)

        // The stock hairline is the system separator color — translucent by
        // design, like a plain Divider.
        let hairline = try #require(components(ThemeChrome.hairline(nil)))
        let separator = try #require(components(Color(nsColor: .separatorColor)))
        #expect(abs(hairline.alpha - separator.alpha) < 0.005
                && abs(hairline.red - separator.red) < 0.01
                && abs(hairline.green - separator.green) < 0.01
                && abs(hairline.blue - separator.blue) < 0.01)

        // The stock field fill is the system control background, unchanged.
        let fieldFill = try #require(components(ThemeChrome.fieldFill(nil)))
        let control = try #require(components(Color(nsColor: .controlBackgroundColor)))
        #expect(abs(fieldFill.red - control.red) < 0.01
                && abs(fieldFill.green - control.green) < 0.01
                && abs(fieldFill.blue - control.blue) < 0.01)
    }

    @Test("the surface paints chrome with the theme background")
    func surfaceUsesThemeBackground() throws {
        let theme = try #require(ColorThemeCatalog.themes.first)
        try expect(ThemeChrome.surface(theme),
                   fromHex: theme.background,
                   opacity: 1)
    }

    @Test("the bar surface uses the theme surface")
    func barSurfaceUsesThemeSurface() throws {
        let theme = try #require(ColorThemeCatalog.themes.first)
        try expect(ThemeChrome.barSurface(theme),
                   fromHex: theme.surface,
                   opacity: 1)
    }

    @Test("the hairline uses the theme border")
    func hairlineUsesThemeBorder() throws {
        let theme = try #require(ColorThemeCatalog.themes.first)
        try expect(ThemeChrome.hairline(theme),
                   fromHex: theme.border,
                   opacity: 1)
    }

    @Test("the accent uses the theme accent at full strength")
    func accentUsesThemeAccent() throws {
        let theme = try #require(ColorThemeCatalog.themes.first)
        try expect(try #require(ThemeChrome.accent(theme)),
                   fromHex: theme.accent,
                   opacity: 1)
    }

    @Test("chrome text uses the theme foreground")
    func textUsesThemeForeground() throws {
        let theme = try #require(ColorThemeCatalog.themes.first)
        try expect(try #require(ThemeChrome.text(theme)),
                   fromHex: theme.foreground,
                   opacity: 1)
    }

    @Test("field fills use the theme surface")
    func fieldFillUsesThemeSurface() throws {
        let theme = try #require(ColorThemeCatalog.themes.first)
        try expect(ThemeChrome.fieldFill(theme),
                   fromHex: theme.surface,
                   opacity: 1)
    }

    @Test("every catalog theme derives resolvable chrome colors")
    func everyThemeResolves() {
        for theme in ColorThemeCatalog.themes {
            #expect(components(ThemeChrome.surface(theme)) != nil, "surface did not resolve for \(theme.name)")
            #expect(components(ThemeChrome.barSurface(theme)) != nil, "bar surface did not resolve for \(theme.name)")
            #expect(components(ThemeChrome.hairline(theme)) != nil, "hairline did not resolve for \(theme.name)")
            #expect(components(ThemeChrome.accent(theme) ?? Color.clear) != nil, "accent did not resolve for \(theme.name)")
            #expect(components(ThemeChrome.text(theme) ?? Color.clear) != nil, "text did not resolve for \(theme.name)")
            #expect(components(ThemeChrome.fieldFill(theme)) != nil, "field fill did not resolve for \(theme.name)")
        }
    }

    @Test("the menu swatch keeps the theme's color")
    func menuSwatchShowsThemeAccent() throws {
        let theme = try #require(ColorThemeCatalog.themes.first)

        // Menus only show color for non-template images.
        #expect(!ViewOptionsMenu.swatch(theme.accent).isTemplate)

        // The center pixel carries the theme's accent color, read as raw
        // bytes so no color-management round trip is involved.
        let cg = ViewOptionsMenu.swatchImage(theme.accent)
        let data = try #require(cg.dataProvider?.data) as Data
        let offset = 6 * cg.bytesPerRow + 6 * 4
        let pixel = [UInt8](data[offset..<offset + 4])
        let expected = try #require(HexColor.components(theme.accent))
        func channel(_ value: UInt8, _ component: Double) -> Bool {
            abs(Int(value) - Int((component * 255).rounded())) <= 1
        }
        #expect(channel(pixel[0], expected.red)
                && channel(pixel[1], expected.green)
                && channel(pixel[2], expected.blue))
    }
}
