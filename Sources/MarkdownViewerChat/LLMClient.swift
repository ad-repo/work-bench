import Foundation

/// Streams chat completions from any OpenAI-compatible endpoint.
///
/// The client is deliberately small and provider-agnostic: the caller supplies
/// the base URL, model and key, and the request is shaped like OpenAI's chat
/// completions API (which OpenRouter, Groq, Ollama, LM Studio and others copy).
/// It yields the reply text as it arrives over server-sent events, so the chat
/// panel can render a reply while it is still being written.
///
/// When a request supplies fetchable URLs, the client also advertises a
/// `fetch_url` tool. The model may call it for one of those exact URLs; the
/// fetched text is returned as a tool message and the final reply keeps
/// streaming. Nothing outside the supplied allowlist can be fetched.
public enum LLMClient {

    /// One tool call the model asked the client to perform.
    public struct ToolCall: Sendable, Equatable {
        public let id: String
        public let name: String
        public let arguments: String

        public init(id: String, name: String, arguments: String) {
            self.id = id
            self.name = name
            self.arguments = arguments
        }
    }

    /// One turn of the conversation, in the shape the chat completions API accepts.
    public struct Turn: Sendable, Equatable {
        /// `user`, `assistant`, or `tool`.
        public let role: String
        public let content: String
        /// Tool calls attached to an assistant turn.
        public let toolCalls: [ToolCall]
        /// The call a `tool` turn is answering.
        public let toolCallID: String?

        public init(role: String,
                    content: String,
                    toolCalls: [ToolCall] = [],
                    toolCallID: String? = nil) {
            self.role = role
            self.content = content
            self.toolCalls = toolCalls
            self.toolCallID = toolCallID
        }
    }

    /// Fetches a permitted URL and returns readable page text. Injectable so
    /// tests can exercise the tool-call loop without network access.
    public struct URLFetcher: Sendable {
        public let fetch: @Sendable (URL, Set<String>) async throws -> String

        public init(fetch: @escaping @Sendable (URL, Set<String>) async throws -> String) {
            self.fetch = fetch
        }

        public static let live = URLFetcher { url, allowed in
            try await LiveURLFetcher.fetch(url, allowed: allowed)
        }
    }

    /// Everything needed to run one completion.
    public struct Request: Sendable {
        public let model: String
        public let baseURL: String
        public let apiKey: String
        public let system: String?
        public let turns: [Turn]
        /// Normalized URLs the `fetch_url` tool may read. Empty disables the
        /// tool completely, which is the default for document chats.
        public let fetchableURLs: Set<String>
        /// Whether the `fetch_url` tool may be advertised. The allowlist above
        /// still bounds what would be fetched when this is false; the model is
        /// simply never offered the tool.
        public let fetchToolEnabled: Bool
        public let fetcher: URLFetcher
        /// Called when the endpoint rejected the advertised tool and the
        /// request is being retried without it, so the caller can stop
        /// advertising it on later messages.
        public let onToolsRejected: (@Sendable () -> Void)?

        public init(model: String,
                    baseURL: String,
                    apiKey: String,
                    system: String?,
                    turns: [Turn],
                    fetchableURLs: [String] = [],
                    fetchToolEnabled: Bool = true,
                    fetcher: URLFetcher = .live,
                    onToolsRejected: (@Sendable () -> Void)? = nil) {
            self.model = model
            self.baseURL = baseURL
            self.apiKey = apiKey
            self.system = system
            self.turns = turns
            self.fetchableURLs = Set(fetchableURLs.compactMap { LLMClient.normalizedURLString($0) })
            self.fetchToolEnabled = fetchToolEnabled
            self.fetcher = fetcher
            self.onToolsRejected = onToolsRejected
        }

        fileprivate func withTurns(_ turns: [Turn]) -> Request {
            Request(model: model,
                    baseURL: baseURL,
                    apiKey: apiKey,
                    system: system,
                    turns: turns,
                    fetchableURLs: Array(fetchableURLs),
                    fetchToolEnabled: fetchToolEnabled,
                    fetcher: fetcher,
                    onToolsRejected: onToolsRejected)
        }

        /// The same request with the fetch tool switched off, used for the
        /// one retry when an endpoint rejects tool calls.
        fileprivate func withFetchTool(enabled: Bool) -> Request {
            Request(model: model,
                    baseURL: baseURL,
                    apiKey: apiKey,
                    system: system,
                    turns: turns,
                    fetchableURLs: Array(fetchableURLs),
                    fetchToolEnabled: enabled,
                    fetcher: fetcher,
                    onToolsRejected: onToolsRejected)
        }
    }

