import Foundation
import MarkdownViewerKit
import Testing
@testable import WorkBench

/// Covers user-assigned tab and group names: renaming and clearing every tab
/// kind, shell/page title updates underneath a custom name, saved-view and
/// session persistence, and legacy snapshots that predate custom names.
@Suite("Sidebar titles")
@MainActor
struct SidebarTitleTests {

    private func makeStore(sessionDefaults: UserDefaults? = nil) -> DocumentStore {
        let scratchLabels = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidebar-title-labels-\(UUID().uuidString).json")
        return DocumentStore(sessionDefaults: sessionDefaults,
                             labels: LabelStore(storageURL: scratchLabels))
    }

    private func makeSavedViews() -> SavedViewStore {
        SavedViewStore(storageURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("sidebar-title-views-\(UUID().uuidString).json"))
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidebar-titles-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "# Doc\n".write(to: root.appendingPathComponent("doc.md"),
                            atomically: true, encoding: .utf8)
        return root
    }

    private func makeURL(_ string: String) -> URL { URL(string: string)! }

    @Test("every tab kind can be renamed and cleared back to its derived name")
    func tabsRenameAndClear() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        store.open(url: root.appendingPathComponent("doc.md"))
        let document = try #require(store.documents.first)
        let terminal = store.openTerminal(in: root)
        let browser = store.openBrowserTab(url: makeURL("https://example.com/docs"))
        let fileBrowser = store.openFileBrowser(rootURL: root)

        let derivedFileBrowserTitle = fileBrowser.title
        #expect(document.title == "doc")
        #expect(terminal.title == root.lastPathComponent)
        #expect(browser.title == "example.com")

        store.renameDocument(document.id, to: "  Design Notes  ")
        store.renameTerminal(terminal.id, to: "Build")
        store.renameBrowser(browser.id, to: "API Docs")
        store.renameFileBrowser(fileBrowser.id, to: "Project Files")

        #expect(store.documents.first?.title == "Design Notes")
        #expect(store.documents.first?.customTitle == "Design Notes")
        #expect(store.terminals.first?.title == "Build")
        #expect(store.browsers.first?.title == "API Docs")
        #expect(store.fileBrowsers.first?.title == "Project Files")

        // The document rename is a display name only: the file keeps its name.
        #expect(store.documents.first?.fileName == "doc.md")
        #expect(store.documents.first?.url.lastPathComponent == "doc.md")

        // Blank and whitespace-only input restore the derived name.
        store.renameDocument(document.id, to: "   ")
        store.renameTerminal(terminal.id, to: "")
        store.renameBrowser(browser.id, to: "\n")
        store.renameFileBrowser(fileBrowser.id, to: "")

