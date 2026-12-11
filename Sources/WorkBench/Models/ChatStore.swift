import Foundation
import MarkdownViewerChat

/// Holds one conversation per document or work unit and drives streaming
/// replies.
///
/// Every conversation is written to disk automatically under its document path
/// or group key, so both ordinary document chats and nested Discuss threads
/// survive a relaunch.
@MainActor
final class ChatStore: ObservableObject {

    static let shared = ChatStore()

    /// Opens a chat completion and yields the reply text as it streams in.
    /// Injectable so tests can supply a scripted reply instead of the network.
    typealias Streamer = (LLMClient.Request) -> AsyncThrowingStream<String, Error>

    enum Role: String, Sendable {
        case user
        case assistant
    }

    struct Message: Identifiable, Equatable {
        let id: UUID
        var role: Role
        var text: String
        var createdAt: Date
        /// The model that produced an assistant reply, so a past reply keeps
        /// its own label even after the user switches models.
        var model: String?

        init(id: UUID = UUID(), role: Role, text: String, createdAt: Date = Date(), model: String? = nil) {
            self.id = id
            self.role = role
            self.text = text
            self.createdAt = createdAt
            self.model = model
        }
    }

    struct Conversation: Identifiable, Equatable {
        /// The document path this conversation belongs to.
        let id: String
        var messages: [Message] = []
        /// The reply so far while a request is streaming; `nil` when idle.
        var streamingText: String?
        var errorMessage: String?

        var isStreaming: Bool { streamingText != nil }
    }

    @Published private(set) var conversations: [String: Conversation] = [:]

    private var tasks: [String: Task<Void, Never>] = [:]
    /// Identifies the current stream per document, so a finishing task never
    /// clears the handle of a newer one that has already replaced it.
    private var streamIDs: [String: UUID] = [:]
    /// The model the in-flight request is using, so the streaming row can be
    /// labelled with it even if the user switches models mid-reply.
    private var streamModels: [String: String] = [:]
    private let settings: ChatSettings
    private let keys: APIKeyStore
    private let stream: Streamer
    private let fileAccess: WorktreeFileAccess
    /// Where transcripts persist. Nil in tests that do not need disk storage;
    /// the app uses the default Application Support file.
    private let storageURL: URL?

    init(settings: ChatSettings? = nil,
         keys: APIKeyStore? = nil,
         fileAccess: WorktreeFileAccess = .shared,
         storageURL: URL? = ChatStore.defaultStorageURL,
         stream: @escaping Streamer = { LLMClient.stream($0) }) {
        self.settings = settings ?? .shared
        self.keys = keys ?? .shared
        self.fileAccess = fileAccess
        self.storageURL = storageURL
        self.stream = stream
        loadPersistedConversations()
    }

    /// The app-wide transcript file, beside the other persisted state. The
    /// original group-chat filename is kept so conversations saved by earlier
    /// builds load without migration.
    nonisolated static var defaultStorageURL: URL? {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("MarkdownViewer", isDirectory: true)
            .appendingPathComponent("group-chats.json")
    }

    // MARK: - Persistence

    /// Restores document and work-unit conversations. Unreadable files are
    /// ignored so a corrupt transcript cannot stop the app from launching.
    private func loadPersistedConversations() {
        guard let storageURL,
              let data = try? Data(contentsOf: storageURL),
              let saved = try? JSONDecoder().decode(SavedChats.self, from: data) else { return }
        for (key, conversation) in saved.conversations {
            conversations[key] = Self.conversation(key, from: conversation)
        }
    }

    /// A stored transcript as a live conversation; messages with an unknown
    /// role are dropped.
    private static func conversation(_ key: String, from saved: SavedChatConversation) -> Conversation {
        let messages = saved.messages.compactMap { message -> Message? in
            guard let role = Role(rawValue: message.role) else { return nil }
            return Message(id: message.id,
                           role: role,
                           text: message.text,
                           createdAt: message.createdAt,
                           model: message.model)
        }
        return Conversation(id: key, messages: messages)
    }

