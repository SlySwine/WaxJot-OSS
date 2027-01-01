#if os(iOS) || os(macOS)
import Darwin
import Foundation

enum ReasoningEffort: String, Codable, Sendable, CaseIterable {
    case automatic, none, minimal, low, medium, high, xhigh, max

    static let audioChoices: [Self] = [.low, .medium, .high, .xhigh, .max]

    var label: String {
        switch self {
        case .automatic: "Model default"
        case .xhigh: "Extra high"
        default: rawValue.capitalized
        }
    }
}

protocol AstraSending: Sendable {
    func respond(instructions: String, prompt: String, audio: AstraAttachment?) async throws -> String
}

struct AstraAttachment: Sendable, CustomReflectable {
    let mimeType: String
    let data: Data
    var expires: Date? = nil
    var customMirror: Mirror { Mirror(self, children: ["byteCount": data.count]) }

    func requireCurrent(at date: Date = Date()) throws {
        if let expires, expires.timeIntervalSince(date) <= 0 { throw CancellationError() }
    }
}

/// One request, one credential, one destination. No automatic replay or billing fallback.
/// The caller checks plan scope and model availability, and bounds decoded clip duration.
struct AstraTransport: AstraSending, CustomStringConvertible, CustomReflectable {
    static let model = "gpt-6.3-astra"
    // The 50 MiB inline limit includes the media type prefix and Base64 expansion.
    static let maximumAudioBytes = 37 * 1_024 * 1_024
    static let maximumRelayClipBytes = 8 * 1_024 * 1_024
    static let maximumTextBytes = 2 * 1_024 * 1_024
    static let maximumOutputBytes = 1_024 * 1_024
    private static let api = URL(string: "https://api.openai.com/v1/responses")!

    private enum Route: Sendable {
        case relay(URL)
        case site(URL)
        case plan
        #if os(macOS)
        case project
        #endif
    }

    enum Format: Sendable {
        case events, transcript, handshake
        var mediaType: String { self == .events ? "text/event-stream" : "application/json" }
    }

    /// Provider-reported counts for one completion. Neither field is a price or a credit balance.
    struct Usage: Decodable, Sendable, Equatable {
        let inputTokens: Int
        let outputTokens: Int

