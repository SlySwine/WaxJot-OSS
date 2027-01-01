#if (os(iOS) && DEBUG) || os(macOS)
import CryptoKit
import Darwin
import Foundation
import Network

/// A private development install can transfer one site credential from a
/// trusted Xcode launch. Neither the private site nor its credential appears
/// in launch arguments. Only public keys and session metadata cross there.
enum SiteHandoff {
    enum Failure: Error {
        case invalid, timeout, stopped, noChannel, noWiFi, noProof, input, noReceipt
    }

    enum Lane: String {
        case console, wifi, container
    }

    struct Offer: Codable {
        let session: UUID
        let mac: Data
        let expires: Int
        let wifi: Bool
        let probe: Bool
        let container: Bool?
        func packetName(_ number: Int) -> String { "wj-\(session.uuidString)-\(number).sealed" }

        init(mac: Data, wifi: Bool, probe: Bool, container: Bool = false) {
            self.container = container ? true : nil
            self.session = UUID()
            self.mac = mac
            self.expires = Int(Date.now.timeIntervalSince1970) + 100
            self.wifi = wifi
            self.probe = probe
        }

        static func from(_ arguments: [String]) throws -> Self {
            guard arguments.contains("-WaxJotPairSite"),
                  let position = arguments.firstIndex(of: "-WaxJotOffer"), position + 1 < arguments.count,
                  arguments[position + 1].utf8.count < 1024,
                  let encoded = Data(base64Encoded: arguments[position + 1]),
                  let offer = try? JSONDecoder().decode(Self.self, from: encoded),
                  offer.mac.count == 32, offer.remaining > 0, offer.remaining <= 120 else { throw Failure.invalid }
            return offer
        }

        private var remaining: TimeInterval { Double(expires) - Date.now.timeIntervalSince1970 }
        var deadline: TimeInterval { SiteHandoff.now + min(remaining, 90) }
        var prefix: String { "WJPAIR1 \(session.uuidString) " }

        func context(_ phone: Data, lane: Lane) -> Data {
            let name = "org.waxjot.site.v1|\(session.uuidString)|\(expires)|\(wifi)|\(probe)|\(lane.rawValue)|"
            return Data(name.utf8) + mac + phone
        }
    }

    struct Credential: Decodable, CustomReflectable, CustomStringConvertible {
        let origin: URL
        let serviceToken: String

        var description: String { "Private site credential" }
        var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    static let exportContext = Data("site pairing receipt v1".utf8)
    static let challenge = Data("verify channel".utf8)
    static let payload = Data("private site".utf8)
    static let commit = Data("commit".utf8)
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Each receipt proves possession of the phone key and is bound to the
    /// launch, route, phase and exact encrypted payload through the HPKE context.
    struct Proof {
        let key: SymmetricKey

        private func content(_ phase: String, _ message: Data) -> Data {
            Data(phase.utf8) + Data(SHA256.hash(data: message))
        }

