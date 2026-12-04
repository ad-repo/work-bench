import Foundation

/// A first-class tab that browses a directory tree, optionally nested under a
/// work unit. The tab keeps the root fixed; navigation state lives in its
/// session so switching tabs preserves the folder the user was viewing.
struct FileBrowserTab: Identifiable, Equatable {

    /// The label for a browser rooted in a review worktree. It distinguishes
    /// the file pane from the terminal pane, which shares the same folder.
    static let worktreeTitle = "Worktree Files"

    let id: UUID
    /// The directory this browser is rooted at. Navigation never leaves it.
    let rootURL: URL
    /// The work unit whose worktree this browser belongs to, if any; files
    /// opened from the tab are nested under the same unit.
    let workUnitID: WorkUnit.ID?
    /// An optional sidebar tint the user picked for this tab.
    var colorHex: String?
    /// The name the user gave this tab, if any; the root folder's name is
    /// shown when it is nil.
    var customTitle: String?
    /// The label derived from the root folder, or the worktree role label.
    let defaultTitle: String

    /// The tab label: the user's chosen name, or the root folder's name.
    var title: String { customTitle ?? defaultTitle }

    init(id: UUID = UUID(),
         rootURL: URL,
         workUnitID: WorkUnit.ID? = nil,
         colorHex: String? = nil,
         customTitle: String? = nil,
         title: String? = nil) {
        let standardized = rootURL.standardizedFileURL
        self.id = id
        self.rootURL = standardized
        self.workUnitID = workUnitID
        self.colorHex = colorHex
        self.customTitle = customTitle
        if let title {
            self.defaultTitle = title
        } else if workUnitID != nil {
            self.defaultTitle = Self.worktreeTitle
        } else {
            self.defaultTitle = standardized.lastPathComponent.isEmpty
                ? "File Browser"
                : standardized.lastPathComponent
        }
    }
}
