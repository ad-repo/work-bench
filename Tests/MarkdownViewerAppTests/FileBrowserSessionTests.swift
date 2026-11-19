import Foundation
import Testing
@testable import MarkdownViewer

/// Covers the state behind a file-browser tab: directory listing, filters,
/// selection, root-scoped navigation and history, and distinct failure state.
@Suite("File browser sessions")
@MainActor
struct FileBrowserSessionTests {

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("file-browser-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["a.md", "b.md", ".secret.md"] {
            try "# \(name)\n".write(to: root.appendingPathComponent(name),
                                    atomically: true, encoding: .utf8)
        }
        let docs = root.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "# Guide\n".write(to: docs.appendingPathComponent("guide.md"),
                              atomically: true, encoding: .utf8)
        return root
    }

    @Test("a fresh session lists folders before files and hides dotfiles")
    func initialListing() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let session = FileBrowserSession(rootURL: root)

        #expect(session.currentDirectory.standardizedFileURL == root.standardizedFileURL)
        #expect(session.entries.map(\.name) == ["Docs", ".secret.md", "a.md", "b.md"])
        #expect(session.visibleEntries.map(\.name) == ["Docs", "a.md", "b.md"])
        #expect(session.errorMessage == nil)
        #expect(session.canGoBack == false)
        #expect(session.canGoForward == false)
        #expect(session.canGoUp == false)
    }

    @Test("hidden files and search filter the visible listing without rescanning")
    func filtersAndHiddenFiles() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let session = FileBrowserSession(rootURL: root)
        session.searchText = "b.m"
        #expect(session.visibleEntries.map(\.name) == ["b.md"])

        session.setShowsHiddenFiles(true)
        #expect(session.entries.map(\.name).contains(".secret.md"))
        #expect(session.visibleEntries.map(\.name) == ["b.md"])

        session.searchText = ""
        #expect(session.visibleEntries.map(\.name).contains(".secret.md"))
    }

    @Test("selection only opens the files still visible under the filters")
    func selectionTracksVisibleFiles() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let session = FileBrowserSession(rootURL: root)
        session.setShowsHiddenFiles(true)
        let ids = Dictionary(uniqueKeysWithValues: session.entries.map { ($0.name, $0.id) })
        session.updateSelection([
            try #require(ids["a.md"]),
            try #require(ids[".secret.md"]),
            try #require(ids["Docs"])
        ])

        #expect(session.selectedFiles.map(\.name).sorted() == [".secret.md", "a.md"])

        session.setShowsHiddenFiles(false)
        #expect(session.selectedFiles.map(\.name) == ["a.md"])
    }

    @Test("navigation stays inside the root and keeps back/forward history")
    func navigationAndHistory() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let docs = root.appendingPathComponent("Docs", isDirectory: true)

        let session = FileBrowserSession(rootURL: root)
        #expect(session.navigate(to: root.appendingPathComponent("a.md")) == false)
        #expect(session.navigate(to: root.deletingLastPathComponent()) == false)
        #expect(session.currentDirectory.standardizedFileURL == root.standardizedFileURL)

        #expect(session.navigate(to: docs))
        #expect(session.currentDirectory.standardizedFileURL == docs.standardizedFileURL)
        #expect(session.entries.map(\.name) == ["guide.md"])
        #expect(session.canGoBack)
        #expect(!session.canGoForward)

        #expect(session.goBack())
        #expect(session.currentDirectory.standardizedFileURL == root.standardizedFileURL)
        #expect(!session.canGoBack)
        #expect(session.canGoForward)

        #expect(session.goForward())
        #expect(session.currentDirectory.standardizedFileURL == docs.standardizedFileURL)

        #expect(session.goUp())
        #expect(session.currentDirectory.standardizedFileURL == root.standardizedFileURL)
    }

    @Test("an unreadable root has a distinct failure instead of an empty folder")
    func unreadableRootReportsFailure() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("file-browser-missing-\(UUID().uuidString)", isDirectory: true)

        let session = FileBrowserSession(rootURL: missing)

        #expect(session.entries.isEmpty)
        #expect(session.errorMessage?.contains("Couldn't read") == true)
    }

    @Test("root containment compares components so sibling folders stay out")
    func rootContainmentUsesPathComponents() {
        let root = URL(fileURLWithPath: "/tmp/repo", isDirectory: true)
        let inside = root.appendingPathComponent("Docs", isDirectory: true)
        let sibling = URL(fileURLWithPath: "/tmp/repo-old", isDirectory: true)

        #expect(FileBrowserSession.isWithin(inside, root: root))
        #expect(FileBrowserSession.isWithin(root, root: root))
        #expect(!FileBrowserSession.isWithin(sibling, root: root))
        #expect(!FileBrowserSession.isWithin(root.deletingLastPathComponent(), root: root))
    }
}