        private enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
        }
    }

    private let route: Route
    private var chatGPTPlan: Bool {
        if case .plan = route { return true }
        return false
    }
    private let credential: String
    private var selectedModel = Self.model
    private var effort: ReasoningEffort = .low
    private var fileTranscription = false
    var description: String { "AstraTransport" }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    init(relay: URL, pairingToken: String) {
        route = .relay(relay)
        credential = pairingToken
    }

    init(site: URL, serviceToken: String, audioEffort: ReasoningEffort = .low, transcribe: Bool = false) {
        route = .site(site)
        credential = serviceToken
        effort = audioEffort
        fileTranscription = transcribe
    }

    init(chatGPTToken: String, model: String = AstraTransport.model, effort: ReasoningEffort = .medium) {
        route = .plan
        credential = chatGPTToken
        selectedModel = model
        self.effort = effort
    }

    #if os(macOS)
    init(apiKey: String) {
        route = .project
        credential = apiKey
    }
    #endif

    static func isValidPairingToken(_ token: String) -> Bool {
        token.utf8.count == 46 && token.hasPrefix("wj_") &&
            token.utf8.dropFirst(3).allSatisfy(isBase64URL)
    }

    static func isValidServiceToken(_ token: String) -> Bool {
        token.utf8.count == 43 && !token.hasPrefix("sk-") && !token.hasPrefix("wj_") &&
            token.utf8.allSatisfy(isBase64URL)
    }

    static func validModelID(_ model: String) -> Bool {
        (1...128).contains(model.utf8.count) && model.utf8.allSatisfy { isAlphanumeric($0) || "-_.".utf8.contains($0) }
    }

    static func isValidSite(_ url: URL) -> Bool {
        guard isHTTPSOrigin(url), url.port == nil, let host = url.host()?.lowercased() else { return false }
        return host.hasSuffix(".chatgpt.site") && host.split(separator: ".").count == 4
    }

    static func isValidRelay(_ url: URL) -> Bool {
        guard isHTTPSOrigin(url), let host = url.host()?.lowercased() else { return false }
        return host != "chatgpt.site" && !host.hasSuffix(".chatgpt.site")
    }

    private static func isHTTPSOrigin(_ url: URL) -> Bool {
        guard url.baseURL == nil, let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme?.lowercased() == "https", let host = c.encodedHost, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.percentEncodedPath.isEmpty || c.percentEncodedPath == "/" else { return false }
        if let port = c.port, !(1...65_535).contains(port) { return false }
        // Reject ambiguous spellings such as a dangling colon, encoded delimiters or zone IDs.
        let origin = "https://\(host)" + (c.port.map { ":\($0)" } ?? "") + c.percentEncodedPath
        guard url.absoluteString.lowercased() == origin.lowercased() else { return false }
        if host.hasPrefix("["), host.hasSuffix("]") {
            var address = in6_addr()
            return inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &address) == 1
        }
        return host.utf8.count <= 253 && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            (1...63).contains($0.utf8.count) && $0.first != "-" && $0.last != "-" &&
                $0.utf8.allSatisfy { isAlphanumeric($0) || $0 == 45 }
        }
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func isBase64URL(_ byte: UInt8) -> Bool {
        isAlphanumeric(byte) || byte == 45 || byte == 95
    }

    private func endpoint(hasAudio: Bool, format: Format = .events) throws -> URL {
        switch route {
        case .relay(let origin):
            guard Self.isValidRelay(origin) else { throw Failure(.invalidRelay) }
            guard Self.isValidPairingToken(credential) else { throw Failure(.credentials) }
            switch format {
            case .events: return origin.appending(path: "v1/responses")
            case .transcript: return origin.appending(path: "v1/audio/transcriptions")
            case .handshake: return origin.appending(path: "v1/waxjot")
            }
        case .site(let origin):
            guard Self.isValidSite(origin) else { throw Failure(.invalidSite) }
            guard Self.isValidServiceToken(credential) else { throw Failure(.credentials) }
            if format == .handshake { return origin.appending(path: "v1/waxjot") }
            guard hasAudio else { throw Failure(.audioOnly) }
            if fileTranscription && format == .transcript { return origin.appending(path: "v1/audio/transcriptions") }
            guard !fileTranscription, format == .events, ReasoningEffort.audioChoices.contains(effort)
            else { throw Failure(.audioOnly) }
            return origin.appending(path: "v1/responses")
        case .plan:
            guard format == .events else { throw Failure(.relayRequired) }
            guard !hasAudio else { throw Failure(.planAudio) }
            guard Self.validModelID(selectedModel) else { throw Failure(.model) }
            guard !credential.hasPrefix("sk-"), !credential.hasPrefix("wj_") else { throw Failure(.credentials) }
        #if os(macOS)
        case .project:
            guard format == .events else { throw Failure(.relayRequired) }
            guard credential.hasPrefix("sk-") else { throw Failure(.credentials) }
        #endif
        }
        guard (1...16_384).contains(credential.utf8.count),
              credential.utf8.allSatisfy({ Self.isAlphanumeric($0) || "-._~+/=".utf8.contains($0) })
        else { throw Failure(.credentials) }
        return Self.api
    }

    func makeRequest(instructions: String, prompt: String, audio: AstraAttachment?) throws -> URLRequest {
        try Task.checkCancellation()
        let url = try endpoint(hasAudio: audio != nil)
        guard instructions.utf8.count <= Self.maximumTextBytes,
              prompt.utf8.count <= Self.maximumTextBytes - instructions.utf8.count else { throw Failure(.inputSize) }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure(.invalidInput) }
        var content = [[String: String]]()
        if let audio {
            content.append(["type": "input_audio", "audio_url": try inlineAudio(audio)])
        }
        content.append(["type": "input_text", "text": prompt])
        var payload: [String: Any] = [
            "model": selectedModel, "instructions": instructions, "stream": true, "store": false,
            "input": [["role": "user", "content": content]]
        ]
        // The legacy relay and previous Site default to low. The ChatGPT
        // catalog can also advertise models with no reasoning parameter.
        switch route {
        case .plan:
            if effort != .automatic { payload["reasoning"] = ["effort": effort.rawValue] }
        case .site:
            payload["prompt_cache_options"] = ["mode": "explicit"]
            if effort != .low { payload["reasoning"] = ["effort": effort.rawValue] }
        #if os(macOS)
        case .project:
            payload["reasoning"] = ["effort": "low"]
            payload["max_output_tokens"] = 16_384
            payload["prompt_cache_options"] = ["mode": "explicit"]
        #endif
        default: payload["prompt_cache_options"] = ["mode": "explicit"]
        }
        let outgoing = try request(url, payload: payload, format: .events)
        try audio?.requireCurrent()
        return outgoing
    }

    /// This JSON envelope is private to the paired relay. Only that server creates
    /// OpenAI's multipart request, with a neutral filename and its own API key.
    func makeTranscriptionRequest(audio: AstraAttachment) throws -> URLRequest {
        try Task.checkCancellation()
        let url = try endpoint(hasAudio: true, format: .transcript)
        let payload = ["model": "gpt-transcribe", "audio_url": try inlineAudio(audio)]
        let outgoing = try request(url, payload: payload, format: .transcript)
        try audio.requireCurrent()
        return outgoing
    }

    private func inlineAudio(_ audio: AstraAttachment) throws -> String {
        try audio.requireCurrent()
        guard !audio.data.isEmpty else { throw Failure(.invalidInput) }
        switch route {
        case .relay, .site:
            guard audio.mimeType == "audio/mp4" else { throw Failure(.invalidInput) }
            guard audio.data.count <= Self.maximumRelayClipBytes else { throw Failure(.inputSize) }
        default:
            guard ["audio/wav", "audio/mp4", "audio/mpeg", "audio/webm", "audio/ogg"].contains(audio.mimeType)
            else { throw Failure(.invalidInput) }
            guard audio.data.count <= Self.maximumAudioBytes else { throw Failure(.inputSize) }
        }
        return "data:\(audio.mimeType);base64," + audio.data.base64EncodedString()
    }

    func makeVerificationRequest() throws -> URLRequest {
        try request(endpoint(hasAudio: false, format: .handshake), payload: nil, format: .handshake)
    }

    private func request(_ url: URL, payload: [String: Any]?, format: Format) throws -> URLRequest {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: format == .handshake ? 15 : 120)
        request.httpShouldHandleCookies = false
        if case .site = route {
            // Only the selected private Site's dispatch layer consumes this token.
            request.setValue("Bearer \(credential)", forHTTPHeaderField: "OAI-Sites-Authorization")
            request.setValue("1", forHTTPHeaderField: "WaxJot-Audio-Options")
        } else {
            request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        }
        request.setValue(format.mediaType, forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let payload {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            guard let body = try? JSONSerialization.data(withJSONObject: payload, options: .withoutEscapingSlashes)
            else { throw Failure(.invalidInput) }
            request.httpBody = body
        }
        return request
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 900
        return config
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    func respond(instructions: String, prompt: String, audio: AstraAttachment?) async throws -> String {
        let request = try makeRequest(instructions: instructions, prompt: prompt, audio: audio)
        return try await send(request, format: .events).text
    }

    func respondWithUsage(instructions: String, prompt: String, audio: AstraAttachment) async throws
        -> (text: String, usage: Usage?) {
        let request = try makeRequest(instructions: instructions, prompt: prompt, audio: audio)
        return try await send(request, format: .events)
    }

    func transcribe(audio: AstraAttachment) async throws -> String {
        let request = try makeTranscriptionRequest(audio: audio)
        return try await send(request, format: .transcript).text
    }

    /// Authentication only. The relay never contacts OpenAI for this GET.
    /// A false return still indicates successful pairing, with Astra audio disabled.
    func verifyRelay() async throws -> Bool {
        guard case .relay = route else { throw Failure(.relayRequired) }
        let json = try await send(makeVerificationRequest(), format: .handshake).text
        return try Self.astraAudioCapability(json)
    }

    /// False means the private audio-only Site answered but still needs an API project.
    func verifySite() async throws -> Bool {
        guard case .site = route else { throw Failure(.invalidSite) }
        let json = try await send(makeVerificationRequest(), format: .handshake).text
        return try Self.astraAudioCapability(json, requireAudioOnly: true, effort: effort, transcribe: fileTranscription)
    }

    static func astraAudioCapability(_ json: String, requireAudioOnly: Bool = false,
                                     effort: ReasoningEffort = .low, transcribe: Bool = false) throws -> Bool {
        struct Capabilities: Decodable {
            let service: String
            let version: Int
            let astraAudio: Bool?
            let astraOnly: Bool?
            let audioOnly: Bool?
            let audioModels: [String]?
            let reasoningEfforts: [String]?
        }
        guard let value = try? JSONDecoder().decode(Capabilities.self, from: Data(json.utf8)),
              value.service == "WaxJot", value.version == 1 else { throw Failure(.invalidResponse) }
        if requireAudioOnly {
            guard value.astraAudio != nil else { throw Failure(.invalidSite) }
            if value.audioOnly == true {
                let selected = transcribe ? "gpt-transcribe" : Self.model
                guard value.audioModels?.contains(selected) == true,
                      transcribe || (ReasoningEffort.audioChoices.contains(effort) &&
                                     value.reasoningEfforts?.contains(effort.rawValue) == true)
                else { throw Failure(.audioOptions) }
            } else {
                guard value.astraOnly == true && value.audioOnly == nil else { throw Failure(.invalidSite) }
                guard !transcribe && effort == .low else { throw Failure(.audioOptions) }
            }
        }
        return value.astraAudio ?? false
    }

    private func send(_ request: URLRequest, format: Format) async throws -> (text: String, usage: Usage?) {
        do {
            try Task.checkCancellation()
            let session = URLSession(configuration: Self.configuration())
            defer { session.invalidateAndCancel() }
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
            guard let http = response as? HTTPURLResponse else { throw Failure(.nonHTTP) }
            guard http.url == request.url else { throw Failure(.unexpectedAddress) }
            return try await withTaskCancellationHandler {
                try await Self.receiveWithUsage(bytes, response: http, format: format, chatGPTPlan: chatGPTPlan)
            } onCancel: {
                bytes.task.cancel()
            }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            // Never expose URLSession errors, parser fragments, response bodies or header values.
            throw (error as? Failure) ?? Failure(.interrupted)
        }
    }

    static func receive<S: AsyncSequence>(_ bytes: S, response: HTTPURLResponse, format: Format = .events,
                                          chatGPTPlan: Bool = false) async throws -> String
    where S.Element == UInt8 {
        try await receiveWithUsage(bytes, response: response, format: format, chatGPTPlan: chatGPTPlan).text
    }

    static func receiveWithUsage<S: AsyncSequence>(_ bytes: S, response: HTTPURLResponse, format: Format = .events,
                                                   chatGPTPlan: Bool = false)
        async throws -> (text: String, usage: Usage?) where S.Element == UInt8 {
        try Task.checkCancellation()
        let direct = format == .events && response.url == api
        guard !chatGPTPlan || direct else { throw Failure(.unexpectedAddress) }
        guard response.statusCode == 200 else {
            var body = Data()
            if !(300...399).contains(response.statusCode) {
                for try await byte in bytes {
                    if body.count == 65_536 { break }
                    body.append(byte)
                }
            }
            try Task.checkCancellation()
            throw Failure.http(response, body: body)
        }
        let mime = response.mimeType?.lowercased()
        let directJSON = direct && mime == "application/json"
        var iterator = bytes.makeAsyncIterator()
        var prefix = Data()
        var json = format != .events || directJSON
        if chatGPTPlan, mime == nil, response.value(forHTTPHeaderField: "Content-Type") == nil {
            // A ChatGPT plan can stream a successful reply with no Content-Type.
            // Inspect framing only for that route, never override a declared type.
            // The ordinary completion, refusal and size checks still apply.
            (json, prefix) = try await envelope(&iterator)
        } else if mime != format.mediaType && !directJSON {
            throw Failure(chatGPTPlan ? .unsupportedFormat : .invalidResponse, response: response)
        }
        if json {
            var body = prefix
            let limit = format == .handshake ? 4_096 : maximumOutputBytes * 2
            while let byte = try await iterator.next() {
                if body.count.isMultiple(of: 4096) { try Task.checkCancellation() }
                guard body.count < limit else { throw Failure(.outputSize) }
                body.append(byte)
            }
            try Task.checkCancellation()
            if direct { return try Events.completedJSON(body) }
            if format == .handshake {
                guard let json = String(data: body, encoding: .utf8) else { throw Failure(.invalidResponse) }
                return (json, nil)
            }
            guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  json.count == 1, let text = json["text"] as? String else { throw Failure(.invalidResponse) }
            guard text.utf8.count <= maximumOutputBytes else { throw Failure(.outputSize) }
            return (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text, nil)
        }
        var stream = Events(response: response)
        for byte in prefix { _ = try stream.accept(byte) }
        while let byte = try await iterator.next() {
            if let answer = try stream.accept(byte) {
                try Task.checkCancellation()
                return answer
            }
        }
        try Task.checkCancellation()
        throw Failure(.interrupted)
    }

    /// Distinguish a JSON object from an SSE field with bounded lookahead.
    /// Pass the field back to the parser so no content or error event is lost.
    private static func envelope<I: AsyncIteratorProtocol>(_ iterator: inout I) async throws -> (Bool, Data)
        where I.Element == UInt8 {
        var prefix = Data()
        for index in 0..<128 {
            guard let byte = try await iterator.next() else { throw Failure(.interrupted) }
            if index == 0, byte == 0xEF {
                guard try await iterator.next() == 0xBB, try await iterator.next() == 0xBF
                else { throw Failure(.unsupportedFormat) }
                continue
            }
            if prefix.isEmpty {
                if byte == 32 || byte == 9 || byte == 10 || byte == 13 { continue }
                if byte == 123 { return (true, Data([byte])) } // {
            }
            prefix.append(byte)
            if byte == 58 {
                guard [":", "data:", "event:", "id:", "retry:"].contains(String(decoding: prefix, as: UTF8.self))
                else { throw Failure(.unsupportedFormat) }
                return (false, prefix)
            }
            guard prefix.count <= 5 else { throw Failure(.unsupportedFormat) }
        }
        throw Failure(.unsupportedFormat)
    }
}

