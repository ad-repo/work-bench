import Foundation

/// A pull request URL and the pieces needed to check it out, parsed from the
/// GitHub URL the user pastes into the review wizard.
struct PullRequest: Equatable {
    /// The `owner/repo` slug of the repository the PR lives in.
    let repository: String
    /// The pull request number.
    let number: Int

    /// Parses a GitHub pull request URL such as
    /// `https://github.com/owner/repo/pull/123`, returning nil for anything
    /// else. The scheme is optional, `www.` is tolerated, and trailing path
    /// segments after the number (e.g. `/files`) are accepted.
    static func parse(url string: String) -> PullRequest? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
            ? trimmed
            : "https://" + trimmed
        guard let url = URL(string: candidate),
              let host = url.host?.lowercased(),
              host == "github.com" || host == "www.github.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        // owner / repo / pull / number — the PR's own URL, not its files tab.
        guard parts.count >= 4,
              parts[2].lowercased() == "pull" || parts[2].lowercased() == "pulls",
              let number = Int(parts[3]), number > 0 else { return nil }
        let repository = parts[1].lowercased().hasSuffix(".git")
            ? String(parts[1].dropLast(4))
            : parts[1]
        // Path components arrive percent-decoded, so a pasted slug can
        // contain characters GitHub never allows (spaces, encoded slashes,
        // "..") — and everything later built from the slug (the PR URL,
        // the clone URL, the unit's directory name) assumes it cannot.
        // Reject anything outside GitHub's own name alphabet.
        guard Self.isValidName(parts[0]), Self.isValidName(repository) else { return nil }
        return PullRequest(repository: "\(parts[0])/\(repository)", number: number)
    }

    /// The characters GitHub allows in owner and repository names.
    private static let nameCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

    /// Whether `name` is a possible GitHub owner or repository name. This
    /// is also the guarantee that keeps the URLs and directory names built
    /// from a parsed slug well-formed.
    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && name.unicodeScalars.allSatisfy { nameCharacters.contains($0) }
    }

    /// The canonical `https` URL of the PR, for opening in the browser.
    var url: URL {
        // `parse(url:)` rejects names outside GitHub's alphabet, so the
        // interpolated slug is always URL-safe and this cannot be nil.
        URL(string: "https://github.com/\(repository)/pull/\(number)")!
    }

    /// The URL the repository is cloned from.
    var cloneURL: URL {
        // Same guarantee as `url`: the slug is name-alphabet only.
        URL(string: "https://github.com/\(repository).git")!
    }

    /// The work unit's sidebar label, e.g. "owner/repo #123".
    var title: String {
        "\(repository) #\(number)"
    }
}

/// How a unit's terminals run inside a Podman container: the base image,
/// the shell inside it, and the container's own restrictions. Every field
/// but the image is optional with a default, so records saved with fewer
/// fields decode unchanged. The restrictions are independent toggles that
/// govern container processes only — the app's browser, file panes and chat
/// keep working on the host exactly as before.
struct ContainerSpec: Codable, Equatable {
    /// The OCI image the container runs, e.g. "docker.io/library/ubuntu:24.04".
    var image: String
    /// The image the container was configured with before a restore pointed
    /// the spec at the handoff image a carried archive loaded, so a later
    /// archive that cannot carry its image falls back to this instead of
    /// promising a tag the recipient does not have. Nil until a restore
    /// loads a carried image; missing in older records.
    var baseImage: String? = nil
    /// The shell executed inside the container. Nil means `/bin/bash`.
    var shell: String?
    /// Whether container processes may reach the network. Nil means they may.
    var networkAccess: Bool?
    /// What container processes may do to the mounted workspace — "rw", "ro"
    /// or "none". Nil means "rw", the mode where the app's host-side panes
    /// and the container see the same bytes.
    var hostFileAccess: String?

    /// The shell `podman exec` runs inside the container.
    var resolvedShell: String { shell ?? "/bin/bash" }

