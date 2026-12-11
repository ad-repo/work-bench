import Foundation
import Testing
@testable import WorkBench

/// Covers exporting OpenCode sessions into a worktree as handoff files: the
/// transcript, the overview and the `AGENTS.md` pointer — as well as what is
/// deliberately left out (sessions elsewhere, housekeeping records, reasoning
/// traces) and what happens with no database at all.
@Suite("OpenCode handoff")
struct OpenCodeHandoffTests {

    private struct Fixture {
        let root: URL
        let worktree: URL
        let dataDirectory: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("opencode-handoff-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            worktree = root.appendingPathComponent("unit-1", isDirectory: true)
                .appendingPathComponent("worktree", isDirectory: true)
            dataDirectory = root.appendingPathComponent("data", isDirectory: true)
            try FileManager.default.createDirectory(at: worktree,
                                                     withIntermediateDirectories: true)
        }

        var unit: WorkUnit {
            WorkUnit(sourceURL: URL(string: "https://github.com/owner/repo")!,
                     kind: .clone,
                     title: "owner/repo",
                     worktreePath: worktree.path,
                     createdAt: Date())
        }

        /// The archive entry the export reads, as archiving would record it.
        var archivedUnit: ArchivedUnit {
            ArchivedUnit(unit: unit, payloadPath: "unit-1")
        }

