import Foundation

/// A named color theme for the rendered Markdown document. Each theme carries a
/// fixed palette so the reading pane has a distinct, self-contained look that is
/// independent of the system appearance.
public struct ColorTheme: Identifiable, Hashable, Sendable {
    /// Stable identifier, also used for persistence.
    public let id: String
    public let name: String
    public let background: String
    public let foreground: String
    public let mutedForeground: String
    /// Code blocks, table headers and striped rows.
    public let surface: String
    public let border: String
    /// Links and the theme's accent swatch (used by the theme button).
    public let accent: String

    public init(id: String,
                name: String,
                background: String,
                foreground: String,
                mutedForeground: String,
                surface: String,
                border: String,
                accent: String) {
        self.id = id
        self.name = name
        self.background = background
        self.foreground = foreground
        self.mutedForeground = mutedForeground
        self.surface = surface
        self.border = border
        self.accent = accent
    }

    /// Whether the background reads as dark. Drives the `color-scheme` hint so
    /// native controls (checkboxes, scrollbars) match the theme.
    public var isDark: Bool {
        guard let rgb = Self.components(background) else { return false }
        let luminance = 0.299 * rgb.red + 0.587 * rgb.green + 0.114 * rgb.blue
        return luminance < 0.5
    }

    /// The `:root` custom-property declarations for this theme.
    public var cssDeclarations: String {
        """
        color-scheme: \(isDark ? "dark" : "light");
        --fg: \(foreground);
        --fg-muted: \(mutedForeground);
        --bg: \(background);
        --border: \(border);
        --code-bg: \(surface);
        --quote-bar: \(border);
        --link: \(accent);
        --table-stripe: \(surface);
        """
    }

    private static func components(_ hex: String) -> (red: Double, green: Double, blue: Double)? {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let rgb = UInt32(value, radix: 16) else { return nil }
        return (
            Double((rgb >> 16) & 0xFF) / 255,
            Double((rgb >> 8) & 0xFF) / 255,
            Double(rgb & 0xFF) / 255
        )
    }
}

/// The built-in catalog of color themes the app cycles through.
public enum ColorThemeCatalog {

    /// Every theme, in cycle order. Muted, low-saturation palettes that stay
    /// readable all day: soft light tints first, two gentle dark themes for
    /// night work at the end.
    public static let themes: [ColorTheme] = [
        // MARK: Soft light
        ColorTheme(id: "sand", name: "Sand",
                   background: "#faf6ef", foreground: "#3d3730", mutedForeground: "#8a8074",
                   surface: "#f0e9dd", border: "#ddd2bf", accent: "#b08542"),
        ColorTheme(id: "sage", name: "Sage",
                   background: "#f4f6f2", foreground: "#333a33", mutedForeground: "#7d877d",
                   surface: "#e8ede5", border: "#d0d9cd", accent: "#6f8f6a"),
        ColorTheme(id: "mist", name: "Mist",
                   background: "#f3f5f7", foreground: "#2f3640", mutedForeground: "#76818d",
                   surface: "#e7ebef", border: "#ccd4db", accent: "#5b7d9a"),
        ColorTheme(id: "rosewater", name: "Rosewater",
                   background: "#faf4f3", foreground: "#3f3436", mutedForeground: "#8f7d81",
                   surface: "#f1e6e4", border: "#ddccc9", accent: "#b0737c"),
        ColorTheme(id: "lilac", name: "Lilac",
                   background: "#f6f5f8", foreground: "#37343f", mutedForeground: "#827d8f",
                   surface: "#ebe8f0", border: "#d5d0de", accent: "#7d6f9c"),
        ColorTheme(id: "clay", name: "Clay",
                   background: "#faf5f0", foreground: "#3f3833", mutedForeground: "#8d8078",
                   surface: "#f1e8e0", border: "#ded0c4", accent: "#b4714e"),
        ColorTheme(id: "sea-glass", name: "Sea Glass",
                   background: "#f2f6f5", foreground: "#2f3c3a", mutedForeground: "#758884",
                   surface: "#e5edea", border: "#c9d8d3", accent: "#55908a"),
        ColorTheme(id: "oat", name: "Oat",
                   background: "#fbf9f5", foreground: "#3a372f", mutedForeground: "#827d72",
                   surface: "#f1ede3", border: "#ded8c9", accent: "#8f7f55"),

        // MARK: Soft dark
        ColorTheme(id: "dusk", name: "Dusk",
                   background: "#23262e", foreground: "#d9dde5", mutedForeground: "#8c93a1",
                   surface: "#2b2f39", border: "#3f4451", accent: "#7f9ec4"),
        ColorTheme(id: "espresso", name: "Espresso",
                   background: "#262019", foreground: "#e8e0d5", mutedForeground: "#9c8f7d",
                   surface: "#2f2820", border: "#453b2f", accent: "#c29a6b")
    ]

    /// The theme at `index`, wrapping around the catalog.
    public static func theme(at index: Int) -> ColorTheme {
        themes[((index % themes.count) + themes.count) % themes.count]
    }

    /// The index that follows `index` in the cycle. `nil` (no theme selected
    /// yet) advances to the very first theme.
    public static func nextIndex(after index: Int?) -> Int {
        ((index ?? -1) + 1) % themes.count
    }

    /// Looks up a theme by its stable identifier.
    public static func theme(id: String) -> ColorTheme? {
        themes.first { $0.id == id }
    }
}
