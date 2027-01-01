import CryptoKit
import Foundation
import Security

/// Avoid disclosing authentication material in accidental descriptions, dump
/// output or reflected state. The credential store uses Codable separately.
protocol ChatGPTPrivateValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}

extension ChatGPTPrivateValue {
    var description: String { String(describing: Self.self) }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

enum ChatGPTSignInError: Error, LocalizedError, Equatable {
    case storage, browser, expired, denied, response, identity, invalidGrant, disconnected
    case busy, unavailable, noPermission, noModel, usageLimit, restricted

    var errorDescription: String? {
        switch self {
        case .storage: "Can’t access the private account store. Unlock your iPhone and try again."
        case .browser: "Can’t open the secure sign-in window. Try again with WaxJot open."
        case .expired: "This sign-in expired. Start a new sign-in."
        case .denied: "You declined access. You can still use local notes."
        case .response: "Couldn’t confirm the response from OpenAI. Please try again."
        case .identity: "Couldn’t verify the ChatGPT account. Try signing in again."
        case .invalidGrant, .disconnected: "Open Settings and sign in to ChatGPT again."
        case .busy: "Wait for the ChatGPT account update to finish, then try again."
        case .unavailable: "Can’t reach OpenAI right now. Try again later."
        case .noPermission: "ChatGPT plan access isn’t enabled. Review permissions in Settings."
        case .noModel: "No compatible ChatGPT models are listed for this account. Check model availability in Settings."
        case .usageLimit: "Usage limit reached. Check your plan and app limits in ChatGPT."
        case .restricted: "OpenAI limits plan access for this account, workspace or region."
        }
    }
}

enum ChatGPTProvider {
    static let issuer = "https://auth.openai.com"
    static let authorize = issuer + "/api/accounts/authorize"
    static let token = issuer + "/api/accounts/oauth/token"
    static let discovery = issuer + "/.well-known/openid-configuration"
    static let jwks = issuer + "/.well-known/jwks.json"
    static let resource = "https://api.openai.com/v1"
    static let catalog = resource + "/models"
    static let model = "gpt-6.3-astra"
    static let newClient = "dynamic_agent_client"
    static let direct = "chatgpt.tokens.use.direct"
    static let scopes = "openid profile email offline_access resource.invoke " + direct

    static func form(_ parameters: [String: String]) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return parameters.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")"
        }.joined(separator: "&")
    }

    static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ChatGPTSignInError.browser
        }
        return encode(Data(bytes))
    }

    static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func matches(_ expected: String, _ received: String) -> Bool {
        // Both values are fixed-length random ASCII. Compare every byte.
        guard expected.utf8.count == received.utf8.count else { return false }
        return zip(expected.utf8, received.utf8).reduce(UInt8.zero) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

struct ChatGPTCode: ChatGPTPrivateValue {
    let value: String
    let client: String
    let redirect: String
}

struct ChatGPTLogin: ChatGPTPrivateValue {
    let host: String
    let client: String?
    let idHint: String?
    let consent: Bool
    let state: String
    let verifier: String
    let nonce: String
    let expires = Date.now.addingTimeInterval(600)

    init(host: String, client: String?, idHint: String?, consent: Bool) throws {
        self.host = host
        self.client = client
        self.idHint = idHint
        self.consent = consent
        state = try ChatGPTProvider.random()
        nonce = try ChatGPTProvider.random()
        verifier = try ChatGPTProvider.random()
    }

    private func redirect(port: UInt16) -> String { "http://127.0.0.1:\(port)/auth/callback" }

    func authorization(port: UInt16) throws -> URL {
        var fields = [
            "client_id": client ?? ChatGPTProvider.newClient,
            "ext_agent_host_id": host,
            "response_type": "code",
            "redirect_uri": redirect(port: port),
            "scope": ChatGPTProvider.scopes,
            "resource": ChatGPTProvider.resource,
            "state": state, "nonce": nonce,
            "code_challenge_method": "S256",
            "code_challenge": ChatGPTProvider.encode(Data(SHA256.hash(data: Data(verifier.utf8))))
        ]
        if client == nil { fields["agent_name_hint"] = "WaxJot" }
        if client != nil { fields["id_token_hint"] = idHint }
        if consent { fields["prompt"] = "consent" }
        guard port > 0, let url = URL(string: ChatGPTProvider.authorize + "?" + ChatGPTProvider.form(fields)) else {
            throw ChatGPTSignInError.browser
        }
        return url
    }

    // A stray browser request must not claim or terminate the pending transaction.
    func parse(_ request: Data, port: UInt16) throws -> ChatGPTCode? {
        guard Date.now < expires else { throw ChatGPTSignInError.expired }
        guard port != 0, request.count <= 16_384,
              let text = String(data: request, encoding: .ascii),
              let end = text.range(of: "\r\n\r\n") else { return nil }
        let lines = text[..<end.lowerBound].components(separatedBy: "\r\n")
        guard let line = lines.first else { return nil }
        let first = line.components(separatedBy: " ")
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        guard first.count == 3, first[0] == "GET", first[2] == "HTTP/1.1",
              first[1].hasPrefix("/auth/callback?"), !first[1].contains("#"),
              hosts.count == 1,
              hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == "127.0.0.1:\(port)",
              let url = URLComponents(string: first[1].replacingOccurrences(of: "+", with: "%20")),
              let items = url.queryItems else { return nil }
        var values = [String: String]()
        for item in items {
            guard values[item.name] == nil, let value = item.value else { return nil }
            values[item.name] = value
        }
        guard let supplied = values["state"], ChatGPTProvider.matches(state, supplied) else { return nil }
        if let error = values["error"] {
            throw error == "access_denied" ? ChatGPTSignInError.denied : .response
        }
        guard values["iss"] == nil || values["iss"] == ChatGPTProvider.issuer,
              let issued = values["client_id"] ?? client, !issued.isEmpty, issued.utf8.count <= 512,
              issued.utf8.allSatisfy({ (33...126).contains($0) }),
              issued != ChatGPTProvider.newClient, client == nil || issued == client,
              let code = values["code"], !code.isEmpty, code.utf8.count <= 8_192 else {
            throw ChatGPTSignInError.response
        }
        return ChatGPTCode(value: code, client: issued, redirect: redirect(port: port))
    }
}
