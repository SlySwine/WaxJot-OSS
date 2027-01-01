import Foundation
import Testing
@testable import WaxJotCore

/// Request construction and in-memory response bytes only. No session starts.
@Suite("Private Responses and transcription transport")
struct AstraTransportTests {
    private typealias Failure = AstraTransport.Failure
    private typealias Reason = Failure.Reason
    private let origin = URL(string: "https://relay.example:9443/")!
    private let pairing = "wj_" + String(repeating: "A", count: 43)
    private let audio = AstraAttachment(mimeType: "audio/mp4", data: Data([0, 1, 2, 3]))
    private var relay: AstraTransport { AstraTransport(relay: origin, pairingToken: pairing) }
    private var plan: AstraTransport { AstraTransport(chatGPTToken: "synthetic.token.test") }

    private func body(_ request: URLRequest) throws -> NSDictionary {
        let data = try #require(request.httpBody)
        return try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    @Test func clipsExpiringDuringPreparationCannotLeaveOnEitherAudioRoute() throws {
        var expired = audio
        let cutoff = Date(timeIntervalSinceReferenceDate: 100)
        expired.expires = cutoff
        try expired.requireCurrent(at: cutoff.addingTimeInterval(-0.001))
        #expect(throws: CancellationError.self) { try expired.requireCurrent(at: cutoff) }
        #expect(throws: CancellationError.self) {
            try relay.makeRequest(instructions: "", prompt: "Describe", audio: expired)
        }
        #expect(throws: CancellationError.self) { try relay.makeTranscriptionRequest(audio: expired) }
        try audio.requireCurrent(at: .distantFuture)
    }

    @Test func relayAndProjectPostOneInlineClip() throws {
        let expected: NSDictionary = [
            "model": "gpt-6.3-astra", "instructions": "Extract the decisions.",
            "input": [["role": "user", "content": [
                ["type": "input_audio", "audio_url": "data:audio/mp4;base64,AAECAw=="],
                ["type": "input_text", "text": "Use English."]
            ]]],
            "stream": true, "store": false, "prompt_cache_options": ["mode": "explicit"]
        ]
        let request = try relay.makeRequest(instructions: "Extract the decisions.", prompt: "Use English.", audio: audio)
        #expect(try body(request) == expected)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://relay.example:9443/v1/responses")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + pairing)
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(!request.httpShouldHandleCookies)
        #if os(macOS)
        let direct = try AstraTransport(apiKey: "sk-fake").makeRequest(
            instructions: "Extract the decisions.", prompt: "Use English.", audio: audio)
        let directExpected = NSMutableDictionary(dictionary: expected)
        directExpected["reasoning"] = ["effort": "low"]
        directExpected["max_output_tokens"] = 16_384
        #expect(try body(direct) == directExpected)
        #expect(direct.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(direct.value(forHTTPHeaderField: "Authorization") == "Bearer sk-fake")
        #endif
    }

    @Test func planAcceptsTextOnlyAndOmitsUnsupportedFields() throws {
        let prompt = "Šta je s odlukom?\n\"Sí\""
        let request = try plan.makeRequest(instructions: "Answer.", prompt: prompt, audio: nil)
        let expected: NSDictionary = [
            "model": "gpt-6.3-astra", "instructions": "Answer.",
            "input": [["role": "user", "content": [["type": "input_text", "text": prompt]]]],
            "stream": true, "store": false, "reasoning": ["effort": "medium"]
        ]
        #expect(try body(request) == expected)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic.token.test")
        let error = #expect(throws: Failure.self) { try plan.makeRequest(instructions: "", prompt: "Q", audio: audio) }
        #expect(error?.reason == .planAudio)
        #expect(throws: Failure.self) { try plan.makeTranscriptionRequest(audio: audio) }
    }

    @Test func onlyPrivateRelayGetsTheTranscriptionEnvelope() throws {
        let request = try relay.makeTranscriptionRequest(audio: audio)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://relay.example:9443/v1/audio/transcriptions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + pairing)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(try body(request) == ["model": "gpt-transcribe", "audio_url": "data:audio/mp4;base64,AAECAw=="] as NSDictionary)
        let wav = AstraAttachment(mimeType: "audio/wav", data: audio.data)
        #expect(throws: Failure.self) { try relay.makeTranscriptionRequest(audio: wav) }
        #if os(macOS)
        #expect(throws: Failure.self) { try AstraTransport(apiKey: "sk-fake").makeTranscriptionRequest(audio: audio) }
        #endif
    }

