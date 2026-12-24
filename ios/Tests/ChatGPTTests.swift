import Foundation
import Network
import Security
import Synchronization
import Testing
@testable import RayBanTranslator

struct ModelSelectionTests {
    private func catalog(_ json: String) throws -> ModelCatalog {
        try JSONDecoder().decode(ModelCatalog.self, from: Data(json.utf8))
    }

    @Test func picksTheNewestListedSmallModel() throws {
        let catalog = try catalog("""
            {"models": [{"slug": "gpt-6-sol", "visibility": "list"},
                        {"slug": "gpt-5.6-luna", "visibility": "list"},
                        {"slug": "gpt-6-luna", "visibility": "list",
                         "supported_reasoning_levels": [{"effort": "medium"}, {"effort": "low"}]},
                        {"slug": "gpt-9-luna", "visibility": "hide"}]}
            """)
        let fastest = try #require(catalog.fastest)
        #expect(fastest.slug == "gpt-6-luna")
        #expect(ModelCatalog.lowestEffort(of: fastest) == "low")
        #expect(ModelCatalog.lowestEffort(of: catalog.models[0]) == nil)
    }

    @Test func prefersTheFastVariantAndComparesVersionsAsNumbers() {
        func pick(_ slugs: String...) -> String? {
            ModelCatalog(models: slugs.map { .init(slug: $0, visibility: "list") }).fastest?.slug
        }
        #expect(pick("gpt-6-luna-fast", "gpt-6-luna") == "gpt-6-luna-fast")
        #expect(pick("gpt-6.2-luna", "gpt-6.10-luna") == "gpt-6.10-luna")
        #expect(pick("gpt-6-luna", "gpt-6.1-mini") == "gpt-6.1-mini")
        #expect(pick("gpt-6-sol", "gpt-7-sol") == "gpt-6-sol")
        #expect(pick() == nil)
    }
}

struct ResponsesStreamTests {
    private func parse(_ text: String) throws -> [ResponsesStream.Event] {
        var stream = ResponsesStream()
        return try text.utf8.compactMap { try stream.add($0) }
    }

    @Test func readsDeltasAndUsage() throws {
        let events = try parse("""
            event: response.created\r
            data: {"type":"response.created"}\r
            \r
            data: {"type":"response.output_text.delta","delta":"สวัส"}

            data: {"type":"response.output_text.delta","delta":"ดี\u{2028}ครับ"}

            : comment
            data:{"type":"response.completed","response":{"model":"gpt-6-luna","usage":{"input_tokens":90,\
            "input_tokens_details":{"cached_tokens":5},"output_tokens":12,"output_tokens_details":{"reasoning_tokens":3}}}}

            data: [DONE]

            """)
        #expect(events == [
            .delta("สวัส"), .delta("ดี\u{2028}ครับ"),
            .completed(TokenUsage(model: "gpt-6-luna", inputTokens: 90, cachedTokens: 5, outputTokens: 12, reasoningTokens: 3)),
        ])
    }

    @Test func reportsAUsageLimitInsideTheStream() {
        #expect(throws: TranslationFailure.usageLimit) {
            try parse("""
                data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}

                """)
        }
        #expect(throws: TranslationFailure.refused(status: 200, detail: "content_filter")) {
            try parse("""
                data: {"type":"response.incomplete","response":{"incomplete_details":{"reason":"content_filter"}}}

                """)
        }
    }

    @Test func requestFollowsThePlanUsageRules() throws {
        let data = try ChatGPTTranslator.body("สวัสดี", .thai, .english, model: "gpt-6-luna", effort: "low")
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["store"] as? Bool == false)
        #expect(body["stream"] as? Bool == true)
        #expect(Set(body.keys) == ["model", "instructions", "input", "store", "stream", "reasoning"])
    }

    @Test func instructionsNameBothLanguagesAndDescribeOnlyTheTarget() {
        for source in Language.allCases {
            for target in Language.allCases where target != source {
                let text = ChatGPTTranslator.instructions(source, target)
                #expect(text.contains("from \(source.promptName) to \(target.promptName) for speaking aloud."))
                #expect(text.contains("Simplified characters") == (target == .chinese))
                #expect(text.contains("です/ます") == (target == .japanese))
                #expect(text.contains("Thai script") == (target == .thai))
                #expect(text.hasSuffix("Output only the translation."))
            }
        }
    }
}

