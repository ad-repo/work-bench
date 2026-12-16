import AppKit
import MarkdownViewerKit
import SwiftUI

/// The New menu's sheet for an empty group: a name, optional labels and issue
/// link, and an optional base folder. Files are added later by dragging them
/// onto the group's sidebar row. A `parent` nests the new group inside another
/// one.
struct NewGroupView: View {
    @EnvironmentObject private var workUnits: WorkUnitStore
    @EnvironmentObject private var labels: LabelStore
    @EnvironmentObject private var store: DocumentStore
    @Environment(\.dismiss) private var dismiss

    /// The group the new one is nested inside, if any.
    let parent: WorkUnit?

    @State private var title = ""
    @State private var issueReference = ""
    @State private var baseFolderPath: String?
    /// Whether the app should create a managed workspace folder for the
    /// group — the default — instead of using one the user chose, mirroring
    /// how a clone gets its worktree.
    @State private var createsBaseFolder = true
    @State private var selectedLabelIDs: Set<UUID> = []
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Empty Group")
                .font(.headline)
            if let parent {
                Text("The group will be nested inside \(parent.title).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Group Name")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("e.g. Release notes", text: $title)
                    .textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Issue (optional)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Jira key or GitHub issue URL", text: $issueReference)
                    .textFieldStyle(.roundedBorder)
            }
            baseFolderSection
            VStack(alignment: .leading, spacing: 6) {
                Text("Labels (optional)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if labels.allLabels.isEmpty {
                    Text("No labels yet. Create one below or from a file's Labels menu.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(labels.allLabels) { label in
                        Toggle(label.name, isOn: labelBinding(for: label))
                    }
                }
                Button("New Label…") { promptForNewLabel() }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create Group") { create() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    /// The workspace every new tab in the group starts from. The default is a
    /// managed folder the app creates under Reviews, like a worktree; the user
    /// can instead point at an existing folder.
    private var baseFolderSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Workspace Folder")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Create a workspace folder for this group", isOn: $createsBaseFolder)
                .onChange(of: createsBaseFolder) { _, isOn in
                    if isOn { baseFolderPath = nil }
                }
            if createsBaseFolder {
                Text("A workspace folder will be created in the Reviews folder, like a worktree. New tabs in this group open there; archiving or deleting the group removes it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Text(baseFolderPath ?? "None chosen — a workspace folder will be created")
                        .font(.callout)
                        .foregroundStyle(baseFolderPath == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("Choose Existing…") { chooseBaseFolder() }
                    if baseFolderPath != nil {
                        Button("Clear") { baseFolderPath = nil }
                    }
                }
            }
        }
    }

    private func chooseBaseFolder() {
        if let path = GroupBaseFolderPicker.choose(startingAt: baseFolderPath) {
            baseFolderPath = path
        }
    }

    private func labelBinding(for label: FileLabel) -> Binding<Bool> {
        Binding(
            get: { selectedLabelIDs.contains(label.id) },
            set: { isOn in
                if isOn {
                    selectedLabelIDs.insert(label.id)
                } else {
                    selectedLabelIDs.remove(label.id)
                }
            }
        )
    }

    private func create() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Enter a name for the group."
            return
        }
        // Creating a group shows its overview, not a previous group's chat.
        store.deselectChat()
        do {
            _ = try workUnits.createGroup(title: trimmed,
                                          labelIDs: Array(selectedLabelIDs),
                                          parentID: parent?.id,
                                          issueReference: issueReference,
                                          // A chosen folder overrides the
                                          // managed workspace; otherwise
                                          // createGroup makes one.
                                          baseFolderPath: createsBaseFolder ? nil : baseFolderPath)
            dismiss()
        } catch {
            errorMessage = "The group could not be created: \(error.localizedDescription)"
        }
    }

    private func promptForNewLabel() {
        let alert = NSAlert()
        alert.messageText = "New Label"
        alert.informativeText = "Enter a name for the new label."
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = "Label name"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn,
              let label = labels.createLabel(named: field.stringValue) else { return }
        selectedLabelIDs.insert(label.id)
    }
}
