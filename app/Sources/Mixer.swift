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

/// One App's remembered Volume and mute, stored by bundle ID so it survives
/// both the App quitting and Boss Audio relaunching.
struct AppSettings: Equatable {
    var volume: Float
    var muted: Bool

    /// What an App that has never been adjusted starts at.
    static let `default` = AppSettings(volume: 1, muted: false)
}

/// The persisted Mixer state the next launch must start from.
///
/// The Pause Control and each App's Volume and mute survive across launches.
/// App Settings are keyed by bundle ID, not PID, because a returning App gets a
/// new process.
protocol MixerStateStore: AnyObject {
    var isPaused: Bool { get set }

    /// The remembered Settings for one App, or nil when it has never been
    /// adjusted or its stored entry cannot be read.
    func settings(forBundleID bundleID: String) -> AppSettings?
    func setSettings(_ settings: AppSettings, forBundleID bundleID: String)
}

/// Stores the Pause Control and per-App Settings in `UserDefaults`, so quitting
/// while paused starts the next launch paused and each App returns at its
/// Volume and mute.
final class UserDefaultsMixerStateStore: MixerStateStore {
    private static let pausedKey = "com.coelho22.boss-audio.mixer.isPaused"
    /// A dictionary keyed by bundle ID. Each value is a small dictionary with
    /// `volume` and `muted`; an entry that does not parse is ignored on its own.
    /// Internal so the unit suite can seed corrupt entries directly.
    static let appsKey = "com.coelho22.boss-audio.mixer.apps"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isPaused: Bool {
        get { defaults.bool(forKey: Self.pausedKey) }
        set { defaults.set(newValue, forKey: Self.pausedKey) }
    }

    func settings(forBundleID bundleID: String) -> AppSettings? {
        guard !bundleID.isEmpty,
              let apps = defaults.dictionary(forKey: Self.appsKey),
              let entry = apps[bundleID] as? [String: Any],
              let volume = numericValue(entry["volume"]),
              let muted = booleanValue(entry["muted"])
        else { return nil }

        let level = volume.floatValue
        // A non-finite Volume is corrupt, not a level the audio path can use.
        guard level.isFinite else { return nil }

        return AppSettings(
            volume: min(1, max(0, level)),
            muted: muted
        )
    }

    func setSettings(_ settings: AppSettings, forBundleID bundleID: String) {
        guard !bundleID.isEmpty else { return }

        var apps = defaults.dictionary(forKey: Self.appsKey) ?? [:]
        apps[bundleID] = [
            "volume": settings.volume,
            "muted": settings.muted
        ]
        defaults.set(apps, forKey: Self.appsKey)
    }

    /// A numeric plist value. A Bool also bridges to `NSNumber`, so the Core
    /// Foundation type is checked rather than a Swift cast.
    private func numericValue(_ value: Any?) -> NSNumber? {
        guard let value,
              CFGetTypeID(value as CFTypeRef) == CFNumberGetTypeID()
        else { return nil }
        return value as? NSNumber
    }

    private func booleanValue(_ value: Any?) -> Bool? {
        guard let value,
              CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID(),
              let number = value as? NSNumber
        else { return nil }
        return number.boolValue
    }
}

/// Why an automatic Recovery left the Mixer without control.
///
/// While a `RecoveryReason` is set no Channel exists, so every App plays
/// directly and nothing is left silent. The panel explains what happened and
/// offers a way back (ADR-0007).
enum RecoveryReason: Equatable, Sendable {
    /// The Permission Probe ran after a rebind but heard nothing, which is what
    /// a revoked grant looks like from a new Tap.
    case accessUnconfirmed
    /// There was no usable output device, or no Channel could be rebuilt.
    case audioUnavailable
}

/// The only interface the UI depends on.
///
/// One Channel per Audible App, and every Channel is independent (ADR-0002):
/// adding or removing one never rebuilds another. A Channel is rebuilt only
/// when its own App's Audio Processes change, because a Tap's process list is
/// fixed at creation. Volume and mute carry across that rebuild, and the
/// persisted Settings bring them back when the App or Boss Audio relaunches.
@Observable
final class Mixer {
    private(set) var permission: PermissionState = .needsPermission
    private(set) var channelRows: [ChannelRow] = []