    /// A conversation's completed messages in their stored form.
    private static func saved(_ conversation: Conversation) -> SavedChatConversation {
        SavedChatConversation(
            messages: conversation.messages.map {
                SavedChatMessage(id: $0.id,
                                 role: $0.role.rawValue,
                                 text: $0.text,
                                 createdAt: $0.createdAt,
                                 model: $0.model)
            }
        )
    }

    /// Writes every non-empty conversation atomically. Streaming text and
    /// errors are left out: only user and completed assistant messages are
    /// durable. A failed write never interrupts the chat in progress.
    private func persistConversations() {
        guard let storageURL else { return }
        var saved = SavedChats()
        for (key, conversation) in conversations where !conversation.messages.isEmpty {
            saved.conversations[key] = Self.saved(conversation)
        }
        guard let data = try? JSONEncoder().encode(saved) else { return }
        do {
            try FileManager.default.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            // The in-memory conversation remains fully usable; persistence is
            // best-effort, like the rest of the chat state.
        }
    }

    // MARK: - Reading

    func conversation(for path: String) -> Conversation {
        conversations[path] ?? Conversation(id: path)
    }

    /// The model the reply currently streaming for `path` is being written by.
    func activeStreamModel(for path: String) -> String? {
        streamModels[path]
    }

    // MARK: - Editing

    func dismissError(for path: String) {
        update(path) { $0.errorMessage = nil }
    }

    /// Forgets the conversation, keeping the document or group open.
    func clear(for path: String) {
        tasks[path]?.cancel()
        tasks[path] = nil
        streamIDs[path] = nil
        streamModels[path] = nil
        conversations[path] = nil
        persistConversations()
    }

    // MARK: - Group archives

    /// The completed transcripts stored under `keys`, in the form a group
    /// archive keeps them. Keys with no messages are left out.
    func savedConversations(forKeys keys: [String]) -> [String: SavedChatConversation] {
        var result: [String: SavedChatConversation] = [:]
        for key in keys {
            guard let conversation = conversations[key], !conversation.messages.isEmpty else { continue }
            result[key] = Self.saved(conversation)
        }
        return result
    }

    /// Forgets the conversations under `keys`, stopping any reply in flight.
    func removeConversations(forKeys keys: [String]) {
        keys.forEach(clear(for:))
    }

    /// Puts archived transcripts back. A key that already has messages keeps
    /// them rather than being overwritten.
    func importConversations(_ saved: [String: SavedChatConversation]) {
        for (key, conversation) in saved where self.conversations[key]?.messages.isEmpty ?? true {
            conversations[key] = Self.conversation(key, from: conversation)
        }
        persistConversations()
    }

    // MARK: - Sending

    /// Appends `prompt` as a user message and starts streaming a reply.
    /// Returns `false` when nothing was sent (a blank prompt, or a reply already
    /// streaming), so the caller can keep the draft.
    @discardableResult
    func send(_ prompt: String,
              in path: String,
              documentName: String,
              documentText: String?) -> Bool {
        send(prompt,
             in: .document(path: path, name: documentName),
             context: .document(name: documentName, text: documentText))
    }

    /// Sends a prompt in a document or work-unit conversation. A group scope
    /// gets every open document in the group plus controlled access to the
    /// worktree, while a document scope keeps the original single-file context.
    @discardableResult
    func send(_ prompt: String, in scope: ChatScope, context: ChatContext) -> Bool {
        let conversationID = scope.id
        var conversation = conversation(for: conversationID)
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !conversation.isStreaming else { return false }

        let apiKey = keys.secret() ?? ""

        conversation.messages.append(Message(role: .user, text: prompt))
        conversation.errorMessage = nil
        conversation.streamingText = ""
        conversations[conversationID] = conversation

        // A document chat has no nest to borrow browser content from, and the
        // context toggle turns all attached material off. Either way, no URLs
        // means no fetch tool is advertised to the model. Page fetching can
        // also be switched off for endpoints that reject tool calls.
        let pageFetchingEnabled = settings.groupPageFetching
        var fetchableURLs: [String] = []
        if case .workUnit = scope, settings.includeDocument, pageFetchingEnabled {
            fetchableURLs = context.browserPages.map(\.url)
        }

        let request = LLMClient.Request(
            model: settings.resolvedModel,
            baseURL: settings.resolvedBaseURL,
            apiKey: apiKey,
            system: systemPrompt(scope: scope,
                                 context: context,
                                 prompt: prompt,
                                 pageFetchingEnabled: pageFetchingEnabled),
            turns: LLMClient.coalescing(conversation.messages.map {
                LLMClient.Turn(role: $0.role.rawValue, content: $0.text)
            }),
            fetchableURLs: fetchableURLs,
            onToolsRejected: { [settings] in
                // The endpoint refused the fetch tool; remember that so later
                // messages skip it rather than paying for a failed round trip.
                Task { @MainActor in settings.groupPageFetching = false }
            }
        )

        startStreaming(request, in: conversationID)
        persistConversations()
        return true
    }

