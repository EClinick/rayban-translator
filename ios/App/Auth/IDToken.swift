import Foundation
import Security

extension Data {
    init?(base64URL text: some StringProtocol) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }

    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

struct KeySet: Decodable, Sendable {
    struct Key: Decodable, Sendable {
        let kty: String
        let kid: String?
        let n: String?
        let e: String?
    }

    let keys: [Key]
}

/// Checks an OpenID Connect ID token: RS256 signature, issuer, audience, expiry and nonce.
enum IDToken {
    struct Claims: Equatable, Sendable {
        let subject: String
        let email: String
    }

    struct Invalid: Error, Equatable, LocalizedError {
        let reason: String
        var errorDescription: String? { "ChatGPT returned an ID token that failed validation: \(reason)." }
    }

    static func verify(_ token: String, keys: KeySet, issuer: String, audience: String, nonce: String,
                       now: Date = .now) throws -> Claims {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let header = json(parts[0]), let claims = json(parts[1]),
              let signature = Data(base64URL: parts[2]) else { throw Invalid(reason: "malformed") }
        guard header["alg"] as? String == "RS256" else { throw Invalid(reason: "unexpected algorithm") }
        let kid = header["kid"] as? String
        guard let key = keys.keys.first(where: { $0.kty == "RSA" && (kid == nil || $0.kid == kid) }),
              let publicKey = publicKey(key) else { throw Invalid(reason: "unknown signing key") }
        guard SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil)
        else { throw Invalid(reason: "bad signature") }

        guard claims["iss"] as? String == issuer else { throw Invalid(reason: "wrong issuer") }
        let audiences = claims["aud"] as? [String] ?? [claims["aud"] as? String].compactMap { $0 }
        guard audiences.contains(audience) else { throw Invalid(reason: "wrong audience") }
        let leeway = 60.0
        guard let expiry = claims["exp"] as? Double, expiry + leeway > now.timeIntervalSince1970
        else { throw Invalid(reason: "expired") }
        guard claims["nonce"] as? String == nonce else { throw Invalid(reason: "wrong nonce") }
        guard let subject = claims["sub"] as? String, !subject.isEmpty else { throw Invalid(reason: "no subject") }
        return Claims(subject: subject, email: claims["email"] as? String ?? "")
    }

    private static func json(_ part: Substring) -> [String: Any]? {
        Data(base64URL: part).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private static func publicKey(_ key: KeySet.Key) -> SecKey? {
        guard let n = key.n.flatMap({ Data(base64URL: $0) }), let e = key.e.flatMap({ Data(base64URL: $0) })
        else { return nil }
        let pkcs1 = der(0x30, der(0x02, unsigned(n)) + der(0x02, unsigned(e)))
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        return SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, nil)
    }

    /// DER integers are signed, so a leading 1 bit needs a zero byte in front.
    private static func unsigned(_ value: Data) -> Data {
        value.first.map { $0 >= 0x80 } == true ? Data([0]) + value : value
    }

    private static func der(_ tag: UInt8, _ content: Data) -> Data {
        var length = Data()
        if content.count < 0x80 {
            length.append(UInt8(content.count))
        } else {
            let bytes = withUnsafeBytes(of: content.count.bigEndian) { Data($0.drop { $0 == 0 }) }
            length.append(0x80 | UInt8(bytes.count))
            length.append(bytes)
        }
        return Data([tag]) + length + content
    }
}
