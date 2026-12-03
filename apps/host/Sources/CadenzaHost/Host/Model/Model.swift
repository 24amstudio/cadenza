import Accessibility
import AppKit
import Foundation
import Observation

@Observable
@MainActor
final class HostModel {
    var snapshot: HostSnapshot?
    var configuration = HostConfiguration.load()
    var remotes: [PairedRemote] = []
    var starting = false
    var saving = false
    var controlling = false
    var running = false
    var prompt: HostPrompt?
    var toast: String?
    var invitation: PairingInvitation?
    var pairingCode: String?
    var updateBusy = false
    var updateProgress: Double = 0
    var stagedVersion: String?
    var updateStatus: String?
    var service: HostService?
    let energy = HostEnergyMonitor()
    /// The fatal-signal record left by the previous session, shown in Logs until the user dismisses it.
    var previousCrashRecord: String?
    var onboardingComplete = UserDefaults.standard.bool(forKey: "onboardingComplete")
    var showingSetup = false
    var selectedSection: HostSection = .listen
    var clientQuery = ""
    var clientScope: HostClientSearchScope = .catalog
    var clientResults: [Song] = []
    var clientSearching = false
    var clientSearchMessage: String?
    var connectedRemotes: [PairedRemote] = []
    var hostTransportPolicy: HostTransportPolicy = {
        guard let data = UserDefaults.standard.data(forKey: "hostTransportPolicy"),
            let value = try? JSONDecoder().decode(HostTransportPolicy.self, from: data)
        else { return HostTransportPolicy() }
        return value
    }()
    var remoteTransportPreferences: [String: TransportPreference] = {
        guard let data = UserDefaults.standard.data(forKey: "remoteTransportPreferences"),
            let value = try? JSONDecoder().decode([String: TransportPreference].self, from: data)
        else { return [:] }
        return value
    }()
    var remoteTransportManualPaths: [String: String] = {
        guard let data = UserDefaults.standard.data(forKey: "remoteTransportManualPaths"),
            let value = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return value
    }()
    var cacheStats: HostCacheStats?
    var clearingCache = false
    private var updater: HostUpdater?
    let singModel = SingModelManager()
    private var updateScheduler: NSBackgroundActivityScheduler?
    private var toastTask: Task<Void, Never>?
    var clientSearchTask: Task<Void, Never>?
    var clientSearchGeneration = 0
    private var watchdog: HostWatchdog?

    func saveTransportPolicy() {
        if let data = try? JSONEncoder().encode(hostTransportPolicy) {
            UserDefaults.standard.set(data, forKey: "hostTransportPolicy")
        }
        if let data = try? JSONEncoder().encode(remoteTransportPreferences) {
            UserDefaults.standard.set(data, forKey: "remoteTransportPreferences")
        }
        if let data = try? JSONEncoder().encode(remoteTransportManualPaths) {
            UserDefaults.standard.set(data, forKey: "remoteTransportManualPaths")
        }
        service?.transportPolicy = hostTransportPolicy
        service?.remoteTransportPreferences = remoteTransportPreferences
        service?.remoteTransportManualPaths = remoteTransportManualPaths
        service?.publishTransportStatus()
    }