    /// One decoded server-sent event. Plain text is yielded to the caller;
    /// tool-call fragments are accumulated by `stream` before fetching.
    public enum StreamEvent: Sendable, Equatable {
        case text(String)
        case toolCallDelta(index: Int, id: String?, name: String?, arguments: String?)
        case finish(String?)
    }

    public enum ClientError: LocalizedError {
        case invalidURL
        case invalidResponse
        case http(status: Int, message: String)
        case urlNotAllowed
        case fetchTooLarge
        case unsupportedContent
        case emptyContent
        case tooManyFetches

        public var errorDescription: String? {
            switch self {
            case .invalidURL:
                return "The API base URL is not a valid URL. Check it in Settings."
            case .invalidResponse:
                return "The server sent a response the app could not read."
            case .http(_, let message):
                return message
            case .urlNotAllowed:
                return "That URL is not one of this group's browser tabs."
            case .fetchTooLarge:
                return "The page was too large to include in the chat."
            case .unsupportedContent:
                return "Only HTML and text web pages can be fetched."
            case .emptyContent:
                return "The page had no readable text."
            case .tooManyFetches:
                return "The reply needed too many page fetches. Try a narrower question."
            }
        }
    }

    /// The function name advertised to the model and recognized on the wire.
    public static let fetchToolName = "fetch_url"
    private static let maxToolRounds = 4
    static let maxFetchedCharacters = 30_000
    static let maxFetchBytes = 1_000_000

    /// Merges runs of turns that share a role into a single turn, joining their
    /// content with a blank line. Turns carrying tool state are never merged,
    /// because the API needs their ids and call payloads intact.
    ///
    /// A chat transcript can develop such a run whenever a reply never arrives —
    /// a failed request or a reply the user stopped before any text streamed in
    /// — leaving two user prompts adjacent. Some servers reject that shape, so
    /// normalizing here keeps the history well-formed.
    public static func coalescing(_ turns: [Turn]) -> [Turn] {
        var result: [Turn] = []
        for turn in turns {
            if let last = result.last,
               last.role == turn.role,
               last.toolCalls.isEmpty, turn.toolCalls.isEmpty,
               last.toolCallID == nil, turn.toolCallID == nil {
                result[result.count - 1] = Turn(role: turn.role,
                                                content: last.content + "\n\n" + turn.content)
            } else {
                result.append(turn)
            }
        }
        return result
    }

