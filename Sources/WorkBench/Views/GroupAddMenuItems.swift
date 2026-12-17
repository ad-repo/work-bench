import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Where a "new tab" action puts its result: inside `unit`'s nest when one
/// is given, or at the sidebar's top level when nil. Shared by the sidebar's
/// New menu and a group's Add submenu so both ask for content the same way.
@MainActor
enum NewTabActions {

    /// Opens a terminal in the unit's base folder when it has one, in the
    /// worktree otherwise, in a freshly created workspace for a group
    /// without one, and top-level with no unit. A terminal in a base folder
    /// keeps its directory title rather than the fixed worktree-console title.
    static func addTerminal(store: DocumentStore, workUnits: WorkUnitStore, to unit: WorkUnit?) {
        if let unit, let root = workUnits.ensureWorkspace(for: unit.id) {
            store.openTerminal(in: root,
                               workUnitID: unit.id,
                               usesFixedTitle: root.standardizedFileURL
                                   == unit.worktreeURL.standardizedFileURL)
        } else if let unit {
            store.openTerminal(inGroup: unit)
        } else {
            store.openTerminalTab()
        }
    }

    /// Asks for a page address and opens a browser tab nested under the unit.
    static func addBrowser(store: DocumentStore, to unit: WorkUnit?) {
        let alert = NSAlert()
        alert.messageText = "New Browser Tab"
        alert.informativeText = unit.map { "Enter the page address to open in \($0.title)." }
            ?? "Enter the page address to open."
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "https://example.com"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let input = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = input.contains("://") ? input : "https://" + input
        guard let url = URL(string: candidate),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            showError(title: "Invalid Address",
                      message: "Enter a full http or https address, e.g. https://example.com.")
            return
        }
        store.openBrowserTab(url: url, workUnitID: unit?.id)
    }

    /// Opens a file browser tab directly — the same browser a clone opens —
    /// rooted at the unit's base folder, worktree or fresh workspace, and at
    /// the home folder otherwise, mirroring where new terminals open.
    static func addFileBrowser(store: DocumentStore, workUnits: WorkUnitStore, to unit: WorkUnit?) {
        let rootURL = unit.flatMap { workUnits.ensureWorkspace(for: $0.id) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        store.openFileBrowser(rootURL: rootURL, workUnitID: unit?.id)
    }

    /// Creates a Markdown file: the next free "Untitled" in the unit's base
    /// folder, worktree or fresh workspace, or a named file wherever the
    /// user points a save panel when no folder could be resolved.
    static func addMarkdown(store: DocumentStore, workUnits: WorkUnitStore, to unit: WorkUnit?) {
        if let unit, let rootURL = workUnits.ensureWorkspace(for: unit.id) {
            do {
                try store.openNewMarkdown(in: rootURL, workUnitID: unit.id)
            } catch {
                showError(title: "New Markdown",
                          message: "The file could not be created in \(rootURL.path): "
                            + error.localizedDescription)
            }
            return
        }
        let panel = NSSavePanel()
        panel.title = unit.map { "New Markdown in \($0.title)" } ?? "New Markdown"
        panel.nameFieldStringValue = "Untitled.md"
        panel.allowedContentTypes = [markdownType]
        panel.prompt = "Create"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.openNewMarkdown(at: url, workUnitID: unit?.id)
        } catch {
            showError(title: "New Markdown", message: error.localizedDescription)
        }
    }

    private static func showError(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private static var markdownType: UTType {
        UTType(filenameExtension: "md") ?? .plainText
    }
}

/// The contents of the New menu: every creation action, with new items
/// landing inside `unit`'s nest (the sidebar's top level when nil). Shared
/// by the sidebar's New button and an empty group's context menu so both
/// offer exactly the same actions. The sheet presentations arrive as
/// closures because only the owning view can present them.
struct NewMenuItems: View {
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var workUnits: WorkUnitStore
    /// Where new items land: the group they nest inside, or nil for the
    /// sidebar's top level.
    let unit: WorkUnit?
    let presentNewWork: (NewWorkMode) -> Void
    let presentNewGroup: () -> Void

    var body: some View {
        Button("Clone Repository…") { presentNewWork(.clone) }
        Button("Review Pull Request…") { presentNewWork(.pullRequest) }
        Divider()
        if let unit {
            Button("Files…") {
                store.presentOpenPanel(workUnitID: unit.id,
                                       startingDirectory: workUnits.ensureWorkspace(for: unit.id))
            }
        }
        Button("New Terminal") { NewTabActions.addTerminal(store: store, workUnits: workUnits, to: unit) }
        Button("New Web Browser…") { NewTabActions.addBrowser(store: store, to: unit) }
        Button("New File Browser") { NewTabActions.addFileBrowser(store: store, workUnits: workUnits, to: unit) }
        Button("New Markdown File…") { NewTabActions.addMarkdown(store: store, workUnits: workUnits, to: unit) }
        Divider()
        Button("New Empty Group…") { presentNewGroup() }
    }
}

/// The “Add” submenu used wherever a group can receive new tabs. Keeping the
/// label in one view lets the sidebar context menu and overview share it.
struct GroupAddMenu: View {
    let unit: WorkUnit

    var body: some View {
        Menu {
            GroupAddMenuItems(unit: unit)
        } label: {
            Label("Add to Group", systemImage: "plus")
        }
    }
}

/// The actions that add tabs to a group from the group overview's Add
/// submenu. The sidebar's New menu and context menu share the same actions
/// through `NewMenuItems`.
struct GroupAddMenuItems: View {
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var workUnits: WorkUnitStore
    let unit: WorkUnit

    var body: some View {
        Button("Files…") {
            store.presentOpenPanel(workUnitID: unit.id,
                                   startingDirectory: workUnits.ensureWorkspace(for: unit.id))
        }
        Button("New Markdown…") { NewTabActions.addMarkdown(store: store, workUnits: workUnits, to: unit) }
        Button("Browser Tab…") { NewTabActions.addBrowser(store: store, to: unit) }
        Button("Terminal") { NewTabActions.addTerminal(store: store, workUnits: workUnits, to: unit) }
        Button("File Browser") { NewTabActions.addFileBrowser(store: store, workUnits: workUnits, to: unit) }
    }
}

/// Asks the user to pick a group's base folder. Shared by the New Empty Group
/// sheet, the sidebar context menu and the group overview so all three ask for
/// a folder the same way. Returns nil when the user cancels.
@MainActor
enum GroupBaseFolderPicker {
    static func choose(startingAt path: String?) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        panel.message = "Choose the folder new tabs in this group should open in."
        if let path {
            panel.directoryURL = URL(fileURLWithPath: path)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.standardizedFileURL.path
    }
}
