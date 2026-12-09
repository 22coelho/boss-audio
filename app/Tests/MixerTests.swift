import AppKit
import XCTest

final class FakeAudioBackend: AudioBackend {
    var onPermissionProbeOutcome: ((PermissionProbeOutcome) -> Void)?

    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var isRunning = false

    func startPermissionProbe() {
        startCount += 1
        isRunning = true
    }

    func stopPermissionProbe() {
        stopCount += 1
        isRunning = false
    }

    func emit(_ outcome: PermissionProbeOutcome) {
        onPermissionProbeOutcome?(outcome)
    }
}

final class MixerTests: XCTestCase {
    // The first screen must not create a tap. The system prompt only appears
    // when the person presses the explicit button.
    func testStartsWithoutProbing() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        XCTAssertEqual(mixer.permission, .needsPermission)
        XCTAssertEqual(backend.startCount, 0)
    }

    // Pressing the button starts a probe and waits for real audio.
    func testVerificationStartsProbeAndWaits() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        mixer.verifyPermission()

        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertEqual(backend.startCount, 1)
        XCTAssertTrue(backend.isRunning)
    }

    // A started tap is not proof: no audio means no confirmation.
    func testProbeStartAloneDoesNotConfirm() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        mixer.verifyPermission()

        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertEqual(backend.startCount, 1)
    }

    // Only observed audio confirms. Later stale outcomes cannot undo it.
    func testObservedAudioConfirmsAndStopsProbe() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        mixer.verifyPermission()
        backend.emit(.audioObserved)

        XCTAssertEqual(mixer.permission, .confirmed)
        XCTAssertFalse(backend.isRunning)
        XCTAssertEqual(backend.stopCount, 1)

        backend.emit(.noAudio)
        XCTAssertEqual(mixer.permission, .confirmed)
    }

    // Denial and silent success both surface as an unverified state.
    func testNoAudioShowsRecoveryAndStopsProbe() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        mixer.verifyPermission()
        backend.emit(.noAudio)

        XCTAssertEqual(mixer.permission, .notVerified)
        XCTAssertFalse(backend.isRunning)

        backend.emit(.audioObserved)
        XCTAssertEqual(mixer.permission, .notVerified)
    }

    func testProbeFailureShowsRecoveryAndStopsProbe() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        mixer.verifyPermission()
        backend.emit(.failed)

        XCTAssertEqual(mixer.permission, .notVerified)
        XCTAssertFalse(backend.isRunning)
    }

    func testMissingOutputDeviceIsExplainedSeparately() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        mixer.verifyPermission()
        backend.emit(.noOutputDevice)

        XCTAssertEqual(mixer.permission, .noOutputDevice)
        XCTAssertFalse(backend.isRunning)
    }

    // The person can stop waiting and get recovery instructions immediately.
    func testStopVerificationShowsRecovery() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        mixer.verifyPermission()
        mixer.stopVerification()

        XCTAssertEqual(mixer.permission, .notVerified)
        XCTAssertFalse(backend.isRunning)

        backend.emit(.audioObserved)
        XCTAssertEqual(mixer.permission, .notVerified)
    }

    // Recovery paths start a fresh probe rather than retrying in a loop.
    func testRetryAndCheckAgainStartFreshProbes() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        mixer.verifyPermission()
        backend.emit(.noAudio)
        mixer.verifyPermission()

        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertEqual(backend.startCount, 2)

        backend.emit(.audioObserved)
        XCTAssertEqual(mixer.permission, .confirmed)

        mixer.verifyPermission()
        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertEqual(backend.startCount, 3)
    }

    // Pressing the button twice while checking does not create a second tap.
    func testSecondPressWhileCheckingIsIgnored() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        mixer.verifyPermission()
        mixer.verifyPermission()

        XCTAssertEqual(backend.startCount, 1)
    }

    // Quitting tears down a live probe.
    func testShutdownStopsLiveProbe() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        mixer.verifyPermission()
        mixer.shutdown()

        XCTAssertFalse(backend.isRunning)
    }

    // The app bundle is menu-bar-only and carries the TCC usage description.
    func testBundleIsMenuBarOnlyWithAudioUsageDescription() throws {
        let url = repoRoot.appendingPathComponent("app/Info.plist")
        let data = try Data(contentsOf: url)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )

        XCTAssertEqual(plist["LSUIElement"] as? Bool, true)
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.coelho22.boss-audio")
        XCTAssertFalse((plist["NSAudioCaptureUsageDescription"] as? String)?.isEmpty ?? true)
        XCTAssertEqual(plist["LSMinimumSystemVersion"] as? String, "26.0")
    }

    // The recovery link is handled by System Settings, not just a dead string.
    func testSettingsLinkIsHandledBySystemSettings() {
        let appURL = NSWorkspace.shared.urlForApplication(toOpen: SystemSettings.audioRecordingURL)

        XCTAssertEqual(appURL?.lastPathComponent, "System Settings.app")
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
