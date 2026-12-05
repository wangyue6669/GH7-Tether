import Foundation

public enum GH7AIBackendKind: String, CaseIterable, Identifiable, Sendable {
    case gemini, openAICompatible, localLoopback
    public var id: Self { self }
    public var title: String {
        switch self {
        case .gemini: return "Gemini"
        case .openAICompatible: return "OpenAI 兼容"
        case .localLoopback: return "本地服务（Ollama / LM Studio）"
        }
    }

    public var defaultModel: String { self == .gemini ? "gemini-2.5-flash" : "" }
    public var defaultImageModel: String? { self == .gemini ? "gemini-2.5-flash-image" : nil }
    public var defaultBaseURL: String {
        switch self {
        case .gemini: return ""
        case .openAICompatible: return "https://api.openai.com/v1"
        case .localLoopback: return "http://127.0.0.1:11434/api/chat"
        }
    }
}

public struct GH7AIConfiguration: Equatable, Sendable {
    public var backend: GH7AIBackendKind
    public var model: String
    public var baseURL: String
    public var imageModel: String?

    public init(backend: GH7AIBackendKind = .gemini, model: String? = nil, baseURL: String? = nil, imageModel: String? = nil) {
        self.backend = backend
        self.model = model ?? backend.defaultModel
        self.baseURL = baseURL ?? backend.defaultBaseURL
        self.imageModel = imageModel ?? backend.defaultImageModel
    }
}

public enum GH7AIError: LocalizedError, Equatable {
    case invalidEndpoint, missingModel, missingKey, keychain, frameEncoding, invalidResponse
    case missingImageModel, imagePreviewUnsupported, imageTooLarge
    case httpStatus(Int, detail: String? = nil), network, unavailable, staleAdjustment, unconfirmedWrite

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "请检查服务地址。远程服务需要 HTTPS，本地服务可使用本机或局域网地址。"
        case .missingModel: return "请填写有效的模型名称。"
        case .missingKey: return "请先在设置中保存 API Key。"
        case .keychain: return "无法访问 AI 副导的钥匙串项目。"
        case .frameEncoding: return "暂时无法读取当前画面，请重试。"
        case .invalidResponse: return "模型未返回可用结果，请重试或更换模型。"
        case .missingImageModel: return "请先在 AI 设置中填写生图模型名"
        case .imagePreviewUnsupported: return "效果预演需要支持图生图的云端服务或本机兼容接口"
        case .imageTooLarge: return "预演图超过大小限制，请换用较小输出规格的生图模型。"
        case .httpStatus(let status, let detail):
            let advice: String
            switch status {
            case 401, 403: advice = "模型服务拒绝访问，请检查密钥和权限。"
            case 404: advice = "找不到此模型，请检查模型名称和服务地址。"
            case 429: advice = "请求太频繁或额度不足，请稍后再试。"
            case 500...599: advice = "模型服务暂时不可用，请稍后再试。"
            default: advice = "模型服务无法处理此请求，请检查设置。"
            }
            guard let detail, detail.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) else { return advice }
            return detail
        case .network: return "无法连接模型服务，请检查服务地址与运行状态。"
        case .unavailable: return "当前无法调整这项相机设置。"
        case .staleAdjustment: return "相机参数或可用档位已改变，请重新诊断。"
        case .unconfirmedWrite: return "相机尚未确认新设置，请刷新后核对。"
        }
    }
}

public protocol GH7AIHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int)
}

public enum GH7AIAudit {
    public struct Counts: Equatable, Sendable {
        public fileprivate(set) var requests = 0
        public fileprivate(set) var keychainAccesses = 0
    }

    private static let lock = NSLock()
    private static var counts = Counts()
    public static var snapshot: Counts { lock.withLock { counts } }
    static func request() { lock.withLock { counts.requests += 1 } }
    static func keychainAccess() { lock.withLock { counts.keychainAccesses += 1 } }
}

private typealias GH7AIHTTPReply = (data: Data, status: Int)

