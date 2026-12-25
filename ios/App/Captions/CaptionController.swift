import Foundation
import Observation

/// Keeps the captions on the glasses in step with the conversation. The conversation never waits
/// for it, so a problem with the glasses cannot delay or stop translation.
@MainActor
@Observable
final class CaptionController {
    struct Timing: Sendable {
        /// A pause in the text this long means that its last word is complete.
        var settle = Duration.milliseconds(300)
        var openOrClose = Duration.seconds(10)
        var send = Duration.seconds(5)
        var stable = Duration.seconds(60)
        /// Older captions are not shown again when the glasses come back.
        var recent: TimeInterval = 10
        var interval: TimeInterval = 0.5
    }

    private(set) var lifecycle = CaptionLifecycle()
    /// Why connecting to Meta AI failed.
    private(set) var problem: String? { didSet { problemChanges += 1 } }
    var showsSource: Bool { didSet { defaults.set(showsSource, forKey: Key.source); refresh() } }

    var isEnabled: Bool { lifecycle.isEnabled }
    var isRegistered: Bool { lifecycle.registration == .registered }

    private enum Key {
        static let enabled = "captions"
        static let source = "captionSource"
    }

    @ObservationIgnored private let display: any CaptionDisplay
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let formatter = CaptionFormatter()
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// Simulated glasses must not change what is saved for real ones.
    @ObservationIgnored private var isSimulated = false
    /// Tells whether a problem was reported or cleared while something else was waiting.
    @ObservationIgnored private var problemChanges = 0
    @ObservationIgnored private var isGivingUp = false
    @ObservationIgnored private var throttle: CaptionThrottle
    @ObservationIgnored private var phrases: [CaptionPhrase] = []
    @ObservationIgnored private var changedAt: TimeInterval?
    @ObservationIgnored private var shownTimes: [Int: TimeInterval] = [:]
    @ObservationIgnored private var onScreen: Caption?
    @ObservationIgnored private var failedSends = 0
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var sendTimeout: Task<Void, Never>?
    @ObservationIgnored private var settling: Task<Void, Never>?
    /// Waits for whichever comes next: a retry, a timeout, or proof that the session is stable.
    @ObservationIgnored private var timer: Task<Void, Never>?

    init(display: any CaptionDisplay, defaults: UserDefaults = .standard, timing: Timing = Timing(),
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.display = display
        self.defaults = defaults
        self.timing = timing
        self.sleep = sleep
        throttle = CaptionThrottle(interval: timing.interval)
        showsSource = defaults.bool(forKey: Key.source)
        display.onEvent = { [weak self] in self?.handle($0) }
        // Someone who never set up captions never starts Meta's SDK, nor sees its Bluetooth prompt.
        if defaults.object(forKey: Key.enabled) != nil {
            handle(.enabled(defaults.bool(forKey: Key.enabled)))
            display.activate()
        }
    }

    // MARK: Settings

    func setEnabled(_ isOn: Bool) {
        if !isSimulated { defaults.set(isOn, forKey: Key.enabled) }
        handle(.enabled(isOn))
    }

    func connect() async {
        problem = nil
        display.activate()
        do { try await display.register() } catch { problem = error.localizedDescription }
    }

    #if DEBUG
    /// Starts the toolkit without asking Meta AI to connect, and captions with it.
    func startSimulating() {
        isSimulated = true
        problem = nil
        display.activate()
        setEnabled(true)
    }

    /// Goes back to the choice for real glasses. The toolkit itself reports their registration again.
    func stopSimulating() {
        isSimulated = false
        problem = nil
        handle(.enabled(defaults.bool(forKey: Key.enabled)))
    }
    #endif

    func disconnect() async {
        problem = nil
        do {
            try await display.unregister()
            // The next connection turns captions on again, like the first one.
            setEnabled(false)
            defaults.removeObject(forKey: Key.enabled)
        } catch { problem = error.localizedDescription }
    }

    func handle(_ url: URL) async {
        let changes = problemChanges
        do {
            // Another app's URL says nothing about Meta AI. A problem reported meanwhile is newer.
            if try await display.handle(url), problemChanges == changes { problem = nil }
        } catch { problem = error.localizedDescription }
    }

    func showAgain() { handle(.showAgain) }
    func cameToForeground() { handle(.foreground) }

    // MARK: Conversation

    func setTranslating(_ isOn: Bool) {
        if isOn, !lifecycle.isTranslating {
            phrases = []
            shownTimes = [:]
        }
        handle(.translating(isOn))
    }

    func heard(_ id: Int, _ text: String) {
        settle()
        // Two phrases can be on screen until the new one has a translation.
        phrases = phrases.suffix(2) + [CaptionPhrase(id: id, source: text)]
    }

