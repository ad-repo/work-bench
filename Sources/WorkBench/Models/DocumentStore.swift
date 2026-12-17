import AppKit
import Combine
import Foundation
import MarkdownViewerKit
import SwiftUI
import UniformTypeIdentifiers

/// Owns the set of open documents, the current selection, and file watching.
@MainActor
final class DocumentStore: ObservableObject {

    static let shared = DocumentStore(terminalLaunchResolver: { workUnitID in
                                          WorkUnitStore.shared.terminalLaunch(forWorkUnitID: workUnitID)
                                      },
                                      sessionDefaults: .standard)

    @Published private(set) var documents: [OpenDocument] = [] {
        didSet { persistSessionIfConfigured() }
    }
    /// The document selected for reading and the chat panel; selecting a
    /// document clears the terminal selection, returning the detail column
    /// to Markdown. Settable only inside the store so the rule cannot be
    /// bypassed from outside.
    @Published private(set) var selectedID: OpenDocument.ID? {
        didSet { persistSessionIfConfigured() }
    }
    /// The terminal tab shown in the embedded terminal, if any; a visible
    /// terminal takes the detail column over the selected document (which
    /// survives for the chat panel). Settable only inside the store so the
    /// precedence rule cannot be bypassed from outside.
    @Published private(set) var selectedTerminalID: TerminalTab.ID? {
        didSet { persistSessionIfConfigured() }
    }
    /// Terminal tabs, in open order.
    @Published private(set) var terminals: [TerminalTab] = [] {
        didSet { persistSessionIfConfigured() }
    }
    /// Browser tabs, in open order.
    @Published private(set) var browsers: [BrowserTab] = [] {
        didSet { persistSessionIfConfigured() }
    }
    /// The browser tab shown in the embedded browser pane, if any; a
    /// visible browser takes the detail column just like a visible
    /// terminal does. Settable only inside the store so the precedence
    /// rule cannot be bypassed from outside.
    @Published private(set) var selectedBrowserID: BrowserTab.ID? {
        didSet { persistSessionIfConfigured() }
    }
    /// File-browser tabs, in open order. Each browses one directory tree and
    /// optionally nests under a work unit.
    @Published private(set) var fileBrowsers: [FileBrowserTab] = [] {
        didSet { persistSessionIfConfigured() }
    }
    /// The file-browser tab shown in the detail column, if any; a visible
    /// file browser takes the column just like a terminal or web browser.
    /// Settable only inside the store so the precedence rule cannot be
    /// bypassed from outside.
    @Published private(set) var selectedFileBrowserID: FileBrowserTab.ID? {
        didSet { persistSessionIfConfigured() }
    }
    /// The work unit whose nested Discuss conversation is showing. It is a
    /// selection, not a tab: the group overview stays in the detail column
    /// while the right-hand panel switches to the group's shared context.
    @Published private(set) var selectedChatWorkUnitID: WorkUnit.ID? {
        didSet { persistSessionIfConfigured() }
    }
    /// The terminal tab whose close is awaiting confirmation, if any.
    @Published private(set) var pendingCloseTerminalID: TerminalTab.ID?
    /// The document whose close, revert or reload is awaiting confirmation
    /// because it has unsaved edits.
    @Published private(set) var pendingCloseDocumentID: OpenDocument.ID?
    @Published private(set) var pendingRevertDocumentID: OpenDocument.ID?
    @Published private(set) var pendingReloadDocumentID: OpenDocument.ID?
    /// A saved view waiting for the user to confirm that unsaved documents
    /// may be discarded before it is loaded.
    @Published private(set) var pendingSavedView: SavedView?
    /// The tabs replaced by the last view load, kept in memory so an
    /// accidental switch can be undone once. Every load refreshes it, making
    /// the restore command toggle between the last two arrangements.
    @Published private(set) var previousView: SavedView?
    /// The most recent save error, shown as an alert by the root view.
    @Published private(set) var saveFailure: DocumentSaveFailure?
    /// A failed copy's plain-language reason, shown as an alert by the root
    /// view — an unsaved source document, or a destination that would not
    /// take the file.
    @Published private(set) var copyFailure: String?

    /// The terminal session seams — liveness probe, teardown, and creation —
    /// injected through the initializer (defaulting to the shared session
    /// manager) so tests can exercise them without spawning real processes.
    typealias LivenessProbe = @MainActor (TerminalTab.ID) -> Bool
    typealias SessionRemover = @MainActor (TerminalTab.ID) -> Void
    /// Receives how the tab launches — a container-backed unit's
    /// `podman exec` — resolved at session-creation time.
    typealias SessionProvider = @MainActor (TerminalTab, (@MainActor (String) -> Void)?, @escaping @MainActor () -> TerminalLaunch?) -> TerminalSession
    /// The external link opener — the seam link routing uses so tests can
    /// record non-web links (mailto:, etc.) instead of launching system
    /// handlers.
    typealias ExternalLinkOpener = @MainActor (URL) -> Void
    /// Resolves how a terminal tab in a container-backed unit launches —
    /// `podman exec` into the unit's container, which this creates first.
    /// The app wires it to the owning work-unit store; tests inject their
    /// own or keep the local-shell default.
    typealias TerminalLaunchResolver = @MainActor (WorkUnit.ID) -> TerminalLaunch?
    /// The browser session factory, injected so tests can create sessions
    /// without loading real pages.
    typealias BrowserSessionFactory = @MainActor (BrowserTab, (@MainActor (String) -> Void)?) -> BrowserSession

    private let hasLiveTerminalProcess: LivenessProbe
    private let removeTerminalSession: SessionRemover
    private let terminalSessionProvider: SessionProvider
    /// How a terminal tab in a container-backed unit launches; the app wires
    /// this to the owning work-unit store, tests keep the local default.
    private let terminalLaunchResolver: TerminalLaunchResolver
    /// Where links the in-app browser cannot show go (mirroring the web
    /// view's old behavior of handing them to the system).
    private let openExternalURL: ExternalLinkOpener
    /// Creates a browser tab's session on first request.
    private let browserSessionFactory: BrowserSessionFactory
    /// One session per browser tab, for the life of the tab, so pages
    /// survive tab switches.
    private var browserSessions: [BrowserTab.ID: BrowserSession] = [:]
    /// One session per file-browser tab, for the life of the tab, so its
    /// folder, history and selection survive tab switches.
    private var fileBrowserSessions: [FileBrowserTab.ID: FileBrowserSession] = [:]

    /// The registry that records the files this store opens; injected so
    /// tests can open documents against a scratch registry.
    private let labels: LabelStore
    /// Where relaunch state is written as the user works. Nil for isolated
    /// test stores, so they never touch the app's real preferences.
    private let sessionDefaults: UserDefaults?

    private var watchers: [OpenDocument.ID: FileWatcher] = [:]
    private let renderer = HTMLRenderer()
    private let options = ViewOptions.shared
    private var cancellables: Set<AnyCancellable> = []

    /// Internal (not private) so tests can build isolated stores instead of
    /// sharing the singleton, mirroring the other stores' injectable
    /// initializers.
    init(hasLiveTerminalProcess: @escaping LivenessProbe = { TerminalSessionManager.shared.hasLiveProcess($0) },
         removeTerminalSession: @escaping SessionRemover = { TerminalSessionManager.shared.removeSession($0) },
         terminalSessionProvider: @escaping SessionProvider = { TerminalSessionManager.shared.session($0, onTitleChange: $1, launch: $2) },
         terminalLaunchResolver: TerminalLaunchResolver? = nil,
         openExternalURL: @escaping ExternalLinkOpener = { NSWorkspace.shared.open($0) },
         browserSessionFactory: BrowserSessionFactory? = nil,
         sessionDefaults: UserDefaults? = nil,
         labels: LabelStore = .shared) {
        self.hasLiveTerminalProcess = hasLiveTerminalProcess
        self.removeTerminalSession = removeTerminalSession
        self.terminalSessionProvider = terminalSessionProvider
        self.terminalLaunchResolver = terminalLaunchResolver ?? { _ in nil }
        self.openExternalURL = openExternalURL
        // The default factory is materialized here rather than as a
        // parameter default so it can forward the store's external-opener
        // seam into every session it creates — a parameter default cannot
        // reference another parameter.
        self.browserSessionFactory = browserSessionFactory ?? { [openExternalURL] browser, onTitleChange in
            BrowserSession(url: browser.url, initialTitle: browser.reportedTitle,
                           onTitleChange: onTitleChange, openExternalURL: openExternalURL)
        }
        self.labels = labels
        self.sessionDefaults = sessionDefaults
        // Re-render every document when the reading width or text size changes.
        options.$contentWidth
            .combineLatest(options.$fontSize)
            .dropFirst()
            .sink { [weak self] _, _ in self?.rerenderAll() }
            .store(in: &cancellables)

        // Theme changes only affect styling, but re-rendering keeps the emitted
        // HTML in sync with the selected theme.
        options.$themeIndex
            .dropFirst()
            .sink { [weak self] _ in self?.rerenderAll() }
            .store(in: &cancellables)
    }

    /// Writes the relaunch snapshot immediately for stores wired to real
    /// preferences. The singleton is wired; isolated test stores are not.
    private func persistSessionIfConfigured() {
        guard let sessionDefaults else { return }
        saveSession(defaults: sessionDefaults)
    }

