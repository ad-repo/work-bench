import Foundation
import SQLite3

/// One OpenCode session an archive carries: enough for the Archives window
/// to count and name it, and to find its transcript inside the payload.
struct ArchivedOpenCodeSession: Codable, Equatable {
    let id: String
    var title: String
    var messageCount: Int
}

/// Exports the OpenCode sessions that ran in a subtree's folders — git
/// units' worktrees and groups' workspaces — into those folders
/// themselves, as plain-text handoff files the archive's tarball
/// then carries anywhere. The sessions arrive as files a later agent reads —
/// `handoff/handoff.md` plus one transcript per session under
/// `handoff/opencode-transcripts/`, pointed at from the folder's
/// `AGENTS.md` — never as rows written back into a live database.
///
/// The database is only ever opened read-only, and only its `session_v2`
/// and `session_message` tables are read: credentials and blobs stay where
/// they are, and nothing here can corrupt a session in progress.
struct OpenCodeHandoff: Sendable {
    /// The XDG-style data folders that may hold `opencode/opencode.db`.
    /// This machine has two OpenCode installs — the default one and the
    /// `-enmaas` overlay — so both are probed.
    let dataDirectories: [URL]

    /// The folders `opencode/opencode.db` is looked for in, derived from
    /// the home folder. Tests inject their own; the app uses these.
    static var defaultDataDirectories: [URL] {
        let share = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share", isDirectory: true)
        return ["opencode", "opencode-enmaas"].map {
            share.appendingPathComponent($0, isDirectory: true)
        }
    }

    /// The "Prior work" pointer appended to a worktree's `AGENTS.md` so a
    /// later agent discovers the handoff on its own.
    private static let pointer =
        """

        ## Prior work

        OpenCode sessions that ran in this worktree are kept as transcripts
        under `handoff/opencode-transcripts/`, with an overview in
        `handoff/handoff.md`. Read those before picking up earlier work.
        """

    /// Finds every session that ran inside one of `units`' folders — each
    /// unit folder contains the worktree, so any directory there matches —
    /// and writes each unit's sessions into its worktree as handoff files.
    /// Returns the sessions that were written, for the archive's manifest.
    ///
    /// Best-effort throughout: a missing database, an unreadable message or
    /// an unwritable worktree contributes nothing and never fails the
    /// archive around it. Repeating an export is safe — generated file
    /// names are stable, and the `AGENTS.md` pointer is appended once.
    func export(for units: [ArchivedUnit]) -> [ArchivedOpenCodeSession] {
        // Units with a carried folder, keyed by that folder's path — the
        // worktree's parent (which also houses the repository a session may
        // have run against), or a group's workspace itself.
        let folders: [(folder: String, worktree: URL)] = units.compactMap { entry in
            if entry.unit.hasWorktree {
                return (URL(fileURLWithPath: entry.unit.worktreePath)
                    .deletingLastPathComponent().standardizedFileURL.path,
                    URL(fileURLWithPath: entry.unit.worktreePath))
            }
            // A group's sessions ran in its workspace, the folder the
            // archive carries; only managed workspaces ride along, so only
            // they receive handoff files.
            guard entry.unit.kind == .group, entry.payloadPath != nil,
                  let workspace = entry.unit.baseFolderURL else { return nil }
            return (workspace.standardizedFileURL.path, workspace)
        }
        guard !folders.isEmpty else { return [] }

        var written: [ArchivedOpenCodeSession] = []
        var seen: Set<String> = []
        for directory in dataDirectories {
            guard let database = Database(url: directory
                .appendingPathComponent("opencode", isDirectory: true)
                .appendingPathComponent("opencode.db")) else { continue }
            for session in database.sessions() where seen.insert(session.id).inserted {
                guard let target = folders.first(where: { folder in
                    session.directory == folder.folder
                        || session.directory.hasPrefix(folder.folder + "/")
                }) else { continue }
                let messages = database.messages(for: session.id)
                guard !messages.isEmpty else { continue }
                Self.write(session, messages: messages, into: target.worktree)
                written.append(ArchivedOpenCodeSession(
                    id: session.id,
                    title: session.title,
                    messageCount: messages.count))
            }
        }
        return written.sorted { $0.title < $1.title }
    }

