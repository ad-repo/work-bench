import Foundation
import Testing
@testable import WorkBench

/// Covers the nested Discuss conversation: it is scoped to a work unit, sees
/// the unit's open documents, and can read specific worktree files named by
/// the user without carrying the whole repository in every prompt.
@Suite("Group chat")
@MainActor
struct GroupChatTests {

    private func makeStore(sessionDefaults: UserDefaults? = nil) -> DocumentStore {
        let labels = FileManager.default.temporaryDirectory
            .appendingPathComponent("group-chat-labels-\(UUID().uuidString).json")
        return DocumentStore(sessionDefaults: sessionDefaults,
                              labels: LabelStore(storageURL: labels))
    }

    private func makeWorktree() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("group-chat-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("node_modules"),
                                                withIntermediateDirectories: true)
        try "README contents\n".write(to: root.appendingPathComponent("README.md"),
                                      atomically: true, encoding: .utf8)
        try "struct Demo {}\n".write(to: root.appendingPathComponent("Sources/Demo.swift"),
                                     atomically: true, encoding: .utf8)
        try "secret config\n".write(to: root.appendingPathComponent(".git/config"),
                                    atomically: true, encoding: .utf8)
        try "dependency\n".write(to: root.appendingPathComponent("node_modules/pkg.js"),
                                 atomically: true, encoding: .utf8)
        try Data([0x00, 0x01, 0x02]).write(to: root.appendingPathComponent("image.bin"))
        return root
    }

    private func makeUnit(root: URL) -> WorkUnit {
        WorkUnit(sourceURL: URL(string: "https://github.com/owner/repo")!,
                 kind: .clone,
                 title: "repo",
                 worktreePath: root.path)
    }

    @Test("worktree indexing includes readable text files and skips generated folders")
    func worktreeIndex() throws {
        let root = try makeWorktree()
        defer { try? FileManager.default.removeItem(at: root) }

        let index = WorktreeFileAccess().index(rootPath: root.path)

        #expect(index == ["README.md", "Sources/Demo.swift"])
    }

    @Test("a prompt naming worktree files attaches only those files")
    func namedFilesAreAttached() throws {
        let root = try makeWorktree()
        defer { try? FileManager.default.removeItem(at: root) }

        let files = WorktreeFileAccess().files(
            mentionedIn: "What does Sources/Demo.swift say about README.md?",
            rootPath: root.path)

        #expect(files.map(\.path) == ["README.md", "Sources/Demo.swift"])
        #expect(files.first?.text.contains("README contents") == true)
        #expect(files.last?.text.contains("struct Demo") == true)
    }

    @Test("group conversations stay separate from document conversations")
    func groupConversationIsSeparate() async throws {
        let fixture = ChatFixture()
        fixture.recorder.handler = { _ in StreamRecorder.immediate(["ok"]) }
        let unitID = UUID()
        let scope = ChatScope.workUnit(id: unitID, name: "repo")
        let context = ChatContext(documents: [
            ChatContextDocument(name: "doc.md", text: "# Group document")
        ])

        fixture.chat.send("hello group", in: scope, context: context)

        #expect(await waitUntil { !fixture.chat.conversation(for: scope.id).isStreaming })
        #expect(fixture.chat.conversation(for: scope.id).messages.count == 2)
        #expect(fixture.chat.conversation(for: "/docs/note.md").messages.isEmpty)
        #expect(scope.id == "workunit:\(unitID.uuidString)")
    }

    @Test("a group transcript survives relaunch and a clear removes it")
    func groupTranscriptPersists() async throws {
        let storageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("group-chat-transcript-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: storageURL) }
        let fixture = ChatFixture(chatStorageURL: storageURL)
        fixture.recorder.handler = { _ in StreamRecorder.immediate(["restored reply"]) }
        let scope = ChatScope.workUnit(id: UUID(), name: "repo")

        fixture.chat.send("remember this", in: scope, context: ChatContext())
        #expect(await waitUntil { !fixture.chat.conversation(for: scope.id).isStreaming })

        func relaunched() -> ChatStore {
            ChatStore(settings: fixture.settings,
                      keys: fixture.keys,
                      storageURL: storageURL,
                      stream: { _ in StreamRecorder.immediate([]) })
        }

        let restored = relaunched().conversation(for: scope.id)
        #expect(restored.messages.map(\.text) == ["remember this", "restored reply"])
        #expect(restored.messages.last?.role == .assistant)

        fixture.chat.clear(for: scope.id)
        #expect(relaunched().conversation(for: scope.id).messages.isEmpty)
    }

    @Test("a group request carries open documents and files named by the user")
    func groupRequestCarriesGroupContext() async throws {
        let fixture = ChatFixture()
        fixture.recorder.handler = { _ in StreamRecorder.immediate(["ok"]) }
        let root = try makeWorktree()
        defer { try? FileManager.default.removeItem(at: root) }
        let scope = ChatScope.workUnit(id: UUID(), name: "repo")
        let context = ChatContext(
            documents: [ChatContextDocument(name: "doc.md", text: "# Open in group")],
            worktreeRootPath: root.path)

        fixture.chat.send("Explain Sources/Demo.swift", in: scope, context: context)

        #expect(await waitUntil { !fixture.chat.conversation(for: scope.id).isStreaming })
        let system = fixture.recorder.requests.first?.system
        #expect(system?.contains("# Open in group") == true)
        #expect(system?.contains("README.md") == true)
        #expect(system?.contains("struct Demo {}") == true)
        #expect(system?.contains("secret config") == false)
    }

    @Test("a group request lists browser URLs and only those are fetchable")
    func groupRequestCarriesBrowserURLs() async throws {
        let fixture = ChatFixture()
        fixture.recorder.handler = { _ in StreamRecorder.immediate(["ok"]) }
        let scope = ChatScope.workUnit(id: UUID(), name: "repo")
        let page = ChatContextBrowserPage(
            id: UUID(), title: "Pull request", url: "https://example.com/owner/repo/pull/1")
        let context = ChatContext(browserPages: [page])

        fixture.chat.send("What does the pull request say?", in: scope, context: context)
        #expect(await waitUntil { !fixture.chat.conversation(for: scope.id).isStreaming })

        let groupRequest = try #require(fixture.recorder.requests.first)
        #expect(groupRequest.fetchableURLs == [page.url])
        #expect(groupRequest.system?.contains(page.url) == true)
        #expect(groupRequest.system?.contains("fetch_url") == true)

        // Even a malformed context cannot give a document chat another nest's
        // browser URL: no work-unit scope means no fetch tool.
        let documentScope = ChatScope.document(path: "/docs/note.md", name: "note.md")
        fixture.chat.send("What does the pull request say?", in: documentScope, context: context)
        #expect(await waitUntil { !fixture.chat.conversation(for: documentScope.id).isStreaming })

        let documentRequest = try #require(fixture.recorder.requests.last)
        #expect(documentRequest.fetchableURLs.isEmpty)
        #expect(documentRequest.system?.contains(page.url) == false)
    }

    @Test("browser context carries only tabs nested in the group")
    func browserContextIsScopedToNest() {
        let store = makeStore()
        defer { store.closeAll() }
        let unitID = UUID()
        let nested = store.openBrowserTab(url: URL(string: "https://example.com/pr")!,
                                          workUnitID: unitID)
        store.openBrowserTab(url: URL(string: "https://example.com/top-level")!)
        store.openBrowserTab(url: URL(string: "https://example.com/other")!,
                             workUnitID: UUID())

        let pages = store.chatBrowserPages(inWorkUnit: unitID)

        #expect(pages.count == 1)
        #expect(pages.first?.id == nested.id)
        #expect(pages.first?.title == nested.title)
        #expect(pages.first?.url == nested.url.absoluteString)
    }

    @Test("a document scope keeps the path as its conversation key")
    func documentScopeKeepsPathKey() {
        let scope = ChatScope.document(path: "/docs/note.md", name: "note.md")
        #expect(scope.id == "/docs/note.md")
        #expect(scope.displayName == "note.md")
        #expect(!scope.isWorkUnit)
    }

    @Test("the nested Discuss row has its own identity")
    func groupChatRowIdentity() throws {
        let root = try makeWorktree()
        defer { try? FileManager.default.removeItem(at: root) }
        let unit = makeUnit(root: root)
        let item = SidebarItem.groupChat(unit)
        let rowID = SidebarItem.groupChatRowID(for: unit.id)

        #expect(item.id == rowID)
        #expect(item.title == "Discuss")
        #expect(item.groupChatUnit == unit)
        #expect(SidebarItem.groupChatID(fromRowID: rowID) == unit.id)
        #expect(SidebarItem.workUnitID(fromRowID: rowID) == nil)
    }

    @Test("group Discuss selection is exclusive and survives saved views")
    func groupSelectionPersists() throws {
        let defaults = makeScratchDefaults()
        let store = makeStore(sessionDefaults: defaults)
        defer { store.closeAll() }
        let root = try makeWorktree()
        defer { try? FileManager.default.removeItem(at: root) }
        let documentURL = root.appendingPathComponent("README.md")
        let unit = makeUnit(root: root)
        let savedViews = SavedViewStore(storageURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("group-chat-views-\(UUID().uuidString).json"))

        store.open(url: documentURL, workUnitID: unit.id)
        let document = try #require(store.selectedDocument)
        store.selectChat(in: unit.id)
        #expect(store.selectedChatWorkUnitID == unit.id)
        let view = try #require(store.saveCurrentView(named: "Group", into: savedViews))
        #expect(view.selection?.chatWorkUnitID == unit.id.uuidString)

        store.selectDocument(document.id)
        #expect(store.selectedChatWorkUnitID == nil)

        store.selectChat(in: unit.id)
        store.saveSession(defaults: defaults)
        let restored = makeStore()
        defer { restored.closeAll() }
        restored.restoreSession(defaults: defaults)
        #expect(restored.selectedChatWorkUnitID == unit.id)
    }

    @Test("turning page fetching off drops the tool but keeps tab context")
    func groupRequestWithoutPageFetching() async throws {
        let fixture = ChatFixture()
        fixture.settings.groupPageFetching = false
        fixture.recorder.handler = { _ in StreamRecorder.immediate(["ok"]) }
        let scope = ChatScope.workUnit(id: UUID(), name: "repo")
        let page = ChatContextBrowserPage(
            id: UUID(), title: "Pull request", url: "https://example.com/owner/repo/pull/1")
        let context = ChatContext(browserPages: [page])

        fixture.chat.send("What does the pull request say?", in: scope, context: context)
        #expect(await waitUntil { !fixture.chat.conversation(for: scope.id).isStreaming })

        let request = try #require(fixture.recorder.requests.first)
        #expect(request.fetchableURLs.isEmpty)
        #expect(request.system?.contains(page.url) == true)
        #expect(request.system?.contains("fetch_url") == false)
        #expect(request.system?.contains("not available") == true)
    }

    @Test("a rejected tool request turns page fetching off for later messages")
    func toolRejectionDisablesPageFetching() async {
        let fixture = ChatFixture()
        fixture.recorder.handler = { request in
            request.onToolsRejected?()
            return StreamRecorder.immediate(["ok"])
        }
        let scope = ChatScope.workUnit(id: UUID(), name: "repo")
        let page = ChatContextBrowserPage(
            id: UUID(), title: "Pull request", url: "https://example.com/owner/repo/pull/1")

        fixture.chat.send("Hello", in: scope, context: ChatContext(browserPages: [page]))

        #expect(await waitUntil { !fixture.settings.groupPageFetching })
    }
}
