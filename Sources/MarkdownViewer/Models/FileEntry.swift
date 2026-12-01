import Foundation

/// One item in a file browser's current directory listing.
struct FileEntry: Identifiable, Hashable {

    /// Whether activating the entry drills into it or opens it as a document.
    enum Kind: String {
        case folder
        case file
    }

    let url: URL
    /// The localized display name, falling back to the filesystem name.
    let name: String
    let kind: Kind

    var id: String { url.standardizedFileURL.path }
    var isDirectory: Bool { kind == .folder }

    /// Reads the properties the browser needs from a directory URL. Unknown
    /// or unreadable items are skipped so a stale directory listing cannot
    /// leave dead rows in the pane.
    static func make(url: URL) -> FileEntry? {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .localizedNameKey])
        guard let isDirectory = values?.isDirectory else { return nil }
        let name = values?.localizedName ?? url.lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        return FileEntry(url: url.standardizedFileURL,
                         name: name,
                         kind: isDirectory ? .folder : .file)
    }
}
