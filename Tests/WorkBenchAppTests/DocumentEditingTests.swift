import Foundation
import Testing
@testable import WorkBench

/// Covers editable documents: working copies, dirty state, explicit saves,
/// reverting, dirty-safe reloads and close guards. Markdown and plain text
/// use the same store path so every opened file can be edited.
@Suite("Document editing")
@MainActor
struct DocumentEditingTests {

    private func makeStore() -> DocumentStore {
        let labels = FileManager.default.temporaryDirectory
            .appendingPathComponent("editing-labels-\(UUID().uuidString).json")
        return DocumentStore(labels: LabelStore(storageURL: labels))
    }

    private func makeFile(name: String, contents: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("editing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func open(_ url: URL, in store: DocumentStore) throws -> OpenDocument {
        store.open(url: url)
        return try #require(store.selectedDocument)
    }

    @Test("editing keeps a working copy and renders the current markdown")
    func editTracksDirtyAndRendersPreview() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let url = try makeFile(name: "note.md", contents: "# Before\n")
        let document = try open(url, in: store)

        store.edit(document.id, text: "# After\n\nNew text.")

        let edited = try #require(store.selectedDocument)
        #expect(edited.markdown == "# After\n\nNew text.")
        #expect(edited.savedMarkdown == "# Before\n")
        #expect(edited.isDirty)
        #expect(edited.html.contains("After"))
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Before\n")
    }

    @Test("saving a markdown file writes the working copy and clears dirty state")
    func saveMarkdownRoundTrip() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let url = try makeFile(name: "note.md", contents: "# Before\n")
        let document = try open(url, in: store)
        store.edit(document.id, text: "# Saved\n")

        try store.save(document.id)