private final class MemoryStore: SecretStore {
    private let data = Mutex<Data?>(nil)
    func read() -> Data? { data.withLock { $0 } }
    func write(_ new: Data) { data.withLock { $0 = new } }
}

/// Stands in for auth.openai.com and signs real ID tokens with a throwaway key.
private final class FakeOpenAI: Sendable {
    static let client = "oaiapp_test"
    let requests = Mutex<[(url: String, form: [String: String])]>([])
    let nonce = Mutex("")
    let scope: String
    let refreshError: String?
    nonisolated(unsafe) private let key: SecKey

    init(scope: String = ChatGPTAuth.scopes, refreshError: String? = nil) throws {
        self.scope = scope
        self.refreshError = refreshError
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary
        key = try #require(SecKeyCreateRandomKey(attributes, nil))
    }

    var keys: String {
        // PKCS#1: SEQUENCE { INTEGER n (257 bytes with its sign byte), INTEGER e }.
        let data = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        let modulus = Data(data.dropFirst(9).prefix(256))
        return #"{"keys":[{"kty":"RSA","kid":"k","n":"\#(modulus.base64URL)","e":"AQAB"}]}"#
    }

    func token(_ changes: [String: Any] = [:]) throws -> String {
        var claims: [String: Any] = ["iss": ChatGPTAuth.issuer, "aud": Self.client, "sub": "user-1", "email": "a@example.com",
                                     "nonce": nonce.withLock { $0 }, "exp": Date.now.timeIntervalSince1970 + 600]
        claims.merge(changes) { $1 }
        let signed = Data(#"{"alg":"RS256","kid":"k"}"#.utf8).base64URL + "."
            + (try JSONSerialization.data(withJSONObject: claims)).base64URL
        let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(signed.utf8) as CFData, nil)! as Data
        return signed + "." + signature.base64URL
    }

