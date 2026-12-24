import AuthenticationServices
import UIKit

/// Shows OpenAI's sign-in page in the system browser sheet and completes the flow.
@MainActor
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let auth: ChatGPTAuth
    private var session: ASWebAuthenticationSession?

    init(auth: ChatGPTAuth) { self.auth = auth }

    func run() async throws {
        let attempt = ChatGPTAuth.Attempt()
        if auth.configuration.isPreregistered {
            try await throughHTTPSCallback(attempt)
        } else {
            try await throughLoopback(attempt)
        }
    }

    private func throughLoopback(_ attempt: ChatGPTAuth.Attempt) async throws {
        let server = LoopbackServer(state: attempt.state)
        // Keeps the callback reachable for a while if the user switches apps for a sign-in code.
        let background = UIApplication.shared.beginBackgroundTask()
        defer {
            server.stop()
            UIApplication.shared.endBackgroundTask(background)
        }
        let redirect = try await server.start()
        let url = try await auth.authorizationURL(attempt, redirect: redirect)
        // The callback goes to the loopback server, so this scheme is never used.
        let dismissed = present(url, callback: .customScheme("rayban-translator-unused"))
        let waiting = Task {
            for await _ in dismissed { break }
            server.stop()
        }
        defer { waiting.cancel() }
        for await answer in server.answers {
            session?.cancel()
            return try await auth.finish(attempt, answer: answer, redirect: redirect)
        }
        throw CancellationError()
    }

    /// Needs the Associated Domains capability, so a paid Apple developer account.
    private func throughHTTPSCallback(_ attempt: ChatGPTAuth.Attempt) async throws {
        let configuration = auth.configuration
        let redirect = "https://\(configuration.redirectHost)\(configuration.redirectPath)"
        let url = try await auth.authorizationURL(attempt, redirect: redirect)
        let callback = ASWebAuthenticationSession.Callback.https(
            host: configuration.redirectHost, path: configuration.redirectPath)
        for await result in present(url, callback: callback) {
            let returned = try result.get()
            guard let parts = URLComponents(url: returned, resolvingAgainstBaseURL: false),
                  let answer = ChatGPTAuth.callback(parts, state: attempt.state) else {
                throw SignInError(message: "The sign-in answer did not belong to this attempt. Try again.")
            }
            return try await auth.finish(attempt, answer: answer, redirect: redirect)
        }
        throw CancellationError()
    }

    private func present(_ url: URL, callback: ASWebAuthenticationSession.Callback)
        -> AsyncStream<Result<URL, any Error>> {
        let (stream, continuation) = AsyncStream<Result<URL, any Error>>.makeStream()
        let session = ASWebAuthenticationSession(url: url, callback: callback) { @Sendable url, error in
            let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            continuation.yield(url.map { .success($0) }
                ?? .failure(cancelled ? CancellationError() : error ?? CancellationError()))
            continuation.finish()
        }
        session.presentationContextProvider = self
        self.session = session
        if !session.start() {
            continuation.yield(.failure(SignInError(message: "The sign-in page could not be opened.")))
            continuation.finish()
        }
        return stream
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor(windowScene: scenes[0])
    }
}
