import Foundation

/// One group inside an archive: its record and, for a git-backed group, where
/// its folder (clone + worktree) sat under the reviews folder — the same
/// relative path it has inside the archive's payload.
struct ArchivedUnit: Codable, Equatable {
    var unit: WorkUnit
    var payloadPath: String?
}

/// The manifest of one archived group: everything needed to list it, show
/// its contents and put it back. It is written both beside the compressed
/// payload (so the browser never unpacks anything) and inside it (so the
/// payload alone is self-describing).
struct GroupArchive: Identifiable, Codable {
    let id: UUID
    var title: String
    var archivedAt: Date
    /// The archived group first, then every group nested beneath it.
    var units: [ArchivedUnit]
    /// The tabs that were nested in those groups.
    var tabs: SavedView
    /// The Discuss transcripts of the groups and of their documents, keyed
    /// like `ChatScope.id` (`workunit:<id>` or the document's path).
    var conversations: [String: SavedChatConversation]
    /// Copies of documents that live outside the archived worktrees:
    /// original path → file name under `files/` in the payload.
    var bundledFiles: [String: String]
    /// The compressed payload's size in bytes.
    var payloadBytes: Int64

    /// How many tabs of every kind the archive holds.
    var tabCount: Int { tabs.artifactCount }

    /// Each archived group with how deep it sits under the archived root, in
    /// tree order (`units` is stored depth first).
    var outline: [(unit: WorkUnit, depth: Int)] {
        var depths: [WorkUnit.ID: Int] = [:]
        return units.map { entry in
            let depth = entry.unit.parentID.flatMap { depths[$0] }.map { $0 + 1 } ?? 0
            depths[entry.unit.id] = depth
            return (entry.unit, depth)
        }
    }
}

/// Why archiving or restoring failed, each with the plain-language reason
/// the UI shows.
enum ArchiveError: LocalizedError, Equatable {
    case busy
    case groupNotFound
    case archiveNotFound
    case unsavedDocuments([String])
    case tarFailed(String)
    case groupAlreadyPresent(String)
    case folderExists(String)
    case unmanagedPath(String)
    case payloadIncomplete(String)
    case foldersLeftBehind([String])

    var errorDescription: String? {
        switch self {
        case .busy:
            "Another archive is being created or restored. Try again when it finishes."
        case .groupNotFound:
            "That group no longer exists."
        case .archiveNotFound:
            "That archive no longer exists."
        case .unsavedDocuments(let names):
            "Save or revert the unsaved changes in \(names.joined(separator: ", ")) before archiving the group."
        case .tarFailed(let output):
            "The archive could not be written or read. \(output)"
        case .groupAlreadyPresent(let title):
            "“\(title)” is already in the sidebar, so the archive was not restored."
        case .folderExists(let path):
            "A folder already exists at \(path), so the archive was not restored. Move it away and try again."
        case .unmanagedPath(let path):
            "The archive points outside the managed reviews folder (\(path)), so it was not restored."
        case .payloadIncomplete(let path):
            "The archive is missing the folder \(path), so it was not restored."
        case .foldersLeftBehind(let paths):
            "The group was archived, but these folders could not be removed: \(paths.joined(separator: ", "))."
        }
    }
}

/// Owns group archives: compressing a group and everything nested in it into
/// one `.tar.gz`, listing the archives, and restoring or deleting them. Each
/// archive is a payload (`<id>.tar.gz`: manifest, worktree folders, bundled
/// file copies) beside a `<id>.json` manifest the list reads.
@MainActor
final class ArchiveStore: ObservableObject {

    static let shared = ArchiveStore()

    /// Runs `/usr/bin/tar` with the given arguments. Injectable so tests can
    /// observe or fail it.
    typealias TarRunner = @Sendable ([String]) throws -> Void

    /// Archives, newest first.
    @Published private(set) var archives: [GroupArchive] = []
    /// What is being archived or restored right now; nil when idle. Only one
    /// operation runs at a time.
    @Published private(set) var activity: String?
    /// The last failure to show the user, until dismissed.
    @Published private(set) var failure: String?

