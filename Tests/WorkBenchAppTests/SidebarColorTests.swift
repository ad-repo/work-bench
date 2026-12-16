import Foundation
import MarkdownViewerKit
import Testing
@testable import WorkBench

/// Covers user-assigned sidebar tints: setting and clearing them on every tab
/// kind and group, how rows map back to their owning object, and that a group
/// color survives a relaunch while older records still decode without one.
@Suite("Sidebar colors")
@MainActor
struct SidebarColorTests {

    private func makeStore() -> DocumentStore {
        let scratchLabels = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidebar-color-labels-\(UUID().uuidString).json")
        return DocumentStore(labels: LabelStore(storageURL: scratchLabels))
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidebar-colors-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "# Doc\n".write(to: root.appendingPathComponent("doc.md"),
                            atomically: true, encoding: .utf8)
        return root
    }

    @Test("every tab kind can be tinted and cleared again")
    func tabsSetAndClearColors() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        store.open(url: root.appendingPathComponent("doc.md"))
        let document = try #require(store.documents.first)
        let terminal = store.openTerminal(in: root)
        let browser = store.openBrowserTab(url: URL(string: "https://example.com")!)
        let fileBrowser = store.openFileBrowser(rootURL: root)

        store.setDocumentColor("#0091FF", for: document.id)
        store.setTerminalColor("#46A758", for: terminal.id)
        store.setBrowserColor("#FFB224", for: browser.id)
        store.setFileBrowserColor("#8E4EC6", for: fileBrowser.id)

        #expect(store.documents.first?.colorHex == "#0091FF")
        #expect(store.terminals.first?.colorHex == "#46A758")
        #expect(store.browsers.first?.colorHex == "#FFB224")
        #expect(store.fileBrowsers.first?.colorHex == "#8E4EC6")

        store.setDocumentColor(nil, for: document.id)
        store.setTerminalColor(nil, for: terminal.id)
        store.setBrowserColor(nil, for: browser.id)
        store.setFileBrowserColor(nil, for: fileBrowser.id)

