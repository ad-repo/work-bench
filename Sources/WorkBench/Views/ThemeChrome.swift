import MarkdownViewerKit
import SwiftUI

/// App-chrome colors derived from the selected reading-pane theme, so the
/// sidebar, headers, detail panes and chat panel are painted with the theme's
/// coordinated palette instead of the grey system chrome. With no theme
/// selected ("Default (No Color)") every color falls back to the stock
/// system chrome.
enum ThemeChrome {

    /// The chrome's base surface — the theme's background, opaque, so no grey
    /// system color shows through. Clear when no theme is selected.
    static func surface(_ theme: ColorTheme?) -> Color {
        guard let theme else { return .clear }
        return HexColor.color(theme.background)
    }

    /// Bar areas (headers, bottom bars, the chat composer) — the theme's
    /// surface, a step away from the base color. Clear when no theme is
    /// selected.
    static func barSurface(_ theme: ColorTheme?) -> Color {
        guard let theme else { return .clear }
        return HexColor.color(theme.surface)
    }

    /// The theme's border color for divider lines, or the system separator
    /// color when no theme is selected.
    static func hairline(_ theme: ColorTheme?) -> Color {
        guard let theme else { return Color(nsColor: .separatorColor) }
        return HexColor.color(theme.border)
    }

    /// Text-field fills — the theme's surface, or the system control
    /// background so input fields stay stock.
    static func fieldFill(_ theme: ColorTheme?) -> Color {
        theme.map { HexColor.color($0.surface) } ?? Color(nsColor: .controlBackgroundColor)
    }

    /// The theme's accent color for chrome icons, or nil so the caller keeps
    /// its current foreground style.
    static func accent(_ theme: ColorTheme?) -> Color? {
        theme.map { HexColor.color($0.accent) }
    }

    /// The chrome's text color — the theme's foreground, or nil so text keeps
    /// the system label color.
    static func text(_ theme: ColorTheme?) -> Color? {
        theme.map { HexColor.color($0.foreground) }
    }
}

/// Applies the selected theme's text color across a chrome container: labels
/// and the derived secondary/tertiary styles follow the theme palette instead
/// of grey system text. With no theme selected the system text colors stay
/// untouched.
private struct ThemedChromeModifier: ViewModifier {
    @EnvironmentObject private var options: ViewOptions

    func body(content: Content) -> some View {
        if let color = ThemeChrome.text(options.currentTheme) {
            content.foregroundStyle(color)
        } else {
            content
        }
    }
}

extension View {
    /// See `ThemedChromeModifier`.
    func themedChrome() -> some View {
        modifier(ThemedChromeModifier())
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
