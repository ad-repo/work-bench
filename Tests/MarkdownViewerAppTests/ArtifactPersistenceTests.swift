import Foundation
import Testing
@testable import MarkdownViewer

/// Covers full-view persistence: saved views and session restore now carry
/// every nested tab (documents, terminals, web browsers and file browsers),
/// each tab's work-unit nesting, the visible tab, and legacy snapshots that
/// only know about documents.
@Suite("Artifact persistence")
@MainActor
struct ArtifactPersistenceTests {

    private func makeStore(sessionDefaults: UserDefaults? = nil) -> DocumentStore {
        let scratchLabels = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifact-labels-\(UUID().uuidString).json")
        return DocumentStore(sessionDefaults: sessionDefaults,
                             labels: LabelStore(storageURL: scratchLabels))
    }

    private func makeSavedViews() -> SavedViewStore {
        SavedViewStore(storageURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("artifact-views-\(UUID().uuidString).json"))
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifact-root-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "# Doc\n".write(to: root.appendingPathComponent("doc.md"),
                            atomically: true, encoding: .utf8)
        let docs = root.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "# Guide\n".write(to: docs.appendingPathComponent("guide.md"),
                              atomically: true, encoding: .utf8)
        return root
    }

    private func makeURL(_ string: String) -> URL { URL(string: string)! }

    private var scratchDefaults: UserDefaults { makeScratchDefaults() }

