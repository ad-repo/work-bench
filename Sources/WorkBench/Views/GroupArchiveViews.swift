import AppKit
import SwiftUI

/// Confirms and runs archiving a group, shared by the sidebar's nest menu and
/// the group overview. The confirmation spells out what leaves the sidebar
/// and the disk; failures land in `ArchiveStore.failure`.
@MainActor
func confirmArchive(_ unit: WorkUnit,
                    archives: ArchiveStore,
                    workUnits: WorkUnitStore,
                    documents: DocumentStore,
                    chats: ChatStore) {
    let subtree = workUnits.subtree(of: unit.id)
    let ids = Set(subtree.map(\.id))
    let tabCount = documents.tabsSnapshot(inWorkUnits: ids, named: unit.title).artifactCount
    let terminalCount = documents.terminals.filter { $0.workUnitID.map(ids.contains) == true }.count
    let worktreeCount = subtree.filter(\.hasWorktree).count

    var lines = ["“\(unit.title)”, \(count(subtree.count - 1, "nested group")) and \(count(tabCount, "tab")) move into a compressed archive you can browse and restore from Archives."]
    if terminalCount > 0 {
        lines.append("\(count(terminalCount, "terminal")) will end, along with anything running in them.")
    }
    if worktreeCount > 0 {
        lines.append("\(count(worktreeCount, "worktree folder")) will be compressed and then removed from disk. Large repositories can take a few minutes.")
        lines.append("Any OpenCode sessions that ran in them are exported into the archive as handoff files the restored worktree keeps.")
    }

    let alert = NSAlert()
    alert.messageText = "Archive “\(unit.title)”?"
    alert.informativeText = lines.joined(separator: "\n\n")
    alert.addButton(withTitle: "Archive")
    alert.addButton(withTitle: "Cancel")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    Task {
        do {
            try await archives.archive(unit.id, workUnits: workUnits, documents: documents, chats: chats)
        } catch {
            archives.recordFailure(error)
        }
    }
}

private func count(_ value: Int, _ noun: String) -> String {
    "\(value) \(noun)\(value == 1 ? "" : "s")"
}

/// Blocks the window with a progress sheet while an archive is being made or
/// restored, and shows archive failures. Applied to every window that can
/// start one, so the same feedback appears wherever the user is.
struct ArchiveActivityModifier: ViewModifier {
    @EnvironmentObject private var archives: ArchiveStore

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { archives.activity != nil }, set: { _ in })) {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(archives.activity ?? "")
                        .font(.headline)
                }
                .padding(24)
                .frame(minWidth: 320)
                .interactiveDismissDisabled()
            }
            .alert("Archive Problem",
                   isPresented: Binding(get: { archives.failure != nil },
                                        set: { if !$0 { archives.dismissFailure() } })) {
                Button("OK", role: .cancel) { archives.dismissFailure() }
            } message: {
                Text(archives.failure ?? "")
            }
            .alert("Archive Note",
                   isPresented: Binding(get: { archives.note != nil },
                                        set: { if !$0 { archives.dismissNote() } })) {
                Button("OK", role: .cancel) { archives.dismissNote() }
            } message: {
                Text(archives.note ?? "")
            }
    }
}

extension View {
    func archiveActivity() -> some View { modifier(ArchiveActivityModifier()) }
}

/// The Archives window: every archived group, newest first, with the selected
/// archive's contents and the actions to restore, reveal or delete it.
struct ArchivesView: View {
    static let windowID = "archives"

    @EnvironmentObject private var archives: ArchiveStore
    @EnvironmentObject private var workUnits: WorkUnitStore
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var chat: ChatStore
    @Environment(\.openWindow) private var openWindow

    @State private var selectedID: GroupArchive.ID?
    @State private var pendingDelete: GroupArchive?

    private var selected: GroupArchive? {
        archives.archives.first { $0.id == selectedID }
    }

