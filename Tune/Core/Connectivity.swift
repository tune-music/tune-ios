import Combine
import Network
import SwiftUI

@MainActor
final class Connectivity: ObservableObject {
    static let shared = Connectivity()

    @Published private(set) var online = true
    let onlineRestored = PassthroughSubject<Void, Never>()
    private let monitor = NWPathMonitor()

    var offline: Bool { Settings.offlineMode || !online }

    private init() {
        guard !Demo.on else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.online != online else { return }
                let wasOffline = !self.online
                self.online = online
                if wasOffline && online { self.onlineRestored.send() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "tune.connectivity"))
    }

    func refresh() {
        guard !Demo.on else { return }
        let nowOnline = monitor.currentPath.status == .satisfied
        if online != nowOnline {
            let wasOffline = !online
            online = nowOnline
            if wasOffline && nowOnline { onlineRestored.send() }
        }
    }
}