private final class GH7AIHTTPCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // URLSession invokes the delegate on its serial delegate queue.
    private let result: AsyncThrowingStream<GH7AIHTTPReply, Error>.Continuation
    private let limit: Int
    private let sizeError: GH7AIError
    private var body = Data()

    init(result: AsyncThrowingStream<GH7AIHTTPReply, Error>.Continuation, limit: Int, sizeError: GH7AIError) {
        self.result = result
        self.limit = limit
        self.sizeError = sizeError
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if response.expectedContentLength > Int64(limit) {
            result.finish(throwing: sizeError)
            completionHandler(.cancel)
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= limit - body.count else {
            result.finish(throwing: sizeError)
            dataTask.cancel()
            return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            result.finish(throwing: error)
        } else if let response = task.response as? HTTPURLResponse {
            result.yield((body, response.statusCode))
            result.finish()
        } else {
            result.finish(throwing: GH7AIError.invalidResponse)
        }
    }
}

public struct GH7AIURLSessionTransport: GH7AIHTTPTransport {
    private let maximumResponseBytes: Int
    private let imagePreview: Bool

    public init() { self.init(maximumResponseBytes: 1_048_576, imagePreview: false) }

    init(maximumResponseBytes: Int, imagePreview: Bool) {
        self.maximumResponseBytes = maximumResponseBytes
        self.imagePreview = imagePreview
    }

    public func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = imagePreview ? 60 : 30
        config.timeoutIntervalForResource = imagePreview ? 60 : 45
        config.httpShouldSetCookies = false
        if let host = request.url?.host, GH7AIAssistantService.isLocalHost(host) {
            config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                                                "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
        }
        let (replies, result) = AsyncThrowingStream<GH7AIHTTPReply, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let collector = GH7AIHTTPCollector(result: result, limit: maximumResponseBytes,
                                           sizeError: imagePreview ? .imageTooLarge : .invalidResponse)
        let session = URLSession(configuration: config, delegate: collector, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        GH7AIAudit.request()
        session.dataTask(with: request).resume()
        var iterator = replies.makeAsyncIterator()
        let reply = try await iterator.next()
        try Task.checkCancellation()
        guard let reply else { throw GH7AIError.invalidResponse }
        return reply
    }
}

public struct GH7AIAssistantService: Sendable {
    private let transport: any GH7AIHTTPTransport
    private let retryDelay: @Sendable () async throws -> Void

