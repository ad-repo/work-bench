import Foundation
import Testing
@testable import WorkBench

/// Covers a group's managed workspace folder: created with the group, the
/// starter `.opencode/opencode.jsonc` it carries, lazy migration of groups
/// from before workspaces existed, and how the workspace rides through
/// archives and relocation onto another reviews folder.
@Suite("Group workspaces")
@MainActor
struct GroupWorkspaceTests {

    @MainActor
    private struct Fixture {
        let root: URL
        let reviewsDirectory: URL
        let archivesDirectory: URL
        let workUnits: WorkUnitStore
        let store: DocumentStore
        let chats: ChatStore
        let archives: ArchiveStore

        init() {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("group-workspace-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            self.root = root
            reviewsDirectory = root.appendingPathComponent("Reviews", isDirectory: true)
            archivesDirectory = root.appendingPathComponent("Archives", isDirectory: true)
            workUnits = WorkUnitStore(reviewsDirectory: reviewsDirectory) { _, _ in
                throw NSError(domain: "GroupWorkspaceTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "git must not run for a group"])
            }
            store = DocumentStore(sessionDefaults: makeScratchDefaults(),
                                  labels: LabelStore(storageURL: root.appendingPathComponent("labels.json")))
            chats = ChatFixture(chatStorageURL: nil).chat
            archives = ArchiveStore(directory: archivesDirectory)
        }

        func cleanUp() {
            store.closeAll()
            try? FileManager.default.removeItem(at: root)
        }

        func file(_ name: String, in folder: URL, contents: String = "# Note\n") throws -> URL {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(name)
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }

    @Test("the generated workspace name is recognized as app-owned")
    func generatedNamesAreRecognized() {
        #expect(WorkUnitStore.isGeneratedUnitDirectoryName("group-release-notes-1a2b3c4d"))
        #expect(WorkUnitStore.isGeneratedUnitDirectoryName("group-workspace-1a2b3c4d"))
        #expect(!WorkUnitStore.isGeneratedUnitDirectoryName("group-notes"))
        #expect(!WorkUnitStore.isGeneratedUnitDirectoryName("release-notes-1a2b3c4d"))
    }

    @Test("a group created without a base folder gets a managed workspace with the OpenCode starter")
    func createdGroupOwnsWorkspace() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Release Notes")

        let workspace = try #require(group.baseFolderURL)
        #expect(workspace.deletingLastPathComponent().standardizedFileURL
                == fixture.reviewsDirectory.standardizedFileURL)
        #expect(WorkUnitStore.isGeneratedUnitDirectoryName(workspace.lastPathComponent))
        let config = workspace.appendingPathComponent(".opencode")
            .appendingPathComponent("opencode.jsonc")
        #expect(FileManager.default.fileExists(atPath: config.path))
        #expect(fixture.workUnits.isManagedUnitDirectory(workspace))
        #expect(fixture.workUnits.managedRelativePath(of: group) == workspace.lastPathComponent)
    }

    @Test("the starter template points at env substitution, never literal secrets")
    func starterTemplateKeepsSecretsOut() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Release Notes")
        let config = try #require(group.baseFolderURL)
            .appendingPathComponent(".opencode")
            .appendingPathComponent("opencode.jsonc")

        let contents = try String(contentsOf: config, encoding: .utf8)
        // The template is valid JSONC the restoring machine's OpenCode can
        // read: the schema field, and an empty servers map to fill in.
        #expect(contents.contains("\"$schema\": \"https://opencode.ai/config.json\""))
        #expect(contents.contains("\"servers\": {}"))
        // The convention that keeps credentials out of archives is stated in
        // the file itself, so whoever edits it sees it.
        #expect(contents.contains("{env:NAME}"))
    }

