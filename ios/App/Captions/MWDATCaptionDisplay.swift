import Foundation
import MWDATCore
import MWDATDisplay

/// Captions on Meta Ray-Ban Display through Meta's Wearables Device Access Toolkit. Only this
/// file uses it, apart from the Debug-only `SimulatedGlasses`. It leaves SwiftUI out, because both
/// define `Text`.
@MainActor
final class MWDATCaptionDisplay: CaptionDisplay {
    var onEvent: ((CaptionLifecycle.Event) -> Void)?

    private var wearables: (any WearablesInterface)?
    private var watching: [Task<Void, Never>] = []
    private var devices: [DeviceIdentifier: (device: Device, listener: any AnyListenerToken)] = [:]
    private(set) var current: OpenSession?

    func activate() {
        guard wearables == nil else { return }
        do {
            try Wearables.configure()
        } catch .alreadyConfigured {
        } catch {
            onEvent?(.registration(.unavailable("Meta's toolkit could not start. \(sentence(error))")))
            return
        }
        let wearables = Wearables.shared
        self.wearables = wearables
        watching = [
            Task { [weak self] in
                for await state in wearables.registrationStateStream() { self?.onEvent?(.registration(.init(state))) }
            },
            Task { [weak self] in
                for await identifiers in wearables.devicesStream() { self?.watch(identifiers) }
            },
        ]
    }

    // MARK: Registration

    func register() async throws {
        guard let wearables else { return }
        do {
            try await wearables.startRegistration()
        } catch .alreadyRegistered {
            onEvent?(.registration(.registered))
        } catch .metaAINotInstalled {
            throw CaptionProblem("Install the Meta AI app and pair the glasses there first.")
        } catch .configurationInvalid, .unauthorized {
            throw CaptionProblem(CaptionConfiguration().usesDeveloperMode
                ? "Meta AI refused this app. Turn on Developer Mode in Meta AI, or set META_APP_ID and CLIENT_TOKEN in Config/Local.xcconfig."
                : "Meta AI refused this app. Check META_APP_ID, CLIENT_TOKEN, DEVELOPMENT_TEAM and APP_BUNDLE_ID in Config/Local.xcconfig against the Wearables Developer Center.")
        } catch {
            throw CaptionProblem(sentence(error))
        }
    }

    func unregister() async throws {
        do {
            try await wearables?.startUnregistration()
        } catch UnregistrationError.alreadyUnregistered {
        } catch {
            throw CaptionProblem(sentence(error))
        }
    }

    func handle(_ url: URL) async throws -> Bool {
        // Meta's toolkit decides which URLs are its own, so it gets every one unchanged.
        activate()
        guard let wearables else { return false }
        do {
            // The second form is for a connection that the user starts in Meta AI instead of here.
            return try await wearables.handleUrl(url) { request in
                Task { await self.finishRegistration { try await request.continueRegistration() } }
            }
        } catch {
            throw CaptionProblem(sentence(error))
        }
    }

    /// The toolkit reports success through its registration state, but only throws a failure.
    func finishRegistration(_ finish: () async throws -> Void) async {
        do { try await finish() } catch {
            onEvent?(.registrationFailed("Connecting from Meta AI did not work. \(sentence(error))"))
        }
    }

    // MARK: Glasses

    private func watch(_ identifiers: [DeviceIdentifier]) {
        for (identifier, entry) in devices where !identifiers.contains(identifier) {
            devices[identifier] = nil
            Task { await entry.listener.cancel() }
        }
        for identifier in identifiers where devices[identifier] == nil {
            guard let device = wearables?.deviceForIdentifier(identifier) else { continue }
            let listener = device.addDeviceStateListener { [weak self] _ in
                Task { @MainActor in self?.reportGlasses() }
            }
            devices[identifier] = (device, listener)
        }
        reportGlasses()
    }

    private func reportGlasses() {
        onEvent?(.glasses(devices.values.map { Self.glasses($0.device) }.max { $0.rank < $1.rank } ?? .none))
    }

    private static func glasses(_ device: Device) -> CaptionLifecycle.Glasses {
        guard device.supportsDisplay() else { return .withoutDisplay }
        guard device.linkState == .connected else { return .disconnected }
        switch device.compatibility() {
        case .deviceUpdateRequired: return .needUpdate
        case .sdkUpdateRequired: return .appNeedsUpdate
        default: return device.donState == .doffed ? .notWorn : .ready
        }
    }

    // MARK: Session

    func open() {
        current?.abandon()
        current = nil
        guard let wearables, let device = devices.values.first(where: { Self.glasses($0.device) == .ready })?.device else {
            onEvent?(.ended(error: "The glasses are not ready."))
            return
        }
        do {
            let session = try wearables.createSession(deviceSelector: SpecificDeviceSelector(device: device.identifier))
            let opened = OpenSession(session)
            current = opened
            opened.onEvent = { [weak self, weak opened] event in
                guard let self, let opened, self.current === opened else { return }
                if case .ended = event { self.current = nil }
                self.onEvent?(event)
            }
            try opened.start()
        } catch {
            current?.abandon()
            current = nil
            onEvent?(.ended(error: sentence(error)))
        }
    }

