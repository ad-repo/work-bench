import Foundation
import Testing
@testable import MarkdownViewerChat

/// Delivers a canned HTTP response so `LLMClient.stream` can be exercised
/// without a network.
final class StubURLProtocol: URLProtocol {

    nonisolated(unsafe) static var response: (status: Int, body: String)?
    nonisolated(unsafe) static var recordedRequest: URLRequest?

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.recordedRequest = request
        guard let response = Self.response, let url = request.url,
              let http = HTTPURLResponse(url: url,
                                         statusCode: response.status,
                                         httpVersion: "HTTP/1.1",
                                         headerFields: ["Content-Type": "text/event-stream"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Delivers one delta immediately and holds the next one back, so tests can
/// tell whether text is streamed or buffered until the response completes.
final class DelayedStubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var firstChunk = ""
    nonisolated(unsafe) static var secondChunk = ""

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DelayedStubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let http = HTTPURLResponse(url: url,
                                         statusCode: 200,
                                         httpVersion: "HTTP/1.1",
                                         headerFields: ["Content-Type": "text/event-stream"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.firstChunk.utf8))
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.client?.urlProtocol(self, didLoad: Data(Self.secondChunk.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

/// Serialised because the stubs' canned responses are process-wide state.
@Suite("Chat streaming", .serialized)
struct LLMStreamingTests {

    private func request() -> LLMClient.Request {
        LLMClient.Request(model: "test-model",
                          baseURL: "https://api.openai.com/v1",
                          apiKey: "secret",
                          system: "Be terse.",
                          turns: [.init(role: "user", content: "hi")])
    }

    private func collect(_ stream: AsyncThrowingStream<String, Error>) async throws -> String {
        var text = ""
        for try await chunk in stream {
            text += chunk
        }
        return text
    }

    @Test("streamed deltas are concatenated in order")
    func streamsDeltas() async throws {
        StubURLProtocol.response = (200, """
        data: {"choices":[{"delta":{"content":"Hel"}}]}

        data: {"choices":[{"delta":{"content":"lo"}}]}

        data: [DONE]

        """)
        defer { StubURLProtocol.response = nil }

        let text = try await collect(LLMClient.stream(request(), session: StubURLProtocol.makeSession()))
        #expect(text == "Hello")
        #expect(StubURLProtocol.recordedRequest?.url?.path == "/v1/chat/completions")
        #expect(StubURLProtocol.recordedRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
    }

    @Test("a delta reaches the caller before the response completes")
    func streamsBeforeCompletion() async {
        DelayedStubURLProtocol.firstChunk = """
        data: {"choices":[{"delta":{"content":"Hel"}}]}

        """
        DelayedStubURLProtocol.secondChunk = """
        data: {"choices":[{"delta":{"content":"lo"}}]}

        data: [DONE]

        """
        defer {
            DelayedStubURLProtocol.firstChunk = ""
            DelayedStubURLProtocol.secondChunk = ""
        }

        let request = request()
        let first = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var iterator = LLMClient.stream(
                    request,
                    session: DelayedStubURLProtocol.makeSession()
                ).makeAsyncIterator()
                do { return try await iterator.next() } catch { return nil }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(1))
                return nil
            }
            let value = await group.next() ?? nil
            group.cancelAll()
            return value
        }

        #expect(first == "Hel")
    }

    @Test("the error body's message is raised as the failure")
    func surfacesServerError() async {
        StubURLProtocol.response = (401, #"{"error":{"message":"Invalid API key"}}"#)
        defer { StubURLProtocol.response = nil }

        do {
            _ = try await collect(LLMClient.stream(request(), session: StubURLProtocol.makeSession()))
            Issue.record("expected the stream to fail")
        } catch {
            #expect(error.localizedDescription == "Invalid API key")
        }
    }
}

/// Serves a scripted sequence of completions so the fetch-tool round trip can
/// be tested without a network. One response asks for a tool call; the next is
/// the model's final answer after the tool result is appended.
final class QueueStubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var responses: [(status: Int, body: String)] = []
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) private static var nextResponse = 0

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QueueStubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func reset(to responses: [(status: Int, body: String)]) {
        Self.responses = responses
        Self.requests = []
        Self.nextResponse = 0
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let index = Self.nextResponse
        Self.nextResponse += 1
        guard index < Self.responses.count,
              let url = request.url,
              let http = HTTPURLResponse(url: url,
                                         statusCode: Self.responses[index].status,
                                         httpVersion: "HTTP/1.1",
                                         headerFields: ["Content-Type": "text/event-stream"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.responses[index].body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Records a sendable callback from the streaming client without a data race.
final class CallbackFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    var isRaised: Bool {
        lock.lock()
        defer { lock.unlock() }
        return raised
    }

    func raise() {
        lock.lock()
        raised = true
        lock.unlock()
    }
}

@Suite("Fetch tool streaming", .serialized)
struct LLMFetchToolTests {

    private let allowedURL = "https://example.com/page"

    private func request(fetchToolEnabled: Bool = true,
                         onToolsRejected: (@Sendable () -> Void)? = nil) -> LLMClient.Request {
        LLMClient.Request(
            model: "test-model",
            baseURL: "https://api.openai.com/v1",
            apiKey: "secret",
            system: "Use fetch_url for the listed page.",
            turns: [.init(role: "user", content: "What does the page say?")],
            fetchableURLs: [allowedURL],
            fetchToolEnabled: fetchToolEnabled,
            fetcher: LLMClient.URLFetcher { url, _ in
                "Fetched \(url.absoluteString): The page says hello."
            },
            onToolsRejected: onToolsRejected
        )
    }

    private func sse(_ lines: String) -> String { lines }

    private func body(at index: Int) throws -> [String: Any] {
        let request = QueueStubURLProtocol.requests[index]
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
        }
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("a tool call fetches the page and the final answer still streams")
    func fetchesThenStreamsAnswer() async throws {
        QueueStubURLProtocol.reset(to: [
            (200, sse(#"""
            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"fetch_url","arguments":"{\"url\":\"https://example.com/page\"}"}}]}}]}

            data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

            data: [DONE]

            """#)),
            (200, sse(#"""
            data: {"choices":[{"delta":{"content":"It says hello."}}]}

            data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

            data: [DONE]

            """#))
        ])
        defer { QueueStubURLProtocol.reset(to: []) }

        var text = ""
        for try await chunk in LLMClient.stream(request(), session: QueueStubURLProtocol.makeSession()) {
            text += chunk
        }

        #expect(text == "It says hello.")
        #expect(QueueStubURLProtocol.requests.count == 2)

        let secondBody = try body(at: 1)
        let messages = try #require(secondBody["messages"] as? [[String: Any]])
        let toolMessage = try #require(messages.last)
        #expect(toolMessage["role"] as? String == "tool")
        #expect(toolMessage["tool_call_id"] as? String == "call_1")
        #expect((toolMessage["content"] as? String)?.contains("The page says hello.") == true)
        #expect((secondBody["tools"] as? [[String: Any]])?.isEmpty == false)
    }

    @Test("a URL outside the allowlist is refused without fetching")
    func refusesOutsideURL() async throws {
        let request = LLMClient.Request(
            model: "test-model",
            baseURL: "https://api.openai.com/v1",
            apiKey: "secret",
            system: "Use fetch_url for the listed page.",
            turns: [.init(role: "user", content: "Fetch another site")],
            fetchableURLs: [allowedURL],
            fetcher: LLMClient.URLFetcher { _, _ in "should not happen" }
        )
        QueueStubURLProtocol.reset(to: [
            (200, sse(#"""
            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_2","type":"function","function":{"name":"fetch_url","arguments":"{\"url\":\"https://elsewhere.example/secret\"}"}}]}}]}

            data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

            data: [DONE]

            """#)),
            (200, sse(#"""
            data: {"choices":[{"delta":{"content":"I can only use the group's browser tabs."}}]}

            data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

            data: [DONE]

            """#))
        ])
        defer { QueueStubURLProtocol.reset(to: []) }

        var text = ""
        for try await chunk in LLMClient.stream(request, session: QueueStubURLProtocol.makeSession()) {
            text += chunk
        }

        #expect(text == "I can only use the group's browser tabs.")
        let messages = try #require(try body(at: 1)["messages"] as? [[String: Any]])
        #expect((messages.last?["content"] as? String)?.contains("not one of this group") == true)
    }

    @Test("turning the tool off never advertises it")
    func toolOffOmitsTools() async throws {
        QueueStubURLProtocol.reset(to: [
            (200, sse(#"""
            data: {"choices":[{"delta":{"content":"No tools needed."}}]}

            data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

            data: [DONE]

            """#))
        ])
        defer { QueueStubURLProtocol.reset(to: []) }

        var text = ""
        for try await chunk in LLMClient.stream(request(fetchToolEnabled: false),
                                                session: QueueStubURLProtocol.makeSession()) {
            text += chunk
        }

        #expect(text == "No tools needed.")
        let sent = try body(at: 0)
        #expect(sent["tools"] == nil)
    }

    @Test("a rejected tool request retries without tools and reports it")
    func retriesWithoutTools() async throws {
        QueueStubURLProtocol.reset(to: [
            (400, #"{"error":{"message":"This model does not support tools."}}"#),
            (200, sse(#"""
            data: {"choices":[{"delta":{"content":"Plain answer."}}]}

            data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

            data: [DONE]

            """#))
        ])
        defer { QueueStubURLProtocol.reset(to: []) }
        let rejected = CallbackFlag()

        var text = ""
        for try await chunk in LLMClient.stream(
            request(onToolsRejected: { rejected.raise() }),
            session: QueueStubURLProtocol.makeSession()
        ) {
            text += chunk
        }

        #expect(text == "Plain answer.")
        #expect(rejected.isRaised)
        #expect(QueueStubURLProtocol.requests.count == 2)
        let firstBody = try body(at: 0)
        let retryBody = try body(at: 1)
        #expect(firstBody["tools"] != nil)
        #expect(retryBody["tools"] == nil)
    }
}