    @Test func pairingIsASeparateAuthenticatedGETAndChecksCapabilities() async throws {
        let request = try relay.makeVerificationRequest()
        #expect(request.httpMethod == "GET" && request.httpBody == nil)
        #expect(request.url?.absoluteString == "https://relay.example:9443/v1/waxjot")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + pairing)
        #expect(throws: Failure.self) { try plan.makeVerificationRequest() }
        let json = http(200, ["Content-Type": "application/json"])
        func check(_ body: String) async throws -> Bool {
            let reply = try await AstraTransport.receive(Bytes(body), response: json, format: .handshake)
            return try AstraTransport.astraAudioCapability(reply)
        }
        #expect(try await check(#"{"service":"WaxJot","version":1,"astraAudio":true}"#))
        #expect(try await check(#"{"service":"WaxJot","version":1}"#) == false)
        #expect(try await check(#"{"service":"WaxJot","version":1,"astraAudio":false}"#) == false)
        for invalid in [#"{"service":"Other","version":1}"#, #"{"service":"WaxJot","version":2}"#,
                        #"{"service":"WaxJot","version":1,"astraAudio":1}"#, String(repeating: "x", count: 4097)] {
            await #expect(throws: Failure.self) { try await check(invalid) }
        }
    }

    @Test func siteUsesOnlyDispatchAuthenticationAndAcceptsOnlyAstraAudio() throws {
        let url = URL(string: "https://recorder.owner.chatgpt.site")!
        let token = String(repeating: "b", count: 43)
        let site = AstraTransport(site: url, serviceToken: token)
        let request = try site.makeRequest(instructions: "Listen", prompt: "Clip", audio: audio)
        let handshake = try site.makeVerificationRequest()
        for item in [request, handshake] {
            #expect(item.value(forHTTPHeaderField: "OAI-Sites-Authorization") == "Bearer " + token)
            #expect(item.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(item.url?.host() == url.host())
        }
        #expect(request.url?.path() == "/v1/responses")
        #expect(handshake.url?.path() == "/v1/waxjot")
        #expect(!AstraTransport.isValidRelay(url))
        #expect(throws: Failure.self) { try site.makeRequest(instructions: "", prompt: "Text", audio: nil) }
        #expect(throws: Failure.self) { try site.makeTranscriptionRequest(audio: audio) }
        #expect(!String(reflecting: site).contains(token))
        for raw in ["https://chatgpt.site", "https://owner.chatgpt.site", "http://r.o.chatgpt.site",
                    "https://r.o.chatgpt.site:443", "https://r.o.chatgpt.site/path", "https://r.o.chatgpt.site#",
                    "https://r.o.chatgpt.site?", "https://r.o.chatgpt.site.example", "https://x.r.o.chatgpt.site",
                    "https://u@r.o.chatgpt.site", "https://r.o.chatgpt.site@other.example"] {
            let client = AstraTransport(site: URL(string: raw)!, serviceToken: token)
            #expect(throws: Failure.self) { try client.makeVerificationRequest() }
        }
        for invalid in ["sk-" + String(token.dropLast(3)), "wj_" + String(token.dropLast(3)),
                        "test.jwt.test", String(token.dropLast()), token + "A", token + "\r\n", pairing] {
            let client = AstraTransport(site: url, serviceToken: invalid)
            #expect(throws: Failure.self) { try client.makeVerificationRequest() }
        }
    }

    @Test func privateSiteMustConfirmAnAudioOnlyInstallation() throws {
        let enabled = #"{"service":"WaxJot","version":1,"astraOnly":true,"astraAudio":true}"#
        let unconfigured = #"{"service":"WaxJot","version":1,"astraOnly":true,"astraAudio":false}"#
        #expect(try AstraTransport.astraAudioCapability(enabled, requireAudioOnly: true))
        #expect(try AstraTransport.astraAudioCapability(unconfigured, requireAudioOnly: true) == false)
        for invalid in [#"{"service":"WaxJot","version":1,"astraAudio":true}"#,
                        #"{"service":"WaxJot","version":1,"astraOnly":false,"astraAudio":true}"#,
                        #"{"service":"WaxJot","version":1,"astraOnly":true}"#] {
            #expect(throws: Failure.self) { try AstraTransport.astraAudioCapability(invalid, requireAudioOnly: true) }
        }
    }