    /// Whether the container gets network access.
    var allowsNetwork: Bool { networkAccess ?? true }

    /// The mount mode, coerced to a podman-accepted value.
    var mountMode: String {
        ["rw", "ro", "none"].contains(hostFileAccess ?? "") ? hostFileAccess! : "rw"
    }
}

/// One nested group: either a git-backed review with a worktree, or an empty
/// grouping that only organizes open files. Both kinds own their sidebar
/// children and can carry labels.
struct WorkUnit: Identifiable, Codable, Equatable {
    /// A stable placeholder for groups with no repository; UI and search use
    /// `kind` instead of showing this value.
    static let emptySourceURL = URL(string: "empty-group:")!

    let id: UUID
    /// The pull request or repository the unit was created from. Empty groups
    /// store `Self.emptySourceURL`; older records use the `prURL` key.
    let sourceURL: URL
    /// Whether this is a pull request, a clone or an empty group.
    let kind: WorkKind
    /// The optional Jira key or GitHub issue the reviewer linked, verbatim.
    var issueReference: String?
    /// The label shown in the sidebar, e.g. "owner/repo #123".
    var title: String
    /// Where the unit's git worktree lives. Empty groups store an empty path.
    let worktreePath: String
    /// Label IDs attached to this group, independent of the labels on its
    /// files. Missing in records saved before group labels existed.
    var labelIDs: [UUID]
    /// The group this group is nested under, if any; groups without one
    /// render at the sidebar's top level. Missing in records saved before
    /// nested groups existed.
    var parentID: WorkUnit.ID?
    /// The folder tabs opened with this group start from — terminals, file
    /// browsers, new Markdown files and the Open panel. Nil means the
    /// worktree (for git-backed units) or the home folder. Missing in records
    /// saved before base folders existed.
    var baseFolderPath: String?
    /// Whether the store generated the group's base folder itself (true) or
    /// the user pointed the group at one (false) — what deleting and
    /// archiving go by, so one group can never remove another unit's
    /// workspace merely by having been pointed at it. Missing in records
    /// saved before ownership was tracked, which fall back to the folder's
    /// generated-name shape (see `ownsWorkspaceFolder`).
    var ownsBaseFolder: Bool?
    /// An optional sidebar tint the user picked for this group.
    var colorHex: String?
    /// Whether the group's nested contents are expanded in the sidebar. Saved
    /// with the record so every group reopens the way the user left it;
    /// missing in records saved before this state existed, which start
    /// collapsed.
    var isExpanded: Bool
    /// How the unit's terminals run inside a Podman container, or nil to run
    /// local shells on the host. Missing in records saved before containers
    /// existed, which stay local.
    var container: ContainerSpec?
    /// When the group was created.
    let createdAt: Date

    init(id: UUID = UUID(),
         sourceURL: URL = emptySourceURL,
         kind: WorkKind = .pullRequest,
         issueReference: String? = nil,
         title: String,
         worktreePath: String = "",
         labelIDs: [UUID] = [],
         colorHex: String? = nil,
         isExpanded: Bool = false,
         createdAt: Date = Date(),
         parentID: WorkUnit.ID? = nil,
         baseFolderPath: String? = nil,
         ownsBaseFolder: Bool? = nil,
         container: ContainerSpec? = nil) {
        self.id = id
        self.sourceURL = sourceURL
        self.kind = kind
        self.issueReference = issueReference
        self.title = title
        self.worktreePath = worktreePath
        self.labelIDs = labelIDs
        self.colorHex = colorHex
        self.isExpanded = isExpanded
        self.createdAt = createdAt
        self.parentID = parentID
        self.baseFolderPath = baseFolderPath
        self.ownsBaseFolder = ownsBaseFolder
        self.container = container
    }

