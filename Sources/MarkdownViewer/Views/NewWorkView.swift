import AppKit
import SwiftUI

/// The two ways the New menu can start work. Both end with a terminal and a
/// file browser in a worktree; the pull request flow also opens its page for
/// reading.
enum NewWorkMode: String, CaseIterable, Identifiable {
    case clone
    case pullRequest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clone: return "Clone"
        case .pullRequest: return "Pull Request"
        }
    }

    var fieldLabel: String {
        switch self {
        case .clone: return "Repository URL or Path"
        case .pullRequest: return "Pull Request URL"
        }
    }

    var placeholder: String {
        switch self {
        case .clone: return "https://github.com/owner/repo.git"
        case .pullRequest: return "https://github.com/owner/repo/pull/123"
        }
    }

    var actionTitle: String {
        switch self {
        case .clone: return "Clone"
        case .pullRequest: return "Review"
        }
    }

    var progressMessage: String {
        switch self {
        case .clone: return "Cloning the repository…"
        case .pullRequest: return "Cloning the pull request…"
        }
    }
}

/// The New menu's sheet: a repository clone or a pull request review go in,
/// and on confirmation a work unit comes out — a worktree clone, a file
/// browser and terminal in it, and (for a PR) the page in the browser. A
/// `parent` nests the new unit inside a group.
struct NewWorkView: View {
    @EnvironmentObject private var workUnits: WorkUnitStore
    @EnvironmentObject private var store: DocumentStore
    @Environment(\.dismiss) private var dismiss

    let initialMode: NewWorkMode
    /// The group the new work unit is nested inside, if any.
    let parent: WorkUnit?

    @State private var mode: NewWorkMode
    @State private var cloneURLString = ""
    @State private var prURLString = ""
    @State private var issueReference = ""
    @State private var errorMessage: String?
    @State private var isCreating = false

    init(initialMode: NewWorkMode, parent: WorkUnit? = nil) {
        self.initialMode = initialMode
        self.parent = parent
        _mode = State(initialValue: initialMode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Start Something New")
                .font(.headline)
            if let parent {
                Text("The work unit will be nested inside \(parent.title).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Picker("Kind", selection: $mode) {
                ForEach(NewWorkMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isCreating)
            VStack(alignment: .leading, spacing: 4) {
                Text(mode.fieldLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(mode.placeholder, text: input)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isCreating)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Issue (optional)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Jira key or GitHub issue URL", text: $issueReference)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isCreating)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if isCreating {
                    ProgressView()
                        .controlSize(.small)
                    Text(mode.progressMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .disabled(isCreating)
                Button(mode.actionTitle) { Task { await create() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isCreating)
            }
        }
        .padding(18)
        .frame(width: 460)
    }

    /// The text field for the selected kind. Each kind keeps its own draft so
    /// switching the segmented control does not throw away what was typed.
    private var input: Binding<String> {
        switch mode {
        case .clone: return $cloneURLString
        case .pullRequest: return $prURLString
        }
    }

    /// Parses the selected kind's input, creates the unit, and lands the user
    /// in its worktree. Parsing happens here so the sheet can show a specific
    /// error before any git command runs.
    @MainActor
    private func create() async {
        errorMessage = nil
        isCreating = true
        do {
            let origin: WorkOrigin
            switch mode {
            case .clone:
                guard let parsed = WorkOrigin.clone(cloneURLString) else {
                    throw ReviewError.invalidRepositoryURL
                }
                origin = parsed
            case .pullRequest:
                guard let parsed = WorkOrigin.pullRequest(prURLString) else {
                    throw ReviewError.invalidPullRequestURL
                }
                origin = parsed
            }
            let unit = try await workUnits.createUnit(for: origin,
                                                      issueReference: issueReference,
                                                      parentID: parent?.id)
            // A PR opens in the browser for reading. Both flows get the
            // worktree's nested panes; the store opens the file browser first
            // and leaves the terminal focused.
            if case .pullRequest = origin {
                NSWorkspace.shared.open(origin.sourceURL)
            }
            store.openWorkUnitPanes(for: unit)
            dismiss()
        } catch {
            showError(error.localizedDescription)
        }
        isCreating = false
    }

    /// Shows the failure in the sheet and announces it, so assistive
    /// technology reports the error the sighted user reads.
    private func showError(_ message: String?) {
        guard let message, !message.isEmpty else { return }
        errorMessage = message
        AccessibilityNotification.Announcement(message).post()
    }
}