    /// Cancels an in-flight reply, keeping whatever text has arrived so far.
    func stopStreaming(in path: String) {
        tasks[path]?.cancel()
    }

    private func startStreaming(_ request: LLMClient.Request, in path: String) {
        tasks[path]?.cancel()

        let run = beginStream(for: path, model: request.model)
        tasks[path] = Task { [weak self] in
            guard let self else { return }
            do {
                for try await chunk in self.stream(request) {
                    self.append(chunk, in: run)
                }
                self.finishStreaming(run)
            } catch {
                if Task.isCancelled || error is CancellationError || Self.isCancellation(error) {
                    self.finishStreaming(run)
                } else {
                    self.fail(with: error, in: run)
                }
            }
            // Only the newest stream for this document owns the handle.
            self.release(run)
        }
    }

    // MARK: - Streaming steps
    //
    // A run identifies one stream for a document. Every step checks that its
    // run still owns the document, so a task that was cancelled and replaced
    // (see `clear`) can never touch the conversation its successor now owns.

    /// The identity of one streaming run for a document.
    struct StreamRun: Equatable {
        let path: String
        let id: UUID
        let model: String
    }

    /// Registers a new run for `path`, replacing any current one.
    @discardableResult
    func beginStream(for path: String, model: String) -> StreamRun {
        let run = StreamRun(path: path, id: UUID(), model: model)
        streamIDs[path] = run.id
        streamModels[path] = model
        return run
    }

    func append(_ chunk: String, in run: StreamRun) {
        guard streamIDs[run.path] == run.id else { return }
        update(run.path) { $0.streamingText = ($0.streamingText ?? "") + chunk }
    }

    /// Turns the streamed text into an assistant message.
    func finishStreaming(_ run: StreamRun) {
        guard streamIDs[run.path] == run.id else { return }
        update(run.path) { conversation in
            let reply = conversation.streamingText ?? ""
            conversation.streamingText = nil
            guard !reply.isEmpty else { return }
            conversation.messages.append(Message(role: .assistant, text: reply, model: run.model))
        }
        persistConversations()
    }

    /// Keeps the partial reply, then surfaces the failure.
    func fail(with error: Error, in run: StreamRun) {
        guard streamIDs[run.path] == run.id else { return }
        update(run.path) { conversation in
            let reply = conversation.streamingText ?? ""
            conversation.streamingText = nil
            if !reply.isEmpty {
                conversation.messages.append(Message(role: .assistant, text: reply, model: run.model))
            }
            conversation.errorMessage = Self.describe(error)
        }
        persistConversations()
    }

    /// Releases `run`'s handle once it finishes, if it is still the current one.
    private func release(_ run: StreamRun) {
        guard streamIDs[run.path] == run.id else { return }
        streamIDs[run.path] = nil
        tasks[run.path] = nil
        streamModels[run.path] = nil
    }

    // MARK: - Helpers

    private func update(_ path: String, _ change: (inout Conversation) -> Void) {
        var conversation = conversation(for: path)
        change(&conversation)
        conversations[path] = conversation
    }

    private static func isCancellation(_ error: Error) -> Bool {
        (error as? URLError)?.code == .cancelled
    }