        #expect(store.documents.first?.colorHex == nil)
        #expect(store.terminals.first?.colorHex == nil)
        #expect(store.browsers.first?.colorHex == nil)
        #expect(store.fileBrowsers.first?.colorHex == nil)
    }

    @Test("coloring an unknown tab id changes nothing")
    func unknownIDsAreIgnored() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        store.open(url: root.appendingPathComponent("doc.md"))
        let unknown = UUID()
        store.setDocumentColor("#0091FF", for: unknown)
        store.setTerminalColor("#0091FF", for: unknown)
        store.setBrowserColor("#0091FF", for: unknown)
        store.setFileBrowserColor("#0091FF", for: unknown)

        #expect(store.documents.first?.colorHex == nil)
        #expect(store.terminals.isEmpty)
        #expect(store.browsers.isEmpty)
        #expect(store.fileBrowsers.isEmpty)
    }

    @Test("opening a document with a color tints it and a plain reopen keeps it")
    func openingWithColorAppliesIt() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }

        let url = root.appendingPathComponent("doc.md")
        store.open(url: url, colorHex: "#E5484D")
        #expect(store.documents.first?.colorHex == "#E5484D")

        // Plainly reopening the same file keeps the user's tint.
        store.open(url: url)
        #expect(store.documents.first?.colorHex == "#E5484D")

        // A snapshot that knows a color overwrites the old one.
        store.open(url: url, colorHex: "#0091FF")
        #expect(store.documents.first?.colorHex == "#0091FF")
    }

    @Test("sidebar rows carry their tab or group color")
    func rowsCarryColors() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let document = OpenDocument(url: root.appendingPathComponent("doc.md"),
                                    markdown: "# Doc",
                                    html: "<h1>Doc</h1>",
                                    colorHex: "#0091FF")
        let terminal = TerminalTab(workingDirectory: root, colorHex: "#46A758")
        let browser = BrowserTab(url: URL(string: "https://example.com")!,
                                 colorHex: "#FFB224")
        let fileBrowser = FileBrowserTab(rootURL: root, colorHex: "#8E4EC6")
        let unit = WorkUnit(title: "Release", colorHex: "#D6409F")
        let file = LabeledFile(path: root.appendingPathComponent("other.md").path,
                               labels: [])

        #expect(SidebarItem.open(document, []).colorHex == "#0091FF")
        #expect(SidebarItem.terminal(terminal).colorHex == "#46A758")
        #expect(SidebarItem.browser(browser).colorHex == "#FFB224")
        #expect(SidebarItem.fileBrowser(fileBrowser).colorHex == "#8E4EC6")
        #expect(SidebarItem.workUnit(unit).colorHex == "#D6409F")
        #expect(SidebarItem.groupChat(unit).colorHex == "#D6409F")
        #expect(SidebarItem.result(file).colorHex == nil)

        // The picker names a palette color when it recognizes the hex and
        // falls back to the raw value for a custom color.
        #expect(SidebarItem.open(document, []).colorName == "Blue")
        #expect(SidebarItem.workUnit(unit).colorName == "Magenta")
        #expect(SidebarItem.open(
            OpenDocument(url: document.url, markdown: "# Doc", html: "", colorHex: "#123456"),
            []).colorName == "#123456")
        #expect(SidebarItem.result(file).colorName == nil)
    }

    @Test("a nest's color covers every tab in the nest")
    func nestColorCoversNestedTabs() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let reviews = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidebar-nest-color-\(UUID().uuidString)",
                                    isDirectory: true)
            .appendingPathComponent("Reviews", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: reviews.deletingLastPathComponent()) }
        let workUnits = WorkUnitStore(reviewsDirectory: reviews, git: { _, _ in "" })
        let group = try workUnits.createGroup(title: "Release")
        workUnits.setColor("#D6409F", for: group.id)

        // Nested tabs keep their own stored colors, but the nest's color
        // covers them while they are inside it.
        let nestedDocument = OpenDocument(url: root.appendingPathComponent("doc.md"),
                                          markdown: "# Doc",
                                          html: "",
                                          workUnitID: group.id,
                                          colorHex: "#0091FF")
        let nestedTerminal = TerminalTab(workingDirectory: root,
                                         workUnitID: group.id,
                                         colorHex: "#46A758")
        let nestedBrowser = BrowserTab(url: URL(string: "https://example.com")!,
                                       workUnitID: group.id,
                                       colorHex: "#FFB224")
        let nestedFileBrowser = FileBrowserTab(rootURL: root,
                                               workUnitID: group.id,
                                               colorHex: "#8E4EC6")
        let topLevelDocument = OpenDocument(url: root.appendingPathComponent("top.md"),
                                            markdown: "# Top",
                                            html: "",
                                            colorHex: "#0091FF")

        #expect(SidebarItem.open(nestedDocument, []).resolvedColorHex(workUnits: workUnits)
                == "#D6409F")
        #expect(SidebarItem.terminal(nestedTerminal).resolvedColorHex(workUnits: workUnits)
                == "#D6409F")
        #expect(SidebarItem.browser(nestedBrowser).resolvedColorHex(workUnits: workUnits)
                == "#D6409F")
        #expect(SidebarItem.fileBrowser(nestedFileBrowser).resolvedColorHex(workUnits: workUnits)
                == "#D6409F")
        let coloredGroup = try #require(workUnits.unit(group.id))
        #expect(SidebarItem.workUnit(coloredGroup).resolvedColorHex(workUnits: workUnits)
                == "#D6409F")
        #expect(SidebarItem.groupChat(coloredGroup).resolvedColorHex(workUnits: workUnits)
                == "#D6409F")
        #expect(SidebarItem.open(topLevelDocument, []).resolvedColorHex(workUnits: workUnits)
                == "#0091FF")

        // While the nest owns the color, its tabs cannot set individual ones.
        #expect(!SidebarItem.open(nestedDocument, []).canEditColor(workUnits: workUnits))
        #expect(!SidebarItem.terminal(nestedTerminal).canEditColor(workUnits: workUnits))
        #expect(SidebarItem.workUnit(group).canEditColor(workUnits: workUnits))
        #expect(SidebarItem.open(topLevelDocument, []).canEditColor(workUnits: workUnits))

        // Clearing the nest color brings each tab's own color back.
        workUnits.setColor(nil, for: group.id)
        #expect(SidebarItem.open(nestedDocument, []).resolvedColorHex(workUnits: workUnits)
                == "#0091FF")
        #expect(SidebarItem.terminal(nestedTerminal).resolvedColorHex(workUnits: workUnits)
                == "#46A758")
        #expect(SidebarItem.open(nestedDocument, []).canEditColor(workUnits: workUnits))
    }

    @Test("a row's color command routes to exactly its owning object")
    func applyColorRoutesToOwner() throws {
        let store = makeStore()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        defer { store.closeAll() }
        let reviews = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidebar-color-routing-\(UUID().uuidString)",
                                    isDirectory: true)
            .appendingPathComponent("Reviews", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: reviews.deletingLastPathComponent()) }
        let workUnits = WorkUnitStore(reviewsDirectory: reviews, git: { _, _ in "" })

        store.open(url: root.appendingPathComponent("doc.md"))
        let document = try #require(store.documents.first)
        let terminal = store.openTerminal(in: root)
        let browser = store.openBrowserTab(url: URL(string: "https://example.com")!)
        let fileBrowser = store.openFileBrowser(rootURL: root)
        let group = try workUnits.createGroup(title: "Release")

        SidebarItem.open(document, []).applyColor("#0091FF", store: store, workUnits: workUnits)
        SidebarItem.terminal(terminal).applyColor("#46A758", store: store, workUnits: workUnits)
        SidebarItem.browser(browser).applyColor("#FFB224", store: store, workUnits: workUnits)
        SidebarItem.fileBrowser(fileBrowser).applyColor("#8E4EC6", store: store, workUnits: workUnits)
        SidebarItem.workUnit(group).applyColor("#D6409F", store: store, workUnits: workUnits)

        #expect(store.documents.first?.colorHex == "#0091FF")
        #expect(store.terminals.first?.colorHex == "#46A758")
        #expect(store.browsers.first?.colorHex == "#FFB224")
        #expect(store.fileBrowsers.first?.colorHex == "#8E4EC6")
        #expect(workUnits.units.first?.colorHex == "#D6409F")

        // The Discuss row edits the same group, not a separate object.
        SidebarItem.groupChat(group).applyColor(nil, store: store, workUnits: workUnits)
        #expect(workUnits.units.first?.colorHex == nil)
        #expect(store.documents.first?.colorHex == "#0091FF")
    }

    @Test("each row maps to the object its Color command should tint")
    func rowsMapToColorTargets() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let file = LabeledFile(path: root.appendingPathComponent("other.md").path,
                               labels: [])
        let document = OpenDocument(url: root.appendingPathComponent("doc.md"),
                                    markdown: "# Doc",
                                    html: "<h1>Doc</h1>")
        let terminal = TerminalTab(workingDirectory: root)
        let browser = BrowserTab(url: URL(string: "https://example.com")!)
        let fileBrowser = FileBrowserTab(rootURL: root)
        let unit = WorkUnit(title: "Release")

        #expect(SidebarItem.open(document, []).colorTarget == .document(document.id))
        #expect(SidebarItem.terminal(terminal).colorTarget == .terminal(terminal.id))
        #expect(SidebarItem.browser(browser).colorTarget == .browser(browser.id))
        #expect(SidebarItem.fileBrowser(fileBrowser).colorTarget == .fileBrowser(fileBrowser.id))
        #expect(SidebarItem.workUnit(unit).colorTarget == .group(unit.id))
        #expect(SidebarItem.groupChat(unit).colorTarget == .group(unit.id))

        // Search results have no tab yet, so the Color command is hidden.
        #expect(SidebarItem.result(file).colorTarget == nil)
        #expect(!SidebarItem.result(file).canSetColor)
        #expect(SidebarItem.open(document, []).canSetColor)
        #expect(SidebarItem.workUnit(unit).canSetColor)
        #expect(SidebarItem.groupChat(unit).canSetColor)
    }

    @Test("the sidebar palette matches the label palette")
    func paletteMatchesLabels() {
        #expect(SidebarColor.allCases.map(\.hex) == LabelPalette.hexes)
        #expect(Set(SidebarColor.allCases.map(\.name)).count == SidebarColor.allCases.count)
    }

    @Test("a group color survives reopening the store")
    func groupColorPersists() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidebar-color-units-\(UUID().uuidString)",
                                    isDirectory: true)
            .appendingPathComponent("Reviews", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
        }
        let store = WorkUnitStore(reviewsDirectory: dir, git: { _, _ in "" })
        let unit = try store.createGroup(title: "Release")
        store.setColor("#D6409F", for: unit.id)
        #expect(store.units.first?.colorHex == "#D6409F")

        let reopened = WorkUnitStore(reviewsDirectory: dir, git: { _, _ in "" })
        #expect(reopened.units.first?.colorHex == "#D6409F")

        reopened.setColor(nil, for: unit.id)
        let cleared = WorkUnitStore(reviewsDirectory: dir, git: { _, _ in "" })
        #expect(cleared.units.first?.colorHex == nil)
    }

    @Test("records saved before colors existed still decode")
    func legacyRecordWithoutColorDecodes() throws {
        let unit = WorkUnit(title: "Release", colorHex: "#D6409F")
        let encoded = try JSONEncoder().encode(unit)
        var object = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "colorHex")
        let legacy = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(WorkUnit.self, from: legacy)
        #expect(decoded.colorHex == nil)
        #expect(decoded.title == unit.title)
        #expect(decoded.id == unit.id)
    }
}
