import Foundation

/// The product's view of System Audio Recording access.
///
/// `confirmed` is only reachable from an observed non-silent audio buffer. A
/// successful tap creation, aggregate or `OSStatus` is deliberately not enough:
/// the spike showed that denial returns `noErr` while delivering silence.
enum PermissionState: Equatable, Sendable {
    case needsPermission
    case checking
    case confirmed
    case notVerified
    case noOutputDevice
}
