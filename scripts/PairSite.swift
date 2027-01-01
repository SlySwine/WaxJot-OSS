#if os(macOS)
import CryptoKit
import Darwin
import Foundation

// Build with Phone/PrivateHandoff.swift. This helper makes no OpenAI request.
// PairSite --device <UDID> --bundle <bundle-id> [--probe] [--allow-wifi | --container]
// Only after READY, provide one JSON object plus newline through stdin.
// Never put a credential or private origin in arguments, files, or the shell.
@main
private enum PairSite {
    typealias Failure = SiteHandoff.Failure

    private struct Sender {
        private var box: HPKE.Sender
        let proof: SiteHandoff.Proof
        let probe: Data

        init(offer: SiteHandoff.Offer, mac: Curve25519.KeyAgreement.PrivateKey,
             phone: Data, lane: SiteHandoff.Lane) throws {
            let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: phone)
            box = try HPKE.Sender(recipientKey: key, ciphersuite: SiteHandoff.suite,
                                  info: offer.context(phone, lane: lane), authenticatedBy: mac)
            proof = SiteHandoff.Proof(key: try box.exportSecret(context: SiteHandoff.exportContext, outputByteCount: 32))
            let challenge = SiteHandoff.challenge
            let sealed = try box.seal(challenge, authenticating: challenge)
            probe = box.encapsulatedKey + sealed
        }

        mutating func privateInput(until end: TimeInterval) throws -> Data {
            guard end - SiteHandoff.now > 10 else { throw Failure.timeout }
            status("READY")
            var line = try SiteHandoff.readLine(STDIN_FILENO, until: end, limit: 1024)
            defer { line.resetBytes(in: line.indices) }
            guard line.first == 123, line.last == 125 else { throw Failure.input }
            return try box.seal(line, authenticating: SiteHandoff.payload)
        }