    @Test func modelAndReasoningChoicesRemainBoundToTheirDestination() throws {
        let url = URL(string: "https://recorder.owner.chatgpt.site")!
        let token = String(repeating: "b", count: 43)
        let upgraded = #"{"service":"WaxJot","version":1,"audioOnly":true,"astraOnly":false,"astraAudio":true,"audioModels":["gpt-6.3-astra","gpt-transcribe"],"reasoningEfforts":["low","medium","high","xhigh","max"]}"#
        for level in ReasoningEffort.audioChoices {
            let client = AstraTransport(site: url, serviceToken: token, audioEffort: level)
            let request = try client.makeRequest(instructions: "Listen", prompt: "Clip", audio: audio)
            let json = try body(request)
            #expect(json["model"] as? String == "gpt-6.3-astra")
            #expect((json["reasoning"] as? [String: String])?["effort"] == (level == .low ? nil : level.rawValue))
            #expect(request.value(forHTTPHeaderField: "WaxJot-Audio-Options") == "1")
            #expect(try AstraTransport.astraAudioCapability(upgraded, requireAudioOnly: true, effort: level))
            #expect(throws: Failure.self) { try client.makeRequest(instructions: "", prompt: "Question", audio: nil) }
        }
        for unsupported: ReasoningEffort in [.none, .automatic, .minimal] {
            let client = AstraTransport(site: url, serviceToken: token, audioEffort: unsupported)
            #expect(throws: Failure.self) { try client.makeRequest(instructions: "", prompt: "Clip", audio: audio) }
        }
        let file = AstraTransport(site: url, serviceToken: token, transcribe: true)
        let post = try file.makeTranscriptionRequest(audio: audio)
        #expect(post.url?.path() == "/v1/audio/transcriptions")
        #expect(post.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(post.value(forHTTPHeaderField: "OAI-Sites-Authorization") == "Bearer " + token)
        #expect(try body(post) == ["model": "gpt-transcribe", "audio_url": "data:audio/mp4;base64,AAECAw=="] as NSDictionary)
        #expect(throws: Failure.self) { try file.makeRequest(instructions: "Listen", prompt: "Clip", audio: audio) }
        #expect(try AstraTransport.astraAudioCapability(upgraded, requireAudioOnly: true, transcribe: true))
        let legacy = #"{"service":"WaxJot","version":1,"astraOnly":true,"astraAudio":true}"#
        #expect(throws: Failure.self) { try AstraTransport.astraAudioCapability(legacy, requireAudioOnly: true, effort: .high) }
        #expect(throws: Failure.self) { try AstraTransport.astraAudioCapability(legacy, requireAudioOnly: true, transcribe: true) }
        for level in ReasoningEffort.allCases {
            let plan = AstraTransport(chatGPTToken: "test.plan", model: "fixture-text", effort: level)
            let request = try plan.makeRequest(instructions: "Explain", prompt: "Text only", audio: nil)
            let json = try body(request)
            #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
            #expect(json["model"] as? String == "fixture-text")
            #expect((json["reasoning"] as? [String: String])?["effort"] == (level == .automatic ? nil : level.rawValue))
            #expect(request.value(forHTTPHeaderField: "OAI-Sites-Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "WaxJot-Audio-Options") == nil)
            #expect(throws: Failure.self) { try plan.makeRequest(instructions: "Listen", prompt: "Clip", audio: audio) }
        }
    }

    @Test func credentialsNeverCrossDestinationsOrAppearInDescriptions() {
        #expect(AstraTransport.isValidPairingToken(pairing))
        for token in ["", "sk-fake", "fake.access.token", pairing + "A", String(pairing.dropLast()),
                      String(pairing.dropLast()) + "+", String(pairing.dropLast()) + "=", pairing + "\r\n"] {
            #expect(!AstraTransport.isValidPairingToken(token))
            let client = AstraTransport(relay: origin, pairingToken: token)
            #expect(throws: Failure.self) { try client.makeRequest(instructions: "", prompt: "Q", audio: audio) }
            #expect(throws: Failure.self) { try client.makeTranscriptionRequest(audio: audio) }
        }
        for token in ["", "sk-fake", pairing, "test\r\nInjected: value", "hello world", "🌀"] {
            let client = AstraTransport(chatGPTToken: token)
            #expect(throws: Failure.self) { try client.makeRequest(instructions: "", prompt: "Q", audio: nil) }
        }
        #expect(!String(reflecting: relay).contains(pairing))
        #expect(Mirror(reflecting: plan).children.isEmpty)
    }

