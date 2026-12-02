import MarkdownViewerKit
import SwiftUI

/// App-chrome colors derived from the selected reading-pane theme, so the
/// sidebar, headers and chat panel pick up the document's look. With no theme
/// selected every color falls back to the stock system chrome.
enum ThemeChrome {

    /// Opacity of the wash over large chrome surfaces (sidebar, panels).
    static let washOpacity = 0.08
    /// Opacity of the wash over bar areas (headers, bottom bars, composer).
    static let barWashOpacity = 0.12
    /// Opacity of the themed divider line.
    static let hairlineOpacity = 0.5

    /// A translucent tint of the theme's background for large chrome
    /// surfaces. Clear when no theme is selected, leaving the chrome stock.
    static func wash(_ theme: ColorTheme?) -> Color {
        guard let theme else { return .clear }
        return HexColor.color(theme.background).opacity(washOpacity)
    }

    /// A slightly stronger tint of the theme's surface for bar areas.
    static func barWash(_ theme: ColorTheme?) -> Color {
        guard let theme else { return .clear }
        return HexColor.color(theme.surface).opacity(barWashOpacity)
    }

    /// The theme's border color for divider lines, or the system separator
    /// color when no theme is selected.
    static func hairline(_ theme: ColorTheme?) -> Color {
        guard let theme else { return Color(nsColor: .separatorColor) }
        return HexColor.color(theme.border).opacity(hairlineOpacity)
    }

    /// The theme's accent color for chrome icons, or nil so the caller keeps
    /// its current foreground style.
    static func accent(_ theme: ColorTheme?) -> Color? {
        theme.map { HexColor.color($0.accent) }
    }
}

/// A one-pixel divider in the selected theme's border color, replacing a
/// plain `Divider` so the chrome's lines match the reading pane.
struct ThemedDivider: View {
    @EnvironmentObject private var options: ViewOptions

    var body: some View {
        ThemeChrome.hairline(options.currentTheme)
            .frame(height: 1)
    }
}