        func make(_ phase: String, _ message: Data) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: content(phase, message), using: key))
        }

        func verify(_ value: Data, _ phase: String, _ message: Data) throws {
            guard HMAC<SHA256>.isValidAuthenticationCode(value, authenticating: content(phase, message), using: key)
            else { throw Failure.noProof }
        }
    }

    struct Receiver {
        private var box: HPKE.Recipient
        let proof: Proof

        init(offer: Offer, phone: Curve25519.KeyAgreement.PrivateKey, lane: Lane, probe: Data) throws {
            guard probe.count == 32 + 16 + challenge.count else { throw Failure.invalid }
            let identity = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: offer.mac)
            let info = offer.context(phone.publicKey.rawRepresentation, lane: lane)
            box = try HPKE.Recipient(privateKey: phone, ciphersuite: suite, info: info,
                                     encapsulatedKey: Data(probe.prefix(32)), authenticatedBy: identity)
            guard try box.open(Data(probe.dropFirst(32)), authenticating: challenge) == challenge else {
                throw Failure.invalid
            }
            proof = Proof(key: try box.exportSecret(context: exportContext, outputByteCount: 32))
        }

        mutating func open(_ encrypted: Data) throws -> Credential {
            var clear = try box.open(encrypted, authenticating: payload)
            defer { clear.resetBytes(in: clear.indices) }
            guard clear.count < 1024, let value = try? JSONDecoder().decode(Credential.self, from: clear),
                  value.origin.scheme == "https", value.origin.port == nil,
                  value.origin.user == nil, value.origin.password == nil,
                  value.origin.fragment == nil, value.origin.query == nil,
                  value.origin.path.isEmpty || value.origin.path == "/",
                  let host = value.origin.host()?.lowercased(),
                  host.hasSuffix(".chatgpt.site"), host.split(separator: ".").count == 4,
                  value.serviceToken.utf8.count == 43,
                  !value.serviceToken.hasPrefix("sk-"), !value.serviceToken.hasPrefix("wj_"),
                  value.serviceToken.utf8.allSatisfy({
                      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
                  }) else { throw Failure.invalid }
            return value
        }

        mutating func confirm(_ confirmation: Data, sealed: Data) throws {
            let digest = try box.open(confirmation, authenticating: commit)
            guard digest == Data(SHA256.hash(data: sealed)) else { throw Failure.noProof }
        }
    }

    // Bounded I/O used only on the helper or a detached pairing task.
    // Use monotonic deadlines and no buffered stdio or shell interpolation.
    static func wait(_ fd: Int32, until deadline: TimeInterval, writing: Bool = false) throws {
        var item = pollfd(fd: fd, events: Int16(writing ? POLLOUT : POLLIN), revents: 0)
        while now < deadline {
            try Task.checkCancellation()
            let result = Darwin.poll(&item, 1, 150)
            if result < 0 && errno != EINTR { throw Failure.noChannel }
            if result > 0 {
                guard item.revents & item.events != 0 else { throw Failure.noChannel }
                return
            }
        }
        throw Failure.timeout
    }

    static func readLine(_ fd: Int32, until deadline: TimeInterval, limit: Int = 2048) throws -> Data {
        var bytes = Data()
        do {
            while bytes.count < limit {
                try wait(fd, until: deadline)
                var byte: UInt8 = 0
                let count = Darwin.read(fd, &byte, 1)
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard count == 1 else { throw Failure.noChannel }
                if byte == 10 || byte == 13 {
                    if bytes.isEmpty { continue }
                    return bytes
                }
                guard byte != 3, byte != 4 else { throw Failure.stopped }
                bytes.append(byte)
            }
            throw Failure.invalid
        } catch {
            bytes.resetBytes(in: bytes.indices)
            throw error
        }
    }

    static func readSealed(_ fd: Int32, until deadline: TimeInterval) throws -> Data {
        let line = try readLine(fd, until: deadline)
        guard let value = Data(base64Encoded: line) else { throw Failure.invalid }
        return value
    }

    static func write(_ data: Data, to fd: Int32, until deadline: TimeInterval) throws {
        try data.withUnsafeBytes { raw in
            guard let address = raw.baseAddress else { throw Failure.invalid }
            var offset = 0
            while offset < data.count {
                try wait(fd, until: deadline, writing: true)
                let count = Darwin.write(fd, address.advanced(by: offset), data.count - offset)
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard count > 0 else { throw Failure.noChannel }
                offset += count
            }
        }
    }
}

// No discovery or broadcast. Only when explicitly allowed and after a failed
// stdin challenge, bind one socket to a private Wi-Fi address and ephemeral
// port. The helper learns the address solely over the paired launch console.
extension SiteHandoff {
    struct LAN {
        let address: in_addr
        let mask: UInt32
        let index: UInt32

        static func isPrivate(_ address: in_addr) -> Bool {
            let n = UInt32(bigEndian: address.s_addr)
            return n >> 24 == 10 || n >> 20 == 0xac1 || n >> 16 == 0xc0a8
        }

        func contains(_ peer: in_addr) -> Bool {
            let ip = UInt32(bigEndian: peer.s_addr)
            let local = UInt32(bigEndian: address.s_addr)
            return Self.isPrivate(peer) && ip != local && (ip & mask) == (local & mask)
                && (ip & ~mask) != 0 && (ip & ~mask) != ~mask
        }

        static func local(peer: in_addr? = nil) throws -> Self {
            let monitor = NWPathMonitor()
            let ready = DispatchSemaphore(value: 0)
            monitor.pathUpdateHandler = { _ in ready.signal() }
            monitor.start(queue: .global(qos: .userInitiated))
            defer { monitor.cancel() }
            guard ready.wait(timeout: .now() + 2) == .success else { throw Failure.noWiFi }
            let interfaces = monitor.currentPath.availableInterfaces.filter {
                $0.type == .wifi || (peer != nil && $0.type == .wiredEthernet)
            }
            var list: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&list) == 0, let head = list else { throw Failure.noWiFi }
            defer { freeifaddrs(head) }
            var cursor: UnsafeMutablePointer<ifaddrs>? = head
            while let item = cursor?.pointee {
                cursor = item.ifa_next
                guard let addr = item.ifa_addr, let mask = item.ifa_netmask,
                      addr.pointee.sa_family == AF_INET, item.ifa_flags & UInt32(IFF_UP) != 0,
                      let interface = interfaces.first(where: { $0.name == String(cString: item.ifa_name) }) else { continue }
                let ipv4 = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                let bits = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                guard isPrivate(ipv4), bits != 0 else { continue }
                let result = LAN(address: ipv4, mask: UInt32(bigEndian: bits), index: UInt32(interface.index))
                if let peer, !result.contains(peer) { continue }
                return result
            }
            throw Failure.noWiFi
        }