    /// Sends the request and yields the assistant's reply text as it streams in.
    ///
    /// Cancelling the consuming task cancels the underlying request, so the
    /// chat panel's stop button simply cancels its `Task`. `session` is
    /// injectable so tests can stub the transport.
    public static func stream(_ request: Request,
                              session: URLSession = .shared) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(request, session: session) { chunk in
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func run(_ request: Request,
                            session: URLSession,
                            onChunk: @Sendable (String) -> Void) async throws {
        var turns = request.turns
        var toolsEnabled = request.fetchToolEnabled

        for _ in 0..<maxToolRounds {
            try Task.checkCancellation()
            var partialCalls: [Int: PartialToolCall] = [:]
            var assistantText = ""
            var finishReason: String?

            let activeRequest = toolsEnabled ? request : request.withFetchTool(enabled: false)

            // Events are consumed as they arrive: text reaches the caller
            // immediately, while tool-call fragments accumulate in the
            // background until the response says they are complete.
            do {
                for try await event in streamEvents(activeRequest.withTurns(turns), session: session) {
                    switch event {
                    case .text(let chunk):
                        assistantText += chunk
                        onChunk(chunk)
                    case .toolCallDelta(let index, let id, let name, let arguments):
                        var call = partialCalls[index] ?? PartialToolCall()
                        if let id { call.id = id }
                        if let name { call.name += name }
                        if let arguments { call.arguments += arguments }
                        partialCalls[index] = call
                    case .finish(let reason):
                        finishReason = reason
                    }
                }
            } catch {
                // Some smaller, self-hosted models reject the `tools` field
                // outright. The tool is an optional extra, so retry the same
                // turn once without it and remember that this endpoint does not
                // accept tools. Only safe before any text has streamed and
                // before tool results are part of the history.
                if toolsEnabled,
                   assistantText.isEmpty,
                   partialCalls.isEmpty,
                   !turns.contains(where: { $0.role == "tool" }),
                   !Task.isCancelled,
                   isToolRejection(error) {
                    toolsEnabled = false
                    request.onToolsRejected?()
                    continue
                }
                throw error
            }

            let calls = partialCalls.keys.sorted().map { index -> ToolCall in
                let partial = partialCalls[index]!
                return ToolCall(id: partial.id.isEmpty ? "call-\(index)" : partial.id,
                                name: partial.name,
                                arguments: partial.arguments)
            }
            guard toolsEnabled, finishReason == "tool_calls", !calls.isEmpty else { return }

            turns.append(Turn(role: "assistant", content: assistantText, toolCalls: calls))
            for call in calls {
                let result = await fetchResult(for: call, request: request)
                turns.append(Turn(role: "tool", content: result, toolCallID: call.id))
            }
        }

        throw ClientError.tooManyFetches
    }

    /// Whether an HTTP failure reads as "this endpoint does not accept tool
    /// calls" rather than a problem retrying without tools could not fix.
    /// Deliberately conservative: the message has to mention tools or functions
    /// and a rejection word, so auth and rate-limit failures surface unchanged.
    static func isToolRejection(_ error: Error) -> Bool {
        guard case ClientError.http(_, let message) = error else { return false }
        let text = message.lowercased()
        guard text.contains("tool") || text.contains("function") else { return false }
        let markers = ["not support", "does not support", "doesn't support",
                       "unsupported", "not allowed", "unrecognized", "unknown",
                       "invalid", "unexpected", "cannot", "can't", "no such",
                       "not available", "failed"]
        return markers.contains { text.contains($0) }
    }

    private struct PartialToolCall {
        var id = ""
        var name = ""
        var arguments = ""
    }

    private static func streamEvents(_ request: Request,
                                     session: URLSession) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let urlRequest = try makeURLRequest(request)
                    let (bytes, response) = try await session.bytes(for: urlRequest)

                    guard let http = response as? HTTPURLResponse else {
                        throw ClientError.invalidResponse
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        throw ClientError.http(
                            status: http.statusCode,
                            message: await serverMessage(from: bytes, status: http.statusCode))
                    }

                    var parser = SSEParser()
                    for try await line in bytes.lines {
                        for event in parser.feedEvents(line: line) {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func fetchResult(for call: ToolCall, request: Request) async -> String {
        guard call.name == fetchToolName else {
            return "Fetch refused: \(call.name) is not an available tool."
        }
        guard let url = allowedURL(from: call.arguments, allowlist: request.fetchableURLs) else {
            return "Fetch refused: that URL is not one of this group's browser tabs."
        }
        do {
            let text = try await request.fetcher.fetch(url, request.fetchableURLs)
            return "Fetched \(url.absoluteString):\n\(text)"
        } catch {
            return "Fetch failed for \(url.absoluteString): \(error.localizedDescription)"
        }
    }

    /// Tool arguments must name an exact allowlisted web URL. Everything else
    /// fails closed before any network request is made.
    private static func allowedURL(from arguments: String, allowlist: Set<String>) -> URL? {
        guard let data = arguments.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawURL = object["url"] as? String,
              let normalized = normalizedURLString(rawURL),
              allowlist.contains(normalized),
              let url = URL(string: normalized) else { return nil }
        return url
    }

    /// Default ports and an empty path are normalized so the same page named
    /// with or without them still matches the tab the user actually opened.
    static func normalizedURLString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil else { return nil }

        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = scheme
        components?.host = url.host?.lowercased()
        if let port = components?.port,
           (scheme == "http" && port == 80) || (scheme == "https" && port == 443) {
            components?.port = nil
        }
        if components?.path.isEmpty == true { components?.path = "/" }
        // Fragments never reach the server. Dropping them keeps an anchored
        // browser tab and the same URL fetched without the anchor identical.
        components?.fragment = nil
        return components?.url?.absoluteString
    }

    // MARK: - Request building

    static func makeURLRequest(_ request: Request) throws -> URLRequest {
        let base = request.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        guard let url = URL(string: "\(base)/chat/completions") else { throw ClientError.invalidURL }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if !request.apiKey.isEmpty {
            urlRequest.setValue("Bearer \(request.apiKey)", forHTTPHeaderField: "Authorization")
        }

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body(for: request))
        return urlRequest
    }

    static func body(for request: Request) -> [String: Any] {
        var messages: [[String: Any]] = []
        if let system = request.system, !system.isEmpty {
            messages.append(["role": "system", "content": system])
        }
        messages.append(contentsOf: request.turns.map(messageBody))

        var body: [String: Any] = [
            "model": request.model,
            "stream": true,
            "messages": messages
        ]
        if request.fetchToolEnabled && !request.fetchableURLs.isEmpty {
            body["tools"] = [[
                "type": "function",
                "function": [
                    "name": fetchToolName,
                    "description": "Fetch the current text of one of the browser tabs listed in the group context. Only exact listed URLs are allowed.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "url": [
                                "type": "string",
                                "description": "An exact URL from the group's browser list."
                            ]
                        ],
                        "required": ["url"],
                        "additionalProperties": false
                    ]
                ]
            ]]
        }
        return body
    }

    private static func messageBody(_ turn: Turn) -> [String: Any] {
        var message: [String: Any] = [
            "role": turn.role,
            "content": turn.content.isEmpty && !turn.toolCalls.isEmpty ? NSNull() : turn.content
        ]
        if let toolCallID = turn.toolCallID {
            message["tool_call_id"] = toolCallID
        }
        if !turn.toolCalls.isEmpty {
            message["tool_calls"] = turn.toolCalls.map { call in
                [
                    "id": call.id,
                    "type": "function",
                    "function": ["name": call.name, "arguments": call.arguments]
                ]
            }
        }
        return message
    }

    // MARK: - Errors

    /// Pulls the human-readable message out of an error body, falling back to
    /// the raw text and then to the status code.
    private static func serverMessage(from bytes: URLSession.AsyncBytes,
                                      status: Int) async -> String {
        var raw = Data()
        do {
            for try await byte in bytes {
                if raw.count >= 4000 { break }
                raw.append(byte)
            }
        } catch {
            // Whatever arrived before the failure is still worth reporting.
        }
        let body = String(data: raw, encoding: .utf8) ?? ""

        if let data = body.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any],
               let message = error["message"] as? String {
                return message
            }
            if let message = object["error"] as? String { return message }
            if let message = object["message"] as? String { return message }
        }

        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Request failed (HTTP \(status))" : String(trimmed.prefix(300))
    }
}

