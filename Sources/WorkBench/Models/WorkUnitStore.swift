import Foundation

/// Why creating a review failed — each case carries the plain-language reason
/// the wizard shows.
enum ReviewError: LocalizedError, Equatable {
    /// The URL is not a GitHub pull request URL.
    case invalidPullRequestURL
    /// The input is neither a git repository URL nor a local path.
    case invalidRepositoryURL
    /// Git could not clone the repository or create the worktree; the
    /// associated value is git's own message.
    case worktreeCreationFailed(String)
    /// A raw git command failed; the values are its exit status and its
    /// combined output, shown to the user verbatim.
    case gitFailed(exitStatus: Int, output: String)

    var errorDescription: String? {
        switch self {
        case .invalidPullRequestURL:
            "That is not a GitHub pull request URL. Use the PR's own address, e.g. https://github.com/owner/repo/pull/123."
        case .invalidRepositoryURL:
            "That is not a git repository URL. Enter an https or ssh clone URL, or a local repository path."
        case .worktreeCreationFailed(let message):
            "The repository could not be checked out into a worktree. \(message)"
        case .gitFailed(let exitStatus, let output):
            "A git command failed (exit status \(exitStatus)). \(output)"
        }
    }
}

/// Owns the review work units: creating their git worktrees, tracking the
/// selected unit, and persisting the unit records so
/// reviews survive relaunches. Worktrees stay on disk until the user deletes
/// the review.
@MainActor
final class WorkUnitStore: ObservableObject {

    static let shared = WorkUnitStore()

    @Published private(set) var units: [WorkUnit] = []
    /// The work unit selected in the sidebar, if any. A selected unit shows
    /// its review overview in the detail column (a selected terminal still
    /// wins the column, exactly as it does over the selected document) and
    /// scopes new terminals to its worktree. Selecting a document or
    /// terminal clears it — `SelectionCoordinator` watches every selection
    /// path, not just sidebar clicks.
    @Published private(set) var selectedWorkUnitID: WorkUnit.ID?
    /// Why the saved review records could not be loaded, if they could not:
    /// the user needs to know their reviews were not read and that the
    /// unreadable file was kept on disk rather than replaced.
    @Published private(set) var loadFailure: String?
    /// Why the review records could not be saved, if a save failed: the
    /// user needs to know their reviews will not survive a relaunch even
    /// though they remain open now.
    @Published private(set) var saveFailure: String?

    /// Runs one git command — arguments plus the directory to run it in —
    /// returning its output. Injectable so tests can fake worktree creation
    /// without the network.
    typealias GitRunner = @Sendable ([String], URL?) throws -> String

    private let git: GitRunner
    /// The managed folder every review's worktree lives under.
    let reviewsDirectory: URL
    /// Where the unit records persist, next to the reviews folder.
    private let storageURL: URL
    private let fileManager = FileManager.default
    private let now: () -> Date
    /// True while an unreadable record file that could not be rotated
    /// aside is still in place: writing a new one would destroy it, so
    /// persistence stays withheld. Re-checked on every save, so resolving
    /// the file resumes saving without a relaunch.
    private var persistenceWithheld: Bool

    init(reviewsDirectory: URL = WorkUnitStore.defaultReviewsDirectory,
         git: @escaping GitRunner = { arguments, directory in
             try WorkUnitStore.runGit(arguments, in: directory)
         },
         now: @escaping () -> Date = { Date() }) {
        self.reviewsDirectory = reviewsDirectory
        self.storageURL = reviewsDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("reviews.json")
        self.git = git
        self.now = now
        let records = WorkUnitStore.load(from: storageURL)
        self.units = records.units
        self.loadFailure = records.failure
        self.persistenceWithheld = records.unreadableFileWasLeftInPlace
    }