    var body: some View {
        NavigationSplitView {
            List(archives.archives, selection: $selectedID) { archive in
                ArchiveRow(archive: archive)
                    .contextMenu {
                        Button("Unarchive") { restore(archive) }
                            .disabled(archives.activity != nil)
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([archives.payloadURL(archive.id)])
                        }
                        Divider()
                        Button("Delete Archive…", role: .destructive) {
                            pendingDelete = archive
                        }
                        .disabled(archives.activity != nil)
                    }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .overlay {
                if archives.archives.isEmpty {
                    ContentUnavailableView("No Archives",
                                           systemImage: "archivebox",
                                           description: Text("Archive a group from its context menu."))
                }
            }
        } detail: {
            if let selected {
                ArchiveDetail(archive: selected,
                              onRestore: { restore(selected) },
                              onDelete: { pendingDelete = selected })
            } else {
                Text("Select an archive")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .confirmationDialog("Delete “\(pendingDelete?.title ?? "")” permanently?",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingDelete) { archive in
            Button("Delete Archive", role: .destructive) { delete(archive) }
            Button("Cancel", role: .cancel) { }
        } message: { _ in
            Text("The archive and every worktree folder and file copy in it are deleted. This cannot be undone.")
        }
        .archiveActivity()
    }

    private func restore(_ archive: GroupArchive) {
        Task {
            do {
                try await archives.restore(archive.id, workUnits: workUnits, documents: store, chats: chat)
                openWindow(id: "main")
            } catch {
                archives.recordFailure(error)
            }
        }
    }

    private func delete(_ archive: GroupArchive) {
        do {
            try archives.delete(archive.id)
        } catch {
            archives.recordFailure(error)
        }
    }
}

/// One archive in the list: its title, when it was archived, its size and
/// what it holds.
private struct ArchiveRow: View {
    let archive: GroupArchive

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(archive.title)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(archive.archivedAt.formatted(date: .abbreviated, time: .shortened)) · \(ByteCountFormatter.string(fromByteCount: archive.payloadBytes, countStyle: .file))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(countsLine)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    /// What the archive holds, as one caption line. OpenCode sessions are
    /// named when present, so an archive that carries a handoff says so.
    private var countsLine: String {
        var line = "\(count(archive.units.count, "group")) · \(count(archive.tabCount, "tab"))"
        if let sessions = archive.openCodeSessions, !sessions.isEmpty {
            line += " · \(count(sessions.count, "OpenCode session"))"
        }
        return line
    }
}

/// The selected archive's contents — its group tree, tabs and transcripts —
/// with the restore, reveal and delete actions.
private struct ArchiveDetail: View {
    @EnvironmentObject private var archives: ArchiveStore
    let archive: GroupArchive
    let onRestore: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(archive.title).font(.headline)
                    Text("Archived \(archive.archivedAt.formatted(date: .long, time: .shortened)) · \(ByteCountFormatter.string(fromByteCount: archive.payloadBytes, countStyle: .file))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onRestore) {
                    Label("Unarchive", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(.borderedProminent)
                .help("Put this group back in the sidebar with its tabs and transcripts")
                .disabled(archives.activity != nil)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([archives.payloadURL(archive.id)])
                } label: {
                    Image(systemName: "folder")
                }
                .help("Reveal the archive file in Finder")
                .accessibilityLabel("Reveal \(archive.title) archive in Finder")
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .help("Delete this archive permanently")
                .accessibilityLabel("Delete \(archive.title) archive")
                .disabled(archives.activity != nil)
            }
            .padding(16)
            Divider()
            List {
                Section("Groups") {
                    ForEach(archive.outline, id: \.unit.id) { entry in
                        Label(entry.unit.title,
                              systemImage: entry.unit.hasWorktree ? "arrow.triangle.branch" : "rectangle.3.group")
                            .padding(.leading, CGFloat(entry.depth) * 16)
                    }
                }
                if !archive.tabs.paths.isEmpty {
                    Section("Documents") {
                        ForEach(archive.tabs.paths, id: \.self) { path in
                            HStack {
                                Label(URL(fileURLWithPath: path).lastPathComponent, systemImage: "doc.text")
                                    .help(path)
                                if archive.bundledFiles[path] != nil {
                                    Spacer()
                                    Text("copy included")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if let terminals = archive.tabs.terminals, !terminals.isEmpty {
                    Section("Terminals") {
                        ForEach(terminals, id: \.id) { terminal in
                            Label(terminal.customTitle ?? terminal.title ?? terminal.directory, systemImage: "terminal")
                                .help(terminal.directory)
                        }
                    }
                }
                if let browsers = archive.tabs.webBrowsers, !browsers.isEmpty {
                    Section("Browsers") {
                        ForEach(browsers, id: \.id) { browser in
                            Label(browser.customTitle ?? browser.title ?? browser.url, systemImage: "globe")
                                .help(browser.currentURL ?? browser.url)
                        }
                    }
                }
                if let fileBrowsers = archive.tabs.fileBrowsers, !fileBrowsers.isEmpty {
                    Section("File Browsers") {
                        ForEach(fileBrowsers, id: \.id) { browser in
                            Label(browser.customTitle ?? URL(fileURLWithPath: browser.root).lastPathComponent,
                                  systemImage: "folder")
                                .help(browser.root)
                        }
                    }
                }
                if !archive.conversations.isEmpty {
                    Section("Discuss") {
                        ForEach(archive.outline, id: \.unit.id) { entry in
                            if let conversation = archive.conversations[ChatScope.workUnitKeyPrefix + entry.unit.id.uuidString] {
                                Label("\(entry.unit.title): \(count(conversation.messages.count, "message"))",
                                      systemImage: "bubble.left.and.text.bubble.right")
                            }
                        }
                        ForEach(archive.tabs.paths, id: \.self) { path in
                            if let conversation = archive.conversations[path] {
                                Label("\(URL(fileURLWithPath: path).lastPathComponent): \(count(conversation.messages.count, "message"))",
                                      systemImage: "bubble.left")
                                    .help(path)
                            }
                        }
                    }
                }
            }
        }
    }
}
