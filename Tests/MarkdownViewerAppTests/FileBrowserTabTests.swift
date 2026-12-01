import Foundation
import Testing
@testable import MarkdownViewer

/// Covers file-browser tabs as first-class tabs: their store lifecycle,
/// nesting under work units, nested file opening, pane selection precedence,
/// close fallbacks, ⌘W labels and tab cycling.
@Suite("File browser tabs")
@MainActor
struct FileBrowserTabTests {

    private func makeStore() -> DocumentStore {
        let scratchLabels = FileManager.default.temporaryDirectory
            .appendingPathComponent("file-browser-labels-\(UUID().uuidString).json")
        return DocumentStore(labels: LabelStore(storageURL: scratchLabels))
    }

    private func makeRoot(files: [String] = ["a.md", "b.md", "notes.txt"]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("file-browser-tab-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in files {
            try "# \(name)\n".write(to: root.appendingPathComponent(name),
                                    atomically: true, encoding: .utf8)
        }
        return root
    }

    private func makeURL(_ string: String) -> URL { URL(string: string)! }

    @Test("file browsers open, select and close like other panes")
    func fileBrowserLifecycle() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let browser = store.openFileBrowser(rootURL: root)
        #expect(store.fileBrowsers.map(\.id) == [browser.id])
        #expect(store.selectedFileBrowser?.id == browser.id)
        #expect(store.selectedTerminal == nil)
        #expect(store.selectedBrowser == nil)

        let second = store.openFileBrowser(rootURL: root)
        #expect(store.selectedFileBrowser?.id == second.id)
        store.closeFileBrowser(second.id)
        #expect(store.selectedFileBrowser?.id == browser.id)

