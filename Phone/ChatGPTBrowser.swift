import Foundation
import Network

#if os(iOS)
import AuthenticationServices
import UIKit

/// The OS presents OpenAI's browser. WaxJot only receives a one-time
/// authorization code at the loopback endpoint, never the sign-in page.
@MainActor
private final class ChatGPTBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: UIWindow
    private var session: ASWebAuthenticationSession?
    private let callback = ChatGPTLoopback()

    init(window: UIWindow) { self.window = window }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    func open(_ login: ChatGPTLogin) async throws -> ChatGPTCode {
        defer {
            session?.cancel()
            session = nil
        }
        return try await callback.wait(login) { [weak self] url in
            guard let self else { return false }
            // A loopback HTTP redirect cannot be registered as a custom app
            // scheme or a universal link. Let the browser follow it normally.
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: nil) { [weak self] _, error in
                Task { @MainActor in
                    self?.callback.cancel((error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                        ? CancellationError() : ChatGPTSignInError.browser)
                }
            }
            self.session = session
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true
            return session.start()
        }
    }
}

extension ChatGPTLogin {
    @MainActor
    func openBrowser() async throws -> ChatGPTCode {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }), let window = scene.keyWindow else {
            throw ChatGPTSignInError.browser
        }
        // ASWebAuthenticationSession holds its presentation provider weakly.
        let browser = ChatGPTBrowser(window: window)
        defer { withExtendedLifetime(browser) {} }
        return try await browser.open(self)
    }
}
#endif

/// One fresh listener per attempt. Ignore favicon requests, unrelated
/// connections and stale state without consuming the real callback.
@MainActor
final class ChatGPTLoopback {
    private var waiting: CheckedContinuation<ChatGPTCode, Error>?
    private var listener: NWListener?
    private var clients: [UUID: NWConnection] = [:]
    private var timeout: Task<Void, Never>?

    func wait(_ login: ChatGPTLogin, present: @escaping @MainActor @Sendable (URL) -> Bool) async throws -> ChatGPTCode {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard waiting == nil, let listener = try? NWListener(using: parameters) else {
            throw ChatGPTSignInError.browser
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.waiting != nil else { return }
                switch state {
                case .ready:
                    guard let port = self.listener?.port?.rawValue,
                          let url = try? login.authorization(port: port), present(url) else {
                        self.cancel(ChatGPTSignInError.browser)
                        return
                    }
                case .failed, .cancelled, .waiting:
                    self.cancel(ChatGPTSignInError.browser)
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, self.waiting != nil, self.clients.count < 8,
                      case .hostPort(.ipv4(.loopback), _) = connection.endpoint,
                      let port = self.listener?.port?.rawValue else {
                    connection.cancel()
                    return
                }
                let id = UUID()
                self.clients[id] = connection
                connection.start(queue: .main)
                self.receive(id, login: login, port: port, partial: Data())
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    self?.clients.removeValue(forKey: id)?.cancel()
                }
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting = continuation
                if Task.isCancelled {
                    cancel(CancellationError())
                    return
                }
                timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(600))
                    if !Task.isCancelled { self?.cancel(ChatGPTSignInError.expired) }
                }
                listener.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(CancellationError()) }
        }
    }

    private func receive(_ id: UUID, login: ChatGPTLogin, port: UInt16, partial: Data) {
        clients[id]?.receive(minimumIncompleteLength: 1, maximumLength: 16_384 - partial.count) {
            [weak self] bytes, _, done, error in
            Task { @MainActor in
                guard let self, self.clients[id] != nil else { return }
                let data = partial + (bytes ?? Data())
                if data.count < 16_384 && !done && error == nil && data.range(of: Data("\r\n\r\n".utf8)) == nil {
                    self.receive(id, login: login, port: port, partial: data)
                    return
                }
                guard let connection = self.clients.removeValue(forKey: id) else { return }
                do {
                    guard let code = try login.parse(data, port: port) else {
                        self.respond(connection, status: "400 Bad Request")
                        return
                    }
                    self.respond(connection, status: "200 OK")
                    self.complete(.success(code))
                } catch {
                    self.respond(connection, status: "400 Bad Request")
                    self.cancel(error)
                }
            }
        }
    }

    private func respond(_ connection: NWConnection, status: String) {
        let lines = [
            "HTTP/1.1 \(status)", "Cache-Control: no-store", "Referrer-Policy: no-referrer",
            "Content-Security-Policy: default-src 'none'", "Connection: close", "Content-Length: 0", "", ""
        ]
        let response = Data(lines.joined(separator: "\r\n").utf8)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    func cancel(_ error: Error) {
        complete(.failure(error))
    }

    private func complete(_ result: Result<ChatGPTCode, Error>) {
        guard let continuation = waiting else { return }
        waiting = nil
        timeout?.cancel()
        timeout = nil
        listener?.cancel()
        listener = nil
        clients.values.forEach { $0.cancel() }
        clients.removeAll()
        continuation.resume(with: result)
    }
}
