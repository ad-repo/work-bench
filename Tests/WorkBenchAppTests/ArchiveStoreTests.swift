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
        let workUnits: WorkUnitStore
        let store: DocumentStore
        let chats: ChatStore
        let archives: ArchiveStore

        init(tar: @escaping ArchiveStore.TarRunner = { try ArchiveStore.runTar($0) }) {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("archive-tests-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            reviewsDirectory = root.appendingPathComponent("Reviews", isDirectory: true)
            archivesDirectory = root.appendingPathComponent("Archives", isDirectory: true)
            let recorder = GitRecorder()
            workUnits = WorkUnitStore(reviewsDirectory: reviewsDirectory) { arguments, directory in
                try recorder.run(arguments, in: directory)
            }
            store = DocumentStore(hasLiveTerminalProcess: { _ in false },
                                  removeTerminalSession: { _ in },
                                  sessionDefaults: makeScratchDefaults(),
                                  labels: LabelStore(storageURL: root.appendingPathComponent("labels.json")))
            chats = ChatFixture(chatStorageURL: nil).chat
            archives = ArchiveStore(directory: archivesDirectory, tar: tar)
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
        let child = fixture.workUnits.createGroup(title: "Notes", parentID: clone.id)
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
        let group = fixture.workUnits.createGroup(title: "Plans")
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
        let group = fixture.workUnits.createGroup(title: "Drafts")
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
        let group = fixture.workUnits.createGroup(title: "Drafts")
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
        let parent = fixture.workUnits.createGroup(title: "Release")
        let child = fixture.workUnits.createGroup(title: "Notes", parentID: parent.id)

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
        let group = fixture.workUnits.createGroup(title: "Plans")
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
}