extension AstraTransport {
    /// Only committed assistant content is useful to a notes parser. Deltas, reasoning
    /// and commentary may include duplicates or text superseded by the final answer.
    struct Events {
        private let response: HTTPURLResponse
        private var line = Data()
        private var data = Data()
        private var event = ""
        private var afterCR = false
        private var count = 0
        private var frame = 0
        private var finalized: [Int: String] = [:]
        private var unindexed: String?
        private var ambiguousOrder = false
        private var finalizedBytes = 0
        private var responseID: String?
        private var direct: Bool { response.url == AstraTransport.api }

        init(response: HTTPURLResponse) { self.response = response }

        // AsyncBytes.lines has no line-size bound. Parse before buffering a whole line.
        mutating func accept(_ byte: UInt8) throws -> (text: String, usage: Usage?)? {
            count += 1
            frame += 1
            guard count <= 32 * 1_024 * 1_024, frame <= 4 * 1_024 * 1_024 else { throw Failure(.outputSize) }
            if count.isMultiple(of: 4096) { try Task.checkCancellation() }
            let skip = afterCR && byte == 10
            afterCR = byte == 13
            if skip { return nil }
            if !afterCR && byte != 10 {
                line.append(byte)
                return nil
            }
            if !line.isEmpty {
                defer { line.removeAll(keepingCapacity: true) }
                if let colon = line.firstIndex(of: 58) {
                    let field = line[..<colon]
                    var value = line[(colon + 1)...]
                    if value.first == 32 { value = value.dropFirst() }
                    if field.elementsEqual("data".utf8) {
                        if !data.isEmpty { data.append(10) }
                        data.append(value)
                    } else if field.elementsEqual("event".utf8) {
                        event = String(decoding: value, as: UTF8.self)
                    }
                }
                return nil
            }
            frame = 0
            defer {
                data.removeAll(keepingCapacity: true)
                event = ""
            }
            guard !data.isEmpty else { return nil }
            if data.elementsEqual("[DONE]".utf8) { throw Failure(.interrupted) }
            guard let payload = try? JSONDecoder().decode(Event.self, from: data),
                  event.isEmpty || event == "message" || event == payload.type || (direct && event == "response")
            else { throw Failure(direct ? .unreadableEvent : .invalidResponse) }
            if direct, let id = payload.response?.id {
                guard !id.isEmpty, id.utf8.count <= 512, responseID == nil || responseID == id
                else { throw Failure(.unreadableEvent) }
                responseID = id
            }
            if payload.part?.type == "refusal" || payload.item?.refused == true { throw Failure(.refused) }
            switch payload.type {
            case "response.refusal.delta", "response.refusal.done": throw Failure(.refused)
            case "error", "response.failed", "response.error":
                let code = payload.response?.error?.code ?? payload.error?.code ?? payload.code
                throw Failure.server(response, code: code)
            case "response.incomplete", "response.cancelled", "response.canceled": throw Failure(.incomplete)
            case "response.output_item.done" where direct:
                if let item = payload.item, item.isAnswerCandidate {
                    try remember(item, at: payload.output_index)
                }
                return nil
            case "response.completed":
                guard let result = payload.response, result.error == nil, payload.error == nil,
                      payload.end_turn != false, result.end_turn != false,
                      result.status == "completed" || (direct && result.status == nil && result.id != nil)
                else { throw Failure(.incomplete) }
                // A full terminal answer is authoritative. Never append the same text twice.
                if let output = result.output, !direct || output.contains(where: \.isAnswerCandidate) {
                    return (try Self.answer(output, direct: direct), result.usage?.counts)
                }
                guard direct else { throw Failure(.incomplete) }
                guard result.output?.contains(where: \.refused) != true else { throw Failure(.refused) }
                guard !ambiguousOrder else { throw Failure(.unreadableEvent) }
                if let unindexed { return (unindexed, result.usage?.counts) }
                guard !finalized.isEmpty else { throw Failure(.missingAnswer) }
                let text = finalized.keys.sorted().compactMap { finalized[$0] }.joined()
                return (try nonempty(text, direct: true), result.usage?.counts)
            default: return nil
            }
        }

