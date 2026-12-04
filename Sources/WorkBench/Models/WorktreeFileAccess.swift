import Foundation

/// A worktree file attached to a group chat request because the user's prompt
/// named it. `path` is relative to the worktree root so the model can cite it.
struct WorktreeChatFile: Equatable {
    let path: String
    let text: String
}

/// Bounded, read-only access to a work unit's worktree for group chats.
///
/// Open documents are attached by default; files on disk are only attached
/// when the prompt names one, so the assistant can answer "what's in
/// Sources/Foo.swift?" without every request carrying the whole repository.
struct WorktreeFileAccess {
    static let shared = WorktreeFileAccess()

    private let fileManager: FileManager

    /// Directories that never belong in prompt context.
    private static let ignoredDirectories: Set<String> = [
        ".git", ".build", ".swiftpm", "node_modules", "Pods",
        "DerivedData", "vendor"
    ]

    /// Extensions worth reading as text. Extensionless files are checked by
    /// decoding their contents instead.
    private static let textExtensions: Set<String> = [
        "c", "cc", "cpp", "css", "csv", "env", "go", "graphql", "h", "hpp",
        "html", "ini", "java", "js", "json", "jsx", "kt", "lock", "md",
        "markdown", "py", "rb", "rs", "sh", "sql", "swift", "toml", "ts",
        "tsx", "txt", "xml", "yaml", "yml"
    ]

    private static let maxIndexedFiles = 120
    private static let maxMatchedFiles = 6
    private static let maxCharactersPerFile = 12_000
    private static let maxCharactersPerRequest = 40_000
    private static let maxFileBytes = 512 * 1_024

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// Relative paths of readable text files in the worktree, capped so the
    /// system prompt stays small enough for ordinary chat models.
    func index(rootPath: String) -> [String] {
        guard let root = normalizedRoot(rootPath) else { return [] }
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var paths: [String] = []
        for case let url as URL in enumerator {
            let fileName = url.lastPathComponent
            let stem = (fileName as NSString).deletingPathExtension
            if Self.ignoredDirectories.contains(stem),
               (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                enumerator.skipDescendants()
                continue
            }
            guard isRegularFile(url), isReadableText(url),
                  size(of: url) <= Self.maxFileBytes else { continue }
            paths.append(relativePath(of: url, root: root))
        }
        return paths.sorted().prefix(Self.maxIndexedFiles).map { $0 }
    }

    /// Reads the worktree files whose relative path or file name appears in
    /// `prompt`. A user asking "what's in README.md?" gets that file attached.
    func files(mentionedIn prompt: String, rootPath: String) -> [WorktreeChatFile] {
        let query = prompt.lowercased()
        guard !query.isEmpty, let root = normalizedRoot(rootPath) else { return [] }

        var result: [WorktreeChatFile] = []
        var total = 0
        for path in index(rootPath: rootPath).prefix(Self.maxMatchedFiles * 4) {
            let fileName = (path as NSString).lastPathComponent.lowercased()
            guard query.contains(path.lowercased()) || query.contains(fileName) else { continue }
            let url = root.appendingPathComponent(path)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let body = String(text.prefix(Self.maxCharactersPerFile))
            guard !body.isEmpty else { continue }
            result.append(WorktreeChatFile(path: path, text: body))
            total += body.count
            if result.count >= Self.maxMatchedFiles || total >= Self.maxCharactersPerRequest {
                break
            }
        }
        return result
    }

    private func normalizedRoot(_ path: String) -> URL? {
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return url
    }

    private func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
    }

    private func size(of url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
    }

    private func isReadableText(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty { return Self.textExtensions.contains(ext) }
        guard let data = try? Data(contentsOf: url) else { return false }
        return String(data: data, encoding: .utf8) != nil
    }

    private func relativePath(of url: URL, root: URL) -> String {
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : url.lastPathComponent
    }
}
