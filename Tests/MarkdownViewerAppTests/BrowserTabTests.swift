import Foundation
import Testing
import WebKit
@testable import MarkdownViewer

/// Covers the embedded browser tabs: lifecycle and selection, the nesting
/// rule for links opened from documents, the "New Markdown in Worktree"
/// file creation, and the session cache behind the pane.
@Suite("Browser tabs")
@MainActor
struct BrowserTabTests {

    /// Makes a temporary Markdown file the tests can open.
    private func makeTempFile(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-tests-\(UUID().uuidString).md")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// An isolated store per test, mirroring the fixture pattern the other
    /// suites use, so no test touches the shared singleton. Opening a
    /// document registers it with the label store, so the registry persists
    /// to a scratch file instead of the real labels.json.
    private func makeStore() -> DocumentStore {
        let scratchLabels = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-tests-labels-\(UUID().uuidString).json")
        return DocumentStore(labels: LabelStore(storageURL: scratchLabels))
    }

    private func makeURL(_ string: String) -> URL {
        URL(string: string)!
    }

    @Test("browser address input accepts web URLs and bare domains")
    func addressInputNormalizesWebURLs() {
        #expect(BrowserSession.normalizedURL(from: "  example.com/docs  ")?.absoluteString
            == "https://example.com/docs")
        #expect(BrowserSession.normalizedURL(from: "http://localhost:3000/health")?.absoluteString
            == "http://localhost:3000/health")
        #expect(BrowserSession.normalizedURL(from: "https://github.com/owner/repo/pull/12")?.absoluteString
            == "https://github.com/owner/repo/pull/12")
    }

    @Test("browser address input rejects non-web schemes and empty input")
    func addressInputRejectsInvalidValues() {
        #expect(BrowserSession.normalizedURL(from: "") == nil)
        #expect(BrowserSession.normalizedURL(from: "   ") == nil)
        #expect(BrowserSession.normalizedURL(from: "https://") == nil)
        #expect(BrowserSession.normalizedURL(from: "ftp://example.com/file") == nil)
        #expect(BrowserSession.normalizedURL(from: "file:///etc/passwd") == nil)
        #expect(BrowserSession.normalizedURL(from: "about:blank") == nil)
    }

    @Test("browser tabs open as panes and close cleanly")
    func browserLifecycle() throws {
        let store = makeStore()
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        let document = try #require(store.selectedDocument)

        // The browser takes the detail column without disturbing open
        // documents — the document survives for the chat panel, exactly as
        // it does behind a terminal.
        let browser = store.openBrowserTab(url: makeURL("https://github.com/owner/repo/pull/1"))
        #expect(store.selectedBrowser?.id == browser.id)
        #expect(store.selectedTerminal == nil)
        #expect(store.selectedDocument?.id == document.id)
        #expect(store.browsers.map(\.id) == [browser.id])

        // A second browser coexists with the first.
        let second = store.openBrowserTab(url: makeURL("https://example.com/page"))
        #expect(store.browsers.map(\.id) == [browser.id, second.id])
        #expect(store.selectedBrowser?.id == second.id)

        // Closing the visible browser returns to the document view.
        store.closeBrowser(second.id)
        #expect(store.selectedBrowser == nil)
        #expect(store.selectedDocument?.id == document.id)
        #expect(!store.browsers.contains { $0.id == second.id })
        #expect(store.canRefreshSelected)
    }

    @Test("closing a browser with no document open falls back to a sibling browser")
    func fallbackToSiblingBrowser() {
        let store = makeStore()
        defer { store.closeAll() }

        let first = store.openBrowserTab(url: makeURL("https://example.com"))
        let second = store.openBrowserTab(url: makeURL("https://example.com/about"))
        #expect(store.selectedBrowser?.id == second.id)

        store.closeBrowser(second.id)

        #expect(store.selectedBrowser?.id == first.id)
        #expect(store.browsers.map(\.id) == [first.id])
    }

    @Test("closing the last browser with no document falls back to an open terminal")
    func closingLastBrowserFallsBackToTerminal() {
        let store = makeStore()
        defer { store.closeAll() }

        let terminal = store.openTerminalTab()
        // Opening the browser takes the column from the terminal.
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        #expect(store.selectedBrowser?.id == browser.id)
        #expect(store.selectedTerminal == nil)

        store.closeBrowser(browser.id)

        // With no documents or sibling browsers, the open terminal takes
        // the column back instead of leaving it blank.
        #expect(store.selectedBrowser == nil)
        #expect(store.selectedTerminal?.id == terminal.id)
    }

    @Test("closing the last terminal with no document falls back to an open browser")
    func closingLastTerminalFallsBackToBrowser() {
        let store = makeStore()
        defer { store.closeAll() }

        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        let terminal = store.openTerminalTab()
        #expect(store.selectedTerminal?.id == terminal.id)
        #expect(store.selectedBrowser == nil)

        store.closeTerminal(terminal.id)

        // With no documents or sibling terminals, the open browser takes
        // the column back instead of leaving it blank.
        #expect(store.selectedTerminal == nil)
        #expect(store.selectedBrowser?.id == browser.id)
    }

    @Test("closing the last document falls back to an open browser")
    func fallbackToBrowserAfterLastDocument() throws {
        let store = makeStore()
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        let document = try #require(store.selectedDocument)
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        store.selectDocument(document.id)
        #expect(store.selectedBrowser == nil)

        store.close(document.id)

        #expect(store.documents.isEmpty)
        #expect(store.selectedDocument == nil)
        #expect(store.selectedBrowser?.id == browser.id)
    }

    @Test("the terminal and browser panes hand the column to each other")
    func paneSelectionExclusivity() throws {
        let store = makeStore()
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        let document = try #require(store.selectedDocument)
        let terminal = store.openTerminalTab()
        #expect(store.selectedTerminal?.id == terminal.id)

        // Opening and selecting a browser takes the column from a visible
        // terminal; opening a terminal takes it back.
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        #expect(store.selectedTerminal == nil)
        #expect(store.selectedBrowser?.id == browser.id)

        store.selectTerminal(terminal.id)
        #expect(store.selectedBrowser == nil)

        store.selectBrowser(browser.id)
        #expect(store.selectedTerminal == nil)

        // Selecting a document takes the column from both panes.
        store.selectDocument(document.id)
        #expect(store.selectedTerminal == nil)
        #expect(store.selectedBrowser == nil)
        #expect(store.selectedDocument?.id == document.id)

        // Opening a terminal while a browser is visible hands the column
        // to the terminal.
        store.selectBrowser(browser.id)
        _ = store.openTerminalTab()
        #expect(store.selectedBrowser == nil)
        #expect(store.selectedTerminal != nil)
    }

    @Test("closing the last document keeps a visible browser in front of open terminals")
    func closingLastDocumentDoesNotDisplaceVisibleBrowser() throws {
        let store = makeStore()
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        let document = try #require(store.selectedDocument)
        _ = store.openTerminalTab()
        // Opening the browser takes the column from the terminal; the
        // document stays selected behind it.
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        #expect(store.selectedBrowser?.id == browser.id)
        #expect(store.selectedTerminal == nil)

        store.close(document.id)

        // The terminal fallback must not displace the visible browser, and
        // only one pane selection may be set.
        #expect(store.documents.isEmpty)
        #expect(store.selectedBrowser?.id == browser.id)
        #expect(store.selectedTerminal == nil)
    }

    @Test("closing all documents keeps a visible browser in front of open terminals")
    func closingAllDocumentsDoesNotDisplaceVisibleBrowser() throws {
        let store = makeStore()
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        _ = store.openTerminalTab()
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        #expect(store.selectedBrowser?.id == browser.id)

        store.closeAllDocuments()

        #expect(store.documents.isEmpty)
        #expect(store.selectedBrowser?.id == browser.id)
        #expect(store.selectedTerminal == nil)
    }

    @Test("browser tabs nest under review work units")
    func browsersNestUnderUnit() {
        let store = makeStore()
        let workUnitID = UUID()
        defer { store.closeAll() }

        let nested = store.openBrowserTab(url: makeURL("https://github.com/owner/repo/pull/1"),
                                           workUnitID: workUnitID)
        let topLevel = store.openBrowserTab(url: makeURL("https://example.com"))

        #expect(nested.workUnitID == workUnitID)
        #expect(topLevel.workUnitID == nil)
        #expect(store.browsers.map(\.id) == [nested.id, topLevel.id])
        #expect(store.browsers(inWorkUnit: workUnitID).map(\.id) == [nested.id])
        #expect(store.browsers(inWorkUnit: UUID()).isEmpty)
    }

    @Test("web links from a document open as browser tabs nested under its unit")
    func linkFromNestedDocumentNestsUnderItsUnit() throws {
        let store = makeStore()
        let workUnitID = UUID()
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url, workUnitID: workUnitID)
        let document = try #require(store.selectedDocument)
        #expect(document.workUnitID == workUnitID)

        store.openBrowserTab(forLink: makeURL("https://example.com/page"), from: document)

        #expect(store.browsers.count == 1)
        #expect(store.browsers[0].url == makeURL("https://example.com/page"))
        #expect(store.browsers[0].workUnitID == workUnitID)
        #expect(store.selectedBrowser?.id == store.browsers[0].id)
    }

    @Test("web links from an unnested document open as top-level browser tabs")
    func linkFromTopLevelDocumentOpensTopLevel() throws {
        let store = makeStore()
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        let document = try #require(store.selectedDocument)

        // A selected document clears the work-unit selection, so a link
        // from an unnested doc has no nest to open under — the tab is
        // top-level, still in-app rather than an external browser.
        store.openBrowserTab(forLink: makeURL("http://example.com/insecure"), from: document)

        #expect(store.browsers.count == 1)
        #expect(store.browsers[0].workUnitID == nil)
    }

    @Test("links the browser cannot show still go to the system handler")
    func nonWebLinksGoToSystemHandler() throws {
        var openedExternally: [URL] = []
        let store = DocumentStore(openExternalURL: { url in openedExternally.append(url) },
                                  labels: LabelStore(storageURL: FileManager.default.temporaryDirectory
                                      .appendingPathComponent("browser-tests-labels-\(UUID().uuidString).json")))
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        let document = try #require(store.selectedDocument)

        store.openBrowserTab(forLink: makeURL("mailto:someone@example.com"), from: document)

        #expect(openedExternally == [makeURL("mailto:someone@example.com")])
        #expect(store.browsers.isEmpty)
        #expect(store.selectedBrowser == nil)
    }

    @Test("links in unknown schemes fail closed instead of launching a handler")
    func unknownLinkSchemesFailClosed() throws {
        var openedExternally: [URL] = []
        let store = DocumentStore(openExternalURL: { url in openedExternally.append(url) },
                                  labels: LabelStore(storageURL: FileManager.default.temporaryDirectory
                                      .appendingPathComponent("browser-tests-labels-\(UUID().uuidString).json")))
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        let document = try #require(store.selectedDocument)

        // Neither an app scheme that could encode actions in its
        // parameters, nor a file path, reaches the system handler or
        // opens a pane — the document may be untrusted Markdown.
        store.openBrowserTab(forLink: makeURL("ssh://git@example.com/repo"), from: document)
        store.openBrowserTab(forLink: makeURL("file:///etc/hosts"), from: document)

        #expect(openedExternally.isEmpty)
        #expect(store.browsers.isEmpty)
        #expect(store.selectedBrowser == nil)
    }

    @Test("the browser pane's navigation policy routes by scheme and click")
    func navigationPolicyRoutesByScheme() {
        // Web pages, and the blank pages the session itself loads, stay
        // in the pane.
        #expect(BrowserSession.routing(for: URL(string: "https://example.com"),
                                       navigationType: .linkActivated) == .load)
        #expect(BrowserSession.routing(for: URL(string: "http://example.com"),
                                       navigationType: .other) == .load)
        #expect(BrowserSession.routing(for: URL(string: "about:blank"),
                                       navigationType: .other) == .load)
        // A user click on a mailto link reaches the system handler; the
        // same URL without a click (a redirect, say) does not.
        #expect(BrowserSession.routing(for: URL(string: "mailto:someone@example.com"),
                                       navigationType: .linkActivated)
            == .handOff(URL(string: "mailto:someone@example.com")!))
        #expect(BrowserSession.routing(for: URL(string: "mailto:someone@example.com"),
                                       navigationType: .other) == .cancel)
        // Every other scheme fails closed, whatever launched it.
        #expect(BrowserSession.routing(for: URL(string: "ssh://git@example.com/repo"),
                                       navigationType: .linkActivated) == .cancel)
        #expect(BrowserSession.routing(for: URL(string: "file:///etc/hosts"),
                                       navigationType: .linkActivated) == .cancel)
        #expect(BrowserSession.routing(for: nil,
                                       navigationType: .linkActivated) == .cancel)
    }

    @Test("the store's external-opener seam reaches browser-pane mailto links")
    func externalOpenerSeamForwardsToSessions() throws {
        var openedExternally: [URL] = []
        let store = DocumentStore(openExternalURL: { url in openedExternally.append(url) },
                                  labels: LabelStore(storageURL: FileManager.default.temporaryDirectory
                                      .appendingPathComponent("browser-tests-labels-\(UUID().uuidString).json")))
        defer { store.closeAll() }

        // The default session factory must forward the store's injected
        // opener, so an injected opener intercepts pane links the same way
        // it intercepts document links.
        let browser = store.openBrowserTab(url: makeURL("about:blank"))
        let session = try #require(store.browserSession(browser.id))
        session.openExternalURL(makeURL("mailto:someone@example.com"))

        #expect(openedExternally == [makeURL("mailto:someone@example.com")])
    }

    @Test("new markdown files are created in the worktree and nest under the unit")
    func newMarkdownNestsUnderUnit() throws {
        let store = makeStore()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-tests-dir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { store.closeAll() }

        let workUnitID = UUID()
        let document = try #require(try store.openNewMarkdown(in: directory, workUnitID: workUnitID))

        #expect(document.url.lastPathComponent == "Untitled.md")
        #expect(FileManager.default.fileExists(atPath: document.url.path))
        #expect(document.workUnitID == workUnitID)
        #expect(store.documents(inWorkUnit: workUnitID).map(\.id) == [document.id])
        #expect(store.selectedDocument?.id == document.id)

        // A second file never collides with the first.
        let second = try #require(try store.openNewMarkdown(in: directory, workUnitID: workUnitID))
        #expect(second.url.lastPathComponent == "Untitled 2.md")
        #expect(store.documents(inWorkUnit: workUnitID).count == 2)
    }

    @Test("creating a markdown file in a missing directory reports the failure")
    func newMarkdownFailureIsReported() {
        let store = makeStore()
        defer { store.closeAll() }

        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-tests-missing-\(UUID().uuidString)", isDirectory: true)

        #expect(throws: Error.self) {
            _ = try store.openNewMarkdown(in: missing)
        }
        #expect(store.documents.isEmpty)
    }

    @Test("a new terminal follows the visible browser tab's work unit")
    func newTerminalFollowsVisibleBrowserUnit() async throws {
        let store = makeStore()
        defer { store.closeAll() }

        // A git runner that fakes the clone by creating the directories
        // the real one would, so createReview records a unit without the
        // network. The reviews folder sits inside its own UUID-scoped
        // parent, mirroring WorkUnitFixture: the store writes reviews.json
        // next to the reviews folder, and the cleanup removes only that
        // parent — never the shared temporary directory itself, which the
        // concurrently running tests keep their scratch state in.
        let reviewsRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-tests-units-\(UUID().uuidString)", isDirectory: true)
        let reviews = reviewsRoot.appendingPathComponent("Reviews", isDirectory: true)
        let workUnits = WorkUnitStore(reviewsDirectory: reviews, git: { arguments, _ in
            if arguments.first == "clone" {
                let repository = URL(fileURLWithPath: arguments[4])
                try? FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
                try? FileManager.default.createDirectory(
                    at: repository.deletingLastPathComponent()
                        .appendingPathComponent("worktree", isDirectory: true),
                    withIntermediateDirectories: true)
            }
            return ""
        })
        defer { try? FileManager.default.removeItem(at: reviewsRoot) }

        let unit = try await workUnits.createReview(
            prURLString: "https://github.com/owner/repo/pull/12", issueReference: nil)
        // Selecting a browser tab is what clears the work-unit selection
        // in the app; the store-level test reproduces that state directly.
        workUnits.deselect()
        store.openBrowserTab(url: makeURL("https://github.com/owner/repo/pull/12"),
                             workUnitID: unit.id)

        let terminal = store.openTerminalInActiveWorkUnit(workUnits: workUnits)

        #expect(terminal.workUnitID == unit.id)
        #expect(terminal.workingDirectory == unit.worktreeURL)
        #expect(store.newTerminalHelp(workUnits: workUnits)
            == "Open a terminal tab in the \(unit.title) worktree")
    }

    @Test("a saved session restores each document's work-unit nesting")
    func sessionRestoreKeepsNesting() throws {
        let defaults = makeScratchDefaults()
        let store = makeStore()
        let nested = try makeTempFile("# Nested")
        let topLevel = try makeTempFile("# Top")
        defer { try? FileManager.default.removeItem(at: nested) }
        defer { try? FileManager.default.removeItem(at: topLevel) }
        defer { store.closeAll() }

        let workUnitID = UUID()
        store.open(url: nested, workUnitID: workUnitID)
        store.open(url: topLevel)
        store.saveSession(defaults: defaults)

        let restored = makeStore()
        defer { restored.closeAll() }
        restored.restoreSession(defaults: defaults)

        #expect(restored.documents.count == 2)
        #expect(restored.documents.first { $0.url.path == nested.path }?.workUnitID == workUnitID)
        #expect(restored.documents.first { $0.url.path == topLevel.path }?.workUnitID == nil)
        #expect(restored.selectedDocument?.url.path == topLevel.path)
    }

    @Test("a saved view restores each document's work-unit nesting")
    func savedViewRestoreKeepsNesting() throws {
        let store = makeStore()
        let nested = try makeTempFile("# Nested")
        let topLevel = try makeTempFile("# Top")
        defer { try? FileManager.default.removeItem(at: nested) }
        defer { try? FileManager.default.removeItem(at: topLevel) }
        defer { store.closeAll() }

        let workUnitID = UUID()
        store.open(url: nested, workUnitID: workUnitID)
        store.open(url: topLevel)

        let view = SavedView(name: "Snapshot",
                             paths: [nested.path, topLevel.path],
                             workUnitIDs: [workUnitID.uuidString, nil],
                             selectedPath: nested.path)
        store.open(view)

        #expect(store.documents.count == 2)
        #expect(store.documents.first { $0.url.path == nested.path }?.workUnitID == workUnitID)
        #expect(store.documents.first { $0.url.path == topLevel.path }?.workUnitID == nil)
        #expect(store.selectedDocument?.url.path == nested.path)
    }

    @Test("snapshots saved before nesting existed restore as top-level tabs")
    func legacySnapshotsDecodeWithoutNesting() throws {
        let storageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-tests-views-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: storageURL) }

        // The JSON shape saved before work-unit nesting existed, with no
        // workUnitIDs key at all.
        try """
        [{"id":"6E7F8A90-1C2B-4D3E-9A8B-7C6D5E4F3B21","name":"Old","paths":["/tmp/a.md"],"selectedPath":"/tmp/a.md"}]
        """.write(to: storageURL, atomically: true, encoding: .utf8)

        let savedViews = SavedViewStore(storageURL: storageURL)

        #expect(savedViews.views.count == 1)
        #expect(savedViews.views[0].name == "Old")
        #expect(savedViews.views[0].workUnitIDs == nil)
    }

    @Test("next and previous tab cycle through documents, terminals and browsers")
    func tabCycling() throws {
        let store = makeStore()
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        let document = try #require(store.selectedDocument)
        let terminal = store.openTerminalTab()
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        #expect(store.selectedBrowser?.id == browser.id)

        // Documents come first in the open order, then terminals, then
        // browsers.
        store.selectNext()
        #expect(store.selectedDocument?.id == document.id)
        store.selectNext()
        #expect(store.selectedTerminal?.id == terminal.id)
        store.selectNext()
        #expect(store.selectedBrowser?.id == browser.id)

        // Wrap around both ways, through the whole mix.
        store.selectNext()
        #expect(store.selectedDocument?.id == document.id)
        store.selectPrevious()
        #expect(store.selectedBrowser?.id == browser.id)
        store.selectPrevious()
        #expect(store.selectedTerminal?.id == terminal.id)
    }

    @Test("close selected closes the visible browser first")
    func closeSelectedPrefersBrowser() throws {
        let store = makeStore()
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        let document = try #require(store.selectedDocument)
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        #expect(store.canCloseSelected)
        #expect(store.closeSelectedTitle == "Close Browser")

        store.closeSelected()

        #expect(store.browsers.isEmpty)
        #expect(store.selectedBrowser == nil)
        #expect(store.selectedDocument?.id == document.id)
        #expect(store.closeSelectedTitle == "Close Tab")
    }

    @Test("⌘R is disabled while a browser tab is visible")
    func canRefreshSelectedDisablesWhileBrowserVisible() throws {
        let store = makeStore()
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        #expect(store.canRefreshSelected)

        store.openBrowserTab(url: makeURL("https://example.com"))

        // The visible browser hides the document ⌘R would reload, but ⌘W
        // still has the browser to close.
        #expect(!store.canRefreshSelected)
        #expect(store.canCloseSelected)
    }

    @Test("selecting an unknown browser id is ignored")
    func selectingUnknownBrowserIsIgnored() throws {
        let store = makeStore()
        let url = try makeTempFile("# Doc")
        defer { try? FileManager.default.removeItem(at: url) }
        defer { store.closeAll() }

        store.open(url: url)
        let terminal = store.openTerminalTab()
        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        store.selectTerminal(terminal.id)
        #expect(store.selectedBrowser == nil)

        // An id that is not an open browser changes nothing — most
        // importantly, it must not clear the visible terminal.
        store.selectBrowser(UUID())

        #expect(store.selectedBrowser == nil)
        #expect(store.selectedTerminal?.id == terminal.id)
        #expect(store.browsers.map(\.id) == [browser.id])
    }

    @Test("close all clears browsers alongside documents and terminals")
    func closeAllClearsBrowsers() {
        let store = makeStore()

        store.openBrowserTab(url: makeURL("https://example.com"))
        store.openBrowserTab(url: makeURL("https://example.com/about"))
        #expect(store.browsers.count == 2)

        store.closeAll()

        #expect(store.browsers.isEmpty)
        #expect(store.selectedBrowser == nil)
        #expect(store.canCloseSelected == false)
    }

    @Test("browser sessions are created once per tab and dropped on close")
    func browserSessionReuse() {
        var created = 0
        let store = DocumentStore(
            browserSessionFactory: { tab, onTitleChange in
                created += 1
                // A blank page keeps the test off the network.
                return BrowserSession(url: URL(string: "about:blank")!,
                                      initialTitle: tab.title,
                                      onTitleChange: onTitleChange)
            },
            labels: LabelStore(storageURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("browser-tests-labels-\(UUID().uuidString).json")))
        defer { store.closeAll() }

        // An id that is not an open tab has no session.
        #expect(store.browserSession(UUID()) == nil)

        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        let first = store.browserSession(browser.id)
        let second = store.browserSession(browser.id)

        #expect(first === second)
        #expect(created == 1)

        // Closing the tab drops its session; a fresh tab gets a fresh one.
        store.closeBrowser(browser.id)
        #expect(store.browserSession(browser.id) == nil)
        let reopened = store.openBrowserTab(url: makeURL("https://example.com"))
        _ = store.browserSession(reopened.id)
        #expect(created == 2)
    }

    @Test("page title updates stream back into the browser tab list")
    func titleChangeStreamsIntoTabList() {
        var captured: (@MainActor (String) -> Void)?
        let store = DocumentStore(
            browserSessionFactory: { _, onTitleChange in
                captured = onTitleChange
                return BrowserSession(url: URL(string: "about:blank")!,
                                      initialTitle: "Loading",
                                      onTitleChange: onTitleChange)
            },
            labels: LabelStore(storageURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("browser-tests-labels-\(UUID().uuidString).json")))
        defer { store.closeAll() }

        let browser = store.openBrowserTab(url: makeURL("https://example.com"))
        _ = store.browserSession(browser.id)

        captured?("Example Domain")

        #expect(store.browsers.first { $0.id == browser.id }?.title == "Example Domain")

        // Empty titles and repeats change nothing.
        captured?("")
        captured?("Example Domain")
        #expect(store.browsers.first { $0.id == browser.id }?.title == "Example Domain")
    }

    // The navigation-failure tests drive the session's WKNavigationDelegate
    // callbacks directly — the same calls WebKit makes — so they stay off
    // the network while covering the published error state.

    @Test("a failed provisional navigation publishes the load error")
    func loadFailureIsPublished() {
        let session = BrowserSession(url: URL(string: "about:blank")!, initialTitle: "Loading")
        defer { session.stop() }

        #expect(session.loadError == nil)

        session.webView(session.view,
                        didFailProvisionalNavigation: nil,
                        withError: NSError(domain: NSURLErrorDomain,
                                           code: NSURLErrorCannotFindHost,
                                           userInfo: [NSLocalizedDescriptionKey: "The host could not be found"]))

        #expect(session.loadError == "The host could not be found")
    }

    @Test("a failure after commit also publishes the load error")
    func postCommitFailureIsPublished() {
        let session = BrowserSession(url: URL(string: "about:blank")!, initialTitle: "Loading")
        defer { session.stop() }

        session.webView(session.view,
                        didFail: nil,
                        withError: NSError(domain: NSURLErrorDomain,
                                           code: NSURLErrorNetworkConnectionLost,
                                           userInfo: [NSLocalizedDescriptionKey: "The connection was lost"]))

        #expect(session.loadError == "The connection was lost")
    }

    @Test("a committed navigation clears the load error")
    func commitClearsLoadError() {
        let session = BrowserSession(url: URL(string: "about:blank")!, initialTitle: "Loading")
        defer { session.stop() }

        session.webView(session.view,
                        didFailProvisionalNavigation: nil,
                        withError: NSError(domain: NSURLErrorDomain,
                                           code: NSURLErrorCannotConnectToHost,
                                           userInfo: [NSLocalizedDescriptionKey: "Could not connect"]))
        #expect(session.loadError != nil)

        session.webView(session.view, didCommit: nil)

        #expect(session.loadError == nil)
    }

    @Test("a cancelled load is not reported as a failure")
    func cancelledLoadIsNotAFailure() {
        let session = BrowserSession(url: URL(string: "about:blank")!, initialTitle: "Loading")
        defer { session.stop() }

        session.webView(session.view,
                        didFailProvisionalNavigation: nil,
                        withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))

        #expect(session.loadError == nil)
    }
}
