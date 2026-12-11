import Foundation
import Observation
import ServiceManagement

/// The state of Boss Audio's Login Item registration, as the panel shows it.
enum LaunchAtLoginStatus: Equatable, Sendable {
    /// Not registered, which is the default for a fresh install.
    case disabled
    /// The app starts when the person logs in.
    case enabled
    /// Registered, but macOS still needs the person to approve it in Login
    /// Items. The app is not launched until that happens.
    case requiresApproval
    /// `SMAppService` cannot register this copy of the app.
    case unavailable
}

/// The seam between the toggle and `SMAppService`, so the default-off,
/// registration and failure behaviour is unit-testable. The real system call is
/// covered by manual QA.
protocol LaunchAtLoginService: AnyObject {
    var status: LaunchAtLoginStatus { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

final class SystemLaunchAtLoginService: LaunchAtLoginService {
    var status: LaunchAtLoginStatus {
        Self.mapped(SMAppService.mainApp.status)
    }

    /// `.notFound` means no Login Item exists for this copy, which is exactly
    /// the state a toggle should let the person try to change. Only a status
    /// this code does not understand disables the control.
    static func mapped(_ status: SMAppService.Status) -> LaunchAtLoginStatus {
        switch status {
        case .notRegistered, .notFound:
            .disabled
        case .enabled:
            .enabled
        case .requiresApproval:
            .requiresApproval
        @unknown default:
            .unavailable
        }
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// The Launch at Login toggle. It never registers the app on its own: only a
/// person toggling it on does that, so a fresh install defaults to off.
@Observable
final class LaunchAtLogin {
    private let service: LaunchAtLoginService
    private(set) var status: LaunchAtLoginStatus
    private(set) var lastError: String?

    init(service: LaunchAtLoginService = SystemLaunchAtLoginService()) {
        self.service = service
        self.status = service.status
    }

    /// Registered is on, even while macOS is waiting for approval, so the
    /// toggle keeps matching what the person asked for.
    var isOn: Bool {
        status == .enabled || status == .requiresApproval
    }

    var needsApproval: Bool {
        status == .requiresApproval
    }

    var isUnavailable: Bool {
        status == .unavailable
    }

    func setEnabled(_ enabled: Bool) {
        guard !isUnavailable, enabled != isOn else { return }
        lastError = nil

        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            lastError = enabled
                ? "Boss Audio couldn't be added to Login Items."
                : "Boss Audio couldn't be removed from Login Items."
            Log.error(
                "launch at login \(enabled ? "register" : "unregister") failed: \(error)"
            )
        }

        // Read the status directly so a failure's message survives; `refresh()`
        // is for an external change and clears a stale error.
        status = service.status
    }

    /// Reads the current status again, so approval granted in System Settings
    /// is reflected without relaunching. A failure message survives until the
    /// Login Item actually changes, so reopening the panel does not erase it.
    func refresh() {
        let current = service.status
        if current != status {
            lastError = nil
        }
        status = current
    }

    func openSystemSettings() {
        service.openSystemSettings()
    }
}