    @Test func relayMustBeAnUnambiguousHTTPSOrigin() {
        for raw in ["https://relay.example", "https://relay.example/", "https://127.0.0.1:8443", "https://[::1]:443"] {
            #expect(AstraTransport.isValidRelay(URL(string: raw)!))
        }
        for raw in ["http://relay.example", "https://", "https://example:", "https://example:0",
                    "https://example:65536", "https://example/path", "https://example//", "https://example?",
                    "https://example#anything", "https://example?access_token=123", "https://user:pw@example",
                    "https://@example", "https://%65xample.com", "https://example/%2F", "https://x..example",
                    "https://[abc]", "https://example.com/%2E%2E", "//relay.example"] {
            guard let url = URL(string: raw) else { continue }
            #expect(!AstraTransport.isValidRelay(url), "\(raw)")
            let client = AstraTransport(relay: url, pairingToken: pairing)
            #expect(throws: Failure.self) { try client.makeRequest(instructions: "", prompt: "Q", audio: nil) }
        }
        #expect(!AstraTransport.isValidRelay(URL(string: "/", relativeTo: origin)!))
    }

    @Test func rejectUnexpectedAndOversizeInputsBeforeEncoding() {
        for clip in [AstraAttachment(mimeType: "audio/aac", data: audio.data),
                     AstraAttachment(mimeType: "audio/mp4;base64,other", data: audio.data),
                     AstraAttachment(mimeType: "audio/mp4", data: Data())] {
            #expect(throws: Failure.self) { try relay.makeRequest(instructions: "", prompt: "Q", audio: clip) }
        }
        let big = AstraAttachment(mimeType: "audio/mp4", data: Data(count: AstraTransport.maximumAudioBytes + 1))
        #expect(throws: Failure.self) { try relay.makeRequest(instructions: "", prompt: "Q", audio: big) }
        #expect(throws: Failure.self) { try relay.makeTranscriptionRequest(audio: big) }
        let text = String(repeating: "A", count: AstraTransport.maximumTextBytes)
        #expect(throws: Failure.self) { try relay.makeRequest(instructions: "X", prompt: text, audio: nil) }
        #expect(throws: Failure.self) { try relay.makeRequest(instructions: "", prompt: "\t\n", audio: nil) }
    }

    @Test func noPersistentSessionState() {
        let c = AstraTransport.configuration()
        #expect(c.urlCache == nil && c.urlCredentialStorage == nil && c.httpCookieStorage == nil)
        #expect(!c.httpShouldSetCookies)
        #expect(c.httpCookieAcceptPolicy == .never)
        #expect(c.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(c.identifier == nil)
        #expect(c.timeoutIntervalForResource <= 900)
    }

    private struct Bytes: AsyncSequence, AsyncIteratorProtocol {
        var iterator: String.UTF8View.Iterator
        init(_ content: String) { iterator = content.utf8.makeIterator() }
        func makeAsyncIterator() -> Self { self }
        mutating func next() async -> UInt8? { iterator.next() }
    }

    private func http(_ status: Int = 200, _ headers: [String: String] = [:]) -> HTTPURLResponse {
        let fields = headers.merging(["Content-Type": "text/event-stream; charset=utf-8"]) { existing, _ in existing }
        return HTTPURLResponse(url: origin, statusCode: status, httpVersion: "HTTP/2", headerFields: fields)!
    }

    private func read(_ data: String) async throws -> String {
        try await AstraTransport.receive(Bytes(data), response: http())
    }

