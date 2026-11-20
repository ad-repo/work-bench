import Foundation

/// An embedded terminal tab running the user's login shell.
struct TerminalTab: Identifiable, Equatable {
    /// The fixed label for a shell in a review worktree. It distinguishes the
    /// console pane from the file pane rooted in the same folder.
    static let worktreeConsoleTitle = "Worktree Console"

    let id: UUID
    /// The directory the terminal runs in.
    let workingDirectory: URL
    /// The review work unit the terminal is nested under, if any; terminals
    /// without one appear as top-level tabs.
    let workUnitID: WorkUnit.ID?
    /// An optional sidebar tint the user picked for this tab.
    var colorHex: String?
    /// The tab label: the title the running program reports, or the
    /// directory name until then. A worktree console keeps its role label
    /// instead of taking the shell's directory-based title.
    var title: String
    /// Whether the shell's title reports should be ignored for this tab.
    let usesFixedTitle: Bool

    init(id: UUID = UUID(),
         workingDirectory: URL,
         workUnitID: WorkUnit.ID? = nil,
         colorHex: String? = nil,
         title: String? = nil,
         usesFixedTitle: Bool = false) {
        self.id = id
        self.workingDirectory = workingDirectory
        self.workUnitID = workUnitID
        self.colorHex = colorHex
        self.title = title ?? workingDirectory.lastPathComponent
        self.usesFixedTitle = usesFixedTitle
    }
}
