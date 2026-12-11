import Foundation

/// What a permission probe learned.
enum PermissionProbeOutcome: Equatable, Sendable {
    /// Non-silent audio actually flowed through the probe.
    case audioObserved
    /// The probe ran but heard nothing before the deadline.
    case noAudio
    /// There is no default output device to probe against.
    case noOutputDevice
    /// A Core Audio object could not be created or started.
    case failed
}

/// A change in the audio environment that invalidates every live Channel.
///
/// A Channel is bound to an output device and to Audio Process objects, both of
/// which can disappear without the App noticing. Recovery tears the Channels
/// down and re-gates Permission before rebuilding (ADR-0007).
enum AudioEnvironmentChange: Equatable, Sendable {
    /// The system default output device changed: headphones, an unplug or a
    /// switch in System Settings.
    case outputDeviceChanged
    /// The Mac woke from sleep, so devices and IOProcs may have been reset.
    case wokeFromSleep
    /// `coreaudiod` restarted. Every HAL object and listener is gone.
    case systemAudioRestarted
}

/// A live path for one app: its Tap, private Aggregate Device and IOProc.
protocol ChannelHandle: AnyObject {
    /// Applies an effective gain in `0...1`. The `Mixer` combines Channel
    /// Volume, Channel mute and Master into this one number; the real-time path
    /// ramps to it instead of stepping, so drags and mute do not click.
    func setGain(_ gain: Float)

    /// Returns the peak level of the App's own output since the last call,
    /// before Channel Volume, mute or Master, and resets it. The meter
    /// therefore shows whether the App is producing sound even when its
    /// Channel is turned down, and falls to zero after silence.
    func takeMeterPeak() -> Float

    /// Tears the channel down and restores the app's direct output.
    func close()
}

/// The audio boundary the `Mixer` depends on.
///
/// `startPermissionProbe()` must only ever create a non-muting tap. Before
/// permission is confirmed there is no muting path at all.
///
/// A backend stops its probe before reporting an outcome. `stopPermissionProbe()`
/// is idempotent, and `Mixer` calls it defensively so a faulty backend cannot
/// leave a tap behind.
protocol AudioBackend: AnyObject {
    var onPermissionProbeOutcome: ((PermissionProbeOutcome) -> Void)? { get set }

    /// Reports the current Audible apps on the main thread whenever the set
    /// changes. The array is empty when nothing is Audible.
    var onAudibleAppsChanged: (([AudibleApp]) -> Void)? { get set }

    /// Reports a change that invalidates every live Channel, on the main
    /// thread. The `Mixer` ignores events while the Pause Control is engaged or
    /// before Permission is confirmed.
    var onAudioEnvironmentChanged: ((AudioEnvironmentChange) -> Void)? { get set }

    func startPermissionProbe()
    func stopPermissionProbe()

    /// Starts polling for Audible apps and immediately reports the current set.
    func startDiscovery()
    func stopDiscovery()

    /// Creates a muting tap + aggregate + IOProc for one Audible app at the
    /// given effective gain.
    ///
    /// Only safe after permission is confirmed; the caller enforces that.
    /// Returns nil when no output device exists or a Core Audio object cannot
    /// be created or started.
    func openChannel(for app: AudibleApp, gain: Float) -> ChannelHandle?
}
