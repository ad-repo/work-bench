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
    /// The name the user gave this tab, if any; the shell's reported title is
    /// shown when it is nil.
    var customTitle: String?
    /// The title the running program reports. It keeps updating while a
    /// custom name is set, so clearing the name shows the current title.
    var reportedTitle: String
    /// Whether the shell's title reports should be ignored for this tab.
    let usesFixedTitle: Bool

    /// The tab label: the user's chosen name, or the reported title. A
    /// worktree console keeps its role label until renamed.
    var title: String { customTitle ?? reportedTitle }

    init(id: UUID = UUID(),
         workingDirectory: URL,
         workUnitID: WorkUnit.ID? = nil,
         colorHex: String? = nil,
         customTitle: String? = nil,
         title: String? = nil,
         usesFixedTitle: Bool = false) {
        self.id = id
        self.workingDirectory = workingDirectory
        self.workUnitID = workUnitID
        self.colorHex = colorHex
        self.customTitle = customTitle
        self.reportedTitle = title ?? workingDirectory.lastPathComponent
        self.usesFixedTitle = usesFixedTitle
    }
}