    /// Master Volume and mute are Boss Audio's own controls. They never touch
    /// macOS System Volume, which stays wherever the person set it.
    private(set) var masterVolume: Float = 1
    private(set) var masterMuted = false

    /// The Pause Control. While paused no Channel exists, so every App plays
    /// directly; Resume rebuilds the Channels at their persisted Volume and
    /// mute.
    private(set) var isPaused: Bool

    /// Set when an automatic Recovery could not rebuild the mix. The Mixer has
    /// paused itself: no Channel or probe is alive, and the panel explains why.
    /// It survives a retry so Stop Waiting can return to the explanation; an
    /// outcome clears or replaces it.
    private(set) var recovery: RecoveryReason?

    /// True while Boss Audio is not controlling audio, whether the person
    /// pressed Pause or a Recovery paused or is re-gating the mixer. The menu
    /// bar and panel use it to show a distinct icon.
    var isSuspended: Bool { isPaused || recovery != nil || gateWasAutomatic }

    private let backend: AudioBackend
    private let stateStore: MixerStateStore
    private var channels: [pid_t: LiveChannel] = [:]
    private var meterTimer: Timer?
    private var terminationObserver: NSObjectProtocol?

    /// Why the Permission Probe is running, so an outcome can tell an automatic
    /// Recovery apart from a person-driven check.
    private var gateWasAutomatic = false
    /// Whether this gate leads to a rebuild of an existing mix. The first
    /// non-empty discovery report after it must then prove it opened at least
    /// one Channel.
    private var gateIsRebuild = false
    /// Set when the first Audible App after a silent environment change must
    /// run the gate, because there was no Channel to prove it against yet.
    private var pendingGate = false
    /// Set when a gate confirms and the first rebuild must prove it could open
    /// at least one Channel. Cleared by that first non-empty report.
    private var awaitingRebuildCheck = false

    private struct LiveChannel {
        var app: AudibleApp
        let handle: ChannelHandle
        var settings: AppSettings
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
        backend.onAudioEnvironmentChanged = { [weak self] change in
            self?.handleEnvironmentChange(change)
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
        // A person-driven check is also the way out of a Recovery: the panel
        // shows the checking state, and the reason survives until the outcome.
        beginGate(automatic: false)
    }

    /// Releases every Channel and starts the Permission Probe.
    ///
    /// Checking again must not keep a muting Tap alive: the probe needs to hear
    /// the App directly, and a revoked grant must not stay in control. A
    /// Recovery uses the same gate, because the spike showed that a new Tap
    /// after revocation silently delivers silence.
    private func beginGate(automatic: Bool) {
        // Any gate that replaces a mix must prove it can rebuild. A first-run
        // check has nothing to rebuild, so it skips the post-confirm check.
        gateIsRebuild = permission == .confirmed
            || permission == .checking
            || recovery != nil
            || !channels.isEmpty
        // A probe must never run alongside a live muting Tap. A fresh gate from
        // an unengaged state has nothing to release, so it does not churn
        // discovery counters.
        if permission == .confirmed || !channels.isEmpty || !channelRows.isEmpty {
            releaseChannels()
        }
        gateWasAutomatic = automatic
        awaitingRebuildCheck = false
        pendingGate = false
        // A Recovery stays set while the gate runs, so the panel can show
        // progress first and Stop Waiting can return to its explanation. The
        // outcome clears or replaces it.
        Log.info("permission: checking (\(automatic ? "recovery" : "person"))")
        permission = .checking
        backend.startPermissionProbe()
    }

    /// Stops waiting and shows the recovery instructions immediately.
    func stopVerification() {
        guard permission == .checking else { return }
        backend.stopPermissionProbe()
        releaseChannels()
        gateWasAutomatic = false
        gateIsRebuild = false
        permission = .notVerified
    }

    /// Applies a Volume in `0...1` to one Channel. The backend ramps.
    func setVolume(_ volume: Float, for appID: pid_t) {
        let clamped = min(1, max(0, volume))
        guard let channel = updateChannel(appID, { $0.settings.volume = clamped }) else { return }
        saveSettings(of: channel)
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
        guard let channel = updateChannel(appID, { $0.settings.muted = muted }) else { return }
        saveSettings(of: channel)
        Log.debug("mute: \(channel.app.name) = \(muted)")
    }

