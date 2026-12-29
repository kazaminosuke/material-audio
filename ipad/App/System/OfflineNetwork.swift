// SPDX-License-Identifier: GPL-3.0-or-later
import Network
import Observation
import UIKit

/// Tells the offline songs what network there is, and has iOS leave the
/// downloads a little time once the app is out of sight. While something plays
/// they go on anyway; otherwise the rest waits until the app is back.
@MainActor
final class OfflineNetwork {
    static let shared = OfflineNetwork()

    private let monitor = NWPathMonitor()
    private weak var offline: Offline?
    private var task = UIBackgroundTaskIdentifier.invalid

    private init() {}

    func watch(_ offline: Offline) {
        guard self.offline == nil else { return }
        self.offline = offline
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            // A personal hotspot is Wi-Fi too, but one paid for by use.
            let unmetered = !path.isExpensive && !path.isConstrained && !path.usesInterfaceType(.cellular)
            Task { @MainActor in
                OfflineNetwork.shared.offline?.setNetwork(online: online, unmetered: unmetered)
            }
        }
        monitor.start(queue: DispatchQueue(label: "org.swiftify.materialaudio.network"))
    }

    func setInBackground(_ background: Bool) {
        end()
        guard background, offline?.busy == true else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "Offline") {
            MainActor.assumeIsolated { OfflineNetwork.shared.end() }
        }
        endWhenDone()
    }

    private func endWhenDone() {
        guard task != .invalid, let offline else { return }
        guard offline.busy else { return end() }
        withObservationTracking { _ = offline.busy } onChange: {
            Task { @MainActor in OfflineNetwork.shared.endWhenDone() }
        }
    }

    private func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