        store.closeFileBrowser(browser.id)
        #expect(store.fileBrowsers.isEmpty)
        #expect(store.selectedFileBrowser == nil)
    }

    @Test("file browsers nest under work units")
    func fileBrowsersNestUnderUnits() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        let nested = store.openFileBrowser(rootURL: root, workUnitID: unitID)
        let topLevel = store.openFileBrowser(rootURL: root)

        #expect(nested.workUnitID == unitID)
        #expect(topLevel.workUnitID == nil)
        #expect(store.fileBrowsers(inWorkUnit: unitID).map(\.id) == [nested.id])
        #expect(store.fileBrowsers(inWorkUnit: UUID()).isEmpty)
    }

    @Test("opening selected files nests them under the browser's work unit")
    func openSelectedFilesNestsUnderUnit() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        let browser = store.openFileBrowser(rootURL: root, workUnitID: unitID)
        let session = try #require(store.fileBrowserSession(browser.id))
        let ids = Dictionary(uniqueKeysWithValues: session.entries.map { ($0.name, $0.id) })
        session.updateSelection([
            try #require(ids["a.md"]),
            try #require(ids["b.md"]),
            try #require(ids["notes.txt"])
        ])

        store.openSelectedFiles(inFileBrowser: browser.id)

        #expect(store.documents.count == 3)
        #expect(Set(store.documents.map(\.url.lastPathComponent))
            == Set(["a.md", "b.md", "notes.txt"]))
        #expect(store.documents.allSatisfy { $0.workUnitID == unitID })
        #expect(store.documents(inWorkUnit: unitID).count == 3)
        // Showing the document clears the pane selection, but the browser
        // tab itself survives for the next open.
        #expect(store.selectedFileBrowser == nil)
        #expect(store.fileBrowsers.map(\.id) == [browser.id])
    }

    @Test("opening a file ignores directories and paths outside the root")
    func openFileIsRootScoped() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let outside = root.deletingLastPathComponent()
            .appendingPathComponent("file-browser-outside-\(UUID().uuidString).md")
        try "# Outside\n".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }

        let browser = store.openFileBrowser(rootURL: root)
        store.openFile(outside, inFileBrowser: browser.id)
        store.openFile(root, inFileBrowser: browser.id)
        #expect(store.documents.isEmpty)

        store.openFile(root.appendingPathComponent("a.md"), inFileBrowser: browser.id)
        #expect(store.documents.count == 1)
        #expect(store.documents.first?.url.lastPathComponent == "a.md")
    }

    @Test("pane selection is exclusive across terminals, browsers and file browsers")
    func paneSelectionExclusivity() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let terminal = store.openTerminalTab()
        let fileBrowser = store.openFileBrowser(rootURL: root)
        #expect(store.selectedTerminal == nil)
        #expect(store.selectedFileBrowser?.id == fileBrowser.id)

        let webBrowser = store.openBrowserTab(url: makeURL("https://example.com"))
        #expect(store.selectedFileBrowser == nil)
        #expect(store.selectedBrowser?.id == webBrowser.id)

        store.selectFileBrowser(fileBrowser.id)
        #expect(store.selectedBrowser == nil)
        #expect(store.selectedTerminal == nil)

        store.selectTerminal(terminal.id)
        #expect(store.selectedFileBrowser == nil)
    }

    @Test("closing the last document falls back to an open file browser")
    func closingLastDocumentFallsBackToFileBrowser() throws {
        let store = makeStore()
        let root = try makeRoot()
        let documentURL = root.appendingPathComponent("a.md")
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        store.open(url: documentURL)
        let document = try #require(store.selectedDocument)
        let browser = store.openFileBrowser(rootURL: root)
        store.selectDocument(document.id)
        #expect(store.selectedFileBrowser == nil)

        store.close(document.id)

        #expect(store.documents.isEmpty)
        #expect(store.selectedFileBrowser?.id == browser.id)
    }

    @Test("⌘W closes a visible file browser and ⌘R stays disabled")
    func closeSelectedTargetsFileBrowser() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let browser = store.openFileBrowser(rootURL: root)
        #expect(store.canCloseSelected)
        #expect(store.closeSelectedTitle == "Close File Browser")
        #expect(!store.canRefreshSelected)

        store.closeSelected()

        #expect(store.fileBrowsers.isEmpty)
        #expect(store.selectedFileBrowser == nil)
        #expect(store.canCloseSelected == false)
    }

    @Test("next and previous tab cycle through file browsers after the other tabs")
    func tabCyclingIncludesFileBrowsers() throws {
        let store = makeStore()
        let root = try makeRoot()
        let documentURL = try makeRoot(files: ["doc.md"])
        defer { try? FileManager.default.removeItem(at: root) }
        defer { try? FileManager.default.removeItem(at: documentURL) }
        defer { store.closeAll() }

        store.open(url: documentURL.appendingPathComponent("doc.md"))
        let document = try #require(store.selectedDocument)
        let terminal = store.openTerminalTab()
        let webBrowser = store.openBrowserTab(url: makeURL("https://example.com"))
        let fileBrowser = store.openFileBrowser(rootURL: root)
        #expect(store.selectedFileBrowser?.id == fileBrowser.id)

        store.selectNext()
        #expect(store.selectedDocument?.id == document.id)
        store.selectNext()
        #expect(store.selectedTerminal?.id == terminal.id)
        store.selectNext()
        #expect(store.selectedBrowser?.id == webBrowser.id)
        store.selectNext()
        #expect(store.selectedFileBrowser?.id == fileBrowser.id)
        store.selectPrevious()
        #expect(store.selectedBrowser?.id == webBrowser.id)
    }

    @Test("a new work unit opens both panes with the terminal focused")
    func newWorkUnitPanes() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unit = WorkUnit(sourceURL: makeURL("https://github.com/owner/repo"),
                            kind: .clone,
                            title: "repo",
                            worktreePath: root.path)
        let panes = store.openWorkUnitPanes(for: unit)

        #expect(panes.terminal.workUnitID == unit.id)
        #expect(panes.terminal.title == TerminalTab.worktreeConsoleTitle)
        #expect(panes.fileBrowser.workUnitID == unit.id)
        #expect(panes.fileBrowser.title == FileBrowserTab.worktreeTitle)
        #expect(panes.terminal.workingDirectory.standardizedFileURL
            == unit.worktreeURL.standardizedFileURL)
        #expect(panes.fileBrowser.rootURL.standardizedFileURL
            == unit.worktreeURL.standardizedFileURL)
        #expect(store.terminals.map(\.id) == [panes.terminal.id])
        #expect(store.fileBrowsers.map(\.id) == [panes.fileBrowser.id])
        #expect(store.selectedTerminal?.id == panes.terminal.id)
        #expect(store.selectedFileBrowser == nil)
    }
}
