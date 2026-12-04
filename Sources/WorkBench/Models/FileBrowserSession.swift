import Combine
import Foundation

/// The long-lived state behind one file-browser tab: the folder on screen,
/// its listing, the user's selection, search/hidden-file filters and the
/// back/forward history. The store owns one session per tab so switching tabs
/// returns to the same folder, just as browser tabs keep their page.
@MainActor
final class FileBrowserSession: ObservableObject {

    /// The tree this session may browse; navigation cannot leave it.
    let rootURL: URL

    /// The folder currently listed in the pane.
    @Published private(set) var currentDirectory: URL
    /// The unfiltered listing of `currentDirectory`, sorted with folders
    /// first. Search and hidden-file filtering happen at read time so they
    /// need no rescan of disk.
    @Published private(set) var entries: [FileEntry] = []
    /// The ids of the rows the user has selected.
    @Published private(set) var selectedEntryIDs: Set<FileEntry.ID> = []
    /// A distinct reason the folder could not be listed, when one occurs.
    @Published private(set) var errorMessage: String?
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false

    /// The pane's search query. Exposed as a binding because it is pure view
    /// state owned by the session, not by a SwiftUI `View` that can vanish
    /// when its tab is deselected.
    @Published var searchText = ""
    /// Whether dotfiles and dot-directories appear in the listing.
    @Published var showsHiddenFiles = false

    /// The selected rows that can be opened as documents, already filtered
    /// by what is visible so a hidden or filtered-out selection is never
    /// opened by accident.
    var selectedFiles: [FileEntry] {
        visibleEntries.filter { !$0.isDirectory && selectedEntryIDs.contains($0.id) }
    }

    var canOpenSelected: Bool { !selectedFiles.isEmpty }
    var canGoUp: Bool { currentDirectory != rootURL }

    /// The listing after the search and hidden-file filters are applied.
    var visibleEntries: [FileEntry] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            if !showsHiddenFiles && entry.name.hasPrefix(".") { return false }
            guard !trimmed.isEmpty else { return true }
            return entry.name.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private let fileManager: FileManager
    private var backHistory: [URL] = []
    private var forwardHistory: [URL] = []

    init(rootURL: URL,
         initialDirectory: URL? = nil,
         fileManager: FileManager = .default) {
        let root = rootURL.standardizedFileURL
        let requested = (initialDirectory ?? root).standardizedFileURL
        self.rootURL = root
        self.currentDirectory = Self.isWithin(requested, root: root) ? requested : root
        self.fileManager = fileManager
        loadEntries()
        updateHistoryFlags()
    }

    // MARK: - Navigation

    /// Navigates into a directory inside the root. Directories that have
    /// disappeared, files, and paths outside the root leave the current
    /// folder untouched.
    @discardableResult
    func navigate(to url: URL) -> Bool {
        let destination = url.standardizedFileURL
        guard destination != currentDirectory,
              Self.isWithin(destination, root: rootURL),
              isDirectory(destination) else { return false }
        backHistory.append(currentDirectory)
        forwardHistory.removeAll()
        currentDirectory = destination
        clearSelectionAndLoad()
        updateHistoryFlags()
        return true
    }

    @discardableResult
    func goBack() -> Bool {
        guard let previous = backHistory.popLast() else { return false }
        forwardHistory.append(currentDirectory)
        currentDirectory = previous
        clearSelectionAndLoad()
        updateHistoryFlags()
        return true
    }

    @discardableResult
    func goForward() -> Bool {
        guard let next = forwardHistory.popLast() else { return false }
        backHistory.append(currentDirectory)
        currentDirectory = next
        clearSelectionAndLoad()
        updateHistoryFlags()
        return true
    }

    @discardableResult
    func goUp() -> Bool {
        guard canGoUp else { return false }
        return navigate(to: currentDirectory.deletingLastPathComponent())
    }

    @discardableResult
    func goToRoot() -> Bool {
        navigate(to: rootURL)
    }

    /// Re-reads the current folder, e.g. after a file was created elsewhere.
    func refresh() {
        clearSelectionAndLoad()
    }

    // MARK: - Filters and selection

    func setShowsHiddenFiles(_ enabled: Bool) {
        showsHiddenFiles = enabled
        updateSelection(selectedEntryIDs)
    }

    /// Applies a `List` selection change, dropping ids that are no longer
    /// visible under the current filters.
    func updateSelection(_ ids: Set<FileEntry.ID>) {
        let visibleIDs = Set(visibleEntries.map(\.id))
        selectedEntryIDs = ids.intersection(visibleIDs)
    }

    func clearSelection() {
        selectedEntryIDs = []
    }

    // MARK: - Listing

    private func clearSelectionAndLoad() {
        selectedEntryIDs = []
        loadEntries()
    }

    private func loadEntries() {
        do {
            let urls = try fileManager.contentsOfDirectory(
                at: currentDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .localizedNameKey],
                options: [.skipsSubdirectoryDescendants])
            entries = urls.compactMap { FileEntry.make(url: $0) }.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            errorMessage = nil
        } catch {
            entries = []
            errorMessage = "Couldn't read \(currentDirectory.path). \(error.localizedDescription)"
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    private func updateHistoryFlags() {
        canGoBack = !backHistory.isEmpty
        canGoForward = !forwardHistory.isEmpty
    }

    /// A path is inside the root when it has the root's path components as a
    /// prefix. Comparing components (instead of a string prefix) keeps a
    /// sibling such as `repo-old` out of `repo`, and resolving symlinks keeps
    /// a link in the worktree from browsing outside it.
    static func isWithin(_ url: URL, root: URL) -> Bool {
        let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard resolvedURL.count >= resolvedRoot.count else { return false }
        return Array(resolvedURL.prefix(resolvedRoot.count)) == resolvedRoot
    }
}