    @Test("saving a view captures every nested tab and the visible pane")
    func saveCapturesAllArtifacts() throws {
        let store = makeStore()
        let savedViews = makeSavedViews()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        let documentURL = root.appendingPathComponent("doc.md")
        store.open(url: documentURL, workUnitID: unitID)
        let document = try #require(store.documents.first)
        let terminal = store.openTerminal(in: root, workUnitID: unitID)
        let browser = store.openBrowserTab(url: makeURL("https://example.com/pr/1"),
                                           workUnitID: unitID)
        let fileBrowser = store.openFileBrowser(rootURL: root, workUnitID: unitID)
        store.setDocumentColor("#0091FF", for: document.id)
        store.setTerminalColor("#46A758", for: terminal.id)
        store.setBrowserColor("#FFB224", for: browser.id)
        store.setFileBrowserColor("#8E4EC6", for: fileBrowser.id)
        let session = try #require(store.fileBrowserSession(fileBrowser.id))
        let docs = root.appendingPathComponent("Docs", isDirectory: true)
        #expect(session.navigate(to: docs))
        store.selectFileBrowser(fileBrowser.id)

        let view = try #require(store.saveCurrentView(named: "Everything", into: savedViews))

        #expect(view.paths == [documentURL.path])
        #expect(view.workUnitIDs == [unitID.uuidString])
        #expect(view.colors == ["#0091FF"])
        #expect(view.terminals == [SavedTerminal(id: terminal.id,
                                                 directory: root.path,
                                                 workUnitID: unitID.uuidString,
                                                 colorHex: "#46A758",
                                                 title: TerminalTab.worktreeConsoleTitle,
                                                 usesFixedTitle: true)])
        #expect(view.webBrowsers?.map(\.id) == [browser.id])
        #expect(view.webBrowsers?.first?.url == "https://example.com/pr/1")
        #expect(view.webBrowsers?.first?.workUnitID == unitID.uuidString)
        #expect(view.webBrowsers?.first?.colorHex == "#FFB224")
        #expect(view.fileBrowsers?.map(\.id) == [fileBrowser.id])
        #expect(view.fileBrowsers?.first?.root == root.path)
        #expect(view.fileBrowsers?.first?.workUnitID == unitID.uuidString)
        #expect(view.fileBrowsers?.first?.colorHex == "#8E4EC6")
        #expect(view.fileBrowsers?.first?.currentDirectory == docs.path)
        #expect(view.selection?.fileBrowserID == fileBrowser.id)
        #expect(view.artifactCount == 4)
        #expect(savedViews.views.map(\.id) == [view.id])
    }

    @Test("saved views persist pane artifacts to disk")
    func savedViewsPersistPaneArtifacts() throws {
        let storageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifact-views-disk-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: storageURL) }
        let store = makeStore()
        let savedViews = SavedViewStore(storageURL: storageURL)
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        let terminal = store.openTerminal(in: root, workUnitID: unitID)
        let browser = store.openBrowserTab(url: makeURL("https://example.com"),
                                           workUnitID: unitID)
        let fileBrowser = store.openFileBrowser(rootURL: root, workUnitID: unitID)
        store.selectTerminal(terminal.id)
        let view = try #require(store.saveCurrentView(named: "Disk", into: savedViews))

        let reloaded = SavedViewStore(storageURL: storageURL)
        let saved = try #require(reloaded.views.first { $0.id == view.id })

        #expect(saved.terminals?.map(\.id) == [terminal.id])
        #expect(saved.webBrowsers?.map(\.id) == [browser.id])
        #expect(saved.fileBrowsers?.map(\.id) == [fileBrowser.id])
        #expect(saved.selection?.terminalID == terminal.id)
    }

    @Test("opening a saved view rebuilds pane tabs with nesting and selection")
    func openRestoresAllArtifacts() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        let documentURL = root.appendingPathComponent("doc.md")
        let docs = root.appendingPathComponent("Docs", isDirectory: true)
        let terminalID = UUID()
        let browserID = UUID()
        let fileBrowserID = UUID()
        let view = SavedView(
            name: "Everything",
            paths: [documentURL.path],
            workUnitIDs: [unitID.uuidString],
            colors: ["#0091FF"],
            selectedPath: documentURL.path,
            terminals: [SavedTerminal(id: terminalID, directory: root.path,
                                      workUnitID: unitID.uuidString,
                                      colorHex: "#46A758")],
            webBrowsers: [SavedWebBrowser(id: browserID,
                                          url: "https://example.com/pr/1",
                                          workUnitID: unitID.uuidString,
                                          colorHex: "#FFB224")],
            fileBrowsers: [SavedFileBrowser(id: fileBrowserID, root: root.path,
                                            currentDirectory: docs.path,
                                            workUnitID: unitID.uuidString,
                                            colorHex: "#8E4EC6")],
            selection: SavedSelection(documentPath: documentURL.path,
                                      fileBrowserID: fileBrowserID))

        store.open(view)

        #expect(store.documents.map(\.url.path) == [documentURL.path])
        #expect(store.documents.first?.workUnitID == unitID)
        #expect(store.documents.first?.colorHex == "#0091FF")
        #expect(store.terminals.map(\.id) == [terminalID])
        #expect(store.terminals.first?.workUnitID == unitID)
        #expect(store.terminals.first?.colorHex == "#46A758")
        #expect(store.terminals.first?.title == TerminalTab.worktreeConsoleTitle)
        #expect(store.terminals.first?.usesFixedTitle == true)
        #expect(store.terminals.first?.workingDirectory.path == root.path)
        #expect(store.browsers.map(\.id) == [browserID])
        #expect(store.browsers.first?.workUnitID == unitID)
        #expect(store.browsers.first?.colorHex == "#FFB224")
        #expect(store.browsers.first?.url.absoluteString == "https://example.com/pr/1")
        #expect(store.fileBrowsers.map(\.id) == [fileBrowserID])
        #expect(store.fileBrowsers.first?.workUnitID == unitID)
        #expect(store.fileBrowsers.first?.colorHex == "#8E4EC6")
        #expect(store.fileBrowsers.first?.rootURL.path == root.path)
        #expect(store.fileBrowsers.first?.title == FileBrowserTab.worktreeTitle)
        #expect(store.fileBrowserSession(fileBrowserID)?.currentDirectory.path == docs.path)
        #expect(store.selectedFileBrowser?.id == fileBrowserID)
    }

    @Test("loading a view adds saved terminals without killing live shells")
    func loadingViewKeepsLiveTerminals() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let existing = store.openTerminal(in: root)
        let savedTerminalID = UUID()
        let view = SavedView(name: "Panes", paths: [],
                             terminals: [SavedTerminal(id: savedTerminalID,
                                                       directory: root.path)])

        store.open(view)

        #expect(store.terminals.map(\.id) == [existing.id, savedTerminalID])
    }

    @Test("a view holding only panes can be saved")
    func paneOnlyViewCanBeSaved() throws {
        let store = makeStore()
        let savedViews = makeSavedViews()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        store.openTerminal(in: root)
        store.openBrowserTab(url: makeURL("https://example.com"))
        store.openFileBrowser(rootURL: root)

        #expect(store.canSaveCurrentView)
        #expect(store.currentViewArtifactCount == 3)
        let view = try #require(store.saveCurrentView(named: "Panes", into: savedViews))
        #expect(view.artifactCount == 3)
        #expect(view.paths.isEmpty)
        #expect(view.terminals?.count == 1)
        #expect(view.webBrowsers?.count == 1)
        #expect(view.fileBrowsers?.count == 1)
    }

    @Test("a session round-trip restores all panes, nesting and the visible tab")
    func sessionRoundTripRestoresAllArtifacts() throws {
        let defaults = scratchDefaults
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        let documentURL = root.appendingPathComponent("doc.md")
        let docs = root.appendingPathComponent("Docs", isDirectory: true)
        store.open(url: documentURL, workUnitID: unitID)
        let document = try #require(store.documents.first)
        let terminal = store.openTerminal(in: root, workUnitID: unitID)
        let browser = store.openBrowserTab(url: makeURL("https://example.com/pr/2"),
                                           workUnitID: unitID)
        let fileBrowser = store.openFileBrowser(rootURL: root, workUnitID: unitID)
        store.setDocumentColor("#0091FF", for: document.id)
        store.setTerminalColor("#46A758", for: terminal.id)
        store.setBrowserColor("#FFB224", for: browser.id)
        store.setFileBrowserColor("#8E4EC6", for: fileBrowser.id)
        let session = try #require(store.fileBrowserSession(fileBrowser.id))
        #expect(session.navigate(to: docs))
        store.selectTerminal(terminal.id)
        store.saveSession(defaults: defaults)

        let restored = makeStore()
        defer { restored.closeAll() }
        restored.restoreSession(defaults: defaults)

        #expect(restored.documents.first?.workUnitID == unitID)
        #expect(restored.documents.first?.colorHex == "#0091FF")
        #expect(restored.terminals.map(\.id) == [terminal.id])
        #expect(restored.terminals.first?.workUnitID == unitID)
        #expect(restored.terminals.first?.colorHex == "#46A758")
        #expect(restored.terminals.first?.title == TerminalTab.worktreeConsoleTitle)
        #expect(restored.terminals.first?.usesFixedTitle == true)
        #expect(restored.browsers.map(\.id) == [browser.id])
        #expect(restored.browsers.first?.workUnitID == unitID)
        #expect(restored.browsers.first?.colorHex == "#FFB224")
        #expect(restored.fileBrowsers.map(\.id) == [fileBrowser.id])
        #expect(restored.fileBrowsers.first?.workUnitID == unitID)
        #expect(restored.fileBrowsers.first?.colorHex == "#8E4EC6")
        #expect(restored.fileBrowsers.first?.title == FileBrowserTab.worktreeTitle)
        #expect(restored.fileBrowserSession(fileBrowser.id)?.currentDirectory.path == docs.path)
        #expect(restored.selectedTerminal?.id == terminal.id)
    }

    @Test("a pane-only session is restored even with no documents saved")
    func paneOnlySessionIsRestored() throws {
        let defaults = scratchDefaults
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let terminal = store.openTerminal(in: root)
        store.saveSession(defaults: defaults)

        let restored = makeStore()
        defer { restored.closeAll() }
        restored.restoreSession(defaults: defaults)

        #expect(restored.documents.isEmpty)
        #expect(restored.terminals.map(\.id) == [terminal.id])
        #expect(restored.selectedTerminal?.id == terminal.id)
    }

    @Test("a legacy view without pane snapshots leaves current panes alone")
    func legacyViewKeepsCurrentPanes() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let existing = store.openTerminal(in: root)
        let documentURL = root.appendingPathComponent("doc.md")
        let view = SavedView(name: "Legacy", paths: [documentURL.path],
                             selectedPath: documentURL.path)

        store.open(view)

        #expect(store.documents.map(\.url.path) == [documentURL.path])
        #expect(store.terminals.map(\.id) == [existing.id])
        #expect(store.selectedDocument?.url.path == documentURL.path)
    }

    @Test("a newly created worktree markdown returns in a saved view")
    func newWorktreeMarkdownRoundTripsThroughSavedView() throws {
        let store = makeStore()
        let savedViews = makeSavedViews()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        store.openFileBrowser(rootURL: root, workUnitID: unitID)
        let document = try #require(try store.openNewMarkdown(in: root, workUnitID: unitID))
        let view = try #require(store.saveCurrentView(named: "New File", into: savedViews))

        let restored = makeStore()
        defer { restored.closeAll() }
        restored.open(view)

        #expect(restored.documents.map(\.url.path) == [document.url.path])
        #expect(restored.documents.first?.workUnitID == unitID)
        #expect(restored.selectedDocument?.url.path == document.url.path)
        #expect(restored.fileBrowsers.first?.workUnitID == unitID)
    }

    @Test("a newly created worktree markdown returns in session restore")
    func newWorktreeMarkdownRoundTripsThroughSession() throws {
        let defaults = scratchDefaults
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        store.openTerminal(in: root, workUnitID: unitID)
        store.openFileBrowser(rootURL: root, workUnitID: unitID)
        let document = try #require(try store.openNewMarkdown(in: root, workUnitID: unitID))
        store.saveSession(defaults: defaults)

        let restored = makeStore()
        defer { restored.closeAll() }
        restored.restoreSession(defaults: defaults)

        #expect(restored.documents.map(\.url.path) == [document.url.path])
        #expect(restored.documents.first?.workUnitID == unitID)
        #expect(restored.selectedDocument?.url.path == document.url.path)
        #expect(restored.terminals.first?.workUnitID == unitID)
        #expect(restored.fileBrowsers.first?.workUnitID == unitID)
    }

    @Test("a new worktree markdown is persisted before the app quits")
    func newWorktreeMarkdownPersistsImmediately() throws {
        let defaults = scratchDefaults
        let store = makeStore(sessionDefaults: defaults)
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        store.openTerminal(in: root, workUnitID: unitID)
        store.openFileBrowser(rootURL: root, workUnitID: unitID)
        let document = try #require(try store.openNewMarkdown(in: root, workUnitID: unitID))

        // A `kill` never reaches applicationWillTerminate, so the snapshot has
        // to be current before any graceful shutdown hook could run.
        #expect(defaults.stringArray(forKey: "savedOpenFilePaths") == [document.url.path])
        #expect(defaults.stringArray(forKey: "savedOpenFileWorkUnitIDs") == [unitID.uuidString])
        #expect(defaults.string(forKey: "savedSelectedFilePath") == document.url.path)
        #expect(defaults.data(forKey: "savedPaneSnapshot") != nil)
    }
}
