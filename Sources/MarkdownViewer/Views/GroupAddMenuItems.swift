import AppKit
import SwiftUI
import UniformTypeIdentifiers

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

/// The actions that add tabs to a group. Empty groups have no worktree, so
/// each action asks where the content should come from and then nests the new
/// tab under the group explicitly.
struct GroupAddMenuItems: View {
    @EnvironmentObject private var store: DocumentStore
    let unit: WorkUnit

    var body: some View {
        Button("Files…") { addFiles() }
        Button("New Markdown…") { addMarkdown() }
        Button("Browser Tab…") { addBrowser() }
        Button("Terminal") { addTerminal() }
        Button("Folder Browser…") { addFolderBrowser() }
    }

    private func addFiles() {
        store.presentOpenPanel(workUnitID: unit.id)
    }

    private func addMarkdown() {
        let panel = NSSavePanel()
        panel.title = "New Markdown in \(unit.title)"
        panel.nameFieldStringValue = "Untitled.md"
        panel.allowedContentTypes = [Self.markdownType]
        panel.prompt = "Create"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.openNewMarkdown(at: url, workUnitID: unit.id)
        } catch {
            showError(title: "New Markdown", message: error.localizedDescription)
        }
    }

    private func addBrowser() {
        let alert = NSAlert()
        alert.messageText = "New Browser Tab"
        alert.informativeText = "Enter the page address to open in \(unit.title)."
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
        store.openBrowserTab(url: url, workUnitID: unit.id)
    }

    private func addTerminal() {
        _ = store.openTerminal(inGroup: unit)
    }

    private func addFolderBrowser() {
        let panel = NSOpenPanel()
        panel.title = "Browse Folder in \(unit.title)"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Browse"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.openFileBrowser(rootURL: url, workUnitID: unit.id)
    }

    private func showError(title: String, message: String) {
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
