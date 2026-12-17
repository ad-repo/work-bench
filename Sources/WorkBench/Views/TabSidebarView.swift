import AppKit
import MarkdownViewerKit
import Observation
import SwiftUI

/// How the sidebar list is ordered.
enum SidebarSort: String, CaseIterable, Identifiable {
    case openOrder
    case label
    case fileName
    case path

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openOrder: return "Open Order"
        case .label: return "Label"
        case .fileName: return "File Name"
        case .path: return "Path"
        }
    }

    /// The registry ordering equivalent, or nil for the insertion order of the
    /// open tabs.
    var searchOrder: LabelSortOrder? {
        switch self {
        case .openOrder: return nil
        case .label: return .label
        case .fileName: return .fileName
        case .path: return .path
        }
    }
}

/// A row in the sidebar: an open tab (document, terminal, web browser or
/// file browser), a review work unit, or a search result for a file that is
/// not currently open.
enum SidebarItem: Identifiable {
    case open(OpenDocument, [String])
    case terminal(TerminalTab)
    case browser(BrowserTab)
    case fileBrowser(FileBrowserTab)
    case workUnit(WorkUnit)
    case groupChat(WorkUnit)
    case result(LabeledFile)

    /// Prefix marking a terminal tab row.
    static let terminalIDPrefix = "terminal:"
    /// Prefix marking a web browser tab row.
    static let browserIDPrefix = "browser:"
    /// Prefix marking a file-browser tab row.
    static let fileBrowserIDPrefix = "filebrowser:"
    /// Prefix marking a review work unit row.
    static let workUnitIDPrefix = "workunit:"
    /// Prefix marking a work unit's nested Discuss row.
    static let groupChatIDPrefix = "chat:"

    /// The row identity encoding a terminal tab: the sidebar's List
    /// selection bridges through String, so the prefix distinguishes
    /// terminal ids from document paths.
    static func terminalRowID(for id: TerminalTab.ID) -> String {
        terminalIDPrefix + id.uuidString
    }

    /// The terminal tab id encoded in a row identity, if the row is one.
    static func terminalID(fromRowID rowID: String) -> TerminalTab.ID? {
        guard rowID.hasPrefix(terminalIDPrefix) else { return nil }
        return UUID(uuidString: String(rowID.dropFirst(terminalIDPrefix.count)))
    }

    /// The row identity encoding a browser tab.
    static func browserRowID(for id: BrowserTab.ID) -> String {
        browserIDPrefix + id.uuidString
    }

    /// The browser tab id encoded in a row identity, if the row is one.
    static func browserID(fromRowID rowID: String) -> BrowserTab.ID? {
        guard rowID.hasPrefix(browserIDPrefix) else { return nil }
        return UUID(uuidString: String(rowID.dropFirst(browserIDPrefix.count)))
    }

    /// The row identity encoding a file-browser tab.
    static func fileBrowserRowID(for id: FileBrowserTab.ID) -> String {
        fileBrowserIDPrefix + id.uuidString
    }

    /// The file-browser tab id encoded in a row identity, if the row is one.
    static func fileBrowserID(fromRowID rowID: String) -> FileBrowserTab.ID? {
        guard rowID.hasPrefix(fileBrowserIDPrefix) else { return nil }
        return UUID(uuidString: String(rowID.dropFirst(fileBrowserIDPrefix.count)))
    }

    /// The row identity encoding a review work unit.
    static func workUnitRowID(for id: WorkUnit.ID) -> String {
        workUnitIDPrefix + id.uuidString
    }

    /// The work unit id encoded in a row identity, if the row is one.
    static func workUnitID(fromRowID rowID: String) -> WorkUnit.ID? {
        guard rowID.hasPrefix(workUnitIDPrefix) else { return nil }
        return UUID(uuidString: String(rowID.dropFirst(workUnitIDPrefix.count)))
    }

    /// The row identity encoding a work unit's nested Discuss conversation.
    static func groupChatRowID(for id: WorkUnit.ID) -> String {
        groupChatIDPrefix + id.uuidString
    }

    /// The work unit id encoded in a group Discuss row identity, if any.
    static func groupChatID(fromRowID rowID: String) -> WorkUnit.ID? {
        guard rowID.hasPrefix(groupChatIDPrefix) else { return nil }
        return UUID(uuidString: String(rowID.dropFirst(groupChatIDPrefix.count)))
    }

