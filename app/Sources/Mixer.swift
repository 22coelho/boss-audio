import Foundation
import Observation

/// The only interface the UI depends on.
///
/// This ticket wires the permission gate; channels arrive in a later ticket.
@Observable
final class Mixer {
    private(set) var permission: PermissionState = .needsPermission

    private let backend: AudioBackend

    init(backend: AudioBackend) {
        self.backend = backend
        backend.onPermissionProbeOutcome = { [weak self] outcome in
            self?.handle(outcome)
        }
    }

    /// Starts a fresh verification probe. The probe is non-muting and is the
    /// only thing that may create the system prompt.
    func verifyPermission() {
        guard permission != .checking else { return }
        permission = .checking
        backend.startPermissionProbe()
    }

    /// Stops waiting and shows the recovery instructions immediately.
    func stopVerification() {
        guard permission == .checking else { return }
        backend.stopPermissionProbe()
        permission = .notVerified
    }

    /// Tears down the probe. Safe to call at any time, including on quit.
    func shutdown() {
        backend.stopPermissionProbe()
    }

    private func handle(_ outcome: PermissionProbeOutcome) {
        guard permission == .checking else { return }

        backend.stopPermissionProbe()

        switch outcome {
        case .audioObserved:
            permission = .confirmed
        case .noAudio, .failed:
            permission = .notVerified
        case .noOutputDevice:
            permission = .noOutputDevice
        }
    }
}