        func socketAddress(_ ip: in_addr, port: UInt16) -> sockaddr_in {
            var value = sockaddr_in()
            value.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            value.sin_family = sa_family_t(AF_INET)
            value.sin_addr = ip
            value.sin_port = port.bigEndian
            return value
        }

        func socket() throws -> Int32 {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            guard fd >= 0 else { throw Failure.noWiFi }
            var enabled: Int32 = 1
            var bound = index
            guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, 4) == 0,
                  setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &bound, 4) == 0,
                  fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                Darwin.close(fd)
                throw Failure.noWiFi
            }
            return fd
        }

        static func withAddress<T>(_ address: inout sockaddr_in,
                                   _ body: (UnsafeMutablePointer<sockaddr>) -> T) -> T {
            withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1, body)
            }
        }
    }
}

extension SiteHandoff {
    private static func report(_ offer: Offer, _ label: String, _ data: Data, until end: TimeInterval) throws {
        // Only protocol metadata and keyed receipts are allowed on this stream.
        let line = offer.prefix + label + " " + data.base64EncodedString() + "\n"
        try write(Data(line.utf8), to: STDOUT_FILENO, until: end)
    }

    private static func accept(offer: Offer, key: Curve25519.KeyAgreement.PrivateKey,
                               until end: TimeInterval) throws -> (Int32, Receiver, Data) {
        let lan = try LAN.local()
        let listener = try lan.socket()
        defer { Darwin.close(listener) }
        var address = lan.socketAddress(lan.address, port: 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard LAN.withAddress(&address, { Darwin.bind(listener, $0, length) }) == 0,
              Darwin.listen(listener, 2) == 0,
              LAN.withAddress(&address, { getsockname(listener, $0, &length) }) == 0 else {
            throw Failure.noWiFi
        }
        let endpoint = withUnsafeBytes(of: address.sin_addr.s_addr) { Data($0) }
            + withUnsafeBytes(of: address.sin_port) { Data($0) }
        try report(offer, "wifi", endpoint, until: end)
        let deadline = min(end, now + 15)
        while now < deadline {
            try wait(listener, until: deadline)
            var peer = sockaddr_in()
            let client = LAN.withAddress(&peer) { Darwin.accept(listener, $0, &length) }
            guard client >= 0 else { continue }
            guard lan.contains(peer.sin_addr),
                  let probe = try? readSealed(client, until: min(deadline, now + 2)),
                  let box = try? Receiver(offer: offer, phone: key, lane: .wifi, probe: probe) else {
                Darwin.close(client)
                continue
            }
            return (client, box, probe)
        }
        throw Failure.noProof
    }

    // Development-device file service, for Xcode versions that bridge
    // stdout only. Only HPKE ciphertext is ever copied. The private key
    // stays in this one launch. Never listen for packets outside it.
    static func readPacket(_ number: Int, offer: Offer, until end: TimeInterval) async throws -> Data {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(offer.packetName(number))
        defer { try? FileManager.default.removeItem(at: path) }
        while now < end {
            try Task.checkCancellation()
            if let handle = try? FileHandle(forReadingFrom: path) {
                defer { try? handle.close() }
                if let bytes = try? handle.read(upToCount: 2048), !bytes.isEmpty,
                   bytes.count < 2048, bytes.last == 10,
                   let data = Data(base64Encoded: Data(bytes.dropLast())) {
                    return data
                }
            }
            try await Task.sleep(for: .milliseconds(90))
        }
        throw Failure.timeout
    }

    static func receive(offer: Offer, save: @MainActor @Sendable (Credential) throws -> Void) async throws {
        let end = offer.deadline
        let key = Curve25519.KeyAgreement.PrivateKey()
        try report(offer, "hello", key.publicKey.rawRepresentation, until: end)
        let fd: Int32
        var box: Receiver
        let probe: Data
        if offer.container == true {
            let test = try await readPacket(1, offer: offer, until: end)
            let verified = try Receiver(offer: offer, phone: key, lane: .container, probe: test)
            (fd, box, probe) = (STDIN_FILENO, verified, test)
        } else if let test = try? readSealed(STDIN_FILENO, until: min(end, now + 5)),
           let verified = try? Receiver(offer: offer, phone: key, lane: .console, probe: test) {
            (fd, box, probe) = (STDIN_FILENO, verified, test)
        } else {
            try Task.checkCancellation()
            guard offer.wifi else { throw Failure.noChannel }
            (fd, box, probe) = try accept(offer: offer, key: key, until: min(end, now + 60))
        }
        defer { if fd != STDIN_FILENO { Darwin.close(fd) } }
        let verified = offer.probe ? "verified" : "ready"
        try report(offer, verified, box.proof.make(verified, probe), until: end)
        if offer.probe { return }

        let encrypted = offer.container == true
            ? try await readPacket(2, offer: offer, until: end)
            : try readSealed(fd, until: end)
        let credential = try box.open(encrypted)
        try report(offer, "prepared", box.proof.make("prepared", encrypted), until: end)
        let confirmation = offer.container == true
            ? try await readPacket(3, offer: offer, until: min(end, now + 20))
            : try readSealed(fd, until: min(end, now + 8))
        try box.confirm(confirmation, sealed: encrypted)
        try Task.checkCancellation()
        guard now < end, Date.now.timeIntervalSince1970 < Double(offer.expires) else { throw Failure.timeout }
        try await save(credential)
        try report(offer, "stored", box.proof.make("stored", encrypted), until: min(end, now + 3))
    }
}
#endif

#if DEBUG && os(iOS)
import SwiftUI
import UIKit

/// Only shown for the explicitly selected private Xcode launch. There is no
/// pairing URL scheme, plaintext import, password field or background listener.
struct SitePairingView: View {
    let done: () -> Void
    @StateObject private var pairing = SitePairingSession()
    @Environment(\.scenePhase) private var scene

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "lock.shield")
                .font(.largeTitle)
                .accessibilityHidden(true)
            Text("Private setup").font(.title.bold())
            Text(pairing.message)
            if pairing.running { ProgressView() }
            Button(pairing.running ? "Cancel" : "Done") {
                pairing.cancel()
                done()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(pairing.running && pairing.committed)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .onAppear { pairing.start() }
        .onDisappear { pairing.cancel() }
        .onChange(of: scene) { _, value in
            if value == .background { pairing.cancel() }
        }
    }
}