        // Some direct streams send the finished assistant message once, before
        // a completion containing only metadata. Never commit these items on EOF.
        private mutating func remember(_ message: Message, at index: Int?) throws {
            // An empty output_item.done is not a final answer or a refusal.
            // Keep reading for the authoritative response.completed output.
            let value = try Self.assistantText([message], direct: true)
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            // Some ChatGPT streams omit output_index. A single finished
            // message needs no ordering. For a mix, require canonical output.
            if unindexed != nil || (index == nil && !finalized.isEmpty) {
                ambiguousOrder = true
                return
            }
            guard let index else {
                unindexed = value
                return
            }
            guard index >= 0 else { throw Failure(.unreadableEvent) }
            if let previous = finalized[index] {
                guard value == previous else { throw Failure(.unreadableEvent) }
                return
            }
            guard finalized.count < 128, value.utf8.count <= maximumOutputBytes - finalizedBytes
            else { throw Failure(.outputSize) }
            finalizedBytes += value.utf8.count
            finalized[index] = value
        }

        fileprivate static func completedJSON(_ data: Data) throws -> (text: String, usage: Usage?) {
            guard let result = try? JSONDecoder().decode(Result.self, from: data),
                  result.status == "completed", result.end_turn != false, result.error == nil, let output = result.output
            else { throw Failure(.incomplete) }
            return (try answer(output, direct: true), result.usage?.counts)
        }

