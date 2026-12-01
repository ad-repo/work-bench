import Foundation
import Testing
@testable import MarkdownViewer

/// Covers the one-step safety net behind a view switch: the tabs replaced by
/// the last load stay in memory, restore with their nesting, colors, panes and
/// visible tab, toggle back to the view that replaced them, and never discard
/// unsaved edits without the usual confirmation.
@Suite("View switch recovery")
@MainActor
struct ViewSwitchRecoveryTests {

    private func makeStore() -> DocumentStore {
        let scratchLabels = FileManager.default.temporaryDirectory
            .appendingPathComponent("view-recovery-labels-\(UUID().uuidString).json")
        return DocumentStore(labels: LabelStore(storageURL: scratchLabels))
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("view-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "# First\n".write(to: root.appendingPathComponent("first.md"),
                              atomically: true, encoding: .utf8)
        try "# Second\n".write(to: root.appendingPathComponent("second.md"),
                               atomically: true, encoding: .utf8)
        return root
    }

    @Test("a switch remembers the replaced tabs and restores them")
    func restoresReplacedTabs() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let unitID = UUID()
        let firstURL = root.appendingPathComponent("first.md")
        let secondURL = root.appendingPathComponent("second.md")
        store.open(url: firstURL, workUnitID: unitID, colorHex: "#0091FF")
        let terminal = store.openTerminal(in: root, workUnitID: unitID)
        let browser = store.openBrowserTab(url: URL(string: "https://example.com")!,
                                           workUnitID: unitID)
        let fileBrowser = store.openFileBrowser(rootURL: root, workUnitID: unitID)
        store.setTerminalColor("#46A758", for: terminal.id)
        store.selectTerminal(terminal.id)

        #expect(!store.canRestorePreviousView)

        let target = SavedView(name: "Second", paths: [secondURL.path],
                               selectedPath: secondURL.path)
        store.open(target)

        #expect(store.documents.map(\.url.path) == [secondURL.path])
        #expect(store.canRestorePreviousView)
        #expect(store.previousView?.paths == [firstURL.path])

        store.requestRestorePreviousView()

        #expect(store.documents.map(\.url.path) == [firstURL.path])
        #expect(store.documents.first?.workUnitID == unitID)
        #expect(store.documents.first?.colorHex == "#0091FF")
        #expect(store.terminals.contains { $0.id == terminal.id })
        #expect(store.terminals.first?.colorHex == "#46A758")
        #expect(store.browsers.contains { $0.id == browser.id })
        #expect(store.fileBrowsers.contains { $0.id == fileBrowser.id })
        #expect(store.selectedTerminal?.id == terminal.id)

        // The restore refreshes the snapshot, so the command toggles back.
        #expect(store.previousView?.paths == [secondURL.path])
    }

    @Test("restoring with no remembered switch leaves the tabs alone")
    func withoutPreviousViewDoesNothing() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let firstURL = root.appendingPathComponent("first.md")
        store.open(url: firstURL)

        #expect(!store.canRestorePreviousView)
        store.requestRestorePreviousView()

        #expect(store.previousView == nil)
        #expect(store.documents.map(\.url.path) == [firstURL.path])
    }

    @Test("restoring the previous view asks before discarding edits")
    func restoreWaitsForDirtyDocuments() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let firstURL = root.appendingPathComponent("first.md")
        let secondURL = root.appendingPathComponent("second.md")
        store.open(url: firstURL)
        let target = SavedView(name: "Second", paths: [secondURL.path],
                               selectedPath: secondURL.path)
        store.open(target)
        let second = try #require(store.documents.first)
        store.edit(second.id, text: "# Edited\n")
        #expect(store.hasDirtyDocuments)

        store.requestRestorePreviousView()
        #expect(store.pendingSavedView != nil)
        #expect(store.documents.map(\.url.path) == [secondURL.path])

        store.cancelOpenPendingView()
        #expect(store.pendingSavedView == nil)
        #expect(store.documents.map(\.url.path) == [secondURL.path])

        store.requestRestorePreviousView()
        store.confirmOpenPendingView()

        #expect(store.pendingSavedView == nil)
        #expect(store.documents.map(\.url.path) == [firstURL.path])
    }
}
