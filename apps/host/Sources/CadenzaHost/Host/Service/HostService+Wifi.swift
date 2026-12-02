import Foundation

extension HostService {
    static let wifiJoiner = WifiJoinController(wifi: CoreWlanInterface())

    func receiveWifiShare(_ frame: Frame, actor: String) throws {
        guard let share = frame.wifiShare else {
            throw CadenzaError.failure("invalid_command", "The Wi-Fi details are missing.")
        }
        let discoveryKey = try store.discoveryKey(remoteId: actor)
        let credential = try WifiCredential.open(share, shareKey: WifiShareKey.derive(discoveryKey: discoveryKey))
        Task { await joinSharedNetwork(credential) }
    }

    private func joinSharedNetwork(_ credential: WifiCredential) async {
        do {
            switch try await Self.wifiJoiner.join(credential) {
            case .joined:
                logger.log(.info, category: "wifi", action: "share.joined", "Joined the shared Wi-Fi network.")
            case .rolledBack(let previous):
                logger.log(
                    .warning, category: "wifi", action: "share.rolled_back",
                    "No address arrived in time, so Cadenza Host returned to \(previous ?? "no network").")
            }
        } catch {
            logger.log(.warning, category: "wifi", action: "share.failed", error.localizedDescription)
        }
    }
}