    // MARK: - Writing

    /// Writes one session's transcript, regenerates the worktree's handoff
    /// overview, and makes sure `AGENTS.md` points at the handoff.
    private static func write(_ session: Session,
                              messages: [Message],
                              into worktree: URL) {
        let fileManager = FileManager.default
        let transcripts = worktree
            .appendingPathComponent("handoff", isDirectory: true)
            .appendingPathComponent("opencode-transcripts", isDirectory: true)
        guard (try? fileManager.createDirectory(at: transcripts,
                                                withIntermediateDirectories: true)) != nil else { return }

        let transcriptURL = transcripts
            .appendingPathComponent("\(session.slug.isEmpty ? "session" : session.slug)-\(String(session.id.suffix(8))).md")
        try? Self.transcript(of: session, messages: messages)
            .write(to: transcriptURL, atomically: true, encoding: .utf8)
        try? overview(of: transcriptURL)
            .write(to: worktree.appendingPathComponent("handoff")
                       .appendingPathComponent("handoff.md"),
                   atomically: true, encoding: .utf8)
        appendPointer(to: worktree.appendingPathComponent("AGENTS.md"))
    }

    /// One session as readable markdown: what was asked, what was answered,
    /// and which tools were run. Reasoning traces are left out — conclusions
    /// live in the assistant's own text — and housekeeping records
    /// (compactions, model switches, idle markers) are skipped entirely.
    private static func transcript(of session: Session,
                                   messages: [Message]) -> String {
        var text = "# \(session.title.isEmpty ? "Untitled session" : session.title)\n\n"
        text += "- Session: `\(session.id)`\n"
        text += "- Started: \(Self.started(session.createdAt))\n"
        if !session.model.isEmpty { text += "- Model: \(session.model)\n" }
        text += "- \(messages.count) messages\n\n---\n\n"
        for message in messages {
            switch message {
            case .user(let prompt):
                text += "## User\n\n\(prompt)\n\n"
            case .assistant(let parts):
                text += "## Assistant\n\n" + parts.joined(separator: "\n") + "\n\n"
            }
        }
        return text
    }

