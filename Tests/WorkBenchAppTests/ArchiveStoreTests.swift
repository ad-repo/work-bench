import Foundation
import Testing
@testable import WorkBench

/// Covers archiving a group subtree into a compressed payload, listing the
/// archives and restoring them — with real `/usr/bin/tar` and scratch folders.
@Suite("Group archives")
@MainActor
struct ArchiveStoreTests {

    @MainActor
    private struct Fixture {
        let root: URL
        let reviewsDirectory: URL
        let archivesDirectory: URL
        let recorder: GitRecorder
        let workUnits: WorkUnitStore
        let store: DocumentStore
        let chats: ChatStore
        let archives: ArchiveStore

        /// When `archivesDirectory` is nil the fixture owns a fresh one; the
        /// restore-elsewhere tests point a second fixture at the first's.
        /// OpenCode data folders default to empty so fixture archives stay
        /// hermetic; the handoff test points one at a fixture database.
        init(archivesDirectory: URL? = nil,
             openCodeDataDirectories: [URL] = [],
             tar: @escaping ArchiveStore.TarRunner = { try ArchiveStore.runTar($0) }) {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("archive-tests-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            reviewsDirectory = root.appendingPathComponent("Reviews", isDirectory: true)
            self.archivesDirectory = archivesDirectory
                ?? root.appendingPathComponent("Archives", isDirectory: true)
            let gitRecorder = GitRecorder()
            recorder = gitRecorder
            workUnits = WorkUnitStore(reviewsDirectory: reviewsDirectory) { arguments, directory in
                try gitRecorder.run(arguments, in: directory)
            }
            store = DocumentStore(hasLiveTerminalProcess: { _ in false },
                                  removeTerminalSession: { _ in },
                                  sessionDefaults: makeScratchDefaults(),
                                  labels: LabelStore(storageURL: root.appendingPathComponent("labels.json")))
            chats = ChatFixture(chatStorageURL: nil).chat
            archives = ArchiveStore(directory: self.archivesDirectory,
                                    tar: tar,
                                    openCodeDataDirectories: openCodeDataDirectories)
        }

        func file(_ name: String, in folder: URL? = nil, contents: String = "# Note\n") throws -> URL {
            let folder = folder ?? root.appendingPathComponent("Docs", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(name)
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return url
        }

        func archive(_ id: WorkUnit.ID) async throws -> GroupArchive {
            try await archives.archive(id, workUnits: workUnits, documents: store, chats: chats)
        }

        func restore(_ id: GroupArchive.ID) async throws {
            try await archives.restore(id, workUnits: workUnits, documents: store, chats: chats)
        }

        func cleanUp() {
            store.closeAll()
            try? FileManager.default.removeItem(at: root)
        }
    }

    private static func conversation(_ text: String) -> SavedChatConversation {
        SavedChatConversation(messages: [
            SavedChatMessage(id: UUID(), role: "user", text: text, createdAt: Date(), model: nil)
        ])
    }

    @Test("a group, its documents' discussions and everything nested in it round-trip through an archive")
    func roundTrip() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let clone = try await fixture.workUnits.createClone(repositoryURLString: "https://github.com/owner/repo.git",
                                                            issueReference: nil)
        let child = try fixture.workUnits.createGroup(title: "Notes", parentID: clone.id)
        let readme = try fixture.file("README.md", in: clone.worktreeURL, contents: "# Worktree file\n")
        let outside = try fixture.file("plan.md", contents: "# Outside plan\n")
        fixture.store.open(url: readme, workUnitID: clone.id)
        fixture.store.open(url: outside, workUnitID: child.id)
        fixture.store.openTerminal(in: clone.worktreeURL, workUnitID: clone.id)
        let topLevel = try fixture.file("loose.md")
        fixture.store.open(url: topLevel)
        let chatKey = ChatScope.workUnitKeyPrefix + child.id.uuidString
        fixture.chats.importConversations([chatKey: Self.conversation("hello"),
                                           readme.path: Self.conversation("about the readme"),
                                           topLevel.path: Self.conversation("stays")])
        let unitDirectory = clone.worktreeURL.deletingLastPathComponent()

        let archive = try await fixture.archive(clone.id)

        // Everything in the subtree left the app and the disk; the loose tab stayed.
        #expect(fixture.workUnits.units.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: unitDirectory.path))
        #expect(fixture.store.documents.map(\.url) == [topLevel])
        #expect(fixture.store.terminals.isEmpty)
        #expect(fixture.chats.conversation(for: chatKey).messages.isEmpty)
        #expect(fixture.chats.conversation(for: readme.path).messages.isEmpty)
        #expect(fixture.chats.conversation(for: topLevel.path).messages.map(\.text) == ["stays"])
        #expect(Set(archive.conversations.keys) == [chatKey, readme.path])
        #expect(fixture.archives.archives.map(\.id) == [archive.id])
        #expect(archive.payloadBytes > 0)
        #expect(archive.units.map(\.unit.id) == [clone.id, child.id])
        // Only the document outside the worktree is bundled as a copy.
        #expect(Array(archive.bundledFiles.keys) == [outside.path])
        #expect(FileManager.default.fileExists(atPath: fixture.archives.payloadURL(archive.id).path))

        // The outside file disappears meanwhile; restore writes the copy back.
        try FileManager.default.removeItem(at: outside)
        try await fixture.restore(archive.id)

        #expect(fixture.workUnits.units.map(\.id) == [clone.id, child.id])
        #expect(fixture.workUnits.unit(child.id)?.parentID == clone.id)
        #expect(fixture.workUnits.selectedWorkUnitID == clone.id)
        #expect(try String(contentsOf: readme, encoding: .utf8) == "# Worktree file\n")
        #expect(try String(contentsOf: outside, encoding: .utf8) == "# Outside plan\n")
        #expect(fixture.store.documents(inWorkUnit: clone.id).map(\.url) == [readme])
        #expect(fixture.store.documents(inWorkUnit: child.id).map(\.url) == [outside])
        #expect(fixture.store.terminals(inWorkUnit: clone.id).count == 1)
        #expect(fixture.chats.conversation(for: chatKey).messages.map(\.text) == ["hello"])
        #expect(fixture.chats.conversation(for: readme.path).messages.map(\.text) == ["about the readme"])
        // The archive is gone once everything is back.
        #expect(fixture.archives.archives.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.archives.payloadURL(archive.id).path))
    }