        #expect(!store.selectedDocument!.isDirty)
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Saved\n")
        let reopened = makeStore()
        defer { reopened.closeAll() }
        reopened.open(url: url)
        #expect(reopened.selectedDocument?.markdown == "# Saved\n")
    }

    @Test("plain text files are editable and save like markdown")
    func saveTextRoundTrip() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let url = try makeFile(name: "notes.txt", contents: "first line\n")
        let document = try open(url, in: store)
        #expect(!document.isMarkdown)

        store.edit(document.id, text: "first line\nsecond line\n")
        #expect(store.selectedDocument?.isDirty == true)
        try store.save(document.id)

        #expect(try String(contentsOf: url, encoding: .utf8) == "first line\nsecond line\n")
        #expect(!store.selectedDocument!.isDirty)
    }

    @Test("an external file change never overwrites unsaved edits")
    func externalChangeDoesNotClobberEdits() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let url = try makeFile(name: "note.md", contents: "original\n")
        let document = try open(url, in: store)
        store.edit(document.id, text: "my edits\n")

        try "outside change\n".write(to: url, atomically: true, encoding: .utf8)
        store.reload(document.id)

        #expect(store.selectedDocument?.markdown == "my edits\n")
        #expect(store.selectedDocument?.isDirty == true)
    }

    @Test("reload asks before discarding edits and restores the disk text on confirm")
    func reloadConfirmationDiscardsEdits() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let url = try makeFile(name: "note.md", contents: "disk\n")
        let document = try open(url, in: store)
        store.edit(document.id, text: "draft\n")

        store.refresh(document.id)
        #expect(store.pendingReloadDocumentID == document.id)
        #expect(store.selectedDocument?.markdown == "draft\n")

        store.confirmReloadDocument()
        #expect(store.pendingReloadDocumentID == nil)
        #expect(store.selectedDocument?.markdown == "disk\n")
        #expect(!store.selectedDocument!.isDirty)
    }

    @Test("revert restores the saved working copy without touching the file")
    func revertDiscardsOnlyInMemoryEdits() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let url = try makeFile(name: "note.txt", contents: "saved\n")
        let document = try open(url, in: store)
        store.edit(document.id, text: "changed\n")

        store.requestRevert(document.id)
        #expect(store.pendingRevertDocumentID == document.id)
        store.confirmRevertDocument()

        #expect(store.selectedDocument?.markdown == "saved\n")
        #expect(!store.selectedDocument!.isDirty)
        #expect(try String(contentsOf: url, encoding: .utf8) == "saved\n")
    }

    @Test("a failed save records an alert and keeps the edits")
    func failedSaveKeepsWorkingCopy() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let url = try makeFile(name: "note.md", contents: "saved\n")
        let document = try open(url, in: store)
        store.edit(document.id, text: "changed\n")
        try FileManager.default.removeItem(at: url.deletingLastPathComponent())

        store.saveSelected()

        #expect(store.saveFailure?.fileName == "note.md")
        #expect(store.selectedDocument?.markdown == "changed\n")
        #expect(store.selectedDocument?.isDirty == true)
    }

    @Test("closing a dirty document waits for confirmation")
    func dirtyCloseConfirmation() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let url = try makeFile(name: "note.md", contents: "saved\n")
        let document = try open(url, in: store)
        store.edit(document.id, text: "changed\n")

        store.requestCloseDocument(document.id)
        #expect(store.pendingCloseDocumentID == document.id)
        #expect(store.documents.count == 1)

        store.confirmCloseDocument()
        #expect(store.documents.isEmpty)
        #expect(store.pendingCloseDocumentID == nil)
    }

    @Test("opening a saved view waits for confirmation before discarding edits")
    func savedViewConfirmation() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let url = try makeFile(name: "note.md", contents: "saved\n")
        let document = try open(url, in: store)
        store.edit(document.id, text: "changed\n")
        let view = SavedView(name: "Empty", paths: [])

        store.requestOpen(view)
        #expect(store.pendingSavedView == view)
        #expect(store.documents.count == 1)

        store.confirmOpenPendingView()
        #expect(store.documents.isEmpty)
        #expect(store.pendingSavedView == nil)
    }

    @Test("canceling a confirmation alert keeps the document untouched")
    func cancelingConfirmationAlertsAborts() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let url = try makeFile(name: "note.md", contents: "saved\n")
        let document = try open(url, in: store)
        store.edit(document.id, text: "changed\n")

        store.requestCloseDocument(document.id)
        store.cancelCloseDocument()
        #expect(store.pendingCloseDocumentID == nil)
        #expect(store.documents.count == 1)

        store.requestRevert(document.id)
        store.cancelRevertDocument()
        #expect(store.pendingRevertDocumentID == nil)
        #expect(store.selectedDocument?.markdown == "changed\n")

        store.refresh(document.id)
        store.cancelReloadDocument()
        #expect(store.pendingReloadDocumentID == nil)
        #expect(store.selectedDocument?.markdown == "changed\n")

        store.requestOpen(SavedView(name: "Empty", paths: []))
        store.cancelOpenPendingView()
        #expect(store.pendingSavedView == nil)
        #expect(store.documents.count == 1)
    }

    @Test("editor mode is document state")
    func editorModeIsStoredPerDocument() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let url = try makeFile(name: "note.md", contents: "text\n")
        let document = try open(url, in: store)

        store.setEditorMode(.source, for: document.id)

        #expect(store.selectedDocument?.editorMode == .source)
    }

    @Test("a dropped picture is not opened as a text document")
    func binaryFileIsNotOpened() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("editing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let picture = directory.appendingPathComponent("photo.png")
        // PNG signature plus a NUL byte, as a real image would carry.
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])
            .write(to: picture)

        store.open(url: picture)

        #expect(store.documents.isEmpty)
        #expect(store.selectedDocument == nil)
    }

    @Test("a legacy Latin-1 text file still opens")
    func latin1TextStillOpens() throws {
        let store = makeStore()
        defer { store.closeAll() }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("editing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("legacy.md")
        // "café" with a Latin-1 é and no NUL byte.
        try Data([0x63, 0x61, 0x66, 0xE9]).write(to: url)

        store.open(url: url)

        #expect(store.selectedDocument?.markdown == "café")
    }
}
