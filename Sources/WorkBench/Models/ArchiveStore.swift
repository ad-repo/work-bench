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
    /// The committed container image inside the payload, when it carries one
    /// — `podman save`'s output for the archived root unit's container.
    /// Optional so archives made before containers existed decode unchanged;
    /// nil also covers a group with no container, or a best-effort skip when
    /// podman was unavailable.
    var imageFile: String? = nil
    /// The OpenCode sessions that ran in the subtree's worktrees, exported
    /// into them as handoff files. Optional so archives made before that
    /// existed still decode; nil also covers a subtree with no sessions.
    var openCodeSessions: [ArchivedOpenCodeSession]? = nil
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

// MARK: - Relocation

extension GroupArchive {

    /// Returns this archive with its absolute paths re-based onto the
    /// machine it is being restored on, for when the reviews folder lives
    /// somewhere else than where the groups were archived — another machine,
    /// or a moved home folder. Every archived unit records both where its
    /// worktree sat and that folder's path relative to the reviews folder,
    /// which pins down the reviews folder it was archived under. Paths under
    /// that folder — and under the archived user's home folder, for documents
    /// and base folders kept outside the reviews tree — move onto the
    /// matching folders of this machine. Ids keep their meaning, and an
    /// archive whose paths already match is returned as-is.
    func relocated(toReviewsFolder reviewsDirectory: URL) -> GroupArchive {
        guard let oldRoot = Self.archivedReviewsFolder(of: units) else { return self }
        let newRoot = reviewsDirectory.standardizedFileURL.path
        guard oldRoot != newRoot else { return self }
        let oldHome = Self.homeFolder(of: oldRoot)
        let newHome = FileManager.default
            .homeDirectoryForCurrentUser.standardizedFileURL.path

        func moved(_ path: String) -> String {
            if path.hasPrefix(oldRoot + "/") {
                return newRoot + String(path.dropFirst(oldRoot.count))
            }
            if let oldHome, path.hasPrefix(oldHome + "/") {
                return newHome + String(path.dropFirst(oldHome.count))
            }
            return path
        }

        var copy = self
        copy.units = units.map { entry -> ArchivedUnit in
            guard let payloadPath = entry.payloadPath else {
                // A unit with no payload — a nested group whose user-chosen
                // folder stayed on the archived machine — still re-bases its
                // folder path, so the record points where that folder's
                // equivalent lives here.
                var plain = entry.unit
                plain.baseFolderPath = plain.baseFolderPath.map(moved)
                return ArchivedUnit(unit: plain, payloadPath: nil)
            }
            let unit = entry.unit
            if unit.hasWorktree {
                let worktree = URL(fileURLWithPath: newRoot)
                    .appendingPathComponent(payloadPath, isDirectory: true)
                    .appendingPathComponent("worktree", isDirectory: true)
                    .standardizedFileURL.path
                return ArchivedUnit(unit: WorkUnit(id: unit.id,
                                                   sourceURL: unit.sourceURL,
                                                   kind: unit.kind,
                                                   issueReference: unit.issueReference,
                                                   title: unit.title,
                                                   worktreePath: worktree,
                                                   labelIDs: unit.labelIDs,
                                                   colorHex: unit.colorHex,
                                                   isExpanded: unit.isExpanded,
                                                   createdAt: unit.createdAt,
                                                   parentID: unit.parentID,
                                                   baseFolderPath: unit.baseFolderPath.map(moved),
                                                   container: unit.container),
                                    payloadPath: payloadPath)
            }
            // A group's workspace is its base folder, pinned to the old
            // reviews root by the payload path, so it re-bases the same way.
            var group = unit
            group.baseFolderPath = unit.baseFolderPath.map(moved)
            return ArchivedUnit(unit: group, payloadPath: payloadPath)
        }
        var view = tabs
        view.paths = view.paths.map(moved)
        view.selectedPath = view.selectedPath.map(moved)
        view.terminals = view.terminals?.map { terminal in
            var terminal = terminal
            terminal.directory = moved(terminal.directory)
            return terminal
        }
        view.fileBrowsers = view.fileBrowsers?.map { browser in
            var browser = browser
            browser.root = moved(browser.root)
            browser.currentDirectory = browser.currentDirectory.map(moved)
            return browser
        }
        if var selection = view.selection {
            selection.documentPath = selection.documentPath.map(moved)
            view.selection = selection
        }
        copy.tabs = view
        copy.conversations = conversations.reduce(
            into: [String: SavedChatConversation]()) { result, pair in
            result[moved(pair.key)] = pair.value
        }
        copy.bundledFiles = bundledFiles.reduce(
            into: [String: String]()) { result, pair in
            result[moved(pair.key)] = pair.value
        }
        return copy
    }

