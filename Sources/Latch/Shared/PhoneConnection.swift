import Foundation
import Network

/// One length-prefixed JSON message each way over a TCP connection.
extension NWConnection {
    static let maxMessage = 4096

    func sendMessage<T: Encodable>(_ value: T, then: @escaping (Error?) -> Void) {
        guard let body = try? JSONEncoder().encode(value) else { return then(NWError.posix(.EINVAL)) }
        var data = Data()
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { data.append(contentsOf: $0) }
        data.append(body)
        send(content: data, completion: .contentProcessed { then($0) })
    }

    func receiveMessage<T: Decodable>(_: T.Type, then: @escaping (T?) -> Void) {
        receive(minimumIncompleteLength: 4, maximumLength: 4) { header, _, _, _ in
            guard let header, header.count == 4 else { return then(nil) }
            let length = header.reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, length <= Self.maxMessage else { return then(nil) }
            self.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, _ in
                guard let body, body.count == length else { return then(nil) }
                then(try? JSONDecoder().decode(T.self, from: body))
            }
        }
    }
}

extension NWParameters {
    /// Works on the same network, or directly between the two devices.
    static var phoneLink: NWParameters {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        return parameters
    }
}
