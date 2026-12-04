import AppKit
import MarkdownViewerKit
import SwiftUI

/// The editable source side of a document tab. It is deliberately plain text:
/// the app owns rendering and saving, while the text view supplies native
/// selection, undo and keyboard navigation.
struct DocumentSourceEditor: View {
    @EnvironmentObject private var options: ViewOptions
    let document: OpenDocument
    let onEdit: (String) -> Void

    var body: some View {
        SourceTextView(text: document.markdown,
                       theme: options.currentTheme,
                       onEdit: onEdit)
            .accessibilityLabel("Source for \(document.fileName)")
    }
}

/// A plain `NSTextView` wrapper. SwiftUI's `TextEditor` resets its text view
/// — and with it the cursor to the end of the text — whenever its binding is
/// rebuilt mid-typing, which made edits before the cursor impossible. This
/// wrapper replaces the text only when it actually differs from what is on
/// screen, so store updates never move the cursor.
private struct SourceTextView: NSViewRepresentable {
    let text: String
    let theme: ColorTheme?
    let onEdit: (String) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView()
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.autoresizingMask = [.width]
        textView.string = text
        textView.delegate = context.coordinator
        applyTheme(to: textView)

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        textView.delegate = context.coordinator
        context.coordinator.onEdit = onEdit
        applyTheme(to: textView)
        guard textView.string != text else { return }
        // An external change (reload, revert): keep the cursor where it was,
        // clamped into the new text.
        let location = min(textView.selectedRanges.first?.rangeValue.location ?? 0,
                           (text as NSString).length)
        textView.string = text
        textView.selectedRange = NSRange(location: location, length: 0)
    }

    /// Paints the text view in the theme's palette — the reading pane's
    /// background, foreground and accent — so the source side matches the
    /// rendered side. No theme leaves the system text colors.
    private func applyTheme(to textView: NSTextView) {
        if let theme {
            textView.backgroundColor = NSColor(HexColor.color(theme.background))
            textView.textColor = NSColor(HexColor.color(theme.foreground))
            textView.insertionPointColor = NSColor(HexColor.color(theme.accent))
            textView.selectedTextAttributes = [
                .backgroundColor: NSColor(HexColor.color(theme.accent)).withAlphaComponent(0.35)
            ]
        } else {
            textView.backgroundColor = .textBackgroundColor
            textView.textColor = .textColor
            textView.insertionPointColor = .labelColor
            textView.selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor]
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onEdit: onEdit)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onEdit: (String) -> Void

        init(onEdit: @escaping (String) -> Void) {
            self.onEdit = onEdit
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            onEdit(textView.string)
        }
    }
}

/// Read-only rendering for non-Markdown files. The source editor is still
/// available from the toggle, so every opened file remains editable.
struct PlainTextPreview: View {
    let text: String
    let fileName: String

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "Empty file" : text)
                .font(Font(NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .textSelection(.enabled)
        }
        .accessibilityLabel("Preview of \(fileName)")
    }
}
