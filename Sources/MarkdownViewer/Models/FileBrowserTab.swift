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
    /// The tab label: the root folder's name.
    var title: String

    init(id: UUID = UUID(),
         rootURL: URL,
         workUnitID: WorkUnit.ID? = nil,
         colorHex: String? = nil,
         title: String? = nil) {
        let standardized = rootURL.standardizedFileURL
        self.id = id
        self.rootURL = standardized
        self.workUnitID = workUnitID
        self.colorHex = colorHex
        if let title {
            self.title = title
        } else if workUnitID != nil {
            self.title = Self.worktreeTitle
        } else {
            self.title = standardized.lastPathComponent.isEmpty
                ? "File Browser"
                : standardized.lastPathComponent
        }
    }
}
