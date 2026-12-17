import MarkdownViewerKit
import SwiftUI

/// Root view: the vertical tab bar on the left, rendered Markdown in the
/// middle and the document chat panel on the right.
struct MainView: View {
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var labels: LabelStore
    @EnvironmentObject private var options: ViewOptions
    @EnvironmentObject private var workUnits: WorkUnitStore

    /// Whether the right-hand chat panel is showing.
    @AppStorage(ChatPanel.visibleKey) private var chatVisible = true

    var body: some View {
        // Kept to a single small chain: one long NavigationSplitView +
        // toolbar + six-alert expression exceeded the compiler's type-check
        // budget on CI's newest Xcode (issue #30), so each group of
        // modifiers lives in its own member below.
        savedViewAlert(documentAlerts(terminalAlerts(navigationRoot)))
            .archiveActivity()
    }

    /// The navigation layout with toolbar, tint and drop/open-URL handling,
    /// before any alert modifiers are attached.
    private var navigationRoot: some View {
        NavigationSplitView {
            TabSidebarView()
        } detail: {
            detail
        }
        .toolbar {
            toolbarContent
        }
        .tint(options.currentTheme.map { HexColor.color($0.accent) })
        // Native controls (menus, pickers, text fields, scrollbars) follow the
        // theme's lightness so they harmonize with the painted chrome.
        .preferredColorScheme(options.currentTheme.map { $0.isDark ? .dark : .light })
        .animation(.easeInOut(duration: 0.2), value: options.themeIndex)
        .onDrop(of: [.fileURL, .url], isTargeted: nil) { providers in
            store.handleDrop(providers: providers)
        }
        .onOpenURL { url in
            store.open(url: url)
        }
    }

