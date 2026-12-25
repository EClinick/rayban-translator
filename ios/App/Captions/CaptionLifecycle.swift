import Foundation

/// Decides when captions are open on the glasses. It only looks at events and asks for effects,
/// so every path can be tested without glasses.
struct CaptionLifecycle: Equatable, Sendable {
    enum Registration: Equatable, Sendable {
        /// Nothing has asked Meta's SDK yet.
        case unknown
        case unavailable(String)
        case notRegistered
        case registering
        case registered
    }

    enum Glasses: Equatable, Sendable {
        case none
        case withoutDisplay
        case disconnected
        case notWorn
        case needUpdate
        case appNeedsUpdate
        case ready
    }

    enum Session: Equatable, Sendable {
        case closed
        case opening
        case showing
        case paused
        case closing
    }

    enum Event: Equatable, Sendable {
        case enabled(Bool)
        case translating(Bool)
        case registration(Registration)
        /// Connecting from inside Meta AI did not work. Changes nothing here, but the user should know.
        case registrationFailed(String)
        case glasses(Glasses)
        case opened
        case paused
        /// Nil without an error, which is also what closing it on the glasses looks like.
        case ended(error: String?)
        /// The session stayed open long enough to forget earlier failures.
        case provedStable
        case retryDue
        /// Opening or closing took too long.
        case timedOut
        case showAgain
        case foreground
    }

    enum Effect: Equatable, Sendable {
        case open
        case close
        /// Closes again, without waiting for an answer.
        case giveUp
        case retry(after: Duration)
    }

    /// Why captions stay closed although everything they need is there.
    enum Hold: Equatable, Sendable {
        case closedOnGlasses
        case retrying(String)
        case failed(String)
    }

    static let retryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(15)]

    private(set) var isEnabled = false
    private(set) var isTranslating = false
    private(set) var registration = Registration.unknown
    private(set) var glasses = Glasses.none
    private(set) var session = Session.closed
    private(set) var hold: Hold?
    private var failures = 0
    private var timeoutReason: String?

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .enabled(let isOn):
            if isOn != isEnabled { startOver() }
            isEnabled = isOn
        case .translating(let isOn):
            if isOn != isTranslating { startOver() }
            isTranslating = isOn
        case .registration(let new):
            if new != registration { startOver() }
            registration = new
        case .glasses(let new):
            // Folding, taking off or losing the glasses also ends the session, before or after this.
            if new != glasses { startOver() }
            glasses = new
        case .opened:
            if session == .opening || session == .paused { session = .showing }
        case .paused:
            if session == .opening || session == .showing { session = .paused }
        case .ended(let error):
            return ended(error)
        case .registrationFailed:
            break
        case .provedStable:
            failures = 0
        case .retryDue:
            if case .retrying = hold { hold = nil }
        case .timedOut:
            switch session {
            case .opening:
                timeoutReason = "The glasses did not answer."
                session = .closing
                return [.close]
            case .closing: return [.giveUp] + ended(nil)
            default: return []
            }
        case .showAgain:
            startOver()
        case .foreground:
            if case .failed = hold { startOver() }
        }
        return settle()
    }

    private mutating func startOver() {
        hold = nil
        failures = 0
        timeoutReason = nil
    }

    private mutating func ended(_ error: String?) -> [Effect] {
        let previous = session
        let error = timeoutReason ?? error
        timeoutReason = nil
        session = .closed
        guard previous != .closed, canOpen else { return settle() }
        if let error {
            defer { failures += 1 }
            guard failures < Self.retryDelays.count else {
                hold = .failed(error)
                return []
            }
            hold = .retrying(error)
            return [.retry(after: Self.retryDelays[failures])]
        }
        if previous != .closing { hold = .closedOnGlasses }
        return settle()
    }

    private mutating func settle() -> [Effect] {
        switch session {
        case .closed where canOpen && hold == nil:
            session = .opening
            return [.open]
        case .opening, .showing, .paused:
            guard !canStayOpen else { return [] }
            session = .closing
            return [.close]
        default:
            return []
        }
    }

    private var isWanted: Bool { isEnabled && isTranslating && registration == .registered }
    private var canOpen: Bool { isWanted && glasses == .ready }
    /// Taking the glasses off does not have to end the session, so only the glasses decide that.
    private var canStayOpen: Bool { isWanted && glasses != .none && glasses != .disconnected }
}

extension CaptionLifecycle {
    /// One sentence for the user about what captions are doing or waiting for.
    var status: String {
        switch registration {
        case .unknown, .notRegistered: return "Not connected to Meta AI"
        case .unavailable(let reason): return reason
        case .registering: return "Waiting for Meta AI"
        case .registered: break
        }
        guard isEnabled else { return "Off" }
        switch session {
        case .opening: return "Opening on the glasses"
        case .showing: return "Showing on the glasses"
        case .paused: return "Paused on the glasses"
        case .closing: return "Closing"
        case .closed: break
        }
        switch hold {
        case .closedOnGlasses: return "Closed on the glasses"
        case .retrying(let error): return "\(error) Trying again."
        case .failed(let error): return error
        case nil: break
        }
        switch glasses {
        case .none: return "No glasses found. Check that they are connected in the Meta AI app."
        case .withoutDisplay: return "These glasses have no display"
        case .disconnected: return "Waiting for the glasses to connect"
        case .notWorn: return "Put the glasses on"
        case .needUpdate: return "Update the glasses in the Meta AI app"
        case .appNeedsUpdate: return "This app needs a newer version of Meta's toolkit"
        case .ready: return "Ready. Captions open when you tap Start."
        }
    }

    /// Whether the user has to ask for captions to open again.
    var needsShowAgain: Bool {
        guard isTranslating, session == .closed else { return false }
        return switch hold {
        case .closedOnGlasses, .failed: true
        default: false
        }
    }
}