@MainActor
private final class SitePairingSession: ObservableObject {
    private static var started = false
    private var task: Task<Void, Never>?
    @Published private(set) var running = false
    @Published private(set) var committed = false
    @Published private(set) var message = "Connecting to your Mac…"

    func start() {
        guard !Self.started else { return }
        Self.started = true
        guard let offer = try? SiteHandoff.Offer.from(ProcessInfo.processInfo.arguments) else {
            message = "No valid setup request. Start a new request from your Mac."
            return
        }
        running = true
        message = offer.probe
            ? "Checking the private connection. This check won’t change your settings."
            : "Keep this screen open while your Mac finishes setup. Cancel if you didn’t request this."
        task = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await SiteHandoff.receive(offer: offer) { [weak self] credential in
                    guard let self else { throw SiteHandoff.Failure.stopped }
                    try self.store(credential)
                }
                await self?.finish(offer.probe ? "Connection verified. No settings changed." : "Private connection saved.")
            } catch {
                await self?.failed()
            }
        }
    }

    func cancel() {
        guard running, !committed else { return }
        task?.cancel()
        finish("Setup cancelled.")
    }

    private func store(_ credential: SiteHandoff.Credential) throws {
        try Task.checkCancellation()
        guard running, !committed, UIApplication.shared.applicationState == .active else {
            throw SiteHandoff.Failure.stopped
        }
        try PairedSite.save(origin: credential.origin, serviceToken: credential.serviceToken)
        committed = true
        // Each successful pairing creates a new Site ID. Require fresh
        // consent before any remote work, including an older generic relay.
        // The startup route check also covers an interruption between writes.
        if (try? ProcessingAccess.load())?.remote != false { try ProcessingAccess.save(nil) }
    }

    private func failed() {
        finish(committed
               ? "Private connection saved. Your Mac may not have received confirmation."
               : "Setup couldn’t be completed. Start a new request from your Mac.")
    }

    private func finish(_ text: String) {
        guard running else { return }
        running = false
        message = text
        task = nil
    }
}
#endif
