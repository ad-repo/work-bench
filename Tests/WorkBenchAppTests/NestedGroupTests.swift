import Foundation
import Testing
@testable import WorkBench

/// Covers nested groups: groups created inside groups render as a tree,
/// survive relaunches, move up a level when their parent is deleted, and an
/// ancestor's color covers everything inside it. Also covers the New menu's
/// level rule: new items open inside the group the highlighted row sits in.
@Suite("Nested groups")
@MainActor
struct NestedGroupTests {

    @MainActor
    private struct Fixture {
        let root: URL
        let reviewsDirectory: URL
        let workUnits: WorkUnitStore
        let store: DocumentStore

        init() {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("nested-group-tests-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            self.root = root
            reviewsDirectory = root.appendingPathComponent("Reviews", isDirectory: true)
            let recorder = GitRecorder()
            workUnits = WorkUnitStore(reviewsDirectory: reviewsDirectory) { arguments, directory in
                try recorder.run(arguments, in: directory)
            }
            store = DocumentStore(sessionDefaults: makeScratchDefaults(),
                                  labels: LabelStore(storageURL: root.appendingPathComponent("labels.json")))
        }

        func file(named name: String, contents: String = "# Note\n") throws -> URL {
            let folder = root.appendingPathComponent("Docs", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(name)
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }

    @Test("groups nest inside groups and persist the tree")
    func groupsNestAndPersist() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let parent = try fixture.workUnits.createGroup(title: "Release")
        let child = try fixture.workUnits.createGroup(title: "Notes", parentID: parent.id)
        let grandchild = try fixture.workUnits.createGroup(title: "Drafts", parentID: child.id)

        #expect(fixture.workUnits.topLevelUnits.map(\.id) == [parent.id])
        #expect(fixture.workUnits.childUnits(of: parent.id).map(\.id) == [child.id])
        #expect(fixture.workUnits.childUnits(of: child.id).map(\.id) == [grandchild.id])
        #expect(fixture.workUnits.childUnits(of: grandchild.id).isEmpty)

        let reopened = WorkUnitStore(reviewsDirectory: fixture.reviewsDirectory) { _, _ in "" }
        #expect(reopened.unit(child.id)?.parentID == parent.id)
        #expect(reopened.unit(grandchild.id)?.parentID == child.id)
        #expect(reopened.topLevelUnits.map(\.id) == [parent.id])

        // A group whose parent record is gone falls back to the top level,
        // the same way a tab outliving its group does.
        try reopened.delete(parent.id)
        #expect(reopened.topLevelUnits.map(\.id).contains(child.id))
    }

    @Test("deleting a middle group moves its children up a level")
    func deleteReparentsChildren() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let top = try fixture.workUnits.createGroup(title: "Top")
        let middle = try fixture.workUnits.createGroup(title: "Middle", parentID: top.id)
        _ = try fixture.workUnits.createGroup(title: "Inner", parentID: middle.id)

        try fixture.workUnits.delete(middle.id)

        #expect(fixture.workUnits.unit(middle.id) == nil)
        #expect(fixture.workUnits.childUnits(of: top.id).count == 1)
        #expect(fixture.workUnits.childUnits(of: top.id).first?.title == "Inner")
    }

    @Test("deleting a nested group moves its documents to the parent group")
    func deleteMovesDocumentsToParent() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let url = try fixture.file(named: "notes.md")
        fixture.store.open(url: url)
        let document = try #require(fixture.store.selectedDocument)
        let parent = try fixture.workUnits.createGroup(title: "Release")
        let child = try fixture.workUnits.createGroup(title: "Notes", parentID: parent.id)
        fixture.store.moveDocument(document.id, to: child.id)

        try fixture.workUnits.delete(child.id)
        fixture.store.unnestDocuments(inWorkUnit: child.id, to: child.parentID)

        #expect(fixture.store.documents.map(\.id) == [document.id])
        #expect(fixture.store.documents.first?.workUnitID == parent.id)
    }

