import Foundation

extension HostService {
    func authenticate(_ frame: Frame, peer: NetworkService.Peer) throws {
        var token: String?
        var sealedToken: String?
        let remoteId: String
        var cursor: Int64 = 0
        if frame.type == "pair", let pair = frame.pair, pair.keyExchange != nil {
            try beginKeyExchange(frame, pair: pair, peer: peer)
            return
        } else if frame.type == "pair", peer.transport == "ble" {
            throw CadenzaError.failure(
                "authentication", "Bluetooth pairing requires a secure key exchange. Update Cadenza Remote.")
        } else if frame.type == "auth.start", let start = frame.authStart {
            try beginAuthentication(frame, start: start, peer: peer)
            return
        } else if frame.type == "auth.proof", let proof = frame.authProof {
            (remoteId, cursor) = try completeAuthentication(frame, proof: proof, peer: peer)
        } else if frame.type == "pair.confirm" {
            (remoteId, token, sealedToken) = try completeKeyExchange(frame, peer: peer)
        } else if frame.type == "pair", let pair = frame.pair, let invitation,
            monotonicMs() < invitationDeadline
        {
            let now = monotonicMs()
            let secretValid = pair.secret.map { CredentialFile.equal($0, invitation.secret) } ?? false
            let pinValid =
                !invitation.pin.isEmpty && invitationPinAttempts < 3 && now < invitationPinDeadline
                && pair.pin == invitation.pin
            guard secretValid || pinValid else {
                if pair.pin != nil { invitationPinAttempts += 1 }
                throw CadenzaError.failure("authentication", "The pairing PIN is invalid or expired.")
            }
            let name = pair.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...80).contains(name.count) else {
                throw CadenzaError.failure("invalid_command", "Enter a Remote name from 1 to 80 characters.")
            }
            (remoteId, token) = try store.pair(name: name)
            logger.log(
                .info, category: "network", action: "remote.paired", "Remote paired with this Host",
                remoteVersion: pair.remoteVersion, metadata: ["remote_id": remoteId, "name": name])
            peer.supportsHeartbeat = pair.heartbeat == true
            peer.remoteVersion = pair.remoteVersion
            endInvitation()
            invitationPinDeadline = 0
            invitationPinAttempts = 3
        } else if frame.type == "hello", let auth = frame.auth, peer.transport != "ble",
            try store.authenticate(auth)
        {
            remoteId = auth.remoteId
            try receiveTasteDigest(auth)
            peer.remoteVersion = auth.remoteVersion
            peer.supportsHeartbeat = auth.heartbeat == true
            if let build = auth.remoteBuild, build > HostBuild.build { onNewerRemote?() }
            if let requestedName = auth.name {
                let name = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (1...80).contains(name.count),
                    !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                else {
                    throw CadenzaError.failure(
                        "invalid_command", "Use a Remote name from 1 to 80 characters without control characters.")
                }
                try store.database.run(
                    "UPDATE paired_remotes SET display_name=? WHERE remote_id=?", [.text(name), .text(remoteId)])
            }
            cursor = auth.lastCreditSequence
            try store.acknowledge(remoteId, through: cursor)
        } else {
            throw CadenzaError.failure("authentication", "Pairing expired or the device credential is invalid.")
        }
        // Playing time before this Remote joined belongs to the Remotes already connected.
        settleCredits()
        peer.remoteId = remoteId
        peer.authenticated = true
        startClipboardSync()
        logger.log(
            .info, category: "network", action: "remote.authenticated", "Remote connected",
            remoteVersion: peer.remoteVersion, metadata: ["remote_id": remoteId, "method": frame.type])
        lastCreditSent[peer.id] = cursor
        acknowledgedCredits[peer.id] = cursor
        let welcomeAddress =
            configuration.advertisedAddress.isEmpty ? LANAddresses.all().first : configuration.advertisedAddress
        var welcome = Welcome(
            hostId: store.hostId, hostName: configuration.name, hostEpoch: store.epoch,
            remoteId: remoteId, token: token, hostAddress: welcomeAddress,
            hostPort: Int(configuration.port),
            hostTimeMs: monotonicMs(), updates: configuration.updates
        )
        welcome.sealedToken = sealedToken
        if !configuration.lyricsProviderEnabled { welcome.capabilities.removeAll { $0 == "lyrics.lrclib" } }
        if sing.capabilityAvailable { welcome.capabilities.append("sing.mode") }
        welcome.capabilities.append("artwork.progressive")
        if !HostBuild.updatesEnabled { welcome.capabilities.removeAll { $0 == "host.update" } }
        welcome.hostVersion = HostBuild.version
        welcome.hostBuild = HostBuild.build
        welcome.macAddress = HardwareAddress.primary()
        welcome.updateManifest = remoteUpdateOffer()
        welcome.webPort = configuration.webEnabled ? Int(configuration.webPort) : nil
        welcome.webHost = configuration.webEnabled ? BonjourName.current() : nil
        network.send(Frame(type: "welcome", requestId: frame.requestId, welcome: welcome), to: peer)
        network.send(Frame(type: "session.status", status: hostStatus(for: peer)), to: peer)
        network.send(Frame(type: "state", snapshot: try snapshot()), to: peer)
        Task { @MainActor [weak self] in await self?.queue.refresh() }
        sendCredits(peer)
        onDevicesChanged?()
    }

    private func beginKeyExchange(_ frame: Frame, pair: PairRequest, peer: NetworkService.Peer) throws {
        let now = monotonicMs()
        guard let invitation, now < invitationDeadline,
            let keyExchange = pair.keyExchange, let remoteKey = Data(base64Encoded: keyExchange)
        else {
            throw CadenzaError.failure("authentication", "Pairing expired or the invitation does not match.")
        }
        let secretValid = pair.secret.map { CredentialFile.equal($0, invitation.secret) } ?? false
        let pinValid =
            peer.transport == "ble" && !invitation.pin.isEmpty && invitationPinAttempts < 3
            && now < invitationPinDeadline && pair.pin == invitation.pin
        guard secretValid || pinValid else {
            if pair.pin != nil { invitationPinAttempts += 1 }
            throw CadenzaError.failure("authentication", "The pairing PIN is invalid or expired.")
        }
        let name = pair.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(name.count) else {
            throw CadenzaError.failure("invalid_command", "Enter a Remote name from 1 to 80 characters.")
        }
        let handshake = try PairingHandshake(remotePublicKey: remoteKey)
        pendingPairings[peer.id] = PendingPairing(handshake: handshake, name: name)
        onPairingCode?(handshake.code)
        let challenge = PairChallenge(hostPublicKey: handshake.hostPublicKey.base64EncodedString())
        network.send(Frame(type: "pair.challenge", requestId: frame.requestId, pairChallenge: challenge), to: peer)
    }

    private func beginAuthentication(
        _ frame: Frame,
        start: AuthenticationStart,
        peer: NetworkService.Peer
    ) throws {
        guard Wire.isIdentifier(start.remoteId), let requestId = frame.requestId,
            pendingAuthentications[peer.id] == nil
        else {
            throw CadenzaError.failure(
                "authentication", "The device authentication request is invalid or already pending.")
        }
        let nonce = PairingAuthentication.challenge()
        pendingAuthentications[peer.id] = PendingAuthentication(
            remoteId: start.remoteId, requestId: requestId, nonce: nonce,
            deadline: monotonicMs() + PairingAuthentication.challengeLifetimeMs)
        let challenge = AuthenticationChallenge(nonce: nonce.base64EncodedString())
        network.send(Frame(type: "auth.challenge", requestId: requestId, authChallenge: challenge), to: peer)
    }

    private func completeAuthentication(
        _ frame: Frame,
        proof: AuthenticationProof,
        peer: NetworkService.Peer
    ) throws -> (String, Int64) {
        guard let pending = pendingAuthentications.removeValue(forKey: peer.id),
            monotonicMs() < pending.deadline,
            frame.requestId == pending.requestId,
            proof.remoteId == pending.remoteId,
            try store.authenticate(proof, nonce: pending.nonce)
        else {
            throw CadenzaError.failure(
                "authentication", "The device credential is invalid or the challenge expired.")
        }
        return (proof.remoteId, proof.lastCreditSequence)
    }

    private func completeKeyExchange(_ frame: Frame, peer: NetworkService.Peer) throws -> (String, String?, String?) {
        onPairingCode?(nil)
        guard invitation != nil, monotonicMs() < invitationDeadline,
            let pending = pendingPairings.removeValue(forKey: peer.id), let answer = frame.pairConfirm,
            let mac = Data(base64Encoded: answer.confirmation), pending.handshake.verifyRemoteConfirmation(mac)
        else {
            throw CadenzaError.failure("authentication", "The pairing code did not match. Pair again.")
        }
        let (remoteId, token) = try store.pair(name: pending.name, discoveryKey: pending.handshake.discoveryKeyData)
        let sealed = try pending.handshake.sealToken(Data(token.utf8))
        endInvitation()
        return (remoteId, nil, sealed.base64EncodedString())
    }
}
