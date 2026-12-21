import Foundation
import Network
import os

/// Turns `HOST.local` into an IPv4 address by opening the SMB port.
/// libVLC's own lookup of that name can sit for a long time before the first frame.
enum ShareResolver {
    static func ipv4(for host: String) async -> String? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isDottedIPv4(trimmed) { return trimmed }
        return await withCheckedContinuation { continuation in
            Probe(host: trimmed) { value in
                continuation.resume(returning: value)
            }.start()
        }
    }

    fileprivate static func isDottedIPv4(_ text: String) -> Bool {
        text.contains(".") && text.allSatisfy { $0.isNumber || $0 == "." }
    }

    fileprivate static func ipv4(from endpoint: NWEndpoint?) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        let text: String
        switch host {
        case .ipv4(let address):
            text = "\(address)"
        case .name(let name, _):
            text = name
        default:
            return nil
        }
        return isDottedIPv4(text) ? text : nil
    }

    /// Owns the connection until the first result. The state handler has to be sendable, and `NWConnection` is not.
    private final class Probe: @unchecked Sendable {
        private let connection: NWConnection
        private let once = OSAllocatedUnfairLock(initialState: false)
        private let resume: @Sendable (String?) -> Void

        init(host: String, resume: @escaping @Sendable (String?) -> Void) {
            self.resume = resume
            connection = NWConnection(host: NWEndpoint.Host(host), port: 445, using: .tcp)
        }

        func start() {
            connection.stateUpdateHandler = { [self] state in
                self.handle(state)
            }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2) { [self] in
                self.finish(nil)
            }
        }

        private func handle(_ state: NWConnection.State) {
            switch state {
            case .ready:
                finish(ShareResolver.ipv4(from: connection.currentPath?.remoteEndpoint))
            case .failed, .cancelled:
                finish(nil)
            default:
                break
            }
        }

        private func finish(_ value: String?) {
            let first = once.withLock { finished -> Bool in
                if finished { return false }
                finished = true
                return true
            }
            guard first else { return }
            connection.stateUpdateHandler = nil
            connection.cancel()
            resume(value)
        }
    }
}
