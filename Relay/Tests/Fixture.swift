import AVFAudio
import Foundation

/// Offline interoperability fixture. No speech, playback or network traffic.
/// Most cases imitate packet lengths. The pause test encodes generated tones
/// so the production splitter can measure real quiet intervals.
@main
enum Fixture {
    private static func writePauses(_ url: URL) throws {
        let output = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 32_000, AVEncoderBitRateKey: 64_000
        ])
        defer { output.close() }
        let block = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 32_000)!
        block.frameLength = 32_000
        let channel = block.floatChannelData!.pointee
        for second in 0..<150 {
            // The first cut moves left, the next right. The intervening
            // section legitimately spans more than sixty seconds.
            for i in 0..<32_000 {
                let quiet = second == 58 || second == 121
                channel[i] = quiet ? 0 : 0.2 * sin(Float(i) * Float.pi / 32)
            }
            try output.write(from: block)
        }
    }

    static func main() async throws {
        let arguments = CommandLine.arguments
        let pauses = arguments[2] == "quietSite" || arguments[2] == "quietRelay"
        let speech = pauses || arguments[2] == "transcribe" || arguments[2] == "siteTranscribe"
        let packets = Int(arguments[3])!
        let start = Int(arguments[4])!
        let duration = Int(arguments[5])!
        let part = Int(arguments[6])!
        if arguments[1] == "build" {
            let frame: [UInt8] = [0xff, 0xf1, 0x54, 0x40, 0x20, 0xff, 0xfc] + Array(repeating: 0x55, count: 256)
            var data = Data()
            for _ in 0..<packets { data.append(contentsOf: frame) }
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".aac")
            defer { try? FileManager.default.removeItem(at: url) }
            if pauses {
                try writePauses(url)
            } else {
                try data.write(to: url, options: .withoutOverwriting)
            }
            let source = try await AstraAudio.open(url: url, shortSections: speech)
            precondition(source.count == (pauses ? 3 : part))
            let section = try await source.segment(at: part - 1)
            if pauses {
                precondition(section.start < 60 && section.end > 120)
                precondition(section.duration > 60 && section.duration <= 63.84)
                FileHandle.standardError.write(Data("Shifted section: \(section.duration) s\n".utf8))
            } else {
                precondition(Int((section.start * 1000).rounded()) == start)
                precondition(Int((section.duration * 1000).rounded()) == duration)
            }
            let attachment = AstraAttachment(mimeType: section.mimeType, data: section.data)
            let token = String(repeating: "A", count: 43)
            let request: URLRequest
            if arguments[2] == "transcribe" || arguments[2] == "quietRelay" {
                let relay = AstraTransport(relay: URL(string: "https://relay.example")!, pairingToken: "wj_" + token)
                request = try relay.makeTranscriptionRequest(audio: attachment)
            } else {
                let site = AstraTransport(site: URL(string: "https://demo.owner.chatgpt.site")!, serviceToken: token,
                                          audioEffort: arguments[2] == "max" ? .max : .low, transcribe: speech)
                if speech {
                    request = try site.makeTranscriptionRequest(audio: attachment)
                } else {
                    request = try site.makeRequest(instructions: AstraOutput.listen,
                        prompt: AstraOutput.request(part: part, duration: section.duration), audio: attachment)
                }
                precondition(request.value(forHTTPHeaderField: "WaxJot-Audio-Options") == "1")
                precondition(request.url?.path() == (speech ? "/v1/audio/transcriptions" : "/v1/responses"))
                precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
                precondition(request.value(forHTTPHeaderField: "OAI-Sites-Authorization") != nil)
            }
            FileHandle.standardOutput.write(request.httpBody!)
            return
        }
        let format: AstraTransport.Format = speech ? .transcript : .events
        let response = HTTPURLResponse(url: URL(string: "https://relay.example")!, statusCode: 200,
                                       httpVersion: nil, headerFields: ["Content-Type": format.mediaType])!
        let (text, usage) = try await AstraTransport.receiveWithUsage(
            FileHandle.standardInput.bytes, response: response, format: format)
        if speech {
            precondition(text == "Petak. ¡Sí!")
            precondition(usage == nil)
        } else {
            precondition(usage == AstraTransport.Usage(inputTokens: 300 + part, outputTokens: 120))
            let words = try AstraOutput.transcript(text, part: part,
                start: Double(start) / 1000, duration: Double(duration) / 1000)
            precondition(words.count == 1 && words[0].text == "Petak. ¡Sí!")
            precondition(Int((words[0].offset * 1000).rounded()) == start + 1)
            precondition(words[0].speaker == "Voice 1 · Part \(part)")
        }
    }
}
