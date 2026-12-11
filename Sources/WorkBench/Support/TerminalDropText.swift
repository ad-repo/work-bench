import Foundation

/// Formats file URLs dropped onto a terminal as one shell command-line
/// fragment: each path is single-quoted, so spaces and other shell characters
/// survive, and the result ends with a space so the user can keep typing.
/// Dropping onto a console means inserting the path, never opening the file.
enum TerminalDropText {
    /// The text to send to the shell for a set of dropped file URLs.
    static func shellArguments(for urls: [URL]) -> String {
        let parts = urls.map { quoted($0.path) }
        return parts.isEmpty ? "" : parts.joined(separator: " ") + " "
    }

    /// A single path quoted for a POSIX shell. Embedded single quotes are
    /// closed, escaped and reopened, e.g. `it's` becomes `'it'\''s'`.
    static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
