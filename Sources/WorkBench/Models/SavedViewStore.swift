import Foundation

/// A named snapshot of the tabs open in the app: documents, terminals, web
/// browsers and file browsers, each with its work-unit nesting and the tab
/// that was visible when the view was saved.
struct SavedView: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var paths: [String]
    /// The review work unit each path is nested under, aligned with
    /// `paths`; nil entries — and a nil array, for snapshots saved before
    /// nesting existed — mean top-level tabs.
    var workUnitIDs: [String?]?
    /// The sidebar color each path carries, aligned with `paths`; nil entries
    /// and a nil array mean uncolored tabs, including older snapshots.
    var colors: [String?]?
    /// The custom display name each path carries, aligned with `paths`; nil
    /// entries and a nil array mean each tab shows its file-derived name.
    var titles: [String?]?
    var selectedPath: String?
    /// Optional so views saved before pane snapshots existed still decode;
    /// nil means the view records only its documents.
    var terminals: [SavedTerminal]?
    var webBrowsers: [SavedWebBrowser]?
    var fileBrowsers: [SavedFileBrowser]?
    var selection: SavedSelection?

    init(id: UUID = UUID(), name: String, paths: [String],
         workUnitIDs: [String?]? = nil, colors: [String?]? = nil,
         titles: [String?]? = nil,
         selectedPath: String? = nil,
         terminals: [SavedTerminal]? = nil,
         webBrowsers: [SavedWebBrowser]? = nil,
         fileBrowsers: [SavedFileBrowser]? = nil,
         selection: SavedSelection? = nil) {
        self.id = id
        self.name = name
        self.paths = paths
        self.workUnitIDs = workUnitIDs
        self.colors = colors
        self.titles = titles
        self.selectedPath = selectedPath
        self.terminals = terminals
        self.webBrowsers = webBrowsers
        self.fileBrowsers = fileBrowsers
        self.selection = selection
    }

    /// How many files the snapshot stores.
    var fileCount: Int { paths.count }

    /// How many tabs of every kind the snapshot stores.
    var artifactCount: Int {
        paths.count + (terminals?.count ?? 0)
            + (webBrowsers?.count ?? 0) + (fileBrowsers?.count ?? 0)
    }
}

/// Owns the named snapshots of the open tab list. State is persisted as JSON
/// in Application Support so saved views survive launches.
@MainActor
final class SavedViewStore: ObservableObject {

    static let shared = SavedViewStore()

    @Published private(set) var views: [SavedView]

    private let storageURL: URL
    private let fileManager = FileManager.default

    init(storageURL: URL = SavedViewStore.defaultStorageURL) {
        self.storageURL = storageURL
        self.views = SavedViewStore.load(from: storageURL)
    }

    nonisolated static var defaultStorageURL: URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("MarkdownViewer", isDirectory: true)
            .appendingPathComponent("saved-views.json")
    }

    /// Stores an already-built snapshot under its own name, replacing any
    /// existing view with the same name.
    @discardableResult
    func save(_ view: SavedView) -> SavedView? {
        save(name: view.name,
             paths: view.paths,
             workUnitIDs: view.workUnitIDs,
             colors: view.colors,
             titles: view.titles,
             selectedPath: view.selectedPath,
             terminals: view.terminals,
             webBrowsers: view.webBrowsers,
             fileBrowsers: view.fileBrowsers,
             selection: view.selection)
    }

    /// Stores a snapshot, replacing any existing view with the same name.
    /// Returns nil when the name is blank or there are no tabs to save; a view
    /// holding only terminal, browser or file-browser tabs is still valid.
    @discardableResult
    func save(name: String, paths: [String], workUnitIDs: [String?]? = nil,
              colors: [String?]? = nil, titles: [String?]? = nil,
              selectedPath: String?,
              terminals: [SavedTerminal]? = nil,
              webBrowsers: [SavedWebBrowser]? = nil,
              fileBrowsers: [SavedFileBrowser]? = nil,
              selection: SavedSelection? = nil) -> SavedView? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !paths.isEmpty || !(terminals ?? []).isEmpty
                || !(webBrowsers ?? []).isEmpty || !(fileBrowsers ?? []).isEmpty
        else { return nil }
        let view = SavedView(name: trimmed, paths: paths,
                             workUnitIDs: workUnitIDs, colors: colors,
                             titles: titles,
                             selectedPath: selectedPath,
                             terminals: terminals, webBrowsers: webBrowsers,
                             fileBrowsers: fileBrowsers, selection: selection)
        views.removeAll { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
        views.insert(view, at: 0)
        persist()
        return view
    }

    func delete(id: SavedView.ID) {
        views.removeAll { $0.id == id }
        persist()
    }

    // MARK: - Persistence

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try fileManager.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try encoder.encode(views).write(to: storageURL, options: .atomic)
        } catch {
            // Persistence is best-effort; in-memory state remains authoritative.
        }
    }

    private static func load(from url: URL) -> [SavedView] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([SavedView].self, from: data)) ?? []
    }
}
