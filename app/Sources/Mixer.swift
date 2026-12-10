import AppKit
import Foundation
import Observation

/// The panel's view of one Channel: the App's identity, icon, Volume, mute and
/// live output level.
struct ChannelRow: Identifiable {
    let id: pid_t
    let name: String
    let bundleID: String
    let icon: NSImage?
    var volume: Float
    var isMuted: Bool
    /// Peak output in `0...1` since the last meter poll.
    var meterLevel: Float
}

/// The persisted Mixer state the next launch must start from.
///
/// Only the Pause Control survives across launches in this ticket. Per-app
/// Volume and mute persistence is #8.
protocol MixerStateStore: AnyObject {
    var isPaused: Bool { get set }
}

/// Stores the Pause Control in `UserDefaults`, so quitting while paused starts
/// the next launch paused. Absent means active, which is the first-run default.
final class UserDefaultsMixerStateStore: MixerStateStore {
    private static let key = "com.coelho22.boss-audio.mixer.isPaused"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isPaused: Bool {
        get { defaults.bool(forKey: Self.key) }
        set { defaults.set(newValue, forKey: Self.key) }
    }
}

/// The only interface the UI depends on.
///
/// One Channel per Audible App, and every Channel is independent (ADR-0002):
/// adding or removing one never rebuilds another. A Channel is rebuilt only
/// when its own App's Audio Processes change, because a Tap's process list is
/// fixed at creation. Volume and mute carry across that rebuild.
@Observable
final class Mixer {
    private(set) var permission: PermissionState = .needsPermission
    private(set) var channelRows: [ChannelRow] = []

    /// Master Volume and mute are Boss Audio's own controls. They never touch
    /// macOS System Volume, which stays wherever the person set it.
    private(set) var masterVolume: Float = 1
    private(set) var masterMuted = false

    /// The Pause Control. While paused no Channel exists, so every App plays
    /// directly; Resume rebuilds the Channels at their saved levels.
    private(set) var isPaused: Bool

    private let backend: AudioBackend
    private let stateStore: MixerStateStore
    private var channels: [pid_t: LiveChannel] = [:]
    /// The Volume and mute of the Channels closed by Pause, keyed by App. The
    /// first discovery report after Resume applies them; any App that did not
    /// come back is released, matching the normal "stops being Audible"
    /// behaviour.
    private var pausedSettings: [pid_t: ChannelSettings] = [:]
    private var meterTimer: Timer?
    private var terminationObserver: NSObjectProtocol?

    private struct LiveChannel {
        var app: AudibleApp
        let handle: ChannelHandle
        var volume: Float
        var muted: Bool
    }

    private struct ChannelSettings {
        var volume: Float
        var muted: Bool
    }