    /// The Pause Control: closes every Channel, so the Apps play directly.
    ///
    /// The Volume and mute each Channel had are already persisted by bundle ID,
    /// so Resume (or a later launch) rebuilds each returning App at its level.
    /// No Tap or Aggregate Device survives, so nothing can be left muted. The
    /// Paused state is persisted before anything is torn down, so a crash
    /// mid-Pause still starts paused next time.
    func pause() {
        guard !isPaused, permission == .confirmed, recovery == nil else { return }

        isPaused = true
        stateStore.isPaused = true
        releaseChannels()
        Log.notice("mixer paused")
    }

    /// Leaves the Paused state and rebuilds the mix.
    ///
    /// With Permission already confirmed, Discovery restarts and the first
    /// report recreates every Channel at its persisted Volume and mute. After a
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

        let automatic = gateWasAutomatic
        let rebuilding = gateIsRebuild
        gateWasAutomatic = false
        gateIsRebuild = false
        backend.stopPermissionProbe()

        switch outcome {
        case .audioObserved:
            Log.notice("permission: confirmed")
            recovery = nil
            permission = .confirmed
            // A paused Mixer still has no Channels; Resume starts discovery.
            // Any gate that replaces a mix must prove it rebuilt: the first
            // report after this gate checks that at least one Channel opened.
            awaitingRebuildCheck = rebuilding
            if !isPaused {
                backend.startDiscovery()
            }
        case .noAudio:
            Log.notice("permission: not verified (noAudio)")
            applyFailure(.accessUnconfirmed, permission: .notVerified, automatic: automatic)
        case .failed:
            Log.notice("permission: not verified (failed)")
            applyFailure(.audioUnavailable, permission: .notVerified, automatic: automatic)
        case .noOutputDevice:
            Log.notice("permission: no output device")
            applyFailure(.audioUnavailable, permission: .noOutputDevice, automatic: automatic)
        }
    }

    /// Ends a failed gate. An automatic one pauses the Mixer with an
    /// explanation; a person-driven one falls back to the ordinary recovery
    /// screen, which already explains that nothing was changed.
    private func applyFailure(
        _ reason: RecoveryReason,
        permission state: PermissionState,
        automatic: Bool
    ) {
        if automatic {
            enterRecovery(reason, permission: state)
        } else {
            recovery = nil
            permission = state
        }
    }

    /// The one path into the Recovery state. It guarantees no Tap, Aggregate
    /// Device or IOProc survives, so a failed Recovery cannot leave an App
    /// silent, and records why the Mixer is not in control. It does not touch
    /// the persisted Pause Control: Recovery is a runtime state, not the
    /// person's choice.
    private func enterRecovery(_ reason: RecoveryReason, permission state: PermissionState) {
        releaseChannels()
        backend.stopPermissionProbe()
        recovery = reason
        permission = state
        Log.notice("mixer paused for recovery: \(reason)")
    }

    /// A device switch, a wake or a `coreaudiod` restart invalidated every
    /// Channel. Hand every App back to direct playback, then prove Permission
    /// on the new audio graph before rebuilding any muting Tap.
    private func handleEnvironmentChange(_ change: AudioEnvironmentChange) {
        guard !isPaused else { return }

        // Engaged means the Mixer owns Channels, is already checking, or is
        // paused in Recovery and waiting for the output to come back. First-run
        // onboarding stays person-driven.
        let engaged = permission == .confirmed || permission == .checking || recovery != nil
        guard engaged else { return }

        Log.notice("environment changed: \(change)")

        // With no live Channel nothing is muted, and a probe would have no audio
        // to hear: a silent headphone switch or wake would fake a permission
        // failure. Keep the confirmation and gate when the next Audible App
        // gives the probe something to verify. A Recovery retries immediately,
        // because its Channels are already gone and the change may be the
        // output returning.
        if permission == .confirmed, recovery == nil, channels.isEmpty {
            pendingGate = true
            return
        }

        // A change during an automatic gate stays automatic. A change during
        // the person's first-run or Check Again probe stays person-driven, so a
        // later failure shows the ordinary screen rather than claiming the
        // Mixer paused itself.
        let automatic: Bool
        if permission == .checking {
            automatic = gateWasAutomatic
        } else {
            automatic = true
        }
        beginGate(automatic: automatic)
    }