// MARK: - Scoped page fetching

/// Fetches one allowlisted page with a hard size cap and rejects any redirect
/// that would leave the group's browser URLs.
enum LiveURLFetcher {
    static func fetch(_ url: URL, allowed: Set<String>) async throws -> String {
        let delegate = RedirectGuard(allowed: allowed)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10
        let (bytes, response) = try await session.bytes(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw LLMClient.ClientError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LLMClient.ClientError.http(status: http.statusCode,
                                             message: "The page returned HTTP \(http.statusCode).")
        }
        guard let finalURL = response.url,
              let normalized = LLMClient.normalizedURLString(finalURL.absoluteString),
              allowed.contains(normalized) else {
            throw LLMClient.ClientError.urlNotAllowed
        }
        guard http.expectedContentLength <= 0 ||
                http.expectedContentLength <= LLMClient.maxFetchBytes else {
            throw LLMClient.ClientError.fetchTooLarge
        }
        let data = try await collect(bytes, limit: LLMClient.maxFetchBytes)

        let contentType = (http.mimeType ?? "").lowercased()
        guard contentType.isEmpty || contentType.contains("html") ||
                contentType.contains("text/plain") || contentType.contains("xhtml") else {
            throw LLMClient.ClientError.unsupportedContent
        }
        let text = PageTextExtractor.extract(from: data, isHTML: !contentType.contains("text/plain"))
        guard !text.isEmpty else { throw LLMClient.ClientError.emptyContent }
        return text
    }

    /// Accumulates a response one byte at a time so an unknown-length or
    /// chunked page cannot grow the buffer past `limit`.
    static func collect<S: AsyncSequence>(_ bytes: S, limit: Int) async throws -> Data
        where S.Element == UInt8 {
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw LLMClient.ClientError.fetchTooLarge }
            data.append(byte)
        }
        return data
    }
}

private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    private let allowed: Set<String>

    init(allowed: Set<String>) {
        self.allowed = allowed
        super.init()
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url,
              let normalized = LLMClient.normalizedURLString(url.absoluteString),
              allowed.contains(normalized) else {
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }
}

