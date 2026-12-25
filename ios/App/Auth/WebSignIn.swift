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
        let server = LoopbackServer(state: attempt.state)
        // Keeps the callback reachable for a while if the user switches apps for a sign-in code.
        let background = UIApplication.shared.beginBackgroundTask()
        defer {
            server.stop()
            UIApplication.shared.endBackgroundTask(background)
        }
        let redirect = try await server.start()
        let url = try await auth.authorizationURL(attempt, redirect: redirect)
        let dismissed = try present(url)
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

    /// Opens the page. The returned stream ends when the sheet closes.
    private func present(_ url: URL) throws -> AsyncStream<Void> {
        let (dismissed, continuation) = AsyncStream<Void>.makeStream()
        // The callback goes to the loopback server, so this scheme is never used.
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("rayban-translator-unused")) {
            @Sendable _, _ in continuation.finish()
        }
        session.presentationContextProvider = self
        self.session = session
        guard session.start() else { throw SignInError(message: "The sign-in page could not be opened.") }
        return dismissed
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor(windowScene: scenes[0])
    }
}
