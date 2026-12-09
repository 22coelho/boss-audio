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

    func startPermissionProbe()
    func stopPermissionProbe()
}