    /// The terminal tabs a sidebar search surfaces: terminals match by title
    /// or working directory and carry no labels, so a label-only filter (an
    /// empty query) excludes them.
    static func terminals(matchingQuery query: String, in terminals: [TerminalTab]) -> [TerminalTab] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        return terminals.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.workingDirectory.path.localizedCaseInsensitiveContains(trimmed)
        }
    }

    /// The groups a sidebar search surfaces: units match by title, source URL,
    /// linked issue or attached label names. Like terminals, an empty query
    /// excludes them — label-only filtering is handled by the caller.
    static func workUnits(matchingQuery query: String,
                          in units: [WorkUnit],
                          labelNamesByID: [UUID: String] = [:]) -> [WorkUnit] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        return units.filter { unit in
            let source = unit.kind == .group ? "" : unit.sourceURL.absoluteString
            return unit.title.localizedCaseInsensitiveContains(trimmed)
                || source.localizedCaseInsensitiveContains(trimmed)
                || (unit.issueReference?.localizedCaseInsensitiveContains(trimmed) ?? false)
                || unit.labelIDs.contains { labelNamesByID[$0]?.localizedCaseInsensitiveContains(trimmed) == true }
        }
    }

    /// The browser tabs a sidebar search surfaces: browsers match by title
    /// or address and carry no labels, so a label-only filter (an empty
    /// query) excludes them.
    static func browsers(matchingQuery query: String, in browsers: [BrowserTab]) -> [BrowserTab] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        return browsers.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.url.absoluteString.localizedCaseInsensitiveContains(trimmed)
        }
    }

    /// The file browsers a sidebar search surfaces: they match by title or
    /// root path and, like the other pane tabs, only appear for text queries.
    static func fileBrowsers(matchingQuery query: String,
                             in browsers: [FileBrowserTab]) -> [FileBrowserTab] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        return browsers.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.rootURL.path.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var id: String {
        switch self {
        case .open(let document, _): return document.url.path
        case .terminal(let terminal): return Self.terminalRowID(for: terminal.id)
        case .browser(let browser): return Self.browserRowID(for: browser.id)
        case .fileBrowser(let browser): return Self.fileBrowserRowID(for: browser.id)
        case .workUnit(let unit): return Self.workUnitRowID(for: unit.id)
        case .groupChat(let unit): return Self.groupChatRowID(for: unit.id)
        case .result(let file): return file.path
        }
    }

    var path: String {
        switch self {
        case .open(let document, _): return document.url.path
        case .terminal(let terminal): return terminal.workingDirectory.path
        case .browser(let browser): return browser.url.absoluteString
        case .fileBrowser(let browser): return browser.rootURL.path
        case .workUnit(let unit): return unit.worktreePath
        case .groupChat(let unit): return unit.worktreePath
        case .result(let file): return file.path
        }
    }

    var document: OpenDocument? {
        if case .open(let document, _) = self { return document }
        return nil
    }

    var terminal: TerminalTab? {
        if case .terminal(let terminal) = self { return terminal }
        return nil
    }

    var browser: BrowserTab? {
        if case .browser(let browser) = self { return browser }
        return nil
    }

    var fileBrowser: FileBrowserTab? {
        if case .fileBrowser(let browser) = self { return browser }
        return nil
    }

    var workUnit: WorkUnit? {
        if case .workUnit(let unit) = self { return unit }
        return nil
    }

    var groupChatUnit: WorkUnit? {
        if case .groupChat(let unit) = self { return unit }
        return nil
    }

    var title: String {
        switch self {
        case .open(let document, _): return document.title
        case .terminal(let terminal): return terminal.title
        case .browser(let browser): return browser.title
        case .fileBrowser(let browser): return browser.title
        case .workUnit(let unit): return unit.title
        case .groupChat: return "Discuss"
        case .result(let file): return file.displayName
        }
    }

    var fileName: String {
        switch self {
        case .open(let document, _): return document.fileName
        case .terminal(let terminal): return terminal.workingDirectory.lastPathComponent
        case .browser(let browser): return browser.url.host ?? browser.url.absoluteString
        case .fileBrowser(let browser):
            return browser.rootURL.lastPathComponent.isEmpty
                ? browser.title
                : browser.rootURL.lastPathComponent
        case .workUnit(let unit):
            if let issue = unit.issueReference, !issue.isEmpty { return issue }
            return unit.kind == .group ? "Empty group" : unit.sourceURL.absoluteString
        case .groupChat(let unit): return unit.title
        case .result(let file): return file.fileName
        }
    }

    var labelNames: [String] {
        switch self {
        case .open(_, let names): return names
        case .terminal: return []
        case .browser: return []
        case .fileBrowser: return []
        case .workUnit: return []
        case .groupChat: return []
        case .result(let file): return file.labels
        }
    }

    /// The tint the user chose for this tab or group, if any.
    var colorHex: String? {
        switch self {
        case .open(let document, _): return document.colorHex
        case .terminal(let terminal): return terminal.colorHex
        case .browser(let browser): return browser.colorHex
        case .fileBrowser(let browser): return browser.colorHex
        case .workUnit(let unit): return unit.colorHex
        case .groupChat(let unit): return unit.colorHex
        case .result: return nil
        }
    }

    /// The object a Color command tints. Search results are files that are
    /// not open, so there is no tab yet to color.
    var colorTarget: SidebarColorTarget? {
        switch self {
        case .open(let document, _): return .document(document.id)
        case .terminal(let terminal): return .terminal(terminal.id)
        case .browser(let browser): return .browser(browser.id)
        case .fileBrowser(let browser): return .fileBrowser(browser.id)
        case .workUnit(let unit), .groupChat(let unit): return .group(unit.id)
        case .result: return nil
        }
    }

    /// Whether this row has an owning object whose color can be changed.
    var canSetColor: Bool { colorTarget != nil }

    /// Whether this row names something the user can rename. The Discuss row
    /// is a fixed role label for its group, and a search result has no tab
    /// yet, so neither carries a Rename command.
    var canRename: Bool {
        switch self {
        case .open, .terminal, .browser, .fileBrowser, .workUnit: return true
        case .groupChat, .result: return false
        }
    }

    /// The work unit this tab is nested under, if any. For a group row it is
    /// the group's own parent, so nested groups resolve their nest the same
    /// way tabs do.
    var nestedWorkUnitID: WorkUnit.ID? {
        switch self {
        case .open(let document, _): return document.workUnitID
        case .terminal(let terminal): return terminal.workUnitID
        case .browser(let browser): return browser.workUnitID
        case .fileBrowser(let browser): return browser.workUnitID
        case .workUnit(let unit), .groupChat(let unit): return unit.parentID
        case .result: return nil
        }
    }

    /// The tint the row actually shows. A group color covers every tab in its
    /// nest — nested groups included — so a nested row prefers its own color,
    /// then the nearest colored ancestor, over anything further out.
    @MainActor
    func resolvedColorHex(workUnits: WorkUnitStore) -> String? {
        if let hex = (workUnit ?? groupChatUnit)?.colorHex { return hex }
        if let id = nestedWorkUnitID, let groupColor = workUnits.nestColorHex(for: id) {
            return groupColor
        }
        return colorHex
    }

    /// Nested rows cannot set an individual color while an ancestor in their
    /// nest has one; the nest owns the color for everything inside it.
    /// Top-level tabs and tabs in an uncolored nest remain individually
    /// colorable.
    @MainActor
    func canEditColor(workUnits: WorkUnitStore) -> Bool {
        guard canSetColor else { return false }
        guard let id = nestedWorkUnitID else { return true }
        return workUnits.nestColorHex(for: id) == nil
    }

    /// The palette name matching this row's own color, for VoiceOver; custom
    /// colors report their hex value instead.
    var colorName: String? {
        guard let colorHex else { return nil }
        return SidebarColor.allCases.first { $0.hex == colorHex }?.name ?? colorHex
    }

    /// Applies one picked color to whichever object this row belongs to.
    @MainActor
    func applyColor(_ colorHex: String?,
                    store: DocumentStore,
                    workUnits: WorkUnitStore) {
        switch colorTarget {
        case .document(let id): store.setDocumentColor(colorHex, for: id)
        case .terminal(let id): store.setTerminalColor(colorHex, for: id)
        case .browser(let id): store.setBrowserColor(colorHex, for: id)
        case .fileBrowser(let id): store.setFileBrowserColor(colorHex, for: id)
        case .group(let id): workUnits.setColor(colorHex, for: id)
        case nil: break
        }
    }

    /// Renames whichever object this row belongs to. Blank input clears a
    /// tab's custom name; a group keeps its title because it has no derived
    /// name to fall back to.
    @MainActor
    func applyTitle(_ title: String,
                    store: DocumentStore,
                    workUnits: WorkUnitStore) {
        switch self {
        case .open(let document, _): store.renameDocument(document.id, to: title)
        case .terminal(let terminal): store.renameTerminal(terminal.id, to: title)
        case .browser(let browser): store.renameBrowser(browser.id, to: title)
        case .fileBrowser(let browser): store.renameFileBrowser(browser.id, to: title)
        case .workUnit(let unit): workUnits.rename(unit.id, to: title)
        case .groupChat, .result: break
        }
    }
}

/// The object a sidebar row's tint belongs to. One case per tab kind, plus
/// the group that both its work-unit row and Discuss row tint.
enum SidebarColorTarget: Equatable {
    case document(OpenDocument.ID)
    case terminal(TerminalTab.ID)
    case browser(BrowserTab.ID)
    case fileBrowser(FileBrowserTab.ID)
    case group(WorkUnit.ID)
}

/// The fixed palette a sidebar tab or group can be tinted with. The colors
/// mirror the label palette so the sidebar has one visual vocabulary.
enum SidebarColor: String, CaseIterable, Identifiable {
    case red, orange, amber, green, teal, blue, indigo, purple, magenta, pink