    private func planRead(_ data: String, mime: String? = "text/event-stream") async throws -> String {
        let url = try #require(try plan.makeRequest(instructions: "", prompt: "test", audio: nil).url)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/2",
                                       headerFields: mime.map { ["Content-Type": $0] })!
        return try await AstraTransport.receive(Bytes(data), response: response, chatGPTPlan: true)
    }

    private func event(_ json: String) -> String { "data: \(json)\n\n" }
    private func completion(_ content: String, status: String = "completed", usage: String? = nil) -> String {
        let metadata = usage.map { #""usage":\#($0),"# } ?? ""
        return event(#"{"type":"response.completed","response":{"status":"\#(status)",\#(metadata)"output":[{"type":"message","role":"assistant","content":[\#(content)]}]}}"#)
    }

    private func finalized(_ text: String, index: Int = 0, phase: String = "final_answer") -> String {
        event(#"{"type":"response.output_item.done","output_index":\#(index),"item":{"type":"message","id":"msg_\#(index)","role":"assistant","phase":"\#(phase)","status":"completed","content":[{"type":"output_text","text":"\#(text)"}]}}"#)
    }

    @Test func planAcceptsFinalizedMessagesOnlyAfterConfirmedCompletion() async throws {
        let items = finalized("interim", phase: "commentary") + finalized("Petak.", index: 2)
            + finalized("¡Sí! ", index: 1) + finalized("Petak.", index: 2)
        let sparse = event(#"{"type":"response.completed","response":{"status":"completed","output":[]}}"#)
        let idOnly = event(#"{"type":"response.completed","response":{"id":"resp_test"}}"#)
        #expect(try await planRead(items + sparse) == "¡Sí! Petak.")
        #expect(try await planRead(items + idOnly) == "¡Sí! Petak.")
        #expect(try await planRead(items + completion(#"{"type":"output_text","text":"Canonical."}"#)) == "Canonical.")
        await #expect(throws: Failure.self) { try await read(items + sparse) }
        await #expect(throws: Failure.self) { try await read(items + idOnly) }
    }

    @Test func planReadsCanonicalNotesAfterAnEmptyMessage() async throws {
        let transcript = [Quote(offset: 7, text: "Ana approved the blue chairs.")]
        let finished = completion(#"{"type":"output_text","text":"{\"items\":[{\"kind\":\"summary\",\"line\":1,\"quote\":\"approved the blue chairs\",\"text\":\"Ana approved the blue chairs.\"}]}"}"#)
        let reply = try await planRead(finalized("") + finished)
        let notes = try AstraOutput.notes(reply, transcript: transcript)
        #expect(notes.summary == "Ana approved the blue chairs.")
        #expect(notes.summarySources == [7])
    }

    @Test func onlyTheSubscriptionCanRecoverAReplyWithoutContentType() async throws {
        let sse = completion(#"{"type":"output_text","text":"Recorded."}"#)
        let json = #"{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Recorded."}]}]}"#
        #expect(try await planRead(sse, mime: nil) == "Recorded.")
        #expect(try await planRead("\u{FEFF}: hello\r\n\r\n" + sse, mime: nil) == "Recorded.")
        #expect(try await planRead("\u{FEFF} \n" + json, mime: nil) == "Recorded.")
        for mime in ["text/plain; charset=utf-8", "application/octet-stream", "text/html", "application/xml", ""] {
            await #expect(throws: Failure.self) { try await planRead(sse, mime: mime) }
            await #expect(throws: Failure.self) { try await planRead(json, mime: mime) }
        }
        let url = try #require(try plan.makeRequest(instructions: "", prompt: "test", audio: nil).url)
        let project = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/2", headerFields: nil)!
        let relay = HTTPURLResponse(url: origin, statusCode: 200, httpVersion: "HTTP/2", headerFields: nil)!
        for response in [project, relay] {
            await #expect(throws: Failure.self) { try await AstraTransport.receive(Bytes(sse), response: response) }
            await #expect(throws: Failure.self) { try await AstraTransport.receive(Bytes(json), response: response) }
        }
        await #expect(throws: Failure.self) {
            try await AstraTransport.receive(Bytes(sse), response: relay, chatGPTPlan: true)
        }
    }

    @Test func missingHeaderNeverAuthorizesIncompletePrivateOrRefusedText() async {
        let done = finalized("private")
        let completed = event(#"{"type":"response.completed","response":{"status":"completed","output":[]}}"#)
        for stream in ["", "<html>private</html>\n\n" + done + completed, String(repeating: " ", count: 129) + done + completed,
                       done, done + event("[DONE]"), done + event(#"{"type":"response.refusal.done"}"#) + completed,
                       done + event(#"{"type":"response.failed"}"#) + completed, event("{bad JSON") + done + completed,
                       event(#"{"type":"response.output_text.delta","delta":"private"}"#) + completed,
                       #"{"status":"incomplete","output":[]}"#, #"{"text":"private"}"#] {
            let issue = await #expect(throws: Failure.self) { try await planRead(stream, mime: nil) }
            #expect(issue?.isRetryable == false && issue?.description.contains("private") == false)
        }
    }

    @Test func subscriptionFailuresIdentifyTheStageWithoutPrintingThePayload() async throws {
        let ready = completion(#"{"type":"output_text","text":"private"}"#)
        let failures: [(String, String?, Reason)] = [
            (ready, "text/html", .unsupportedFormat),
            ("<html>private</html>", nil, .unsupportedFormat),
            (event("{private"), nil, .unreadableEvent),
            (completion(#"{"type":"unexpected","text":"private"}"#), nil, .unsupportedPart),
            (completion(#"{"type":"output_text","text":"  "}"#), nil, .emptyAnswer),
            (finalized("private"), nil, .interrupted),
            (completion(#"{"type":"refusal","refusal":"private"}"#), nil, .refused)
        ]
        for (bytes, mime, reason) in failures {
            let issue = await #expect(throws: Failure.self) { try await planRead(bytes, mime: mime) }
            #expect(issue?.reason == reason && issue?.description.contains("private") == false)
        }
        let url = try #require(try plan.makeRequest(instructions: "", prompt: "test", audio: nil).url)
        for (status, reason): (Int, Reason) in [(307, .redirected), (401, .credentials), (403, .permission), (429, .rateLimit)] {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/2", headerFields: nil)!
            let issue = await #expect(throws: Failure.self) {
                try await AstraTransport.receive(Bytes(ready), response: response, chatGPTPlan: true)
            }
            #expect(issue?.reason == reason && issue?.statusCode == status)
        }
    }

    @Test func planCanReadOneUnindexedFinalMessageAfterProvisionalItems() async throws {
        let partial = finalized("Not the answer", phase: "partial_answer")
        let item = finalized("Petak.").replacingOccurrences(of: #""output_index":0,"#, with: "")
        let terminal = event(#"{"type":"response.completed","response":{"id":"resp_test"}}"#)
        let complete = completion(#"{"type":"output_text","text":"Canonical."}"#)
        #expect(try await planRead(partial + item + terminal) == "Petak.")
        #expect(try await planRead(partial + item + complete) == "Canonical.")
        #expect(try await planRead(partial + complete) == "Canonical.")
        await #expect(throws: Failure.self) { try await read(item + terminal) }
        let unfinished = event(#"{"type":"response.completed","response":{"id":"resp_test","end_turn":false}}"#)
        let changed = event(#"{"type":"response.created","response":{"id":"resp_other"}}"#)
        let second = item.replacingOccurrences(of: "Petak.", with: "Other.")
        for stream in [
            item, item + second + terminal, item + finalized("other") + terminal, finalized("other") + item + terminal,
            partial + terminal, item + unfinished, changed + item + terminal,
            item + event(#"{"type":"response.completed","end_turn":false,"response":{"id":"resp_test"}}"#),
            item + event(#"{"type":"response.canceled"}"#) + terminal
        ] {
            await #expect(throws: Failure.self) { try await planRead(stream) }
        }
    }

    @Test func sparsePlanRepliesFailClosed() async {
        let done = finalized("private")
        let success = event(#"{"type":"response.completed","response":{"status":"completed","output":[]}}"#)
        for stream in [
            done, done + event("[DONE]"), done + finalized("different") + success,
            done + event(#"{"type":"response.completed","response":{}}"#),
            done + event(#"{"type":"response.completed","response":{"id":"r","status":"incomplete"}}"#),
            done + event(#"{"type":"response.completed","response":{"id":"r","error":{"code":"bad"}}}"#),
            done + event(#"{"type":"response.failed"}"#) + success,
            done + event(#"{"type":"response.refusal.done"}"#) + success,
            done + completion(#"{"type":"refusal"}"#),
            done + "event: response.failed\n" + success,
            done + event("{bad JSON") + success,
            finalized("interim", phase: "commentary") + success,
            done.replacingOccurrences(of: "completed", with: "in_progress") + success,
            done.replacingOccurrences(of: "assistant", with: "user") + success,
            event(#"{"type":"response.output_text.done","text":"private"}"#) + success,
            event(#"{"type":"response.output_text.delta","delta":"private"}"#) + success
        ] {
            let failure = await #expect(throws: Failure.self) { try await planRead(stream) }
            #expect(failure?.description.contains("private") == false)
        }
    }

    @Test func directJSONRequiresACompleteResponse() async throws {
        let body = #"{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Ready."}]}]}"#
        #expect(try await planRead(body, mime: "application/json; charset=UTF-8") == "Ready.")
        for bad in [body.replacingOccurrences(of: "completed", with: "in_progress"),
                    #"{"text":"unverified"}"#, #"{"status":"completed","output":[]}"#] {
            await #expect(throws: Failure.self) { try await planRead(bad, mime: "application/json") }
        }
        let relay = http(200, ["Content-Type": "application/json"])
        await #expect(throws: Failure.self) { try await AstraTransport.receive(Bytes(body), response: relay) }
    }

    @Test func onlyTheCompletedEventContributesTokenCounts() async throws {
        let preliminary = event(#"{"type":"response.in_progress","response":{"usage":{"input_tokens":999,"output_tokens":999}}}"#)
        let counts = #"{"input_tokens":5400,"output_tokens":812,"output_tokens_details":{"reasoning_tokens":31},"id":"private"}"#
        let content = #"{"type":"output_text","text":"Petak."}"#
        let stream = preliminary + completion(content, usage: counts) + event("[DONE]")
        let answer = try await AstraTransport.receiveWithUsage(Bytes(stream), response: http())
        #expect(answer.text == "Petak.")
        #expect(answer.usage == AstraTransport.Usage(inputTokens: 5400, outputTokens: 812))
        #expect(try await read(stream) == answer.text)
        let absent = try await AstraTransport.receiveWithUsage(Bytes(preliminary + completion(content)), response: http())
        #expect(absent.usage == nil)
        let incomplete = completion(content, status: "incomplete", usage: counts)
        await #expect(throws: Failure.self) {
            try await AstraTransport.receiveWithUsage(Bytes(incomplete), response: http())
        }
    }

    @Test func optionalUsageNeverForcesASecondRequestOrCreatesAnAssumedZero() async throws {
        let content = #"{"type":"output_text","text":"Petak."}"#
        for raw in ["null", "false", "[]", "{}", #""invalid""#, #"{"input_tokens":12}"#,
                    #"{"input_tokens":false,"output_tokens":1}"#, #"{"input_tokens":1,"output_tokens":"1"}"#,
                    #"{"input_tokens":1.5,"output_tokens":1}"#, #"{"input_tokens":2,"output_tokens":-1}"#,
                    #"{"input_tokens":922001,"output_tokens":1}"#, #"{"input_tokens":1,"output_tokens":16385}"#,
                    #"{"input_tokens":9223372036854775808,"output_tokens":1}"#] {
            let stream = completion(content, usage: raw)
            let answer = try await AstraTransport.receiveWithUsage(Bytes(stream), response: http())
            #expect(answer.text == "Petak.")
            #expect(answer.usage == nil)
        }
        for (input, output) in [(0, 0), (922_000, 16_384)] {
            let raw = #"{"input_tokens":\#(input),"output_tokens":\#(output)}"#
            let answer = try await AstraTransport.receiveWithUsage(Bytes(completion(content, usage: raw)), response: http())
            #expect(answer.usage == AstraTransport.Usage(inputTokens: input, outputTokens: output))
        }
    }

    @Test func readOnlyCommittedAssistantContentIncludingMultilineUTF8() async throws {
        let stream = """
        : keep-alive

        data: {"type":"response.output_text.delta","delta":"interim"}

        data: {"type":"response.output_text.done","text":"interim"}

        event: response.completed
        data: {"type":"response.completed","response":{"status":"completed","error":null,"output":[
        data: {"type":"reasoning"},
        data: {"type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"Working"}]},
        data: {"type":"message","role":"assistant","phase":"final_answer","status":"completed","content":[
        data: {"type":"output_text","text":"¡Sí! "},{"type":"output_text","text":"Petak. 🗓️"}]}]}}

        data: [DONE]

        """
        for delimiter in ["\n", "\r", "\r\n"] {
            let answer = try await read(stream.replacingOccurrences(of: "\n", with: delimiter))
            #expect(answer == "¡Sí! Petak. 🗓️")
        }
    }

    @Test func provisionalTextNeverSurvivesAnUnfinishedOrFailedStream() async {
        let done = event(#"{"type":"response.output_text.done","text":"unconfirmed"}"#)
        let failures: [(String, Reason)] = [
            ("", .interrupted), (event("[DONE]"), .interrupted),
            (event(#"{"type":"response.refusal.delta","delta":"no"}"#), .refused),
            (event(#"{"type":"response.incomplete"}"#), .incomplete),
            (event(#"{"type":"response.failed","response":{"error":{"code":"server_error"}}}"#), .unavailable),
            (event(#"{"type":"error","code":"rate_limit_exceeded"}"#), .rateLimit),
            (event(#"{"type":"response.completed"}"#), .incomplete),
            (completion(#"{"type":"refusal","refusal":"private"}"#), .refused),
            (completion(#"{"type":"output_text","text":"hi"}"#, status: "incomplete"), .incomplete),
            (completion(#"{"type":"output_text","text":" "}"#), .invalidResponse),
            ("event: response.failed\n" + completion(#"{"type":"output_text","text":"hi"}"#), .invalidResponse),
            (event("{bad JSON"), .invalidResponse)
        ]
        for (suffix, reason) in failures {
            let error = await #expect(throws: Failure.self) { try await read(done + suffix) }
            #expect(error?.reason == reason)
            #expect(error?.isRetryable == false)
        }
    }

    @Test func boundedEventsAndOutput() throws {
        var stream = AstraTransport.Events(response: http())
        let content = String(repeating: "x", count: AstraTransport.maximumOutputBytes + 1)
        let large = completion(#"{"type":"output_text","text":"\#(content)"}"#)
        let error = #expect(throws: Failure.self) {
            for byte in large.utf8 { _ = try stream.accept(byte) }
        }
        #expect(error?.reason == .outputSize)
        var line = AstraTransport.Events(response: http())
        #expect(throws: Failure.self) {
            for _ in 0...(4 * 1_024 * 1_024) { _ = try line.accept(97) }
        }
    }

    @Test func transcriptRequiresAnExactTextObjectAndCanRepresentSilence() async throws {
        let json = http(200, ["Content-Type": "application/json; charset=UTF-8"])
        func decode(_ string: String) async throws -> String {
            try await AstraTransport.receive(Bytes(string), response: json, format: .transcript)
        }
        #expect(try await decode(#"{"text":"Petak."}"#) == "Petak.")
        #expect(try await decode(#"{"text":"\t \n"}"#) == "")
        #expect(try await decode(#"{"text":""}"#) == "")
        for invalid in ["", "{}", "[]", #"{"text":null}"#, #"{"text":1}"#, #"{"text":"x","error":{}}"#] {
            await #expect(throws: Failure.self) { try await decode(invalid) }
        }
        await #expect(throws: Failure.self) { try await AstraTransport.receive(Bytes("{}"), response: json) }
    }

    @Test func httpErrorsDoNotExposeServerTextOrSuggestRetriesForBilling() async {
        let headers = ["Retry-After": "9", "x-request-id": "req_123"]
        let failures: [(Int, String, Reason)] = [
            (307, "", .redirected), (401, "", .credentials), (403, "", .permission),
            (429, "project_spend_limit_exceeded", .billing), (429, "credit_balance_exhausted", .billing),
            (429, "subscription_sharing_usage_limit_exceeded", .planLimit),
            (400, "audio_too_large", .inputSize), (404, "model_not_found", .model)
        ]
        for (status, code, reason) in failures {
            let raw = code.isEmpty ? #"{"detail":"private"}"# : #"{"error":{"code":"\#(code)","message":"private"}}"#
            let error = await #expect(throws: Failure.self) {
                try await AstraTransport.receive(Bytes(raw), response: http(status, headers))
            }
            #expect(error?.reason == reason)
            #expect(error?.requestID == "req_123" && error?.statusCode == status)
            #expect(error?.requiresAuthentication == (status == 401))
            #expect(error?.localizedDescription.contains("private") == false)
            #expect(error?.isRetryable == false && error?.retryAfter == nil)
        }
    }

    @Test func retryHintsAccountForServerVetoDatesAndMilliseconds() {
        let headers = ["Retry-After": "8", "retry-after-ms": "2500"]
        let limited = Failure.http(http(429, headers), body: Data())
        #expect(limited.isRetryable && limited.retryAfter == 2.5)
        let veto = Failure.http(http(503, ["Retry-After": "8", "x-should-retry": "false"]), body: Data())
        #expect(!veto.isRetryable && veto.retryAfter == nil)
        let overloaded = Failure.http(http(503, ["retry-after-ms": "-90", "Retry-After": "8"]), body: Data())
        #expect(overloaded.retryAfter == 8)
        let date = http(503, ["Retry-After": "Thu, 01 Jan 1970 00:01:00 GMT"])
        #expect(Failure.delay(date, now: Date(timeIntervalSince1970: 10)) == 50)
        #expect(Failure.delay(http(429, ["Retry-After": "nan"])) == nil)
    }

    @Test func cancelledWorkStopsBeforeEncodingOrAcceptingResults() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: CancellationError.self) { try relay.makeTranscriptionRequest(audio: audio) }
            #expect(throws: CancellationError.self) { try relay.makeRequest(instructions: "", prompt: "Q", audio: nil) }
            await #expect(throws: CancellationError.self) { try await read("") }
        }
        await task.value
    }
}