    @Sendable func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!.absoluteString
        var body = URLComponents()
        body.percentEncodedQuery = request.httpBody.map { String(decoding: $0, as: UTF8.self) }
        let form = Dictionary(uniqueKeysWithValues: (body.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        requests.withLock { $0.append((url, form)) }
        var status = 200
        var text = "{}"
        if url.hasSuffix("jwks.json") {
            text = keys
        } else if form["grant_type"] == "refresh_token", let refreshError {
            status = 400
            text = #"{"error":"\#(refreshError)"}"#
        } else if form["grant_type"] == "refresh_token" {
            try await Task.sleep(for: .milliseconds(50))
            text = #"{"access_token":"access-2","refresh_token":"refresh-2","expires_in":3600}"#
        } else if form["grant_type"] == "authorization_code" {
            text = #"{"access_token":"access-1","refresh_token":"refresh-1","expires_in":10,"scope":"\#(scope)","id_token":"\#(try token())"}"#
        }
        return (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

struct ChatGPTAuthTests {
    private let redirect = "http://127.0.0.1:5000/auth/callback"

    private func signedIn(_ server: FakeOpenAI) async throws -> ChatGPTAuth {
        let auth = ChatGPTAuth(store: MemoryStore(), http: server.answer)
        let attempt = ChatGPTAuth.Attempt()
        server.nonce.withLock { $0 = attempt.nonce }
        try await auth.finish(attempt, answer: ["code": "c", "client_id": FakeOpenAI.client], redirect: redirect)
        return auth
    }

    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test func firstSignInRegistersAndLaterOnesReuseTheClient() async throws {
        let server = try FakeOpenAI()
        let fresh = ChatGPTAuth(store: MemoryStore(), http: server.answer)
        let first = query(try await fresh.authorizationURL(.init(), redirect: redirect))
        #expect(first["client_id"] == "dynamic_agent_client")
        #expect(first["agent_name_hint"] == "rayban-translator")
        #expect(first["redirect_uri"] == redirect)
        #expect(first["scope"]?.contains("chatgpt.tokens.use.direct") == true)
        #expect(first["ext_agent_host_id"]?.hasPrefix("urn:uuid:") == true)

        let auth = try await signedIn(server)
        #expect(await auth.account() == "a@example.com")
        let again = query(try await auth.authorizationURL(.init(), redirect: redirect))
        #expect(again["client_id"] == FakeOpenAI.client)
        #expect(again["agent_name_hint"] == nil)
        #expect(again["id_token_hint"] != nil)
    }

    @Test func concurrentCallersShareOneRefresh() async throws {
        let server = try FakeOpenAI()
        let auth = try await signedIn(server)
        async let one = auth.accessToken()
        async let two = auth.accessToken()
        #expect(try await [one, two] == ["access-2", "access-2"])
        #expect(server.requests.withLock { $0.filter { $0.form["grant_type"] == "refresh_token" }.count } == 1)
    }

    @Test func aRevokedSignInSignsOut() async throws {
        let auth = try await signedIn(try FakeOpenAI(refreshError: "invalid_grant"))
        await #expect(throws: SignInError.self) { try await auth.accessToken() }
        #expect(await auth.account() == nil)
    }

    @Test func aTemporaryRefreshErrorKeepsTheSignIn() async throws {
        let auth = try await signedIn(try FakeOpenAI(refreshError: "server_error"))
        await #expect(throws: SignInError.self) { try await auth.accessToken() }
        #expect(await auth.account() != nil)
    }

    @Test func missingPlanPermissionIsRefused() async throws {
        let server = try FakeOpenAI(scope: "openid email")
        await #expect(throws: SignInError.self) { try await signedIn(server) }
    }

    @Test func signOutRevokesTheRefreshToken() async throws {
        let server = try FakeOpenAI()
        let auth = try await signedIn(server)
        #expect(try await auth.signOut())
        #expect(await auth.account() == nil)
        let last = server.requests.withLock { $0.last }
        #expect(last?.url == "https://auth.openai.com/api/accounts/oauth/revoke")
        #expect(last?.form["token"] == "refresh-1")
    }

    @Test func idTokensAreChecked() throws {
        let server = try FakeOpenAI()
        server.nonce.withLock { $0 = "n" }
        let keys = try JSONDecoder().decode(KeySet.self, from: Data(server.keys.utf8))
        func verify(_ token: String) throws -> IDToken.Claims {
            try IDToken.verify(token, keys: keys, issuer: ChatGPTAuth.issuer, audience: FakeOpenAI.client, nonce: "n")
        }
        #expect(try verify(server.token()).subject == "user-1")
        for bad: [String: Any] in [["nonce": "x"], ["aud": "x"], ["iss": "x"], ["exp": 1]] {
            #expect(throws: IDToken.Invalid.self) { try verify(server.token(bad)) }
        }
        let parts = try server.token().split(separator: ".")
        let forged = try server.token(["sub": "user-2"]).split(separator: ".")
        #expect(throws: IDToken.Invalid(reason: "bad signature")) { try verify("\(parts[0]).\(forged[1]).\(parts[2])") }
    }

    @Test func keychainStoresAndReplaces() throws {
        let keychain = Keychain(account: "test-\(UUID().uuidString)")
        #expect(try keychain.read() == nil)
        try keychain.write(Data("one".utf8))
        try keychain.write(Data("two".utf8))
        #expect(try keychain.read() == Data("two".utf8))
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrAccount: keychain.account] as CFDictionary)
    }

    @Test(.timeLimit(.minutes(1))) func loopbackServerAcceptsOnlyTheGenuineCallback() async throws {
        let server = LoopbackServer(state: "good")
        defer { server.stop() }
        let address = try #require(URLComponents(string: try await server.start()))
        #expect(address.host == "127.0.0.1")
        let port = try #require(address.port)

        func get(_ path: String) async throws -> String {
            let connection = NWConnection(host: "127.0.0.1", port: .init(rawValue: UInt16(port))!, using: .tcp)
            connection.start(queue: .global())
            connection.send(content: Data("GET \(path) HTTP/1.1\r\nHost: x\r\n\r\n".utf8), completion: .idempotent)
            return try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 12, maximumLength: 4096) { data, _, _, error in
                    continuation.resume(with: error.map { .failure($0) } ?? .success(String(decoding: data ?? Data(), as: UTF8.self)))
                }
            }
        }
        #expect(try await get("/auth/callback?code=stolen&state=bad").hasPrefix("HTTP/1.1 400"))
        #expect(try await get("/other?code=a&state=good").hasPrefix("HTTP/1.1 400"))
        #expect(try await get("/auth/callback?code=a%2Bb&state=good&client_id=oaiapp_1").hasPrefix("HTTP/1.1 200"))
        for await answer in server.answers {
            #expect(answer == ["code": "a+b", "state": "good", "client_id": "oaiapp_1"])
            break
        }
    }
}
