import AppKit
import SwiftUI

/// The detail-column pane for a file-browser tab. The session is resolved on
/// appear — not in `init` — because building a view value must not start any
/// work, and the store owns the session for the tab's whole life.
struct FileBrowserPane: View {
    @EnvironmentObject private var store: DocumentStore
    let browser: FileBrowserTab

    @State private var session: FileBrowserSession?

    var body: some View {
        Group {
            if let session {
                FileBrowserPaneContent(browser: browser, session: session)
            } else {
                Color.clear
            }
        }
        .onAppear {
            if session == nil {
                session = store.fileBrowserSession(browser.id)
            }
        }
    }
}

/// The pane's content once its session is resolved.
private struct FileBrowserPaneContent: View {
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var options: ViewOptions
    let browser: FileBrowserTab
    @ObservedObject var session: FileBrowserSession

    var body: some View {
        VStack(spacing: 0) {
            header
            ThemedDivider()
            controls
            ThemedDivider()
            listing
        }
        .frame(minWidth: 380, idealWidth: 720, minHeight: 300)
        .themedChrome()
        .background(ThemeChrome.surface(options.currentTheme))
        .onChange(of: session.errorMessage) { _, message in
            guard let message else { return }
            // The failure state replaces the listing without moving focus,
            // so assistive technology needs the reason announced explicitly.
            AccessibilityNotification.Announcement(
                "Couldn't show this folder. \(message)").post()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(browser.title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(session.currentDirectory.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button {
                session.goBack()
            } label: {
                Image(systemName: "chevron.backward")
            }
            .buttonStyle(.borderless)
            .disabled(!session.canGoBack)
            .help("Go back to the previous folder")
            .accessibilityLabel("Go back in file browser \(browser.title)")
            Button {
                session.goForward()
            } label: {
                Image(systemName: "chevron.forward")
            }
            .buttonStyle(.borderless)
            .disabled(!session.canGoForward)
            .help("Go forward to the next folder")
            .accessibilityLabel("Go forward in file browser \(browser.title)")
            Button {
                session.goUp()
            } label: {
                Image(systemName: "arrow.up")
            }
            .buttonStyle(.borderless)
            .disabled(!session.canGoUp)
            .help("Open the parent folder")
            .accessibilityLabel("Go up in file browser \(browser.title)")
            Button {
                session.goToRoot()
            } label: {
                Image(systemName: "house")
            }
            .buttonStyle(.borderless)
            .help("Return to the worktree root")
            .accessibilityLabel("Go to root in file browser \(browser.title)")
            Button {
                session.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh this folder")
            .accessibilityLabel("Refresh file browser \(browser.title)")
            Button {
                store.closeFileBrowser(browser.id)
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Close file browser tab")
            .accessibilityLabel("Close file browser \(browser.title)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(ThemeChrome.barSurface(options.currentTheme))
        .background(.bar)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            TextField("Search this folder", text: $session.searchText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 280)
            Toggle("Show Hidden Files", isOn: hiddenFilesBinding)
                .toggleStyle(.checkbox)
            Button {
                store.openSelectedFiles(inFileBrowser: browser.id)
            } label: {
                Label("Open Selected", systemImage: "doc.text")
            }
            .disabled(!session.canOpenSelected)
            Spacer(minLength: 4)
            Text("\(session.visibleEntries.count) \(session.visibleEntries.count == 1 ? "item" : "items")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var hiddenFilesBinding: Binding<Bool> {
        Binding(
            get: { session.showsHiddenFiles },
            set: { session.setShowsHiddenFiles($0) })
    }

    @ViewBuilder
    private var listing: some View {
        ZStack {
            List(selection: selection) {
                ForEach(session.visibleEntries) { entry in
                    HStack(spacing: 8) {
                        Image(systemName: entry.isDirectory ? "folder" : "doc.text")
                            .foregroundStyle(entry.isDirectory ? .blue : .secondary)
                        Text(entry.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        activate(entry)
                    }
                    // Drags out of the browser land on group rows through the
                    // same file-URL drop path: plain drag nests the file,
                    // Option-drag copies it into the group's workspace.
                    .draggable(entry.url)
                    .contextMenu {
                        Button(entry.isDirectory ? "Open Folder" : "Open File") {
                            activate(entry)
                        }
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                        }
                    }
                    .tag(entry.id)
                }
            }
            .listStyle(.inset)
            // A themed pane shows the theme background behind the rows
            // instead of the stock list fill.
            .scrollContentBackground(options.currentTheme == nil ? .visible : .hidden)

            if let message = session.errorMessage {
                stateView(
                    icon: "exclamationmark.triangle",
                    title: "Couldn't show this folder",
                    detail: message,
                    actionTitle: "Try Again") {
                        session.refresh()
                    }
            } else if session.visibleEntries.isEmpty {
                stateView(
                    icon: "folder",
                    title: session.searchText.isEmpty ? "This folder is empty" : "No matching files",
                    detail: session.searchText.isEmpty
                        ? "Files you add here will appear after a refresh."
                        : "Try a different search or clear the field.",
                    actionTitle: nil,
                    action: nil)
            }
        }
    }

    private var selection: Binding<Set<FileEntry.ID>> {
        Binding(
            get: { session.selectedEntryIDs },
            set: { session.updateSelection($0) })
    }

    /// Folders drill into the tree; files become documents nested under the
    /// browser's work unit, so the file browser's group is preserved.
    private func activate(_ entry: FileEntry) {
        if entry.isDirectory {
            session.navigate(to: entry.url)
        } else {
            store.openFile(entry.url, inFileBrowser: browser.id)
        }
    }

    private func stateView(icon: String,
                           title: String,
                           detail: String,
                           actionTitle: String?,
                           action: (() -> Void)?) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeChrome.surface(options.currentTheme))
        .background(.background)
    }
}
