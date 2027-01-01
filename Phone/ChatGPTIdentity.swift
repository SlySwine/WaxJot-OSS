import Foundation
import Security

/// OpenID Connect for a single, pinned issuer. The signing key comes only
/// from its published JWKS, never from a URL or key supplied by the token.
struct ChatGPTIdentity: Decodable, ChatGPTPrivateValue {
    let iss: String
    let sub: String
    let aud: Audience
    let azp: String?
    let exp: Int
    let iat: Int
    let nbf: Int?
    let nonce: String?
    let email: String?

    struct Audience: Decodable {
        let values: [String]

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let single = try? container.decode(String.self) {
                values = [single]
            } else {
                values = try container.decode([String].self)
            }
        }
    }

    static func validate(_ token: String, keys: Data, client: String, nonce: String,
                         returningSubject: String?, refreshing: Bool = false, now: Date = .now) throws -> Self {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        let decoder = JSONDecoder()
        guard token.utf8.count <= 65_536, parts.count == 3,
              let headerData = bytes(parts[0]), let header = try? decoder.decode(Header.self, from: headerData),
              header.alg == "RS256", header.crit == nil, header.b64 != false, !header.kid.isEmpty,
              let set = try? decoder.decode(KeySet.self, from: keys) else {
            throw ChatGPTSignInError.identity
        }
        let matches = set.keys.filter { $0.kid == header.kid }
        guard matches.count == 1, let signingKey = matches[0].publicKey,
              let signature = bytes(parts[2]), SecKeyGetBlockSize(signingKey) == signature.count,
              SecKeyVerifySignature(signingKey, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil),
              let body = bytes(parts[1]), let claims = try? decoder.decode(Self.self, from: body) else {
            throw ChatGPTSignInError.identity
        }
        let time = Int(now.timeIntervalSince1970)
        guard claims.iss == ChatGPTProvider.issuer,
              !claims.sub.isEmpty, claims.sub.utf8.count <= 255,
              returningSubject == nil || claims.sub == returningSubject,
              claims.aud.values.contains(client),
              claims.aud.values.count == 1 || claims.azp == client,
              claims.azp == nil || claims.azp == client,
              claims.exp > time, claims.iat > 0, claims.iat <= time + 5, claims.iat < claims.exp,
              (claims.nbf ?? 0) <= time + 5 else { throw ChatGPTSignInError.identity }
        // Refreshed ID tokens may omit nonce. If present it must be the original.
        if let received = claims.nonce {
            guard ChatGPTProvider.matches(nonce, received) else { throw ChatGPTSignInError.identity }
        } else if !refreshing || returningSubject == nil {
            throw ChatGPTSignInError.identity
        }
        return claims
    }

    private struct Header: Decodable {
        let alg: String
        let kid: String
        let crit: [String]?
        let b64: Bool?
    }

    private struct KeySet: Decodable {
        let keys: [JWK]
    }

    private struct JWK: Decodable {
        let kid: String?
        let kty: String
        let alg: String?
        let use: String?
        let key_ops: [String]?
        let n: String?
        let e: String?

        var publicKey: SecKey? {
            guard kty == "RSA", use == nil || use == "sig", alg == nil || alg == "RS256",
                  key_ops?.contains("verify") != false,
                  let n, let e, let modulus = bytes(n[...]), let exponent = bytes(e[...]),
                  (256...1_024).contains(modulus.count), modulus[0] >= 0x80,
                  (1...4).contains(exponent.count), exponent[0] != 0,
                  exponent.last.map({ $0 % 2 == 1 }) == true, exponent != Data([1]) else { return nil }
            // SecKey imports RSA public keys in PKCS #1 DER format.
            let key = der(0x30, der(0x02, modulus) + der(0x02, exponent))
            let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
            return SecKeyCreateWithData(key as CFData, attributes as CFDictionary, nil)
        }

        private func der(_ tag: UInt8, _ raw: Data) -> Data {
            let data = tag == 2 && raw[0] >= 0x80 ? Data([0]) + raw : raw
            let n = data.count
            let length: [UInt8]
            switch n {
            case 0..<128: length = [UInt8(n)]
            case 128..<256: length = [0x81, UInt8(n)]
            default: length = [0x82, UInt8(n >> 8), UInt8(n & 255)]
            }
            return Data([tag] + length) + data
        }
    }

    private static func bytes(_ value: Substring) -> Data? {
        let base = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = String(repeating: "=", count: (4 - base.utf8.count % 4) % 4)
        guard !base.isEmpty, let data = Data(base64Encoded: base + padding),
              ChatGPTProvider.encode(data) == value else { return nil }
        return data
    }
}
