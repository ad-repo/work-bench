import MarkdownViewerKit
import SwiftUI

/// Toolbar menu for the reading-column width, body text size and color theme.
struct ViewOptionsMenu: View {
    @EnvironmentObject private var options: ViewOptions

    var body: some View {
        Menu {
            Picker("Content Width", selection: $options.contentWidth) {
                ForEach(MarkdownContentWidth.allCases) { width in
                    Text(width.title).tag(width)
                }
            }
            Divider()
            Button("Increase Text Size") { options.increaseFontSize() }
                .disabled(!options.canIncreaseFontSize)
            Button("Decrease Text Size") { options.decreaseFontSize() }
                .disabled(!options.canDecreaseFontSize)
            Button("Actual Text Size (\(Int(options.fontSize)) pt)") { options.resetFontSize() }
            Divider()
            Picker("Color Theme", selection: $options.themeIndex) {
                Text("Default (No Color)").tag(Int?.none)
                ForEach(Array(ColorThemeCatalog.themes.enumerated()), id: \.element.id) { index, theme in
                    Label {
                        Text(theme.name)
                    } icon: {
                        Image(nsImage: Self.swatch(theme.accent))
                    }
                    .tag(index as Int?)
                }
            }
        } label: {
            Image(systemName: "textformat.size")
        }
        .help("View options")
    }

    /// A small round swatch in a theme color. Menu items draw template icons
    /// without color, so the swatch is a real image that keeps its color in
    /// the menu; a hairline ring keeps pale swatches visible.
    static func swatch(_ hex: String) -> NSImage {
        NSImage(cgImage: swatchImage(hex), size: NSSize(width: 12, height: 12))
    }

    /// The swatch's pixels, drawn in an explicit sRGB context so the color
    /// involves no color-management round trip.
    static func swatchImage(_ hex: String) -> CGImage {
        let fill = HexColor.components(hex) ?? (red: 0, green: 0.5, blue: 1)
        let side = 12.0
        let context = CGContext(data: nil, width: Int(side), height: Int(side),
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: CGFloat(fill.red), green: CGFloat(fill.green),
                                      blue: CGFloat(fill.blue), alpha: 1))
        context.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
        context.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.25))
        context.setLineWidth(1)
        context.strokeEllipse(in: CGRect(x: 0.5, y: 0.5, width: side - 1, height: side - 1))
        return context.makeImage()!
    }
}