        static let userMessage = (type: "user", data: #"{"text":"ok 3 is merged"}"#)
        static let assistantMessage = (type: "assistant", data: #"""
        {"content":[
            {"type":"reasoning","text":"internal reasoning that must not ship"},
            {"type":"text","text":"PR 2 is under way."},
            {"type":"tool","name":"shell","state":{"status":"completed","input":{"command":"swift test 2>&1"}}}
        ]}
        """#)

        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test("a session in the worktree exports a transcript, an overview and an AGENTS.md pointer")
    func exportsSession() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try makeOpenCodeDatabase(at: fixture.dataDirectory, sessions: [
            OpenCodeSessionFixture(id: "ses_test123456789",
                                   title: "Running the build script",
                                   slug: "shiny-otter",
                                   directory: fixture.worktree.path,
                                   createdAt: 0,
                                   messages: [Fixture.userMessage, Fixture.assistantMessage,
                                              (type: "compaction", data: #"{"until":"..."}"#)]),
            OpenCodeSessionFixture(id: "ses_elsewhere",
                                   title: "Some other project",
                                   slug: "elsewhere",
                                   directory: "/Somewhere/else",
                                   messages: [Fixture.userMessage]),
        ])

        let handoff = OpenCodeHandoff(dataDirectories: [fixture.dataDirectory])
        let sessions = handoff.export(for: [fixture.archivedUnit])

        #expect(sessions.count == 1)
        #expect(sessions.first?.id == "ses_test123456789")
        #expect(sessions.first?.title == "Running the build script")
        #expect(sessions.first?.messageCount == 2)

        let expectedName = "shiny-otter-\("ses_test123456789".suffix(8)).md"
        let url = fixture.worktree
            .appendingPathComponent("handoff", isDirectory: true)
            .appendingPathComponent("opencode-transcripts", isDirectory: true)
            .appendingPathComponent(expectedName)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("# Running the build script"))
        #expect(text.contains("- Session: `ses_test123456789`"))
        #expect(text.contains("- Started: 1970-01-01 00:00 UTC"))
        #expect(text.contains("- Model: test-model"))
        #expect(text.contains("- 2 messages"))
        #expect(text.contains("## User\n\nok 3 is merged"))
        #expect(text.contains("## Assistant"))
        #expect(text.contains("PR 2 is under way."))
        #expect(text.contains("> Tool `shell`: swift test 2>&1"))
        #expect(!text.contains("internal reasoning"))
        #expect(!text.contains("compaction"))
        // The session elsewhere did not land in this worktree.
        #expect(!FileManager.default.fileExists(atPath:
            fixture.worktree.appendingPathComponent("handoff/opencode-transcripts/elsewhere").path))

        let overview = try String(contentsOf: fixture.worktree
            .appendingPathComponent("handoff", isDirectory: true)
            .appendingPathComponent("handoff.md"), encoding: .utf8)
        #expect(overview.contains("opencode-transcripts/"))
        #expect(overview.contains(expectedName.replacingOccurrences(of: ".md", with: "")))

        let agents = try String(contentsOf: fixture.worktree.appendingPathComponent("AGENTS.md"),
                                encoding: .utf8)
        #expect(agents.contains("## Prior work"))
        #expect(agents.contains("handoff/handoff.md"))
    }

    @Test("a session below the worktree's unit folder matches too")
    func matchesSubdirectories() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try makeOpenCodeDatabase(at: fixture.dataDirectory, sessions: [
            OpenCodeSessionFixture(id: "ses_nested",
                                   title: "Nested",
                                   slug: "nested",
                                   directory: fixture.worktree.appendingPathComponent("Sources").path,
                                   messages: [Fixture.userMessage]),
        ])

        let handoff = OpenCodeHandoff(dataDirectories: [fixture.dataDirectory])
        #expect(handoff.export(for: [fixture.archivedUnit]).count == 1)
    }

    @Test("exporting twice appends the AGENTS.md pointer once and keeps existing content")
    func idempotentPointer() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try "# House rules\n".write(to: fixture.worktree.appendingPathComponent("AGENTS.md"),
                                    atomically: true, encoding: .utf8)
        try makeOpenCodeDatabase(at: fixture.dataDirectory, sessions: [
            OpenCodeSessionFixture(id: "ses_once",
                                   title: "Once",
                                   slug: "once",
                                   directory: fixture.worktree.path,
                                   messages: [Fixture.userMessage]),
        ])

        let handoff = OpenCodeHandoff(dataDirectories: [fixture.dataDirectory])
        _ = handoff.export(for: [fixture.archivedUnit])
        _ = handoff.export(for: [fixture.archivedUnit])

        let agents = try String(contentsOf: fixture.worktree.appendingPathComponent("AGENTS.md"),
                                encoding: .utf8)
        #expect(agents.hasPrefix("# House rules\n"))
        #expect(agents.components(separatedBy: "## Prior work").count == 2)
    }

    @Test("no worktree, no session anywhere, or no database exports nothing")
    func emptyExports() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let handoff = OpenCodeHandoff(dataDirectories: [fixture.dataDirectory])
        // No database at all.
        #expect(handoff.export(for: [fixture.archivedUnit]).isEmpty)
        // A database with sessions, but none in this subtree.
        try makeOpenCodeDatabase(at: fixture.dataDirectory, sessions: [
            OpenCodeSessionFixture(id: "ses_elsewhere",
                                   title: "Elsewhere",
                                   slug: "elsewhere",
                                   directory: "/Somewhere/else",
                                   messages: [Fixture.userMessage]),
        ])
        #expect(handoff.export(for: [fixture.archivedUnit]).isEmpty)
        #expect(!FileManager.default.fileExists(
            atPath: fixture.worktree.appendingPathComponent("handoff").path))
        // A group without a worktree has nowhere to write and nothing to match.
        let group = WorkUnit(title: "Notes")
        #expect(handoff.export(for: [ArchivedUnit(unit: group, payloadPath: nil)]).isEmpty)
    }

    @Test("an archive saved before OpenCode sessions existed decodes with none")
    func legacyArchiveDecodesWithoutSessions() throws {
        let json = """
        {
          "id": "0F2C1E60-8A5D-4C0B-9B2C-2A4A5F7A1234",
          "title": "Old",
          "archivedAt": "2026-02-01T00:00:00Z",
          "units": [
            {"unit": {"id": "0F2C1E60-8A5D-4C0B-9B2C-2A4A5F7A5678",
                      "title": "Old",
                      "createdAt": "2026-01-01T00:00:00Z"}}
          ],
          "tabs": {"id": "0F2C1E60-8A5D-4C0B-9B2C-2A4A5F7A9999",
                   "name": "Old", "paths": []},
          "conversations": {},
          "bundledFiles": {},
          "payloadBytes": 0
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive = try decoder.decode(GroupArchive.self, from: Data(json.utf8))
        #expect(archive.openCodeSessions == nil)
    }
}
