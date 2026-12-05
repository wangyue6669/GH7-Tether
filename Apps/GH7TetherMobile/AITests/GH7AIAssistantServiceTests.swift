import Foundation
import XCTest
@testable import GH7MobileAI

final class GH7AIAssistantServiceTests: XCTestCase {
    private actor Transport: GH7AIHTTPTransport {
        var request: URLRequest?
        let reply: [String: Any]
        let delay: Bool

        init(reply: [String: Any] = [:], delay: Bool = false) {
            self.reply = reply
            self.delay = delay
        }

        func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
            self.request = request
            if delay { try await Task.sleep(for: .seconds(30)) }
            return (try JSONSerialization.data(withJSONObject: reply), 200)
        }
    }

    private actor ScriptedTransport: GH7AIHTTPTransport {
        var requests: [URLRequest] = []
        private var replies: [(data: Data, status: Int)]

        init(_ replies: [(Data, Int)]) { self.replies = replies }

        func send(_ request: URLRequest) throws -> (data: Data, status: Int) {
            requests.append(request)
            guard !replies.isEmpty else { throw GH7AIError.unavailable }
            return replies.removeFirst()
        }
    }

    private let text = #"{"items":[]}"#

    func testDiagnosisRetriesTransientProxyStatusesOnce() async throws {
        let ok = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text]]]])
        for status in [500, 502, 503] {
            let transport = ScriptedTransport([(Data(), status), (ok, 200)])
            let service = GH7AIAssistantService(transport: transport, retryDelay: {})
            let result = try await service.diagnose(configuration: .init(backend: .openAICompatible, model: "vision"),
                key: "fake-key", prompt: "JSON", jpeg: Data(), allowedValues: [:])
            XCTAssertEqual(result.items, [])
            let requests = await transport.requests
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(requests.first?.httpBody, requests.last?.httpBody)
        }
    }

    func testCancellingDuringProxyBackoffDoesNotRetry() async throws {
        let transport = ScriptedTransport([(Data(), 503), (Data(), 200)])
        let (started, signal) = AsyncStream<Void>.makeStream()
        let service = GH7AIAssistantService(transport: transport, retryDelay: {
            signal.yield(())
            try await Task.sleep(for: .seconds(30))
        })
        let task = Task {
            try await service.diagnose(configuration: .init(backend: .openAICompatible, model: "vision"),
                key: "fake-key", prompt: "JSON", jpeg: Data(), allowedValues: [:])
        }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testDiagnosisSurfacesSecondGatewayFailureWithoutAnotherRequest() async throws {
        for code in [400, 503] {
            let reply = Data(#"{"error":{"message":"中转不可用 Bearer sample-secret"}}"#.utf8)
            let transport = ScriptedTransport([(Data(), 502), (reply, code)])
            do {
                _ = try await GH7AIAssistantService(transport: transport, retryDelay: {}).diagnose(
                    configuration: .init(backend: .openAICompatible, model: "vision"),
                    key: "sample-secret", prompt: "JSON", jpeg: Data(), allowedValues: [:])
                XCTFail("gateway failure was swallowed")
            } catch let error as GH7AIError {
                guard case .httpStatus(let status, let detail) = error else { return XCTFail("Unexpected \(error)") }
                XCTAssertEqual(status, code)
                XCTAssertTrue(detail?.contains("中转不可用") == true)
                XCTAssertFalse(detail?.contains("sample-secret") == true)
            }
            let requests = await transport.requests
            XCTAssertEqual(requests.count, 2)
        }
    }

    func testGeminiUsesInlineJPEGAndJSONResponseMIME() async throws {
        let transport = Transport(reply: ["candidates": [["content": ["parts": [["text": text]]]]]])
        let (request, body) = try await capture(transport, configuration: .init(), key: "gemini-key")
        XCTAssertEqual(request.url?.host, "generativelanguage.googleapis.com")
        XCTAssertEqual(request.url?.path, "/v1beta/models/gemini-2.5-flash:generateContent")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "gemini-key")
        XCTAssertEqual((body["generationConfig"] as? [String: String])?["responseMimeType"], "application/json")
        let parts = (body["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]]
        XCTAssertEqual((parts?.last?["inlineData"] as? [String: String])?["data"], "/9g=")
        XCTAssertNil(request.url?.query)
    }

    func testOpenAICompatibleUsesConfiguredEndpointAndDataURI() async throws {
        let transport = Transport(reply: ["choices": [["message": ["content": text]]]])
        let (request, body) = try await capture(transport,
            configuration: .init(backend: .openAICompatible, model: "vision", baseURL: "https://example.invalid/v1/"), key: "secret")
        XCTAssertEqual(request.url?.absoluteString, "https://example.invalid/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        let content = (body["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]]
        XCTAssertEqual((content?.last?["image_url"] as? [String: String])?["url"], "data:image/jpeg;base64,/9g=")
        XCTAssertEqual((body["response_format"] as? [String: String])?["type"], "json_object")
    }

    func testOpenAICompatibleAuthorizesLoopbackHTTPAndRejectsRemoteHTTP() async throws {
        for host in ["127.0.0.1", "localhost", "[::1]"] {
            let transport = Transport(reply: ["choices": [["message": ["content": text]]]])
            let (request, _) = try await capture(transport,
                configuration: .init(backend: .openAICompatible, model: "vision", baseURL: "http://\(host):8317/v1"),
                key: "fake-proxy-key")
            let destination = host == "localhost" ? "127.0.0.1" : host
            XCTAssertEqual(request.url?.absoluteString, "http://\(destination):8317/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fake-proxy-key")
        }
        let transport = Transport()
        do {
            try await GH7AIAssistantService(transport: transport).testConnection(configuration:
                .init(backend: .openAICompatible, model: "vision", baseURL: "http://example.com/v1"), key: "fake")
            XCTFail("Remote plaintext HTTP must be rejected")
        } catch let error as GH7AIError {
            XCTAssertEqual(error, .invalidEndpoint)
        }
        let request = await transport.request
        XCTAssertNil(request)
    }

    func testProxyRetries400And422WithoutResponseFormatAndParsesFencedJSON() async throws {
        let envelope = ["choices": [["message": ["content": "```json\n\(text)\n```"]]]]
        let ok = try JSONSerialization.data(withJSONObject: envelope)
        for status in [400, 422] {
            let transport = ScriptedTransport([(Data("unsupported response_format".utf8), status), (ok, 200)])
            let result = try await GH7AIAssistantService(transport: transport).diagnose(configuration:
                .init(backend: .openAICompatible, model: "vision", baseURL: "http://127.0.0.1:8317/v1"),
                key: "fake-key", prompt: "return JSON", jpeg: Data([0xff, 0xd8]), allowedValues: [:])
            XCTAssertTrue(result.items.isEmpty)
            let requests = await transport.requests
            XCTAssertEqual(requests.count, 2)
            var first = try decode(try XCTUnwrap(requests.first))
            let second = try decode(try XCTUnwrap(requests.last))
            XCTAssertEqual(first.removeValue(forKey: "response_format") as? [String: String], ["type": "json_object"])
            XCTAssertNil(second["response_format"])
            XCTAssertEqual(try JSONSerialization.data(withJSONObject: first, options: .sortedKeys),
                           try JSONSerialization.data(withJSONObject: second, options: .sortedKeys))
            XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer fake-key", "Bearer fake-key"])
        }
    }

    func testRetryStopsAfterOneFailureAndRedactsCredentialAndServerTokens() async throws {
        let key = "fake-exact-key"
        let body = Data(#"{"error":{"message":"模型不存在\nBearer abc.def.ghi api_key=secret-proxy-key fake-exact-key"}}"#.utf8)
        let transport = ScriptedTransport([(Data(), 400), (body, 422)])
        do {
            try await GH7AIAssistantService(transport: transport).testConnection(configuration:
                .init(backend: .openAICompatible, model: "vision"), key: key)
            XCTFail("Repeated HTTP failure must reach the UI")
        } catch let error as GH7AIError {
            let message = error.localizedDescription
            XCTAssertTrue(message.hasPrefix("模型不存在"))
            for hidden in [key, "abc.def.ghi", "secret-proxy-key", "\n"] { XCTAssertFalse(message.contains(hidden)) }
        }
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 2)
    }

    func testNonRetryableStatusSurfacesBoundedPlainText() async throws {
        let response = "余额不足\n" + String(repeating: "请检查账户。", count: 90)
        let transport = ScriptedTransport([(Data(response.utf8), 429)])
        do {
            try await GH7AIAssistantService(transport: transport).testConnection(configuration:
                .init(backend: .openAICompatible, model: "vision"), key: "sample-key")
            XCTFail("HTTP 429 succeeded")
        } catch let error as GH7AIError {
            let sanitized = String(response.replacingOccurrences(of: "\n", with: " ").prefix(80))
            XCTAssertEqual(error, .httpStatus(429, detail: sanitized))
        }
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testLocalOllamaAndLMStudioNeverAttachCredentials() async throws {
        let ollama = Transport(reply: ["message": ["content": text]])
        let (request, body) = try await capture(ollama, configuration: .init(backend: .localLoopback, model: "vision",
            baseURL: "http://localhost:11434/api/chat"), key: "unused")
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/api/chat")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let message = (body["messages"] as? [[String: Any]])?.first
        XCTAssertEqual(message?["images"] as? [String], ["/9g="])
        XCTAssertEqual(body["stream"] as? Bool, false)

        let studio = Transport(reply: ["choices": [["message": ["content": text]]]])
        let (ipv6, _) = try await capture(studio, configuration: .init(backend: .localLoopback, model: "vision",
            baseURL: "http://[::1]:1234/v1/chat/completions"), key: "unused")
        XCTAssertEqual(ipv6.url?.absoluteString, "http://[::1]:1234/v1/chat/completions")
        XCTAssertNil(ipv6.value(forHTTPHeaderField: "Authorization"))
    }

    func testRejectsPublicLocalEndpointAndUserInfoBeforeTransport() async throws {
        let transport = Transport()
        let service = GH7AIAssistantService(transport: transport)
        for url in ["http://198.51.100.5:11434/api/chat", "http://localhost.example.invalid/api/chat",
                    "http://127.0.0.1@example.invalid/api/chat", "http://example.invalid@localhost/api/chat",
                    "http://127.0.0.2/api/chat", "http://127.0.0.1:11434/api/chat?token=secret"] {
            do {
                try await service.testConnection(configuration: .init(backend: .localLoopback, model: "vision", baseURL: url), key: nil)
                XCTFail("accepted \(url)")
            } catch let error as GH7AIError {
                XCTAssertEqual(error, .invalidEndpoint)
            }
        }
        let request = await transport.request
        XCTAssertNil(request)
    }

    func testLANLocalServiceAcceptsPrivateIPv4AndMDNSWithoutCredentials() async throws {
        let config = GH7AIConfiguration(backend: .localLoopback, model: "vision",
                                        baseURL: "http://192.168.1.5:11434/api/chat")
        let transport = Transport(reply: ["message": ["content": "{\"items\":[]}" ]])
        let (request, _) = try await capture(transport, configuration: config, key: "must-not-be-sent")
        XCTAssertEqual(request.url?.absoluteString, config.baseURL)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNoThrow(try GH7AIAssistantService.validate(.init(backend: .localLoopback, model: "vision",
                                                                baseURL: "http://studio.local:1234/v1")))
        XCTAssertThrowsError(try GH7AIAssistantService.validate(.init(backend: .openAICompatible, model: "vision",
                                                                     baseURL: "http://192.168.1.5:11434/v1")))
    }

    func testCredentialsStayScopedToTheConfiguredCloudEndpoint() throws {
        let base = GH7AIConfiguration(backend: .openAICompatible, model: "vision", baseURL: "https://example.invalid/v1")
        var changed = base
        changed.baseURL = "https://example.invalid/v1/chat/completions"
        XCTAssertEqual(try GH7AIAssistantService.credentialAccount(for: base), try GH7AIAssistantService.credentialAccount(for: changed))
        changed.baseURL = "https://other.invalid/v1"
        XCTAssertNotEqual(try GH7AIAssistantService.credentialAccount(for: base), try GH7AIAssistantService.credentialAccount(for: changed))
        XCTAssertNil(try GH7AIAssistantService.credentialAccount(for: .init(backend: .localLoopback)))
    }

    func testCancelInFlightAndConnectionTestWithoutImage() async throws {
        let transport = Transport(delay: true)
        let task = Task {
            try await GH7AIAssistantService(transport: transport).testConnection(configuration: .init(), key: "secret")
        }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(2)
        while await transport.request == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        let recorded = await transport.request
        let request = try XCTUnwrap(recorded)
        XCTAssertFalse(String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self).contains("inlineData"))
        task.cancel()
        do { try await task.value; XCTFail("cancelled request succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(GH7AIAudit.snapshot.requests, 0)
        XCTAssertEqual(GH7AIAudit.snapshot.keychainAccesses, 0)
    }

    private func decode(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func capture(_ transport: Transport, configuration: GH7AIConfiguration, key: String?) async throws
        -> (URLRequest, [String: Any]) {
        let result = try await GH7AIAssistantService(transport: transport).diagnose(configuration: configuration,
            key: key, prompt: "check frame", jpeg: Data([0xff, 0xd8]), allowedValues: [:])
        XCTAssertEqual(result.items, [])
        let captured = await transport.request
        let request = try XCTUnwrap(captured)
        return (request, try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]))
    }
}
