import AppKit
import SwiftUI

/// The editable source side of a document tab. It is deliberately plain text:
/// the app owns rendering and saving, while `TextEditor` supplies native
/// selection, undo and keyboard navigation.
struct DocumentSourceEditor: View {
    let document: OpenDocument
    let onEdit: (String) -> Void

    var body: some View {
        TextEditor(text: Binding(
            get: { document.markdown },
            set: onEdit
        ))
        .font(Font(NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)))
        .autocorrectionDisabled()
        .padding(8)
        .accessibilityLabel("Source for \(document.fileName)")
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
