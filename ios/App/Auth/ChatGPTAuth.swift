import CryptoKit
import Foundation

struct SignInError: Error, LocalizedError, Equatable {
    let message: String
    var needsSignIn = false
    var errorDescription: String? { message }
}

/// Values from the build configuration. Empty means OpenAI's open-source flow, which registers a
/// client for the user at first sign-in.
struct ChatGPTConfiguration: Sendable {
    var clientID = ""
    var redirectHost = ""
    var redirectPath = ""

    /// A client that OpenAI issued in advance, with an HTTPS callback into this app.
    var isPreregistered: Bool { !clientID.isEmpty && !redirectHost.isEmpty && !redirectPath.isEmpty }

    static var fromBundle: ChatGPTConfiguration {
        func value(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }
        return ChatGPTConfiguration(clientID: value("ChatGPTClientID"), redirectHost: value("ChatGPTRedirectHost"),
                                    redirectPath: value("ChatGPTRedirectPath"))
    }
}

/// Sign in with ChatGPT, with permission to use the ChatGPT plan, as OpenAI documents it:
/// https://developers.openai.com/siwc/token-sharing-open-source/sign-in
///
/// Tokens are only sent to auth.openai.com and api.openai.com, and are kept in the Keychain.
actor ChatGPTAuth {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let appName = "rayban-translator"
    static let registrationClient = "dynamic_agent_client"
    static let planScope = "chatgpt.tokens.use.direct"
    static let scopes = "openid profile email offline_access resource.invoke \(planScope)"

    private static let refreshMargin = 300.0
    private static let deadRefreshCodes: Set<String> = [
        "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
        "refresh_token_invalidated", "refresh_token_reused",
    ]

    struct Record: Codable, Equatable, Sendable {
        var hostID: String
        var clientID: String?
        var subject: String?
        var email: String?
        var idToken: String?
        var accessToken: String?
        var refreshToken: String?
        var expiresAt: Date?
    }

    /// One sign-in attempt. The secrets live only as long as the attempt.
    struct Attempt: Sendable {
        let state = randomToken()
        let nonce = randomToken()
        let verifier = randomToken()

        var challenge: String { Data(SHA256.hash(data: Data(verifier.utf8))).base64URL }
    }

    struct Tokens: Decodable, Sendable {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let expiresIn: Double?
        let scope: String?

        enum CodingKeys: String, CodingKey {
            case scope
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case idToken = "id_token"
            case expiresIn = "expires_in"
        }
    }

    typealias HTTP = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    nonisolated let configuration: ChatGPTConfiguration
    private let store: any SecretStore
    private let http: HTTP
    private var cached: Record?
    private var refresh: Task<Record, any Error>?

    init(configuration: ChatGPTConfiguration = .fromBundle, store: any SecretStore = Keychain(account: "default"),
         http: @escaping HTTP = { try await URLSession.shared.data(for: $0) }) {
        self.configuration = configuration
        self.store = store
        self.http = http
    }

    // MARK: Stored state

    private func record() throws -> Record {
        if let cached { return cached }
        if let data = try store.read(), let saved = try? JSONDecoder().decode(Record.self, from: data) {
            cached = saved
            return saved
        }
        // OpenAI wants one stable ID per installation, fixed before the first sign-in.
        let new = Record(hostID: "urn:uuid:\(UUID().uuidString.lowercased())")
        try save(new)
        return new
    }

    private func save(_ record: Record) throws {
        try store.write(JSONEncoder().encode(record))
        cached = record
    }

    /// The signed-in account, or nil.
    func account() -> String? {
        guard let record = try? record(), record.refreshToken != nil else { return nil }
        return record.email.flatMap { $0.isEmpty ? nil : $0 } ?? "ChatGPT account"
    }

    // MARK: Sign-in

    func authorizationURL(_ attempt: Attempt, redirect: String) throws -> URL {
        let record = try record()
        let known = configuration.isPreregistered ? configuration.clientID : record.clientID
        var query = [
            "client_id": known ?? Self.registrationClient,
            "ext_agent_host_id": record.hostID,
            "response_type": "code",
            "redirect_uri": redirect,
            "scope": Self.scopes,
            "resource": Self.resource,
            "state": attempt.state,
            "nonce": attempt.nonce,
            "code_challenge_method": "S256",
            "code_challenge": attempt.challenge,
        ]
        if known == nil {
            query["agent_name_hint"] = Self.appName
        } else if let hint = record.idToken {
            query["id_token_hint"] = hint
        }
        return URL(string: "\(Self.issuer)/api/accounts/authorize?\(Self.form(query))")!
    }

    /// The callback's parameters if it belongs to this attempt, or nil.
    static func callback(_ url: URLComponents, state: String) -> [String: String]? {
        let answer = Dictionary((url.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
        guard answer["state"] == state, answer["code"] != nil || answer["error"] != nil else { return nil }
        return answer
    }

    func finish(_ attempt: Attempt, answer: [String: String], redirect: String) async throws {
        if let error = answer["error"] {
            throw SignInError(message: error == "access_denied" ? "Sign-in was declined."
                              : "ChatGPT sign-in was not completed: \(error)")
        }
        var record = try record()
        let known = configuration.isPreregistered ? configuration.clientID : record.clientID
        let returned = answer["client_id"]
        if let known, let returned, returned != known {
            throw SignInError(message: "ChatGPT returned a different client than this iPhone registered. Try again.")
        }
        guard let code = answer["code"], let client = known ?? returned, client != Self.registrationClient else {
            throw SignInError(message: "ChatGPT did not return a client ID, so registration is incomplete.")
        }
        let tokens = try await requestTokens([
            "grant_type": "authorization_code", "client_id": client, "code": code,
            "code_verifier": attempt.verifier, "redirect_uri": redirect, "resource": Self.resource,
        ])
        let (keyData, _) = try await http(URLRequest(url: URL(string: "\(Self.issuer)/.well-known/jwks.json")!))
        let claims = try IDToken.verify(tokens.idToken ?? "", keys: JSONDecoder().decode(KeySet.self, from: keyData),
                                        issuer: Self.issuer, audience: client, nonce: attempt.nonce)
        if let subject = record.subject, subject != claims.subject {
            throw SignInError(message: "That is a different ChatGPT account. Choose Forget Account first to switch.")
        }
        guard (tokens.scope ?? "").split(separator: " ").contains(Substring(Self.planScope)) else {
            throw SignInError(message: "Signed in, but permission to use the ChatGPT plan was not granted. "
                              + "Sign in again and allow it.")
        }
        guard tokens.refreshToken != nil else {
            throw SignInError(message: "ChatGPT did not return a refresh token. Try signing in again.")
        }
        record.clientID = client
        record.subject = claims.subject
        record.email = claims.email
        Self.apply(tokens, to: &record)
        try save(record)
    }

    // MARK: Tokens

    /// A usable access token, refreshed when it is close to expiring.
    func accessToken() async throws -> String {
        let record = try record()
        guard record.refreshToken != nil else {
            throw SignInError(message: "Not signed in with ChatGPT.", needsSignIn: true)
        }
        if let token = record.accessToken, let expiry = record.expiresAt,
           expiry.timeIntervalSinceNow > Self.refreshMargin {
            return token
        }
        // Refresh tokens rotate, so concurrent callers must share one refresh.
        let task = refresh ?? Task { try await self.refreshed(record) }
        refresh = task
        defer { refresh = nil }
        return try await task.value.accessToken ?? ""
    }

    private func refreshed(_ old: Record) async throws -> Record {
        var record = old
        do {
            let tokens = try await requestTokens([
                "grant_type": "refresh_token", "client_id": old.clientID ?? "",
                "refresh_token": old.refreshToken ?? "", "resource": Self.resource,
            ])
            // Signed out while the request was running.
            guard cached?.refreshToken == old.refreshToken else { throw CancellationError() }
            Self.apply(tokens, to: &record)
        } catch let error as SignInError where error.needsSignIn {
            record.accessToken = nil
            record.refreshToken = nil
            try save(record)
            throw error
        }
        try save(record)
        return record
    }

    private static func apply(_ tokens: Tokens, to record: inout Record) {
        record.accessToken = tokens.accessToken
        record.refreshToken = tokens.refreshToken ?? record.refreshToken
        record.idToken = tokens.idToken ?? record.idToken
        record.expiresAt = Date(timeIntervalSinceNow: tokens.expiresIn ?? 3600)
    }

    private func requestTokens(_ form: [String: String]) async throws -> Tokens {
        let (data, response) = try await post("\(Self.issuer)/api/accounts/oauth/token", form)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200 { return try JSONDecoder().decode(Tokens.self, from: data) }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let code = (body?["error"] as? [String: Any])?["code"] as? String ?? body?["error"] as? String ?? ""
        if form["grant_type"] == "refresh_token", Self.deadRefreshCodes.contains(code) {
            throw SignInError(message: "The ChatGPT sign-in has expired or was revoked. Sign in again.",
                              needsSignIn: true)
        }
        throw SignInError(message: "ChatGPT sign-in failed: HTTP \(status) \(code)")
    }

    private func post(_ url: String, _ form: [String: String]) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.form(form).utf8)
        return try await http(request)
    }

    /// Revokes and deletes the tokens. Returns whether OpenAI confirmed the revocation.
    /// Forgetting also drops the registered client, which allows a different account.
    func signOut(forget: Bool = false) async throws -> Bool {
        var record = try record()
        let token = record.refreshToken
        let client = record.clientID ?? ""
        record.accessToken = nil
        record.refreshToken = nil
        record.idToken = nil
        record.expiresAt = nil
        if forget { record = Record(hostID: record.hostID) }
        try save(record)
        guard let token else { return true }
        let answer = try? await post("\(Self.issuer)/api/accounts/oauth/revoke", [
            "token": token, "token_type_hint": "refresh_token", "client_id": client,
        ])
        return (answer?.1 as? HTTPURLResponse)?.statusCode == 200
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func form(_ fields: [String: String]) -> String {
        fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")"
        }.joined(separator: "&")
    }
}

private func randomToken() -> String {
    SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64URL
}