        private static func answer(_ output: [Message], direct: Bool) throws -> String {
            try nonempty(assistantText(output, direct: direct), direct: direct)
        }

        private static func assistantText(_ output: [Message], direct: Bool) throws -> String {
            var text = ""
            for message in output where message.type == "message" {
                guard !message.refused else { throw Failure(.refused) }
                if !message.isAnswerCandidate { continue }
                guard message.role == "assistant", message.phase == nil || message.phase == "final_answer",
                      message.status == nil || message.status == "completed",
                      let parts = message.content else { throw Failure(.incomplete) }
                for part in parts {
                    guard part.type == "output_text", let value = part.text
                    else { throw Failure(direct ? .unsupportedPart : .invalidResponse) }
                    guard value.utf8.count <= maximumOutputBytes - text.utf8.count else { throw Failure(.outputSize) }
                    text.append(value)
                }
            }
            return text
        }

        private struct Event: Decodable {
            let type: String
            let code: String?
            let error: ErrorCode?
            let response: Result?
            let part: Part?
            let item: Message?
            let output_index: Int?
            let end_turn: Bool?
        }
        private struct ErrorCode: Decodable { let code: String? }
        private struct Result: Decodable {
            let id: String?
            let status: String?
            let end_turn: Bool?
            let error: ErrorCode?
            let output: [Message]?
            let usage: ReportedUsage?
        }
        // Optional metadata may be absent on an older relay. Malformed counts must
        // never discard valid text or force a second paid request. Mirror Relay/events.mjs.
        private struct ReportedUsage: Decodable {
            let counts: Usage?

