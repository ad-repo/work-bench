import Foundation
import MarkdownViewerChat
import SQLite3
@testable import WorkBench

/// A `Keychain` that keeps secrets in memory so tests never touch the real one.
final class InMemoryKeychain: Keychain {
    private var storage: [String: String] = [:]

    func setSecret(_ secret: String, account: String) throws {
        storage[account] = secret
    }

    func secret(account: String) throws -> String? {
        storage[account]
    }

    func contains(account: String) -> Bool {
        storage[account] != nil
    }

    func deleteSecret(account: String) {
        storage[account] = nil
    }
}

/// A `UserDefaults` suite scoped to one test.
func makeScratchDefaults() -> UserDefaults {
    let name = "MarkdownViewerTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

/// One session an `makeOpenCodeDatabase` fixture writes, in the shape the
/// handoff export reads.
struct OpenCodeSessionFixture {
    let id: String
    var title: String
    var slug: String
    var directory: String
    var model = "{\"id\":\"test-model\",\"providerID\":\"tests\"}"
    var createdAt: Int64 = 0
    var messages: [(type: String, data: String)]
}

/// Builds an OpenCode database fixture at `<dataDirectory>/opencode/opencode.db`,
/// with just the two tables the handoff export reads. Values are bound, not
/// interpolated, so message JSON writes as-is.
func makeOpenCodeDatabase(at dataDirectory: URL,
                          sessions: [OpenCodeSessionFixture]) throws {
    let url = dataDirectory
        .appendingPathComponent("opencode", isDirectory: true)
        .appendingPathComponent("opencode.db")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    var connection: OpaquePointer?
    guard sqlite3_open(url.path, &connection) == SQLITE_OK, let connection else {
        throw NSError(domain: "OpenCodeDatabaseFixture", code: 1)
    }
    defer { sqlite3_close(connection) }

    func exec(_ sql: String) {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(connection, sql, -1, &statement, nil)
        sqlite3_step(statement)
        sqlite3_finalize(statement)
    }

    exec("CREATE TABLE session_v2 (id text PRIMARY KEY, title text, slug text, directory text NOT NULL, model text, time_created integer NOT NULL)")
    exec("CREATE TABLE session_message (id text PRIMARY KEY, session_id text NOT NULL, type text NOT NULL, seq integer NOT NULL, data text NOT NULL)")

    func insert(_ sql: String, _ values: [String]) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        sqlite3_step(statement)
    }

    for session in sessions {
        insert("INSERT INTO session_v2 VALUES (?, ?, ?, ?, ?, ?)",
               [session.id, session.title, session.slug, session.directory,
                session.model, String(session.createdAt)])
        for (index, message) in session.messages.enumerated() {
            insert("INSERT INTO session_message VALUES (?, ?, ?, ?, ?)",
                   [UUID().uuidString, session.id, message.type, String(index), message.data])
        }
    }
}

/// Captures the requests a `ChatStore` makes and lets each test decide how the
/// reply streams back.
@MainActor
final class StreamRecorder {
    private(set) var requests: [LLMClient.Request] = []

    var handler: (LLMClient.Request) -> AsyncThrowingStream<String, Error> = { _ in
        AsyncThrowingStream { $0.finish() }
    }

    func stream(_ request: LLMClient.Request) -> AsyncThrowingStream<String, Error> {
        requests.append(request)
        return handler(request)
    }

    /// A reply that delivers `chunks` immediately and finishes.
    static func immediate(_ chunks: [String]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
    }
}

/// A stream whose delivery the test controls, for exercising in-flight state.
@MainActor
final class ManualStream {
    let stream: AsyncThrowingStream<String, Error>
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?

    init() {
        var captured: AsyncThrowingStream<String, Error>.Continuation?
        stream = AsyncThrowingStream { captured = $0 }
        continuation = captured
    }

    func emit(_ chunk: String) { continuation?.yield(chunk) }
    func finish() { continuation?.finish() }
    func fail(_ error: Error) { continuation?.finish(throwing: error) }
}

/// A chat store wired to scratch storage, an in-memory keychain and a recorder.
@MainActor
struct ChatFixture {
    let defaults: UserDefaults
    let keychain: InMemoryKeychain
    let settings: ChatSettings
    let keys: APIKeyStore
    let recorder: StreamRecorder
    let chat: ChatStore

    init(apiKey: String? = "sk-test", chatStorageURL: URL? = nil) {
        defaults = makeScratchDefaults()
        keychain = InMemoryKeychain()
        settings = ChatSettings(defaults: defaults)
        keys = APIKeyStore(defaults: defaults, keychain: keychain)
        recorder = StreamRecorder()
        if let apiKey {
            try? keys.save(secret: apiKey)
        }
        chat = ChatStore(settings: settings,
                         keys: keys,
                         storageURL: chatStorageURL,
                         stream: { [recorder] in recorder.stream($0) })
    }
}

/// Polls `condition` until it holds or `timeout` elapses. Tests run on the main
/// actor, so yielding here lets the store's streaming task make progress. The
/// default deadline has headroom for a loaded CI runner, where the whole
/// test process can be stretched several-fold by main-actor contention; on a
/// healthy machine the wait ends as soon as the condition holds, so the
/// headroom costs nothing.
@MainActor
@discardableResult
func waitUntil(timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
