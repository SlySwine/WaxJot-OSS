import Foundation

/// Keep only the fields needed by the picker. A model ID is meaningful only
/// for the ChatGPT grant that returned it, and is never used as a URL.
struct ChatGPTPlanModel: Codable, Equatable, Identifiable, Sendable {
    let slug: String
    let name: String
    let efforts: [ReasoningEffort]
    let defaultEffort: ReasoningEffort
    var id: String { slug }

    init(slug: String, name: String?, levels: [ReasoningEffort]? = nil, preferred: ReasoningEffort? = nil) {
        self.slug = slug
        let display = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = display.isEmpty || display.utf8.count > 256 ||
            display.rangeOfCharacter(from: .controlCharacters) != nil ? slug : display

        // Older catalogs omit reasoning metadata. Only Astra has a documented
        // fixed list here. For unknown models let the model select its default.
        let advertised = levels ?? (slug == ChatGPTProvider.model ? ReasoningEffort.audioChoices : [])
        let choices = advertised.isEmpty ? [ReasoningEffort.automatic] : advertised
        efforts = choices
        if let preferred, choices.contains(preferred) { defaultEffort = preferred }
        else { defaultEffort = choices.contains(.medium) ? .medium : choices[0] }
    }

    static func catalog(from data: Data) throws -> [Self] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["models"] as? [Any] else { throw ChatGPTSignInError.response }

        func effort(_ value: Any?) -> ReasoningEffort? {
            let raw = (value as? [String: Any])?["effort"] as? String ?? value as? String
            guard let raw, let result = ReasoningEffort(rawValue: raw), result != .automatic else { return nil }
            return result
        }
        var seen = Set<String>()
        return rows.compactMap { raw in
            guard let row = raw as? [String: Any], row["visibility"] as? String == "list",
                  let slug = row["slug"] as? String, AstraTransport.validModelID(slug),
                  seen.insert(slug).inserted else { return nil }
            let levels = (row["supported_reasoning_levels"] ?? row["supported_reasoning_efforts"]) as? [Any]
            var known = Set<ReasoningEffort>()
            let choices = levels?.compactMap(effort).filter { known.insert($0).inserted }
            let preferred = effort(row["default_reasoning_level"] ?? row["default_reasoning_effort"])
            return Self(slug: slug, name: row["display_name"] as? String, levels: choices, preferred: preferred)
        }
    }
}

struct ChatGPTGrant: Codable, ChatGPTPrivateValue {
    let access: String
    let refresh: String?
    let idToken: String
    let nonce: String
    let scopes: Set<String>
    let received: Date
    let expires: Date
    let refreshAfter: Date?
    var listedModel: String? // Build 10 stored the display name only after checking the Astra slug.
    // nil is a legacy profile. An empty list blocks use until an explicit
    // catalog check, including if the app closes during token rotation.
    var listedModels: [ChatGPTPlanModel]?

    var availableModels: [ChatGPTPlanModel] {
        if let listedModels { return listedModels }
        guard let listedModel else { return [] }
        return [ChatGPTPlanModel(slug: ChatGPTProvider.model, name: listedModel)]
    }

    var permitted: Bool {
        scopes.contains(ChatGPTProvider.direct) && scopes.contains("resource.invoke")
    }

    var renewable: Bool {
        expires > .now || (refresh != nil && received.addingTimeInterval(30 * 86_400) > .now)
    }
}

struct ChatGPTReply: ChatGPTPrivateValue {
    let status: Int
    let data: Data
}

/// No shared cookie jar, response cache, redirection or credential storage.
/// The only authenticated requests here are OAuth and the model catalog.
private final class ChatGPTTransport: NSObject, URLSessionTaskDelegate {
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func send(_ request: URLRequest) async throws -> ChatGPTReply {
        do {
            let (data, response) = try await session.data(for: request, delegate: self)
            guard let http = response as? HTTPURLResponse, http.url == request.url,
                  data.count <= 2_097_152 else { throw ChatGPTSignInError.response }
            return ChatGPTReply(status: http.statusCode, data: data)
        } catch let error as ChatGPTSignInError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw ChatGPTSignInError.unavailable
        }
    }
}

struct ChatGPTService: Sendable {
    let send: @Sendable (URLRequest) async throws -> ChatGPTReply

    static let live: Self = {
        let transport = ChatGPTTransport()
        return ChatGPTService { try await transport.send($0) }
    }()

    private struct Discovery: Decodable {
        let issuer: String
        let authorization_endpoint: String
        let token_endpoint: String
        let jwks_uri: String
        let revocation_endpoint: String?
    }

    private struct Tokens: Decodable, ChatGPTPrivateValue {
        let access_token: String
        let refresh_token: String?
        let token_type: String
        let expires_in: Int
        let scope: String?
        let id_token: String?
        let earliest_refresh_at: RefreshTime?
    }