    var id: String { rawValue }

    var name: String { rawValue.capitalized }

    var hex: String {
        switch self {
        case .red: return "#E5484D"
        case .orange: return "#F76808"
        case .amber: return "#FFB224"
        case .green: return "#46A758"
        case .teal: return "#12A594"
        case .blue: return "#0091FF"
        case .indigo: return "#3E63DD"
        case .purple: return "#8E4EC6"
        case .magenta: return "#D6409F"
        case .pink: return "#E93D82"
        }
    }
}

/// The left sidebar: open tabs, review work units with their nested
/// documents, terminals and browsers, colored label buttons, and a search
/// field that surfaces labeled files (open or not) which can be opened from
/// the results.
struct TabSidebarView: View {
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var labels: LabelStore
    @EnvironmentObject private var savedViews: SavedViewStore
    @EnvironmentObject private var workUnits: WorkUnitStore
    @EnvironmentObject private var chat: ChatStore
    @EnvironmentObject private var options: ViewOptions
    @Environment(\.openWindow) private var openWindow

    @AppStorage(ChatPanel.visibleKey) private var chatVisible = true

    @State private var query = ""
    @State private var sort: SidebarSort = .openOrder
    @State private var activeLabelID: FileLabel.ID?
    @State private var isNewWorkPresented = false
    @State private var newWorkMode: NewWorkMode = .pullRequest
    /// The group the New Work sheet's unit is nested inside, if any.
    @State private var newWorkParent: WorkUnit?
    @State private var isNewGroupPresented = false
    /// The group the New Empty Group sheet nests inside, if any.
    @State private var newGroupParent: WorkUnit?
    /// The group a dragged file is hovering over, for visible drop feedback.
    @State private var dropTargetUnitID: WorkUnit.ID?
    /// Which row's title is being edited inline, shared by the double-click
    /// gesture and the Rename menu item so both use the same editor.
    @State private var renaming = SidebarTitleRenaming()

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }
    private var isSearching: Bool { !trimmedQuery.isEmpty || activeLabelID != nil }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            if let loadFailure = workUnits.loadFailure {
                recordsNotice(loadFailure)
            }
            if let saveFailure = workUnits.saveFailure {
                recordsNotice(saveFailure)
            }
            if let id = activeLabelID, let label = labels.label(id: id) {
                activeFilterBar(label)
            }
            ThemedDivider()
            list
            // The bar is a plain element below the list, not a
            // `safeAreaInset` overlay: overlaying it left stale "ghost"
            // copies of the list's last row floating above the bar when the
            // bar's height changed, which no store action could clear.
            ThemedDivider()
            bottomBar
        }
        .themedChrome()
        .background(ThemeChrome.surface(options.currentTheme))
        .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 380)
        .sheet(isPresented: $isNewWorkPresented) {
            NewWorkView(initialMode: newWorkMode, parent: newWorkParent)
                // Sheets render on stock system backgrounds, so they must not
                // inherit the chrome's themed text color.
                .foregroundStyle(.primary)
        }
        .sheet(isPresented: $isNewGroupPresented) {
            NewGroupView(parent: newGroupParent)
                .foregroundStyle(.primary)
        }
    }

    // MARK: - Search & sort controls

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search files, groups, labels, or tabs", text: $query)
                .textFieldStyle(.plain)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            sortMenu
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: $sort) {
                ForEach(SidebarSort.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
            Divider()
            Menu("Filter by Label") {
                Button("All Labels") { activeLabelID = nil }
                ForEach(labels.allLabels) { label in
                    Button(label.name) { filterByLabel(label.name) }
                }
            }
            Divider()
            Button("New Label…") { promptForNewLabel(assigningTo: nil) }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort and filter")
    }

    private func activeFilterBar(_ label: FileLabel) -> some View {
        HStack(spacing: 6) {
            LabelPill(name: label.name, colorHex: label.colorHex)
            Text("\(items.count) " + (items.count == 1 ? "item" : "items"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                activeLabelID = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Clear label filter")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.5))
    }

    // MARK: - List

    private var list: some View {
        List(selection: selection) {
            if isSearching {
                Section(sectionTitle) {
                    ForEach(items) { item in
                        SidebarRow(item: item,
                                   renaming: renaming,
                                   onFilterLabel: filterByLabel)
                            .tag(item.id)
                            .contextMenu {
                                sidebarContextMenu(for: item)
                            }
                    }
                }
            } else {
                Section(sectionTitle) {
                    // Each review is a nested world: its documents,
                    // terminals and browsers sit under it in the tree, one
                    // disclosure group per work unit. Groups can hold other
                    // groups, so the rows render recursively.
                    ForEach(workUnits.topLevelUnits) { unit in
                        workUnitRow(unit)
                    }
                    ForEach(openItems) { item in
                        SidebarRow(item: item,
                                   renaming: renaming,
                                   onFilterLabel: filterByLabel)
                            .tag(item.id)
                            .contextMenu {
                                sidebarContextMenu(for: item)
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        // The sidebar material is grey; a themed sidebar shows the theme's
        // background instead, with the material kept for the stock look.
        .scrollContentBackground(options.currentTheme == nil ? .visible : .hidden)
    }

    /// A work unit row: a disclosure group whose children are the unit's
    /// nested groups, documents, terminals and browser tabs, and whose label
    /// offers another terminal in the worktree. The return type is erased
    /// because the row renders itself recursively for nested groups.
    private func workUnitRow(_ unit: WorkUnit) -> AnyView {
        let dropTarget = Binding(
            get: { dropTargetUnitID == unit.id },
            set: { dropTargetUnitID = $0 ? unit.id : nil }
        )
        return AnyView(DisclosureGroup(isExpanded: unitExpansion(unit.id)) {
            ForEach(workUnits.childUnits(of: unit.id)) { child in
                workUnitRow(child)
            }
            SidebarRow(item: .groupChat(unit),
                       renaming: renaming,
                       onFilterLabel: filterByLabel)
                .tag(SidebarItem.groupChatRowID(for: unit.id))
            ForEach(store.documents(inWorkUnit: unit.id)) { document in
                SidebarRow(item: documentItem(document),
                           renaming: renaming,
                           onFilterLabel: filterByLabel)
                    .tag(document.url.path)
                    .contextMenu {
                        sidebarContextMenu(for: documentItem(document))
                    }
            }
            ForEach(store.terminals(inWorkUnit: unit.id)) { terminal in
                SidebarRow(item: .terminal(terminal),
                           renaming: renaming,
                           onFilterLabel: filterByLabel)
                    .tag(SidebarItem.terminalRowID(for: terminal.id))
                    .contextMenu {
                        sidebarContextMenu(for: .terminal(terminal))
                    }
            }
            ForEach(store.browsers(inWorkUnit: unit.id)) { browser in
                SidebarRow(item: .browser(browser),
                           renaming: renaming,
                           onFilterLabel: filterByLabel)
                    .tag(SidebarItem.browserRowID(for: browser.id))
                    .contextMenu {
                        sidebarContextMenu(for: .browser(browser))
                    }
            }
            ForEach(store.fileBrowsers(inWorkUnit: unit.id)) { browser in
                SidebarRow(item: .fileBrowser(browser),
                           renaming: renaming,
                           onFilterLabel: filterByLabel)
                    .tag(SidebarItem.fileBrowserRowID(for: browser.id))
                    .contextMenu {
                        sidebarContextMenu(for: .fileBrowser(browser))
                    }
            }
        } label: {
            WorkUnitRowLabel(unit: unit,
                             renaming: renaming,
                             isDropTarget: dropTarget)
        }
        .tag(SidebarItem.workUnitRowID(for: unit.id))
        .contextMenu {
            sidebarContextMenu(for: .workUnit(unit))
        }
        // Sidebar rows drag their file URL as `public.url` while Finder drags
        // carry `public.file-url`, so both types are declared: without the
        // second, a sidebar drag never targeted the row and fell through to
        // the window-level open handler, reading as "nothing happened".
        .onDrop(of: [.fileURL, .url], isTargeted: dropTarget) { providers in
            // Option-drag copies the file into the group's workspace; a
            // plain drag keeps today's move-into-the-group behavior.
            if NSEvent.modifierFlags.contains(.option) {
                return store.copyDroppedFiles(providers, into: unit.id, workUnits: workUnits)
            }
            return store.moveDroppedFiles(providers, to: unit.id)
        })
    }

    /// A document's sidebar item, with its label names — shared by the
    /// top-level and nested rows.
    private func documentItem(_ document: OpenDocument) -> SidebarItem {
        .open(document, labels.labels(containing: document.url.path).map(\.name).sorted())
    }

    /// The context menu shared by every sidebar row, wired to the sheet
    /// presentations behind the New menu so a group's right-click New items
    /// open the same sheets the New button's do.
    private func sidebarContextMenu(for item: SidebarItem) -> SidebarContextMenu {
        SidebarContextMenu(item: item,
                           renaming: renaming,
                           onPresentNewWork: { mode, unit in presentNewWork(mode, in: unit) },
                           onPresentNewGroup: { unit in presentNewGroup(in: unit) })
    }

    /// The expansion binding for a work unit's nested contents, backed by the
    /// display state saved on the unit so each group reopens as the user left
    /// it.
    private func unitExpansion(_ id: WorkUnit.ID) -> Binding<Bool> {
        Binding(
            get: { workUnits.unit(id)?.isExpanded ?? false },
            set: { workUnits.setExpanded($0, for: id) }
        )
    }

    /// The sidebar's bottom bar: the New and Open File actions in one row,
    /// with Save View and the saved-view utilities underneath.
    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                newMenu
                openFileButton
                Button {
                    openWindow(id: ArchivesView.windowID)
                } label: {
                    Image(systemName: "archivebox")
                }
                .buttonStyle(.plain)
                .help("Browse and restore archived groups")
                .accessibilityLabel("Show archives")
            }
            HStack(spacing: 8) {
                saveViewButton
                if showsViewUtilities {
                    viewUtilities
                }
            }
        }
        .padding(10)
        .background(ThemeChrome.barSurface(options.currentTheme))
        .background(.bar)
    }

    private var openFileButton: some View {
        Button {
            store.presentOpenPanel()
        } label: {
            Label("Open File…", systemImage: "folder")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    private var saveViewButton: some View {
        Button {
            promptForNewView()
        } label: {
            Label("Save View", systemImage: "square.and.arrow.down")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .disabled(store.documents.isEmpty)
        .help("Save the files in the tab list as a named view")
    }

    /// Whether either saved-view utility is available to show.
    private var showsViewUtilities: Bool {
        store.canRestorePreviousView || !savedViews.views.isEmpty
    }

    /// The saved-view utilities, right-aligned: restoring the previous view
    /// and the saved-views menu.
    private var viewUtilities: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if store.canRestorePreviousView {
                Button {
                    store.requestRestorePreviousView()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.plain)
                .help("Restore the tabs from before the last view switch")
                .accessibilityLabel("Restore previous view")
            }
            savedViewsMenu
        }
    }

    /// The "New" button: the entry point for every creation action. Its items
    /// open inside the highlighted row's group — at the level the highlight
    /// is at — through the same `NewMenuItems` a group's context menu uses.
    private var newMenu: some View {
        let unit = highlightedWorkUnit(store: store, workUnits: workUnits)
        return Menu {
            NewMenuItems(unit: unit,
                         presentNewWork: { presentNewWork($0, in: unit) },
                         presentNewGroup: { presentNewGroup(in: unit) })
        } label: {
            Label("New", systemImage: "plus")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.borderlessButton)
        .help("Create a worktree-backed work unit, a new tab, or an empty group")
    }

    private func presentNewWork(_ mode: NewWorkMode, in unit: WorkUnit?) {
        newWorkMode = mode
        newWorkParent = unit
        isNewWorkPresented = true
    }

    private func presentNewGroup(in unit: WorkUnit?) {
        newGroupParent = unit
        isNewGroupPresented = true
    }

    /// The banner shown when saved reviews could not be read: the reviews
    /// still exist on disk, and the message says where the unreadable
    /// record file was kept so it can be recovered.
    private func recordsNotice(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.5))
    }

    @ViewBuilder
    private var savedViewsMenu: some View {
        if !savedViews.views.isEmpty {
            Menu {
                Section("Saved Views") {
                    ForEach(savedViews.views) { view in
                        Button(view.name) { store.requestOpen(view) }
                    }
                }
                Divider()
                ForEach(savedViews.views) { view in
                    Button(role: .destructive) {
                        savedViews.delete(id: view.id)
                    } label: {
                        Text("Delete \(view.name)")
                    }
                }
            } label: {
                Image(systemName: "bookmark")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Open a saved view")
        }
    }

    /// Selects an open tab or work unit, or opens the file when the row is a
    /// search result. Selecting one kind of tab clears the others' selection
    /// — directly here for sidebar clicks, and for every other selection
    /// path in `SelectionCoordinator` — so the detail column follows
    /// exactly what the user clicked.
    private var selection: Binding<String?> {
        Binding(
            get: {
                if let terminal = store.selectedTerminal {
                    return SidebarItem.terminalRowID(for: terminal.id)
                }
                if let browser = store.selectedBrowser {
                    return SidebarItem.browserRowID(for: browser.id)
                }
                if let browser = store.selectedFileBrowser {
                    return SidebarItem.fileBrowserRowID(for: browser.id)
                }
                if let unitID = store.selectedChatWorkUnitID {
                    return SidebarItem.groupChatRowID(for: unitID)
                }
                if let unit = workUnits.selectedWorkUnit {
                    return SidebarItem.workUnitRowID(for: unit.id)
                }
                return store.selectedDocument?.url.path
            },
            set: { id in
                guard let id else { return }
                if let unitID = SidebarItem.groupChatID(fromRowID: id) {
                    workUnits.select(unitID)
                    store.selectChat(in: unitID)
                    chatVisible = true
                } else if let unitID = SidebarItem.workUnitID(fromRowID: id) {
                    workUnits.select(unitID)
                    store.deselectChat()
                    // The overview takes the detail column from a visible
                    // terminal or browser, mirroring how selecting a
                    // document does.
                    store.dismissPanes()
                } else if let terminalID = SidebarItem.terminalID(fromRowID: id) {
                    workUnits.deselect()
                    store.selectTerminal(terminalID)
                } else if let browserID = SidebarItem.browserID(fromRowID: id) {
                    workUnits.deselect()
                    store.selectBrowser(browserID)
                } else if let browserID = SidebarItem.fileBrowserID(fromRowID: id) {
                    workUnits.deselect()
                    store.selectFileBrowser(browserID)
                } else if let document = store.documents.first(where: { $0.url.path == id }) {
                    workUnits.deselect()
                    store.selectDocument(document.id)
                } else {
                    workUnits.deselect()
                    store.open(url: URL(fileURLWithPath: id))
                }
            }
        )
    }

    /// The search-mode rows: matching files (open or not), terminals,
    /// browsers and review work units.
    private var items: [SidebarItem] {
        var files = labels.search(query: trimmedQuery, sort: sort.searchOrder ?? .label)
        if let id = activeLabelID, let name = labels.label(id: id)?.name {
            files = files.filter { $0.labels.contains(name) }
        }
        var results = files.map { file -> SidebarItem in
            if let document = store.documents.first(where: { $0.url.path == file.path }) {
                return .open(document, file.labels)
            }
            return .result(file)
        }
        // Terminal tabs match by title or directory; they carry no labels.
        results += SidebarItem.terminals(matchingQuery: trimmedQuery, in: store.terminals)
            .map { SidebarItem.terminal($0) }
        // Browser tabs match by title or address; they carry no labels.
        results += SidebarItem.browsers(matchingQuery: trimmedQuery, in: store.browsers)
            .map { SidebarItem.browser($0) }
        // File browsers match by title or root path.
        results += SidebarItem.fileBrowsers(matchingQuery: trimmedQuery, in: store.fileBrowsers)
            .map { SidebarItem.fileBrowser($0) }
        // Groups match by title, source, issue and label. An active label
        // filter narrows them to the groups carrying that label, the same way
        // it narrows the file results above.
        let labelNamesByID = Dictionary(uniqueKeysWithValues: labels.allLabels.map { ($0.id, $0.name) })
        var matchingUnits = workUnits.units
        if let id = activeLabelID {
            matchingUnits = matchingUnits.filter { $0.labelIDs.contains(id) }
        }
        if !trimmedQuery.isEmpty {
            matchingUnits = SidebarItem.workUnits(matchingQuery: trimmedQuery,
                                                  in: matchingUnits,
                                                  labelNamesByID: labelNamesByID)
        }
        results += matchingUnits.map { SidebarItem.workUnit($0) }
        return results
    }

    /// The non-search rows that are not nested under a live work unit:
    /// documents and top-level pane tabs, in the chosen order. A tab nested
    /// under a unit that has since been deleted —
    /// possible when a restored session outlives its review — falls back
    /// to the top-level list instead of disappearing.
    private var openItems: [SidebarItem] {
        let liveUnitIDs = Set(workUnits.units.map(\.id))
        func isTopLevel(_ id: WorkUnit.ID?) -> Bool {
            guard let id else { return true }
            return !liveUnitIDs.contains(id)
        }
        var openItems = orderedDocuments
            .filter { isTopLevel($0.workUnitID) }
            .map { document in
                SidebarItem.open(document, labels.labels(containing: document.url.path).map(\.name).sorted())
            }
        openItems += store.terminals
            .filter { isTopLevel($0.workUnitID) }
            .map { SidebarItem.terminal($0) }
        openItems += store.browsers
            .filter { isTopLevel($0.workUnitID) }
            .map { SidebarItem.browser($0) }
        openItems += store.fileBrowsers
            .filter { isTopLevel($0.workUnitID) }
            .map { SidebarItem.fileBrowser($0) }
        return openItems
    }

    private var orderedDocuments: [OpenDocument] {
        guard let order = sort.searchOrder else { return store.documents }
        let files = store.documents.map { document in
            LabeledFile(path: document.url.path, labels: labels.labels(containing: document.url.path).map(\.name))
        }
        let documentsByPath = Dictionary(uniqueKeysWithValues: store.documents.map { ($0.url.path, $0) })
        return LabelRegistry.sorted(files, by: order).compactMap { documentsByPath[$0.path] }
    }

    /// The heading over the open-tab section: one stable name regardless of
    /// the tab mix, so the header the user learned never renames itself as
    /// terminals, browsers or reviews come and go.
    static func sectionTitle(documentCount: Int,
                             terminalCount: Int,
                             browserCount: Int,
                             fileBrowserCount: Int = 0) -> String {
        documentCount == 0 && terminalCount == 0 && browserCount == 0 && fileBrowserCount == 0
            ? "No Files" : "Open Tabs"
    }

    private var sectionTitle: String {
        if isSearching {
            return items.count == 1 ? "1 Result" : "\(items.count) Results"
        }
        return Self.sectionTitle(documentCount: store.documents.count,
                                 terminalCount: store.terminals.count,
                                 browserCount: store.browsers.count,
                                 fileBrowserCount: store.fileBrowsers.count)
    }

    private func filterByLabel(_ name: String) {
        guard let label = labels.label(named: name) else { return }
        activeLabelID = label.id
        query = ""
    }
}

/// The work unit whose nest the sidebar's highlighted row sits in: the
/// selected group or its Discuss row itself, or the group owning the selected
/// terminal, web browser, file browser or document. The New menu opens its
/// new items inside this unit — at the level the highlight is at — and
/// returns nil for a top-level highlight, so those items open at the top
/// level too.
@MainActor
func highlightedWorkUnit(store: DocumentStore, workUnits: WorkUnitStore) -> WorkUnit? {
    let id = store.selectedChatWorkUnitID
        ?? workUnits.selectedWorkUnitID
        ?? store.selectedTerminal?.workUnitID
        ?? store.selectedBrowser?.workUnitID
        ?? store.selectedFileBrowser?.workUnitID
        ?? store.selectedDocument?.workUnitID
    return id.flatMap { workUnits.unit($0) }
}

/// Which sidebar row's title is being edited inline. The row draws the text
/// field and the context menu opens the same editor, so both entry points
/// share one draft and one commit path.
@Observable
final class SidebarTitleRenaming {
    /// The row identity whose title is being edited, or nil when idle.
    var rowID: String?
    /// The text field's working copy; nothing is committed until Return or
    /// the field loses focus.
    var draft = ""

    /// Starts editing one row, seeded with its current title.
    func begin(_ rowID: String, title: String) {
        self.rowID = rowID
        draft = title
    }

    /// Closes the editor, discarding the draft.
    func cancel() {
        rowID = nil
        draft = ""
    }
}

/// A row title that becomes an inline text field on double-click. Return and
/// clicking away commit the draft; Escape restores the old title.
private struct EditableSidebarTitle: View {
    @Bindable var renaming: SidebarTitleRenaming
    let rowID: String
    let title: String
    let commit: (String) -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        if renaming.rowID == rowID {
            TextField("Name", text: $renaming.draft)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onAppear { isFocused = true }
                .onSubmit { finish() }
                .onExitCommand { renaming.cancel() }
                .onChange(of: isFocused) { _, focused in
                    if !focused { finish() }
                }
                .accessibilityLabel("Name for \(title)")
                .accessibilityIdentifier("sidebar-title-field-\(rowID)")
        } else {
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
                .onTapGesture(count: 2) {
                    renaming.begin(rowID, title: title)
                }
                .help("Double-click to rename")
                .accessibilityLabel(title)
                .accessibilityHint("Double-click to rename")
        }
    }

    /// Commits once, even though submitting also drops focus.
    private func finish() {
        guard renaming.rowID == rowID else { return }
        commit(renaming.draft)
        renaming.cancel()
    }
}

/// The label of a group row: icon, title, a caption, its label pills, and the
/// action appropriate for its kind — a new terminal for worktrees, a Labels
/// menu for empty groups.
private struct WorkUnitRowLabel: View {
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var labels: LabelStore
    @EnvironmentObject private var workUnits: WorkUnitStore
    let unit: WorkUnit
    let renaming: SidebarTitleRenaming
    var isDropTarget: Binding<Bool> = .constant(false)

    private var labelNames: [String] {
        unit.labelIDs.compactMap { labels.label(id: $0)?.name }.sorted()
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .foregroundStyle(unit.colorHex.map { AnyShapeStyle(HexColor.color($0)) } ?? AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 2) {
                EditableSidebarTitle(
                    renaming: renaming,
                    rowID: SidebarItem.workUnit(unit).id,
                    title: unit.title,
                    commit: { workUnits.rename(unit.id, to: $0) })
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !labelNames.isEmpty {
                    LabelPills(names: labelNames)
                }
            }
            Spacer(minLength: 4)
            SidebarColorButton(item: .workUnit(unit))
            if unit.hasWorktree {
                Button {
                    store.openTerminal(in: unit.worktreeURL, workUnitID: unit.id)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open another terminal in this work unit's worktree")
                .accessibilityLabel("New terminal in work unit \(unit.title)")
            } else {
                Menu {
                    GroupLabelMenuItems(unit: unit)
                } label: {
                    Image(systemName: "tag")
                        .font(.system(size: 11))
                        .padding(2)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Labels for \(unit.title)")
                .accessibilityLabel("Labels for group \(unit.title)")
            }
        }
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(unit.colorHex.map { HexColor.color($0).opacity(0.16) } ?? Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(Color.accentColor,
                                      lineWidth: isDropTarget.wrappedValue ? 2 : 0)
                )
        )
    }

    private var iconName: String {
        switch unit.kind {
        case .group: return "rectangle.3.group"
        case .clone: return "folder"
        case .pullRequest: return "arrow.triangle.branch"
        }
    }

    /// The linked issue, source URL or a plain description for an empty group.
    private var caption: String {
        if let issue = unit.issueReference, !issue.isEmpty { return issue }
        return unit.kind == .group ? "Empty group" : unit.sourceURL.absoluteString
    }
}

/// A single sidebar row with its label buttons and per-tab actions.
private struct SidebarRow: View {
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var workUnits: WorkUnitStore
    let item: SidebarItem
    let renaming: SidebarTitleRenaming
    let onFilterLabel: (String) -> Void

    /// The color the row paints itself with, including a nest's color for a
    /// nested tab.
    private var displayColor: String? {
        item.resolvedColorHex(workUnits: workUnits)
    }

    /// Commits an inline rename to the row's owning tab or group.
    private func rename(_ title: String) {
        item.applyTitle(title, store: store, workUnits: workUnits)
    }

    /// A soft wash behind the row content, so the tab itself changes color
    /// rather than only its small color control.
    @ViewBuilder
    private var rowTint: some View {
        if let displayColor {
            RoundedRectangle(cornerRadius: 4)
                .fill(HexColor.color(displayColor).opacity(0.16))
        }
    }

    var body: some View {
        if let terminal = item.terminal {
            terminalRow(terminal)
        } else if let browser = item.browser {
            browserRow(browser)
        } else if let browser = item.fileBrowser {
            fileBrowserRow(browser)
        } else if let unit = item.groupChatUnit {
            groupChatRow(unit)
        } else if let unit = item.workUnit {
            // The search-mode rendering; the tree nests work units through
            // `TabSidebarView.workUnitRow(_:)` instead.
            WorkUnitRowLabel(unit: unit, renaming: renaming)
        } else {
            tabRow
        }
    }

    /// The terminal tab row: terminal icon, title, working directory and a
    /// close button.
    private func terminalRow(_ terminal: TerminalTab) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "terminal")
                .foregroundStyle(displayColor.map { AnyShapeStyle(HexColor.color($0)) } ?? AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 2) {
                EditableSidebarTitle(
                    renaming: renaming,
                    rowID: item.id,
                    title: terminal.title,
                    commit: { rename($0) })
                Text(terminal.workingDirectory.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            SidebarColorButton(item: .terminal(terminal))
            Button {
                store.requestCloseTerminal(terminal.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close terminal tab (terminates the shell and its running programs)")
            .accessibilityLabel(closeLabel(for: terminal))
        }
        .padding(.vertical, 2)
        .background(rowTint)
    }

    /// Close buttons need names unique per terminal: titles are not unique
    /// (the default is the working directory's last path component), so the
    /// label carries the tab's ordinal among the open terminals.
    private func closeLabel(for terminal: TerminalTab) -> String {
        guard let index = store.terminals.firstIndex(where: { $0.id == terminal.id }) else {
            return "Close terminal \(terminal.title)"
        }
        return "Close terminal \(index + 1) of \(store.terminals.count): \(terminal.title)"
    }

    /// The browser tab row: browser icon, title, address and a close button.
    private func browserRow(_ browser: BrowserTab) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "safari")
                .foregroundStyle(displayColor.map { AnyShapeStyle(HexColor.color($0)) } ?? AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 2) {
                EditableSidebarTitle(
                    renaming: renaming,
                    rowID: item.id,
                    title: browser.title,
                    commit: { rename($0) })
                Text(browser.url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            SidebarColorButton(item: .browser(browser))
            Button {
                store.closeBrowser(browser.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close browser tab")
            .accessibilityLabel(closeLabel(for: browser))
        }
        .padding(.vertical, 2)
        .background(rowTint)
    }

    /// Close buttons need names unique per browser tab, mirroring the
    /// terminal rows: titles are not unique, so the label carries the tab's
    /// ordinal among the open browsers.
    private func closeLabel(for browser: BrowserTab) -> String {
        guard let index = store.browsers.firstIndex(where: { $0.id == browser.id }) else {
            return "Close browser \(browser.title)"
        }
        return "Close browser \(index + 1) of \(store.browsers.count): \(browser.title)"
    }

    /// The file-browser tab row: folder icon, title, root directory and a
    /// close button.
    private func fileBrowserRow(_ browser: FileBrowserTab) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .foregroundStyle(displayColor.map { AnyShapeStyle(HexColor.color($0)) } ?? AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 2) {
                EditableSidebarTitle(
                    renaming: renaming,
                    rowID: item.id,
                    title: browser.title,
                    commit: { rename($0) })
                Text(browser.rootURL.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            SidebarColorButton(item: .fileBrowser(browser))
            Button {
                store.closeFileBrowser(browser.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close file browser tab")
            .accessibilityLabel(closeLabel(for: browser))
        }
        .padding(.vertical, 2)
        .background(rowTint)
    }

    /// The nested Discuss row for one work unit. It is a conversation, not a
    /// tab: selecting it shows the group's overview and scopes the right-hand
    /// panel to every document open under the unit.
    private func groupChatRow(_ unit: WorkUnit) -> some View {
        let documentCount = store.documents(inWorkUnit: unit.id).count
        return HStack(spacing: 8) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .foregroundStyle(displayColor.map { AnyShapeStyle(HexColor.color($0)) } ?? AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 2) {
                Text("Discuss")
                    .lineLimit(1)
                Text(documentCount == 1 ? "1 document in this group"
                                        : "\(documentCount) documents in this group")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            SidebarColorButton(item: .groupChat(unit))
        }
        .padding(.vertical, 2)
        .background(rowTint)
        .accessibilityLabel("Discuss \(unit.title) group")
    }

    /// Close buttons need names unique per file browser, mirroring the other
    /// pane rows: titles are not unique, so the label carries the ordinal.
    private func closeLabel(for browser: FileBrowserTab) -> String {
        guard let index = store.fileBrowsers.firstIndex(where: { $0.id == browser.id }) else {
            return "Close file browser \(browser.title)"
        }
        return "Close file browser \(index + 1) of \(store.fileBrowsers.count): \(browser.title)"
    }

    /// The document tab and search result row. File rows are draggable so an
    /// open document can be dropped onto a group to nest it there.
    @ViewBuilder
    private var tabRow: some View {
        HStack(spacing: 8) {
            Image(systemName: item.document != nil ? "doc.text" : "doc.text.magnifyingglass")
                .foregroundStyle(displayColor.map { AnyShapeStyle(HexColor.color($0)) } ?? AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if item.canRename {
                        EditableSidebarTitle(
                            renaming: renaming,
                            rowID: item.id,
                            title: item.title,
                            commit: { rename($0) })
                    } else {
                        Text(item.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if let document = item.document, document.isDirty {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 7))
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Unsaved changes in \(document.fileName)")
                    }
                }
                Text(item.fileName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !item.labelNames.isEmpty {
                    LabelPills(names: item.labelNames, onTap: onFilterLabel)
                }
            }
            Spacer(minLength: 4)
            SidebarColorButton(item: item)
            if let document = item.document {
                Button {
                    store.refresh(document.id)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Reload from disk")
                .accessibilityLabel("Reload \(document.fileName) from disk")
                Button {
                    store.requestCloseDocument(document.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close tab")
                .accessibilityLabel("Close \(document.fileName)")
            }
            Menu {
                LabelMenuItems(path: item.path)
            } label: {
                Image(systemName: "tag")
                    .font(.system(size: 11))
                    .padding(2)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Labels")
        }
        .padding(.vertical, 2)
        .background(rowTint)
        .draggable(URL(fileURLWithPath: item.path))
    }
}

/// The small circular control that opens a row's palette. The row itself
/// carries the color, so the circle stays neutral; it is hidden for tabs
/// whose nest already owns the color, and for search results, which have no
/// tab to color.
private struct SidebarColorButton: View {
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var workUnits: WorkUnitStore
    let item: SidebarItem

    @State private var isPickerPresented = false

    var body: some View {
        if item.canEditColor(workUnits: workUnits) {
            Button {
                isPickerPresented = true
            } label: {
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.55), lineWidth: 1)
                    .frame(width: 12, height: 12)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Color for \(item.title)")
            .accessibilityLabel("Color for \(item.title), \(item.path)")
            .accessibilityValue(item.colorName ?? "Default")
            .accessibilityIdentifier("sidebar-color-\(item.id)")
            .popover(isPresented: $isPickerPresented, arrowEdge: .bottom) {
                SidebarColorPicker(item: item)
            }
        }
    }
}

/// The palette behind a row's color button: the shared swatches, the system
/// color picker for anything else, and a way back to no color.
private struct SidebarColorPicker: View {
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var workUnits: WorkUnitStore
    @Environment(\.dismiss) private var dismiss
    let item: SidebarItem

    private let columns = Array(repeating: GridItem(.fixed(22), spacing: 8), count: 5)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(SidebarColor.allCases) { color in
                    Button {
                        apply(color.hex)
                    } label: {
                        Circle()
                            .fill(HexColor.color(color.hex))
                            .overlay {
                                if item.colorHex == color.hex {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(HexColor.contrastText(color.hex))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .frame(width: 22, height: 22)
                    .help(color.name)
                    .accessibilityLabel(color.name)
                    .accessibilityAddTraits(item.colorHex == color.hex ? .isSelected : [])
                }
            }
            Divider()
            HStack(spacing: 8) {
                ColorPicker("Custom Color", selection: customColor, supportsOpacity: false)
                    .labelsHidden()
                    .accessibilityLabel("Custom color for \(item.title)")
                Text("Custom")
                    .font(.caption)
                Spacer(minLength: 0)
                Button("No Color") { apply(nil) }
                    .disabled(item.colorHex == nil)
            }
        }
        .padding(12)
        .frame(width: 166)
    }

    /// The system picker needs a concrete color; an uncolored row starts it
    /// at gray so the well is visible, and the first pick becomes the tint.
    private var customColor: Binding<Color> {
        Binding(
            get: { item.colorHex.map(HexColor.color) ?? .gray },
            set: { newColor in
                guard let hex = HexColor.hex(from: newColor) else { return }
                apply(hex)
            }
        )
    }

    private func apply(_ colorHex: String?) {
        item.applyColor(colorHex, store: store, workUnits: workUnits)
    }
}

/// The right-click menu shared by open tabs, work units and search results.
private struct SidebarContextMenu: View {
    @EnvironmentObject private var store: DocumentStore
    @EnvironmentObject private var workUnits: WorkUnitStore
    @EnvironmentObject private var archives: ArchiveStore
    @EnvironmentObject private var chat: ChatStore
    let item: SidebarItem
    let renaming: SidebarTitleRenaming
    /// Presents the New Work sheet with the created unit nested inside the
    /// group whose menu was opened — the same sheet the New button shows.
    let onPresentNewWork: (NewWorkMode, WorkUnit) -> Void
    /// Presents the New Empty Group sheet nested inside that group.
    let onPresentNewGroup: (WorkUnit) -> Void

    var body: some View {
        Group {
            if item.canRename {
                Button("Rename…") {
                    renaming.begin(item.id, title: item.title)
                }
                Divider()
            }
            if let unit = item.workUnit {
                nestMenu(unit)
            } else {
                tabMenu
            }
        }
    }

    /// The one context menu for every nest. Its sections adapt to whether the
    /// unit owns a worktree, but there is a single implementation for empty
    /// groups and git-backed reviews.
    @ViewBuilder
    private func nestMenu(_ unit: WorkUnit) -> some View {
        let actions = NestMenuActions.for(unit,
                                          canOpenSourceInBrowser: canOpenInBrowser(unit.sourceURL))

        if actions.showsOpenSource {
            Button(unit.kind == .pullRequest ? "Open Pull Request" : "Open Repository") {
                NSWorkspace.shared.open(unit.sourceURL)
            }
        }
        if actions.showsGroupAdd {
            // The same New menu the bottom bar's button shows, with every
            // item opening inside this group.
            NewMenuItems(unit: unit,
                         presentNewWork: { onPresentNewWork($0, unit) },
                         presentNewGroup: { onPresentNewGroup(unit) })
        }
        if actions.showsWorktreeActions {
            Button("New Terminal in Worktree") {
                store.openTerminal(in: unit.worktreeURL, workUnitID: unit.id)
            }
            Button("New Markdown in Worktree") {
                NewTabActions.addMarkdown(store: store, workUnits: workUnits, to: unit)
            }
            if actions.showsOpenSource {
                Button("New Browser in Worktree") {
                    // The unit's source page is where its work starts, so the new
                    // browser tab opens on it; navigation stays in the tab.
                    store.openBrowserTab(url: unit.sourceURL, workUnitID: unit.id)
                }
            }
            Divider()
            Button("Reveal Worktree in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([unit.worktreeURL])
            }
            Button("Browse Worktree") {
                store.openFileBrowser(rootURL: unit.worktreeURL, workUnitID: unit.id)
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(unit.worktreePath, forType: .string)
            }
        }

        Divider()
        Button(unit.baseFolderPath == nil ? "Set Base Folder…" : "Change Base Folder…") {
            if let path = GroupBaseFolderPicker.choose(startingAt: unit.baseFolderPath) {
                workUnits.setBaseFolder(path, for: unit.id)
            }
        }
        if let baseFolderPath = unit.baseFolderPath {
            Button("Reveal Base Folder in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: baseFolderPath)])
            }
            Button("Clear Base Folder") { workUnits.setBaseFolder(nil, for: unit.id) }
        }
        Menu("Labels") { GroupLabelMenuItems(unit: unit) }
        Button("Archive Group…") {
            confirmArchive(unit, archives: archives, workUnits: workUnits,
                           documents: store, chats: chat)
        }
        if actions.showsGroupManagement {
            Button("Delete Group…", role: .destructive) { confirmDelete(unit) }
        }
    }

    /// The document, pane-tab and search-result menu.
    @ViewBuilder
    private var tabMenu: some View {
        Button("Open") { open() }
        Divider()
        if let browser = item.browser {
            // A browser tab's row is an address, not a file path, so the
            // Finder and label actions do not apply to it.
            Button("Close Browser") { store.closeBrowser(browser.id) }
        } else if let browser = item.fileBrowser {
            Button("Reveal Root in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([browser.rootURL])
            }
            Button("Copy Root Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(browser.rootURL.path, forType: .string)
            }
            Button("Close File Browser") { store.closeFileBrowser(browser.id) }
        } else {
            if item.terminal == nil {
                Menu("Labels") { LabelMenuItems(path: item.path) }
            }
            if let document = item.document {
                Button("Save") {
                    do {
                        try store.save(document.id)
                    } catch {
                        store.recordSaveFailure(error, for: document)
                    }
                }
                .disabled(!document.isDirty)
                Button("Revert to Saved Version") { store.requestRevert(document.id) }
                    .disabled(!document.isDirty)
                Button("Reload from Disk") { store.refresh(document.id) }
            }
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path, forType: .string)
            }
            if let document = item.document {
                Divider()
                Button("Close Tab") { store.requestCloseDocument(document.id) }
            }
            if let terminal = item.terminal {
                Divider()
                Button("Close Terminal") { store.requestCloseTerminal(terminal.id) }
            }
        }
    }

    private func canOpenInBrowser(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private func open() {
        if let document = item.document {
            store.selectDocument(document.id)
        } else if let terminal = item.terminal {
            store.selectTerminal(terminal.id)
        } else if let browser = item.browser {
            store.selectBrowser(browser.id)
        } else if let browser = item.fileBrowser {
            store.selectFileBrowser(browser.id)
        } else {
            store.open(url: URL(fileURLWithPath: item.path))
        }
    }

    private func confirmDelete(_ unit: WorkUnit) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(unit.title)”?"
        alert.informativeText = deleteMessage(for: unit)
        alert.addButton(withTitle: "Delete Group")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        try? workUnits.delete(unit.id)
        if store.selectedChatWorkUnitID == unit.id {
            store.deselectChat()
        }
        // Documents land in the deleted group's parent — the top level when
        // it had none — mirroring how nested groups move up a level.
        store.unnestDocuments(inWorkUnit: unit.id, to: unit.parentID)
    }

    /// What deleting the group will do to disk: a generated workspace goes
    /// with the record, a user-chosen base folder stays.
    private func deleteMessage(for unit: WorkUnit) -> String {
        if let base = unit.baseFolderURL, workUnits.isManagedUnitDirectory(base) {
            return "The group and its workspace folder will be removed from disk. Open documents stay open at the top level; files inside the workspace are deleted."
        }
        return "The group will be removed. Its files stay open at the top level."
    }
}

/// Which sections the single nest context menu shows, derived from the nest's
/// capabilities so the view has no second menu implementation to keep in sync.
struct NestMenuActions: Equatable {
    var showsOpenSource = false
    var showsGroupAdd = false
    var showsWorktreeActions = false
    var showsGroupManagement = false

    static func `for`(_ unit: WorkUnit, canOpenSourceInBrowser: Bool) -> Self {
        let hasWorktree = unit.hasWorktree
        return Self(
            showsOpenSource: hasWorktree && canOpenSourceInBrowser,
            showsGroupAdd: !hasWorktree,
            showsWorktreeActions: hasWorktree,
            showsGroupManagement: !hasWorktree)
    }
}

/// Asks for a name and snapshots every open tab as a saved view. Uses a modal
/// alert so it can be triggered from the sidebar and the Tabs menu alike.
@MainActor
func promptForNewView() {
    let store = DocumentStore.shared
    let count = store.currentViewArtifactCount
    guard count > 0 else { return }

    let alert = NSAlert()
    alert.messageText = "Save View"
    alert.informativeText = count == 1
        ? "Enter a name; the open tab will be stored as a view."
        : "Enter a name; the \(count) open tabs will be stored as a view."
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")

    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
    field.placeholderString = "View name"
    alert.accessoryView = field
    alert.window.initialFirstResponder = field

    guard alert.runModal() == .alertFirstButtonReturn else { return }
    store.saveCurrentView(named: field.stringValue, into: .shared)
}