    /// The reviews folder the archive's units were archived under, as pinned
    /// down by a unit's absolute folder and its stored relative path: a git
    /// unit's `worktreePath` is `<reviews>/<payloadPath>/worktree`, and a
    /// group's workspace `baseFolderPath` is `<reviews>/<payloadPath>`.
    private static func archivedReviewsFolder(of units: [ArchivedUnit]) -> String? {
        for entry in units {
            guard let payloadPath = entry.payloadPath else { continue }
            let absolutePath: String?
            if entry.unit.hasWorktree {
                absolutePath = URL(fileURLWithPath: entry.unit.worktreePath)
                    .deletingLastPathComponent().standardizedFileURL.path
            } else if let baseFolderPath = entry.unit.baseFolderPath {
                absolutePath = URL(fileURLWithPath: baseFolderPath).standardizedFileURL.path
            } else {
                continue
            }
            guard let unitFolder = absolutePath, unitFolder.hasSuffix("/" + payloadPath) else { continue }
            return String(unitFolder.dropLast(payloadPath.count + 1))
        }
        return nil
    }

    /// The home folder of a reviews folder that lives under
    /// `/Users/<name>` or `/home/<name>`, so documents kept outside the
    /// reviews tree follow the same user onto another machine. Any other
    /// layout has no home to re-base onto, so its outside paths keep their
    /// location verbatim.
    private static func homeFolder(of reviewsPath: String) -> String? {
        let components = reviewsPath.split(separator: "/")
        guard components.count >= 3,
              components[0].lowercased() == "users" || components[0].lowercased() == "home"
        else { return nil }
        return "/" + components[0...1].joined(separator: "/")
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
    /// A best-effort note about the last archive or restore — an image that
    /// was skipped or could not be loaded, while everything else succeeded.
    /// Distinct from `failure`, which means the operation itself failed.
    @Published private(set) var note: String?

    let directory: URL
    private let tar: TarRunner
    private let now: () -> Date
    private let openCodeDataDirectories: [URL]
    private let fileManager = FileManager.default

    init(directory: URL = ArchiveStore.defaultDirectory,
         tar: @escaping TarRunner = { try ArchiveStore.runTar($0) },
         now: @escaping () -> Date = { Date() },
         openCodeDataDirectories: [URL] = OpenCodeHandoff.defaultDataDirectories) {
        self.directory = directory
        self.tar = tar
        self.now = now
        self.openCodeDataDirectories = openCodeDataDirectories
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
    /// groups and their documents, copies of their documents that live
    /// outside those worktrees, and the OpenCode sessions that ran in them
    /// (exported into the worktrees as handoff files before compression,
    /// and left there when compression fails — they are as true then).
    /// The tabs close before compression so no shell writes into a worktree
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
        let archivedUnits = subtree.map { ArchivedUnit(unit: $0, payloadPath: workUnits.managedRelativePath(of: $0)) }
        var archive = GroupArchive(
            id: UUID(),
            title: root.title,
            archivedAt: now(),
            units: archivedUnits,
            tabs: tabs,
            conversations: chats.savedConversations(forKeys: chatKeys),
            bundledFiles: [:],
            payloadBytes: 0)

        // OpenCode sessions that ran in the subtree's worktrees ride along
        // as handoff files written into the worktrees themselves, before
        // compression, so the tarball carries them to whatever machine
        // restores it. Written best-effort: no database means nothing added.
        let handoff = OpenCodeHandoff(dataDirectories: openCodeDataDirectories)
        let sessions = await Task.detached(priority: .userInitiated) {
            handoff.export(for: archivedUnits)
        }.value
        archive.openCodeSessions = sessions.isEmpty ? nil : sessions

        let staging = directory.appendingPathComponent(".staging-\(archive.id.uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }
        let files = staging.appendingPathComponent("files", isDirectory: true)
        try fileManager.createDirectory(at: files, withIntermediateDirectories: true)

        // Every payload root — a git unit's folder or a group's workspace —
        // so documents inside them ride in the payload folder and are not
        // also copied into files/.
        let payloadPaths = archive.units.compactMap(\.payloadPath)
        let payloadRoots = payloadPaths.map {
            workUnits.reviewsDirectory.appendingPathComponent($0).standardizedFileURL.path + "/"
        }
        for (index, path) in archive.tabs.paths.enumerated()
        where !payloadRoots.contains(where: { path.hasPrefix($0) }) {
            let entry = "\(index)-\(URL(fileURLWithPath: path).lastPathComponent)"
            // A file that is already gone has nothing to bundle.
            guard (try? fileManager.copyItem(at: URL(fileURLWithPath: path),
                                             to: files.appendingPathComponent(entry))) != nil else { continue }
            archive.bundledFiles[path] = entry
        }
        try write(archive, to: staging.appendingPathComponent("manifest.json"))

        // The root unit's container image rides along best-effort: a
        // missing podman or a container that never existed skips the image
        // without blocking the archive — the workspace, records and
        // transcripts are what matter, and the note says what was skipped.
        var imageNote: String?
        if let root = subtree.first, root.container != nil {
            do {
                try workUnits.exportContainerImage(
                    for: root, to: staging.appendingPathComponent("image.tar"))
                archive.imageFile = "image.tar"
            } catch {
                imageNote = "The container image was not included in this archive: "
                    + error.localizedDescription
                    + " The workspace, records and transcripts are all included; the group's container will be created fresh from its base image when restored."
                // The carried spec must not promise an image this archive
                // does not include: a recipient without the handoff tag
                // could not create the container. Point the archived spec
                // back at the base image it records, when it knows one.
                if let rootIndex = archive.units.firstIndex(where: { $0.unit.id == root.id }),
                   let baseImage = root.container?.baseImage {
                    archive.units[rootIndex].unit.container?.image = baseImage
                }
            }
        }

        documents.closeTabs(inWorkUnits: ids)
        // The subtree's containers stop before tar reads their workspaces —
        // closing the tabs ends only the exec clients, and a process
        // started inside a container can keep writing to the mounted
        // workspace mid-archive. If the archive fails they start again, so
        // the group keeps working; a successful one removes them with the
        // units.
        let containerUnits = subtree.filter { $0.container != nil }
        containerUnits.forEach { workUnits.stopContainer(for: $0) }
        var arguments = ["-czf", partialURL(archive.id).path, "-C", staging.path,
                         "manifest.json", "files"]
        if archive.imageFile != nil {
            arguments.append("image.tar")
        }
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
            containerUnits.forEach { workUnits.startContainer(for: $0) }
            documents.restoreTabs(archive.tabs)
            throw error
        }

        archives.insert(archive, at: 0)
        note = imageNote
        chats.removeConversations(forKeys: chatKeys)
        try workUnits.removeArchived(ids)
        return archive
    }

    // MARK: - Restoring

    /// Puts an archive back: its folders return to where they were, its
    /// groups rejoin the sidebar (at the top level when the old parent is
    /// gone), bundled files are written back only where the original is
    /// missing, and its transcripts and tabs reopen. An archive made where
    /// the reviews folder lived elsewhere re-bases its paths onto this
    /// machine's folders first. Conflicts are checked before and after
    /// unpacking, and the archive is deleted only once everything is back.
    func restore(_ id: GroupArchive.ID,
                 workUnits: WorkUnitStore,
                 documents: DocumentStore,
                 chats: ChatStore) async throws {
        guard activity == nil else { throw ArchiveError.busy }
        guard let original = archives.first(where: { $0.id == id }) else { throw ArchiveError.archiveNotFound }
        var archive = original.relocated(toReviewsFolder: workUnits.reviewsDirectory)
        try workUnits.checkRestorable(archive.units)

        activity = "Restoring “\(archive.title)”…"
        defer { activity = nil }

        let staging = directory.appendingPathComponent(".restore-\(id.uuidString)", isDirectory: true)
        try? fileManager.removeItem(at: staging)
        defer { try? fileManager.removeItem(at: staging) }
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        try await runInBackground(["-xzf", payloadURL(id).path, "-C", staging.path])

        // The carried container image, best-effort: loading it re-points the
        // restored unit at the committed image so its installed packages
        // survive; a load that fails (no podman here, say) still restores
        // everything else, and the container is created fresh from the base
        // image on the next terminal open — the note says which happened.
        var imageNote: String?
        if let imageFile = archive.imageFile {
            let image = staging.appendingPathComponent(imageFile)
            if fileManager.fileExists(atPath: image.path) {
                do {
                    try workUnits.importContainerImage(from: image)
                    if let index = archive.units.firstIndex(where: { $0.unit.container != nil }),
                       var spec = archive.units[index].unit.container {
                        let tag = WorkUnitStore.handoffImageTag(for: archive.units[index].unit.id)
                        // Remember the base image before the handoff tag
                        // takes over, so a later archive that cannot carry
                        // its image falls back to it instead of promising a
                        // tag this machine does not have.
                        if spec.baseImage == nil {
                            spec.baseImage = spec.image
                        }
                        spec.image = tag
                        archive.units[index].unit.container = spec
                    }
                } catch {
                    imageNote = "The container image in this archive could not be loaded ("
                        + error.localizedDescription
                        + "), so the group's container will be created fresh from its base image when a terminal opens. Its files and transcripts are all restored."
                }
            }
        }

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
        note = imageNote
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

    func dismissNote() { note = nil }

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