    nonisolated static var defaultReviewsDirectory: URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("MarkdownViewer", isDirectory: true)
            .appendingPathComponent("Reviews", isDirectory: true)
    }

    // MARK: - Creating work units

    /// Creates a review work unit for a GitHub PR URL. This is the narrow
    /// entry point for the existing review flow; it parses the URL and hands
    /// off to the shared worktree creation path. A `parentID` nests the unit
    /// inside a group.
    @discardableResult
    func createReview(prURLString: String,
                      issueReference: String?,
                      parentID: WorkUnit.ID? = nil) async throws -> WorkUnit {
        guard let origin = WorkOrigin.pullRequest(prURLString) else {
            throw ReviewError.invalidPullRequestURL
        }
        return try await createUnit(for: origin, issueReference: issueReference, parentID: parentID)
    }

    /// Creates a clone work unit for a git repository URL or local path.
    /// A `parentID` nests the unit inside a group.
    @discardableResult
    func createClone(repositoryURLString: String,
                     issueReference: String?,
                     parentID: WorkUnit.ID? = nil) async throws -> WorkUnit {
        guard let origin = WorkOrigin.clone(repositoryURLString) else {
            throw ReviewError.invalidRepositoryURL
        }
        return try await createUnit(for: origin, issueReference: issueReference, parentID: parentID)
    }

    /// Creates an empty group that organizes open files without a repository
    /// or worktree, selects it and persists it with the other groups. Every
    /// group owns a managed workspace folder — the folder new tabs in it
    /// start from — unless `baseFolderPath` overrides it with a folder the
    /// user chose. A `parentID` nests the new group inside another one, and
    /// `issueReference` links its Jira/GitHub issue.
    @discardableResult
    func createGroup(title: String,
                     labelIDs: [UUID] = [],
                     parentID: WorkUnit.ID? = nil,
                     issueReference: String? = nil,
                     baseFolderPath: String? = nil) throws -> WorkUnit {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let issue = issueReference?.trimmingCharacters(in: .whitespacesAndNewlines)
        // The one place "create a folder for this group" lives: a nil base
        // folder means the store makes the group a managed workspace, the
        // way a clone gets its worktree.
        let folderPath: String?
        if let baseFolderPath {
            folderPath = Self.normalizedBaseFolder(baseFolderPath)
        } else {
            let folder = try createGroupFolder(named: trimmed.isEmpty ? "Untitled Group" : trimmed)
            installWorkspaceTemplate(in: folder)
            folderPath = folder.standardizedFileURL.path
        }
        let unit = WorkUnit(title: trimmed.isEmpty ? "Untitled Group" : trimmed,
                            labelIDs: labelIDs,
                            isExpanded: true,
                            createdAt: now(),
                            parentID: parentID,
                            issueReference: (issue?.isEmpty == true) ? nil : issue,
                            baseFolderPath: folderPath)
        units.append(unit)
        selectedWorkUnitID = unit.id
        persist()
        return unit
    }

    /// Points a group's new tabs at a different base folder. A nil or blank
    /// path clears it, returning new tabs to the worktree or home folder.
    func setBaseFolder(_ path: String?, for id: WorkUnit.ID) {
        guard let index = units.firstIndex(where: { $0.id == id }) else { return }
        let normalized = Self.normalizedBaseFolder(path)
        guard units[index].baseFolderPath != normalized else { return }
        units[index].baseFolderPath = normalized
        persist()
    }

    /// Gives a group a managed workspace folder if it has none — no base
    /// folder on disk, as with groups created before workspaces existed —
    /// and returns the folder its new tabs should open in. Git-backed
    /// units keep their worktree (or base folder) untouched; a group whose
    /// base folder still exists keeps it, chosen folder or workspace alike.
    /// Returns nil when the unit is unknown or no usable folder exists.
    @discardableResult
    func ensureWorkspace(for id: WorkUnit.ID) -> URL? {
        guard let index = units.firstIndex(where: { $0.id == id }) else { return nil }
        let unit = units[index]
        guard unit.kind == .group else { return unit.browsingRootURL }
        if let base = unit.baseFolderURL,
           fileManager.fileExists(atPath: base.path) {
            return base
        }
        // A group without a workspace gets one the first time a tab is
        // created in it — no launch-time disk churn for old records.
        guard let folder = try? createGroupFolder(named: unit.title) else { return nil }
        units[index].baseFolderPath = folder.standardizedFileURL.path
        installWorkspaceTemplate(in: folder)
        persist()
        return folder
    }

    /// Creates an empty folder under the reviews folder for a new group and
    /// returns its path, mirroring how a clone or pull request gets a managed
    /// worktree folder. The name is `group-` plus the group title and a short
    /// unique suffix. The folder is app-owned: archiving or deleting the
    /// group removes it.
    func createGroupFolder(named title: String) throws -> URL {
        let directory = reviewsDirectory.appendingPathComponent(
            Self.groupFolderName(for: title), isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// A filesystem-safe, unique workspace name for a new group, e.g.
    /// `group-release-notes-1a2b3c4d`.
    private static func groupFolderName(for title: String) -> String {
        let slug = title.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = slug.isEmpty ? "workspace" : String(slug.prefix(40))
        return "group-\(base)-\(String(UUID().uuidString.prefix(8)).lowercased())"
    }

    /// Writes the starter `.opencode/opencode.jsonc` a new workspace carries,
    /// so a group's MCP servers and agents ride along in archives and a
    /// restoring worker's OpenCode picks them up. Secrets stay out by
    /// convention — the template points at `{env:NAME}` substitution.
    private func installWorkspaceTemplate(in workspace: URL) {
        let configDirectory = workspace.appendingPathComponent(".opencode", isDirectory: true)
        let url = configDirectory.appendingPathComponent("opencode.jsonc")
        guard !fileManager.fileExists(atPath: url.path) else { return }
        let template = """
        {
          // WorkBench group workspace — OpenCode project configuration.
          // Configure this group's MCP servers under mcp.servers; local
          // stdio servers need their runtime binary (node/npx) installed.
          // Reference secrets as {env:NAME} — never write credentials here,
          // because archives of this group carry this file to other machines.
          "$schema": "https://opencode.ai/config.json",
          "mcp": {
            "servers": {}
          }
        }
        """
        try? fileManager.createDirectory(at: configDirectory,
                                         withIntermediateDirectories: true)
        try? template.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Trims a chosen folder path and treats blank input as "no base folder".
    private static func normalizedBaseFolder(_ path: String?) -> String? {
        guard let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }

    /// Renames a group, ignoring blank input so a row never loses its title.
    func rename(_ id: WorkUnit.ID, to title: String) {
        guard let index = units.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, units[index].title != trimmed else { return }
        units[index].title = trimmed
        persist()
    }

    /// Sets or clears the sidebar tint recorded on one group.
    func setColor(_ colorHex: String?, for id: WorkUnit.ID) {
        guard let index = units.firstIndex(where: { $0.id == id }),
              units[index].colorHex != colorHex else { return }
        units[index].colorHex = colorHex
        persist()
    }

    /// Records whether one group's nested contents are expanded in the
    /// sidebar, persisting the display state so it survives relaunch.
    func setExpanded(_ isExpanded: Bool, for id: WorkUnit.ID) {
        guard let index = units.firstIndex(where: { $0.id == id }),
              units[index].isExpanded != isExpanded else { return }
        units[index].isExpanded = isExpanded
        persist()
    }

    /// Replaces the labels attached to a group. Label IDs belong to
    /// `LabelStore`; this store only records which ones the group carries.
    func setLabels(_ labelIDs: [UUID], for id: WorkUnit.ID) {
        guard let index = units.firstIndex(where: { $0.id == id }) else { return }
        let unique = Array(Set(labelIDs))
        guard units[index].labelIDs != unique else { return }
        units[index].labelIDs = unique
        persist()
    }

    /// Adds or removes one label on a group.
    func toggleLabel(_ labelID: UUID, for id: WorkUnit.ID) {
        guard let index = units.firstIndex(where: { $0.id == id }) else { return }
        if let labelIndex = units[index].labelIDs.firstIndex(of: labelID) {
            units[index].labelIDs.remove(at: labelIndex)
        } else {
            units[index].labelIDs.append(labelID)
        }
        persist()
    }

    /// Clones `origin`'s repository into a managed folder, checks out a
    /// worktree (the PR head for reviews, `HEAD` for clones), then records and
    /// selects the unit — nested inside `parentID`'s group when one is given.
    /// Git runs off the main actor so the UI stays responsive while the clone
    /// runs.
    @discardableResult
    func createUnit(for origin: WorkOrigin,
                     issueReference: String?,
                     parentID: WorkUnit.ID? = nil) async throws -> WorkUnit {
        // A unique directory per unit, so the same source can be opened again
        // without colliding with an earlier worktree. Every origin's prefix
        // is a single filesystem-safe component under Reviews (a nested one
        // would leave an empty owner folder behind on delete).
        let unitDirectory = reviewsDirectory
            .appendingPathComponent("\(origin.directoryPrefix)-\(UUID().uuidString.prefix(8))",
                                    isDirectory: true)
        let issue = issueReference?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cloneURL = origin.cloneURL.absoluteString
        let prNumber: Int?
        if case .pullRequest(let pr) = origin { prNumber = pr.number } else { prNumber = nil }
        let runner = git
        let worktree = try await Task.detached(priority: .userInitiated) {
            try WorkUnitStore.createWorktree(cloneURL: cloneURL,
                                             prNumber: prNumber,
                                             in: unitDirectory,
                                             git: runner)
        }.value
        let unit = WorkUnit(sourceURL: origin.sourceURL,
                            kind: origin.kind,
                            issueReference: (issue?.isEmpty == true) ? nil : issue,
                            title: origin.title,
                            worktreePath: worktree.path,
                            isExpanded: true,
                            createdAt: now(),
                            parentID: parentID)
        units.append(unit)
        selectedWorkUnitID = unit.id
        persist()
        return unit
    }

    /// Clones the repository into `unitDirectory` and checks out a `worktree`
    /// folder beside it. PRs fetch their head first; plain clones use the
    /// repository's default `HEAD`. A failed attempt removes the half-created
    /// unit directory so a retry starts fresh.
    nonisolated private static func createWorktree(cloneURL: String,
                                                   prNumber: Int?,
                                                   in unitDirectory: URL,
                                                   git: GitRunner) throws -> URL {
        let repository = unitDirectory.appendingPathComponent("repo", isDirectory: true)
        let worktree = unitDirectory.appendingPathComponent("worktree", isDirectory: true)
        do {
            // Quiet flags keep the pipe small; errors still reach stderr. A
            // PR only needs the fetched head in its worktree, so its clone
            // keeps the original `--no-checkout` behavior.
            var cloneArguments = ["clone", "--quiet"]
            if prNumber != nil { cloneArguments.append("--no-checkout") }
            cloneArguments += [cloneURL, repository.path]
            _ = try git(cloneArguments, nil)
            if let prNumber {
                _ = try git(["fetch", "--quiet", "origin", "pull/\(prNumber)/head"], repository)
                _ = try git(["worktree", "add", worktree.path, "FETCH_HEAD"], repository)
            } else {
                _ = try git(["worktree", "add", worktree.path, "HEAD"], repository)
            }
            return worktree
        } catch let error as ReviewError {
            // A typed git failure already carries its user-facing message.
            try? FileManager.default.removeItem(at: unitDirectory)
            throw error
        } catch {
            try? FileManager.default.removeItem(at: unitDirectory)
            throw ReviewError.worktreeCreationFailed(error.localizedDescription)
        }
    }

    /// Runs git, returning its combined output; a nonzero exit throws with
    /// git's own message so failures can be shown to the user.
    nonisolated static func runGit(_ arguments: [String], in directory: URL?) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw ReviewError.gitFailed(exitStatus: Int(process.terminationStatus), output: output)
        }
        return output
    }

    // MARK: - Selection

    var selectedWorkUnit: WorkUnit? {
        units.first { $0.id == selectedWorkUnitID }
    }

    /// Selects a work unit (or nil, clearing the selection); unknown ids are
    /// ignored, mirroring `DocumentStore.selectDocument(_:)`.
    func select(_ id: WorkUnit.ID?) {
        guard id == nil || units.contains(where: { $0.id == id }) else { return }
        selectedWorkUnitID = id
    }

    /// Clears the work unit selection — called when another kind of tab is
    /// selected, the way selecting a document clears the terminal selection.
    /// `SelectionCoordinator` covers the selection paths that do not go
    /// through the sidebar.
    func deselect() {
        selectedWorkUnitID = nil
    }

    /// The work unit new terminals belong to: the selected one, or when a
    /// terminal is showing, the unit that terminal is nested in — the nested
    /// world the user is working in.
    func activeUnit(forSelectedTerminal terminal: TerminalTab?) -> WorkUnit? {
        selectedWorkUnit ?? terminal.flatMap(unit(of:))
    }

    /// The work unit a terminal belongs to, if it is a nested one.
    func unit(of terminal: TerminalTab) -> WorkUnit? {
        guard let id = terminal.workUnitID else { return nil }
        return unit(id)
    }

    /// The work unit with the given id, if it is still recorded.
    func unit(_ id: WorkUnit.ID) -> WorkUnit? {
        units.first { $0.id == id }
    }

    // MARK: - Tree

    /// The units rendered at the sidebar's top level: those with no parent,
    /// plus those whose parent is gone — the same outliving-its-nest
    /// fallback tabs use.
    var topLevelUnits: [WorkUnit] {
        units.filter { unit in
            guard let parentID = unit.parentID else { return true }
            return !units.contains { $0.id == parentID }
        }
    }

    /// The units nested directly under `id`, in record order.
    func childUnits(of id: WorkUnit.ID) -> [WorkUnit] {
        units.filter { $0.parentID == id }
    }

    /// `id`'s unit followed by every unit nested beneath it, depth first.
    /// Each unit is visited once, so a tampered record with a cycle cannot
    /// loop forever.
    func subtree(of id: WorkUnit.ID) -> [WorkUnit] {
        guard let root = unit(id) else { return [] }
        var result: [WorkUnit] = []
        var visited: Set<WorkUnit.ID> = []
        func visit(_ unit: WorkUnit) {
            guard visited.insert(unit.id).inserted else { return }
            result.append(unit)
            childUnits(of: unit.id).forEach(visit)
        }
        visit(root)
        return result
    }

    /// The tint the nearest colored group at or above `id` carries, if any —
    /// a nest's color covers everything inside it, nested groups included.
    /// The hop count bounds the walk so a tampered record with a cycle
    /// cannot loop forever.
    func nestColorHex(for id: WorkUnit.ID) -> String? {
        var current = unit(id)
        var hops = 0
        while let candidate = current, hops < units.count {
            if let colorHex = candidate.colorHex { return colorHex }
            current = candidate.parentID.flatMap(unit(_:))
            hops += 1
        }
        return nil
    }

    // MARK: - Archiving

    /// The unit's managed folder — a git unit's clone + worktree, or a
    /// group's generated workspace — relative to the reviews folder, when
    /// it has one on disk. What an archive carries for it.
    func managedRelativePath(of unit: WorkUnit) -> String? {
        let directory: URL?
        if unit.hasWorktree {
            directory = unit.worktreeURL.deletingLastPathComponent()
        } else if unit.kind == .group {
            // Only the store's own generated folders ride with the group;
            // a base folder the user chose keeps its place on this machine.
            directory = unit.baseFolderURL
        } else {
            return nil
        }
        guard let directory,
              isManagedUnitDirectory(directory),
              fileManager.fileExists(atPath: directory.path) else { return nil }
        return String(directory.standardizedFileURL.path
            .dropFirst(reviewsDirectory.standardizedFileURL.path.count + 1))
    }

    /// Removes archived units: every managed folder first, then the records.
    /// The records go even when a folder cannot be removed — the archive
    /// already holds it — and the folders left behind are reported.
    func removeArchived(_ ids: Set<WorkUnit.ID>) throws {
        var leftBehind: [String] = []
        for unit in units where ids.contains(unit.id) {
            guard let path = managedRelativePath(of: unit) else { continue }
            let directory = reviewsDirectory.appendingPathComponent(path, isDirectory: true)
            do {
                try fileManager.removeItem(at: directory)
            } catch {
                leftBehind.append(directory.path)
            }
        }
        units.removeAll { ids.contains($0.id) }
        if let selectedWorkUnitID, ids.contains(selectedWorkUnitID) {
            self.selectedWorkUnitID = nil
        }
        persist()
        if !leftBehind.isEmpty {
            throw ArchiveError.foldersLeftBehind(leftBehind)
        }
    }

    /// Throws the reason `archived` cannot be restored, if any: an id that
    /// is already present, a folder already on disk, or a path outside the
    /// managed folder. Checked before unpacking so a conflict costs nothing.
    func checkRestorable(_ archived: [ArchivedUnit]) throws {
        if let clash = archived.first(where: { unit($0.unit.id) != nil }) {
            throw ArchiveError.groupAlreadyPresent(clash.unit.title)
        }
        for path in archived.compactMap(\.payloadPath) {
            let target = reviewsDirectory.appendingPathComponent(path, isDirectory: true)
            guard isManagedUnitDirectory(target) else { throw ArchiveError.unmanagedPath(path) }
            guard !fileManager.fileExists(atPath: target.path) else {
                throw ArchiveError.folderExists(target.path)
            }
        }
    }

    /// Puts archived units back: each unit's folder moves from `payload`
    /// (where the archive was unpacked) to its old place under the reviews
    /// folder, then the records rejoin the tree and the first one is
    /// selected. Nothing moves unless every unit can be restored. A root
    /// whose old parent is gone lands at the top level. A folder that lands
    /// somewhere new has its worktree's stale gitdir links repaired, so the
    /// worktree's git keeps working after the move.
    func restoreArchived(_ archived: [ArchivedUnit], from payload: URL) throws {
        try checkRestorable(archived)
        let moves = try archived.compactMap { entry -> (ArchivedUnit, URL, URL)? in
            guard let path = entry.payloadPath else { return nil }
            let source = payload.appendingPathComponent(path, isDirectory: true)
            guard fileManager.fileExists(atPath: source.path) else {
                throw ArchiveError.payloadIncomplete(path)
            }
            return (entry, source, reviewsDirectory.appendingPathComponent(path, isDirectory: true))
        }
        for (entry, source, target) in moves {
            try fileManager.createDirectory(at: target.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
            try fileManager.moveItem(at: source, to: target)
            // A worktree that lands somewhere new still names the absolute
            // gitdir it had; repair rewrites both sides of the link, and
            // needs the worktree's new path to find it. Group workspaces
            // have no repo/ beside them, so only git-backed units repair.
            // Best-effort: the folder is back either way, and a restore to
            // the same place leaves nothing to repair.
            guard entry.unit.hasWorktree else { continue }
            let worktree = target.appendingPathComponent("worktree", isDirectory: true)
            _ = try? git(["worktree", "repair", worktree.path],
                         target.appendingPathComponent("repo", isDirectory: true))
        }
        let restoredIDs = Set(archived.map(\.unit.id))
        for entry in archived {
            var unit = entry.unit
            if let parentID = unit.parentID,
               !restoredIDs.contains(parentID), self.unit(parentID) == nil {
                unit.parentID = nil
            }
            units.append(unit)
        }
        selectedWorkUnitID = archived.first?.unit.id
        persist()
    }

    /// Deletes the review's record and its whole unit directory — clone and
    /// worktree, or a group's generated workspace — from disk. This is the
    /// only path that removes a worktree. The disk removal happens first and
    /// throws on failure with the record and selection intact, so the failure
    /// stays visible in the review's overview and the delete can be retried;
    /// the unit's terminals are the caller's to close once the removal has
    /// succeeded. Groups nested inside the deleted one move up to its parent,
    /// keeping their contents.
    func delete(_ id: WorkUnit.ID) throws {
        guard let index = units.firstIndex(where: { $0.id == id }) else { return }
        let unit = units[index]
        // Only ever remove directories the store manages, whatever the
        // record happens to contain. A directory that is already gone
        // still lets the record be deleted.
        if unit.hasWorktree {
            let unitDirectory = unit.worktreeURL.deletingLastPathComponent()
            if isManagedUnitDirectory(unitDirectory),
               fileManager.fileExists(atPath: unitDirectory.path) {
                try fileManager.removeItem(at: unitDirectory)
            }
        } else if unit.kind == .group, let workspace = unit.baseFolderURL {
            // A group's generated workspace is app-owned like a worktree;
            // a base folder the user chose does not match the generated
            // shape and stays on disk.
            if isManagedUnitDirectory(workspace),
               fileManager.fileExists(atPath: workspace.path) {
                try fileManager.removeItem(at: workspace)
            }
        }
        units.remove(at: index)
        // Groups nested inside the deleted one move up a level instead of
        // falling out of the tree.
        for childIndex in units.indices where units[childIndex].parentID == id {
            units[childIndex].parentID = unit.parentID
        }
        if selectedWorkUnitID == id { selectedWorkUnitID = nil }
        persist()
    }

    /// Whether `directory` is one this store may remove: a direct child of
    /// the managed reviews folder whose name createReview generated — or,
    /// for units created before the slug was flattened, the generated
    /// folder inside its owner folder. Records can be tampered with, so
    /// the shape on disk, not the record, decides what delete removes.
    func isManagedUnitDirectory(_ directory: URL) -> Bool {
        let reviewsPath = reviewsDirectory.standardizedFileURL.path
        let directoryPath = directory.standardizedFileURL.path
        // Containment with a component boundary, so a sibling sharing the
        // prefix (Reviews-backup) does not match.
        guard directoryPath.hasPrefix(reviewsPath + "/") else { return false }
        let components = directoryPath.dropFirst(reviewsPath.count + 1)
            .split(separator: "/")
        switch components.count {
        case 1:
            return Self.isGeneratedUnitDirectoryName(String(components[0]))
        case 2:
            // The legacy layout: <owner>/<repo>-<number>-<id>, from before
            // the slug's slash was flattened into the name — the slash in
            // "owner/repo" became a path separator, so the inner component
            // carries only the repository name.
            return PullRequest.isValidName(String(components[0]))
                && Self.isLegacyUnitDirectoryName(String(components[1]))
        default:
            return false
        }
    }

    /// Whether `name` matches a generated unit directory: the PR shape
    /// `<slug>-<number>-<uuid prefix>` (e.g. `owner-repo-12-1A2B3C4D`), the
    /// clone shape `clone-<repo>-<uuid prefix>`, or the group workspace shape
    /// `group-<slug>-<uuid prefix>`.
    nonisolated static func isGeneratedUnitDirectoryName(_ name: String) -> Bool {
        let parts = name.split(separator: "-")
        if parts.count >= 3, parts[0] == "group" {
            return isUUIDPrefix(parts[parts.count - 1])
        }
        if parts.count >= 3, parts[0] == "clone" {
            return isUUIDPrefix(parts[parts.count - 1])
        }
        return isUnitTailName(name, minimumParts: 4)
    }

    /// Whether `name` matches the inner component of the pre-flattening
    /// layout, `<repo>-<number>-<uuid prefix>` — e.g. `repo-12-1A2B3C4D`,
    /// with no owner prefix, so one dash fewer than the current shape.
    nonisolated static func isLegacyUnitDirectoryName(_ name: String) -> Bool {
        isUnitTailName(name, minimumParts: 3)
    }

    /// The shared tail of both generated shapes: a positive PR number
    /// followed by an 8-character hex uuid prefix, with at least
    /// `minimumParts` dash-separated components before them.
    private nonisolated static func isUnitTailName(_ name: String, minimumParts: Int) -> Bool {
        let parts = name.split(separator: "-")
        guard parts.count >= minimumParts,
              let number = Int(parts[parts.count - 2]), number > 0 else { return false }
        return isUUIDPrefix(parts[parts.count - 1])
    }

    /// Whether `part` is the 8-character hex prefix appended to generated
    /// unit directory names.
    private nonisolated static func isUUIDPrefix(_ part: Substring) -> Bool {
        part.count == 8 && part.allSatisfy(\.isHexDigit)
    }

    // MARK: - Persistence

    private func persist() {
        // An unreadable record file that could not be rotated aside must
        // not be overwritten — but the user may resolve it while the app
        // runs, so every save re-checks instead of staying withheld for
        // the whole session.
        if persistenceWithheld {
            retryReadingWithheldRecords()
        }
        guard !persistenceWithheld else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try fileManager.createDirectory(at: storageURL.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
            try encoder.encode(units).write(to: storageURL, options: .atomic)
            saveFailure = nil
        } catch {
            // In-memory state remains authoritative, but a user whose
            // reviews silently stop being saved gets no signal — report
            // it the way load failures are reported.
            saveFailure = "Reviews could not be saved: \(error.localizedDescription) They remain open, but will not be restored on relaunch until saving works."
        }
    }

    /// Re-reads the record file that blocked persistence: the user may
    /// have removed or repaired it while the app was running. A file that
    /// is gone, or that can now be read, unblocks persistence — and units
    /// recovered from a repaired file join the in-memory list instead of
    /// being overwritten by it.
    private func retryReadingWithheldRecords() {
        let records = Self.load(from: storageURL)
        persistenceWithheld = records.unreadableFileWasLeftInPlace
        loadFailure = records.failure
        guard !persistenceWithheld else { return }
        let known = Set(units.map(\.id))
        for unit in records.units where !known.contains(unit.id) {
            units.append(unit)
        }
    }

    /// What `load(from:)` read: the units, and when the record file could
    /// not be decoded, the failure to show the user and whether the
    /// unreadable file had to be left in place (so it must not be
    /// overwritten).
    private struct LoadedRecords {
        var units: [WorkUnit] = []
        var failure: String?
        var unreadableFileWasLeftInPlace = false
    }

    private static func load(from url: URL) -> LoadedRecords {
        let fileManager = FileManager.default
        // A missing file is an empty store; an existing file that cannot
        // be read is not — overwriting it would destroy whatever it
        // holds, so it goes through the same rotate-aside path as an
        // undecodable one.
        guard fileManager.fileExists(atPath: url.path) else { return LoadedRecords() }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return Self.setAsideUnreadableRecords(at: url, fileManager: fileManager)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            var records = LoadedRecords()
            records.units = try decoder.decode([WorkUnit].self, from: data)
            return records
        } catch {
            return Self.setAsideUnreadableRecords(at: url, fileManager: fileManager)
        }
    }

    /// Rotates an unreadable record file aside so it is not overwritten,
    /// telling the user what was kept; when even that fails, marks the
    /// records as one persistence must not touch.
    private static func setAsideUnreadableRecords(at url: URL,
                                                  fileManager: FileManager) -> LoadedRecords {
        // A record file that cannot be read must not be silently
        // discarded: starting from an empty store would let the next
        // persist() overwrite it, permanently destroying every review
        // record while the worktrees live on. Rotate it aside so the
        // records stay recoverable, and say so — an empty sidebar with
        // no explanation reads as if the reviews never existed.
        let rotated = url.deletingLastPathComponent()
            .appendingPathComponent("reviews-unreadable-\(Int(Date().timeIntervalSince1970)).json")
        var records = LoadedRecords()
        do {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
            try fileManager.moveItem(at: url, to: rotated)
            records.failure = "Saved reviews could not be read. The unreadable record file was kept as \(rotated.lastPathComponent) beside reviews.json so it can be recovered."
        } catch {
            records.unreadableFileWasLeftInPlace = true
            records.failure = "Saved reviews could not be read, and the unreadable record file could not be set aside. It was left untouched so it can be recovered; reviews will not be saved until it is resolved."
        }
        return records
    }
}