    @Test("a bundled copy never overwrites a file that still exists")
    func bundledCopyDoesNotOverwrite() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let group = try fixture.workUnits.createGroup(title: "Plans")
        let plan = try fixture.file("plan.md", contents: "old\n")
        fixture.store.open(url: plan, workUnitID: group.id)

        let archive = try await fixture.archive(group.id)
        try "new\n".write(to: plan, atomically: true, encoding: .utf8)
        try await fixture.restore(archive.id)

        #expect(try String(contentsOf: plan, encoding: .utf8) == "new\n")
    }

    @Test("unsaved edits in the group block archiving and change nothing")
    func unsavedEditsBlock() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let group = try fixture.workUnits.createGroup(title: "Drafts")
        let note = try fixture.file("note.md")
        fixture.store.open(url: note, workUnitID: group.id)
        let document = try #require(fixture.store.documents.first)
        fixture.store.edit(document.id, text: "# Changed\n")

        await #expect(throws: ArchiveError.unsavedDocuments(["note.md"])) {
            try await fixture.archive(group.id)
        }
        #expect(fixture.workUnits.unit(group.id) != nil)
        #expect(fixture.store.documents.count == 1)
        #expect(fixture.archives.archives.isEmpty)
    }

    @Test("a failed compression reopens the tabs and keeps the group")
    func tarFailureRollsBack() async throws {
        let fixture = Fixture(tar: { _ in throw ArchiveError.tarFailed("disk full") })
        defer { fixture.cleanUp() }
        let group = try fixture.workUnits.createGroup(title: "Drafts")
        let note = try fixture.file("note.md")
        fixture.store.open(url: note, workUnitID: group.id)

        await #expect(throws: ArchiveError.tarFailed("disk full")) {
            try await fixture.archive(group.id)
        }
        #expect(fixture.workUnits.unit(group.id) != nil)
        #expect(fixture.store.documents(inWorkUnit: group.id).map(\.url) == [note])
        #expect(fixture.archives.archives.isEmpty)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: fixture.archivesDirectory.path)) ?? []
        #expect(leftovers.isEmpty)
    }

    @Test("a folder already at the restore target keeps the archive and changes nothing")
    func restoreConflict() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let clone = try await fixture.workUnits.createClone(repositoryURLString: "https://github.com/owner/repo.git",
                                                            issueReference: nil)
        let unitDirectory = clone.worktreeURL.deletingLastPathComponent()
        let archive = try await fixture.archive(clone.id)
        try FileManager.default.createDirectory(at: unitDirectory, withIntermediateDirectories: true)

        await #expect(throws: ArchiveError.folderExists(unitDirectory.path)) {
            try await fixture.restore(archive.id)
        }
        #expect(fixture.workUnits.units.isEmpty)
        #expect(fixture.archives.archives.map(\.id) == [archive.id])
    }

    @Test("a restored group returns under its parent, or to the top level when the parent is gone")
    func restoreParent() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let parent = try fixture.workUnits.createGroup(title: "Release")
        let child = try fixture.workUnits.createGroup(title: "Notes", parentID: parent.id)

        let first = try await fixture.archive(child.id)
        #expect(fixture.workUnits.units.map(\.id) == [parent.id])
        try await fixture.restore(first.id)
        #expect(fixture.workUnits.unit(child.id)?.parentID == parent.id)

        let second = try await fixture.archive(child.id)
        try fixture.workUnits.delete(parent.id)
        try await fixture.restore(second.id)
        #expect(fixture.workUnits.unit(child.id)?.parentID == nil)
        #expect(fixture.workUnits.topLevelUnits.map(\.id) == [child.id])
    }

    @Test("archives are listed from disk on launch and delete removes both files")
    func listAndDelete() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let group = try fixture.workUnits.createGroup(title: "Plans")
        let archive = try await fixture.archive(group.id)

        let reopened = ArchiveStore(directory: fixture.archivesDirectory)
        #expect(reopened.archives.map(\.id) == [archive.id])
        #expect(reopened.archives.first?.title == "Plans")

        try reopened.delete(archive.id)
        #expect(reopened.archives.isEmpty)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: fixture.archivesDirectory.path)
        #expect(remaining.isEmpty)
    }

    @Test("the outline indents nested groups under the archived root")
    func outlineDepths() {
        let root = WorkUnit(title: "Root", parentID: UUID())
        let child = WorkUnit(title: "Child", parentID: root.id)
        let grandchild = WorkUnit(title: "Grandchild", parentID: child.id)
        let sibling = WorkUnit(title: "Sibling", parentID: root.id)
        let archive = GroupArchive(
            id: UUID(), title: "Root", archivedAt: Date(),
            units: [root, child, grandchild, sibling].map { ArchivedUnit(unit: $0, payloadPath: nil) },
            tabs: SavedView(name: "Root", paths: []),
            conversations: [:], bundledFiles: [:], payloadBytes: 0)

        #expect(archive.outline.map(\.depth) == [0, 1, 2, 1])
    }

    @Test("a group soft-archived by an older build loads as an active group")
    func legacySoftArchivedRecordLoads() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let id = UUID()
        let legacy: [String: Any] = [
            "id": id.uuidString,
            "kind": "group",
            "title": "Old",
            "createdAt": "2026-01-01T00:00:00Z",
            "archivedAt": "2026-02-01T00:00:00Z"
        ]
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [legacy])
            .write(to: fixture.root.appendingPathComponent("reviews.json"))

        let reopened = WorkUnitStore(reviewsDirectory: fixture.reviewsDirectory) { _, _ in "" }
        #expect(reopened.topLevelUnits.map(\.id) == [id])
    }

    // MARK: - Relocation

    /// A hand-built archive as it would come from a `/Users/<name>` layout,
    /// so re-basing can be exercised without a second real machine.
    private static func portableArchive(reviewsFolder: String) -> GroupArchive {
        let unit = WorkUnit(sourceURL: URL(string: "https://github.com/owner/repo/pull/1")!,
                            kind: .pullRequest,
                            title: "owner/repo #1",
                            worktreePath: reviewsFolder + "/owner-repo-1-AB12CD34/worktree",
                            labelIDs: [],
                            colorHex: nil,
                            createdAt: Date(),
                            parentID: nil,
                            baseFolderPath: "/Users/sam/Docs/Plans")
        let worktree = reviewsFolder + "/owner-repo-1-AB12CD34/worktree"
        return GroupArchive(
            id: UUID(), title: "owner/repo #1", archivedAt: Date(),
            units: [ArchivedUnit(unit: unit, payloadPath: "owner-repo-1-AB12CD34")],
            tabs: SavedView(name: "owner/repo #1",
                            paths: [worktree + "/README.md", "/Users/sam/Docs/plan.md"],
                            selectedPath: "/Users/sam/Docs/plan.md",
                            terminals: [SavedTerminal(id: UUID(), directory: worktree,
                                                     workUnitID: unit.id.uuidString)],
                            fileBrowsers: [SavedFileBrowser(id: UUID(), root: worktree,
                                                            workUnitID: unit.id.uuidString)],
                            selection: SavedSelection(documentPath: worktree + "/README.md")),
            conversations: [ChatScope.workUnitKeyPrefix + unit.id.uuidString: Self.conversation("group"),
                            "/Users/sam/Docs/plan.md": Self.conversation("plan")],
            bundledFiles: ["/Users/sam/Docs/plan.md": "1-plan.md",
                           "/opt/shared/keep.md": "0-keep.md"],
            payloadBytes: 0)
    }

    @Test("re-basing moves reviews-tree paths onto the local reviews folder and outside paths onto the local home")
    func rebasesOntoLocalFolders() {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let archive = Self.portableArchive(reviewsFolder: "/Users/sam/Library/Application Support/MarkdownViewer/Reviews")
        let reviews = home + "/Library/Application Support/MarkdownViewer/Reviews"
        let worktree = reviews + "/owner-repo-1-AB12CD34/worktree"

        let moved = archive.relocated(toReviewsFolder: URL(fileURLWithPath: reviews))

        #expect(moved.units.first?.unit.worktreePath == worktree)
        #expect(moved.units.first?.unit.baseFolderPath == home + "/Docs/Plans")
        #expect(moved.tabs.paths == [worktree + "/README.md", home + "/Docs/plan.md"])
        #expect(moved.tabs.selectedPath == home + "/Docs/plan.md")
        #expect(moved.tabs.terminals?.first?.directory == worktree)
        #expect(moved.tabs.fileBrowsers?.first?.root == worktree)
        #expect(moved.tabs.selection?.documentPath == worktree + "/README.md")
        #expect(Set(moved.conversations.keys) == [ChatScope.workUnitKeyPrefix + archive.units[0].unit.id.uuidString,
                                                  home + "/Docs/plan.md"])
        #expect(moved.bundledFiles == [home + "/Docs/plan.md": "1-plan.md",
                                       "/opt/shared/keep.md": "0-keep.md"])
        // The original is untouched; rewriting never reaches back into it.
        #expect(archive.units.first?.unit.worktreePath
                == "/Users/sam/Library/Application Support/MarkdownViewer/Reviews/owner-repo-1-AB12CD34/worktree")
    }

    @Test("an archive already matching the reviews folder — or one with no worktrees — is returned unchanged")
    func relocationNoop() {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let reviews = home + "/Library/Application Support/MarkdownViewer/Reviews"
        let matching = Self.portableArchive(reviewsFolder: reviews)
        let moved = matching.relocated(toReviewsFolder: URL(fileURLWithPath: reviews))
        #expect(moved.units == matching.units)
        #expect(moved.tabs == matching.tabs)
        #expect(moved.bundledFiles == matching.bundledFiles)

        // Groups without worktrees pin no reviews folder, so nothing can be
        // re-based and every path keeps its location.
        let group = WorkUnit(title: "Notes")
        let empty = GroupArchive(id: UUID(), title: "Notes", archivedAt: Date(),
                                 units: [ArchivedUnit(unit: group, payloadPath: nil)],
                                 tabs: SavedView(name: "Notes", paths: ["/Users/sam/Docs/plan.md"]),
                                 conversations: [:],
                                 bundledFiles: ["/Users/sam/Docs/plan.md": "0-plan.md"],
                                 payloadBytes: 0)
        let unchanged = empty.relocated(toReviewsFolder: URL(fileURLWithPath: reviews))
        #expect(unchanged.tabs == empty.tabs)
        #expect(unchanged.bundledFiles == empty.bundledFiles)
    }

    @Test("re-basing moves a payload-less group's chosen folder too")
    func rebasesPayloadlessGroupFolder() {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let archive = Self.portableArchive(reviewsFolder: "/Users/sam/Library/Application Support/MarkdownViewer/Reviews")
        // A nested group with a user-chosen folder rides with no payload —
        // the folder stayed on the archived machine — but its path still
        // re-bases onto this machine's home.
        var withGroup = archive
        let group = WorkUnit(title: "Plans", baseFolderPath: "/Users/sam/Docs/Plans")
        withGroup.units.append(ArchivedUnit(unit: group, payloadPath: nil))

        let reviews = home + "/Library/Application Support/MarkdownViewer/Reviews"
        let moved = withGroup.relocated(toReviewsFolder: URL(fileURLWithPath: reviews))

        #expect(moved.units.last?.unit.baseFolderPath == home + "/Docs/Plans")
    }

    @Test("restoring where the reviews folder lives elsewhere re-bases everything onto it")
    func restoreOnAnotherMachine() async throws {
        let source = Fixture()
        defer { source.cleanUp() }
        let clone = try await source.workUnits.createClone(repositoryURLString: "https://github.com/owner/repo.git",
                                                           issueReference: nil)
        let child = try source.workUnits.createGroup(title: "Notes", parentID: clone.id)
        let payloadPath = try #require(source.workUnits.managedRelativePath(of: clone))
        let readme = try source.file("README.md", in: clone.worktreeURL, contents: "# Worktree file\n")
        let plan = try source.file("plan.md")
        source.store.open(url: readme, workUnitID: clone.id)
        source.store.open(url: plan, workUnitID: child.id)
        let chatKey = ChatScope.workUnitKeyPrefix + child.id.uuidString
        source.chats.importConversations([chatKey: Self.conversation("hello"),
                                           readme.path: Self.conversation("about the readme")])
        // The clone also carries a base folder under the old reviews tree,
        // as "create a folder for this group" makes.
        let baseFolder = try source.workUnits.createGroupFolder(named: "scratch")
        source.workUnits.setBaseFolder(baseFolder.path, for: clone.id)

        let archive = try await source.archive(clone.id)

        // The "other machine": a store whose reviews folder has a different
        // absolute path, reading the same archives directory.
        let destination = Fixture(archivesDirectory: source.archivesDirectory)
        defer { destination.cleanUp() }
        // The outside document is gone there, so only the archive's bundled
        // copy can bring it back — at its recorded path, since a temporary
        // folder pins no home folder to re-base onto.
        try FileManager.default.removeItem(at: plan)
        try await destination.restore(archive.id)

        let worktree = destination.reviewsDirectory
            .appendingPathComponent(payloadPath, isDirectory: true)
            .appendingPathComponent("worktree", isDirectory: true)
        #expect(destination.workUnits.unit(clone.id)?.worktreePath == worktree.path)
        #expect(destination.workUnits.unit(clone.id)?.baseFolderPath
                == destination.reviewsDirectory
                    .appendingPathComponent(baseFolder.lastPathComponent, isDirectory: true).path)
        #expect(destination.workUnits.unit(child.id)?.parentID == clone.id)
        #expect(FileManager.default.fileExists(
            atPath: worktree.appendingPathComponent("README.md").path))
        #expect(destination.store.documents(inWorkUnit: clone.id).map(\.url)
                == [worktree.appendingPathComponent("README.md")])
        // The transcript keys follow the paths; the group key is untouched.
        #expect(destination.chats.conversation(
            for: worktree.appendingPathComponent("README.md").path).messages.map(\.text)
            == ["about the readme"])
        #expect(destination.chats.conversation(for: chatKey).messages.map(\.text) == ["hello"])
        // The outside document's bundled copy came back at its recorded path.
        #expect(destination.store.documents(inWorkUnit: child.id).map(\.url) == [plan])
        #expect(try String(contentsOf: plan, encoding: .utf8) == "# Note\n")
        // The moved worktree's gitdir was repaired, and nothing landed at
        // the old reviews folder.
        #expect(destination.recorder.commands.contains(["worktree", "repair", worktree.path]))
        #expect(!FileManager.default.fileExists(
            atPath: source.reviewsDirectory.appendingPathComponent(payloadPath, isDirectory: true).path))
        #expect(destination.archives.archives.isEmpty)
    }

    @Test("OpenCode sessions ride along as handoff files and come back with the worktree")
    func openCodeHandoffRidesAlong() async throws {
        // A fixture database holding one session that ran in the clone's
        // worktree, under the fixture's own data folder.
        let dataDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("archive-tests-data-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        defer { try? FileManager.default.removeItem(at: dataDirectory) }
        let fixture = Fixture(openCodeDataDirectories: [dataDirectory])
        defer { fixture.cleanUp() }
        let clone = try await fixture.workUnits.createClone(repositoryURLString: "https://github.com/owner/repo.git",
                                                            issueReference: nil)
        try makeOpenCodeDatabase(at: dataDirectory, sessions: [
            OpenCodeSessionFixture(id: "ses_ridealong",
                                   title: "Running the build script",
                                   slug: "shiny-otter",
                                   directory: clone.worktreeURL.path,
                                   createdAt: 0,
                                   messages: [(type: "user", data: #"{"text":"ship it"}"#)]),
        ])

        let archive = try await fixture.archive(clone.id)
        #expect(archive.openCodeSessions?.map(\.id) == ["ses_ridealong"])
        #expect(archive.openCodeSessions?.first?.messageCount == 1)
        // The worktree folder is gone, handoff files are inside the payload.
        try await fixture.restore(archive.id)

        let restoredWorktree = try #require(fixture.workUnits.unit(clone.id)).worktreeURL
        let transcript = try String(contentsOf: restoredWorktree
            .appendingPathComponent("handoff", isDirectory: true)
            .appendingPathComponent("opencode-transcripts", isDirectory: true)
            .appendingPathComponent("shiny-otter-\("ses_ridealong".suffix(8)).md"),
            encoding: .utf8)
        #expect(transcript.contains("# Running the build script"))
        #expect(transcript.contains("ship it"))
        let overview = try String(contentsOf: restoredWorktree
            .appendingPathComponent("handoff", isDirectory: true)
            .appendingPathComponent("handoff.md"), encoding: .utf8)
        #expect(overview.contains("OpenCode handoff"))
        let agents = try String(contentsOf: restoredWorktree.appendingPathComponent("AGENTS.md"),
                                encoding: .utf8)
        #expect(agents.contains("## Prior work"))
        #expect(agents.contains("handoff/handoff.md"))
    }
}