    /// The overview a receiving agent reads first: where the transcripts
    /// are and what to do with them. Regenerated on every export, so the
    /// list stays in sync with the files beside it.
    private static func overview(of current: URL) -> String {
        let fileManager = FileManager.default
        let siblings = (try? fileManager.contentsOfDirectory(
            at: current.deletingLastPathComponent(), includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        var text = """
        # OpenCode handoff

        OpenCode sessions ran in this worktree before it was archived. Their
        full transcripts — the conversation and every command that was run,
        with reasoning traces omitted — are in `opencode-transcripts/`,
        one file per session:

        """
        for url in siblings {
            text += "- \(url.deletingPathExtension().lastPathComponent)\n"
        }
        text += """
        \nRead the relevant transcript before picking up earlier work; it is
        the record of what was tried, what worked and what was decided.
        """
        return text
    }

    /// Appends the "Prior work" pointer to `AGENTS.md`, creating the file
    /// when the worktree had none. A pointer that is already there is left
    /// alone, so repeated exports never duplicate the section.
    private static func appendPointer(to agentsURL: URL) {
        let existing = (try? String(contentsOf: agentsURL, encoding: .utf8)) ?? ""
        guard !existing.contains("handoff/opencode-transcripts/") else { return }
        try? (existing + (existing.isEmpty ? "" : "\n") + pointer + "\n")
            .write(to: agentsURL, atomically: true, encoding: .utf8)
    }

    private static func started(_ milliseconds: Int64?) -> String {
        guard let milliseconds else { return "unknown" }
        return Self.timestamp.string(from: Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000))
    }

    /// One shared, deterministic timestamp format: UTC and unambiguous.
    private static let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm 'UTC'"
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    // MARK: - Reading

    private struct Session {
        let id: String
        var title: String
        var slug: String
        var directory: String
        var model: String
        var createdAt: Int64?
    }

    /// One message, already flattened to its readable parts.
    private enum Message {
        case user(String)
        case assistant([String])
    }

    /// A read-only connection to one OpenCode database. Fails to open for
    /// anything but a well-formed database sitting on disk.
    private final class Database {
        private let pointer: OpaquePointer?

        init?(url: URL) {
            var connection: OpaquePointer?
            guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
                  let connection else {
                sqlite3_close(connection)
                return nil
            }
            pointer = connection
        }

        deinit { sqlite3_close(pointer) }

        /// Rows as plain strings, in select order; a query that fails or a
        /// table that is missing reads as no rows. NULL reads as "".
        private func query(_ sql: String, bind: String? = nil) -> [[String]] {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(pointer, sql, -1, &statement, nil) == SQLITE_OK else {
                return []
            }
            defer { sqlite3_finalize(statement) }
            if let bind {
                sqlite3_bind_text(statement, 1, bind, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            var rows: [[String]] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let columns = Int(sqlite3_column_count(statement))
                rows.append((0..<columns).map { index in
                    sqlite3_column_text(statement, Int32(index))
                        .map { String(cString: $0) } ?? ""
                })
            }
            return rows
        }

        func sessions() -> [Session] {
            query("""
                SELECT id, COALESCE(title, ''), COALESCE(slug, ''), directory,
                       COALESCE(model, ''), time_created
                FROM session_v2
                ORDER BY time_created
                """)
                .compactMap { row in
                    guard row[0].isEmpty == false else { return nil }
                    return Session(id: row[0],
                                   title: row[1],
                                   slug: row[2],
                                   directory: row[3],
                                   model: modelID(row[4]),
                                   createdAt: Int64(row[5]))
                }
        }

        /// The session's messages, oldest first, keeping only the kinds a
        /// transcript shows; other records (compactions, model switches,
        /// idle markers, synthetic turns) are skipped.
        func messages(for sessionID: String) -> [Message] {
            query("SELECT type, data FROM session_message WHERE session_id = ? ORDER BY seq",
                  bind: sessionID)
                .compactMap { row in message(type: row[0], data: row[1]) }
        }

        /// Flattens one message's JSON into its readable parts.
        private func message(type: String, data: String) -> Message? {
            let object = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any]
            switch type {
            case "user":
                guard let text = object?["text"] as? String, !text.isEmpty else { return nil }
                return .user(text)
            case "assistant":
                guard let parts = object?["content"] as? [[String: Any]] else { return nil }
                let lines = parts.compactMap { part -> String? in
                    switch part["type"] as? String {
                    case "text":
                        return (part["text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    case "tool":
                        return toolLine(part)
                    default:
                        return nil
                    }
                }
                return lines.isEmpty ? nil : .assistant(lines)
            default:
                return nil
            }
        }

        /// One quoted line naming the tool and what it was asked to do.
        private func toolLine(_ part: [String: Any]) -> String? {
            let name = (part["name"] as? String) ?? "tool"
            let input = ((part["state"] as? [String: Any])?["input"] as? [String: Any]) ?? [:]
            let arguments = input["command"] ?? input["query"] ?? input["path"] ?? input.first?.value
            var line = "> Tool `\(name)`"
            if let arguments, let description = arguments as? String, !description.isEmpty {
                let brief = description.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
                line += ": " + String(brief.prefix(160))
            }
            return line
        }

        /// The model record is JSON like `{"id": "...", "providerID": "..."}`;
        /// keep the model id, or the raw text when it does not parse.
        private func modelID(_ raw: String) -> String {
            guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                  let id = object["id"] as? String else { return raw }
            return id
        }
    }
}