        #expect(store.documents.first?.title == "doc")
        #expect(store.documents.first?.customTitle == nil)
        #expect(store.terminals.first?.title == root.lastPathComponent)
        #expect(store.browsers.first?.title == "example.com")
        #expect(store.fileBrowsers.first?.title == derivedFileBrowserTitle)
    }

    @Test("renaming an unknown tab id changes nothing")
    func unknownIDsAreIgnored() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        store.open(url: root.appendingPathComponent("doc.md"))
        let unknown = UUID()
        store.renameDocument(unknown, to: "Ghost")
        store.renameTerminal(unknown, to: "Ghost")
        store.renameBrowser(unknown, to: "Ghost")
        store.renameFileBrowser(unknown, to: "Ghost")

        #expect(store.documents.first?.title == "doc")
        #expect(store.terminals.isEmpty)
        #expect(store.browsers.isEmpty)
        #expect(store.fileBrowsers.isEmpty)
    }

    @Test("reported shell and page titles keep updating beneath a custom name")
    func reportedTitlesStayCurrent() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let terminal = store.openTerminal(in: root)
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        store.renameTerminal(terminal.id, to: "Build")
        store.renameBrowser(browser.id, to: "API Docs")

        store.updateTerminalTitle(terminal.id, title: "make test")
        store.updateBrowserTitle(browser.id, title: "Example Domain")

        // The custom name wins, but the latest reported title is kept ready.
        #expect(store.terminals.first?.title == "Build")
        #expect(store.terminals.first?.reportedTitle == "make test")
        #expect(store.browsers.first?.title == "API Docs")
        #expect(store.browsers.first?.reportedTitle == "Example Domain")

        // Clearing the name reveals the most recent reported title.
        store.renameTerminal(terminal.id, to: "")
        store.renameBrowser(browser.id, to: "")
        #expect(store.terminals.first?.title == "make test")
        #expect(store.browsers.first?.title == "Example Domain")
    }

    @Test("a worktree console keeps ignoring shell titles when renamed")
    func fixedTerminalKeepsCustomName() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        let terminal = store.openTerminal(in: root, workUnitID: unitID)
        #expect(terminal.usesFixedTitle)

        store.renameTerminal(terminal.id, to: "Review Shell")
        store.updateTerminalTitle(terminal.id, title: "zsh")

        #expect(store.terminals.first?.title == "Review Shell")
        #expect(store.terminals.first?.reportedTitle == TerminalTab.worktreeConsoleTitle)
    }

    @Test("each row renames exactly its owning tab or group")
    func rowsRouteRenames() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }
        let reviews = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidebar-title-routing-\(UUID().uuidString)",
                                    isDirectory: true)
            .appendingPathComponent("Reviews", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: reviews.deletingLastPathComponent()) }
        let workUnits = WorkUnitStore(reviewsDirectory: reviews, git: { _, _ in "" })

        store.open(url: root.appendingPathComponent("doc.md"))
        let document = try #require(store.documents.first)
        let terminal = store.openTerminal(in: root)
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        let fileBrowser = store.openFileBrowser(rootURL: root)
        let group = try workUnits.createGroup(title: "Release")

        SidebarItem.open(document, []).applyTitle("Notes", store: store, workUnits: workUnits)
        SidebarItem.terminal(terminal).applyTitle("Shell", store: store, workUnits: workUnits)
        SidebarItem.browser(browser).applyTitle("Docs", store: store, workUnits: workUnits)
        SidebarItem.fileBrowser(fileBrowser).applyTitle("Files", store: store, workUnits: workUnits)
        SidebarItem.workUnit(group).applyTitle(" Release 2 ", store: store, workUnits: workUnits)

        #expect(store.documents.first?.title == "Notes")
        #expect(store.terminals.first?.title == "Shell")
        #expect(store.browsers.first?.title == "Docs")
        #expect(store.fileBrowsers.first?.title == "Files")
        #expect(workUnits.unit(group.id)?.title == "Release 2")

        // A group has no derived name, so blank input leaves its title alone.
        SidebarItem.workUnit(group).applyTitle("  ", store: store, workUnits: workUnits)
        #expect(workUnits.unit(group.id)?.title == "Release 2")
        #expect(SidebarItem.workUnit(group).canRename)
    }

    @Test("only rows that name a tab or group offer Rename")
    func renameableRows() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let document = OpenDocument(url: root.appendingPathComponent("doc.md"),
                                    markdown: "# Doc",
                                    html: "")
        let unit = WorkUnit(title: "Release")
        let file = LabeledFile(path: root.appendingPathComponent("other.md").path,
                               labels: [])

        #expect(SidebarItem.open(document, []).canRename)
        #expect(SidebarItem.terminal(TerminalTab(workingDirectory: root)).canRename)
        #expect(SidebarItem.browser(BrowserTab(url: makeURL("https://example.com"))).canRename)
        #expect(SidebarItem.fileBrowser(FileBrowserTab(rootURL: root)).canRename)
        #expect(SidebarItem.workUnit(unit).canRename)

        // The Discuss row is a fixed role label for its group, and a search
        // result has no tab to name.
        #expect(!SidebarItem.groupChat(unit).canRename)
        #expect(!SidebarItem.result(file).canRename)
    }

    @Test("sidebar search matches a custom name")
    func searchMatchesCustomNames() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let terminal = store.openTerminal(in: root)
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        let fileBrowser = store.openFileBrowser(rootURL: root)
        store.renameTerminal(terminal.id, to: "Deploy watch")
        store.renameBrowser(browser.id, to: "Release board")
        store.renameFileBrowser(fileBrowser.id, to: "Design assets")

        #expect(SidebarItem.terminals(matchingQuery: "deploy", in: store.terminals)
            .map(\.id) == [terminal.id])
        #expect(SidebarItem.browsers(matchingQuery: "release board", in: store.browsers)
            .map(\.id) == [browser.id])
        #expect(SidebarItem.fileBrowsers(matchingQuery: "design", in: store.fileBrowsers)
            .map(\.id) == [fileBrowser.id])
    }

    @Test("a renamed group survives reopening and still matches searches")
    func groupRenamePersists() throws {
        let reviews = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidebar-title-units-\(UUID().uuidString)",
                                    isDirectory: true)
            .appendingPathComponent("Reviews", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: reviews.deletingLastPathComponent()) }

        let store = WorkUnitStore(reviewsDirectory: reviews, git: { _, _ in "" })
        let unit = try store.createGroup(title: "Draft")
        store.rename(unit.id, to: "  Sprint 42  ")
        #expect(store.units.first?.title == "Sprint 42")

        let reopened = WorkUnitStore(reviewsDirectory: reviews, git: { _, _ in "" })
        #expect(reopened.units.first?.title == "Sprint 42")
        #expect(SidebarItem.workUnits(matchingQuery: "sprint",
                                      in: reopened.units,
                                      labelNamesByID: [:]).map(\.id) == [unit.id])
    }

    @Test("custom names survive a saved-view round trip")
    func savedViewRoundTrip() throws {
        let store = makeStore()
        let savedViews = makeSavedViews()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        store.open(url: root.appendingPathComponent("doc.md"), workUnitID: unitID)
        let document = try #require(store.documents.first)
        let terminal = store.openTerminal(in: root, workUnitID: unitID)
        let browser = store.openBrowserTab(url: makeURL("https://example.com/pr/1"),
                                           workUnitID: unitID)
        let fileBrowser = store.openFileBrowser(rootURL: root, workUnitID: unitID)
        store.renameDocument(document.id, to: "Review Notes")
        store.renameTerminal(terminal.id, to: "Review Shell")
        store.renameBrowser(browser.id, to: "Pull Request")
        store.renameFileBrowser(fileBrowser.id, to: "Worktree Files (mine)")

        let view = try #require(store.saveCurrentView(named: "Named", into: savedViews))
        #expect(view.titles == ["Review Notes"])
        #expect(view.terminals?.first?.customTitle == "Review Shell")
        #expect(view.terminals?.first?.title == TerminalTab.worktreeConsoleTitle)
        #expect(view.webBrowsers?.first?.customTitle == "Pull Request")
        #expect(view.fileBrowsers?.first?.customTitle == "Worktree Files (mine)")

        store.closeAll()
        store.open(view)

        #expect(store.documents.first?.title == "Review Notes")
        #expect(store.terminals.first?.title == "Review Shell")
        #expect(store.browsers.first?.title == "Pull Request")
        #expect(store.fileBrowsers.first?.title == "Worktree Files (mine)")
    }

    @Test("custom names survive session restore")
    func sessionRoundTrip() throws {
        let defaults = makeScratchDefaults()
        let store = makeStore(sessionDefaults: defaults)
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        store.open(url: root.appendingPathComponent("doc.md"))
        let document = try #require(store.documents.first)
        let terminal = store.openTerminal(in: root)
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        let fileBrowser = store.openFileBrowser(rootURL: root)
        store.renameDocument(document.id, to: "Session Notes")
        store.renameTerminal(terminal.id, to: "Session Shell")
        store.renameBrowser(browser.id, to: "Session Docs")
        store.renameFileBrowser(fileBrowser.id, to: "Session Files")
        store.saveSession(defaults: defaults)

        let restored = makeStore()
        defer { restored.closeAll() }
        restored.restoreSession(defaults: defaults)

        #expect(restored.documents.first?.title == "Session Notes")
        #expect(restored.terminals.first?.title == "Session Shell")
        #expect(restored.browsers.first?.title == "Session Docs")
        #expect(restored.fileBrowsers.first?.title == "Session Files")
    }

    @Test("views and pane snapshots saved before custom names still decode")
    func legacySnapshotsDecode() throws {
        let unit = SavedTerminal(id: UUID(), directory: "/tmp", title: "zsh")
        let browser = SavedWebBrowser(id: UUID(), url: "https://example.com")
        let fileBrowser = SavedFileBrowser(id: UUID(), root: "/tmp")
        let view = SavedView(
            name: "Legacy",
            paths: ["/tmp/doc.md"],
            colors: [nil],
            titles: ["Old Name"],
            selectedPath: "/tmp/doc.md",
            terminals: [unit],
            webBrowsers: [browser],
            fileBrowsers: [fileBrowser])

        func removing(_ key: String, from value: some Encodable) throws -> Data {
            let data = try JSONEncoder().encode(value)
            var object = try #require(
                JSONSerialization.jsonObject(with: data) as? [String: Any])
            object.removeValue(forKey: key)
            return try JSONSerialization.data(withJSONObject: object)
        }

        let decodedView = try JSONDecoder().decode(
            SavedView.self, from: removing("titles", from: view))
        #expect(decodedView.titles == nil)
        #expect(decodedView.terminals?.first?.customTitle == nil)
        #expect(decodedView.webBrowsers?.first?.customTitle == nil)
        #expect(decodedView.fileBrowsers?.first?.customTitle == nil)

        let paneSnapshot = SavedPaneSnapshot(terminals: [unit],
                                             webBrowsers: [browser],
                                             fileBrowsers: [fileBrowser])
        let legacySnapshot = try JSONDecoder().decode(
            SavedPaneSnapshot.self, from: removing("customTitle", from: paneSnapshot))
        #expect(legacySnapshot.terminals.first?.title == "zsh")
        #expect(legacySnapshot.terminals.first?.customTitle == nil)
    }
}