            init(from decoder: Decoder) {
                guard let value = try? Usage(from: decoder),
                      (0...922_000).contains(value.inputTokens),
                      (0...16_384).contains(value.outputTokens) else {
                    counts = nil
                    return
                }
                counts = value
            }
        }
        private struct Message: Decodable {
            let type: String
            let role: String?
            let phase: String?
            let status: String?
            let content: [Part]?
            var isAnswerCandidate: Bool {
                type == "message" && phase != "commentary" && phase != "partial_answer"
            }
            var refused: Bool { content?.contains { $0.type == "refusal" } == true }
        }
        private struct Part: Decodable {
            let type: String
            let text: String?
        }
    }

    private static func nonempty(_ text: String, direct: Bool) throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw Failure(direct ? .emptyAnswer : .invalidResponse) }
        guard text.utf8.count <= maximumOutputBytes else { throw Failure(.outputSize) }
        return text
    }
}

extension AstraTransport {
    struct Failure: LocalizedError, CustomStringConvertible, Sendable {
        enum Reason: String, Sendable {
            case invalidRelay = "Enter the HTTPS origin of your private relay without a path or credentials."
            case invalidSite = "Check the address of your private WaxJot Site."
            case audioOnly = "The private Site accepts only audio for GPT-6.3 Astra."
            case audioDisabled = "Enable Astra audio on the private relay before continuing."
            case audioOptions = "The private Site doesn’t support this audio selection. Update it or choose Astra with Low reasoning."
            case projectCredentials = "The private relay needs a valid OpenAI project key."
            case dailyLimit = "The private relay reached its daily limit."
            case credentials = "The selected connection needs a valid credential. Check its settings."
            case permission = "This operation is unavailable with the selected account or workspace."
            case planAudio = "ChatGPT plan access in this app supports text only. No audio was sent."
            case relayRequired = "This operation requires a paired private relay."
            case invalidInput = "The request needs valid text and a supported audio format."
            case inputSize = "The input is too large. Use a shorter clip or less text."
            case model = "The selected account does not have access to this model."
            case refused = "The model declined this request."
            case planLimit = "ChatGPT plan usage is limited. Check Usage in ChatGPT settings."
            case billing = "Check the API project's credits and spending limits before continuing."
            case rateLimit = "Too many requests. Wait before trying again."
            case unavailable = "The service is temporarily unavailable."
            case rejected = "The service rejected this request."
            case redirected = "The server requested a redirect. The app stopped the request."
            case outputSize = "The response was too large to process safely."
            case invalidResponse = "The service returned an unexpected response."
            case nonHTTP = "WaxJot couldn’t verify the network response."
            case unexpectedAddress = "WaxJot blocked a reply from a different address."
            case unsupportedFormat = "The response format wasn’t recognized. Check ChatGPT access."
            case unsupportedPart = "The completed answer included content WaxJot couldn’t read as text."
            case emptyAnswer = "The model returned an empty final message."
            case unreadableEvent = "WaxJot couldn’t read part of the ChatGPT response."
            case missingAnswer = "ChatGPT finished without a readable final answer."
            case interrupted = "The connection ended without a confirmed result. Check before sending again."
            case incomplete = "The model did not finish its response."
        }