    public init(transport: any GH7AIHTTPTransport = GH7AIURLSessionTransport(),
                retryDelay: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(600)) }) {
        self.transport = transport
        self.retryDelay = retryDelay
    }

    public func diagnose(configuration: GH7AIConfiguration, key: String?, prompt: String, jpeg: Data,
                         allowedValues: [GH7AIParameter: [UInt32]]) async throws -> GH7AIDiagnosisResult {
        let content = try await complete(configuration: configuration, key: key, prompt: prompt, jpeg: jpeg,
                                         retryTransientFailure: true)
        return try GH7AIResponseParser.parse(content, allowedValues: allowedValues)
    }

    public func testConnection(configuration: GH7AIConfiguration, key: String?) async throws {
        let content = try await complete(configuration: configuration, key: key,
            prompt: "Reply with the JSON object {\"ok\":true}.", jpeg: nil, retryTransientFailure: true)
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw GH7AIError.invalidResponse }
    }

    public static func validate(_ configuration: GH7AIConfiguration) throws {
        _ = try endpoint(configuration)
    }

    static func credentialAccount(for configuration: GH7AIConfiguration) throws -> String? {
        switch configuration.backend {
        case .gemini: return configuration.backend.rawValue
        case .localLoopback: return nil
        case .openAICompatible:
            return configuration.backend.rawValue + "|" + (try compatibleEndpoint(configuration, imageEdit: false).0.absoluteString)
        }
    }

    private enum WireFormat { case gemini, chatCompletions, ollama }

    static func isLoopback(_ host: String) -> Bool {
        ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host.lowercased())
    }

    static func isLocalHost(_ host: String) -> Bool {
        if isLoopback(host) { return true }
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if name.hasSuffix(".local") { return true }
        let components = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = components.compactMap { component -> UInt8? in
            guard component.utf8.allSatisfy({ (48...57).contains($0) }),
                  let byte = UInt8(component), String(byte) == component else { return nil }
            return byte
        }
        guard components.count == 4, octets.count == 4 else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168)
    }

    private static func endpoint(_ configuration: GH7AIConfiguration) throws -> (URL, WireFormat) {
        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, model.utf8.count <= 160 else { throw GH7AIError.missingModel }
        if configuration.backend == .gemini { return (try geminiEndpoint(model), .gemini) }
        return try compatibleEndpoint(configuration, imageEdit: false)
    }

    static func geminiEndpoint(_ model: String) throws -> URL {
        guard model.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || [45, 46, 95].contains($0) }),
            let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")
            else { throw GH7AIError.missingModel }
        return url
    }

    static func imageEditEndpoint(_ configuration: GH7AIConfiguration) throws -> URL {
        try compatibleEndpoint(configuration, imageEdit: true).0
    }

    private static func compatibleEndpoint(_ configuration: GH7AIConfiguration, imageEdit: Bool) throws -> (URL, WireFormat) {
        guard var parts = URLComponents(string: configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
            else { throw GH7AIError.invalidEndpoint }
        let localService = configuration.backend == .localLoopback
        guard localService
            ? (["http", "https"].contains(scheme) && isLocalHost(host))
            : (scheme == "https" || (scheme == "http" && isLoopback(host)))
            else { throw GH7AIError.invalidEndpoint }
        // Avoid the resolver and system proxy for private inference.
        if localService && host.lowercased() == "localhost" { parts.host = "127.0.0.1" }
        let path = String(parts.path.reversed().drop(while: { $0 == "/" }).reversed())
        let format: WireFormat = localService && path == "/api/chat" ? .ollama : .chatCompletions
        if localService {
            guard path == "/api/chat" || path == "/v1/chat/completions" || path == "/v1" || path.isEmpty
                else { throw GH7AIError.invalidEndpoint }
        }
        let completionSuffix = "/chat/completions"
        if imageEdit {
            guard format != .ollama else { throw GH7AIError.imagePreviewUnsupported }
            let prefix = path.hasSuffix(completionSuffix) ? String(path.dropLast(completionSuffix.count)) : path
            parts.path = prefix.hasSuffix("/images/edits") ? prefix : (prefix.isEmpty ? "/v1" : prefix) + "/images/edits"
        } else if format == .chatCompletions && !path.hasSuffix(completionSuffix) {
            parts.path = (path.isEmpty ? "/v1" : path) + completionSuffix
        } else {
            parts.path = path
        }
        guard let url = parts.url else { throw GH7AIError.invalidEndpoint }
        return (url, format)
    }

    private func complete(configuration: GH7AIConfiguration, key: String?, prompt: String, jpeg: Data?,
                          retryTransientFailure: Bool = false) async throws -> String {
        try Task.checkCancellation()
        let (url, format) = try Self.endpoint(configuration)
        let credential = try Self.credential(key, for: configuration.backend)
        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = jpeg?.base64EncodedString()
        var request = URLRequest(url: try Self.requestURL(url))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any]
        switch format {
        case .gemini:
            var parts: [[String: Any]] = [["text": prompt]]
            if let encoded { parts.append(["inlineData": ["mimeType": "image/jpeg", "data": encoded]]) }
            request.setValue(credential, forHTTPHeaderField: "x-goog-api-key")
            payload = ["contents": [["parts": parts]], "generationConfig": ["responseMimeType": "application/json"]]
        case .chatCompletions:
            var content: [[String: Any]] = [["type": "text", "text": prompt]]
            if let encoded {
                content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(encoded)"]])
            }
            if let credential { request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization") }
            payload = ["model": model, "messages": [["role": "user", "content": content]],
                       "response_format": ["type": "json_object"]]
        case .ollama:
            var user: [String: Any] = ["role": "user", "content": prompt]
            if let encoded { user["images"] = [encoded] }
            payload = ["model": model, "messages": [user], "format": "json", "stream": false]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        var retriedGateway = false
        var response: (data: Data, status: Int)
        while true {
            response = try await Self.send(request, through: transport)
            if retryTransientFailure, !retriedGateway, Self.isTransientProxyStatus(response.status) {
                retriedGateway = true
                try Task.checkCancellation()
                try await retryDelay()
            } else if !retriedGateway, format == .chatCompletions, [400, 422].contains(response.status),
                      payload.removeValue(forKey: "response_format") != nil {
                request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            } else {
                break
            }
        }
        guard (200...299).contains(response.status) else {
            throw GH7AIError.httpStatus(response.status, detail: Self.errorDetail(response.data, credential: credential))
        }
        guard response.data.count <= 1_048_576,
              let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any]
            else { throw GH7AIError.invalidResponse }
        let content: String?
        switch format {
        case .gemini:
            let candidate = (object["candidates"] as? [[String: Any]])?.first
            let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
            content = parts?.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        case .chatCompletions:
            let choice = (object["choices"] as? [[String: Any]])?.first
            content = (choice?["message"] as? [String: Any])?["content"] as? String
        case .ollama:
            content = (object["message"] as? [String: Any])?["content"] as? String
        }
        guard let content, !content.isEmpty else { throw GH7AIError.invalidResponse }
        return content
    }

    static func isTransientProxyStatus(_ status: Int) -> Bool {
        status == 500 || status == 502 || status == 503
    }

    static func credential(_ key: String?, for backend: GH7AIBackendKind) throws -> String? {
        if backend == .localLoopback { return nil }
        guard let credential = key?.trimmingCharacters(in: .whitespacesAndNewlines),
              !credential.isEmpty, !credential.contains(where: \.isNewline) else { throw GH7AIError.missingKey }
        return credential
    }

    static func requestURL(_ url: URL) throws -> URL {
        var destination = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if destination?.scheme?.lowercased() == "http", destination?.host?.lowercased() == "localhost" {
            // Keep the saved endpoint identity while sending HTTP to the numeric loopback address.
            destination?.host = "127.0.0.1"
        }
        guard let result = destination?.url else { throw GH7AIError.invalidEndpoint }
        return result
    }

    static func send(_ request: URLRequest, through transport: any GH7AIHTTPTransport) async throws -> (data: Data, status: Int) {
        try Task.checkCancellation()
        do {
            let response = try await transport.send(request)
            try Task.checkCancellation()
            return response
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || error is GH7AIError { throw error }
            throw GH7AIError.network
        }
    }

    static func errorDetail(_ data: Data, credential: String?) -> String? {
        guard data.count <= 65_536, let body = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let message: String
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let error = json["error"] as? [String: Any], let detail = error["message"] as? String else { return nil }
            message = detail
        } else {
            guard !trimmed.hasPrefix("<") else { return nil }
            message = trimmed
        }

        let redacted = "[已隐藏]"
        var clean = String(message.unicodeScalars.filter { $0.properties.generalCategory != .format })
            .components(separatedBy: .controlCharacters).joined(separator: " ")
        if let credential, !credential.isEmpty {
            clean = clean.replacingOccurrences(of: credential, with: redacted)
            if let encoded = credential.addingPercentEncoding(withAllowedCharacters: .alphanumerics), encoded != credential {
                clean = clean.replacingOccurrences(of: encoded, with: redacted, options: .caseInsensitive)
            }
        }
        for pattern in [
            #"(?i)\bbearer[\s:]+[A-Za-z0-9._~+/=-]+"#,
            #"(?i)(\b(?:api[-_ ]?key|access[-_ ]?token|refresh[-_ ]?token|token|secret|password)["']?\s*[:=]\s*["']?)[^\s"'&,;<>]+"#,
            #"\b(?:sk|rk|pk)-[A-Za-z0-9_-]{6,}|\bAIza[A-Za-z0-9_-]{12,}|\beyJ[A-Za-z0-9_.-]{16,}|[A-Za-z0-9_+/=-]{32,}"#
        ] {
            clean = clean.replacingOccurrences(of: pattern, with: redacted, options: .regularExpression)
        }
        let sanitized = clean.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !sanitized.isEmpty else { return nil }
        return String(sanitized.prefix(80))
    }

}