/// A small HTML-to-text reader. Keeping it local avoids a parsing dependency
/// for the one thing the fetch tool needs: the page's readable words.
enum PageTextExtractor {
    static func extract(from data: Data, isHTML: Bool) -> String {
        let raw = String(data: data, encoding: .utf8)
            ?? String(decoding: data, as: UTF8.self)
        var text = isHTML ? stripTags(raw) : raw
        text = decodeCommonEntities(text)

        let lines = text.split(whereSeparator: \.isNewline).map { line in
            line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let cleaned = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        return String(cleaned.prefix(LLMClient.maxFetchedCharacters))
    }

    private static func stripTags(_ html: String) -> String {
        var text = html
        let hiddenBlocks = #"(?is)<(script|style|noscript|template|svg)[^>]*>.*?</\1>"#
        let blockEnds = #"(?i)<br\s*/?>|</?(p|div|li|ul|ol|h[1-6]|tr|table|section|article|header|footer|nav|aside|blockquote|pre|hr)\b[^>]*>"#
        text = text.replacingOccurrences(of: hiddenBlocks, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: blockEnds, with: "\n", options: .regularExpression)
        return text.replacingOccurrences(of: #"(?s)<[^>]*>"#, with: " ", options: .regularExpression)
    }

    private static func decodeCommonEntities(_ text: String) -> String {
        var result = text
        for (entity, value) in [
            "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
            "&quot;": "\"", "&apos;": "'", "&#39;": "'"
        ] {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        return result
    }
}

// MARK: - Server-sent events

/// Minimal server-sent-events decoder for OpenAI-style chat completions.
///
/// Events are decoded per `data:` line rather than when the blank line that
/// ends an event arrives: `URLSession.AsyncBytes.lines` swallows empty lines,
/// so a blank-line-delimited parser would never emit anything over the wire.
/// A payload genuinely split across several `data:` lines still works — the
/// fragments accumulate until the JSON parses.
public struct SSEParser {
    private var pending = ""

    /// Longest a split payload may grow before it is discarded as garbage.
    private static let pendingLimit = 200_000

    public init() {}

    /// The text-only view kept for existing callers and tests.
    public mutating func feed(line: String) -> [String] {
        feedEvents(line: line).compactMap { event in
            if case .text(let chunk) = event { return chunk }
            return nil
        }
    }

    /// The full event stream, including tool-call fragments and finish reasons.
    public mutating func feedEvents(line: String) -> [LLMClient.StreamEvent] {
        let trimmed = line.hasSuffix("\r") ? String(line.dropLast()) : line
        if trimmed.isEmpty {
            pending = ""
            return []
        }
        // `event:`/`id:`/comment lines carry nothing we need.
        guard trimmed.hasPrefix("data:") else { return [] }

        var value = trimmed.dropFirst("data:".count)
        if value.hasPrefix(" ") { value = value.dropFirst() }
        let fragment = String(value)

        if fragment == "[DONE]" {
            pending = ""
            return []
        }

        let payload = pending.isEmpty ? fragment : pending + fragment
        guard payload.count <= Self.pendingLimit else {
            pending = ""
            return []
        }
        guard let events = decode(payload) else {
            // A fragment that cannot be JSON yet may become one when the next
            // data line arrives; anything else is discarded as garbage.
            if pending.isEmpty, fragment.hasPrefix("{") { pending = fragment }
            return []
        }
        pending = ""
        return events
    }

    private func decode(_ event: String) -> [LLMClient.StreamEvent]? {
        guard !event.isEmpty,
              let data = event.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        guard let choices = object["choices"] as? [[String: Any]],
              let choice = choices.first else { return [] }

        var events: [LLMClient.StreamEvent] = []
        let delta = choice["delta"] as? [String: Any]
        if let content = delta?["content"] as? String, !content.isEmpty {
            events.append(.text(content))
        }
        if let calls = delta?["tool_calls"] as? [[String: Any]] {
            for (offset, call) in calls.enumerated() {
                let function = call["function"] as? [String: Any]
                events.append(.toolCallDelta(
                    index: call["index"] as? Int ?? offset,
                    id: call["id"] as? String,
                    name: function?["name"] as? String,
                    arguments: function?["arguments"] as? String
                ))
            }
        }
        if let reason = choice["finish_reason"] as? String {
            events.append(.finish(reason))
        }
        return events
    }
}
