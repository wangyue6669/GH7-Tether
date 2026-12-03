import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import GH7MacControlKit

final class GH7AIImagePreviewServiceTests: XCTestCase {
    private actor Transport: GH7AIHTTPTransport {
        private(set) var requests: [URLRequest] = []
        let reply: Data
        let status: Int
        let delay: Bool
        let rejectedFirstStatus: Int?
        private(set) var cancelled = false

        init(reply: Data = Data(), status: Int = 200, delay: Bool = false, rejectedFirstStatus: Int? = nil) {
            self.reply = reply
            self.status = status
            self.delay = delay
            self.rejectedFirstStatus = rejectedFirstStatus
        }

        func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
            requests.append(request)
            if requests.count == 1, let rejectedFirstStatus { return (Data(), rejectedFirstStatus) }
            if delay {
                do { try await Task.sleep(for: .seconds(60)) }
                catch { cancelled = true; throw error }
            }
            return (reply, status)
        }
    }

    func testOpenAIProxyMultipartScalesJPEGAndDecodesPNG() async throws {
        let png = try makePNG()
        let transport = Transport(reply: try envelope(["data": [["b64_json": png.base64EncodedString()]]]))
        let input = try makeFrame(width: 1536, height: 864)
        let result = try await GH7AIImagePreviewService(transport: transport).render(configuration:
            .init(backend: .openAICompatible, model: "diagnosis", baseURL: "http://127.0.0.1:8317/v1",
                  imageModel: "gpt-image-2.5-flare"), key: "fake-proxy-key", frame: input, preset: .productBRoll)
        XCTAssertEqual(result.width, 32)
        XCTAssertEqual(result.height, 18)
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:8317/v1/images/edits")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.timeoutInterval, 60)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fake-proxy-key")
        let type = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertTrue(type.hasPrefix("multipart/form-data; boundary="))
        let boundary = try XCTUnwrap(type.components(separatedBy: "boundary=").last)
        let body = try XCTUnwrap(request.httpBody)
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"model\"\r\n\r\ngpt-image-2.5-flare\r\n"))
        XCTAssertTrue(text.contains("name=\"prompt\""))
        XCTAssertTrue(text.contains("保留暗调"))
        XCTAssertTrue(text.contains("画幅和全部文字不变"))
        XCTAssertTrue(text.contains("name=\"quality\"\r\n\r\nlow\r\n"))
        XCTAssertTrue(text.contains("name=\"output_format\"\r\n\r\njpeg\r\n"))
        XCTAssertTrue(text.hasSuffix("\r\n--\(boundary)--\r\n"))
        let header = Data("name=\"image\"; filename=\"frame.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        let offset = try XCTUnwrap(body.range(of: header)).upperBound
        let end = body.count - Data("\r\n--\(boundary)--\r\n".utf8).count
        let jpeg = body.subdata(in: offset..<end)
        XCTAssertEqual(jpeg.prefix(2), Data([0xff, 0xd8]))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 640)
        XCTAssertEqual(image.height, 360)
    }

    func testMultipartRetriesWithoutOptionalFieldsOn400And422() async throws {
        let png = try makePNG()
        let reply = try envelope(["data": [["b64_json": png.base64EncodedString()]]])
        for status in [400, 422] {
            let transport = Transport(reply: reply, rejectedFirstStatus: status)
            let preview = try await GH7AIImagePreviewService(transport: transport).render(configuration:
                .init(backend: .openAICompatible, imageModel: "fixture"), key: "mock", frame: makeFrame(), preset: .general)
            XCTAssertEqual(preview.width, 32)
            let requests = await transport.requests
            XCTAssertEqual(requests.count, 2)
            let bodies = requests.compactMap { $0.httpBody }.map { String(decoding: $0, as: UTF8.self) }
            for name in ["quality", "output_format"] {
                XCTAssertTrue(bodies.first?.contains("name=\"\(name)\"") == true)
                XCTAssertFalse(bodies.last?.contains("name=\"\(name)\"") == true)
            }
        }
    }

    func testImageGatewayRetries500502And503Once() async throws {
        let png = try makePNG()
        let payload = try envelope(["data": [["b64_json": png.base64EncodedString()]]])
        let input = try makeFrame()
        for status in [500, 502, 503] {
            let transport = Transport(reply: payload, rejectedFirstStatus: status)
            let service = GH7AIImagePreviewService(transport: transport, retryDelay: {})
            let image = try await service.render(configuration: .init(backend: .openAICompatible, imageModel: "preview"),
                                                  key: "mock", frame: input, preset: .productBRoll)
            XCTAssertEqual(image.height, 18)
            let requests = await transport.requests
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(requests.first?.httpBody, requests.last?.httpBody)
        }
    }

    func testCancellingBackoffPreventsImageRetry() async throws {
        let transport = Transport(rejectedFirstStatus: 503)
        let (waiting, signal) = AsyncStream<Void>.makeStream()
        let (release, completion) = AsyncStream<Void>.makeStream()
        defer { signal.finish(); completion.finish() }
        let service = GH7AIImagePreviewService(transport: transport, retryDelay: {
            signal.yield()
            var iterator = release.makeAsyncIterator()
            _ = await iterator.next()
        })
        let frame = try makeFrame()
        let task = Task {
            try await service.render(configuration: .init(backend: .openAICompatible, imageModel: "preview"),
                                     key: "mock", frame: frame, preset: .general)
        }
        defer { task.cancel() }
        var events = waiting.makeAsyncIterator()
        _ = await events.next()
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled render succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testDefaultGeminiPreviewRequiresCredentialBeforeTransport() async throws {
        let transport = Transport()
        do {
            _ = try await GH7AIImagePreviewService(transport: transport).render(configuration: .init(),
                key: nil, frame: makeFrame(), preset: .general)
            XCTFail("Gemini sent a preview without a key")
        } catch let error as GH7AIError { XCTAssertEqual(error, .missingKey) }
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testGeminiUsesImageOnlyAndFindsInlineImageAfterText() async throws {
        let png = try makePNG()
        let response: [String: Any] = ["candidates": [["content": ["parts": [
            ["text": "已处理"], ["inlineData": ["mimeType": "image/png", "data": png.base64EncodedString()]]
        ]]]]]
        let transport = Transport(reply: try envelope(response))
        let image = try await GH7AIImagePreviewService(transport: transport).render(configuration: .init(),
            key: "fake-gemini", frame: makeFrame(), preset: .talkingHead)
        XCTAssertEqual(image.width, 32)
        let requests = await transport.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-image:generateContent")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "fake-gemini")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(json["generationConfig"] as? [String: [String]], ["responseModalities": ["IMAGE"]])
        let parts = (json["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]]
        XCTAssertTrue((parts?.first?["text"] as? String)?.contains("眼神光") == true)
        XCTAssertEqual((parts?.last?["inlineData"] as? [String: String])?["mimeType"], "image/jpeg")
    }

    func testImageEndpointRejectsRemoteHTTPAndOllamaWithoutSending() async throws {
        let transport = Transport()
        let service = GH7AIImagePreviewService(transport: transport)
        let frame = try makeFrame()
        let cases: [(GH7AIConfiguration, GH7AIError)] = [
            (.init(backend: .openAICompatible, baseURL: "http://example.com/v1", imageModel: "image-model"), .invalidEndpoint),
            (.init(backend: .openAICompatible), .missingImageModel),
            (.init(backend: .localLoopback, imageModel: "model"), .imagePreviewUnsupported)
        ]
        for (configuration, expected) in cases {
            do {
                _ = try await service.render(configuration: configuration, key: "mock", frame: frame, preset: .general)
                XCTFail("Invalid image endpoint succeeded")
            } catch let error as GH7AIError { XCTAssertEqual(error, expected) }
        }
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testLoopbackAliasesAndChatSuffixMapToSameImagesRoute() throws {
        for (base, expected) in [
            ("http://localhost:8317/v1/chat/completions", "http://127.0.0.1:8317/v1/images/edits"),
            ("http://[::1]:8317/v1", "http://[::1]:8317/v1/images/edits")
        ] {
            let config = GH7AIConfiguration(backend: .openAICompatible, baseURL: base, imageModel: "image-model")
            let url = try GH7AIAssistantService.requestURL(GH7AIAssistantService.imageEditEndpoint(config))
            XCTAssertEqual(url.absoluteString, expected)
        }
    }

    func testImageErrorsAreRedactedAndLengthBounded() async throws {
        let secret = "fake-credential-for-image-test"
        let reply = try envelope(["error": ["message": "余额不足\nBearer \(secret) " + String(repeating: "请充值。", count: 90)]])
        let transport = Transport(reply: reply, status: 402)
        do {
            _ = try await GH7AIImagePreviewService(transport: transport).render(configuration:
                .init(backend: .openAICompatible, imageModel: "image-model"), key: secret, frame: makeFrame(), preset: .general)
            XCTFail("HTTP error succeeded")
        } catch let error as GH7AIError {
            guard case .httpStatus(402, let detail) = error else { return XCTFail("Unexpected error: \(error)") }
            let message = try XCTUnwrap(detail)
            XCTAssertTrue(message.hasPrefix("余额不足"))
            XCTAssertFalse(message.contains(secret))
            XCTAssertFalse(message.contains("\n"))
            XCTAssertLessThanOrEqual(message.count, 80)
        }
    }

    func testOversizeImageAndInvalidBase64AreRejected() throws {
        XCTAssertThrowsError(try GH7AIImagePreviewService.decodeImage("not!base64")) { XCTAssertEqual($0 as? GH7AIError, .invalidResponse) }
        // The base64 expansion check runs before allocating the decoded buffer.
        let oversize = String(repeating: "A", count: ((20 * 1024 * 1024 + 2) / 3) * 4 + 4)
        XCTAssertThrowsError(try GH7AIImagePreviewService.decodeImage(oversize)) { XCTAssertEqual($0 as? GH7AIError, .imageTooLarge) }
    }

    func testCancellationStopsInFlightImageRequest() async throws {
        let transport = Transport(delay: true)
        let frame = try makeFrame()
        let task = Task {
            try await GH7AIImagePreviewService(transport: transport).render(configuration:
                .init(backend: .openAICompatible, imageModel: "image-model"), key: "fake", frame: frame, preset: .general)
        }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(2)
        while await transport.requests.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled image generation succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        let cancelled = await transport.cancelled
        XCTAssertTrue(cancelled)
    }

    private func envelope(_ json: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: json)
    }

    private func makeFrame(width: Int = 32, height: Int = 18) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func makePNG() throws -> Data {
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try makeFrame(), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return bytes as Data
    }
}