        let reason: Reason
        let statusCode: Int?
        let requestID: String?
        let errorCode: String?
        let isRetryable: Bool
        let retryAfter: TimeInterval?
        var requiresAuthentication: Bool { reason == .credentials }
        var description: String { reason.rawValue }
        var errorDescription: String? { description }

        fileprivate init(_ reason: Reason, response: HTTPURLResponse? = nil, code: String? = nil) {
            self.reason = reason
            statusCode = response?.statusCode
            requestID = response?.value(forHTTPHeaderField: "x-request-id").flatMap { id in
                id.utf8.count <= 128 && id.hasPrefix("req_") &&
                    id.utf8.allSatisfy { isAlphanumeric($0) || $0 == 95 || $0 == 45 } ? id : nil
            }
            errorCode = code.flatMap { value in
                value.utf8.count <= 80 && value.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
                    ? value : nil
            }
            // Never advise replay of an opened stream or an unconfirmed network request.
            isRetryable = statusCode != 200 && (reason == .unavailable || reason == .rateLimit)
                && response?.value(forHTTPHeaderField: "x-should-retry")?.lowercased() != "false"
            retryAfter = isRetryable ? response.flatMap { Self.delay($0) } : nil
        }

        static func http(_ response: HTTPURLResponse, body: Data) -> Self {
            // Direct plan admission may return a plain detail field. Discard all
            // diagnostic text, even if it echoes a transcript, filename or credential.
            let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            let error = json?["error"] as? [String: Any]
            return server(response, code: error?["code"] as? String ?? error?["type"] as? String)
        }