    func close() {
        guard let current else {
            onEvent?(.ended(error: nil))
            return
        }
        current.close()
    }

    func show(_ caption: Caption) async throws {
        guard let current else { throw CaptionProblem("The display is closed.") }
        try await current.show(caption)
    }
}

/// One session with the glasses and its display. A session that has stopped cannot start again.
@MainActor
final class OpenSession {
    var onEvent: ((CaptionLifecycle.Event) -> Void)?

    private let session: DeviceSession
    private(set) var display: Display?
    private var displayListener: (any AnyListenerToken)?
    private var watching: [Task<Void, Never>] = []
    private var error: String?
    private var isClosing = false
    private var hasDisplayStarted = false

    init(_ session: DeviceSession) { self.session = session }

    func start() throws {
        // Subscribed before starting, so that no state is missed.
        let states = session.stateStream()
        let errors = session.errorStream()
        watching = [
            Task { [weak self] in
                for await state in states { self?.changed(to: state) }
                if !Task.isCancelled { self?.end() }
            },
            Task { [weak self] in
                for await error in errors { self?.failed(error) }
            },
        ]
        try session.start()
    }

    func close() {
        // Meta asks for the display to stop before its session. The second call does not wait for it,
        // and a display that never started does not report that it stopped.
        if let display, hasDisplayStarted, !isClosing {
            isClosing = true
            display.stop()
        } else {
            isClosing = true
            session.stop()
        }
    }

    func abandon() {
        onEvent = nil
        display?.stop()
        session.stop()
        release()
    }

    func show(_ caption: Caption) async throws {
        guard let display, display.state == .started else { throw CaptionProblem("The display is not ready.") }
        do { try await display.send(view(caption)) } catch { throw CaptionProblem(sentence(error)) }
    }

    private func changed(to state: DeviceSessionState) {
        switch state {
        case .started:
            if let display {
                if display.state == .started { onEvent?(.opened) }
            } else if !isClosing {
                addDisplay()
            }
        case .paused:
            onEvent?(.paused)
        case .stopped:
            end()
        default:
            break
        }
    }

    private func failed(_ error: DeviceSessionError) {
        // Meta describes this one as a warning; the session continues.
        if error == .dwaOutOfStuRange { return }
        self.error = switch error {
        case .datAppOnTheGlassesUpdateRequired, .dwaUnavailable:
            "Meta's Device Access Toolkit is missing or outdated on the glasses. Install it in Meta AI, under Developer Mode."
        case .notRegistered: "Meta AI no longer knows this app. Connect it again."
        case .deviceNotWorn: "Put the glasses on."
        default: sentence(error)
        }
    }

    private func addDisplay() {
        do {
            let display = try session.addDisplay()
            self.display = display
            let (states, report) = AsyncStream.makeStream(of: DisplayState.self)
            displayListener = display.statePublisher.listen { report.yield($0) }
            watching.append(Task { [weak self] in
                for await state in states {
                    guard let self else { return }
                    switch state {
                    case .started:
                        self.hasDisplayStarted = true
                        if self.session.state == .started { self.onEvent?(.opened) }
                    case .stopped where self.hasDisplayStarted || self.isClosing:
                        self.session.stop()
                    default:
                        break
                    }
                }
            })
            display.start()
        } catch {
            failed(error)
            session.stop()
        }
    }

    private func end() {
        let report = onEvent
        release()
        report?(.ended(error: isClosing ? nil : error))
    }

    private func release() {
        onEvent = nil
        watching.forEach { $0.cancel() }
        watching = []
        if let displayListener { Task { await displayListener.cancel() } }
        displayListener = nil
        display = nil
    }

    private func view(_ caption: Caption) -> FlexBox {
        FlexBox(direction: .column, spacing: 8, alignment: .end, crossAlignment: .start) {
            if let source = caption.source { Text(source, style: .meta, color: .secondary) }
            for line in caption.lines {
                Text(line.text, style: .heading, color: line.isCurrent ? .primary : .secondary)
            }
        }
        .padding(24)
    }
}

private extension CaptionLifecycle.Registration {
    init(_ state: RegistrationState) {
        self = switch state {
        case .registered: .registered
        case .registering: .registering
        case .available: .notRegistered
        case .unavailable: .unavailable("Meta AI is not ready. Install it, pair the glasses there, and turn on its Developer Mode.")
        }
    }
}

private extension CaptionLifecycle.Glasses {
    /// With several glasses, the most useful one counts.
    var rank: Int {
        switch self {
        case .none: 0
        case .withoutDisplay: 1
        case .disconnected: 2
        case .appNeedsUpdate: 3
        case .needUpdate: 4
        case .notWorn: 5
        case .ready: 6
        }
    }
}

private func sentence(_ error: any Error) -> String {
    let text = (error as? any DatError)?.description ?? error.localizedDescription
    return text.last.map { ".!?".contains($0) } == true ? text : text + "."
}