    private static func describe(_ error: Error) -> String {
        if error is LLMClient.ClientError { return error.localizedDescription }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return "No internet connection."
            case .timedOut:
                return "The request timed out."
            case .cannotFindHost, .cannotConnectToHost:
                return "Could not reach the API endpoint. Check the base URL in Settings."
            default:
                break
            }
        }
        return error.localizedDescription
    }

    /// The prompt preamble: how to answer, plus whatever context the scope
    /// allows. Group chats get every open document and browser tab in the
    /// work unit, plus on-demand access to worktree files and the listed
    /// browser URLs when page fetching is enabled. Document chats get only
    /// their own document.
    private func systemPrompt(scope: ChatScope,
                              context: ChatContext,
                              prompt: String,
                              pageFetchingEnabled: Bool) -> String {
        let subject: String
        switch scope {
        case .document(let path, let name):
            subject = "Markdown document \"\(name)\" (\(path))"
        case .workUnit(let id, let name):
            subject = "work unit \"\(name)\" (\(id.uuidString))"
        }

        var preamble = """
        You are a helpful assistant discussing the \(subject) with the user. \
        Answer in Markdown, be concise, and stay focused on the available context unless asked otherwise.
        """

        guard settings.includeDocument else { return preamble }

        var sections: [String] = []
        for document in context.documents {
            let text = document.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            sections.append(Self.contextBlock(name: document.name, text: text))
        }

        // The builder scopes browser pages and the worktree to a work unit.
        // Guarding the scope here too keeps a malformed context from leaking
        // another nest's content into a single-document conversation.
        if case .workUnit = scope {
            if !context.browserPages.isEmpty {
                sections.append(Self.browserContextBlock(context.browserPages,
                                                         fetchingEnabled: pageFetchingEnabled))
            }
            if let rootPath = context.worktreeRootPath {
                sections.append(worktreeContext(rootPath: rootPath, prompt: prompt))
            }
        }

        guard !sections.isEmpty else { return preamble }
        preamble += "\n\n" + sections.joined(separator: "\n\n")
        return preamble
    }

    /// Lists the group's browser tabs and, when fetching is enabled, the exact
    /// URLs the fetch tool will accept. The model is told to ask for a page
    /// rather than guess at its contents, and cannot name a URL that is not in
    /// this block. With fetching off the URLs stay useful context, but the
    /// model is told page text is unavailable so it does not try to recall it.
    private static func browserContextBlock(_ pages: [ChatContextBrowserPage],
                                            fetchingEnabled: Bool) -> String {
        var block = "Browser tabs open in this group:\n<browser-tabs>\n"
        for page in pages {
            block += "- \"\(page.title)\" — \(page.url)\n"
        }
        block += "</browser-tabs>\n"
        if fetchingEnabled {
            block += "Call fetch_url with one exact URL from this list when you need that page's current text. "
            block += "Do not invent URLs or fetch pages outside this list."
        } else {
            block += "Page text is not available in this chat; ask the user to paste the part of a page you need."
        }
        return block
    }

    private func worktreeContext(rootPath: String, prompt: String) -> String {
        let files = fileAccess.index(rootPath: rootPath)
        var block = "The worktree is at \(rootPath). Its readable text files are:\n<worktree-files>\n"
        block += files.isEmpty ? "(none)\n" : files.map { "- \($0)" }.joined(separator: "\n") + "\n"
        block += "</worktree-files>\n"
        block += "When the user names one of these files, its current contents are attached below."

        let mentioned = fileAccess.files(mentionedIn: prompt, rootPath: rootPath)
        guard !mentioned.isEmpty else { return block }

        block += "\n\nFiles requested in this message:"
        for file in mentioned {
            block += "\n\n" + Self.contextBlock(name: file.path, text: file.text)
        }
        return block
    }

    private static func contextBlock(name: String, text: String) -> String {
        let limit = 20_000
        let body = text.count > limit
            ? String(text.prefix(limit)) + "\n\n…[content truncated]"
            : text
        return "<document name=\"\(name)\">\n\(body)\n</document>"
    }
}