    init(backend: AudioBackend, stateStore: MixerStateStore = UserDefaultsMixerStateStore()) {
        self.backend = backend
        self.stateStore = stateStore
        self.isPaused = stateStore.isPaused

        backend.onPermissionProbeOutcome = { [weak self] outcome in
            self?.handle(outcome)
        }
        backend.onAudibleAppsChanged = { [weak self] apps in
            self?.handleAudibleApps(apps)
        }

        // Quit must restore direct output even when it does not come from the
        // panel button (Cmd-Q, logout, a terminate from elsewhere).
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.shutdown()
        }
    }

    deinit {
        meterTimer?.invalidate()
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
    }

    /// Starts a fresh verification probe. The probe is non-muting and is the
    /// only thing that may create the system prompt.
    func verifyPermission() {
        // Paused means no Tap at all, probe included. Resume leaves the Paused
        // state first, so its permission check still runs.
        guard permission != .checking, !isPaused else { return }
        // Checking again must not keep a muting tap alive: the probe needs to
        // hear the app directly, and a revoked grant must not stay in control.
        if permission == .confirmed {
            releaseChannels()
        }
        Log.info("permission: checking")
        permission = .checking
        backend.startPermissionProbe()
    }

    /// Stops waiting and shows the recovery instructions immediately.
    func stopVerification() {
        guard permission == .checking else { return }
        backend.stopPermissionProbe()
        releaseChannels()
        permission = .notVerified
    }

    /// Applies a Volume in `0...1` to one Channel. The backend ramps.
    func setVolume(_ volume: Float, for appID: pid_t) {
        let clamped = min(1, max(0, volume))
        guard let channel = updateChannel(appID, { $0.volume = clamped }) else { return }
        Log.debug("volume: \(channel.app.name) = \(clamped)")
    }

    /// Applies a Master Volume in `0...1` to every Channel. The per-app Volume
    /// is untouched, so turning Master back up restores the mix.
    func setMasterVolume(_ volume: Float) {
        let clamped = min(1, max(0, volume))
        masterVolume = clamped
        applyMasterGain()
        Log.debug("master volume = \(clamped)")
    }

    /// Silences every Channel through Master, separately from per-app mute.
    func setMasterMuted(_ muted: Bool) {
        masterMuted = muted
        applyMasterGain()
        Log.debug("master mute = \(muted)")
    }

    /// Mutes or unmutes one Channel. Mute silences it without discarding its
    /// Volume, so unmute returns to the level the person had set.
    func setMuted(_ muted: Bool, for appID: pid_t) {
        guard let channel = updateChannel(appID, { $0.muted = muted }) else { return }
        Log.debug("mute: \(channel.app.name) = \(muted)")
    }

    /// The Pause Control: closes every Channel, so the Apps play directly.
    ///
    /// The Volume and mute each Channel had are kept for Resume, but no Tap or
    /// Aggregate Device survives, so nothing can be left muted. The Paused state
    /// is persisted before anything is torn down, so a crash mid-Pause still
    /// starts paused next time (with no Channels to restore).
    func pause() {
        guard !isPaused, permission == .confirmed else { return }

        isPaused = true
        stateStore.isPaused = true
        pausedSettings = channels.mapValues {
            ChannelSettings(volume: $0.volume, muted: $0.muted)
        }
        releaseChannels()
        Log.notice("mixer paused")
    }

    /// Leaves the Paused state and rebuilds the mix.
    ///
    /// With Permission already confirmed, Discovery restarts and the first
    /// report recreates every Channel at its held Volume and mute. After a
    /// launch in the Paused state, Permission is not yet confirmed, so Resume
    /// runs the Permission Probe and the normal gate applies.
    func resume() {
        guard isPaused else { return }

        isPaused = false
        stateStore.isPaused = false
        Log.notice("mixer resumed")

        if permission == .confirmed {
            backend.startDiscovery()
        } else {
            verifyPermission()
        }
    }

    /// Tears down the probe, discovery and every Channel. Safe to call at any
    /// time, including on quit.
    func shutdown() {
        backend.stopPermissionProbe()
        releaseChannels()
        pausedSettings.removeAll()
    }

    /// Reads each Channel's peak since the last poll and publishes it on the
    /// row. The meter timer calls this while Channels exist; tests drive it
    /// directly instead of waiting on a clock.
    func updateMeters() {
        guard !channelRows.isEmpty else { return }
        for index in channelRows.indices {
            let id = channelRows[index].id
            channelRows[index].meterLevel = channels[id]?.handle.takeMeterPeak() ?? 0
        }
    }

    private func handle(_ outcome: PermissionProbeOutcome) {
        guard permission == .checking else { return }

        backend.stopPermissionProbe()

        switch outcome {
        case .audioObserved:
            Log.notice("permission: confirmed")
            permission = .confirmed
            // A paused Mixer still has no Channels; Resume starts discovery.
            if !isPaused {
                backend.startDiscovery()
            }
        case .noAudio, .failed:
            Log.notice("permission: not verified (\(outcome))")
            permission = .notVerified
        case .noOutputDevice:
            Log.notice("permission: no output device")
            permission = .noOutputDevice
        }
    }

    private func handleAudibleApps(_ apps: [AudibleApp]) {
        // A report that arrives after Pause must not recreate a Channel; no Tap
        // may exist while the Pause Control is engaged.
        guard permission == .confirmed, !isPaused else { return }
        reconcile(with: apps)
    }

    /// Makes the live Channels match `apps` with as little churn as possible.
    ///
    /// Apps that stopped leave; apps that started join; existing Channels keep
    /// their handle and Volume. Only a changed process set forces that one
    /// Channel to be rebuilt, and no other Channel is touched.
    private func reconcile(with apps: [AudibleApp]) {
        // Resume rebuilds from the Volume and mute held by Pause. Only the first
        // report
        // after Resume can claim them; an App that did not come back is
        // released like any App that stopped being Audible.
        let resumeSettings = pausedSettings
        pausedSettings.removeAll()

        let audibleIDs = Set(apps.map(\.id))

        for (id, channel) in channels where !audibleIDs.contains(id) {
            channel.handle.close()
            channels[id] = nil
            Log.notice("channel row closed: \(channel.app.name)")
        }

        var rows: [ChannelRow] = []
        rows.reserveCapacity(apps.count)

        for app in apps {
            if var live = channels[app.id] {
                if Set(live.app.processObjectIDs) != Set(app.processObjectIDs) {
                    let volume = live.volume
                    let muted = live.muted
                    live.handle.close()
                    channels[app.id] = nil
                    Log.notice("channel row rebuilt: \(app.name)")
                    if let row = openChannel(for: app, volume: volume, muted: muted) {
                        rows.append(row)
                    }
                } else {
                    live.app = app
                    channels[app.id] = live
                    rows.append(row(for: live))
                }
            } else if let row = openChannel(
                for: app,
                volume: resumeSettings[app.id]?.volume ?? 1,
                muted: resumeSettings[app.id]?.muted ?? false
            ) {
                rows.append(row)
            }
        }

        channelRows = rows
        if channels.isEmpty {
            stopMeterUpdates()
        }
    }

    private func openChannel(for app: AudibleApp, volume: Float, muted: Bool) -> ChannelRow? {
        let gain = appliedGain(volume: volume, muted: muted)
        guard let handle = backend.openChannel(for: app, gain: gain) else {
            Log.error("mixer: could not open a channel for \(app.name)")
            return nil
        }
        let live = LiveChannel(app: app, handle: handle, volume: volume, muted: muted)
        channels[app.id] = live
        startMeterUpdates()
        Log.notice("channel row opened: \(app.name)")
        return row(for: live)
    }

    private func row(for channel: LiveChannel) -> ChannelRow {
        // A reconcile rebuilds rows; carry the last meter reading so an
        // unrelated app starting or leaving does not blank every other meter
        // for a frame. A genuinely new Channel has no previous row and starts
        // at zero.
        let meterLevel = channelRows.first(where: { $0.id == channel.app.id })?.meterLevel ?? 0
        return ChannelRow(
            id: channel.app.id,
            name: channel.app.name,
            bundleID: channel.app.bundleID,
            icon: channel.app.icon,
            volume: channel.volume,
            isMuted: channel.muted,
            meterLevel: meterLevel
        )
    }

    /// The single gain the real-time path applies: Channel Volume times Master,
    /// silenced by either mute. One multiply in the audio callback.
    private func appliedGain(volume: Float, muted: Bool) -> Float {
        muted ? 0 : volume * masterGain
    }

    /// Changes one live Channel, mirrors Volume and mute onto its row, and
    /// applies the resulting gain. The row and Channel must not drift apart;
    /// this is the only place either is updated.
    @discardableResult
    private func updateChannel(
        _ appID: pid_t,
        _ change: (inout LiveChannel) -> Void
    ) -> LiveChannel? {
        guard var channel = channels[appID] else { return nil }
        change(&channel)
        channels[appID] = channel

        if let index = channelRows.firstIndex(where: { $0.id == appID }) {
            channelRows[index].volume = channel.volume
            channelRows[index].isMuted = channel.muted
        }

        channel.handle.setGain(
            appliedGain(volume: channel.volume, muted: channel.muted)
        )
        return channel
    }

    private var masterGain: Float {
        masterMuted ? 0 : masterVolume
    }

    private func applyMasterGain() {
        for channel in channels.values {
            channel.handle.setGain(
                appliedGain(volume: channel.volume, muted: channel.muted)
            )
        }
    }

    /// Meters run only while at least one Channel exists, so an idle mixer
    /// costs nothing.
    private func startMeterUpdates() {
        guard meterTimer == nil, !channels.isEmpty else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.updateMeters()
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    private func stopMeterUpdates() {
        meterTimer?.invalidate()
        meterTimer = nil
    }

    /// Stops watching for Audible Apps and closes every Channel, restoring
    /// direct output. The Permission Probe is not touched; callers that own one
    /// stop it first.
    private func releaseChannels() {
        backend.stopDiscovery()
        teardownChannels()
    }

    private func teardownChannels() {
        guard !channels.isEmpty || !channelRows.isEmpty else { return }

        stopMeterUpdates()
        for (_, channel) in channels {
            channel.handle.close()
            Log.notice("channel row closed: \(channel.app.name)")
        }
        channels.removeAll()
        channelRows = []
    }
}
