import Foundation

extension HostService {
    func receiveClipboard(_ frame: Frame, from peer: NetworkService.Peer, actor: String) throws {
        guard HostClipboardPreference.isEnabled else { return }
        guard peer.transport != "ble" else {
            throw CadenzaError.failure("invalid_command", "Clipboard sync runs over Wi-Fi only.")
        }
        guard let received = frame.clipboard, received.originDeviceId == actor else {
            throw CadenzaError.failure("invalid_command", "The clipboard item does not match this Remote.")
        }
        let clip = try received.validated()
        guard clipboardMonitor.apply(clip) else { return }
        broadcastClipboard(clip)
    }

    func startClipboardSync() {
        let hostId = store.hostId
        clipboardMonitor.startPolling(
            originDeviceId: hostId,
            isWanted: { [weak self] in
                self?.network.peers.values.contains {
                    $0.authenticated && !$0.isEmbeddedWorkspace && $0.transport != "ble"
                } ?? false
            },
            send: { [weak self] clip in
                guard HostClipboardPreference.isEnabled else { return }
                self?.broadcastClipboard(clip)
            })
    }

    private func broadcastClipboard(_ clip: ClipboardSyncPayload) {
        for peer in network.peers.values
        where peer.authenticated && !peer.isEmbeddedWorkspace && peer.transport != "ble"
            && peer.remoteId != clip.originDeviceId
        {
            network.send(Frame(type: "clipboard.sync", clipboard: clip), to: peer)
        }
    }
}