    let directory: URL
    private let tar: TarRunner
    private let now: () -> Date
    private let fileManager = FileManager.default

    init(directory: URL = ArchiveStore.defaultDirectory,
         tar: @escaping TarRunner = { try ArchiveStore.runTar($0) },
         now: @escaping () -> Date = { Date() }) {
        self.directory = directory
        self.tar = tar
        self.now = now
        load()
    }

    nonisolated static var defaultDirectory: URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("MarkdownViewer", isDirectory: true)
            .appendingPathComponent("Archives", isDirectory: true)
    }

    /// The compressed payload of an archive.
    func payloadURL(_ id: GroupArchive.ID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).tar.gz")
    }

    private func manifestURL(_ id: GroupArchive.ID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: - Archiving

    /// Archives the group and everything nested in it: the groups' records,
    /// their worktree folders, their tabs, the Discuss transcripts of the
    /// groups and their documents, and
    /// copies of their documents that live outside those worktrees. The
    /// tabs close before compression so no shell writes into a worktree
    /// mid-archive; if compression fails they reopen and nothing else
    /// changes. Only once the archive is on disk do the groups, their
    /// transcripts and their folders go away.
    @discardableResult
    func archive(_ id: WorkUnit.ID,
                 workUnits: WorkUnitStore,
                 documents: DocumentStore,
                 chats: ChatStore) async throws -> GroupArchive {
        guard activity == nil else { throw ArchiveError.busy }
        let subtree = workUnits.subtree(of: id)
        guard let root = subtree.first else { throw ArchiveError.groupNotFound }
        let ids = Set(subtree.map(\.id))
        let dirty = documents.dirtyDocuments(inWorkUnits: ids)
        guard dirty.isEmpty else { throw ArchiveError.unsavedDocuments(dirty.map(\.fileName)) }

        activity = "Archiving “\(root.title)”…"
        defer { activity = nil }

        let tabs = documents.tabsSnapshot(inWorkUnits: ids, named: root.title)
        // Every discussion in the subtree: each group's thread and each
        // nested document's, which is keyed by its path.
        let chatKeys = ids.map { ChatScope.workUnitKeyPrefix + $0.uuidString } + tabs.paths
        var archive = GroupArchive(
            id: UUID(),
            title: root.title,
            archivedAt: now(),
            units: subtree.map { ArchivedUnit(unit: $0, payloadPath: workUnits.managedRelativePath(of: $0)) },
            tabs: tabs,
            conversations: chats.savedConversations(forKeys: chatKeys),
            bundledFiles: [:],
            payloadBytes: 0)

        let staging = directory.appendingPathComponent(".staging-\(archive.id.uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }
        let files = staging.appendingPathComponent("files", isDirectory: true)
        try fileManager.createDirectory(at: files, withIntermediateDirectories: true)

        let payloadPaths = archive.units.compactMap(\.payloadPath)
        let worktreeRoots = payloadPaths.map {
            workUnits.reviewsDirectory.appendingPathComponent($0).standardizedFileURL.path + "/"
        }
        for (index, path) in archive.tabs.paths.enumerated()
        where !worktreeRoots.contains(where: { path.hasPrefix($0) }) {
            let entry = "\(index)-\(URL(fileURLWithPath: path).lastPathComponent)"
            // A file that is already gone has nothing to bundle.
            guard (try? fileManager.copyItem(at: URL(fileURLWithPath: path),
                                             to: files.appendingPathComponent(entry))) != nil else { continue }
            archive.bundledFiles[path] = entry
        }
        try write(archive, to: staging.appendingPathComponent("manifest.json"))

        documents.closeTabs(inWorkUnits: ids)
        var arguments = ["-czf", partialURL(archive.id).path, "-C", staging.path, "manifest.json", "files"]
        if !payloadPaths.isEmpty {
            arguments += ["-C", workUnits.reviewsDirectory.path] + payloadPaths
        }
        do {
            try await runInBackground(arguments)
            try fileManager.moveItem(at: partialURL(archive.id), to: payloadURL(archive.id))
            archive.payloadBytes = payloadSize(archive.id)
            try write(archive, to: manifestURL(archive.id))
        } catch {
            try? fileManager.removeItem(at: partialURL(archive.id))
            try? fileManager.removeItem(at: payloadURL(archive.id))
            documents.restoreTabs(archive.tabs)
            throw error
        }

        archives.insert(archive, at: 0)
        chats.removeConversations(forKeys: chatKeys)
        try workUnits.removeArchived(ids)
        return archive
    }

    // MARK: - Restoring

    /// Puts an archive back: its folders return to where they were, its
    /// groups rejoin the sidebar (at the top level when the old parent is
    /// gone), bundled files are written back only where the original is
    /// missing, and its transcripts and tabs reopen. Conflicts are checked
    /// before and after unpacking, and the archive is deleted only once
    /// everything is back.
    func restore(_ id: GroupArchive.ID,
                 workUnits: WorkUnitStore,
                 documents: DocumentStore,
                 chats: ChatStore) async throws {
        guard activity == nil else { throw ArchiveError.busy }
        guard let archive = archives.first(where: { $0.id == id }) else { throw ArchiveError.archiveNotFound }
        try workUnits.checkRestorable(archive.units)

        activity = "Restoring “\(archive.title)”…"
        defer { activity = nil }

        let staging = directory.appendingPathComponent(".restore-\(id.uuidString)", isDirectory: true)
        try? fileManager.removeItem(at: staging)
        defer { try? fileManager.removeItem(at: staging) }
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        try await runInBackground(["-xzf", payloadURL(id).path, "-C", staging.path])

        try workUnits.restoreArchived(archive.units, from: staging)
        let files = staging.appendingPathComponent("files", isDirectory: true)
        for (path, entry) in archive.bundledFiles where !fileManager.fileExists(atPath: path) {
            let target = URL(fileURLWithPath: path)
            try? fileManager.createDirectory(at: target.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
            try? fileManager.copyItem(at: files.appendingPathComponent(entry), to: target)
        }
        chats.importConversations(archive.conversations)
        documents.restoreTabs(archive.tabs)
        // Everything is back; an archive file that will not delete only
        // reappears in the list on the next launch.
        try? delete(id)
        archives.removeAll { $0.id == id }
    }

    // MARK: - Deleting

    /// Deletes an archive's payload and manifest for good.
    func delete(_ id: GroupArchive.ID) throws {
        for url in [payloadURL(id), manifestURL(id)] where fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
        archives.removeAll { $0.id == id }
    }

    // MARK: - Failures

    func recordFailure(_ error: Error) {
        failure = error.localizedDescription
    }

    func dismissFailure() { failure = nil }

    // MARK: - Disk

    private func partialURL(_ id: GroupArchive.ID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).tar.gz.partial")
    }

    private func payloadSize(_ id: GroupArchive.ID) -> Int64 {
        let attributes = try? fileManager.attributesOfItem(atPath: payloadURL(id).path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Runs tar off the main actor; large worktrees take a while.
    private func runInBackground(_ arguments: [String]) async throws {
        let runner = tar
        try await Task.detached(priority: .userInitiated) { try runner(arguments) }.value
    }

    private func write(_ archive: GroupArchive, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(archive).write(to: url, options: .atomic)
    }

    /// Lists the archives whose manifest and payload are both present, and
    /// sweeps staging folders an interrupted run left behind.
    private func load() {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for name in names where name.hasPrefix(".staging-") || name.hasPrefix(".restore-") || name.hasSuffix(".partial") {
            try? fileManager.removeItem(at: directory.appendingPathComponent(name))
        }
        archives = names
            .filter { $0.hasSuffix(".json") }
            .compactMap { name in
                guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                      let archive = try? decoder.decode(GroupArchive.self, from: data),
                      fileManager.fileExists(atPath: payloadURL(archive.id).path) else { return nil }
                return archive
            }
            .sorted { $0.archivedAt > $1.archivedAt }
    }

    /// Runs `/usr/bin/tar`, throwing its own message on a nonzero exit.
    nonisolated static func runTar(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ArchiveError.tarFailed(String(data: data, encoding: .utf8) ?? "")
        }
    }
}
