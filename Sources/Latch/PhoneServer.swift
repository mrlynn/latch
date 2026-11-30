import Foundation
import Network

/// Listens for the iPhone app. Runs only while a QR code is on screen.
/// Main queue only.
final class PhoneServer {
    private static let maxConnections = 4
    private static let connectionTimeout: TimeInterval = 10

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    /// `handle` answers a message; `onFailure` says the network is unavailable.
    func start(
        service: String, handle: @escaping (PhoneMessage) -> PhoneReply, onFailure: @escaping () -> Void
    ) {
        stop()
        guard let listener = try? NWListener(using: .phoneLink) else { return onFailure() }
        listener.service = NWListener.Service(name: service, type: PhoneLink.serviceType)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, self.listener === listener else { return }
            switch state {
            case .failed, .waiting:
                self.stop()
                onFailure()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            guard let self, let listener, self.listener === listener else { return connection.cancel() }
            self.accept(connection, handle: handle)
        }
        self.listener = listener
        listener.start(queue: .main)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        // Open connections finish sending their reply, or time out; they can
        // no longer have a message handled.
    }

    private func accept(_ connection: NWConnection, handle: @escaping (PhoneMessage) -> PhoneReply) {
        guard connections.count < Self.maxConnections else { return connection.cancel() }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        let current = listener
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.connectionTimeout) { [weak self] in
            self?.close(id, connection)
        }
        connection.receiveMessage(PhoneMessage.self) { [weak self] message in
            guard let self else { return connection.cancel() }
            guard let message, let current, self.listener === current else { return self.close(id, connection) }
            connection.sendMessage(handle(message)) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.close(id, connection) }
            }
        }
    }

    private func close(_ id: ObjectIdentifier, _ connection: NWConnection) {
        connection.cancel()
        if connections[id] === connection { connections[id] = nil }
    }
}