    private struct RefreshTime: Decodable {
        let date: Date

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            let text = try? value.decode(String.self)
            if let seconds = (try? value.decode(Double.self)) ?? text.flatMap(Double.init), seconds.isFinite {
                date = Date(timeIntervalSince1970: seconds > 1e12 ? seconds / 1000 : seconds)
            } else if let text, let time = try? Date(text, strategy: .iso8601) {
                date = time
            } else {
                throw ChatGPTSignInError.response
            }
        }
    }

    private func discovery() async throws -> Discovery {
        let reply = try await send(URLRequest(url: URL(string: ChatGPTProvider.discovery)!))
        guard reply.status == 200, let info = try? JSONDecoder().decode(Discovery.self, from: reply.data),
              info.issuer == ChatGPTProvider.issuer, info.authorization_endpoint == ChatGPTProvider.authorize,
              info.token_endpoint == ChatGPTProvider.token, info.jwks_uri == ChatGPTProvider.jwks else {
            throw ChatGPTSignInError.response
        }
        return info
    }

    private func post(_ url: URL, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(ChatGPTProvider.form(fields).utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        return request
    }

    func exchange(_ code: ChatGPTCode, login: ChatGPTLogin, expectedSubject: String?) async throws
        -> (ChatGPTIdentity, ChatGPTGrant) {
        let (claims, credentials) = try await token(
            client: code.client, subject: expectedSubject, nonce: login.nonce,
            fields: ["grant_type": "authorization_code", "code": code.value, "code_verifier": login.verifier,
                     "redirect_uri": code.redirect], previous: nil
        )
        guard let claims else { throw ChatGPTSignInError.identity }
        return (claims, credentials)
    }

    func refresh(_ grant: ChatGPTGrant, client: String, subject: String) async throws -> ChatGPTGrant {
        guard let token = grant.refresh, grant.renewable else { throw ChatGPTSignInError.disconnected }
        guard (grant.refreshAfter ?? .distantPast).timeIntervalSinceNow <= 0 else { throw ChatGPTSignInError.unavailable }
        return try await self.token(
            client: client, subject: subject, nonce: grant.nonce,
            fields: ["grant_type": "refresh_token", "refresh_token": token], previous: grant
        ).1
    }

    private func token(client: String, subject: String?, nonce: String, fields: [String: String],
                       previous: ChatGPTGrant?) async throws -> (ChatGPTIdentity?, ChatGPTGrant) {
        guard !client.isEmpty, client != ChatGPTProvider.newClient else { throw ChatGPTSignInError.identity }
        // Resolve and validate the issuer before exchanging a one-use code or rotating a refresh token.
        _ = try await discovery()
        let keys = try await send(URLRequest(url: URL(string: ChatGPTProvider.jwks)!))
        guard keys.status == 200 else { throw ChatGPTSignInError.unavailable }
        var fields = fields
        fields["client_id"] = client
        fields["resource"] = ChatGPTProvider.resource
        let reply = try await send(post(URL(string: ChatGPTProvider.token)!, fields))
        guard reply.status == 200 else {
            if reply.status >= 500 || reply.status == 429 { throw ChatGPTSignInError.unavailable }
            switch errorCode(reply.data) {
            case "invalid_grant": throw ChatGPTSignInError.invalidGrant
            case "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated",
                 "refresh_token_reused": throw ChatGPTSignInError.disconnected
            default: throw ChatGPTSignInError.response
            }
        }
        let now = Date.now
        guard let tokens = try? JSONDecoder().decode(Tokens.self, from: reply.data),
              tokens.token_type.lowercased() == "bearer", !tokens.access_token.isEmpty,
              tokens.access_token.utf8.allSatisfy({ (33...126).contains($0) }),
              (1...86_400).contains(tokens.expires_in),
              let idToken = tokens.id_token ?? previous?.idToken else { throw ChatGPTSignInError.response }
        let scopes = Set((tokens.scope ?? "").split(separator: " ").map(String.init))
        if previous != nil || scopes.contains("offline_access") {
            guard let refresh = tokens.refresh_token, !refresh.isEmpty else { throw ChatGPTSignInError.response }
        }
        var identity: ChatGPTIdentity?
        if tokens.id_token != nil {
            identity = try ChatGPTIdentity.validate(
                idToken, keys: keys.data, client: client, nonce: nonce,
                returningSubject: subject, refreshing: previous != nil, now: now
            )
        }
        return (identity, ChatGPTGrant(
            access: tokens.access_token, refresh: tokens.refresh_token, idToken: idToken, nonce: nonce,
            scopes: scopes, received: now, expires: now.addingTimeInterval(TimeInterval(tokens.expires_in)),
            refreshAfter: tokens.earliest_refresh_at?.date, listedModels: []
        ))
    }

    func listedModels(for grant: ChatGPTGrant) async throws -> [ChatGPTPlanModel] {
        guard grant.permitted else { throw ChatGPTSignInError.noPermission }
        guard grant.expires > .now else { throw ChatGPTSignInError.noPermission }
        var request = URLRequest(url: URL(string: ChatGPTProvider.catalog)!)
        request.setValue("Bearer " + grant.access, forHTTPHeaderField: "Authorization")
        let response = try await send(request)
        switch response.status {
        case 200: break
        // This GET never sends a refresh token. Admission errors here cannot
        // establish that the renewable session has been revoked.
        case 401: throw ChatGPTSignInError.noPermission
        case 403: throw ChatGPTSignInError.restricted
        case 429: throw ChatGPTSignInError.usageLimit
        default: throw ChatGPTSignInError.unavailable
        }
        return try ChatGPTPlanModel.catalog(from: response.data)
    }

    private func errorCode(_ data: Data) -> String? {
        let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (fields?["error"] as? String) ?? (fields?["error"] as? [String: Any])?["code"] as? String
    }

    func revoke(_ token: String, client: String) async -> Bool {
        for attempt in 0...1 {
            if attempt > 0 {
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return false }
            }
            do {
                let info = try await discovery()
                guard let endpoint = info.revocation_endpoint, let url = URL(string: endpoint),
                      url.scheme == "https", url.host == "auth.openai.com",
                      url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
                      !url.path.isEmpty else { return false }
                var request = post(url, ["token": token, "token_type_hint": "refresh_token", "client_id": client])
                request.timeoutInterval = 6
                let reply = try await send(request)
                if reply.status == 200 { return true }
                if reply.status < 500 { return false }
            } catch is CancellationError { return false }
            catch { continue }
        }
        return false
    }
}