    private func handleAudibleApps(_ apps: [AudibleApp]) {
        // A report that arrives after Pause or a Recovery must not recreate a
        // Channel; no Tap may exist while the Mixer is not in control.
        guard permission == .confirmed, !isPaused, recovery == nil else { return }

        // A silent environment change deferred the gate until there is audio to
        // verify. This is that moment: prove Permission before creating a
        // muting Tap on the new device.
        if pendingGate, !apps.isEmpty {
            beginGate(automatic: true)
            return
        }
        reconcile(with: apps)
    }

    /// Makes the live Channels match `apps` with as little churn as possible.
    ///
    /// Apps that stopped leave; apps that started join; existing Channels keep
    /// their handle and Volume. Only a changed process set forces that one
    /// Channel to be rebuilt, and no other Channel is touched. A Channel that
    /// opens uses the App's persisted Settings, or the 100% / unmuted default
    /// when the App has never been adjusted.
    private func reconcile(with apps: [AudibleApp]) {
        let audibleIDs = Set(apps.map(\.id))

        for (id, channel) in channels where !audibleIDs.contains(id) {
            channel.handle.close()
            channels[id] = nil
            Log.notice("channel row closed: \(channel.app.name)")
        }

        var rows: [ChannelRow] = []
        rows.reserveCapacity(apps.count)

        for app in apps {
            // Identity is the bundle ID. A recycled PID must not let the
            // previous App's in-memory Settings carry over to a different App.
            if var live = channels[app.id], live.app.bundleID == app.bundleID {
                if Set(live.app.processObjectIDs) != Set(app.processObjectIDs) {
                    let settings = live.settings
                    live.handle.close()
                    channels[app.id] = nil
                    Log.notice("channel row rebuilt: \(app.name)")
                    if let row = openChannel(for: app, settings: settings) {
                        rows.append(row)
                    }
                } else {
                    live.app = app
                    channels[app.id] = live
                    rows.append(row(for: live))
                }
            } else {
                if let stale = channels.removeValue(forKey: app.id) {
                    stale.handle.close()
                    Log.notice("channel row closed: \(stale.app.name)")
                }
                if let row = openChannel(for: app, settings: savedSettings(for: app)) {
                    rows.append(row)
                }
            }
        }

        channelRows = rows
        if channels.isEmpty {
            stopMeterUpdates()
        }

        // A gate that replaced a mix promised the person their Channels back.
        // If it confirmed but not one Channel could open while Apps are
        // Audible, surface a paused state instead of a confirmed-but-empty
        // mixer.
        if awaitingRebuildCheck, !apps.isEmpty {
            awaitingRebuildCheck = false
            if channels.isEmpty {
                enterRecovery(.audioUnavailable, permission: .confirmed)
            }
        }
    }

    private func savedSettings(for app: AudibleApp) -> AppSettings {
        stateStore.settings(forBundleID: app.bundleID) ?? .default
    }

    private func saveSettings(of channel: LiveChannel) {
        stateStore.setSettings(channel.settings, forBundleID: channel.app.bundleID)
    }

    private func openChannel(for app: AudibleApp, settings: AppSettings) -> ChannelRow? {
        let gain = appliedGain(settings)
        guard let handle = backend.openChannel(for: app, gain: gain) else {
            Log.error("mixer: could not open a channel for \(app.name)")
            return nil
        }
        let live = LiveChannel(app: app, handle: handle, settings: settings)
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
            volume: channel.settings.volume,
            isMuted: channel.settings.muted,
            meterLevel: meterLevel
        )
    }

    /// The single gain the real-time path applies: Channel Volume times Master,
    /// silenced by either mute. One multiply in the audio callback.
    private func appliedGain(_ settings: AppSettings) -> Float {
        settings.muted ? 0 : settings.volume * masterGain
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
            channelRows[index].volume = channel.settings.volume
            channelRows[index].isMuted = channel.settings.muted
        }

        channel.handle.setGain(appliedGain(channel.settings))
        return channel
    }

    private var masterGain: Float {
        masterMuted ? 0 : masterVolume
    }

    private func applyMasterGain() {
        for channel in channels.values {
            channel.handle.setGain(appliedGain(channel.settings))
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