        mutating func confirm(_ encrypted: Data) throws -> Data {
            try box.seal(Data(SHA256.hash(data: encrypted)), authenticating: SiteHandoff.commit)
        }
    }

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        do { try launch() }
        catch {
            switch error {
            case Failure.noReceipt: status("RECEIPT_MISSING")
            case Failure.noWiFi: status("NO_WIFI")
            case Failure.noChannel: status("NO_CHANNEL")
            case Failure.timeout: status("TIMEOUT")
            case Failure.input: status("INVALID_INPUT")
            default: status("NOT_PAIRED")
            }
            exit(EXIT_FAILURE)
        }
    }

    // No arbitrary error descriptions, console forwarding or secret output.
    private static func status(_ text: StaticString) {
        FileHandle.standardOutput.write(Data(("\(text)\n").utf8))
    }

    private static func launch() throws {
        let args = CommandLine.arguments
        let flags = Set(args.dropFirst(5))
        guard (5...7).contains(args.count), args[1] == "--device", args[3] == "--bundle",
              args[2].range(of: "^[A-Fa-f0-9][A-Fa-f0-9-]{15,63}$", options: .regularExpression) != nil,
              args[4].range(of: "^[A-Za-z0-9][A-Za-z0-9.-]{1,180}$", options: .regularExpression) != nil,
              flags.count == args.count - 5, flags.isSubset(of: ["--probe", "--allow-wifi", "--container"]),
              !(flags.contains("--allow-wifi") && flags.contains("--container")) else {
            throw Failure.input
        }

        let mac = Curve25519.KeyAgreement.PrivateKey()
        let offer = SiteHandoff.Offer(mac: mac.publicKey.rawRepresentation, wifi: flags.contains("--allow-wifi"),
                                      probe: flags.contains("--probe"), container: flags.contains("--container"))
        let end = offer.deadline
        // Refuse file-based input. An interactive caller must wait for READY.
        var previous = termios()
        let terminal = !offer.probe && isatty(STDIN_FILENO) == 1
        if terminal {
            guard tcgetattr(STDIN_FILENO, &previous) == 0 else { throw Failure.input }
            var secure = previous
            cfmakeraw(&secure)
            guard tcsetattr(STDIN_FILENO, TCSAFLUSH, &secure) == 0 else { throw Failure.input }
        } else if !offer.probe {
            var input = stat()
            guard fstat(STDIN_FILENO, &input) == 0,
                  (input.st_mode & S_IFMT) == S_IFIFO || (input.st_mode & S_IFMT) == S_IFSOCK else {
                throw Failure.input
            }
        }
        defer {
            if terminal { tcsetattr(STDIN_FILENO, TCSAFLUSH, &previous) }
        }

        let input = Pipe()
        let output = Pipe()
        let console = input.fileHandleForWriting.fileDescriptor
        let reports = output.fileHandleForReading.fileDescriptor
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        child.arguments = [
            "devicectl", "device", "process", "launch", "--device", args[2], "--console",
            "--timeout", "110", args[4], "--", "-WaxJotPairSite", "-WaxJotOffer",
            try JSONEncoder().encode(offer).base64EncodedString()
        ]
        child.environment = [
            "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8"
        ]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            // The console command is time bounded. Never send a termination
            // signal, which devicectl could forward to a running recorder.
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }

        func report(by deadline: TimeInterval) throws -> (String, Data) {
            while SiteHandoff.now < deadline {
                let raw = try SiteHandoff.readLine(reports, until: deadline, limit: 32_768)
                guard raw.starts(with: offer.prefix.utf8) else { continue }
                let data = raw.dropFirst(offer.prefix.utf8.count)
                guard let space = data.firstIndex(of: 32),
                      let phase = String(data: data[..<space], encoding: .ascii),
                      let value = Data(base64Encoded: Data(data[(space + 1)...])) else {
                    throw Failure.noProof
                }
                return (phase, value)
            }
            throw Failure.timeout
        }

        var packet = 0
        func send(_ cipher: Data, to fd: Int32) throws {
            if offer.container == true {
                packet += 1
                let files = FileManager.default
                let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? files.removeItem(at: folder) }
                let file = folder.appendingPathComponent(offer.packetName(packet))
                try (cipher.base64EncodedData() + Data([10])).write(to: file, options: .withoutOverwriting)
                let transfer = Process()
                transfer.executableURL = child.executableURL
                transfer.environment = child.environment
                transfer.arguments = [
                    "devicectl", "device", "copy", "to", "--device", args[2], "--timeout", "13",
                    "--domain-type", "appDataContainer", "--domain-identifier", args[4],
                    "--source", file.path, "--destination", "tmp/" + file.lastPathComponent
                ]
                transfer.standardInput = FileHandle.nullDevice
                transfer.standardOutput = FileHandle.nullDevice
                transfer.standardError = FileHandle.nullDevice
                try transfer.run()
                transfer.waitUntilExit()
                guard transfer.terminationStatus == 0 else { throw Failure.noChannel }
                return
            }
            try SiteHandoff.write(cipher.base64EncodedData() + Data([10]), to: fd, until: min(end, SiteHandoff.now + 5))
        }

        let start: String, key: Data
        do { (start, key) = try report(by: min(end, SiteHandoff.now + 22)) }
        catch { status("NO_HELLO"); throw error }
        guard start == "hello", key.count == 32 else { throw Failure.noProof }
        var sender = try Sender(offer: offer, mac: mac, phone: key, lane: offer.container == true ? .container : .console)
        var stream = console
        defer { if stream != console { Darwin.close(stream) } }
        do { try send(sender.probe, to: console) }
        catch { if !offer.wifi { throw Failure.noChannel } }
        var reply: (String, Data)
        do { reply = try report(by: min(end, SiteHandoff.now + 15)) }
        catch { status("NO_RESPONSE"); throw error }
        if reply.0 == "wifi" {
            guard offer.wifi else { throw Failure.noWiFi }
            do { stream = try connect(reply.1, until: min(end, SiteHandoff.now + 9)) }
            catch { status("NO_LINK"); throw error }
            sender = try Sender(offer: offer, mac: mac, phone: key, lane: .wifi)
            try send(sender.probe, to: stream)
            reply = try report(by: min(end, SiteHandoff.now + 5))
        }
        let phase = offer.probe ? "verified" : "ready"
        guard reply.0 == phase else { throw Failure.noProof }
        try sender.proof.verify(reply.1, phase, sender.probe)
        if offer.container == true { status("CONTAINER") }
        else if stream == console { status("CONSOLE") } else { status("WIFI") }
        if offer.probe {
            status("VERIFIED")
            return
        }
        let encrypted = try sender.privateInput(until: end - (offer.container == true ? 30 : 10))
        try send(encrypted, to: stream)
        let prepared = try report(by: min(end, SiteHandoff.now + 8))
        guard prepared.0 == "prepared" else { throw Failure.noProof }
        try sender.proof.verify(prepared.1, "prepared", encrypted)
        try send(sender.confirm(encrypted), to: stream)
        do {
            let stored = try report(by: min(end, SiteHandoff.now + 8))
            guard stored.0 == "stored" else { throw Failure.noProof }
            try sender.proof.verify(stored.1, "stored", encrypted)
        } catch { throw Failure.noReceipt }
        status("PAIRED")
    }

    private static func connect(_ data: Data, until end: TimeInterval) throws -> Int32 {
        guard data.count == 6 else { throw Failure.noWiFi }
        let ip = in_addr(s_addr: data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        let port = UInt16(bigEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt16.self) })
        guard port >= 1024 else { throw Failure.noWiFi }
        let lan = try SiteHandoff.LAN.local(peer: ip)
        let fd = try lan.socket()
        do {
            var addr = lan.socketAddress(ip, port: port)
            let result = SiteHandoff.LAN.withAddress(&addr) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
            guard result == 0 || errno == EINPROGRESS else { throw Failure.noWiFi }
            try SiteHandoff.wait(fd, until: end, writing: true)
            var error: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else { throw Failure.noWiFi }
            return fd
        } catch {
            Darwin.close(fd)
            throw error
        }
    }
}
#endif
