import Foundation
import Network
import Synchronization

/// Receives the sign-in callback on 127.0.0.1, as OpenAI's flow for open-source apps requires.
///
/// Only processes on this iPhone can connect, and a request without the right `state` is refused.
final class LoopbackServer: Sendable {
    static let path = "/auth/callback"

    private let expectedState: String
    private let queue = DispatchQueue(label: "sign-in-callback")
    private let listener = Mutex<NWListener?>(nil)
    let answers: AsyncStream<[String: String]>
    private let answered: AsyncStream<[String: String]>.Continuation

    init(state: String) {
        expectedState = state
        (answers, answered) = AsyncStream.makeStream()
    }

    /// Starts listening and returns the redirect address to send to OpenAI.
    func start() async throws -> String {
        let ready = AsyncThrowingStream<NWEndpoint.Port, any Error>.makeStream()
        try listen(on: .any) { result in
            switch result {
            case .success(let port): ready.continuation.yield(port)
            case .failure(let error): ready.continuation.finish(throwing: error)
            }
        }
        for try await port in ready.stream { return "http://127.0.0.1:\(port.rawValue)\(Self.path)" }
        throw CancellationError()
    }

    func stop() {
        listener.withLock { $0?.cancel(); $0 = nil }
        answered.finish()
    }

    private func listen(on port: NWEndpoint.Port,
                        ready: @escaping @Sendable (Result<NWEndpoint.Port, any Error>) -> Void) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.allowLocalEndpointReuse = true
        let new = try NWListener(using: parameters)
        new.newConnectionHandler = { [weak self] in self?.accept($0) }
        new.stateUpdateHandler = { [weak self, weak new] state in
            switch state {
            case .ready:
                if let port = new?.port { ready(.success(port)) }
            case .failed(let error):
                ready(.failure(error))
                // iOS closes the socket if the app is suspended, for example while the user looks
                // up a sign-in code. The browser still has the old address, so listen there again.
                if let self, let port = new?.port, self.listener.withLock({ $0 != nil }) {
                    try? self.listen(on: port) { _ in }
                }
            default: break
            }
        }
        listener.withLock { $0 = new }
        new.start(queue: queue)
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, Data())
    }

    private func receive(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return connection.cancel() }
            let request = received + (data ?? Data())
            if let end = request.firstRange(of: Data("\r\n".utf8)) {
                let line = String(decoding: request[..<end.lowerBound], as: UTF8.self)
                let answer = Self.parse(requestLine: line, state: self.expectedState)
                self.reply(connection, accepted: answer != nil)
                if let answer { self.answered.yield(answer) }
            } else if done || error != nil || request.count > 16_384 {
                connection.cancel()
            } else {
                self.receive(connection, request)
            }
        }
    }

    /// The query of a genuine callback, or nil.
    static func parse(requestLine: String, state: String) -> [String: String]? {
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let url = URLComponents(string: String(parts[1])), url.path == path else { return nil }
        return ChatGPTAuth.callback(url, state: state)
    }

    private func reply(_ connection: NWConnection, accepted: Bool) {
        let message = accepted ? "You can return to Live Translator."
            : "This is not the sign-in the app is waiting for."
        let body = "<!doctype html><meta charset=utf-8><meta name=viewport content=\"width=device-width\"><p>\(message)</p>"
        let head = "HTTP/1.1 \(accepted ? "200 OK" : "400 Bad Request")\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