        fileprivate static func server(_ response: HTTPURLResponse, code: String?) -> Self {
            let reason: Reason
            switch code {
            case "relay_astra_audio_disabled": reason = .audioDisabled
            case "relay_audio_only": reason = .audioOnly
            case "relay_daily_limit": reason = .dailyLimit
            case "relay_project_credentials": reason = .projectCredentials
            case "relay_redirect": reason = .redirected
            case "relay_interrupted": reason = .interrupted
            case "subscription_sharing_usage_limit_exceeded": reason = .planLimit
            case "insufficient_quota", "credit_balance_exhausted", "billing_hard_limit_reached",
                 "project_spend_limit_exceeded", "api_key_spend_limit_exceeded",
                 "organization_spend_limit_exceeded", "organization_usage_limit_exceeded": reason = .billing
            case "content_policy_violation", "content_filter": reason = .refused
            case "model_not_found": reason = .model
            case "audio_too_large", "context_length_exceeded": reason = .inputSize
            case "subscription_sharing_invalid_user", "invalid_api_key": reason = .credentials
            case "subscription_sharing_user_not_eligible", "chatpass_v2_scope_not_authorized",
                 "chatpass_v2_invalid_authorization_context", "subscription_sharing_route_not_supported": reason = .permission
            case "subscription_sharing_unsupported_capability", "invalid_prompt": reason = .rejected
            case "rate_limit_exceeded", "rate_limit_error", "slow_down": reason = .rateLimit
            case "server_is_overloaded", "server_error", "subscription_sharing_usage_unavailable",
                 "subscription_sharing_user_unavailable": reason = .unavailable
            default:
                switch response.statusCode {
                case 300...399: reason = .redirected
                case 401: reason = .credentials
                case 403: reason = .permission
                case 413: reason = .inputSize
                case 429: reason = .rateLimit
                case 408, 409, 500...599: reason = .unavailable
                default: reason = .rejected
                }
            }
            return Self(reason, response: response, code: code)
        }

        static func delay(_ response: HTTPURLResponse, now: Date = Date()) -> TimeInterval? {
            func seconds(_ value: String?, scale: Double) -> Double? {
                guard let value, let n = Double(value), (0...31_536_000).contains(n / scale) else { return nil }
                return n / scale
            }
            if let ms = seconds(response.value(forHTTPHeaderField: "retry-after-ms"), scale: 1_000) { return ms }
            guard let raw = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
            if let delay = seconds(raw, scale: 1) { return delay }
            guard raw.utf8.count == 29 else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
            guard let date = formatter.date(from: raw), formatter.string(from: date) == raw else { return nil }
            return max(0, date.timeIntervalSince(now))
        }
    }
}
#endif
