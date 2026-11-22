import Foundation

/// Which side of a document tab is visible: rendered text or editable source.
enum DocumentEditorMode: String, Codable {
    case preview
    case source
}

/// A save error the app can show without throwing out of a SwiftUI command.
struct DocumentSaveFailure: Identifiable, Equatable {
    let id: UUID
    let fileName: String
    let message: String

    init(id: UUID = UUID(), fileName: String, message: String) {
        self.id = id
        self.fileName = fileName
        self.message = message
    }
}

/// A single open text file, its rendered HTML and its unsaved working copy.
struct OpenDocument: Identifiable, Equatable {
    let id: UUID
    let url: URL
    /// The group the document is nested under, if any; documents without one
    /// appear as top-level tabs. Changing it moves the open tab between
    /// groups without reopening the file.
    var workUnitID: WorkUnit.ID?
    /// An optional sidebar tint the user picked for this tab.
    var colorHex: String?
    /// The name the user gave this tab, if any; the file-derived name is
    /// shown when it is nil. Renaming the tab never touches the file.
    var customTitle: String?
    /// The editable working copy, including unsaved changes.
    var markdown: String
    /// The last text written to disk, used to derive the dirty state.
    var savedMarkdown: String
    var html: String
    var lastModified: Date?
    /// Incremented on every (re)render so the view can force a reload.
    var revision: Int
    /// Which half of the document tab the user is looking at.
    var editorMode: DocumentEditorMode

    init(id: UUID = UUID(), url: URL, markdown: String, html: String,
         savedMarkdown: String? = nil, lastModified: Date? = nil,
         revision: Int = 0, workUnitID: WorkUnit.ID? = nil,
         colorHex: String? = nil, customTitle: String? = nil,
         editorMode: DocumentEditorMode = .preview) {
        self.id = id
        self.url = url
        self.workUnitID = workUnitID
        self.colorHex = colorHex
        self.customTitle = customTitle
        self.markdown = markdown
        self.savedMarkdown = savedMarkdown ?? markdown
        self.html = html
        self.lastModified = lastModified
        self.revision = revision
        self.editorMode = editorMode
    }

    /// Whether the working copy differs from the file on disk.
    var isDirty: Bool { markdown != savedMarkdown }

    /// The tab label: the user's chosen name, or the file name without its
    /// extension.
    var title: String {
        customTitle ?? url.deletingPathExtension().lastPathComponent
    }

    /// The file name including extension.
    var fileName: String {
        url.lastPathComponent
    }

    /// Markdown gets a rendered preview; every other opened file is plain
    /// text and previews as preformatted text.
    var isMarkdown: Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }
}
