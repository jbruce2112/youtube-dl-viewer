import Foundation
import Network
import Observation

/// SMB servers advertising on the local network. Names only. The archive folder comes from the shared catalog.
@MainActor
@Observable
final class SMBServerBrowser {
    private(set) var names: [String] = []
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: "local."), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return name
            }.sorted()
            Task { @MainActor in
                self?.names = names
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}
