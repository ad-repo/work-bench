import Foundation
import Testing
import UniformTypeIdentifiers
@testable import WorkBench

/// Covers copying files between groups and units: the Option-drag gesture's
/// store path, collision naming, the unsaved-edits guard, and the widened
/// drop typing that lets sidebar drags (public.url) reach a group row.
@Suite("Copy files between groups")
@MainActor
struct CopyToGroupTests {

    @MainActor
    private struct Fixture {
        let root: URL
        let reviewsDirectory: URL
        let recorder: GitRecorder
        let workUnits: WorkUnitStore
        let store: DocumentStore

        init() {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("copy-to-group-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            self.root = root
            reviewsDirectory = root.appendingPathComponent("Reviews", isDirectory: true)
            let recorder = GitRecorder()
            self.recorder = recorder
            workUnits = WorkUnitStore(reviewsDirectory: reviewsDirectory) { arguments, directory in
                try recorder.run(arguments, in: directory)
            }
            store = DocumentStore(sessionDefaults: makeScratchDefaults(),
                                  labels: LabelStore(storageURL: root.appendingPathComponent("labels.json")))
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

    @Test("copying a file into a group lands in its workspace and opens nested")
    func copyLandsInWorkspace() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let source = try fixture.file("notes.md", in: fixture.root.appendingPathComponent("Docs"))
        fixture.store.open(url: source)
        let target = try fixture.workUnits.createGroup(title: "Target")

        fixture.store.copyDocument(at: source, to: target.id, workUnits: fixture.workUnits)

        let workspace = try #require(target.baseFolderURL)
        let copy = workspace.appendingPathComponent("notes.md")
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(try String(contentsOf: copy, encoding: .utf8) == "# Note\n")
        #expect(FileManager.default.fileExists(atPath: source.path))
        // The original tab keeps its own identity; the copy is a second tab
        // nested under the target group and now selected.
        #expect(fixture.store.documents.count == 2)
        #expect(fixture.store.documents.first?.workUnitID == nil)
        let opened = try #require(fixture.store.documents.last)
        #expect(opened.url.standardizedFileURL == copy.standardizedFileURL)
        #expect(opened.workUnitID == target.id)
        #expect(fixture.store.selectedDocument?.id == opened.id)
    }

    @Test("collisions take the next free name, extension or not")
    func collisionsResolve() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let docs = fixture.root.appendingPathComponent("Docs", isDirectory: true)
        let source = try fixture.file("notes.md", in: docs)
        let plain = try fixture.file("Makefile", in: docs)
        let target = try fixture.workUnits.createGroup(title: "Target")
        let workspace = try #require(target.baseFolderURL)
        try fixture.file("notes.md", in: workspace, contents: "# Existing\n")

        fixture.store.copyDocument(at: source, to: target.id, workUnits: fixture.workUnits)
        fixture.store.copyDocument(at: source, to: target.id, workUnits: fixture.workUnits)
        fixture.store.copyDocument(at: plain, to: target.id, workUnits: fixture.workUnits)

        #expect(FileManager.default.fileExists(atPath:
                workspace.appendingPathComponent("notes.md").path))
        #expect(try String(contentsOf: workspace.appendingPathComponent("notes.md"),
                          encoding: .utf8) == "# Existing\n")
        #expect(FileManager.default.fileExists(atPath:
                workspace.appendingPathComponent("notes 2.md").path))
        #expect(FileManager.default.fileExists(atPath:
                workspace.appendingPathComponent("notes 3.md").path))
        #expect(FileManager.default.fileExists(atPath:
                workspace.appendingPathComponent("Makefile").path))
        #expect(!FileManager.default.fileExists(atPath:
                workspace.appendingPathComponent("Makefile.").path))
    }

    @Test("a file already in the destination is not copied onto itself")
    func sameFolderIsANoop() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let target = try fixture.workUnits.createGroup(title: "Target")
        let workspace = try #require(target.baseFolderURL)
        let inside = try fixture.file("notes.md", in: workspace)
        fixture.store.open(url: inside, workUnitID: target.id)

        fixture.store.copyDocument(at: inside, to: target.id, workUnits: fixture.workUnits)

        #expect(fixture.store.documents.count == 1)
        #expect(!FileManager.default.fileExists(atPath:
                workspace.appendingPathComponent("notes 2.md").path))
    }

    @Test("a folder containing the destination is refused, not copied into itself")
    func folderContainingDestinationIsRefused() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let target = try fixture.workUnits.createGroup(title: "Target")
        let workspace = try #require(target.baseFolderURL)
        // The reviews folder holds that workspace, so copying it into the
        // group would copy the destination into its own subtree — forever.
        let reviews = fixture.reviewsDirectory

        fixture.store.copyDocument(at: reviews, to: target.id, workUnits: fixture.workUnits)

        let message = try #require(fixture.store.copyFailure)
        #expect(message.contains("cannot be copied into itself"))
        #expect(fixture.store.documents.count == 0)
        // The reviews folder — destination's own ancestor — never lands
        // inside the workspace. (The template files created with the
        // workspace are still there.)
        #expect(!FileManager.default.fileExists(atPath:
                workspace.appendingPathComponent(reviews.lastPathComponent).path))
    }

    @Test("an unsaved source blocks the copy with a plain-language reason")
    func dirtySourceBlocks() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let source = try fixture.file("notes.md", in: fixture.root.appendingPathComponent("Docs"))
        fixture.store.open(url: source)
        let target = try fixture.workUnits.createGroup(title: "Target")
        // Mark the document dirty by editing its text through the store.
        let document = try #require(fixture.store.selectedDocument)
        fixture.store.edit(document.id, text: "# Changed")

        fixture.store.copyDocument(at: source, to: target.id, workUnits: fixture.workUnits)

        let message = try #require(fixture.store.copyFailure)
        #expect(message.contains("unsaved edits"))
        let workspace = try #require(target.baseFolderURL)
        #expect(!FileManager.default.fileExists(atPath:
                workspace.appendingPathComponent("notes.md").path))
        #expect(fixture.store.documents.count == 1)
        fixture.store.dismissCopyFailure()
        #expect(fixture.store.copyFailure == nil)
    }

    @Test("copies move between a group workspace and a git unit's worktree both ways")
    func copiesCrossUnitKinds() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let clone = try await fixture.workUnits.createClone(
            repositoryURLString: "https://github.com/owner/repo.git",
            issueReference: nil)
        let group = try fixture.workUnits.createGroup(title: "Target")

        let fromWorktree = try fixture.file("doc.md", in: clone.worktreeURL, contents: "# From git\n")
        fixture.store.copyDocument(at: fromWorktree, to: group.id, workUnits: fixture.workUnits)
        let workspace = try #require(group.baseFolderURL)
        #expect(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("doc.md").path))

        let fromGroup = try fixture.file("group.md", in: workspace, contents: "# From group\n")
        fixture.store.copyDocument(at: fromGroup, to: clone.id, workUnits: fixture.workUnits)
        #expect(FileManager.default.fileExists(atPath:
                clone.worktreeURL.appendingPathComponent("group.md").path))
    }

    @Test("a sidebar-shaped drag — a public.url provider — reaches a group row's drop path")
    func sidebarDragReachesGroupRow() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let docs = fixture.root.appendingPathComponent("Docs", isDirectory: true)
        let first = try fixture.file("first.md", in: docs)
        let second = try fixture.file("second.md", in: docs)
        fixture.store.open(url: first)
        let group = try fixture.workUnits.createGroup(title: "Target")

        // A drag off a sidebar row carries its URL as public.url, without the
        // public.file-url conformance Finder drags have — the shape that used
        // to be rejected before the group row accepted it.
        let provider = NSItemProvider(item: first as NSURL,
                                      typeIdentifier: UTType.url.identifier)
        #expect(!provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        #expect(provider.hasItemConformingToTypeIdentifier(UTType.url.identifier))

        #expect(fixture.store.moveDroppedFiles([provider], to: group.id))
        #expect(await waitUntil { fixture.store.documents.first?.workUnitID == group.id })

        // An unopened file dragged the same way opens nested under the group.
        let unopened = NSItemProvider(item: second as NSURL,
                                      typeIdentifier: UTType.url.identifier)
        #expect(fixture.store.moveDroppedFiles([unopened], to: group.id))
        #expect(await waitUntil {
            fixture.store.documents.contains { $0.url.standardizedFileURL == second.standardizedFileURL }
        })

        // The Option branch copies instead, straight into the workspace.
        let copySource = try fixture.file("third.md", in: docs)
        let copyProvider = NSItemProvider(item: copySource as NSURL,
                                          typeIdentifier: UTType.url.identifier)
        #expect(fixture.store.copyDroppedFiles([copyProvider], into: group.id,
                                               workUnits: fixture.workUnits))
        let workspace = try #require(group.baseFolderURL)
        #expect(await waitUntil {
            FileManager.default.fileExists(atPath: workspace.appendingPathComponent("third.md").path)
        })
        let openedCopy = try #require(fixture.store.documents.first {
            $0.url.standardizedFileURL == workspace.appendingPathComponent("third.md").standardizedFileURL
        })
        #expect(openedCopy.workUnitID == group.id)
        #expect(FileManager.default.fileExists(atPath: copySource.path))
    }

    @Test("the window-level drop opens files dragged as public.url")
    func windowDropOpensURLProviders() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let source = try fixture.file("notes.md", in: fixture.root.appendingPathComponent("Docs"))
        let provider = NSItemProvider(item: source as NSURL,
                                      typeIdentifier: UTType.url.identifier)

        #expect(fixture.store.handleDrop(providers: [provider]))
        #expect(await waitUntil {
            fixture.store.documents.contains { $0.url.standardizedFileURL == source.standardizedFileURL }
        })
    }
}