    /// Creates an empty grouping with no repository, worktree or panes.
    init(id: UUID = UUID(),
         title: String,
         labelIDs: [UUID] = [],
         colorHex: String? = nil,
         isExpanded: Bool = false,
         createdAt: Date = Date(),
         parentID: WorkUnit.ID? = nil,
         issueReference: String? = nil,
         baseFolderPath: String? = nil,
         ownsBaseFolder: Bool? = nil,
         container: ContainerSpec? = nil) {
        self.init(id: id,
                  sourceURL: Self.emptySourceURL,
                  kind: .group,
                  issueReference: issueReference,
                  title: title,
                  worktreePath: "",
                  labelIDs: labelIDs,
                  colorHex: colorHex,
                  isExpanded: isExpanded,
                  createdAt: createdAt,
                  parentID: parentID,
                  baseFolderPath: baseFolderPath,
                  ownsBaseFolder: ownsBaseFolder,
                  container: container)
    }

    /// Reads records saved before clone and empty groups existed: they are all
    /// pull requests, so a missing kind means `.pullRequest`.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        sourceURL = try values.decodeIfPresent(URL.self, forKey: .sourceURL) ?? Self.emptySourceURL
        kind = try values.decodeIfPresent(WorkKind.self, forKey: .kind) ?? .pullRequest
        issueReference = try values.decodeIfPresent(String.self, forKey: .issueReference)
        title = try values.decode(String.self, forKey: .title)
        worktreePath = try values.decodeIfPresent(String.self, forKey: .worktreePath) ?? ""
        labelIDs = try values.decodeIfPresent([UUID].self, forKey: .labelIDs) ?? []
        colorHex = try values.decodeIfPresent(String.self, forKey: .colorHex)
        isExpanded = try values.decodeIfPresent(Bool.self, forKey: .isExpanded) ?? false
        parentID = try values.decodeIfPresent(UUID.self, forKey: .parentID)
        baseFolderPath = try values.decodeIfPresent(String.self, forKey: .baseFolderPath)
        ownsBaseFolder = try values.decodeIfPresent(Bool.self, forKey: .ownsBaseFolder)
        container = try values.decodeIfPresent(ContainerSpec.self, forKey: .container)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case sourceURL = "prURL"
        case kind
        case issueReference
        case title
        case worktreePath
        case labelIDs
        case colorHex
        case isExpanded
        case parentID
        case baseFolderPath
        case ownsBaseFolder
        case container
        case createdAt
    }

    /// The worktree directory as a URL. Callers check `hasWorktree` before
    /// using it; empty groups have no directory on disk.
    var worktreeURL: URL { URL(fileURLWithPath: worktreePath) }

    /// Whether this group has a worktree that can host panes and file access.
    var hasWorktree: Bool { kind != .group && !worktreePath.isEmpty }

    /// The base folder as a URL, without checking that it still exists.
    var baseFolderURL: URL? {
        baseFolderPath.map { URL(fileURLWithPath: $0) }
    }

    /// Whether the store owns the group's base folder and may remove it on
    /// delete or archive: explicitly tracked when `ownsBaseFolder` is set,
    /// and — for records saved before ownership was tracked — decided by
    /// the folder's generated-name shape, which a user-chosen folder only
    /// matches by coincidence.
    var ownsWorkspaceFolder: Bool {
        if let ownsBaseFolder { return ownsBaseFolder }
        guard let name = baseFolderURL?.lastPathComponent else { return false }
        return WorkUnitStore.isGeneratedUnitDirectoryName(name)
    }

    /// The folder new tabs opened with this group start from: the base folder
    /// when it is set and still exists, otherwise the worktree. Nil means the
    /// caller falls back to the home folder. Checking existence keeps a
    /// deleted base folder from breaking every new tab.
    var browsingRootURL: URL? {
        let candidates = [baseFolderURL, hasWorktree ? worktreeURL : nil]
        return candidates.compactMap { $0 }.first { url in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path,
                                                 isDirectory: &isDirectory)
                && isDirectory.boolValue
        }
    }
}
