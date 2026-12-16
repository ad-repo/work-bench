import Foundation
import Testing
@testable import WorkBench

/// Covers the empty grouping feature: groups persist without touching disk,
/// open files can be moved into them (including by drag and drop), labels apply
/// to the group itself, and deleting a group never closes its documents.
@Suite("Empty nesting groups")
@MainActor
struct EmptyGroupTests {

    @MainActor
    private struct Fixture {
        let root: URL
        let reviewsDirectory: URL
        let labels: LabelStore
        let workUnits: WorkUnitStore
        let store: DocumentStore

        init() {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("empty-group-tests-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            self.root = root
            reviewsDirectory = root.appendingPathComponent("Reviews", isDirectory: true)
            labels = LabelStore(storageURL: root.appendingPathComponent("labels.json"))
            // An empty group must never call git; if one does, the test fails
            // loudly instead of silently creating a worktree.
            workUnits = WorkUnitStore(reviewsDirectory: reviewsDirectory) { _, _ in
                throw NSError(domain: "EmptyGroupTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "git must not run for a group"])
            }
            store = DocumentStore(sessionDefaults: makeScratchDefaults(), labels: labels)
        }

        func file(named name: String, contents: String = "# Note\n") throws -> URL {
            let folder = root.appendingPathComponent("Docs", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(name)
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }

    @Test("an empty group persists its title and labels without a worktree")
    func groupPersistsWithoutWorktree() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let label = try #require(fixture.labels.createLabel(named: "Release"))
        let group = try fixture.workUnits.createGroup(title: "  Release notes  ",
                                                  labelIDs: [label.id])

        #expect(group.kind == .group)
        #expect(group.title == "Release notes")
        #expect(group.sourceURL == WorkUnit.emptySourceURL)
        #expect(group.worktreePath.isEmpty)
        #expect(!group.hasWorktree)
        // The group owns a managed workspace folder under the reviews
        // folder, carrying the starter OpenCode project configuration.
        let workspace = try #require(group.baseFolderURL)
        #expect(workspace.standardizedFileURL.path
            .hasPrefix(fixture.reviewsDirectory.standardizedFileURL.path + "/"))
        #expect(FileManager.default.fileExists(atPath: workspace.path))
        let config = workspace.appendingPathComponent(".opencode")
            .appendingPathComponent("opencode.jsonc")
        #expect(FileManager.default.fileExists(atPath: config.path))
        #expect(fixture.workUnits.selectedWorkUnitID == group.id)

        let reopened = WorkUnitStore(reviewsDirectory: fixture.reviewsDirectory) { _, _ in "" }
        let restored = try #require(reopened.unit(group.id))
        #expect(restored.kind == .group)
        #expect(restored.title == "Release notes")
        #expect(restored.labelIDs == [label.id])
        #expect(!restored.hasWorktree)

        fixture.workUnits.rename(group.id, to: "Launch notes")
        fixture.workUnits.toggleLabel(label.id, for: group.id)
        let changed = try #require(fixture.workUnits.unit(group.id))
        #expect(changed.title == "Launch notes")
        #expect(changed.labelIDs.isEmpty)

        try fixture.workUnits.delete(group.id)
        #expect(fixture.workUnits.unit(group.id) == nil)
        // Deleting the group removes its generated workspace with it.
        #expect(!FileManager.default.fileExists(atPath: workspace.path))
    }

    @Test("older work unit records decode without a kind or label IDs")
    func legacyRecordDecodes() throws {
        let json = """
        {
          "id": "0F2C1E60-8A5D-4C0B-9B2C-2A4A5F7A1234",
          "prURL": "https://github.com/owner/repo/pull/12",
          "title": "owner/repo #12",
          "worktreePath": "/tmp/reviews/owner-repo-12-1A2B3C4D/worktree",
          "createdAt": "2025-01-02T03:04:05Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let unit = try decoder.decode(WorkUnit.self, from: Data(json.utf8))

        #expect(unit.kind == .pullRequest)
        #expect(unit.labelIDs.isEmpty)
        #expect(unit.sourceURL.absoluteString == "https://github.com/owner/repo/pull/12")
        #expect(unit.hasWorktree)
    }

    @Test("moving an open document into a group survives a saved view")
    func documentMoveSurvivesSavedView() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let url = try fixture.file(named: "notes.md")
        fixture.store.open(url: url)
        let document = try #require(fixture.store.selectedDocument)
        let group = try fixture.workUnits.createGroup(title: "Notes")
        fixture.store.moveDocument(document.id, to: group.id)

        #expect(fixture.store.documents(inWorkUnit: group.id).map(\.id) == [document.id])
        #expect(fixture.store.selectedDocument?.id == document.id)

        let views = SavedViewStore(storageURL: fixture.root.appendingPathComponent("views.json"))
        let view = try #require(fixture.store.saveCurrentView(named: "Nested", into: views))
        #expect(view.workUnitIDs == [group.id.uuidString])

        fixture.store.moveDocument(document.id, to: nil)
        #expect(fixture.store.documents(inWorkUnit: group.id).isEmpty)

        fixture.store.open(view)
        let restored = try #require(fixture.store.documents.first { $0.url == url })
        #expect(restored.workUnitID == group.id)
    }

    @Test("deleting a group keeps its documents open at the top level")
    func deletingGroupUnnestsDocuments() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let url = try fixture.file(named: "draft.md", contents: "# Unsaved draft\n")
        fixture.store.open(url: url)
        let document = try #require(fixture.store.selectedDocument)
        fixture.store.edit(document.id, text: "# Edited draft\n")
        let group = try fixture.workUnits.createGroup(title: "Drafts")
        fixture.store.moveDocument(document.id, to: group.id)

        try fixture.workUnits.delete(group.id)
        fixture.store.unnestDocuments(inWorkUnit: group.id)

        #expect(fixture.store.documents.map(\.id) == [document.id])
        #expect(fixture.store.documents.first?.workUnitID == nil)
        #expect(fixture.store.documents.first?.markdown == "# Edited draft\n")
        #expect(fixture.store.documents.first?.isDirty == true)
    }

    @Test("dropping file URLs onto a group moves open files and opens new ones there")
    func droppedFilesMoveIntoGroup() async throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let firstURL = try fixture.file(named: "first.md")
        let secondURL = try fixture.file(named: "second.txt")
        fixture.store.open(url: firstURL)
        let first = try #require(fixture.store.selectedDocument)
        let group = try fixture.workUnits.createGroup(title: "Dropped")

        let accepted = fixture.store.moveDroppedFiles([
            NSItemProvider(object: firstURL as NSURL),
            NSItemProvider(object: secondURL as NSURL)
        ], to: group.id)

        #expect(accepted)
        #expect(await waitUntil {
            fixture.store.documents.count == 2
                && fixture.store.documents.allSatisfy { $0.workUnitID == group.id }
        })
        #expect(fixture.store.documents.first { $0.id == first.id }?.workUnitID == group.id)
        #expect(fixture.store.documents(inWorkUnit: group.id).count == 2)

        let rejected = fixture.store.moveDroppedFiles([
            NSItemProvider(object: "not a file" as NSString)
        ], to: group.id)
        #expect(!rejected)
    }

    @Test("group search matches titles and labels, not the placeholder URL")
    func groupSearchAndRowIdentity() {
        let release = WorkUnit(title: "Release notes", labelIDs: [UUID()])
        let launch = WorkUnit(title: "Launch", labelIDs: [])
        let labelNamesByID = [release.labelIDs[0]: "Planning"]
        let units = [release, launch]

        #expect(SidebarItem.workUnits(matchingQuery: "release", in: units).map(\.id) == [release.id])
        #expect(SidebarItem.workUnits(matchingQuery: "empty-group", in: units).isEmpty)
        #expect(SidebarItem.workUnits(matchingQuery: "planning",
                                      in: units,
                                      labelNamesByID: labelNamesByID).map(\.id) == [release.id])

        let item = SidebarItem.workUnit(release)
        let rowID = SidebarItem.workUnitRowID(for: release.id)
        #expect(item.id == rowID)
        #expect(item.title == "Release notes")
        #expect(item.fileName == "Empty group")
        #expect(SidebarItem.workUnitID(fromRowID: rowID) == release.id)
        #expect(SidebarItem.workUnitID(fromRowID: SidebarItem.groupChatRowID(for: release.id)) == nil)
    }

    @Test("a selected group owns a new terminal in its workspace")
    func selectedGroupOwnsTerminalInWorkspace() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let group = try fixture.workUnits.createGroup(title: "Loose files")
        let workspace = try #require(group.baseFolderURL)
        #expect(FileManager.default.fileExists(atPath: workspace.path))
        let terminal = fixture.store.openTerminalInActiveWorkUnit(workUnits: fixture.workUnits)

        #expect(terminal.workUnitID == group.id)
        #expect(terminal.workingDirectory == workspace)
        #expect(terminal.title != TerminalTab.worktreeConsoleTitle)
        #expect(fixture.workUnits.selectedWorkUnitID == group.id)
    }

    @Test("creating a named Markdown file adds it to the chosen group")
    func namedMarkdownIsAddedToGroup() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let folder = fixture.root.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("Release plan.md")
        let group = try fixture.workUnits.createGroup(title: "Planning")

        let document = try #require(try fixture.store.openNewMarkdown(at: target,
                                                                      workUnitID: group.id))

        #expect(try String(contentsOf: target, encoding: .utf8) == "# Release plan\n")
        #expect(document.url == target.standardizedFileURL)
        #expect(document.workUnitID == group.id)
        #expect(fixture.store.documents(inWorkUnit: group.id).map(\.id) == [document.id])
    }

    @Test("a terminal explicitly added to a group keeps a normal tab title")
    func terminalCanBeAddedToGroup() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let url = try fixture.file(named: "selected.md")
        fixture.store.open(url: url)
        let group = try fixture.workUnits.createGroup(title: "Scratch")
        let terminal = fixture.store.openTerminal(inGroup: group)

        #expect(terminal.workUnitID == group.id)
        #expect(terminal.workingDirectory == group.baseFolderURL)
        #expect(!terminal.usesFixedTitle)
        #expect(terminal.title != TerminalTab.worktreeConsoleTitle)
        #expect(fixture.store.selectedTerminalID == terminal.id)
    }

    @Test("opening files with a group nests new and already-open tabs there")
    func filesCanBeAddedToGroup() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let firstURL = try fixture.file(named: "first.md")
        let secondURL = try fixture.file(named: "second.md")
        fixture.store.open(urls: [firstURL])
        let first = try #require(fixture.store.selectedDocument)
        let group = try fixture.workUnits.createGroup(title: "Reading")

        fixture.store.open(urls: [firstURL, secondURL], workUnitID: group.id)

        #expect(fixture.store.documents.count == 2)
        #expect(fixture.store.documents.allSatisfy { $0.workUnitID == group.id })
        #expect(fixture.store.documents.first { $0.id == first.id }?.workUnitID == group.id)
        #expect(fixture.store.documents(inWorkUnit: group.id).count == 2)
    }
}
