import AppKit
import SwiftUI

/// The detail column for a selected work unit: what the New menu recorded,
/// where its worktree lives, and the actions on the unit.
struct ReviewOverviewView: View {
    @EnvironmentObject private var workUnits: WorkUnitStore
    @EnvironmentObject private var store: DocumentStore
    let unit: WorkUnit

    @State private var isDeleteConfirmPresented = false
    @State private var deleteError: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    factRows
                    Divider()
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
        .confirmationDialog("Delete this work unit?",
                            isPresented: $isDeleteConfirmPresented,
                            titleVisibility: .visible) {
            Button("Delete Work Unit and Worktree", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("The worktree at \(unit.worktreePath) will be removed from disk, and the documents, terminals and browsers nested in it will be closed. This cannot be undone.")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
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
        .background(.bar)
    }

    private var subtitle: String {
        switch (unit.kind, unit.isArchived) {
        case (.pullRequest, true): return "Archived review"
        case (.pullRequest, false): return "Pull request review"
        case (.clone, true): return "Archived clone"
        case (.clone, false): return "Repository clone"
        }
    }

    /// The New menu's inputs and their results, as read-only rows.
    @ViewBuilder
    private var factRows: some View {
        if canOpenSourceInBrowser {
            factRow(sourceLabel, value: unit.sourceURL.absoluteString,
                    help: "Open \(sourceLabel.lowercased()) in your browser") {
                openSourceInBrowser()
            }
        } else {
            factRow(sourceLabel, value: unit.sourceURL.absoluteString, action: nil)
        }
        if let issue = unit.issueReference, !issue.isEmpty {
            factRow("Linked issue", value: issue, action: nil)
        }
        factRow("Worktree", value: unit.worktreePath,
                help: "Reveal the worktree in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([unit.worktreeURL])
        }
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
                if canOpenSourceInBrowser {
                    Button {
                        openSourceInBrowser()
                    } label: {
                        Label("Open in Browser", systemImage: "safari")
                    }
                }
                Button {
                    store.openTerminal(in: unit.worktreeURL, workUnitID: unit.id)
                } label: {
                    Label("New Terminal in Worktree", systemImage: "terminal")
                }
            }
            HStack(spacing: 12) {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([unit.worktreeURL])
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                if unit.isArchived {
                    Button {
                        workUnits.unarchive(unit.id)
                        workUnits.select(unit.id)
                    } label: {
                        Label("Restore Review", systemImage: "arrow.uturn.backward")
                    }
                } else {
                    Button {
                        workUnits.archive(unit.id)
                    } label: {
                        Label("Archive Review", systemImage: "archivebox")
                    }
                    .help("Archiving saves the review away but keeps its worktree on disk")
                }
                Spacer()
                Button(role: .destructive) {
                    isDeleteConfirmPresented = true
                } label: {
                    Label("Delete…", systemImage: "trash")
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

    private func openSourceInBrowser() {
        // The same in-app tab "New Browser in Worktree" opens, nested under
        // the unit — not a second, external routing for the same source page.
        store.openBrowserTab(url: unit.sourceURL, workUnitID: unit.id)
    }

    /// Deletes the review: the record and the worktree go first, and its
    /// nested tabs close only once the removal has succeeded (the
    /// confirmation above says they will) — a failed removal keeps the
    /// review in place and selected, so the error below stays on screen and
    /// the delete can be retried.
    private func delete() {
        deleteError = nil
        do {
            try workUnits.delete(unit.id)
            for terminal in store.terminals where terminal.workUnitID == unit.id {
                store.closeTerminal(terminal.id)
            }
            for browser in store.browsers where browser.workUnitID == unit.id {
                store.closeBrowser(browser.id)
            }
            for document in store.documents where document.workUnitID == unit.id {
                store.close(document.id)
            }
        } catch {
            let message = "The review's files could not be removed: \(error.localizedDescription)"
            deleteError = message
            // The user just confirmed a destructive action; the failure has
            // to reach assistive technology too, the way the wizard's
            // errors do.
            AccessibilityNotification.Announcement(message).post()
        }
    }
}
