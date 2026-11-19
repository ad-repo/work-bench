import Foundation

/// The kind of group a new unit represents: a GitHub pull request review, a
/// plain repository clone, or an empty group that only holds open files.
enum WorkKind: String, Codable, Equatable {
    case pullRequest
    case clone
    case group
}

/// A git repository the user wants to clone, parsed from an HTTP(S), SSH (scp
/// or URL syntax), `file:` or local path input.
struct RepositorySource: Equatable {
    /// The URL handed to `git clone`.
    let cloneURL: URL
    /// A web page for the repository, when the input has a sensible one.
    let browserURL: URL?
    /// The repository name used in the sidebar and generated folder name.
    let name: String

    /// Parses repository input, returning nil when it is not a git URL or a
    /// local path. Whitespace around the input is ignored.
    static func parse(_ input: String) -> RepositorySource? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // A pasted PR URL belongs in the other mode, not in a clone whose
        // last path component happens to be the PR number.
        guard PullRequest.parse(url: trimmed) == nil else { return nil }
        return parseSCPStyle(trimmed) ?? parseURL(trimmed) ?? parseLocalPath(trimmed)
    }

    /// A component safe to use as part of a generated directory name. The
    /// store appends a UUID, so collisions and most odd input are harmless —
    /// this only has to keep the path a single, non-relative component.
    var safeName: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let mapped = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        let collapsed = mapped.split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed == "." || collapsed == ".." || collapsed.isEmpty ? "repository" : collapsed
    }

    /// Parses `user@host:path` git syntax, e.g. `git@github.com:owner/repo.git`.
    private static func parseSCPStyle(_ input: String) -> RepositorySource? {
        guard let at = input.firstIndex(of: "@") else { return nil }
        let colon = input.index(after: at)
        guard let separator = input[colon...].firstIndex(of: ":") else { return nil }
        let user = String(input[..<at])
        let host = String(input[colon..<separator])
        let path = String(input[input.index(after: separator)...])
        guard !user.isEmpty, !host.isEmpty, !path.isEmpty,
              !user.contains(where: \.isWhitespace),
              !host.contains(where: \.isWhitespace),
              !path.contains(where: \.isWhitespace) else { return nil }

        var components = URLComponents()
        components.scheme = "ssh"
        components.user = user
        components.host = host
        components.path = path.hasPrefix("/") ? path : "/" + path
        guard let url = components.url else { return nil }
        return make(cloneURL: url, browserHost: host)
    }

    /// Parses an explicit URL scheme. `file:` URLs keep their full path;
    /// remote URLs must have a host and use a scheme git understands.
    private static func parseURL(_ input: String) -> RepositorySource? {
        guard let components = URLComponents(string: input),
              let scheme = components.scheme?.lowercased(),
              ["http", "https", "ssh", "git", "file"].contains(scheme),
              let url = components.url else { return nil }
        if scheme == "file" {
            guard !components.path.isEmpty else { return nil }
        } else {
            guard let host = components.host, !host.isEmpty else { return nil }
        }
        return make(cloneURL: url, browserHost: components.host)
    }

    /// Parses an absolute or explicitly relative filesystem path. A bare name
    /// is not a path — it is ambiguous, and `git clone` would treat it as a
    /// remote name.
    private static func parseLocalPath(_ input: String) -> RepositorySource? {
        guard input.hasPrefix("/") || input.hasPrefix("./") || input.hasPrefix("../")
                || input.hasPrefix("~/") else { return nil }
        let expanded = (input as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        guard url.lastPathComponent != "/" else { return nil }
        return make(cloneURL: url, browserHost: nil)
    }

    /// Builds a source from a validated clone URL, deriving the display name
    /// and the browser URL (only for a repository with a usable web host).
    private static func make(cloneURL: URL, browserHost: String?) -> RepositorySource? {
        // `URL.lastPathComponent` returns "/" for a URL with no repository
        // path (e.g. https://host/). Derive the name from the path instead so
        // such input is rejected rather than becoming a "/" folder component.
        let path = cloneURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let rawName = (path as NSString).lastPathComponent
        let name = rawName.lowercased().hasSuffix(".git")
            ? String(rawName.dropLast(4))
            : rawName
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        return RepositorySource(cloneURL: cloneURL,
                                browserURL: browserURL(for: cloneURL, host: browserHost),
                                name: name)
    }

    /// A repository's web page, when the clone URL has an http(s) scheme or a
    /// GitHub host. SSH remotes on other hosts and local paths have no
    /// dependable browser page, so they get none.
    private static func browserURL(for url: URL, host: String?) -> URL? {
        let lowercasedHost = host?.lowercased()
        let isGitHub = lowercasedHost == "github.com" || lowercasedHost == "www.github.com"
        var components: URLComponents
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            guard let parsed = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            components = parsed
            components.scheme = "https"
            components.user = nil
            components.password = nil
        } else if isGitHub, let parsed = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components = parsed
            components.scheme = "https"
            components.user = nil
            components.password = nil
            components.port = nil
        } else {
            return nil
        }
        if components.path.lowercased().hasSuffix(".git") {
            components.path = String(components.path.dropLast(4))
        }
        return components.url
    }
}

/// One thing the New menu can start: a pull request review or a repository
/// clone. It carries everything the store needs to make the worktree.
enum WorkOrigin: Equatable {
    case pullRequest(PullRequest)
    case clone(RepositorySource)

    /// Parses a GitHub pull request URL into its review origin.
    static func pullRequest(_ input: String) -> WorkOrigin? {
        guard let pr = PullRequest.parse(url: input) else { return nil }
        return .pullRequest(pr)
    }

    /// Parses a git repository URL or local path into its clone origin.
    static func clone(_ input: String) -> WorkOrigin? {
        guard let source = RepositorySource.parse(input) else { return nil }
        return .clone(source)
    }

    var kind: WorkKind {
        switch self {
        case .pullRequest: return .pullRequest
        case .clone: return .clone
        }
    }

    /// The page shown in the sidebar and overview. For a clone it is the
    /// repository's web page when one exists, otherwise its git URL or path.
    var sourceURL: URL {
        switch self {
        case .pullRequest(let pr): return pr.url
        case .clone(let source): return source.browserURL ?? source.cloneURL
        }
    }

    /// The URL passed to `git clone`.
    var cloneURL: URL {
        switch self {
        case .pullRequest(let pr): return pr.cloneURL
        case .clone(let source): return source.cloneURL
        }
    }

    var title: String {
        switch self {
        case .pullRequest(let pr): return pr.title
        case .clone(let source): return source.name
        }
    }

    /// The leading part of the generated unit directory name; the store
    /// appends a UUID so the same source can be opened more than once.
    var directoryPrefix: String {
        switch self {
        case .pullRequest(let pr):
            let slug = pr.repository.replacingOccurrences(of: "/", with: "-")
            return "\(slug)-\(pr.number)"
        case .clone(let source):
            return "clone-\(source.safeName)"
        }
    }
}
