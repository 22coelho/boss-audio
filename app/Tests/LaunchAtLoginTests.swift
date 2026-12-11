import ServiceManagement
import XCTest

private struct TestError: Error {}

final class FakeLaunchAtLoginService: LaunchAtLoginService {
    var status: LaunchAtLoginStatus
    var statusAfterRegister: LaunchAtLoginStatus?
    var registerError: Error?
    var unregisterError: Error?

    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    private(set) var openSettingsCount = 0

    init(status: LaunchAtLoginStatus = .disabled) {
        self.status = status
    }

    func register() throws {
        registerCount += 1
        if let registerError { throw registerError }
        status = statusAfterRegister ?? .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        if let unregisterError { throw unregisterError }
        status = .disabled
    }

    func openSystemSettings() {
        openSettingsCount += 1
    }
}

final class LaunchAtLoginTests: XCTestCase {
    func testStartsOffAndNeverRegistersOnLaunch() {
        let service = FakeLaunchAtLoginService(status: .disabled)
        let model = LaunchAtLogin(service: service)

        XCTAssertFalse(model.isOn)
        XCTAssertEqual(service.registerCount, 0)
    }

    func testEnablingRegistersTheApp() {
        let service = FakeLaunchAtLoginService(status: .disabled)
        let model = LaunchAtLogin(service: service)

        model.setEnabled(true)

        XCTAssertTrue(model.isOn)
        XCTAssertFalse(model.isUnavailable)
        XCTAssertEqual(service.registerCount, 1)
    }

    func testDisablingUnregistersTheApp() {
        let service = FakeLaunchAtLoginService(status: .enabled)
        let model = LaunchAtLogin(service: service)

        model.setEnabled(false)

        XCTAssertFalse(model.isOn)
        XCTAssertEqual(service.unregisterCount, 1)
    }

    func testPendingApprovalStaysOnAndAsksForApproval() {
        let service = FakeLaunchAtLoginService(status: .disabled)
        service.statusAfterRegister = .requiresApproval
        let model = LaunchAtLogin(service: service)

        model.setEnabled(true)

        XCTAssertTrue(model.isOn)
        XCTAssertTrue(model.needsApproval)
        XCTAssertEqual(service.registerCount, 1)
    }

    func testTurningOffWhileApprovalIsPendingUnregisters() {
        let service = FakeLaunchAtLoginService(status: .requiresApproval)
        let model = LaunchAtLogin(service: service)

        model.setEnabled(false)

        XCTAssertFalse(model.isOn)
        XCTAssertEqual(service.unregisterCount, 1)
    }

    func testFailedRegistrationStaysOffAndReportsAnError() {
        let service = FakeLaunchAtLoginService(status: .disabled)
        service.registerError = TestError()
        let model = LaunchAtLogin(service: service)

        model.setEnabled(true)

        XCTAssertFalse(model.isOn)
        XCTAssertNotNil(model.lastError)
    }

    func testUnavailableServiceIsNotToggled() {
        let service = FakeLaunchAtLoginService(status: .unavailable)
        let model = LaunchAtLogin(service: service)

        model.setEnabled(true)

        XCTAssertFalse(model.isOn)
        XCTAssertTrue(model.isUnavailable)
        XCTAssertEqual(service.registerCount, 0)
    }

    func testRefreshPicksUpApprovalInSystemSettings() {
        let service = FakeLaunchAtLoginService(status: .requiresApproval)
        let model = LaunchAtLogin(service: service)
        XCTAssertTrue(model.needsApproval)

        service.status = .enabled
        model.refresh()

        XCTAssertTrue(model.isOn)
        XCTAssertFalse(model.needsApproval)
    }

    func testOpenSystemSettingsDelegatesToTheService() {
        let service = FakeLaunchAtLoginService()
        let model = LaunchAtLogin(service: service)

        model.openSystemSettings()

        XCTAssertEqual(service.openSettingsCount, 1)
    }

    func testRefreshClearsAStaleErrorOnceTheLoginItemChanges() {
        let service = FakeLaunchAtLoginService(status: .disabled)
        service.registerError = TestError()
        let model = LaunchAtLogin(service: service)

        model.setEnabled(true)
        XCTAssertNotNil(model.lastError)

        service.registerError = nil
        service.status = .enabled
        model.refresh()

        XCTAssertNil(model.lastError)
        XCTAssertTrue(model.isOn)
    }

    func testRefreshKeepsAFailureUntilTheLoginItemChanges() {
        let service = FakeLaunchAtLoginService(status: .disabled)
        service.registerError = TestError()
        let model = LaunchAtLogin(service: service)

        model.setEnabled(true)
        XCTAssertNotNil(model.lastError)

        model.refresh()

        XCTAssertNotNil(model.lastError)
        XCTAssertFalse(model.isOn)
    }

    func testNotFoundIsTreatedAsNotRegisteredSoThePersonCanTry() {
        XCTAssertEqual(SystemLaunchAtLoginService.mapped(.notFound), .disabled)
        XCTAssertEqual(SystemLaunchAtLoginService.mapped(.notRegistered), .disabled)
        XCTAssertEqual(SystemLaunchAtLoginService.mapped(.enabled), .enabled)
        XCTAssertEqual(
            SystemLaunchAtLoginService.mapped(.requiresApproval),
            .requiresApproval
        )
    }
}
