import Foundation

/// A screen that can show captions. The app reaches the glasses only through this, so everything
/// else runs without Meta's SDK.
@MainActor
protocol CaptionDisplay: AnyObject {
    /// Reports registration, the glasses and the session: `.registration`, `.registrationFailed`,
    /// `.glasses`, `.opened`, `.paused` and `.ended`.
    var onEvent: ((CaptionLifecycle.Event) -> Void)? { get set }

    /// Starts watching for registration and glasses. Does nothing the second time.
    func activate()
    /// Opens Meta AI, where the user approves this app.
    func register() async throws
    func unregister() async throws
    /// True when the URL was an answer from Meta AI.
    func handle(_ url: URL) async throws -> Bool

    /// Ends in `.opened` or `.ended`.
    func open()
    /// Ends in `.ended`. A second call gives up waiting for the glasses.
    func close()
    /// Replaces everything on the display.
    func show(_ caption: Caption) async throws
}

/// Stands in where captions cannot work, and says why.
@MainActor
final class NoCaptionDisplay: CaptionDisplay {
    var onEvent: ((CaptionLifecycle.Event) -> Void)?
    private let reason: String

    init(_ reason: String = "Captions are not available") { self.reason = reason }

    func activate() { onEvent?(.registration(.unavailable(reason))) }
    func register() async throws { throw CaptionProblem(reason) }
    func unregister() async throws {}
    func handle(_ url: URL) async throws -> Bool { false }
    func open() { onEvent?(.ended(error: reason)) }
    func close() { onEvent?(.ended(error: nil)) }
    func show(_ caption: Caption) async throws { throw CaptionProblem(reason) }
}

struct CaptionProblem: Error, LocalizedError, Equatable {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// What Meta's SDK reads from Info.plist, which gets it from Config/Local.xcconfig.
struct CaptionConfiguration: Equatable, Sendable {
    var appID: String
    var clientToken: String

    init(appID: String, clientToken: String) {
        // Meta's samples also write "0" for no value.
        self.appID = appID == "0" ? "" : appID
        self.clientToken = clientToken == "0" ? "" : clientToken
    }

    init(_ bundle: Bundle = .main) {
        let values = bundle.object(forInfoDictionaryKey: "MWDAT") as? [String: Any]
        self.init(appID: values?["MetaAppID"] as? String ?? "", clientToken: values?["ClientToken"] as? String ?? "")
    }

    /// Without an app ID the SDK works only while Developer Mode is on in Meta AI.
    var usesDeveloperMode: Bool { appID.isEmpty }

    var problem: String? {
        if appID.hasPrefix("YOUR_") || clientToken.hasPrefix("YOUR_") {
            return "META_APP_ID or CLIENT_TOKEN in Config/Local.xcconfig is still the placeholder. Enter the real value, or delete both lines to use Developer Mode."
        }
        if usesDeveloperMode != clientToken.isEmpty {
            return "Config/Local.xcconfig needs both META_APP_ID and CLIENT_TOKEN, or neither to use Developer Mode."
        }
        return nil
    }

    @MainActor
    func makeDisplay() -> any CaptionDisplay {
        if let problem { NoCaptionDisplay(problem) } else { MWDATCaptionDisplay() }
    }
}
