import Foundation

/// The phone's end of the relay connection; see `RemoteWire` in the Mac sources for the format.
@MainActor
final class Relay {
    var onPresence: ((Bool) -> Void)?
    var onMessage: (([String: Any]) -> Void)?

    private var pairing: RemotePairing?
    private var socket: URLSessionWebSocketTask?

    func connect(_ pairing: RemotePairing) {
        guard socket == nil || self.pairing?.link != pairing.link else { return }
        disconnect()
        self.pairing = pairing
        let socket = URLSession.shared.webSocketTask(with: pairing.socket(role: "phone"))
        self.socket = socket
        socket.resume()
        Task { [weak self] in
            while let message = try? await socket.receive(), self?.socket === socket { self?.receive(message) }
            guard let self, self.socket === socket else { return }
            self.socket = nil
            self.onPresence?(false)
            try? await Task.sleep(for: .seconds(2))
            if self.socket == nil, let pairing = self.pairing { self.connect(pairing) }
        }
    }

    func disconnect() {
        pairing = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    func send(_ message: [String: Any]) -> Bool {
        guard let pairing, let socket, let frame = RemoteWire.seal(message, key: pairing.key, from: "phone") else { return false }
        socket.send(.data(frame)) { _ in }
        return true
    }

    private func receive(_ message: URLSessionWebSocketTask.Message) {
        switch message {
        case let .string(text):
            guard let presence = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let online = presence["mac"] as? Bool else { return }
            onPresence?(online)
        case let .data(frame):
            guard let pairing, let message = RemoteWire.open(frame, key: pairing.key, from: "mac") else { return }
            onMessage?(message)
        @unknown default:
            break
        }
    }
}