    func translated(_ id: Int, _ text: String) {
        guard let index = phrases.lastIndex(where: { $0.id == id }) else { return }
        phrases[index].translation = text
        phrases[index].isSettled = false
        changedAt = uptime()
        settling?.cancel()
        settling = Task { [weak self, sleep, timing] in
            do { try await sleep(timing.settle) } catch { return }
            self?.settle()
        }
        refresh()
    }

    /// Forgets what was said and takes it off the glasses. Translations still arriving for it are ignored.
    func blank() {
        settling?.cancel()
        phrases = []
        changedAt = nil
        refresh()
    }

    /// When the first caption of this phrase reached the glasses. Forgets it afterwards.
    func takeShownTime(_ id: Int) -> TimeInterval? { shownTimes.removeValue(forKey: id) }

    private func settle() {
        settling?.cancel()
        for index in phrases.indices where !phrases[index].translation.isEmpty { phrases[index].isSettled = true }
        refresh()
    }

    // MARK: Sending

    private var latest: Caption? {
        if let changedAt, uptime() - changedAt < timing.recent || onScreen?.phraseIDs.isEmpty == false,
           let caption = formatter.caption(for: phrases, showsSource: showsSource) {
            return caption
        }
        guard let onScreen else { return .listening }
        // Its phrases are gone, so it has to go too.
        return onScreen.phraseIDs.isEmpty ? onScreen : .blank
    }

    /// Sends the newest caption unless one is already on its way, which then picks up the newest.
    private func refresh() {
        guard lifecycle.session == .showing, sending == nil, latest != onScreen else { return }
        sending = Task { [weak self] in
            while !Task.isCancelled, await self?.sendNext() == true {}
            guard !Task.isCancelled else { return }
            self?.sending = nil
        }
    }

    private func sendNext() async -> Bool {
        let delay = throttle.delay(at: uptime())
        if delay > 0 {
            do { try await sleep(.seconds(delay)) } catch { return false }
        }
        guard !Task.isCancelled, let caption = latest, caption != onScreen else { return false }
        throttle.sent(at: uptime())
        sendTimeout = Task { [weak self, sleep, timing] in
            do { try await sleep(timing.send) } catch { return }
            self?.giveUpSession("The glasses stopped answering.")
        }
        do {
            try await display.show(caption)
            guard !Task.isCancelled else { return false }
            let now = uptime()
            for id in caption.phraseIDs where shownTimes[id] == nil { shownTimes[id] = now }
            onScreen = caption
            failedSends = 0
        } catch {
            guard !Task.isCancelled else { return false }
            failedSends += 1
            if failedSends >= 3 {
                giveUpSession("The glasses refused the captions. \(error.localizedDescription)")
                return false
            }
        }
        sendTimeout?.cancel()
        return true
    }

    private func stopSending() {
        sending?.cancel()
        sendTimeout?.cancel()
        (sending, sendTimeout, onScreen, failedSends) = (nil, nil, nil, 0)
    }

    /// Closes a session that no longer works, so that the usual retry opens a new one.
    private func giveUpSession(_ reason: String) {
        guard lifecycle.session == .showing else { return }
        // Reported first, because the display's own report would look like the user closed it.
        handle(.ended(error: reason))
        // Twice, because the first only asks the glasses, and nothing waits for their answer.
        display.close()
        display.close()
    }

    // MARK: Lifecycle

    private func handle(_ event: CaptionLifecycle.Event) {
        if isGivingUp, case .ended = event { return }
        let previous = lifecycle.session
        let effects = lifecycle.handle(event)
        if lifecycle.session != previous {
            timer?.cancel()
            if lifecycle.session == .showing {
                after(timing.stable, .provedStable)
                refresh()
            } else {
                stopSending()
            }
        }
        for effect in effects {
            switch effect {
            case .open:
                after(timing.openOrClose, .timedOut)
                display.open()
            case .close:
                after(timing.openOrClose, .timedOut)
                display.close()
            case .giveUp:
                // The lifecycle has moved on, so this end must not count for the next session.
                isGivingUp = true
                display.close()
                isGivingUp = false
            case .retry(let delay):
                after(delay, .retryDue)
            }
        }
        if event == .registration(.registered) {
            problem = nil
            // Connecting is how the user asks for captions, so the first time turns them on.
            if defaults.object(forKey: Key.enabled) == nil { setEnabled(true) }
        }
        if case .registrationFailed(let reason) = event { problem = reason }
    }

    private func after(_ delay: Duration, _ event: CaptionLifecycle.Event) {
        timer?.cancel()
        timer = Task { [weak self, sleep] in
            do { try await sleep(delay) } catch { return }
            self?.handle(event)
        }
    }
}