    /// Browser pages are session state rather than tab state, so navigation
    /// has its own observation. The save runs after the published change has
    /// landed; a `kill` a fraction of a second later still sees the new URL.
    private func observeBrowserNavigation(_ session: BrowserSession) {
        session.$url
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in self.persistSessionIfConfigured() }
            }
            .store(in: &cancellables)
    }

    private func observeFileBrowserNavigation(_ session: FileBrowserSession) {
        session.$currentDirectory
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in self.persistSessionIfConfigured() }
            }
            .store(in: &cancellables)
    }

    @discardableResult
    private func makeFileBrowserSession(rootURL: URL,
                                        initialDirectory: URL? = nil) -> FileBrowserSession {
        let session = FileBrowserSession(rootURL: rootURL,
                                         initialDirectory: initialDirectory)
        observeFileBrowserNavigation(session)
        return session
    }

    var selectedDocument: OpenDocument? {
        guard let selectedID else { return nil }
        return documents.first { $0.id == selectedID }
    }

    var selectedTerminal: TerminalTab? {
        guard let selectedTerminalID else { return nil }
        return terminals.first { $0.id == selectedTerminalID }
    }

    var selectedBrowser: BrowserTab? {
        guard let selectedBrowserID else { return nil }
        return browsers.first { $0.id == selectedBrowserID }
    }

    var selectedFileBrowser: FileBrowserTab? {
        guard let selectedFileBrowserID else { return nil }
        return fileBrowsers.first { $0.id == selectedFileBrowserID }
    }

    var pendingCloseDocument: OpenDocument? {
        guard let pendingCloseDocumentID else { return nil }
        return documents.first { $0.id == pendingCloseDocumentID }
    }

    var pendingRevertDocument: OpenDocument? {
        guard let pendingRevertDocumentID else { return nil }
        return documents.first { $0.id == pendingRevertDocumentID }
    }

    var pendingReloadDocument: OpenDocument? {
        guard let pendingReloadDocumentID else { return nil }
        return documents.first { $0.id == pendingReloadDocumentID }
    }

    /// Whether any open document has unsaved edits.
    var hasDirtyDocuments: Bool { documents.contains { $0.isDirty } }

    /// Whether the visible document can be saved or reverted right now.
    var canSaveSelected: Bool { selectedDocument?.isDirty == true }
    var canRevertSelected: Bool { selectedDocument?.isDirty == true }

    /// The document-selection stream, for the cross-store wiring in
    /// `SelectionCoordinator` — selection stays settable only inside the
    /// store, so the coordinator observes instead.
    var documentSelectionUpdates: AnyPublisher<OpenDocument.ID?, Never> {
        $selectedID.eraseToAnyPublisher()
    }

    /// The terminal-selection stream, likewise.
    var terminalSelectionUpdates: AnyPublisher<TerminalTab.ID?, Never> {
        $selectedTerminalID.eraseToAnyPublisher()
    }

    /// The browser-selection stream, likewise.
    var browserSelectionUpdates: AnyPublisher<BrowserTab.ID?, Never> {
        $selectedBrowserID.eraseToAnyPublisher()
    }

    /// The file-browser-selection stream, likewise.
    var fileBrowserSelectionUpdates: AnyPublisher<FileBrowserTab.ID?, Never> {
        $selectedFileBrowserID.eraseToAnyPublisher()
    }

    /// Selects a document for reading and the chat panel, returning the
    /// detail column to Markdown — the single place the "selecting a
    /// document leaves the terminal and browser panes" rule lives. Unknown
    /// ids are ignored, mirroring `selectTerminal(_:)`.
    func selectDocument(_ id: OpenDocument.ID) {
        guard documents.contains(where: { $0.id == id }) else { return }
        selectedID = id
        selectedTerminalID = nil
        selectedBrowserID = nil
        selectedFileBrowserID = nil
        selectedChatWorkUnitID = nil
    }

    /// Selects a work unit's nested Discuss conversation. Panes are dismissed
    /// so the group overview and its chat panel are what the user sees.
    func selectChat(in workUnitID: WorkUnit.ID) {
        selectedChatWorkUnitID = workUnitID
        dismissPanes()
    }

    func deselectChat() { selectedChatWorkUnitID = nil }

    // MARK: - Terminal tabs

    /// The terminal tab whose close is awaiting confirmation, if any.
    var pendingCloseTerminal: TerminalTab? {
        guard let pendingCloseTerminalID else { return nil }
        return terminals.first { $0.id == pendingCloseTerminalID }
    }

    /// The tab's terminal session, created (and spawned) on first request
    /// through the injected session seam; the session's title updates stream
    /// back into the tab list. Returns nil for an id that is not an open tab.
    /// The launch is resolved lazily, so a cached session never runs the
    /// container startup a resolution would trigger.
    func session(_ id: TerminalTab.ID) -> TerminalSession? {
        guard let terminal = terminals.first(where: { $0.id == id }) else { return nil }
        return terminalSessionProvider(terminal,
                                       { [weak self] title in
                                           self?.updateTerminalTitle(id, title: title)
                                       },
                                       { [weak self] in
                                           self?.resolveLaunch(for: terminal)
                                       })
    }

    /// How the tab's session launches: `podman exec` when its unit runs in a
    /// container (creating that container first), the local login shell
    /// otherwise.
    private func resolveLaunch(for terminal: TerminalTab) -> TerminalLaunch? {
        guard let workUnitID = terminal.workUnitID else { return nil }
        return terminalLaunchResolver(workUnitID)
    }

    /// Selects a terminal tab to show in the terminal pane, taking the
    /// column from a visible browser or file browser; selecting a document
    /// takes it back.
    func selectTerminal(_ id: TerminalTab.ID) {
        guard terminals.contains(where: { $0.id == id }) else { return }
        selectedTerminalID = id
        selectedBrowserID = nil
        selectedFileBrowserID = nil
        selectedChatWorkUnitID = nil
    }

    /// Returns the detail column from every pane without touching the
    /// surviving document selection — the counterpart to
    /// `selectDocument(_:)`'s pane rule, used when a review work unit's
    /// overview takes the column.
    func dismissPanes() {
        selectedTerminalID = nil
        selectedBrowserID = nil
        selectedFileBrowserID = nil
    }

    /// Opens a terminal tab running the user's login shell in `directory`,
    /// nested under the review work unit when one is given. Work-unit shells
    /// keep the fixed “Worktree Console” title unless the caller says they are
    /// not in a worktree, as with a terminal added to an empty group.
    @discardableResult
    func openTerminal(in directory: URL,
                      workUnitID: WorkUnit.ID? = nil,
                      usesFixedTitle: Bool? = nil) -> TerminalTab {
        let isWorktreeConsole = usesFixedTitle ?? (workUnitID != nil)
        let terminal = TerminalTab(
            workingDirectory: directory,
            workUnitID: workUnitID,
            title: isWorktreeConsole ? TerminalTab.worktreeConsoleTitle : nil,
            usesFixedTitle: isWorktreeConsole)
        terminals.append(terminal)
        selectedBrowserID = nil
        selectedFileBrowserID = nil
        selectedTerminalID = terminal.id
        selectedChatWorkUnitID = nil
        return terminal
    }

    /// Opens a standalone terminal in the user's home folder. A document's
    /// folder never leaks into a console: a worktree path belongs only to the
    /// nest that explicitly opened it.
    @discardableResult
    func openTerminalTab() -> TerminalTab {
        openTerminal(in: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Opens a terminal tab nested under a group: in the group's base folder
    /// when it has one, otherwise in the user's home folder. Empty groups have
    /// no worktree, but can still organize a terminal explicitly added from
    /// their menu.
    @discardableResult
    func openTerminal(inGroup unit: WorkUnit) -> TerminalTab {
        openTerminal(in: unit.browsingRootURL ?? FileManager.default.homeDirectoryForCurrentUser,
                     workUnitID: unit.id,
                     usesFixedTitle: false)
    }

    /// Opens a terminal tab in the active unit's base folder or worktree — the
    /// selected unit, or the unit the visible terminal belongs to — or, with
    /// no active unit, wherever `openTerminalTab()` would. The single place
    /// the "where a new terminal opens" rule lives; the ⌘T menu item and
    /// the sidebar's New Terminal button both go through it.
    @discardableResult
    func openTerminalInActiveWorkUnit(workUnits: WorkUnitStore) -> TerminalTab {
        if let unit = activeWorkUnit(workUnits), let root = unit.browsingRootURL {
            return openTerminal(in: root,
                                workUnitID: unit.id,
                                usesFixedTitle: root.standardizedFileURL
                                    == unit.worktreeURL.standardizedFileURL)
        }
        return openTerminalTab()
    }

    /// The unit a new terminal belongs to: the selected one, or the unit the
    /// visible terminal, browser or file browser is nested in. A group
    /// qualifies once it has a base folder or worktree to open in — a group
    /// without either gets a managed workspace right here, because opening a
    /// tab in it is the moment the folder is needed.
    private func activeWorkUnit(_ workUnits: WorkUnitStore) -> WorkUnit? {
        func browsingUnit(_ unit: WorkUnit?) -> WorkUnit? {
            guard let unit else { return nil }
            if unit.kind == .group {
                guard workUnits.ensureWorkspace(for: unit.id) != nil else { return nil }
                // The fresh copy carries the workspace ensureWorkspace may
                // have just created; the argument was taken before it.
                return workUnits.unit(unit.id) ?? unit
            }
            return unit.browsingRootURL != nil ? unit : nil
        }
        if let unit = browsingUnit(workUnits.activeUnit(forSelectedTerminal: selectedTerminal)) {
            return unit
        }
        if let id = selectedBrowser?.workUnitID {
            return browsingUnit(workUnits.unit(id))
        }
        guard let id = selectedFileBrowser?.workUnitID else { return nil }
        return browsingUnit(workUnits.unit(id))
    }

    /// Selects an open pane after the visible one closes: terminal first,
    /// then web browser, then file browser. Never displaces a pane that is
    /// already selected, so each close path can pick its own neighbor first
    /// and then share this tail of the fallback chain.
    private func selectPaneFallback() {
        guard selectedTerminalID == nil, selectedBrowserID == nil,
              selectedFileBrowserID == nil else { return }
        if let terminal = terminals.first {
            selectedTerminalID = terminal.id
        } else if let browser = browsers.first {
            selectedBrowserID = browser.id
        } else {
            selectedFileBrowserID = fileBrowsers.first?.id
        }
    }

    /// Closes a terminal tab and stops its process.
    func closeTerminal(_ id: TerminalTab.ID) {
        guard let index = terminals.firstIndex(where: { $0.id == id }) else { return }
        terminals.remove(at: index)
        removeTerminalSession(id)
        if pendingCloseTerminalID == id { pendingCloseTerminalID = nil }
        guard selectedTerminalID == id else { return }
        selectedTerminalID = nil
        // Closing the visible terminal returns to the selected document's
        // view; with no document open, fall back to a neighboring terminal.
        if selectedDocument == nil, !terminals.isEmpty {
            selectedTerminalID = terminals[min(index, terminals.count - 1)].id
        }
        // With no neighboring terminal either, fall back to another pane —
        // the same tail `close(_:)` applies, so the detail column never goes
        // blank while a pane tab is open.
        if selectedDocument == nil { selectPaneFallback() }
    }

    /// Asks to close a terminal tab: closing kills the shell and its child
    /// processes, so a tab with a live process is confirmed first, while one
    /// without (never opened, or already exited) closes immediately.
    func requestCloseTerminal(_ id: TerminalTab.ID) {
        guard terminals.contains(where: { $0.id == id }) else { return }
        guard hasLiveTerminalProcess(id) else {
            closeTerminal(id)
            return
        }
        pendingCloseTerminalID = id
    }

    /// Closes the terminal tab whose close was confirmed.
    func confirmCloseTerminal() {
        guard let id = pendingCloseTerminalID else { return }
        pendingCloseTerminalID = nil
        closeTerminal(id)
    }

    /// Dismisses the close confirmation without closing anything.
    func cancelCloseTerminal() {
        pendingCloseTerminalID = nil
    }

    /// The terminal tabs nested under a review work unit, in open order.
    func terminals(inWorkUnit id: WorkUnit.ID) -> [TerminalTab] {
        terminals.filter { $0.workUnitID == id }
    }

    /// Updates a terminal tab's title as the running program reports it. The
    /// reported title refreshes even while the user has renamed the tab, so
    /// clearing the custom name reveals the current title.
    func updateTerminalTitle(_ id: TerminalTab.ID, title: String) {
        guard let index = terminals.firstIndex(where: { $0.id == id }),
              !terminals[index].usesFixedTitle,
              !title.isEmpty, terminals[index].reportedTitle != title else { return }
        terminals[index].reportedTitle = title
    }

    // MARK: - Browser tabs

    /// Selects a browser tab to show in the browser pane, taking the column
    /// from a visible terminal or file browser; selecting a document or
    /// terminal takes it back.
    func selectBrowser(_ id: BrowserTab.ID) {
        guard browsers.contains(where: { $0.id == id }) else { return }
        selectedTerminalID = nil
        selectedFileBrowserID = nil
        selectedBrowserID = id
        selectedChatWorkUnitID = nil
    }

    /// Opens a browser tab showing `url`, nested under the review work unit
    /// when one is given; browsers without one appear as top-level tabs.
    @discardableResult
    func openBrowserTab(url: URL, workUnitID: WorkUnit.ID? = nil) -> BrowserTab {
        let browser = BrowserTab(url: url, workUnitID: workUnitID)
        browsers.append(browser)
        selectedTerminalID = nil
        selectedFileBrowserID = nil
        selectedBrowserID = browser.id
        selectedChatWorkUnitID = nil
        return browser
    }

    /// Opens a link from `document`: web pages in an in-app browser tab
    /// nested under the document's review work unit (top-level when the
    /// document is not nested), and mailto links in the user's mail
    /// client. Every other scheme fails closed — the click does nothing
    /// rather than launching an arbitrary registered handler, since the
    /// document may be untrusted Markdown under review.
    func openBrowserTab(forLink url: URL, from document: OpenDocument) {
        switch url.scheme?.lowercased() {
        case "http", "https":
            openBrowserTab(url: url, workUnitID: document.workUnitID)
        case "mailto":
            openExternalURL(url)
        default:
            break
        }
    }

    /// Closes a browser tab and releases its web page.
    func closeBrowser(_ id: BrowserTab.ID) {
        guard let index = browsers.firstIndex(where: { $0.id == id }) else { return }
        browsers.remove(at: index)
        browserSessions.removeValue(forKey: id)?.stop()
        guard selectedBrowserID == id else { return }
        selectedBrowserID = nil
        // Closing the visible browser returns to the selected document's
        // view; with no document open, fall back to a neighboring browser.
        if selectedDocument == nil, !browsers.isEmpty {
            selectedBrowserID = browsers[min(index, browsers.count - 1)].id
        }
        // With no neighboring browser either, fall back to another pane —
        // the same tail `close(_:)` applies, so the detail column never goes
        // blank while a pane tab is open.
        if selectedDocument == nil { selectPaneFallback() }
    }

    /// The browser tabs nested under a review work unit, in open order.
    func browsers(inWorkUnit id: WorkUnit.ID) -> [BrowserTab] {
        browsers.filter { $0.workUnitID == id }
    }

    /// Browser tabs offered to a group's Discuss panel. A running session's
    /// current URL wins over the tab's original URL; tabs from other nests are
    /// never included, so neither their titles nor their URLs are fetchable.
    func chatBrowserPages(inWorkUnit id: WorkUnit.ID) -> [ChatContextBrowserPage] {
        browsers(inWorkUnit: id).map { browser in
            let session = browserSessions[browser.id]
            return ChatContextBrowserPage(
                id: browser.id,
                title: session?.title ?? browser.reportedTitle,
                url: session?.url.absoluteString ?? browser.url.absoluteString)
        }
    }

    /// The tab's browser session, created (and loading its page) on first
    /// request; the session's title updates stream back into the tab list.
    /// Returns nil for an id that is not an open tab.
    func browserSession(_ id: BrowserTab.ID) -> BrowserSession? {
        guard let browser = browsers.first(where: { $0.id == id }) else { return nil }
        if let existing = browserSessions[id] { return existing }
        let session = browserSessionFactory(browser) { [weak self] title in
            self?.updateBrowserTitle(id, title: title)
        }
        observeBrowserNavigation(session)
        browserSessions[id] = session
        return session
    }

    /// Updates a browser tab's title as its page reports it. The reported
    /// title refreshes even while the user has renamed the tab, so clearing
    /// the custom name reveals the current page title.
    func updateBrowserTitle(_ id: BrowserTab.ID, title: String) {
        guard let index = browsers.firstIndex(where: { $0.id == id }),
              !title.isEmpty, browsers[index].reportedTitle != title else { return }
        browsers[index].reportedTitle = title
    }

    // MARK: - File-browser tabs

    /// Selects a file-browser tab to show in the file pane, taking the
    /// column from a visible terminal or web browser.
    func selectFileBrowser(_ id: FileBrowserTab.ID) {
        guard fileBrowsers.contains(where: { $0.id == id }) else { return }
        selectedTerminalID = nil
        selectedBrowserID = nil
        selectedFileBrowserID = id
        selectedChatWorkUnitID = nil
    }

    /// Opens a file browser rooted at `rootURL`, nested under the work unit
    /// when one is given. Files opened from it inherit that unit.
    @discardableResult
    func openFileBrowser(rootURL: URL, workUnitID: WorkUnit.ID? = nil) -> FileBrowserTab {
        let browser = FileBrowserTab(rootURL: rootURL, workUnitID: workUnitID)
        fileBrowsers.append(browser)
        fileBrowserSessions[browser.id] = makeFileBrowserSession(rootURL: browser.rootURL)
        selectedTerminalID = nil
        selectedBrowserID = nil
        selectedFileBrowserID = browser.id
        selectedChatWorkUnitID = nil
        return browser
    }

    /// Opens both panes a new work unit needs: a file browser for the
    /// worktree and a terminal in it. The terminal is opened last so it is
    /// the tab the user sees, while the browser stays one click away.
    @discardableResult
    func openWorkUnitPanes(for unit: WorkUnit) -> (terminal: TerminalTab, fileBrowser: FileBrowserTab) {
        precondition(unit.hasWorktree, "Only worktree-backed units own panes")
        let fileBrowser = openFileBrowser(rootURL: unit.worktreeURL, workUnitID: unit.id)
        let terminal = openTerminal(in: unit.worktreeURL, workUnitID: unit.id)
        return (terminal, fileBrowser)
    }

    /// Closes a file-browser tab and releases its session.
    func closeFileBrowser(_ id: FileBrowserTab.ID) {
        guard let index = fileBrowsers.firstIndex(where: { $0.id == id }) else { return }
        fileBrowsers.remove(at: index)
        fileBrowserSessions.removeValue(forKey: id)
        guard selectedFileBrowserID == id else { return }
        selectedFileBrowserID = nil
        if selectedDocument == nil, !fileBrowsers.isEmpty {
            selectedFileBrowserID = fileBrowsers[min(index, fileBrowsers.count - 1)].id
        }
        if selectedDocument == nil { selectPaneFallback() }
    }

    /// The file-browser tabs nested under a work unit, in open order.
    func fileBrowsers(inWorkUnit id: WorkUnit.ID) -> [FileBrowserTab] {
        fileBrowsers.filter { $0.workUnitID == id }
    }

    /// The navigation/session state for a file-browser tab, created on first
    /// request and kept for the life of the tab.
    func fileBrowserSession(_ id: FileBrowserTab.ID) -> FileBrowserSession? {
        guard let browser = fileBrowsers.first(where: { $0.id == id }) else { return nil }
        if let existing = fileBrowserSessions[id] { return existing }
        let session = makeFileBrowserSession(rootURL: browser.rootURL)
        fileBrowserSessions[id] = session
        return session
    }

    /// Opens one file from a browser as a document nested under the same
    /// work unit. Files outside the browser's root are ignored.
    func openFile(_ url: URL, inFileBrowser id: FileBrowserTab.ID) {
        guard let browser = fileBrowsers.first(where: { $0.id == id }),
              FileBrowserSession.isWithin(url, root: browser.rootURL) else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return }
        open(urls: [url], workUnitID: browser.workUnitID)
    }

    /// Opens every selected file in a browser in one action, all nested under
    /// the browser's work unit.
    func openSelectedFiles(inFileBrowser id: FileBrowserTab.ID) {
        guard let browser = fileBrowsers.first(where: { $0.id == id }),
              let session = fileBrowserSession(id) else { return }
        open(urls: session.selectedFiles.map(\.url), workUnitID: browser.workUnitID)
    }

    // MARK: - Sidebar colors

    /// Sets or clears the sidebar tint on one open document tab.
    func setDocumentColor(_ colorHex: String?, for id: OpenDocument.ID) {
        guard let index = documents.firstIndex(where: { $0.id == id }),
              documents[index].colorHex != colorHex else { return }
        documents[index].colorHex = colorHex
    }

    /// Sets or clears the sidebar tint on one terminal tab.
    func setTerminalColor(_ colorHex: String?, for id: TerminalTab.ID) {
        guard let index = terminals.firstIndex(where: { $0.id == id }),
              terminals[index].colorHex != colorHex else { return }
        terminals[index].colorHex = colorHex
    }

    /// Sets or clears the sidebar tint on one web-browser tab.
    func setBrowserColor(_ colorHex: String?, for id: BrowserTab.ID) {
        guard let index = browsers.firstIndex(where: { $0.id == id }),
              browsers[index].colorHex != colorHex else { return }
        browsers[index].colorHex = colorHex
    }

    /// Sets or clears the sidebar tint on one file-browser tab.
    func setFileBrowserColor(_ colorHex: String?, for id: FileBrowserTab.ID) {
        guard let index = fileBrowsers.firstIndex(where: { $0.id == id }),
              fileBrowsers[index].colorHex != colorHex else { return }
        fileBrowsers[index].colorHex = colorHex
    }

    // MARK: - Tab titles

    /// Renames one document tab. This is a display name only — the file on
    /// disk keeps its name. Blank input restores the file-derived name.
    func renameDocument(_ id: OpenDocument.ID, to title: String) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        let customTitle = Self.normalizedTitle(title)
        guard documents[index].customTitle != customTitle else { return }
        documents[index].customTitle = customTitle
    }

    /// Renames one terminal tab. Blank input restores the shell-reported
    /// title.
    func renameTerminal(_ id: TerminalTab.ID, to title: String) {
        guard let index = terminals.firstIndex(where: { $0.id == id }) else { return }
        let customTitle = Self.normalizedTitle(title)
        guard terminals[index].customTitle != customTitle else { return }
        terminals[index].customTitle = customTitle
    }

    /// Renames one web-browser tab. Blank input restores the page-reported
    /// title.
    func renameBrowser(_ id: BrowserTab.ID, to title: String) {
        guard let index = browsers.firstIndex(where: { $0.id == id }) else { return }
        let customTitle = Self.normalizedTitle(title)
        guard browsers[index].customTitle != customTitle else { return }
        browsers[index].customTitle = customTitle
    }

    /// Renames one file-browser tab. Blank input restores the folder-derived
    /// label.
    func renameFileBrowser(_ id: FileBrowserTab.ID, to title: String) {
        guard let index = fileBrowsers.firstIndex(where: { $0.id == id }) else { return }
        let customTitle = Self.normalizedTitle(title)
        guard fileBrowsers[index].customTitle != customTitle else { return }
        fileBrowsers[index].customTitle = customTitle
    }

    /// Trims a typed name and treats blank input as "no custom name".
    private static func normalizedTitle(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Opening

    /// Shows the file-open panel and opens the chosen files, nesting them
    /// under `workUnitID` when the caller is adding to a group. A group's base
    /// folder becomes the panel's starting location.
    func presentOpenPanel(workUnitID: WorkUnit.ID? = nil,
                          startingDirectory: URL? = nil) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = Self.markdownContentTypes + [.plainText]
        panel.prompt = workUnitID == nil ? "Open" : "Add to Group"
        panel.directoryURL = startingDirectory
        if panel.runModal() == .OK {
            open(urls: panel.urls, workUnitID: workUnitID)
        }
    }

    func open(urls: [URL],
              workUnitID: WorkUnit.ID? = nil,
              colorHex: String? = nil,
              customTitle: String? = nil) {
        for url in urls {
            let standardized = url.standardizedFileURL

            // A label points at a file that may no longer exist; forget it so
            // stale entries do not linger in search results.
            guard FileManager.default.fileExists(atPath: standardized.path) else {
                labels.removeEverywhere(path: standardized.path)
                continue
            }

            if let index = documents.firstIndex(where: { $0.url == standardized }) {
                // Dragging a file onto a group reopens an already-open tab, so
                // honor the requested nesting instead of leaving it where it
                // was. Opening with no group keeps the current nesting.
                if let workUnitID, documents[index].workUnitID != workUnitID {
                    documents[index].workUnitID = workUnitID
                }
                if let colorHex, documents[index].colorHex != colorHex {
                    documents[index].colorHex = colorHex
                }
                if let customTitle, documents[index].customTitle != customTitle {
                    documents[index].customTitle = customTitle
                }
                selectDocument(documents[index].id)
                reload(documents[index].id)
                labels.register(path: standardized.path)
                continue
            }
            guard let document = makeDocument(for: standardized,
                                              workUnitID: workUnitID,
                                              colorHex: colorHex,
                                              customTitle: customTitle) else { continue }
            documents.append(document)
            selectDocument(document.id)
            startWatching(document)
            labels.register(path: standardized.path)
        }
    }

    func open(url: URL,
              workUnitID: WorkUnit.ID? = nil,
              colorHex: String? = nil,
              customTitle: String? = nil) {
        open(urls: [url],
             workUnitID: workUnitID,
             colorHex: colorHex,
             customTitle: customTitle)
    }

    private func makeDocument(for url: URL,
                              workUnitID: WorkUnit.ID? = nil,
                              colorHex: String? = nil,
                              customTitle: String? = nil) -> OpenDocument? {
        guard let markdown = readMarkdown(at: url) else { return nil }
        let html = render(markdown: markdown, baseURL: url.deletingLastPathComponent())
        return OpenDocument(
            url: url,
            markdown: markdown,
            html: html,
            lastModified: modificationDate(of: url),
            workUnitID: workUnitID,
            colorHex: colorHex,
            customTitle: customTitle
        )
    }

    /// The documents nested under a group, in open order.
    func documents(inWorkUnit id: WorkUnit.ID) -> [OpenDocument] {
        documents.filter { $0.workUnitID == id }
    }

    /// Moves an open document into a group, or back to the top level when
    /// `workUnitID` is nil. The file stays open and keeps its edits.
    func moveDocument(_ id: OpenDocument.ID, to workUnitID: WorkUnit.ID?) {
        guard let index = documents.firstIndex(where: { $0.id == id }),
              documents[index].workUnitID != workUnitID else { return }
        documents[index].workUnitID = workUnitID
    }

    /// Moves a deleted group's documents to `parentID` — the top level when
    /// nil. The file and any unsaved edits survive; only the sidebar nesting
    /// changes.
    func unnestDocuments(inWorkUnit id: WorkUnit.ID, to parentID: WorkUnit.ID? = nil) {
        for documentID in documents(inWorkUnit: id).map(\.id) {
            moveDocument(documentID, to: parentID)
        }
    }

    /// Accepts file URLs dropped on a group row. Already-open files move into
    /// the group; new files open directly under it. Returns whether the drop
    /// contained usable file URLs.
    @discardableResult
    func moveDroppedFiles(_ providers: [NSItemProvider], to workUnitID: WorkUnit.ID?) -> Bool {
        // Sidebar rows drag their file URL as `public.url`, Finder as
        // `public.file-url`; accept both and keep only real files.
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            provider.loadObject(ofClass: NSURL.self) { [weak self] object, _ in
                guard let url = object as? URL, url.isFileURL else { return }
                Task { @MainActor in
                    guard let self else { return }
                    let standardized = url.standardizedFileURL
                    if self.documents.contains(where: { $0.url.standardizedFileURL == standardized }) {
                        self.moveOpenDocument(at: standardized, to: workUnitID)
                    } else {
                        self.open(url: standardized, workUnitID: workUnitID)
                    }
                }
            }
        }
        return true
    }

    /// Copies files dropped onto a group's row with the Option key held into
    /// that group's folder and opens the copies nested under it — the
    /// copy-between-groups gesture. Plain drops keep moving (see
    /// `moveDroppedFiles`); this is the Option-drag counterpart.
    func copyDroppedFiles(_ providers: [NSItemProvider],
                          into workUnitID: WorkUnit.ID,
                          workUnits: WorkUnitStore) -> Bool {
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            provider.loadObject(ofClass: NSURL.self) { [weak self] object, _ in
                guard let url = object as? URL, url.isFileURL else { return }
                Task { @MainActor in
                    self?.copyDocument(at: url.standardizedFileURL,
                                       to: workUnitID,
                                       workUnits: workUnits)
                }
            }
        }
        return true
    }

    /// Copies a document's file into a unit's folder — a group's workspace or
    /// a git unit's worktree — under a collision-free name, and opens the
    /// copy as a new tab nested under the unit. The original file and tab are
    /// untouched, and the copy is a fresh identity: its own path, so its own
    /// Discuss conversation. An open document with unsaved edits blocks the
    /// copy — what is on disk is stale, so the user is told instead.
    func copyDocument(at url: URL,
                      to workUnitID: WorkUnit.ID,
                      workUnits: WorkUnitStore) {
        guard let target = workUnits.unit(workUnitID) else { return }
        if let document = documents.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }),
           document.isDirty {
            copyFailure = "\(document.fileName) has unsaved edits. Save it before copying, or the copy would be stale."
            return
        }
        let root: URL?
        if target.kind == .group {
            root = workUnits.ensureWorkspace(for: workUnitID)
        } else {
            root = target.browsingRootURL
        }
        guard let root else {
            copyFailure = "\(target.title) has no folder to copy into."
            return
        }
        // A file already sitting in the destination is not copied onto
        // itself, and a folder containing the destination cannot be copied
        // into its own subtree — the copy would run forever duplicating
        // itself on the main thread.
        let sourcePath = url.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        guard url.deletingLastPathComponent().standardizedFileURL.path != rootPath,
              sourcePath != rootPath,
              !rootPath.hasPrefix(sourcePath + "/") else {
            copyFailure = "\(url.lastPathComponent) cannot be copied into itself."
            return
        }
        let destination = Self.availableCopyURL(for: url, in: root)
        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            copyFailure = "The file could not be copied into \(root.path): "
                + error.localizedDescription
            return
        }
        // Files that are not text (a picture, say) still land in the
        // workspace; opening them as documents simply does nothing.
        open(url: destination, workUnitID: workUnitID)
    }

    /// The first free copy destination for `source` in `directory`, following
    /// the app's naming pattern: `notes.md`, `notes 2.md`, `notes 3.md` —
    /// and `Makefile`, `Makefile 2` for files with no extension.
    private static func availableCopyURL(for source: URL, in directory: URL) -> URL {
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        func candidate(_ label: String) -> URL {
            ext.isEmpty
                ? directory.appendingPathComponent(label)
                : directory.appendingPathComponent("\(label).\(ext)")
        }
        var url = candidate(base)
        var index = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = candidate("\(base) \(index)")
            index += 1
        }
        return url
    }

    private func moveOpenDocument(at url: URL, to workUnitID: WorkUnit.ID?) {
        guard let index = documents.firstIndex(where: { $0.url.standardizedFileURL == url }),
              documents[index].workUnitID != workUnitID else { return }
        documents[index].workUnitID = workUnitID
    }

    // MARK: - Creating new files

    /// Creates a new Markdown file in `directory` — the first free
    /// "Untitled.md", "Untitled 2.md", … — and opens it as a document
    /// nested under the review work unit when one is given. Returns nil
    /// only when the just-written file could not be opened back.
    @discardableResult
    func openNewMarkdown(in directory: URL, workUnitID: WorkUnit.ID? = nil) throws -> OpenDocument? {
        let url = Self.availableFileURL(baseName: "Untitled", fileExtension: "md", in: directory)
        return try openNewMarkdown(at: url, workUnitID: workUnitID)
    }

    /// Creates a named Markdown file at `url` and opens it under `workUnitID`.
    /// Existing files are never overwritten; a save panel asks before choosing
    /// one, so this is the last line of defense against losing a document.
    @discardableResult
    func openNewMarkdown(at url: URL, workUnitID: WorkUnit.ID? = nil) throws -> OpenDocument? {
        var target = url.standardizedFileURL
        if target.pathExtension.isEmpty { target = target.appendingPathExtension("md") }
        guard !FileManager.default.fileExists(atPath: target.path) else {
            throw NSError(domain: "MarkdownViewer.NewDocument", code: 1,
                          userInfo: [NSLocalizedDescriptionKey:
                                     "A file named \(target.lastPathComponent) already exists there."])
        }
        let title = target.deletingPathExtension().lastPathComponent
        try "# \(title)\n".write(to: target, atomically: true, encoding: .utf8)
        open(url: target, workUnitID: workUnitID)
        return documents.first { $0.url == target }
    }

    /// The first "Name.md", "Name 2.md", … in `directory` that no file
    /// uses, so repeated creations never collide.
    private static func availableFileURL(baseName: String, fileExtension: String, in directory: URL) -> URL {
        let fileManager = FileManager.default
        let first = directory.appendingPathComponent("\(baseName).\(fileExtension)")
        if !fileManager.fileExists(atPath: first.path) { return first }
        var index = 2
        while true {
            let candidate = directory.appendingPathComponent("\(baseName) \(index).\(fileExtension)")
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }

    private func readMarkdown(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        // A picture or other binary file would otherwise decode as Latin-1 and
        // open as a screen of mojibake. A NUL byte is a reliable sign that the
        // file is not text, so only text-like data becomes a document.
        guard !data.contains(0) else { return nil }
        if let contents = String(data: data, encoding: .utf8) {
            return contents
        }
        return String(data: data, encoding: .isoLatin1)
    }

    // MARK: - Editing

    /// Replaces a document's working copy. Markdown is re-rendered on every
    /// keystroke so switching to Preview shows the current text, not the last
    /// saved version. The file itself is untouched until `save(_:)`.
    func edit(_ id: OpenDocument.ID, text: String) {
        guard let index = documents.firstIndex(where: { $0.id == id }),
              documents[index].markdown != text else { return }
        documents[index].markdown = text
        documents[index].html = render(markdown: text,
                                       baseURL: documents[index].url.deletingLastPathComponent())
        documents[index].revision &+= 1
    }

    func setEditorMode(_ mode: DocumentEditorMode, for id: OpenDocument.ID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].editorMode = mode
    }

    /// Writes the working copy to disk and clears its dirty state. Throws so
    /// command handlers can surface a failure without discarding the text.
    func save(_ id: OpenDocument.ID) throws {
        guard let index = documents.firstIndex(where: { $0.id == id }),
              documents[index].isDirty else { return }
        let document = documents[index]
        do {
            try document.markdown.write(to: document.url, atomically: true, encoding: .utf8)
        } catch {
            throw error
        }
        documents[index].savedMarkdown = document.markdown
        documents[index].lastModified = modificationDate(of: document.url)
        documents[index].html = render(markdown: document.markdown,
                                       baseURL: document.url.deletingLastPathComponent())
        documents[index].revision &+= 1
    }

    /// Saves the visible document, recording a failure for the UI to show.
    func saveSelected() {
        guard let selectedID else { return }
        do {
            try save(selectedID)
        } catch {
            saveFailure = DocumentSaveFailure(
                fileName: documents.first { $0.id == selectedID }?.fileName ?? "document",
                message: error.localizedDescription)
        }
    }

    func recordSaveFailure(_ error: Error, for document: OpenDocument) {
        saveFailure = DocumentSaveFailure(fileName: document.fileName,
                                          message: error.localizedDescription)
    }

    func dismissSaveFailure() { saveFailure = nil }

    func dismissCopyFailure() { copyFailure = nil }

    /// Discards unsaved edits in memory, returning the document to the text
    /// last read from or written to disk.
    func revert(_ id: OpenDocument.ID) {
        guard let index = documents.firstIndex(where: { $0.id == id }),
              documents[index].isDirty else { return }
        let document = documents[index]
        documents[index].markdown = document.savedMarkdown
        documents[index].html = render(markdown: document.savedMarkdown,
                                       baseURL: document.url.deletingLastPathComponent())
        documents[index].revision &+= 1
    }

    func requestRevert(_ id: OpenDocument.ID) {
        guard let document = documents.first(where: { $0.id == id }),
              document.isDirty else { return }
        pendingRevertDocumentID = id
    }

    func requestRevertSelected() {
        guard let selectedID else { return }
        requestRevert(selectedID)
    }

    func confirmRevertDocument() {
        guard let id = pendingRevertDocumentID else { return }
        pendingRevertDocumentID = nil
        revert(id)
    }

    func cancelRevertDocument() { pendingRevertDocumentID = nil }

    func requestCloseDocument(_ id: OpenDocument.ID) {
        guard let document = documents.first(where: { $0.id == id }) else { return }
        guard document.isDirty else {
            close(id)
            return
        }
        pendingCloseDocumentID = id
    }

    func confirmCloseDocument() {
        guard let id = pendingCloseDocumentID else { return }
        pendingCloseDocumentID = nil
        close(id)
    }

    func cancelCloseDocument() { pendingCloseDocumentID = nil }

    // MARK: - Closing

    func close(_ id: OpenDocument.ID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        watchers[id]?.stop()
        watchers[id] = nil

        let wasSelected = selectedID == id
        documents.remove(at: index)

        if wasSelected {
            if documents.isEmpty {
                selectedID = nil
                // With no documents left, fall back to an open pane without
                // displacing one that is already selected and visible.
                selectPaneFallback()
            } else {
                let nextIndex = min(index, documents.count - 1)
                // Re-selecting the neighbor document must not dismiss the
                // terminal pane: selection only clears through
                // `selectDocument(_:)`.
                selectedID = documents[nextIndex].id
            }
        }
    }

    func closeSelected() {
        // With a pane on screen, ⌘W closes that first — terminal, then web
        // browser, then file browser — not their document. Terminals keep the
        // same close confirmation as their own buttons.
        if let terminalID = selectedTerminalID {
            requestCloseTerminal(terminalID)
            return
        }
        if let browserID = selectedBrowserID {
            closeBrowser(browserID)
            return
        }
        if let fileBrowserID = selectedFileBrowserID {
            closeFileBrowser(fileBrowserID)
            return
        }
        guard let selectedID else { return }
        requestCloseDocument(selectedID)
    }

    /// Whether ⌘W has anything to close right now.
    var canCloseSelected: Bool {
        selectedID != nil || selectedTerminalID != nil || selectedBrowserID != nil
            || selectedFileBrowserID != nil
    }

    /// The label for the ⌘W command: the visible tab kind it will close.
    var closeSelectedTitle: String {
        if selectedTerminalID != nil { return "Close Terminal" }
        if selectedBrowserID != nil { return "Close Browser" }
        if selectedFileBrowserID != nil { return "Close File Browser" }
        return "Close Tab"
    }

    /// Whether ⌘R has anything to reload right now: it acts on the visible
    /// document, and any selected pane takes the detail column while hiding
    /// the document it would reload.
    var canRefreshSelected: Bool {
        selectedTerminalID == nil && selectedBrowserID == nil
            && selectedFileBrowserID == nil && selectedID != nil
    }

    /// Closes every open document, keeping pane tabs (and their running
    /// shells) open; with no document left, the detail column falls back to
    /// an open pane — the same rule `close(_:)` applies.
    func closeAllDocuments() {
        for watcher in watchers.values { watcher.stop() }
        watchers = [:]
        documents = []
        selectedID = nil
        selectPaneFallback()
    }

    /// Closes every open document, terminal, web browser and file browser.
    func closeAll() {
        closeAllDocuments()
        for terminal in terminals {
            removeTerminalSession(terminal.id)
        }
        terminals = []
        selectedTerminalID = nil
        pendingCloseTerminalID = nil
        pendingCloseDocumentID = nil
        pendingRevertDocumentID = nil
        pendingReloadDocumentID = nil
        pendingSavedView = nil
        for session in browserSessions.values { session.stop() }
        browserSessions = [:]
        browsers = []
        selectedBrowserID = nil
        fileBrowserSessions = [:]
        fileBrowsers = []
        selectedFileBrowserID = nil
        selectedChatWorkUnitID = nil
    }

    // MARK: - Saved views

    /// Whether there is any tab worth saving, including panes with no
    /// document open.
    var canSaveCurrentView: Bool { currentViewArtifactCount > 0 }

    /// The number of tabs a saved view would capture.
    var currentViewArtifactCount: Int {
        documents.count + terminals.count + browsers.count + fileBrowsers.count
    }

    /// Snapshots every open tab into a named, restorable view: documents,
    /// terminals, web browsers and file browsers, each with its work-unit
    /// nesting and the tab currently on screen.
    @discardableResult
    func saveCurrentView(named name: String,
                         into savedViews: SavedViewStore) -> SavedView? {
        guard let view = currentViewSnapshot(named: name) else { return nil }
        return savedViews.save(view)
    }

    /// The current tabs as a restorable snapshot, or nil when nothing is
    /// open. Shared by saving a named view and by the one-step restore of the
    /// tabs a view switch replaced.
    private func currentViewSnapshot(named name: String) -> SavedView? {
        guard currentViewArtifactCount > 0 else { return nil }
        return viewSnapshot(named: name) { _ in true }
    }

    /// The open tabs whose work unit `includes` accepts, as a restorable
    /// snapshot. Top-level tabs are offered as nil.
    private func viewSnapshot(named name: String,
                              including includes: (WorkUnit.ID?) -> Bool) -> SavedView {
        let documents = documents.filter { includes($0.workUnitID) }
        let terminals = terminals.filter { includes($0.workUnitID) }
        let browsers = browsers.filter { includes($0.workUnitID) }
        let fileBrowsers = fileBrowsers.filter { includes($0.workUnitID) }
        return SavedView(
            name: name,
            paths: documents.map { $0.url.path },
            workUnitIDs: documents.map { $0.workUnitID?.uuidString },
            colors: documents.map(\.colorHex),
            titles: documents.map(\.customTitle),
            selectedPath: selectedDocument?.url.path,
            terminals: terminals.map { terminal in
                SavedTerminal(id: terminal.id,
                              directory: terminal.workingDirectory.path,
                              workUnitID: terminal.workUnitID?.uuidString,
                              colorHex: terminal.colorHex,
                              title: terminal.reportedTitle,
                              customTitle: terminal.customTitle,
                              usesFixedTitle: terminal.usesFixedTitle)
            },
            webBrowsers: browsers.map { browser in
                SavedWebBrowser(
                    id: browser.id,
                    url: browser.url.absoluteString,
                    currentURL: browserSessions[browser.id]?.url.absoluteString,
                    workUnitID: browser.workUnitID?.uuidString,
                    colorHex: browser.colorHex,
                    title: browser.reportedTitle,
                    customTitle: browser.customTitle)
            },
            fileBrowsers: fileBrowsers.map { browser in
                SavedFileBrowser(
                    id: browser.id,
                    root: browser.rootURL.path,
                    currentDirectory: fileBrowserSessions[browser.id]?.currentDirectory.path,
                    workUnitID: browser.workUnitID?.uuidString,
                    colorHex: browser.colorHex,
                    customTitle: browser.customTitle)
            },
            selection: selectionSnapshot
        )
    }

    // MARK: - Group archives

    /// The tabs nested in `ids`, as the saved-view snapshot a group archive
    /// stores.
    func tabsSnapshot(inWorkUnits ids: Set<WorkUnit.ID>, named name: String) -> SavedView {
        viewSnapshot(named: name) { $0.map(ids.contains) ?? false }
    }

    /// The documents nested in `ids` that have unsaved edits.
    func dirtyDocuments(inWorkUnits ids: Set<WorkUnit.ID>) -> [OpenDocument] {
        documents.filter { document in
            document.isDirty && document.workUnitID.map(ids.contains) == true
        }
    }

    /// Closes every tab nested in `ids`. Terminals close without the usual
    /// prompt: archiving confirms up front that their shells will end.
    func closeTabs(inWorkUnits ids: Set<WorkUnit.ID>) {
        let nested: (WorkUnit.ID?) -> Bool = { $0.map(ids.contains) ?? false }
        documents.filter { nested($0.workUnitID) }.forEach { close($0.id) }
        terminals.filter { nested($0.workUnitID) }.forEach { closeTerminal($0.id) }
        browsers.filter { nested($0.workUnitID) }.forEach { closeBrowser($0.id) }
        fileBrowsers.filter { nested($0.workUnitID) }.forEach { closeFileBrowser($0.id) }
        if nested(selectedChatWorkUnitID) { deselectChat() }
    }

    /// Reopens an archive's tabs alongside the ones already open — nothing
    /// open is replaced. Files and folders that are gone are skipped, as in
    /// a saved view; terminals start fresh shells.
    func restoreTabs(_ view: SavedView) {
        restoreDocuments(paths: view.paths,
                         workUnitIDs: view.workUnitIDs,
                         colors: view.colors,
                         titles: view.titles)
        restoreTerminals(from: view.terminals ?? [])
        restoreWebBrowsers(from: view.webBrowsers ?? [])
        restoreFileBrowsers(from: view.fileBrowsers ?? [])
    }

    /// The tab on screen when a snapshot is taken. A pane wins over the
    /// document behind it; the document path is still recorded as a fallback
    /// when that pane is gone at restore time.
    private var selectionSnapshot: SavedSelection {
        var selection = SavedSelection(
            documentPath: selectedDocument?.url.path,
            chatWorkUnitID: selectedChatWorkUnitID?.uuidString)
        if let terminal = selectedTerminal {
            selection.terminalID = terminal.id
        } else if let browser = selectedBrowser {
            selection.webBrowserID = browser.id
        } else if let browser = selectedFileBrowser {
            selection.fileBrowserID = browser.id
        }
        return selection
    }

    /// Loads a saved view, first asking when unsaved documents would be
    /// discarded. The view itself is unchanged until the user confirms.
    func requestOpen(_ view: SavedView) {
        guard hasDirtyDocuments else {
            open(view)
            return
        }
        pendingSavedView = view
    }

    func confirmOpenPendingView() {
        guard let view = pendingSavedView else { return }
        pendingSavedView = nil
        open(view)
    }

    func cancelOpenPendingView() { pendingSavedView = nil }

    /// Whether a view switch can be undone: the tabs replaced by the last
    /// load are still held in memory.
    var canRestorePreviousView: Bool { previousView != nil }

    /// Restores the tabs replaced by the last view load, asking first when
    /// the current documents have unsaved edits. The load itself refreshes
    /// `previousView`, so the command switches back and forth between the
    /// last two arrangements.
    func requestRestorePreviousView() {
        guard let previousView else { return }
        requestOpen(previousView)
    }

    /// Restores a saved view: documents are replaced as before, browser tabs
    /// are rebuilt from the snapshot, and saved terminal tabs are added
    /// alongside any shells already running — closing those would kill live
    /// processes without the confirmation every other close path uses.
    func open(_ view: SavedView) {
        rememberReplacedTabs()
        closeAllDocuments()
        restoreDocuments(paths: view.paths,
                         workUnitIDs: view.workUnitIDs,
                         colors: view.colors,
                         titles: view.titles)
        // A nil pane array means the view predates pane snapshots, so the
        // user's current panes are left alone. An empty array is deliberate:
        // restore a view with no pane tabs.
        if let snapshots = view.webBrowsers { replaceWebBrowsers(with: snapshots) }
        if let snapshots = view.fileBrowsers { replaceFileBrowsers(with: snapshots) }
        if let snapshots = view.terminals { restoreTerminals(from: snapshots) }
        applySelection(view.selection ?? SavedSelection(documentPath: view.selectedPath))
    }

    /// Remembers the tabs about to be replaced so the switch can be undone
    /// once. With nothing open there is nothing to lose, so any earlier
    /// snapshot stays available.
    private func rememberReplacedTabs() {
        guard let snapshot = currentViewSnapshot(named: "Previous Tabs") else { return }
        previousView = snapshot
    }

    /// Reopens the documents from a snapshot, skipping files that no longer
    /// exist and restoring each document's work-unit nesting, color and
    /// custom display name. Shared by saved views and session restore.
    private func restoreDocuments(paths: [String],
                                  workUnitIDs: [String?]?,
                                  colors: [String?]? = nil,
                                  titles: [String?]? = nil) {
        let unitIDs = workUnitIDs ?? []
        let colors = colors ?? []
        let titles = titles ?? []
        for (index, path) in paths.enumerated() {
            let rawID = index < unitIDs.count ? unitIDs[index] : nil
            let unitID = rawID.flatMap { $0.isEmpty ? nil : UUID(uuidString: $0) }
            let colorHex = index < colors.count ? colors[index] : nil
            let customTitle = index < titles.count ? titles[index] : nil
            open(url: URL(fileURLWithPath: path),
                 workUnitID: unitID,
                 colorHex: colorHex,
                 customTitle: customTitle)
        }
    }

    /// Adds saved terminals whose ids are not already open, so a shell that
    /// survived a previous view load is never duplicated or killed.
    private func restoreTerminals(from snapshots: [SavedTerminal]) {
        for snapshot in snapshots {
            guard !terminals.contains(where: { $0.id == snapshot.id }) else { continue }
            let directory = URL(fileURLWithPath: snapshot.directory).standardizedFileURL
            guard FileManager.default.fileExists(atPath: directory.path) else { continue }
            let workUnitID = snapshot.workUnitID.flatMap(UUID.init(uuidString:))
            let usesFixedTitle = snapshot.usesFixedTitle
                ?? (workUnitID != nil || snapshot.title == TerminalTab.worktreeConsoleTitle)
            let title = usesFixedTitle && workUnitID != nil
                ? TerminalTab.worktreeConsoleTitle
                : snapshot.title
            let terminal = TerminalTab(
                id: snapshot.id,
                workingDirectory: directory,
                workUnitID: workUnitID,
                colorHex: snapshot.colorHex,
                customTitle: snapshot.customTitle,
                title: title,
                usesFixedTitle: usesFixedTitle)
            terminals.append(terminal)
        }
    }

    /// Adds saved web-browser tabs without touching existing ones; callers
    /// that want an exact snapshot clear the pane first with
    /// `replaceWebBrowsers(with:)`.
    private func restoreWebBrowsers(from snapshots: [SavedWebBrowser]) {
        for snapshot in snapshots {
            guard !browsers.contains(where: { $0.id == snapshot.id }),
                  let url = URL(string: snapshot.currentURL ?? snapshot.url) else { continue }
            let browser = BrowserTab(
                id: snapshot.id,
                url: url,
                workUnitID: snapshot.workUnitID.flatMap(UUID.init(uuidString:)),
                colorHex: snapshot.colorHex,
                customTitle: snapshot.customTitle,
                title: snapshot.title)
            browsers.append(browser)
        }
    }

    private func replaceWebBrowsers(with snapshots: [SavedWebBrowser]) {
        for browser in browsers { browserSessions.removeValue(forKey: browser.id)?.stop() }
        browsers = []
        selectedBrowserID = nil
        restoreWebBrowsers(from: snapshots)
    }

    /// Adds saved file browsers at their recorded folder, recreating the
    /// session so the restored tab returns to where the user was browsing.
    private func restoreFileBrowsers(from snapshots: [SavedFileBrowser]) {
        for snapshot in snapshots {
            guard !fileBrowsers.contains(where: { $0.id == snapshot.id }) else { continue }
            let root = URL(fileURLWithPath: snapshot.root).standardizedFileURL
            guard FileManager.default.fileExists(atPath: root.path) else { continue }
            let browser = FileBrowserTab(
                id: snapshot.id,
                rootURL: root,
                workUnitID: snapshot.workUnitID.flatMap(UUID.init(uuidString:)),
                colorHex: snapshot.colorHex,
                customTitle: snapshot.customTitle)
            fileBrowsers.append(browser)
            let initialDirectory = snapshot.currentDirectory
                .flatMap { URL(fileURLWithPath: $0) }
            fileBrowserSessions[browser.id] = makeFileBrowserSession(
                rootURL: root, initialDirectory: initialDirectory)
        }
    }

    private func replaceFileBrowsers(with snapshots: [SavedFileBrowser]) {
        for browser in fileBrowsers { fileBrowserSessions.removeValue(forKey: browser.id) }
        fileBrowsers = []
        selectedFileBrowserID = nil
        restoreFileBrowsers(from: snapshots)
    }

    /// Applies the saved visible tab, preferring panes over the document they
    /// were covering, and falling back to the document when a saved pane is
    /// no longer available.
    private func applySelection(_ selection: SavedSelection) {
        if let id = selection.terminalID,
           terminals.contains(where: { $0.id == id }) {
            selectTerminal(id)
            return
        }
        if let id = selection.webBrowserID,
           browsers.contains(where: { $0.id == id }) {
            selectBrowser(id)
            return
        }
        if let id = selection.fileBrowserID,
           fileBrowsers.contains(where: { $0.id == id }) {
            selectFileBrowser(id)
            return
        }
        if let rawUnitID = selection.chatWorkUnitID,
           let unitID = UUID(uuidString: rawUnitID) {
            selectChat(in: unitID)
            return
        }
        if let path = selection.documentPath,
           let document = documents.first(where: { $0.url.path == path }) {
            selectDocument(document.id)
        }
    }

    // MARK: - Navigation

    /// The index of the selected tab in the open order (documents first,
    /// then terminals, then web browsers, then file browsers); a visible
    /// pane wins over the surviving document selection, so cycling follows
    /// what is on screen.
    private var currentTabIndex: Int? {
        if let selectedTerminalID, let index = terminals.firstIndex(where: { $0.id == selectedTerminalID }) {
            return documents.count + index
        }
        if let selectedBrowserID, let index = browsers.firstIndex(where: { $0.id == selectedBrowserID }) {
            return documents.count + terminals.count + index
        }
        if let selectedFileBrowserID,
           let index = fileBrowsers.firstIndex(where: { $0.id == selectedFileBrowserID }) {
            return documents.count + terminals.count + browsers.count + index
        }
        if let selectedID, let index = documents.firstIndex(where: { $0.id == selectedID }) {
            return index
        }
        return nil
    }

    private func selectTab(at index: Int) {
        let terminalBase = documents.count
        let browserBase = terminalBase + terminals.count
        let fileBrowserBase = browserBase + browsers.count
        guard index >= 0, index < fileBrowserBase + fileBrowsers.count else { return }
        if index < documents.count {
            selectDocument(documents[index].id)
        } else if index < terminalBase + terminals.count {
            selectedBrowserID = nil
            selectedFileBrowserID = nil
            selectedTerminalID = terminals[index - terminalBase].id
        } else if index < fileBrowserBase {
            selectedTerminalID = nil
            selectedFileBrowserID = nil
            selectedBrowserID = browsers[index - browserBase].id
        } else {
            selectedTerminalID = nil
            selectedBrowserID = nil
            selectedFileBrowserID = fileBrowsers[index - fileBrowserBase].id
        }
    }

    func selectNext() {
        let count = documents.count + terminals.count + browsers.count + fileBrowsers.count
        guard count > 0 else { return }
        let index = (currentTabIndex ?? -1) + 1
        selectTab(at: index % count)
    }

    func selectPrevious() {
        let count = documents.count + terminals.count + browsers.count + fileBrowsers.count
        guard count > 0 else { return }
        let index = (currentTabIndex ?? count) - 1
        selectTab(at: (index + count) % count)
    }

    // MARK: - Reloading

    /// Reloads a document from disk. File watchers call this without
    /// `discardChanges`, so an external write never overwrites unsaved edits.
    func reload(_ id: OpenDocument.ID, force: Bool = false,
                discardChanges: Bool = false) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        if documents[index].isDirty && !discardChanges { return }
        let url = documents[index].url
        let date = modificationDate(of: url)
        if !force, date == documents[index].lastModified { return }
        guard let markdown = readMarkdown(at: url) else { return }
        documents[index].markdown = markdown
        documents[index].savedMarkdown = markdown
        documents[index].html = render(markdown: markdown, baseURL: url.deletingLastPathComponent())
        documents[index].lastModified = date
        documents[index].revision &+= 1
    }

    /// Re-renders every open document with the current view options.
    func rerenderAll() {
        for index in documents.indices {
            let url = documents[index].url
            documents[index].html = render(markdown: documents[index].markdown, baseURL: url.deletingLastPathComponent())
            documents[index].revision &+= 1
        }
    }

    private func render(markdown: String, baseURL: URL?) -> String {
        MarkdownPage.html(markdown: markdown,
                          baseURL: baseURL,
                          contentWidth: options.contentWidth,
                          fontSize: options.fontSize,
                          theme: options.currentTheme)
    }

    /// Requests a manual reload, asking first when it would discard edits.
    func refresh(_ id: OpenDocument.ID) {
        guard let document = documents.first(where: { $0.id == id }) else { return }
        guard document.isDirty else {
            reload(id, force: true)
            return
        }
        pendingReloadDocumentID = id
    }

    func confirmReloadDocument() {
        guard let id = pendingReloadDocumentID else { return }
        pendingReloadDocumentID = nil
        reload(id, force: true, discardChanges: true)
    }

    func cancelReloadDocument() { pendingReloadDocumentID = nil }

    /// Manually re-renders the selected document.
    func refreshSelected() {
        guard let selectedID else { return }
        refresh(selectedID)
    }

    // MARK: - Session persistence

    private enum SessionKeys {
        static let saveOnExit = "saveFilesOnExit"
        static let openPaths = "savedOpenFilePaths"
        static let openWorkUnitIDs = "savedOpenFileWorkUnitIDs"
        static let openColors = "savedOpenFileColors"
        static let openTitles = "savedOpenFileTitles"
        static let selectedPath = "savedSelectedFilePath"
        static let panes = "savedPaneSnapshot"
    }

    /// Whether the user wants the set of open files remembered on exit.
    var savesFilesOnExit: Bool {
        savesFilesOnExit(in: UserDefaults.standard)
    }

    private func savesFilesOnExit(in defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: SessionKeys.saveOnExit) != nil else { return true }
        return defaults.bool(forKey: SessionKeys.saveOnExit)
    }

    /// Persists every open tab — documents, terminals, web browsers and file
    /// browsers — with its work-unit nesting and the visible tab, so they can
    /// be restored on next launch. Document unit ids ride in a parallel array;
    /// an empty string marks a top-level document. Panes are stored together
    /// as one JSON value.
    func saveSession(defaults: UserDefaults = .standard) {
        guard savesFilesOnExit(in: defaults) else {
            defaults.removeObject(forKey: SessionKeys.openPaths)
            defaults.removeObject(forKey: SessionKeys.openWorkUnitIDs)
            defaults.removeObject(forKey: SessionKeys.openColors)
            defaults.removeObject(forKey: SessionKeys.openTitles)
            defaults.removeObject(forKey: SessionKeys.selectedPath)
            defaults.removeObject(forKey: SessionKeys.panes)
            return
        }
        defaults.set(documents.map { $0.url.path }, forKey: SessionKeys.openPaths)
        defaults.set(documents.map { $0.workUnitID?.uuidString ?? "" },
                     forKey: SessionKeys.openWorkUnitIDs)
        defaults.set(documents.map { $0.colorHex ?? "" }, forKey: SessionKeys.openColors)
        defaults.set(documents.map { $0.customTitle ?? "" }, forKey: SessionKeys.openTitles)
        defaults.set(selectedDocument?.url.path, forKey: SessionKeys.selectedPath)

        let panes = SavedPaneSnapshot(
            terminals: terminals.map { terminal in
                SavedTerminal(id: terminal.id,
                              directory: terminal.workingDirectory.path,
                              workUnitID: terminal.workUnitID?.uuidString,
                              colorHex: terminal.colorHex,
                              title: terminal.reportedTitle,
                              customTitle: terminal.customTitle,
                              usesFixedTitle: terminal.usesFixedTitle)
            },
            webBrowsers: browsers.map { browser in
                SavedWebBrowser(
                    id: browser.id,
                    url: browser.url.absoluteString,
                    currentURL: browserSessions[browser.id]?.url.absoluteString,
                    workUnitID: browser.workUnitID?.uuidString,
                    colorHex: browser.colorHex,
                    title: browser.reportedTitle,
                    customTitle: browser.customTitle)
            },
            fileBrowsers: fileBrowsers.map { browser in
                SavedFileBrowser(
                    id: browser.id,
                    root: browser.rootURL.path,
                    currentDirectory: fileBrowserSessions[browser.id]?.currentDirectory.path,
                    workUnitID: browser.workUnitID?.uuidString,
                    colorHex: browser.colorHex,
                    customTitle: browser.customTitle)
            },
            selection: selectionSnapshot)
        if let data = try? JSONEncoder().encode(panes) {
            defaults.set(data, forKey: SessionKeys.panes)
        } else {
            defaults.removeObject(forKey: SessionKeys.panes)
        }
    }

    /// Reopens the tabs saved by a previous session, respecting the setting,
    /// every tab's work-unit nesting and the tab that was on screen. Sessions
    /// saved before pane snapshots existed restore their documents only.
    func restoreSession(defaults: UserDefaults = .standard) {
        guard savesFilesOnExit(in: defaults) else { return }
        let paths = defaults.stringArray(forKey: SessionKeys.openPaths) ?? []
        let paneData = defaults.data(forKey: SessionKeys.panes)
        guard !paths.isEmpty || paneData != nil else { return }
        let unitIDs = defaults.stringArray(forKey: SessionKeys.openWorkUnitIDs) ?? []
        let colors = defaults.stringArray(forKey: SessionKeys.openColors) ?? []
        let titles = defaults.stringArray(forKey: SessionKeys.openTitles) ?? []
        restoreDocuments(paths: paths,
                         workUnitIDs: unitIDs,
                         colors: colors.map { $0.isEmpty ? nil : $0 },
                         titles: titles.map { $0.isEmpty ? nil : $0 })
        if let paneData,
           let panes = try? JSONDecoder().decode(SavedPaneSnapshot.self, from: paneData) {
            restoreTerminals(from: panes.terminals)
            restoreWebBrowsers(from: panes.webBrowsers)
            restoreFileBrowsers(from: panes.fileBrowsers)
            applySelection(panes.selection)
            return
        }
        if let selectedPath = defaults.string(forKey: SessionKeys.selectedPath),
           let match = documents.first(where: { $0.url.path == selectedPath }) {
            selectDocument(match.id)
        }
    }

    // MARK: - Watching

    private func startWatching(_ document: OpenDocument) {
        let watcher = FileWatcher(url: document.url) { [weak self] in
            self?.reload(document.id)
        }
        watchers[document.id] = watcher
    }

    private func modificationDate(of url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    // MARK: - Drag & drop

    func handleDrop(providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []

        // Sidebar rows drag their file URL as `public.url`, Finder as
        // `public.file-url`; accept both and keep only real files.
        let types = [UTType.fileURL.identifier, UTType.url.identifier]
        for provider in providers {
            guard let type = types.first(where: {
                provider.hasItemConformingToTypeIdentifier($0)
            }) else { continue }
            group.enter()
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                defer { group.leave() }
                var url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let value = item as? URL {
                    url = value
                }
                guard let resolved = url, resolved.isFileURL else { return }
                lock.lock()
                urls.append(resolved)
                lock.unlock()
            }
        }

        group.notify(queue: .main) { [weak self] in
            self?.open(urls: urls)
        }
        return true
    }

    // MARK: - Types

    static let markdownContentTypes: [UTType] = {
        var types: [UTType] = []
        for identifier in ["net.daringfireball.markdown", "public.markdown"] {
            if let type = UTType(identifier) {
                types.append(type)
            }
        }
        if types.isEmpty, let type = UTType(filenameExtension: "md") {
            types.append(type)
        }
        return types
    }()
}
