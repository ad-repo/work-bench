import Foundation
import Testing
@testable import WorkBench

/// Covers a group's base folder: the folder new tabs open in, the option to
/// have the app create one like a worktree, and the precedence between a base
/// folder and a git worktree.
@Suite("Group base folders")
@MainActor
struct GroupBaseFolderTests {

    @MainActor
    private struct Fixture {
        let root: URL
        let reviewsDirectory: URL
        let labels: LabelStore
        let workUnits: WorkUnitStore
        let store: DocumentStore

        init() {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("group-base-folder-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            self.root = root
            reviewsDirectory = root.appendingPathComponent("Reviews", isDirectory: true)
            labels = LabelStore(storageURL: root.appendingPathComponent("labels.json"))
            workUnits = WorkUnitStore(reviewsDirectory: reviewsDirectory) { _, _ in
                throw NSError(domain: "GroupBaseFolderTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "git must not run for a group"])
            }
            store = DocumentStore(sessionDefaults: makeScratchDefaults(), labels: labels)
        }

        func folder(named name: String) throws -> URL {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }

        func reopened() -> WorkUnitStore {
            WorkUnitStore(reviewsDirectory: reviewsDirectory) { _, _ in "" }
        }
    }

    @Test("creating a group records its issue link and normalized base folder")
    func createGroupRecordsIssueAndFolder() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let base = try fixture.folder(named: "Plans")
        let group = try fixture.workUnits.createGroup(title: " Planning ",
                                                  issueReference: "  OPS-42  ",
                                                  baseFolderPath: base.path)

        #expect(group.issueReference == "OPS-42")
        #expect(group.baseFolderPath == base.standardizedFileURL.path)
        #expect(group.browsingRootURL?.standardizedFileURL == base.standardizedFileURL)

        let restored = try #require(fixture.reopened().unit(group.id))
        #expect(restored.issueReference == "OPS-42")
        #expect(restored.baseFolderPath == base.standardizedFileURL.path)
    }

    @Test("a blank issue is not stored")
    func blankIssueIsDropped() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let group = try fixture.workUnits.createGroup(title: "Notes", issueReference: "   ")
        #expect(group.issueReference == nil)
    }

    @Test("the base folder can be changed and cleared")
    func baseFolderCanChangeAndClear() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let first = try fixture.folder(named: "First")
        let second = try fixture.folder(named: "Second")
        let group = try fixture.workUnits.createGroup(title: "Moving",
                                                  baseFolderPath: first.path)

