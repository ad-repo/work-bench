import AppKit
import SwiftUI

/// The detail column for a selected group: its metadata and actions. Empty
/// groups organize open files; the other kinds also own a git worktree.
struct ReviewOverviewView: View {
    @EnvironmentObject private var workUnits: WorkUnitStore
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var options: ViewOptions
    @EnvironmentObject private var archives: ArchiveStore
    @EnvironmentObject private var chat: ChatStore
    let unit: WorkUnit

    @State private var isDeleteConfirmPresented = false
    @State private var deleteError: String?

    private var isEmptyGroup: Bool { unit.kind == .group }

    var body: some View {
        VStack(spacing: 0) {
            header
            ThemedDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    factRows
                    ThemedDivider()
                    actions
                    if let deleteError {
                        Text(deleteError)
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                }
                .padding(20)
                .frame(maxWidth: 640, alignment: .leading)
            }
        }
        .frame(minWidth: 380, idealWidth: 720, minHeight: 300)
        .themedChrome()
        .background(ThemeChrome.surface(options.currentTheme))
        .confirmationDialog(confirmationTitle,
                            isPresented: $isDeleteConfirmPresented,
                            titleVisibility: .visible) {
            Button(confirmationAction, role: .destructive) { delete() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(confirmationMessage)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: isEmptyGroup ? "rectangle.3.group" : "arrow.triangle.branch")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(unit.title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(ThemeChrome.barSurface(options.currentTheme))
        .background(.bar)
    }

    private var subtitle: String {
        switch unit.kind {
        case .group: return "Empty group"
        case .pullRequest: return "Pull request review"
        case .clone: return "Repository clone"
        }
    }

    /// The New menu's inputs and their results, as read-only rows.
    @ViewBuilder
    private var factRows: some View {
        if isEmptyGroup {
            let count = store.documents(inWorkUnit: unit.id).count
            factRow("Files", value: count == 1 ? "1 open file" : "\(count) open files", action: nil)
            factRow("Worktree", value: "None — drag files onto this group in the sidebar", action: nil)
        } else {
            if canOpenSourceInBrowser {
                factRow(sourceLabel, value: unit.sourceURL.absoluteString,
                        help: "Open \(sourceLabel.lowercased()) in your browser") {
                    openSourceInBrowser()
                }
            } else {
                factRow(sourceLabel, value: unit.sourceURL.absoluteString, action: nil)
            }
            if unit.hasWorktree {
                factRow("Worktree", value: unit.worktreePath,
                        help: "Reveal the worktree in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([unit.worktreeURL])
                }
            }
        }
        if let issue = unit.issueReference, !issue.isEmpty {
            factRow("Linked issue", value: issue, action: nil)
        }
        if let baseFolderPath = unit.baseFolderPath {
            factRow("Base folder", value: baseFolderPath,
                    help: "Reveal the base folder in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: baseFolderPath)])
            }
        }
        if let container = unit.container {
            factRow("Container",
                    value: "Terminals run in \(container.image)",
                    help: "Configure the container") {
                configureContainer()
            }
            factRow("Restrictions",
                    value: restrictionsText(container),
                    help: "Configure the container's network and file access") {
                configureContainer()
            }
        } else {
            factRow("Container",
                    value: "Terminals run on this Mac",
                    help: "Run this unit's terminals in a Podman container") {
                configureContainer()
            }
        }
    }

    /// What the container's independent restrictions allow, in one line. The
    /// app's own browser and file panes are unaffected by any of it.
    private func restrictionsText(_ container: ContainerSpec) -> String {
        let network = container.allowsNetwork ? "Full network" : "No network"
        let mount: String
        switch container.mountMode {
        case "rw": mount = "workspace read-write"
        case "ro": mount = "workspace read-only"
        default: mount = "workspace sealed — the app's panes still show the host folder the container cannot see"
        }
        return "\(network) · \(mount)"
    }

    private func factRow(_ label: String,
                         value: String,
                         help: String? = nil,
                         action: (() -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let action {
                Button(action: action) {
                    Text(value)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.link)
                .help(help ?? value)
            } else {
                Text(value)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if isEmptyGroup {
                    GroupAddMenu(unit: unit)
                        .menuStyle(.borderlessButton)
                    Button {
                        promptForRename()
                    } label: {
                        Label("Rename Group…", systemImage: "pencil")
                    }
                    Menu {
                        GroupLabelMenuItems(unit: unit)
                    } label: {
                        Label("Labels", systemImage: "tag")
                    }
                    .menuStyle(.borderlessButton)
                } else {
                    if canOpenSourceInBrowser {
                        Button {
                            openSourceInBrowser()
                        } label: {
                            Label("Open in Browser", systemImage: "safari")
                        }
                    }
                    if unit.hasWorktree {
                        Button {
                            store.openTerminal(in: unit.worktreeURL, workUnitID: unit.id)
                        } label: {
                            Label("New Terminal in Worktree", systemImage: "terminal")
                        }
                        Button {
                            store.openFileBrowser(rootURL: unit.worktreeURL, workUnitID: unit.id)
                        } label: {
                            Label("Browse Worktree", systemImage: "folder")
                        }
                    }
                    Menu {
                        GroupLabelMenuItems(unit: unit)
                    } label: {
                        Label("Labels", systemImage: "tag")
                    }
                    .menuStyle(.borderlessButton)
                }
                Menu {
                    Button(unit.baseFolderPath == nil ? "Set Base Folder…" : "Change Base Folder…") {
                        promptForBaseFolder()
                    }
                    if unit.baseFolderPath != nil {
                        Divider()
                        Button("Reveal in Finder") {
                            if let url = unit.baseFolderURL {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                        Button("Clear Base Folder") {
                            workUnits.setBaseFolder(nil, for: unit.id)
                        }
                    }
                } label: {
                    Label("Base Folder", systemImage: "folder")
                }
                .menuStyle(.borderlessButton)
            }
            HStack(spacing: 12) {
                if unit.hasWorktree {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([unit.worktreeURL])
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                }
                Button {
                    confirmArchive(unit, archives: archives, workUnits: workUnits,
                                   documents: store, chats: chat)
                } label: {
                    Label("Archive Group…", systemImage: "archivebox")
                }
                .help("Compress this group and everything in it into a restorable archive")
                Spacer()
                Button(role: .destructive) {
                    isDeleteConfirmPresented = true
                } label: {
                    Label(isEmptyGroup ? "Delete Group…" : "Delete…", systemImage: "trash")
                }
            }
        }
    }

    private var sourceLabel: String {
        unit.kind == .pullRequest ? "Pull request" : "Repository"
    }

    private var canOpenSourceInBrowser: Bool {
        guard let scheme = unit.sourceURL.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private var confirmationTitle: String {
        isEmptyGroup ? "Delete this group?" : "Delete this work unit?"
    }

    private var confirmationAction: String {
        isEmptyGroup ? "Delete Group" : "Delete Work Unit and Worktree"
    }

    private var confirmationMessage: String {
        if isEmptyGroup {
            if let base = unit.baseFolderURL, workUnits.isManagedUnitDirectory(base) {
                return "The group and its workspace folder will be removed from disk. Open documents stay open; files inside the workspace are deleted. This cannot be undone."
            }
            return "The group will be removed. Its files stay open at the top level."
        }
        if unit.hasWorktree {
            return "The worktree at \(unit.worktreePath) will be removed from disk, and the documents, terminals and browser tabs nested in it will be closed. This cannot be undone."
        }
        return "The work unit will be removed. Its open files stay on disk."
    }

    /// Asks which OCI image the unit's terminals run in, or returns them to
    /// local shells, plus the container's own restrictions — network access
    /// and what it may do to the mounted workspace. The app's browser and
    /// file panes are never restricted by these. The container itself is
    /// created lazily the first time a terminal opens — nothing starts here.
    private func configureContainer() {
        let alert = NSAlert()
        alert.messageText = "Container for “\(unit.title)”"
        alert.informativeText = "Terminals in this unit run inside a Podman container, with the unit's folder mounted at /workspace. The container is created the first time a terminal opens. The restrictions below govern container processes only — the app's own panes keep full access, so a sealed mount still shows the host folder in the app that the container cannot see. Saving replaces an existing container, discarding anything installed inside it, so the new settings take effect on the next terminal."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Run Terminals Locally")
        alert.addButton(withTitle: "Cancel")

        let imageField = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        imageField.placeholderString = "docker.io/library/ubuntu:24.04"
        imageField.stringValue = unit.container?.image ?? ""
        let shellField = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        shellField.placeholderString = ContainerSpec(image: "").resolvedShell
        shellField.stringValue = unit.container?.shell ?? ""
        let networkCheck = NSButton(checkboxWithTitle: "Allow network access",
                                    target: nil, action: nil)
        networkCheck.state = (unit.container?.allowsNetwork ?? true) ? .on : .off
        let mountPopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26),
                                        pullsDown: false)
        mountPopup.addItems(withTitles: [
            "Workspace: read and write",
            "Workspace: read only",
            "Workspace: sealed (not mounted)"
        ])
        mountPopup.selectItem(at: ["rw", "ro", "none"].firstIndex(of: unit.container?.mountMode ?? "rw") ?? 0)

        let stack = NSStackView(views: [
            Self.labeledField("Image", field: imageField),
            Self.labeledField("Shell in container", field: shellField),
            networkCheck,
            mountPopup
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: 176)
        alert.accessoryView = stack
        alert.window.initialFirstResponder = imageField

        let response = alert.runModal()
        if response == .alertThirdButtonReturn { return }
        if response == .alertSecondButtonReturn {
            workUnits.setContainer(nil, for: unit.id)
            return
        }
        let image = imageField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !image.isEmpty else { return }
        let shell = shellField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // A typed image is the container's new base; the remembered one
        // only survives while the image is untouched, so a restore's
        // handoff tag cannot outlive the user's own configuration.
        let baseImage = image == (unit.container?.image ?? "") ? unit.container?.baseImage : nil
        workUnits.setContainer(ContainerSpec(image: image,
                                             baseImage: baseImage,
                                             shell: shell.isEmpty ? nil : shell,
                                             networkAccess: networkCheck.state == .on,
                                             hostFileAccess: ["rw", "ro", "none"][mountPopup.indexOfSelectedItem]),
                               for: unit.id)
    }

    /// A text field with its caption above it, for the container alert's
    /// accessory view.
    private static func labeledField(_ label: String, field: NSTextField) -> NSView {
        let text = NSTextField(labelWithString: label)
        text.font = .systemFont(ofSize: 11, weight: .regular)
        text.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [text, field])
        stack.orientation = .vertical
        stack.alignment = .leading
        return stack
    }

    private func openSourceInBrowser() {
        // The same in-app tab "New Browser in Worktree" opens, nested under
        // the unit — not a second, external routing for the same source page.
        store.openBrowserTab(url: unit.sourceURL, workUnitID: unit.id)
    }

    /// Asks for a new base folder and records it on the group. Cancelling
    /// leaves the current folder in place.
    private func promptForBaseFolder() {
        if let path = GroupBaseFolderPicker.choose(startingAt: unit.baseFolderPath) {
            workUnits.setBaseFolder(path, for: unit.id)
        }
    }

    private func promptForRename() {
        let alert = NSAlert()
        alert.messageText = "Rename Group"
        alert.informativeText = "Enter a new name for this group."
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = unit.title
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        workUnits.rename(unit.id, to: field.stringValue)
    }

    /// Deletes the group record or worktree. Empty groups leave their files
    /// open and unnested; git-backed units close every nested tab only once
    /// the directory removal has succeeded, so a failure keeps the review in
    /// place and lets the user retry.
    private func delete() {
        deleteError = nil
        let nestedDocuments = store.documents(inWorkUnit: unit.id)
        do {
            try workUnits.delete(unit.id)
            if store.selectedChatWorkUnitID == unit.id {
                store.deselectChat()
            }
            if isEmptyGroup {
                store.unnestDocuments(inWorkUnit: unit.id, to: unit.parentID)
                return
            }
            for terminal in store.terminals where terminal.workUnitID == unit.id {
                store.closeTerminal(terminal.id)
            }
            for browser in store.browsers where browser.workUnitID == unit.id {
                store.closeBrowser(browser.id)
            }
            for fileBrowser in store.fileBrowsers where fileBrowser.workUnitID == unit.id {
                store.closeFileBrowser(fileBrowser.id)
            }
            for document in nestedDocuments {
                store.close(document.id)
            }
        } catch {
            let message = "The work unit's files could not be removed: \(error.localizedDescription)"
            deleteError = message
            // The user just confirmed a destructive action; the failure has
            // to reach assistive technology too, the way the wizard's
            // errors do.
            AccessibilityNotification.Announcement(message).post()
        }
    }
}
