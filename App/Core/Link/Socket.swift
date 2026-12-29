import Foundation

/// One open connection to the relay, text frames only.
protocol Socket: Sendable {
    /// Puts the text on the wire after everything sent before it. It never waits: a broken
    /// connection shows up in `receive`.
    func send(_ text: String)
    /// The next frame. Throws `SocketClosed` when there are no more.
    func receive() async throws -> String
    /// Closes once this text is out.
    func finish(_ text: String)
    func close()
}

struct SocketClosed: Error, Equatable, Sendable {
    var code: Int
    var reason: String
}

protocol SocketTransport: Sendable {
    func open(_ ticket: Ticket, at relay: URL) async throws -> any Socket
}

struct URLSessionTransport: SocketTransport {
    var session: URLSession = .shared

    func open(_ ticket: Ticket, at relay: URL) async throws -> any Socket {
        var parts = URLComponents(url: relay.appending(path: RelayPaths.socket), resolvingAgainstBaseURL: false)
        parts?.scheme = "wss"
        parts?.queryItems = [URLQueryItem(name: RelayPaths.socketTicketItem, value: ticket.value)]
        guard let url = parts?.url else { throw RelayProblem.badReply }
        let task = session.webSocketTask(with: url)
        // The default of 1 MiB would end the connection on a long chat.
        task.maximumMessageSize = 4 * 1024 * 1024
        task.resume()
        return URLSessionSocket(task: task)
    }
}

/// `URLSessionWebSocketTask` keeps the order of `send` calls, which the counters depend on.
private struct URLSessionSocket: Socket {
    let task: URLSessionWebSocketTask

    func send(_ text: String) { task.send(.string(text)) { _ in } }

    func receive() async throws -> String {
        do {
            switch try await task.receive() {
            case .string(let text): return text
            case .data(let data): return String(decoding: data, as: UTF8.self)
            @unknown default: return ""
            }
        } catch {
            let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
            throw SocketClosed(code: task.closeCode.rawValue, reason: reason)
        }
    }

    func finish(_ text: String) {
        task.send(.string(text)) { _ in close() }
        // A dead connection never says that it is out.
        Task {
            try? await Task.sleep(for: .seconds(2))
            close()
        }
    }

    func close() { task.cancel(with: .goingAway, reason: nil) }
}