        fixture.workUnits.setBaseFolder(second.path, for: group.id)
        #expect(fixture.workUnits.unit(group.id)?.baseFolderPath
                == second.standardizedFileURL.path)
        #expect(fixture.reopened().unit(group.id)?.baseFolderPath
                == second.standardizedFileURL.path)

        fixture.workUnits.setBaseFolder(nil, for: group.id)
        #expect(fixture.workUnits.unit(group.id)?.baseFolderPath == nil)
        #expect(fixture.reopened().unit(group.id)?.baseFolderPath == nil)

        fixture.workUnits.setBaseFolder(first.path, for: group.id)
        fixture.workUnits.setBaseFolder("   ", for: group.id)
        #expect(fixture.workUnits.unit(group.id)?.baseFolderPath == nil)
    }

    @Test("an existing base folder wins over the worktree, a missing one falls back")
    func browsingRootPrecedence() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let base = try fixture.folder(named: "Base")
        let worktree = try fixture.folder(named: "Worktree")
        let unit = WorkUnit(sourceURL: URL(string: "https://github.com/owner/repo")!,
                            kind: .clone,
                            title: "repo",
                            worktreePath: worktree.path,
                            baseFolderPath: base.path)

        #expect(unit.browsingRootURL?.standardizedFileURL == base.standardizedFileURL)

        try FileManager.default.removeItem(at: base)
        #expect(unit.browsingRootURL?.standardizedFileURL == worktree.standardizedFileURL)

        #expect(WorkUnit(title: "No folder").browsingRootURL == nil)
    }

    @Test("legacy records decode with no base folder")
    func legacyRecordHasNoBaseFolder() throws {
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

        #expect(unit.baseFolderPath == nil)
        #expect(unit.baseFolderURL == nil)
        #expect(unit.hasWorktree)
    }

    @Test("new tabs added with a group open in its base folder")
    func newTabsUseBaseFolder() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let base = try fixture.folder(named: "Workspace")
        let group = try fixture.workUnits.createGroup(title: "Workspace",
                                                  baseFolderPath: base.path)

        NewTabActions.addTerminal(store: fixture.store, workUnits: fixture.workUnits, to: group)
        let terminal = try #require(fixture.store.terminals.last)
        #expect(terminal.workUnitID == group.id)
        #expect(terminal.workingDirectory.standardizedFileURL == base.standardizedFileURL)
        #expect(!terminal.usesFixedTitle)

        NewTabActions.addFileBrowser(store: fixture.store, workUnits: fixture.workUnits, to: group)
        let browser = try #require(fixture.store.fileBrowsers.last)
        #expect(browser.workUnitID == group.id)
        #expect(browser.rootURL.standardizedFileURL == base.standardizedFileURL)

        NewTabActions.addMarkdown(store: fixture.store, workUnits: fixture.workUnits, to: group)
        let createdURL = base.appendingPathComponent("Untitled.md").standardizedFileURL
        #expect(FileManager.default.fileExists(atPath: createdURL.path))
        #expect(fixture.store.documents.last?.url == createdURL)
        #expect(fixture.store.documents.last?.workUnitID == group.id)
    }

    @Test("a selected group with a base folder owns the new terminal")
    func selectedGroupOwnsTerminal() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let base = try fixture.folder(named: "Scratch")
        let group = try fixture.workUnits.createGroup(title: "Scratch", baseFolderPath: base.path)

        let terminal = fixture.store.openTerminalInActiveWorkUnit(workUnits: fixture.workUnits)

        #expect(fixture.workUnits.selectedWorkUnitID == group.id)
        #expect(terminal.workUnitID == group.id)
        #expect(terminal.workingDirectory.standardizedFileURL == base.standardizedFileURL)
        #expect(!terminal.usesFixedTitle)
    }

    @Test("the app can create a managed folder for a group")
    func createsManagedGroupFolder() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let folder = try fixture.workUnits.createGroupFolder(named: "Release Notes")
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
        #expect(folder.deletingLastPathComponent().standardizedFileURL
                == fixture.reviewsDirectory.standardizedFileURL)
        #expect(folder.lastPathComponent.hasPrefix("group-release-notes-"))

        let second = try fixture.workUnits.createGroupFolder(named: "Release Notes")
        #expect(second != folder)
    }

    @Test("deleting a group removes a managed workspace but keeps a chosen folder")
    func deletingGroupRemovesManagedWorkspace() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        // A generated workspace folder is app-owned: it goes with the record.
        let group = try fixture.workUnits.createGroup(title: "Keep Me")
        let folder = try #require(group.baseFolderURL)
        // A folder the user chose does not match the generated shape and
        // stays on disk.
        let chosen = try fixture.folder(named: "Chosen")
        let other = try fixture.workUnits.createGroup(title: "Chosen",
                                                  baseFolderPath: chosen.path)

        try fixture.workUnits.delete(group.id)
        #expect(fixture.workUnits.unit(group.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        try fixture.workUnits.delete(other.id)
        #expect(fixture.workUnits.unit(other.id) == nil)
        #expect(FileManager.default.fileExists(atPath: chosen.path))
    }

    @Test("deleting a group never removes another unit's workspace it was pointed at")
    func deletingGroupKeepsAReferencedWorkspace() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        // Group A owns a generated workspace; group B is pointed at it.
        let owner = try fixture.workUnits.createGroup(title: "Owner")
        let workspace = try #require(owner.baseFolderURL)
        let borrower = try fixture.workUnits.createGroup(title: "Borrower",
                                                     baseFolderPath: workspace.path)

        // Deleting the borrower keeps the folder, and archiving it carries
        // no payload for a folder it does not own.
        try fixture.workUnits.delete(borrower.id)
        #expect(FileManager.default.fileExists(atPath: workspace.path))
        #expect(fixture.workUnits.managedRelativePath(of: owner) != nil)

        let pointing = try fixture.workUnits.createGroup(title: "Pointing",
                                                     baseFolderPath: workspace.path)
        #expect(fixture.workUnits.managedRelativePath(of: pointing) == nil)
    }
}
