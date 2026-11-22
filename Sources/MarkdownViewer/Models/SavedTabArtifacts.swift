import Foundation

/// A terminal tab in a saved view or session snapshot. Its shell is not
/// preserved; restoring opens a fresh shell in the same directory, nested
/// under the same work unit.
struct SavedTerminal: Codable, Equatable {
    let id: UUID
    var directory: String
    var workUnitID: String?
    var colorHex: String?
    var title: String?
    /// The user's chosen tab name; when set it wins over `title` after
    /// restore, while `title` keeps the last shell-reported name as a
    /// fallback. Optional so older snapshots still decode.
    var customTitle: String?
    /// Optional so snapshots saved before role labels existed still decode;
    /// work-unit terminals are treated as fixed consoles on restore.
    var usesFixedTitle: Bool?

    init(id: UUID,
         directory: String,
         workUnitID: String? = nil,
         colorHex: String? = nil,
         title: String? = nil,
         customTitle: String? = nil,
         usesFixedTitle: Bool? = nil) {
        self.id = id
        self.directory = directory
        self.workUnitID = workUnitID
        self.colorHex = colorHex
        self.title = title
        self.customTitle = customTitle
        self.usesFixedTitle = usesFixedTitle
    }
}

/// A web-browser tab in a saved view or session snapshot. `currentURL` keeps
/// where the page was when saved; `url` remains the page the tab opened with
/// so older snapshots with only that address still restore.
struct SavedWebBrowser: Codable, Equatable {
    let id: UUID
    var url: String
    var currentURL: String?
    var workUnitID: String?
    var colorHex: String?
    var title: String?
    /// The user's chosen tab name, winning over the reported `title`.
    var customTitle: String?

    init(id: UUID,
         url: String,
         currentURL: String? = nil,
         workUnitID: String? = nil,
         colorHex: String? = nil,
         title: String? = nil,
         customTitle: String? = nil) {
        self.id = id
        self.url = url
        self.currentURL = currentURL
        self.workUnitID = workUnitID
        self.colorHex = colorHex
        self.title = title
        self.customTitle = customTitle
    }
}

/// A file-browser tab in a saved view or session snapshot. The current folder
/// is optional so the tab can be restored at its root when the snapshot was
/// taken before folder state was recorded.
struct SavedFileBrowser: Codable, Equatable {
    let id: UUID
    var root: String
    var currentDirectory: String?
    var workUnitID: String?
    var colorHex: String?
    /// The user's chosen tab name; nil restores the folder-derived label.
    var customTitle: String?

    init(id: UUID,
         root: String,
         currentDirectory: String? = nil,
         workUnitID: String? = nil,
         colorHex: String? = nil,
         customTitle: String? = nil) {
        self.id = id
        self.root = root
        self.currentDirectory = currentDirectory
        self.workUnitID = workUnitID
        self.colorHex = colorHex
        self.customTitle = customTitle
    }
}

/// All pane tabs in a snapshot, stored as one value in session defaults so
/// the whole pane set is written atomically alongside the document paths.
struct SavedPaneSnapshot: Codable, Equatable {
    var terminals: [SavedTerminal]
    var webBrowsers: [SavedWebBrowser]
    var fileBrowsers: [SavedFileBrowser]
    var selection: SavedSelection

    init(terminals: [SavedTerminal] = [],
         webBrowsers: [SavedWebBrowser] = [],
         fileBrowsers: [SavedFileBrowser] = [],
         selection: SavedSelection = SavedSelection()) {
        self.terminals = terminals
        self.webBrowsers = webBrowsers
        self.fileBrowsers = fileBrowsers
        self.selection = selection
    }
}

/// Which tab was showing when a snapshot was taken. Pane ids take precedence
/// over the document path on restore because a selected pane hides the
/// document from the detail column, but the path remains as a fallback when
/// that pane is gone.
struct SavedSelection: Codable, Equatable {
    var documentPath: String?
    var terminalID: UUID?
    var webBrowserID: UUID?
    var fileBrowserID: UUID?
    /// The work unit whose nested Discuss conversation was showing. Optional
    /// so snapshots saved before group chats existed still decode.
    var chatWorkUnitID: String?

    init(documentPath: String? = nil,
         terminalID: UUID? = nil,
         webBrowserID: UUID? = nil,
         fileBrowserID: UUID? = nil,
         chatWorkUnitID: String? = nil) {
        self.documentPath = documentPath
        self.terminalID = terminalID
        self.webBrowserID = webBrowserID
        self.fileBrowserID = fileBrowserID
        self.chatWorkUnitID = chatWorkUnitID
    }
}