    @Test("a group from before workspaces existed gets one the first time a tab needs it")
    func legacyGroupMigratesLazily() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Legacy")
        // Recreate a pre-workspace record: no base folder, and nothing on
        // disk under the reviews folder, which never existed for it.
        try FileManager.default.removeItem(at: try #require(group.baseFolderURL))
        try FileManager.default.removeItem(at: fixture.reviewsDirectory)
        fixture.workUnits.setBaseFolder(nil, for: group.id)
        let stripped = try #require(fixture.workUnits.unit(group.id))
        #expect(stripped.baseFolderPath == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.reviewsDirectory.path))

        let workspace = try #require(fixture.workUnits.ensureWorkspace(for: group.id))

        #expect(WorkUnitStore.isGeneratedUnitDirectoryName(workspace.lastPathComponent))
        #expect(FileManager.default.fileExists(atPath: workspace.appendingPathComponent(".opencode")
            .appendingPathComponent("opencode.jsonc").path))
        // The migrated record persists with its new workspace.
        let reopened = WorkUnitStore(reviewsDirectory: fixture.reviewsDirectory) { _, _ in "" }
        let restored = try #require(reopened.unit(group.id))
        #expect(restored.baseFolderURL?.standardizedFileURL == workspace.standardizedFileURL)
        // Repeated calls keep the same folder rather than making new ones.
        #expect(fixture.workUnits.ensureWorkspace(for: group.id)?.standardizedFileURL
                == workspace.standardizedFileURL)
    }

    @Test("ensureWorkspace leaves a user-chosen base folder alone")
    func chosenFolderSurvivesEnsure() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let chosen = fixture.root.appendingPathComponent("Plans", isDirectory: true)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        let group = try fixture.workUnits.createGroup(title: "Plans", baseFolderPath: chosen.path)

        let workspace = try #require(fixture.workUnits.ensureWorkspace(for: group.id))

        #expect(workspace.standardizedFileURL == chosen.standardizedFileURL)
        let restored = try #require(fixture.workUnits.unit(group.id))
        #expect(restored.baseFolderURL?.standardizedFileURL == chosen.standardizedFileURL)
        #expect(fixture.workUnits.managedRelativePath(of: group) == nil)
    }

    @Test("a chosen folder that is only unavailable keeps its path instead of being replaced")
    func unavailableChosenFolderIsPreserved() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        // The folder lives on a disk that is not mounted here.
        let unmounted = "/Volumes/NotMounted-\(UUID().uuidString)/Plans"
        let group = try fixture.workUnits.createGroup(title: "Plans", baseFolderPath: unmounted)

        // No workspace can be resolved and — the point — nothing replaces
        // the chosen path, so remounting the disk brings the group back.
        #expect(fixture.workUnits.ensureWorkspace(for: group.id) == nil)
        let preserved = try #require(fixture.workUnits.unit(group.id))
        #expect(preserved.baseFolderPath == unmounted)
        #expect(fixture.workUnits.managedRelativePath(of: group) == nil)
    }

    @Test("a regular file where the chosen folder was is not a workspace")
    func fileWhereFolderWasIsNotAWorkspace() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        // A sync client replaced the folder with a file, say. The file is
        // not handed out as a workspace, and its path is kept.
        let impostor = fixture.root.appendingPathComponent("Plans")
        try "# not a folder".write(to: impostor, atomically: true, encoding: .utf8)
        let group = try fixture.workUnits.createGroup(title: "Plans", baseFolderPath: impostor.path)

        #expect(fixture.workUnits.ensureWorkspace(for: group.id) == nil)
        let preserved = try #require(fixture.workUnits.unit(group.id))
        #expect(preserved.baseFolderPath == impostor.path)
    }

    @Test("new terminal, Markdown and file-browser tabs open in the group's workspace")
    func newTabsOpenInWorkspace() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Scratch")

        NewTabActions.addTerminal(store: fixture.store, workUnits: fixture.workUnits, to: group)
        NewTabActions.addMarkdown(store: fixture.store, workUnits: fixture.workUnits, to: group)
        NewTabActions.addFileBrowser(store: fixture.store, workUnits: fixture.workUnits, to: group)

        let workspace = try #require(group.baseFolderURL)
        #expect(fixture.store.terminals.last?.workingDirectory.standardizedFileURL
                == workspace.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath:
                workspace.appendingPathComponent("Untitled.md").path))
        #expect(fixture.store.documents.last?.workUnitID == group.id)
        #expect(fixture.store.fileBrowsers.last?.rootURL.standardizedFileURL
                == workspace.standardizedFileURL)
    }

    @Test("a group's workspace rides through an archive and back")
    func workspaceRoundTripsThroughArchive() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Scratch")
        let workspace = try #require(group.baseFolderURL)
        let inside = try fixture.file("inside.md", in: workspace, contents: "# Inside\n")
        let outside = try fixture.file("outside.md",
                                       in: fixture.root.appendingPathComponent("Docs"),
                                       contents: "# Outside\n")
        fixture.store.open(url: inside, workUnitID: group.id)
        fixture.store.open(url: outside, workUnitID: group.id)

        let archive = try await fixture.archives.archive(group.id,
                                                         workUnits: fixture.workUnits,
                                                         documents: fixture.store,
                                                         chats: fixture.chats)

        // The workspace folder is what the payload carries for the group,
        // and the document inside it rides there — not in bundled files.
        let entry = try #require(archive.units.first)
        #expect(entry.payloadPath == workspace.lastPathComponent)
        #expect(!FileManager.default.fileExists(atPath: workspace.path))
        #expect(Set(archive.bundledFiles.keys) == [outside.standardizedFileURL.path])

        try await fixture.archives.restore(archive.id,
                                           workUnits: fixture.workUnits,
                                           documents: fixture.store,
                                           chats: fixture.chats)

        #expect(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("inside.md").path))
        let restored = try #require(fixture.workUnits.unit(group.id))
        #expect(restored.baseFolderURL?.standardizedFileURL == workspace.standardizedFileURL)
        #expect(fixture.store.documents.count == 2)
    }

    @Test("a workspace's .opencode configuration rides through an archive")
    func openCodeConfigurationRidesThroughArchive() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        let workspace = try #require(group.baseFolderURL)
        // The user filled the starter template in — an MCP server that rides
        // along to a restoring worker's OpenCode.
        let config = workspace.appendingPathComponent(".opencode", isDirectory: true)
        let configURL = config.appendingPathComponent("opencode.jsonc")
        try """
        {
          "$schema": "https://opencode.ai/config.json",
          "mcp": { "servers": { "fetch": { "type": "http", "url": "http://localhost:9" } } }
        }
        """.write(to: configURL, atomically: true, encoding: .utf8)

        let archive = try await fixture.archives.archive(group.id,
                                                         workUnits: fixture.workUnits,
                                                         documents: fixture.store,
                                                         chats: fixture.chats)
        #expect(!FileManager.default.fileExists(atPath: workspace.path))

        try await fixture.archives.restore(archive.id,
                                           workUnits: fixture.workUnits,
                                           documents: fixture.store,
                                           chats: fixture.chats)

        // The dot-directory survived the tarball, so a restoring worker's
        // OpenCode picks the group's MCP servers up automatically.
        let restoredConfig = try String(contentsOf: configURL, encoding: .utf8)
        #expect(restoredConfig.contains("\"fetch\""))
    }

    @Test("an archive of group workspaces re-bases onto a different reviews folder")
    func workspaceArchiveRebases() {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let oldReviews = "/Users/sam/Library/Application Support/MarkdownViewer/Reviews"
        let oldWorkspace = oldReviews + "/group-notes-ab12cd34"
        let group = WorkUnit(title: "Notes",
                             baseFolderPath: oldWorkspace)
        let archive = GroupArchive(
            id: UUID(), title: "Notes", archivedAt: Date(),
            units: [ArchivedUnit(unit: group, payloadPath: "group-notes-ab12cd34")],
            tabs: SavedView(name: "Notes",
                            paths: [oldWorkspace + "/plan.md"],
                            selectedPath: oldWorkspace + "/plan.md"),
            conversations: [:],
            bundledFiles: [:],
            payloadBytes: 0)

        let newReviews = home + "/Library/Application Support/MarkdownViewer/Reviews"
        let moved = archive.relocated(toReviewsFolder: URL(fileURLWithPath: newReviews))

        let newWorkspace = newReviews + "/group-notes-ab12cd34"
        #expect(moved.units.first?.unit.baseFolderPath == newWorkspace)
        #expect(moved.units.first?.payloadPath == "group-notes-ab12cd34")
        #expect(moved.tabs.paths == [newWorkspace + "/plan.md"])
        #expect(moved.tabs.selectedPath == newWorkspace + "/plan.md")
        // The original is untouched; rewriting never reaches back into it.
        #expect(archive.units.first?.unit.baseFolderPath == oldWorkspace)
    }
}