    /// The toolbar items: the chat-panel toggle and the view options menu.
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            Button {
                chatVisible.toggle()
            } label: {
                Image(systemName: "bubble.left.and.text.bubble.right")
            }
            .help(chatVisible ? "Hide chat panel" : "Show chat panel")
        }
        ToolbarItem(placement: .primaryAction) {
            ViewOptionsMenu()
        }
    }

    /// The terminal close and save-failure alerts.
    private func terminalAlerts<Content: View>(_ content: Content) -> some View {
        content
            .alert("Close this terminal?",
                   isPresented: Binding(
                       get: { store.pendingCloseTerminalID != nil },
                       set: { if !$0 { store.cancelCloseTerminal() } }
                   ),
                   presenting: store.pendingCloseTerminal) { _ in
                Button("Close Terminal", role: .destructive) { store.confirmCloseTerminal() }
                Button("Cancel", role: .cancel) { store.cancelCloseTerminal() }
            } message: { terminal in
                Text("\"\(terminal.title)\" — \(terminal.workingDirectory.path). The shell and its running programs will be terminated.")
            }
            .alert("Could Not Save",
                   isPresented: Binding(
                    get: { store.saveFailure != nil },
                    set: { if !$0 { store.dismissSaveFailure() } }
                   ),
                   presenting: store.saveFailure) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text("\(failure.fileName): \(failure.message)")
            }
            .alert("Could Not Copy",
                   isPresented: Binding(
                    get: { store.copyFailure != nil },
                    set: { if !$0 { store.dismissCopyFailure() } }
                   ),
                   presenting: store.copyFailure) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(failure)
            }
            .alert("Container Not Available",
                   isPresented: Binding(
                    get: { workUnits.containerFallbackNote != nil },
                    set: { if !$0 { workUnits.dismissContainerFallbackNote() } }
                   ),
                   presenting: workUnits.containerFallbackNote) { _ in
                Button("OK", role: .cancel) {}
            } message: { note in
                Text(note)
            }
    }

    /// The unsaved-document close, revert and reload alerts.
    private func documentAlerts<Content: View>(_ content: Content) -> some View {
        content
            .alert("Close Unsaved Document?",
                   isPresented: Binding(
                    get: { store.pendingCloseDocumentID != nil },
                    set: { if !$0 { store.cancelCloseDocument() } }
                   ),
                   presenting: store.pendingCloseDocument) { document in
                Button("Save and Close") {
                    do {
                        try store.save(document.id)
                        store.confirmCloseDocument()
                    } catch {
                        store.recordSaveFailure(error, for: document)
                    }
                }
                Button("Discard Changes", role: .destructive) { store.confirmCloseDocument() }
                Button("Cancel", role: .cancel) { store.cancelCloseDocument() }
            } message: { document in
                Text("\(document.fileName) has unsaved edits.")
            }
            .alert("Revert to Saved Version?",
                   isPresented: Binding(
                    get: { store.pendingRevertDocumentID != nil },
                    set: { if !$0 { store.cancelRevertDocument() } }
                   ),
                   presenting: store.pendingRevertDocument) { document in
                Button("Revert", role: .destructive) { store.confirmRevertDocument() }
                Button("Cancel", role: .cancel) { store.cancelRevertDocument() }
            } message: { document in
                Text("Unsaved edits in \(document.fileName) will be discarded.")
            }
            .alert("Reload From Disk?",
                   isPresented: Binding(
                    get: { store.pendingReloadDocumentID != nil },
                    set: { if !$0 { store.cancelReloadDocument() } }
                   ),
                   presenting: store.pendingReloadDocument) { document in
                Button("Discard Edits and Reload", role: .destructive) { store.confirmReloadDocument() }
                Button("Cancel", role: .cancel) { store.cancelReloadDocument() }
            } message: { document in
                Text("The file changed on disk. Reloading discards unsaved edits in \(document.fileName).")
            }
    }

    /// The saved-view open confirmation alert.
    private func savedViewAlert<Content: View>(_ content: Content) -> some View {
        content
            .alert("Discard Unsaved Edits?",
                   isPresented: Binding(
                    get: { store.pendingSavedView != nil },
                    set: { if !$0 { store.cancelOpenPendingView() } }
                   ),
                   presenting: store.pendingSavedView) { view in
                Button("Discard and Open", role: .destructive) { store.confirmOpenPendingView() }
                Button("Cancel", role: .cancel) { store.cancelOpenPendingView() }
            } message: { view in
                Text("Opening “\(view.name)” closes the current documents, including unsaved edits.")
            }
    }

    @ViewBuilder
    private var detail: some View {
        // Detail-column precedence: a selected terminal keeps the column
        // (over the surviving document selection, as before), then a
        // selected web browser, then a file browser, then the selected
        // review work unit's overview, then the selected document.
        // `SelectionCoordinator` keeps this coherent: selecting a document
        // or any pane through any path clears the work-unit selection.
        if let unitID = store.selectedChatWorkUnitID,
           let unit = workUnits.unit(unitID) {
            // The nested Discuss row keeps the overview in the detail column
            // while the right panel uses the whole work-unit group as context.
            chatSplit(ReviewOverviewView(unit: unit)
                .id(unit.id),
                scope: .workUnit(id: unit.id, name: unit.title),
                context: groupChatContext(for: unit))
        } else if let terminal = store.selectedTerminal {
            // A terminal tab keeps the chat panel on screen, bound to the
            // selected document when one is open.
            chatSplit(TerminalPane(terminal: terminal)
                .id(terminal.id),
                document: store.selectedDocument)
        } else if let browser = store.selectedBrowser {
            // A browser tab does the same — the pane is the page, the chat
            // panel keeps the selected document's context.
            chatSplit(BrowserPane(browser: browser)
                .id(browser.id),
                document: store.selectedDocument)
        } else if let fileBrowser = store.selectedFileBrowser {
            // A file browser keeps the chat panel on the selected document,
            // just like the other pane tabs.
            chatSplit(FileBrowserPane(browser: fileBrowser)
                .id(fileBrowser.id),
                document: store.selectedDocument)
        } else if let unit = workUnits.selectedWorkUnit {
            ReviewOverviewView(unit: unit)
                .id(unit.id)
        } else if let document = store.selectedDocument {
            chatSplit(documentColumn(for: document), document: document)
        } else {
            EmptyStateView()
        }
    }

    /// The chat panel beside `content`, sharing `document`'s chat context.
    /// Used by both the document and pane detail columns so the panel's frame
    /// and bindings live in one place.
    @ViewBuilder
    private func chatSplit<Content: View>(_ content: Content, document: OpenDocument?) -> some View {
        if let document {
            chatSplit(content,
                      scope: .document(path: document.url.path, name: document.fileName),
                      context: .document(name: document.fileName, text: document.markdown))
        } else {
            content
        }
    }

    /// The chat panel for an explicit scope: a document or a whole work unit.
    @ViewBuilder
    private func chatSplit<Content: View>(_ content: Content,
                                         scope: ChatScope,
                                         context: ChatContext) -> some View {
        if chatVisible {
            HSplitView {
                content
                ChatSidebarView(scope: scope, context: context)
                    .frame(minWidth: 300, idealWidth: 380, maxWidth: 560)
            }
        } else {
            content
        }
    }

    /// Every artifact open under the unit: documents including unsaved edits,
    /// browser tabs whose URLs the assistant may fetch, and the worktree root
    /// it may read from on request. Nothing from another nest is included.
    private func groupChatContext(for unit: WorkUnit) -> ChatContext {
        let documents = store.documents(inWorkUnit: unit.id).map {
            ChatContextDocument(name: $0.fileName, text: $0.markdown)
        }
        let browserPages = store.chatBrowserPages(inWorkUnit: unit.id)
        // Empty groups have no worktree to index, but can still own browser
        // tabs whose URLs are safe to fetch.
        return ChatContext(documents: documents,
                           browserPages: browserPages,
                           worktreeRootPath: unit.hasWorktree ? unit.worktreePath : nil)
    }

    private func documentColumn(for document: OpenDocument) -> some View {
        VStack(spacing: 0) {
            header(for: document)
            ThemedDivider()
            if document.editorMode == .source {
                DocumentSourceEditor(document: document) { text in
                    store.edit(document.id, text: text)
                }
            } else if document.isMarkdown {
                // External links open in an in-app browser tab — nested under
                // the document's review work unit when it has one — instead of
                // an external browser.
                MarkdownWebView(html: document.html, revision: document.revision) { url in
                    store.openBrowserTab(forLink: url, from: document)
                }
            } else {
                PlainTextPreview(text: document.markdown, fileName: document.fileName)
            }
        }
        .frame(minWidth: 380, idealWidth: 720, minHeight: 300)
        .themedChrome()
        .background(ThemeChrome.surface(options.currentTheme))
    }

    private func header(for document: OpenDocument) -> some View {
        let names = labels.labels(containing: document.url.path).map(\.name).sorted()
        return HStack(spacing: 8) {
            if document.isDirty {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Unsaved changes")
            }
            Text(document.fileName)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            if !names.isEmpty {
                LabelPills(names: names)
            }
            Menu {
                LabelMenuItems(path: document.url.path)
            } label: {
                Image(systemName: "tag")
                    .font(.system(size: 11))
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Labels")
            .accessibilityLabel("Labels for \(document.fileName)")
            Spacer()
            Text(document.url.deletingLastPathComponent().path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            Picker("", selection: Binding(
                get: { document.editorMode },
                set: { store.setEditorMode($0, for: document.id) }
            )) {
                Text("Preview").tag(DocumentEditorMode.preview)
                Text("Source").tag(DocumentEditorMode.source)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 150)
            .accessibilityLabel("View mode for \(document.fileName)")
            Button {
                do {
                    try store.save(document.id)
                } catch {
                    store.recordSaveFailure(error, for: document)
                }
            } label: {
                Image(systemName: "square.and.arrow.down")
            }
            .disabled(!document.isDirty)
            .help("Save (⌘S)")
            .accessibilityLabel("Save \(document.fileName)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(ThemeChrome.barSurface(options.currentTheme))
        .background(.bar)
    }
}

private struct EmptyStateView: View {
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var options: ViewOptions

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 52))
                .foregroundStyle(.tertiary)
            Text("No Markdown file open")
                .font(.title3)
                .foregroundStyle(.secondary)
            Button("Open File…") {
                store.presentOpenPanel()
            }
            .keyboardShortcut("o", modifiers: .command)
            Button("New Terminal") {
                store.openTerminalTab()
            }
            .keyboardShortcut("t", modifiers: .command)
            Text("or drag a .md file here")
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedChrome()
        .background(ThemeChrome.surface(options.currentTheme))
        .background(Color(nsColor: .textBackgroundColor))
    }
}