    @Test("an ancestor's color covers tabs nested in child groups")
    func ancestorColorCoversNestedGroups() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let parent = try fixture.workUnits.createGroup(title: "Release")
        let child = try fixture.workUnits.createGroup(title: "Notes", parentID: parent.id)
        fixture.workUnits.setColor("#D6409F", for: parent.id)

        let url = try fixture.file(named: "doc.md")
        fixture.store.open(url: url)
        let document = try #require(fixture.store.selectedDocument)
        fixture.store.moveDocument(document.id, to: child.id)

        #expect(fixture.workUnits.nestColorHex(for: child.id) == "#D6409F")
        #expect(SidebarItem.open(fixture.store.documents[0], []).resolvedColorHex(workUnits: fixture.workUnits)
                == "#D6409F")
        #expect(!SidebarItem.open(fixture.store.documents[0], []).canEditColor(workUnits: fixture.workUnits))

        // A child group without its own color inherits the ancestor's and
        // cannot set one while the ancestor owns the color.
        let childUnit = try #require(fixture.workUnits.unit(child.id))
        #expect(SidebarItem.workUnit(childUnit).resolvedColorHex(workUnits: fixture.workUnits) == "#D6409F")
        #expect(!SidebarItem.workUnit(childUnit).canEditColor(workUnits: fixture.workUnits))

        // The child's own color wins over the ancestor's for its row.
        fixture.workUnits.setColor("#0091FF", for: child.id)
        let coloredChild = try #require(fixture.workUnits.unit(child.id))
        #expect(SidebarItem.workUnit(coloredChild).resolvedColorHex(workUnits: fixture.workUnits) == "#0091FF")

        // Clearing both brings the tab's own color back.
        fixture.workUnits.setColor(nil, for: parent.id)
        fixture.workUnits.setColor(nil, for: child.id)
        #expect(SidebarItem.open(fixture.store.documents[0], []).canEditColor(workUnits: fixture.workUnits))
    }

    @Test("the highlighted row scopes the New menu to its group")
    func highlightedUnitFollowsSelection() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        let group = try fixture.workUnits.createGroup(title: "Release")
        let other = try fixture.workUnits.createGroup(title: "Other")
        // Selecting a document clears the group selection in the app; the
        // store-level test reproduces that state directly.
        fixture.workUnits.deselect()
        let url = try fixture.file(named: "doc.md")
        fixture.store.open(url: url)
        let document = try #require(fixture.store.selectedDocument)

        // A top-level highlight opens new items at the top level.
        #expect(highlightedWorkUnit(store: fixture.store, workUnits: fixture.workUnits) == nil)

        // A highlighted group row scopes new items inside it.
        fixture.workUnits.select(group.id)
        #expect(highlightedWorkUnit(store: fixture.store, workUnits: fixture.workUnits)?.id == group.id)

        // A highlighted tab scopes new items to the group it is nested in.
        fixture.store.moveDocument(document.id, to: group.id)
        fixture.workUnits.deselect()
        fixture.store.selectDocument(document.id)
        #expect(highlightedWorkUnit(store: fixture.store, workUnits: fixture.workUnits)?.id == group.id)

        _ = fixture.store.openTerminal(inGroup: other)
        #expect(highlightedWorkUnit(store: fixture.store, workUnits: fixture.workUnits)?.id == other.id)
    }

    @Test("new tabs from the New menu open at the highlighted level")
    func newTabsOpenAtHighlightedLevel() async throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        // No highlight: a top-level terminal in the home folder.
        NewTabActions.addTerminal(store: fixture.store, workUnits: fixture.workUnits, to: nil)
        #expect(fixture.store.terminals.first?.workUnitID == nil)
        #expect(fixture.store.terminals.first?.workingDirectory
                == FileManager.default.homeDirectoryForCurrentUser)

        // A highlighted empty group: the terminal nests inside it.
        let group = try fixture.workUnits.createGroup(title: "Scratch")
        NewTabActions.addTerminal(store: fixture.store, workUnits: fixture.workUnits, to: group)
        let nested = try #require(fixture.store.terminals.first { $0.workUnitID == group.id })
        #expect(!nested.usesFixedTitle)

        // A highlighted worktree unit: the terminal opens in its worktree.
        let unit = try await fixture.workUnits.createClone(
            repositoryURLString: "https://github.com/owner/repo.git",
            issueReference: nil)
        NewTabActions.addTerminal(store: fixture.store, workUnits: fixture.workUnits, to: unit)
        let console = try #require(fixture.store.terminals.first { $0.workUnitID == unit.id })
        #expect(console.workingDirectory == unit.worktreeURL)

        // A new Markdown file in a worktree unit is created and nested there.
        NewTabActions.addMarkdown(store: fixture.store, workUnits: fixture.workUnits, to: unit)
        let document = try #require(fixture.store.documents.first {
            $0.url.deletingLastPathComponent() == unit.worktreeURL
        })
        #expect(document.fileName == "Untitled.md")
        #expect(document.workUnitID == unit.id)
        #expect(try String(contentsOf: document.url, encoding: .utf8) == "# Untitled\n")
    }

    @Test("a clone created from a group's New menu nests inside it")
    func cloneNestsUnderGroup() async throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let group = try fixture.workUnits.createGroup(title: "Projects")
        let unit = try await fixture.workUnits.createClone(
            repositoryURLString: "https://github.com/owner/repo.git",
            issueReference: nil,
            parentID: group.id)

        #expect(unit.parentID == group.id)
        #expect(fixture.workUnits.topLevelUnits.map(\.id) == [group.id])
        #expect(fixture.workUnits.childUnits(of: group.id).map(\.id) == [unit.id])

        // The nesting persists, and deleting the group lifts the clone out.
        let reopened = WorkUnitStore(reviewsDirectory: fixture.reviewsDirectory) { _, _ in "" }
        #expect(reopened.unit(unit.id)?.parentID == group.id)
        try reopened.delete(group.id)
        #expect(reopened.topLevelUnits.map(\.id).contains(unit.id))
    }

    @Test("a new file browser opens the same in-app browser a clone opens")
    func newFileBrowserOpensInATab() async throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        defer { fixture.store.closeAll() }

        // No highlight: a top-level browser rooted at the home folder, the
        // same place a new terminal opens.
        NewTabActions.addFileBrowser(store: fixture.store, workUnits: fixture.workUnits, to: nil)
        #expect(fixture.store.fileBrowsers.count == 1)
        #expect(fixture.store.fileBrowsers.first?.rootURL
                == FileManager.default.homeDirectoryForCurrentUser)
        #expect(fixture.store.fileBrowsers.first?.workUnitID == nil)

        // A highlighted worktree unit: the browser roots at its worktree,
        // exactly like the panes a clone opens.
        let unit = try await fixture.workUnits.createClone(
            repositoryURLString: "https://github.com/owner/repo.git",
            issueReference: nil)
        NewTabActions.addFileBrowser(store: fixture.store, workUnits: fixture.workUnits, to: unit)
        #expect(fixture.store.fileBrowsers.count == 2)
        #expect(fixture.store.fileBrowsers.last?.rootURL == unit.worktreeURL)
        #expect(fixture.store.fileBrowsers.last?.workUnitID == unit.id)

        // A highlighted empty group: a browser rooted in its fresh workspace.
        let group = try fixture.workUnits.createGroup(title: "Scratch")
        NewTabActions.addFileBrowser(store: fixture.store, workUnits: fixture.workUnits, to: group)
        #expect(fixture.store.fileBrowsers.count == 3)
        #expect(fixture.store.fileBrowsers.last?.rootURL == group.baseFolderURL)
        #expect(fixture.store.fileBrowsers.last?.workUnitID == group.id)
    }
}