    func start() async {
        guard !starting, !saving, !running else { return }
        starting = true
        defer { starting = false }
        singModel.onInstalledChanged = { [weak self] in self?.service?.queue.publish() }
        singModel.reconcileOnLaunch()
        SelfUpdateLoopGuard.save(SelfUpdateLoopGuard.settled(SelfUpdateLoopGuard.load(), runningBuild: HostBuild.build))
        if watchdog == nil { watchdog = try? HostWatchdog() }
        watchdog?.start()
        energy.onChange = { [weak self] next in
            self?.service?.setHostBudget(next)
            self?.service?.logger.log(
                .info, category: "host.health", action: "budget.changed", "Host operating budget is now \(next)",
                metadata: ["budget": String(describing: next)])
        }
        energy.onThermalChange = { [weak self] _ in self?.service?.broadcastHostStatus() }
        energy.onSingPauseReasonChange = { [weak self] reason in
            guard let sing = self?.service?.sing else { return }
            Task { await sing.setPowerGuard(reason: reason?.rawValue) }
        }
        energy.start()
        AudioOutputs.startObserving { [weak self] in self?.service?.queue.publish() }
        service?.stop()
        do {
            let directory = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            ).appendingPathComponent("Cadence Host", isDirectory: true)
            CrashCapture.install(directory: directory)
            let service = try HostService(directory: directory, configuration: configuration)
            let logs = directory.appendingPathComponent("logs", isDirectory: true)
            service.logger.mirror = try? LogMirror(directory: logs)
            previousCrashRecord = CrashCapture.takePreviousRecord()
            if let previous = previousCrashRecord {
                service.logger.log(
                    .error, category: "host.lifecycle", action: "host.crash.previous",
                    "Cadenza Host ended from a fatal signal last time",
                    metadata: ["record": String(previous.prefix(4_000))])
            }
            service.sing.modelInstalled = { [weak self] in self?.singModel.isInstalled ?? false }
            service.sing.budgetAllowsInference = { [energy] in energy.singPauseReason == nil }
            await service.sing.setPowerGuard(reason: energy.singPauseReason?.rawValue)
            service.setHostBudget(energy.budget)
            // A Remote on a newer build is the signal that this Host should look for its own update now.
            service.onNewerRemote = { [weak self] in self?.checkUpdates(automatic: true) }
            refreshRemoteArtifact(service)
            self.service = service
            service.onInvitationChanged = { [weak self] in self?.invitation = $0 }
            service.transportPolicy = hostTransportPolicy
            service.remoteTransportPreferences = remoteTransportPreferences
            service.remoteTransportManualPaths = remoteTransportManualPaths
            if service.store.database.wasCreated {
                notify("Host storage was recreated. Pair your Remotes again.")
                service.logger.log(
                    .warning, category: "storage", action: "database.recreated", "Host database was recreated")
            }
            service.onSnapshot = { [weak self] value in self?.snapshot = value }
            service.hostUpdate = { [weak self] action in
                await self?.remoteHostUpdate(action)
                    ?? HostUpdateReply(state: "unavailable", version: nil, message: "Host updates are not available.")
            }
            service.onDevicesChanged = { [weak self] in self?.refreshDevices() }
            service.onPairingCode = { [weak self] code in self?.pairingCode = code }
            service.onIssue = { [weak self] value in
                guard let self else { return }
                self.running = self.service?.network.ready ?? false
                self.showError("Host needs attention", value)
            }
            updater = HostUpdater(directory: directory)
            updater?.onProgress = { [weak self] value in self?.updateProgress = value }
            try await service.start(observing: onboardingComplete)
            running = true
            refreshDevices()
            scheduleUpdates()
            if onboardingComplete { await service.queue.refresh() }
            refreshCacheStats()
            checkPreviousInstallation()
        } catch {
            service?.logger.log(
                .error, category: "host.lifecycle", action: "service.start.failed", "Host could not start",
                metadata: ["error": error.localizedDescription])
            service?.stop()
            service = nil
            running = false
            showError("Host could not start", error.localizedDescription)
        }
    }

    func markCleanShutdown() {
        CrashCapture.finishSession()
        watchdog?.markCleanShutdown()
    }

    func refreshDevices() {
        let connected: [String: SessionStatus?] = Dictionary(
            service?.network.peers.values.compactMap { peer in
                guard let remoteId = peer.remoteId else { return nil }
                return (remoteId, peer.status)
            } ?? [], uniquingKeysWith: { _, latest in latest })
        do {
            let rows = try service?.store.remotes() ?? []
            // Unpaired Remotes stay in the database so past requests keep their owner, but they leave the list.
            remotes = rows.compactMap { row in
                guard row["revoked_at_ms"]?.integer == nil else { return nil }
                guard let id = row["remote_id"]?.string, let name = row["display_name"]?.string else {
                    return nil
                }
                return PairedRemote(
                    id: id, name: name, revoked: row["revoked_at_ms"]?.integer != nil,
                    status: connected[id] ?? nil)
            }
            connectedRemotes = remotes.filter { connected[$0.id] != nil && !$0.revoked }
            if service?.invitation == nil { invitation = nil }
        } catch { showError("Could not read pairings", error.localizedDescription) }
    }

    func pair() {
        do { invitation = try service?.createInvitation() } catch {
            showError("Could not create pairing", error.localizedDescription)
        }
    }

    // Dismissing the sheet must end the service's pairing window too, or its PIN rotation re-presents the sheet.
    func closePairing() {
        service?.endInvitation()
        invitation = nil
        pairingCode = nil
    }

    func revoke(_ remote: PairedRemote) {
        do {
            try service?.revoke(remote.id)
            refreshDevices()
            notify(remote.name + " was unpaired.")
        } catch { showError("Could not unpair Remote", error.localizedDescription) }
    }

    func setPolicy(_ enabled: Bool) {
        do {
            try service?.store.setPolicy(enabled)
            service?.queue.publish()
            notify(enabled ? "Cross-Remote edits allowed." : "Other Remotes' requests are protected.")
        } catch { showError("Could not change permissions", error.localizedDescription) }
    }

    /// Restarts the service with the saved configuration. Refuses while Music has a request in progress.
    func restartToApply() {
        guard !saving else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await service?.save(configuration)
                running = service?.network.ready ?? false
                scheduleUpdates()
                notify("Host restarted with the new settings.")
            } catch {
                service?.logger.log(
                    .error, category: "settings", action: "settings.save.failed", "Settings could not be saved",
                    metadata: ["error": error.localizedDescription])
                running = service?.network.ready ?? false
                showError("Host could not restart", error.localizedDescription)
            }
        }
    }

    func refreshCacheStats() {
        guard let cache = service?.cache else {
            cacheStats = nil
            return
        }
        cacheStats = try? cache.stats()
    }

    func clearCache() {
        guard !clearingCache, let cache = service?.cache else { return }
        clearingCache = true
        Task { @MainActor in
            defer { clearingCache = false }
            do {
                try cache.removeAll()
                refreshCacheStats()
                notify("Local cache cleared.")
            } catch { showError("Cache could not be cleared", error.localizedDescription) }
        }
    }

    func control(_ kind: String) {
        guard !controlling, let service else { return }
        controlling = true
        Task { @MainActor in
            defer { controlling = false }
            do {
                try await service.queue.hostControl(kind)
            } catch { showError("Music did not confirm the action", error.localizedDescription) }
        }
    }

    func checkUpdates(automatic: Bool = false) {
        guard HostBuild.updatesEnabled else { return }
        guard !updateBusy, let updater else { return }
        if automatic && (configuration.updates.repository.isEmpty || !configuration.automaticUpdates) { return }
        updateBusy = true
        updateProgress = 0
        updateStatus = nil
        Task { @MainActor in
            defer { updateBusy = false }
            do {
                let message = try await updater.check(configuration: configuration.updates)
                stagedVersion = updater.staged?.1.version
                if stagedVersion != nil {
                    installUpdate()
                } else if !automatic {
                    updateStatus = message
                }
            } catch {
                if !automatic { showError("Update could not be prepared", error.localizedDescription) }
            }
        }
    }

    func installUpdate() {
        guard HostBuild.updatesEnabled else { return }
        do {
            guard let service else { return }
            guard !service.queue.busy else {
                throw CadenzaError.failure(
                    "busy", "Wait for Music's current action to finish, then try installing the update again.")
            }
            try service.queue.flushCredits()
            try updater?.install(configuration: configuration.updates, store: service.store, queue: service.queue)
        } catch {
            // A read-only install location repeats on every automatic check, so its notice is shown only once.
            let location = (error as? CadenzaError)?.code == "update_location"
            if location {
                guard !UserDefaults.standard.bool(forKey: "cadenza.updateLocationNoticeShown") else { return }
                UserDefaults.standard.set(true, forKey: "cadenza.updateLocationNoticeShown")
            }
            showError("Update could not be installed", error.localizedDescription)
        }
    }

    /// A paired Remote asked for a Host update. The Remote's own button is the confirmation, so this path
    /// never opens a Host alert or notification. Failures are returned to the Remote instead.
    func remoteHostUpdate(_ action: String) async -> HostUpdateReply {
        guard HostBuild.updatesEnabled, let updater, let service else {
            return HostUpdateReply(state: "unavailable", version: nil, message: "Host updates are not available.")
        }
        let updates = configuration.updates
        switch action {
        case "check":
            guard !updateBusy else {
                return HostUpdateReply(state: "failed", version: nil, message: "Cadenza Host is already checking.")
            }
            updateBusy = true
            defer { updateBusy = false }
            do {
                _ = try await updater.check(configuration: updates)
            } catch {
                return HostUpdateReply(state: "failed", version: nil, message: error.localizedDescription)
            }
            stagedVersion = updater.staged?.1.version
            if let version = stagedVersion {
                guard !service.queue.busy else {
                    return HostUpdateReply(
                        state: "failed", version: nil, message: "Wait for Music's current action to finish.")
                }
                do {
                    try service.queue.flushCredits()
                    _ = try updater.validateInstall(queue: service.queue)
                } catch {
                    return HostUpdateReply(state: "failed", version: nil, message: error.localizedDescription)
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    do {
                        try updater.install(configuration: updates, store: service.store, queue: service.queue)
                    } catch {
                        service.logger.log(
                            .error,
                            category: "update",
                            action: "install.failed",
                            error.localizedDescription
                        )
                    }
                }
                return HostUpdateReply(state: "installing", version: version, message: nil)
            }
            return HostUpdateReply(state: "current", version: nil, message: "Cadenza Host is up to date.")
        case "install":
            guard let version = updater.staged?.1.version else {
                return HostUpdateReply(state: "failed", version: nil, message: "Check for a Host update first.")
            }
            guard !service.queue.busy else {
                return HostUpdateReply(
                    state: "failed", version: nil, message: "Wait for Music's current action to finish.")
            }
            do {
                try service.queue.flushCredits()
                _ = try updater.validateInstall(queue: service.queue)
            } catch {
                return HostUpdateReply(state: "failed", version: nil, message: error.localizedDescription)
            }
            Task { @MainActor in
                // Let the reply leave the socket before this process exits.
                try? await Task.sleep(for: .milliseconds(500))
                do {
                    try updater.install(configuration: updates, store: service.store, queue: service.queue)
                } catch {
                    service.logger.log(.error, category: "update", action: "install.failed", error.localizedDescription)
                }
            }
            return HostUpdateReply(state: "installing", version: version, message: nil)
        default:
            return HostUpdateReply(state: "failed", version: nil, message: "Unknown Host update action.")
        }
    }

    /// Keeps the Remote APK for this Host's release on disk, so Remotes can update over the LAN. Failures are logged only.
    private func refreshRemoteArtifact(_ service: HostService) {
        guard HostBuild.updatesEnabled else { return }
        let updates = configuration.updates
        let directory = service.supportDirectory
        Task { @MainActor in
            do {
                _ = try await RemoteUpdateCache.refresh(
                    hostVersion: HostBuild.version, configuration: updates, supportDirectory: directory)
            } catch {
                service.logger.log(
                    .warning, category: "update", action: "remote.artifact", error.localizedDescription)
            }
        }
    }

    func scheduleUpdates() {
        updateScheduler?.invalidate()
        guard HostBuild.updatesEnabled, configuration.automaticUpdates, !configuration.updates.repository.isEmpty else {
            return
        }
        let scheduler = NSBackgroundActivityScheduler(identifier: "app.cadence.host.updates")
        scheduler.interval = 2_700
        scheduler.tolerance = 300
        scheduler.repeats = true
        scheduler.qualityOfService = .utility
        scheduler.schedule { [weak self] completion in
            Task { @MainActor in
                self?.checkUpdates(automatic: true)
                completion(.finished)
            }
        }
        updateScheduler = scheduler
        checkUpdates(automatic: true)
    }

    private func checkPreviousInstallation() {
        guard let directory = updater?.directory else { return }
        let url = directory.appendingPathComponent("install-result.json")
        guard let data = try? Data(contentsOf: url),
            let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        if result["success"] as? Bool == true {
            notify("Cadenza Host updated.")
        } else {
            showError(
                "Host update did not finish", result["message"] as? String ?? "The previous installation was preserved."
            )
        }
        try? FileManager.default.removeItem(at: url)
    }

    func notify(_ message: String) {
        toastTask?.cancel()
        toast = message
        AccessibilityNotification.Announcement(message).post()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    func finishOnboarding() -> Bool {
        guard running, service?.network.peers.values.contains(where: { $0.authenticated }) == true else {
            showError("Connect a Remote first", "Keep Cadenza Remote connected while finishing setup.")
            return false
        }
        UserDefaults.standard.set(true, forKey: "onboardingComplete")
        onboardingComplete = true
        showingSetup = false
        return true
    }

    func showError(_ title: String, _ message: String) {
        prompt = HostPrompt(title: title, message: message)
    }
}
