import AppKit
import CoreAudio
import XCTest

final class FakeChannelHandle: ChannelHandle {
    private(set) var gains: [Float] = []
    private(set) var isClosed = false
    private(set) var closeCount = 0

    /// What the next meter poll reads. `takeMeterPeak()` clears it, mirroring
    /// the real peak meter's read-and-reset behaviour.
    var meterPeak: Float = 0

    func setGain(_ gain: Float) {
        gains.append(gain)
    }

    func takeMeterPeak() -> Float {
        defer { meterPeak = 0 }
        return meterPeak
    }

    func close() {
        isClosed = true
        closeCount += 1
    }
}

final class FakeAudioBackend: AudioBackend {
    var onPermissionProbeOutcome: ((PermissionProbeOutcome) -> Void)?
    var onAudibleAppsChanged: (([AudibleApp]) -> Void)?
    var onAudioEnvironmentChanged: ((AudioEnvironmentChange) -> Void)?

    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var isRunning = false

    private(set) var discoveryStartCount = 0
    private(set) var discoveryStopCount = 0

    var channelOpeningSucceeds = true
    private(set) var openedApps: [AudibleApp] = []
    private(set) var openedGains: [Float] = []
    private(set) var channels: [FakeChannelHandle] = []
    private(set) var handlesByPID: [pid_t: FakeChannelHandle] = [:]

    func startPermissionProbe() {
        startCount += 1
        isRunning = true
    }

    func stopPermissionProbe() {
        stopCount += 1
        isRunning = false
    }

    func startDiscovery() {
        discoveryStartCount += 1
    }

    func stopDiscovery() {
        discoveryStopCount += 1
    }

    func openChannel(for app: AudibleApp, gain: Float) -> ChannelHandle? {
        openedApps.append(app)
        openedGains.append(gain)
        guard channelOpeningSucceeds else { return nil }
        let handle = FakeChannelHandle()
        channels.append(handle)
        handlesByPID[app.id] = handle
        return handle
    }

    func emit(_ outcome: PermissionProbeOutcome) {
        onPermissionProbeOutcome?(outcome)
    }

    func emit(apps: [AudibleApp]) {
        onAudibleAppsChanged?(apps)
    }

    func emit(environment change: AudioEnvironmentChange) {
        onAudioEnvironmentChanged?(change)
    }
}

/// Test double for the persisted Mixer state. Production uses
/// `UserDefaultsMixerStateStore`; sharing one instance simulates a relaunch.
final class InMemoryMixerStateStore: MixerStateStore {
    var isPaused: Bool
    private(set) var settingsByBundleID: [String: AppSettings] = [:]

    init(isPaused: Bool = false) {
        self.isPaused = isPaused
    }

    func settings(forBundleID bundleID: String) -> AppSettings? {
        settingsByBundleID[bundleID]
    }

    func setSettings(_ settings: AppSettings, forBundleID bundleID: String) {
        settingsByBundleID[bundleID] = settings
    }
}

final class MixerTests: XCTestCase {
    // The first screen must not create a tap. The system prompt only appears
    // when the person presses the explicit button.
    func testStartsWithoutProbing() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)

        XCTAssertEqual(mixer.permission, .needsPermission)
        XCTAssertFalse(mixer.isPaused)
        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertEqual(backend.startCount, 0)
        XCTAssertEqual(backend.discoveryStartCount, 0)
    }

    // Pressing the button starts a probe and waits for real audio.
    func testVerificationStartsProbeAndWaits() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)

        mixer.verifyPermission()

        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertEqual(backend.startCount, 1)
        XCTAssertTrue(backend.isRunning)
    }

    // A started tap is not proof: no audio means no confirmation.
    func testProbeStartAloneDoesNotConfirm() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)

        mixer.verifyPermission()

        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertEqual(backend.startCount, 1)
        XCTAssertEqual(backend.discoveryStartCount, 0)
    }

    // Only observed audio confirms. Later stale outcomes cannot undo it.
    func testObservedAudioConfirmsAndStopsProbe() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)

        mixer.verifyPermission()
        backend.emit(.audioObserved)

        XCTAssertEqual(mixer.permission, .confirmed)
        XCTAssertFalse(backend.isRunning)
        XCTAssertEqual(backend.stopCount, 1)
        XCTAssertEqual(backend.discoveryStartCount, 1)

        backend.emit(.noAudio)
        XCTAssertEqual(mixer.permission, .confirmed)
    }

    // Denial and silent success both surface as an unverified state.
    func testNoAudioShowsRecoveryAndStopsProbe() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)

        mixer.verifyPermission()
        backend.emit(.noAudio)

        XCTAssertEqual(mixer.permission, .notVerified)
        XCTAssertFalse(backend.isRunning)
        XCTAssertEqual(backend.discoveryStartCount, 0)

        backend.emit(.audioObserved)
        XCTAssertEqual(mixer.permission, .notVerified)
    }

    func testProbeFailureShowsRecoveryAndStopsProbe() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)

        mixer.verifyPermission()
        backend.emit(.failed)

        XCTAssertEqual(mixer.permission, .notVerified)
        XCTAssertFalse(backend.isRunning)
    }

    func testMissingOutputDeviceIsExplainedSeparately() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)

        mixer.verifyPermission()
        backend.emit(.noOutputDevice)

        XCTAssertEqual(mixer.permission, .noOutputDevice)
        XCTAssertFalse(backend.isRunning)
    }

    // The person can stop waiting and get recovery instructions immediately.
    func testStopVerificationShowsRecovery() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)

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
        let mixer = makeMixer(backend)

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
        let mixer = makeMixer(backend)

        mixer.verifyPermission()
        mixer.verifyPermission()

        XCTAssertEqual(backend.startCount, 1)
    }

    // Quitting tears down a live probe.
    func testShutdownStopsLiveProbe() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)

        mixer.verifyPermission()
        mixer.shutdown()

        XCTAssertFalse(backend.isRunning)
    }

    // Every Audible app gets its own Channel at 100%, not just the first one.
    func testEveryAudibleAppGetsItsOwnChannel() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music", processObjectIDs: [11])
        let video = makeApp(202, name: "Video", bundleID: "com.example.video", processObjectIDs: [22])

        backend.emit(apps: [music, video])

        XCTAssertEqual(backend.openedApps.map(\.id), [music.id, video.id])
        XCTAssertEqual(backend.openedGains, [1, 1])
        XCTAssertEqual(mixer.channelRows.map(\.id), [music.id, video.id])
        XCTAssertEqual(mixer.channelRows.map(\.name), ["Music", "Video"])
        XCTAssertEqual(backend.channels.count, 2)
        XCTAssertTrue(backend.channels.allSatisfy { !$0.isClosed })
    }

    // The row carries the app's identity, icon and current Volume.
    func testChannelRowShowsAppIdentity() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let app = makeApp(101, name: "Music", bundleID: "com.example.music")

        backend.emit(apps: [app])

        XCTAssertEqual(mixer.channelRows.first?.id, app.id)
        XCTAssertEqual(mixer.channelRows.first?.name, "Music")
        XCTAssertEqual(mixer.channelRows.first?.bundleID, "com.example.music")
        XCTAssertEqual(mixer.channelRows.first?.volume, 1)
    }

    // Dragging one slider reaches only that app's channel.
    func testVolumeChangeReachesOnlyItsChannel() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music, video])

        mixer.setVolume(0.35, for: music.id)

        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.volume, 0.35)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == video.id })?.volume, 1)
        XCTAssertEqual(backend.handlesByPID[music.id]?.gains, [0.35])
        XCTAssertEqual(backend.handlesByPID[video.id]?.gains, [])
    }

    // Values from the slider are clamped to the 0...1 contract.
    func testVolumeIsClamped() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let app = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [app])

        mixer.setVolume(1.5, for: app.id)
        XCTAssertEqual(mixer.channelRows.first?.volume, 1)

        mixer.setVolume(-0.5, for: app.id)
        XCTAssertEqual(mixer.channelRows.first?.volume, 0)
        XCTAssertEqual(backend.handlesByPID[app.id]?.gains, [1, 0])
    }

    // Adding a second app does not rebuild or interrupt the first channel.
    func testAddingAnAppLeavesExistingChannelsAlone() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")

        backend.emit(apps: [music])
        guard let musicHandle = backend.handlesByPID[music.id] else {
            return XCTFail("expected a channel for Music")
        }
        mixer.setVolume(0.4, for: music.id)

        backend.emit(apps: [music, video])

        XCTAssertTrue(backend.handlesByPID[music.id] === musicHandle)
        XCTAssertFalse(musicHandle.isClosed)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.volume, 0.4)
        XCTAssertEqual(backend.openedApps.map(\.id), [music.id, video.id])
        XCTAssertEqual(backend.channels.count, 2)
    }

    // A repeated report of the same Audible set does not rebuild any channel.
    func testRepeatedReportKeepsTheSameChannels() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")

        backend.emit(apps: [music, video])
        let musicHandle = backend.handlesByPID[music.id]
        mixer.setVolume(0.4, for: music.id)
        backend.emit(apps: [music, video])

        XCTAssertEqual(backend.channels.count, 2)
        XCTAssertTrue(backend.handlesByPID[music.id] === musicHandle)
        XCTAssertEqual(backend.handlesByPID[music.id]?.isClosed, false)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.volume, 0.4)
    }

    // Removing one app closes only its channel and keeps the others playing.
    func testRemovingAnAppLeavesOtherChannelsRunning() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")

        backend.emit(apps: [music, video])
        guard let musicHandle = backend.handlesByPID[music.id],
              let videoHandle = backend.handlesByPID[video.id]
        else {
            return XCTFail("expected a channel for each Audible app")
        }
        mixer.setVolume(0.3, for: music.id)

        backend.emit(apps: [music])

        XCTAssertFalse(musicHandle.isClosed)
        XCTAssertTrue(videoHandle.isClosed)
        XCTAssertEqual(mixer.channelRows.map(\.id), [music.id])
        XCTAssertEqual(mixer.channelRows.first?.volume, 0.3)
    }

    // A row disappears and its channel tears down when that app stops playing.
    func testRowDisappearsWhenItsAppStops() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let app = makeApp(101, name: "Music", bundleID: "com.example.music")

        backend.emit(apps: [app])
        guard let handle = backend.handlesByPID[app.id] else {
            return XCTFail("expected a channel for the Audible app")
        }

        backend.emit(apps: [])

        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertTrue(handle.isClosed)
    }

    // Helper churn changes which Audio Processes a tap must cover. That one
    // channel is rebuilt at the same Volume; the other channel is untouched.
    func testChangedProcessSetRebuildsOnlyThatChannelAtTheSameVolume() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let chrome = makeApp(
            101,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [10, 11]
        )
        let music = makeApp(202, name: "Music", bundleID: "com.example.music", processObjectIDs: [22])

        backend.emit(apps: [chrome, music])
        guard let oldChrome = backend.handlesByPID[chrome.id],
              let musicHandle = backend.handlesByPID[music.id]
        else {
            return XCTFail("expected a channel for each Audible app")
        }
        mixer.setVolume(0.45, for: chrome.id)

        let newChrome = makeApp(
            101,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [10, 12]
        )
        backend.emit(apps: [newChrome, music])

        XCTAssertTrue(oldChrome.isClosed)
        XCTAssertFalse(musicHandle.isClosed)
        XCTAssertEqual(backend.openedApps.last?.processObjectIDs, [10, 12])
        XCTAssertEqual(backend.openedGains.last, 0.45)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == chrome.id })?.volume, 0.45)
        XCTAssertEqual(backend.handlesByPID[music.id] === musicHandle, true)
    }

    // Discovery cannot put an app under control before permission is confirmed.
    func testChannelIsNotOpenedBeforePermissionConfirmed() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)

        backend.emit(apps: [makeApp(101, name: "Music", bundleID: "com.example.music")])

        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertTrue(backend.openedApps.isEmpty)
    }

    // Check Again releases every muting tap before the probe runs again.
    func testCheckAgainTearsDownEveryChannelBeforeProbing() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music, video])

        mixer.verifyPermission()

        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertTrue(backend.channels.allSatisfy(\.isClosed))
        XCTAssertEqual(backend.discoveryStopCount, 1)
        XCTAssertEqual(backend.startCount, 2)
    }

    // A failed channel creation leaves no row behind, and no partial row.
    func testChannelOpenFailureLeavesNoRow() {
        let backend = FakeAudioBackend()
        backend.channelOpeningSucceeds = false
        let mixer = confirmedMixer(backend)

        backend.emit(apps: [makeApp(101, name: "Music", bundleID: "com.example.music")])

        XCTAssertTrue(mixer.channelRows.isEmpty)
    }

    // Quitting restores direct audio and stops watching the app list.
    func testShutdownTearsDownEveryChannelAndDiscovery() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music, video])

        mixer.shutdown()

        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertTrue(backend.channels.allSatisfy(\.isClosed))
        XCTAssertEqual(backend.discoveryStopCount, 1)
    }

    // Muting one app silences only it, and unmuting restores its saved Volume.
    func testMuteSilencesOneChannelAndUnmuteRestoresItsVolume() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music, video])
        mixer.setVolume(0.4, for: music.id)

        mixer.setMuted(true, for: music.id)

        XCTAssertEqual(backend.handlesByPID[music.id]?.gains.last, 0)
        XCTAssertEqual(backend.handlesByPID[video.id]?.gains, [])
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.isMuted, true)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.volume, 0.4)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == video.id })?.isMuted, false)

        mixer.setMuted(false, for: music.id)

        XCTAssertEqual(backend.handlesByPID[music.id]?.gains.last, 0.4)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.isMuted, false)
    }

    // Moving the slider while muted is not lost: unmute returns to the new Volume.
    func testMutedChannelKeepsVolumeChangesForUnmute() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let app = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [app])
        mixer.setVolume(0.4, for: app.id)
        mixer.setMuted(true, for: app.id)

        mixer.setVolume(0.7, for: app.id)

        XCTAssertEqual(backend.handlesByPID[app.id]?.gains.last, 0)
        XCTAssertEqual(mixer.channelRows.first?.volume, 0.7)

        mixer.setMuted(false, for: app.id)
        XCTAssertEqual(backend.handlesByPID[app.id]?.gains.last, 0.7)
    }

    // Helper churn rebuilds the Channel; its mute setting must survive that.
    func testRebuiltChannelKeepsItsMute() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let before = makeApp(
            101,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [10, 11]
        )
        backend.emit(apps: [before])
        mixer.setMuted(true, for: before.id)

        let after = makeApp(
            101,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [10, 12]
        )
        backend.emit(apps: [after])

        XCTAssertEqual(mixer.channelRows.first?.isMuted, true)
        XCTAssertEqual(backend.openedGains.last, 0)
    }

    // Master is a separate control: it scales every Channel but never rewrites
    // the person's per-app Volume.
    func testMasterVolumeScalesEveryChannelAndKeepsTheirVolumes() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music, video])
        mixer.setVolume(0.4, for: music.id)
        mixer.setVolume(0.8, for: video.id)

        mixer.setMasterVolume(0.5)

        XCTAssertEqual(mixer.masterVolume, 0.5)
        XCTAssertEqual(backend.handlesByPID[music.id]?.gains.last, 0.2)
        XCTAssertEqual(backend.handlesByPID[video.id]?.gains.last, 0.4)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.volume, 0.4)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == video.id })?.volume, 0.8)
    }

    // Master mute silences every Channel and unmute restores their Volumes.
    func testMasterMuteSilencesEveryChannelAndUnmuteRestoresThem() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music, video])
        mixer.setVolume(0.4, for: music.id)
        mixer.setVolume(0.8, for: video.id)

        mixer.setMasterMuted(true)

        XCTAssertEqual(mixer.masterMuted, true)
        XCTAssertEqual(backend.handlesByPID[music.id]?.gains.last, 0)
        XCTAssertEqual(backend.handlesByPID[video.id]?.gains.last, 0)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.isMuted, false)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == video.id })?.isMuted, false)

        mixer.setMasterMuted(false)

        XCTAssertEqual(backend.handlesByPID[music.id]?.gains.last, 0.4)
        XCTAssertEqual(backend.handlesByPID[video.id]?.gains.last, 0.8)
    }

    // Channel mute and Master mute are independent; clearing one does not clear
    // the other.
    func testChannelMuteAndMasterMuteCombine() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music, video])
        mixer.setMuted(true, for: music.id)
        mixer.setMasterMuted(true)

        mixer.setMasterMuted(false)

        XCTAssertEqual(backend.handlesByPID[music.id]?.gains.last, 0)
        XCTAssertEqual(backend.handlesByPID[video.id]?.gains.last, 1)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.isMuted, true)
    }

    // A Channel that appears while Master is turned down starts at the product,
    // not at full volume.
    func testNewChannelOpensAtCurrentMasterGain() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let app = makeApp(101, name: "Music", bundleID: "com.example.music")
        mixer.setMasterVolume(0.25)

        backend.emit(apps: [app])

        XCTAssertEqual(backend.openedGains.last, 0.25)
        XCTAssertEqual(mixer.channelRows.first?.volume, 1)
    }

    func testNewChannelOpensSilentWhenMasterIsMuted() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let app = makeApp(101, name: "Music", bundleID: "com.example.music")
        mixer.setMasterMuted(true)

        backend.emit(apps: [app])

        XCTAssertEqual(backend.openedGains.last, 0)
    }

    // Helper churn rebuilds the Channel at the same Master gain.
    func testRebuiltChannelKeepsTheMasterGain() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let before = makeApp(
            101,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [10, 11]
        )
        backend.emit(apps: [before])
        mixer.setMasterVolume(0.5)

        let after = makeApp(
            101,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [10, 12]
        )
        backend.emit(apps: [after])

        XCTAssertEqual(backend.openedGains.last, 0.5)
    }

    // Master follows the same 0...1 contract as a Channel Volume.
    func testMasterVolumeIsClamped() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)

        mixer.setMasterVolume(1.5)
        XCTAssertEqual(mixer.masterVolume, 1)

        mixer.setMasterVolume(-0.5)
        XCTAssertEqual(mixer.masterVolume, 0)
    }

    // Full Master and full Channel is unity: the app plays at its original level.
    func testFullMasterAndFullChannelIsUnityGain() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let app = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [app])

        mixer.setVolume(1, for: app.id)
        mixer.setMasterVolume(1)

        XCTAssertEqual(backend.handlesByPID[app.id]?.gains.last, 1)
    }

    // Each row's meter reflects that Channel's own output, not a shared level.
    func testMeterShowsEachChannelsOwnOutput() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music, video])
        backend.handlesByPID[music.id]?.meterPeak = 0.8
        backend.handlesByPID[video.id]?.meterPeak = 0.2

        mixer.updateMeters()

        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.meterLevel, 0.8)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == video.id })?.meterLevel, 0.2)
    }

    // A meter reads the peak since the last poll, so silence falls back to zero
    // instead of holding the last value forever.
    func testMeterDropsToZeroAfterThePeakIsConsumed() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let app = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [app])
        backend.handlesByPID[app.id]?.meterPeak = 0.5

        mixer.updateMeters()
        mixer.updateMeters()

        XCTAssertEqual(mixer.channelRows.first?.meterLevel, 0)
    }

    // Adding an unrelated app must not blank meters that were already live.
    func testMeterSurvivesAnotherAppJoining() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music])
        backend.handlesByPID[music.id]?.meterPeak = 0.6
        mixer.updateMeters()
        XCTAssertEqual(mixer.channelRows.first?.meterLevel, 0.6)

        backend.emit(apps: [music, video])

        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.meterLevel, 0.6)
    }

    // A Channel rebuilt after helper churn keeps its meter until the next poll.
    func testMeterSurvivesAChannelRebuild() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let before = makeApp(
            101,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [10, 11]
        )
        backend.emit(apps: [before])
        backend.handlesByPID[before.id]?.meterPeak = 0.4
        mixer.updateMeters()
        XCTAssertEqual(mixer.channelRows.first?.meterLevel, 0.4)

        let after = makeApp(
            101,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [10, 12]
        )
        backend.emit(apps: [after])

        XCTAssertEqual(mixer.channelRows.first?.meterLevel, 0.4)
    }

    // Master must never move macOS System Volume. The app has no business
    // setting any Core Audio object property, so the guard is that none exists
    // in the shipping sources.
    func testAppNeverSetsCoreAudioProperties() throws {
        let sources = repoRoot.appendingPathComponent("app/Sources")
        let files = try FileManager.default.contentsOfDirectory(
            at: sources,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }

        XCTAssertFalse(files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                text.contains("AudioObjectSetPropertyData"),
                "\(file.lastPathComponent) must not change system audio properties"
            )
        }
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

    // Volume and mute are remembered by bundle ID, so both survive a relaunch
    // of Boss Audio itself.
    func testVolumeAndMuteSurviveRelaunch() {
        let store = InMemoryMixerStateStore()
        let firstBackend = FakeAudioBackend()
        let first = confirmedMixer(firstBackend, stateStore: store)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        firstBackend.emit(apps: [music])
        first.setVolume(0.35, for: music.id)
        first.setMuted(true, for: music.id)

        let backend = FakeAudioBackend()
        let relaunched = confirmedMixer(backend, stateStore: store)
        backend.emit(apps: [makeApp(404, name: "Music", bundleID: "com.example.music")])

        XCTAssertEqual(backend.openedGains, [0])
        XCTAssertEqual(relaunched.channelRows.first?.bundleID, "com.example.music")
        XCTAssertEqual(relaunched.channelRows.first?.volume, 0.35)
        XCTAssertEqual(relaunched.channelRows.first?.isMuted, true)
    }

    // An App that quits and returns has a new PID but the same bundle ID, so it
    // comes back at the Volume and mute the person left it at.
    func testVolumeAndMuteSurviveAnAppQuittingAndReturning() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [music])
        mixer.setVolume(0.3, for: music.id)
        mixer.setMuted(true, for: music.id)

        backend.emit(apps: [])
        backend.emit(apps: [makeApp(404, name: "Music", bundleID: "com.example.music")])

        XCTAssertEqual(backend.openedGains, [1, 0])
        XCTAssertEqual(mixer.channelRows.first?.volume, 0.3)
        XCTAssertEqual(mixer.channelRows.first?.isMuted, true)
    }

    // A paused launch keeps no Tap until Resume, but the persisted Volume and
    // mute bring each Channel back at what the person had set.
    func testPausedRelaunchResumesAtPersistedVolumeAndMute() {
        let store = InMemoryMixerStateStore()
        let firstBackend = FakeAudioBackend()
        let first = confirmedMixer(firstBackend, stateStore: store)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        firstBackend.emit(apps: [music])
        first.setVolume(0.25, for: music.id)
        first.setMuted(true, for: music.id)
        first.pause()
        XCTAssertTrue(store.isPaused)

        let backend = FakeAudioBackend()
        let relaunched = makeMixer(backend, stateStore: store)
        XCTAssertTrue(relaunched.isPaused)

        relaunched.resume()
        backend.emit(.audioObserved)
        backend.emit(apps: [makeApp(404, name: "Music", bundleID: "com.example.music")])

        XCTAssertEqual(backend.openedGains, [0])
        XCTAssertEqual(relaunched.channelRows.first?.volume, 0.25)
        XCTAssertEqual(relaunched.channelRows.first?.isMuted, true)
    }

    // Settings are keyed by bundle ID, so one App's level never leaks onto
    // another App's Channel.
    func testSettingsDoNotLeakBetweenApps() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music])
        mixer.setVolume(0.2, for: music.id)
        mixer.setMuted(true, for: music.id)

        backend.emit(apps: [music, video])

        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.volume, 0.2)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.isMuted, true)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == video.id })?.volume, 1)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == video.id })?.isMuted, false)
        XCTAssertEqual(backend.handlesByPID[music.id]?.gains, [0.2, 0])
        XCTAssertEqual(backend.handlesByPID[video.id]?.gains, [])
    }

    // A recycled PID must not let the previous App's in-memory Settings carry
    // over to a different App; identity is the bundle ID, not the process ID.
    func testRecycledPIDDoesNotLeakSettingsToAnotherApp() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [music])
        mixer.setVolume(0.2, for: music.id)
        mixer.setMuted(true, for: music.id)

        let video = makeApp(101, name: "Video", bundleID: "com.example.video", processObjectIDs: [77])
        backend.emit(apps: [video])

        XCTAssertEqual(mixer.channelRows.first?.bundleID, "com.example.video")
        XCTAssertEqual(mixer.channelRows.first?.volume, 1)
        XCTAssertEqual(mixer.channelRows.first?.isMuted, false)
        XCTAssertEqual(backend.openedGains, [1, 1])
    }

    // Pause hands every App back to direct playback at once: every Channel is
    // closed and discovery stops watching for new ones.
    func testPauseClosesEveryChannelAndStopsDiscovery() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music, video])

        mixer.pause()

        XCTAssertTrue(mixer.isPaused)
        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertTrue(backend.channels.allSatisfy(\.isClosed))
        XCTAssertEqual(backend.discoveryStopCount, 1)

        // A late discovery report cannot bring a Tap back while paused.
        backend.emit(apps: [music])
        XCTAssertEqual(backend.openedApps.count, 2)
        XCTAssertTrue(mixer.channelRows.isEmpty)
    }

    // Pause is not destructive: Resume rebuilds every Channel at its saved
    // Volume, mute and Master gain.
    func testResumeRebuildsChannelsAtSavedVolumeAndMute() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music, video])
        mixer.setVolume(0.4, for: music.id)
        mixer.setMuted(true, for: music.id)
        mixer.setVolume(0.8, for: video.id)
        mixer.setMasterVolume(0.5)

        mixer.pause()
        mixer.resume()

        XCTAssertFalse(mixer.isPaused)
        XCTAssertEqual(backend.discoveryStartCount, 2)
        XCTAssertTrue(mixer.channelRows.isEmpty)

        backend.emit(apps: [music, video])

        XCTAssertEqual(Array(backend.openedGains.suffix(2)), [0, 0.4])
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.volume, 0.4)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.isMuted, true)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == video.id })?.volume, 0.8)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == video.id })?.isMuted, false)
    }

    // Resume still rebuilds from the saved Volume and mute. An App that stopped
    // while paused gets the same treatment as any returning App.
    func testResumeRebuildsAppsThatStoppedWhilePausedAtPersistedVolumeAndMute() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let app = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [app])
        mixer.setVolume(0.3, for: app.id)

        mixer.pause()
        mixer.resume()
        backend.emit(apps: [])
        backend.emit(apps: [app])

        XCTAssertEqual(backend.openedGains.last, 0.3)
        XCTAssertEqual(mixer.channelRows.first?.volume, 0.3)
        XCTAssertEqual(mixer.channelRows.first?.isMuted, false)
    }

    // An App that first appears after Resume has no App Settings.
    func testAppAppearingAfterResumeStartsAtFullVolume() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music])
        mixer.setVolume(0.4, for: music.id)
        mixer.pause()
        mixer.resume()

        backend.emit(apps: [music, video])

        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == music.id })?.volume, 0.4)
        XCTAssertEqual(mixer.channelRows.first(where: { $0.id == video.id })?.volume, 1)
        XCTAssertEqual(backend.handlesByPID[video.id]?.gains, [])
    }

    // Pause only makes sense once the mix is live. Before confirmation it must
    // not claim to be paused or tear down the probe.
    func testPauseBeforeConfirmationIsIgnored() {
        let backend = FakeAudioBackend()
        let store = InMemoryMixerStateStore()
        let mixer = makeMixer(backend, stateStore: store)

        mixer.pause()

        XCTAssertFalse(mixer.isPaused)
        XCTAssertFalse(store.isPaused)
        XCTAssertEqual(backend.startCount, 0)
        XCTAssertEqual(backend.stopCount, 0)
        XCTAssertEqual(backend.discoveryStopCount, 0)
    }

    // Paused forbids even the non-muting probe, so a paused launch (including
    // one started with --verify) creates no Tap at all.
    func testVerifyPermissionIsIgnoredWhilePaused() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend, stateStore: InMemoryMixerStateStore(isPaused: true))

        mixer.verifyPermission()

        XCTAssertTrue(mixer.isPaused)
        XCTAssertEqual(mixer.permission, .needsPermission)
        XCTAssertEqual(backend.startCount, 0)
    }

    // The Pause choice is persisted, so the next launch starts paused and does
    // nothing until Resume: no probe, no discovery, no tap.
    func testLaunchStartsPausedWhenLastSessionWasPaused() {
        let store = InMemoryMixerStateStore()
        let firstBackend = FakeAudioBackend()
        let first = confirmedMixer(firstBackend, stateStore: store)
        firstBackend.emit(apps: [makeApp(101, name: "Music", bundleID: "com.example.music")])
        first.pause()
        XCTAssertTrue(store.isPaused)

        let backend = FakeAudioBackend()
        let relaunched = makeMixer(backend, stateStore: store)

        XCTAssertTrue(relaunched.isPaused)
        XCTAssertTrue(relaunched.channelRows.isEmpty)
        XCTAssertEqual(backend.startCount, 0)
        XCTAssertEqual(backend.discoveryStartCount, 0)
    }

    // Resume after a paused launch runs the Permission Probe first: a fresh
    // launch never treats an old grant as current proof.
    func testResumeAfterPausedLaunchRunsTheProbe() {
        let backend = FakeAudioBackend()
        let store = InMemoryMixerStateStore(isPaused: true)
        let mixer = makeMixer(backend, stateStore: store)

        mixer.resume()

        XCTAssertFalse(mixer.isPaused)
        XCTAssertFalse(store.isPaused)
        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertEqual(backend.startCount, 1)
        XCTAssertEqual(backend.discoveryStartCount, 0)

        backend.emit(.audioObserved)
        XCTAssertEqual(mixer.permission, .confirmed)
        XCTAssertEqual(backend.discoveryStartCount, 1)
    }

    // Quitting restores direct playback even when termination did not come from
    // the panel's Quit button.
    func testTerminationClosesEveryChannel() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        backend.emit(apps: [makeApp(101, name: "Music", bundleID: "com.example.music")])

        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)

        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertTrue(backend.channels.allSatisfy(\.isClosed))
        XCTAssertEqual(backend.discoveryStopCount, 1)
    }

    // The panel's Quit button shuts down and then terminates, which fires the
    // willTerminate observer into shutdown again. A Channel is closed once.
    func testShutdownIsIdempotentSoQuitCanRunTwice() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        backend.emit(apps: [makeApp(101, name: "Music", bundleID: "com.example.music")])
        guard let handle = backend.channels.first else {
            return XCTFail("expected a channel for the Audible app")
        }

        mixer.shutdown()
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)

        XCTAssertEqual(handle.closeCount, 1)
        XCTAssertTrue(mixer.channelRows.isEmpty)
    }

    // The production store round-trips the Pause Control through UserDefaults,
    // which is how the next launch learns the last state.
    func testUserDefaultsStateStorePersistsThePausedFlag() throws {
        let defaults = try makeUserDefaults()

        let store = UserDefaultsMixerStateStore(defaults: defaults)
        XCTAssertFalse(store.isPaused)

        store.isPaused = true

        XCTAssertTrue(UserDefaultsMixerStateStore(defaults: defaults).isPaused)
    }

    // The production store round-trips per-app Volume and mute, keyed by
    // bundle ID. Writing one App must not disturb another.
    func testUserDefaultsStateStorePersistsAppSettings() throws {
        let defaults = try makeUserDefaults()

        let store = UserDefaultsMixerStateStore(defaults: defaults)
        XCTAssertNil(store.settings(forBundleID: "com.example.music"))

        store.setSettings(AppSettings(volume: 0.4, muted: true), forBundleID: "com.example.music")
        store.setSettings(AppSettings(volume: 0.8, muted: false), forBundleID: "com.example.video")

        let relaunched = UserDefaultsMixerStateStore(defaults: defaults)
        XCTAssertEqual(
            relaunched.settings(forBundleID: "com.example.music"),
            AppSettings(volume: 0.4, muted: true)
        )
        XCTAssertEqual(
            relaunched.settings(forBundleID: "com.example.video"),
            AppSettings(volume: 0.8, muted: false)
        )
        XCTAssertNil(relaunched.settings(forBundleID: "com.example.unknown"))
    }

    // Corrupt entries are ignored one at a time: a bad App entry reads as
    // absent and every other stored entry still applies.
    func testUserDefaultsStateStoreIgnoresCorruptEntries() throws {
        let defaults = try makeUserDefaults()

        defaults.set(
            [
                "com.example.music": ["volume": "loud", "muted": true],
                "com.example.video": ["volume": 0.5, "muted": true],
                "com.example.partial": ["volume": 0.5],
                "com.example.broken": "not a dictionary",
                "com.example.boolvolume": ["volume": true, "muted": true],
                "com.example.numericmute": ["volume": 0.5, "muted": 1.5],
                "com.example.nan": ["volume": Float.nan, "muted": false]
            ],
            forKey: UserDefaultsMixerStateStore.appsKey
        )

        let store = UserDefaultsMixerStateStore(defaults: defaults)

        XCTAssertNil(store.settings(forBundleID: "com.example.music"))
        XCTAssertEqual(
            store.settings(forBundleID: "com.example.video"),
            AppSettings(volume: 0.5, muted: true)
        )
        XCTAssertNil(store.settings(forBundleID: "com.example.partial"))
        XCTAssertNil(store.settings(forBundleID: "com.example.broken"))
        XCTAssertNil(store.settings(forBundleID: "com.example.boolvolume"))
        XCTAssertNil(store.settings(forBundleID: "com.example.numericmute"))
        XCTAssertNil(store.settings(forBundleID: "com.example.nan"))
    }

    // A stored Volume is clamped to the 0...1 contract, like the slider.
    func testUserDefaultsStateStoreClampsStoredVolumes() throws {
        let defaults = try makeUserDefaults()

        defaults.set(
            [
                "com.example.loud": ["volume": 2.5, "muted": false],
                "com.example.negative": ["volume": -1.0, "muted": false]
            ],
            forKey: UserDefaultsMixerStateStore.appsKey
        )

        let store = UserDefaultsMixerStateStore(defaults: defaults)

        XCTAssertEqual(store.settings(forBundleID: "com.example.loud")?.volume, 1)
        XCTAssertEqual(store.settings(forBundleID: "com.example.negative")?.volume, 0)
    }

    // MARK: Device changes and recovery

    // The default output changed, so every Channel is bound to the old device.
    // They are released at once, handing every App back to direct playback
    // before the permission gate runs again on the new device.
    func testOutputDeviceChangeReleasesChannelsAndReGates() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [music])
        guard let oldHandle = backend.handlesByPID[music.id] else {
            return XCTFail("expected a channel for Music")
        }

        backend.emit(environment: .outputDeviceChanged)

        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertTrue(oldHandle.isClosed)
        XCTAssertEqual(backend.discoveryStopCount, 1)
        XCTAssertEqual(backend.startCount, 2)
        XCTAssertNil(mixer.recovery)
    }

    // Once the probe hears audio on the new output, each Channel is rebuilt at
    // the saved Volume and mute and the current Master, not reset to defaults.
    func testRecoveryRebuildsChannelsAtSavedLevels() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music", processObjectIDs: [11])
        backend.emit(apps: [music])
        mixer.setVolume(0.4, for: music.id)
        mixer.setMasterVolume(0.5)

        backend.emit(environment: .outputDeviceChanged)
        backend.emit(.audioObserved)

        XCTAssertEqual(mixer.permission, .confirmed)
        XCTAssertEqual(backend.discoveryStartCount, 2)
        XCTAssertNil(mixer.recovery)

        // The App keeps its bundle identity but gets a fresh process and Audio
        // Process objects after the switch.
        backend.emit(
            apps: [makeApp(404, name: "Music", bundleID: "com.example.music", processObjectIDs: [77])]
        )

        XCTAssertEqual(backend.openedGains.last, 0.2)
        XCTAssertEqual(mixer.channelRows.first?.volume, 0.4)
        XCTAssertEqual(mixer.channelRows.first?.isMuted, false)
    }

    // Sleep and wake invalidate the audio graph the same way a device switch
    // does, so control comes back without the person relaunching.
    func testWakeRegatesAndRebuildsAutomatically() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [music])
        mixer.setVolume(0.3, for: music.id)

        backend.emit(environment: .wokeFromSleep)

        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertTrue(mixer.channelRows.isEmpty)

        backend.emit(.audioObserved)
        backend.emit(apps: [music])

        XCTAssertEqual(mixer.permission, .confirmed)
        XCTAssertEqual(mixer.channelRows.first?.volume, 0.3)
        XCTAssertEqual(backend.openedGains.last, 0.3)
    }

    // A `coreaudiod` restart destroys every HAL object and our listeners, so
    // the same gate-and-rebuild path restores control automatically.
    func testSystemAudioRestartRegatesAndRebuildsAutomatically() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [music])
        mixer.setVolume(0.6, for: music.id)

        backend.emit(environment: .systemAudioRestarted)

        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertTrue(mixer.channelRows.isEmpty)

        backend.emit(.audioObserved)
        backend.emit(apps: [music])

        XCTAssertEqual(mixer.permission, .confirmed)
        XCTAssertEqual(mixer.channelRows.first?.volume, 0.6)
    }

    // The Pause Control means no probe and no tap, so environment changes must
    // not quietly restart the mixer behind the person's back.
    func testEnvironmentChangeWhilePausedDoesNothing() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        backend.emit(apps: [makeApp(101, name: "Music", bundleID: "com.example.music")])
        mixer.pause()
        let starts = backend.startCount

        backend.emit(environment: .outputDeviceChanged)

        XCTAssertTrue(mixer.isPaused)
        XCTAssertEqual(backend.startCount, starts)
        XCTAssertEqual(mixer.permission, .confirmed)
    }

    // Before Permission is confirmed there is nothing to recover, and a probe
    // must not appear without the person asking for one.
    func testEnvironmentChangeBeforePermissionDoesNothing() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)

        backend.emit(environment: .outputDeviceChanged)

        XCTAssertEqual(mixer.permission, .needsPermission)
        XCTAssertEqual(backend.startCount, 0)
        XCTAssertEqual(backend.discoveryStartCount, 0)
        XCTAssertFalse(mixer.isSuspended)
    }

    // The probe heard nothing after a rebind, which is what revoked access
    // looks like from a new tap. The Mixer pauses itself, explains why, and
    // leaves every App playing directly because no Channel survives.
    func testUnconfirmedAccessDuringRecoveryPausesWithReason() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [music])

        backend.emit(environment: .outputDeviceChanged)
        backend.emit(.noAudio)

        XCTAssertEqual(mixer.recovery, .accessUnconfirmed)
        XCTAssertEqual(mixer.permission, .notVerified)
        XCTAssertFalse(mixer.isPaused)
        XCTAssertTrue(mixer.isSuspended)
        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertEqual(backend.discoveryStartCount, 1)
    }

    // Unplugging the active output can leave no device to rebuild against. That
    // is a paused, explained state too, never a mixer that looks alive but has
    // no rows.
    func testMissingOutputDeviceDuringRecoveryPausesWithReason() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        backend.emit(apps: [makeApp(101, name: "Music", bundleID: "com.example.music")])

        backend.emit(environment: .outputDeviceChanged)
        backend.emit(.noOutputDevice)

        XCTAssertEqual(mixer.recovery, .audioUnavailable)
        XCTAssertEqual(mixer.permission, .noOutputDevice)
        XCTAssertTrue(mixer.isSuspended)
        XCTAssertTrue(mixer.channelRows.isEmpty)
    }

    // A probe that cannot even be created is a failure, not proof of access.
    func testProbeFailureDuringRecoveryPausesWithReason() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        backend.emit(apps: [makeApp(101, name: "Music", bundleID: "com.example.music")])

        backend.emit(environment: .outputDeviceChanged)
        backend.emit(.failed)

        XCTAssertEqual(mixer.recovery, .audioUnavailable)
        XCTAssertEqual(mixer.permission, .notVerified)
        XCTAssertTrue(mixer.isSuspended)
    }

    // An output can come back. The Mixer keeps watching, so a later environment
    // change retries the gate without the person relaunching.
    func testRecoveryRetriesWhenAnOutputDeviceReturns() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [music])
        mixer.setVolume(0.4, for: music.id)

        backend.emit(environment: .outputDeviceChanged)
        backend.emit(.noOutputDevice)
        let starts = backend.startCount

        backend.emit(environment: .outputDeviceChanged)

        XCTAssertEqual(backend.startCount, starts + 1)
        XCTAssertEqual(mixer.permission, .checking)
        // The reason survives for the duration of the retry so Stop Waiting can
        // return to it; the panel shows the checking state in the meantime.
        XCTAssertEqual(mixer.recovery, .audioUnavailable)
        // The retry shows its progress; the pane is still suspended while the
        // probe runs, so the paused icon does not flip back prematurely.
        XCTAssertTrue(mixer.isSuspended)

        backend.emit(.audioObserved)
        backend.emit(apps: [music])

        XCTAssertNil(mixer.recovery)
        XCTAssertEqual(mixer.permission, .confirmed)
        XCTAssertFalse(mixer.isSuspended)
        XCTAssertEqual(backend.openedGains.last, 0.4)
    }

    // A Recovery that could not rebuild leaves permission confirmed but no
    // Channels. The next environment change must still retry: the Mixer must
    // not wait for an Audible App that its own Recovery guard would ignore.
    func testRecoveryRetriesEvenWhenPermissionIsStillConfirmed() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [music])

        backend.emit(environment: .outputDeviceChanged)
        backend.channelOpeningSucceeds = false
        backend.emit(.audioObserved)
        backend.emit(apps: [music])
        XCTAssertEqual(mixer.recovery, .audioUnavailable)
        XCTAssertEqual(mixer.permission, .confirmed)
        let starts = backend.startCount

        backend.channelOpeningSucceeds = true
        backend.emit(environment: .outputDeviceChanged)

        XCTAssertEqual(backend.startCount, starts + 1)
        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertEqual(mixer.recovery, .audioUnavailable)

        backend.emit(.audioObserved)
        backend.emit(apps: [music])

        XCTAssertNil(mixer.recovery)
        XCTAssertEqual(mixer.permission, .confirmed)
        XCTAssertEqual(mixer.channelRows.map(\.id), [music.id])
    }

    // With no Channel alive nothing is muted, and a probe would have no audio
    // to hear. A silent headphone switch (or a wake with nothing playing) must
    // not fake a permission failure: the gate waits for an Audible App.
    func testSilentDeviceChangeWaitsForAudioBeforeGating() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        XCTAssertEqual(backend.startCount, 1)

        backend.emit(environment: .outputDeviceChanged)

        XCTAssertEqual(mixer.permission, .confirmed)
        XCTAssertNil(mixer.recovery)
        XCTAssertFalse(mixer.isSuspended)
        XCTAssertEqual(backend.startCount, 1)
        XCTAssertEqual(backend.discoveryStopCount, 0)

        backend.emit(apps: [music])

        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertEqual(backend.startCount, 2)
        XCTAssertEqual(backend.discoveryStopCount, 1)

        backend.emit(.audioObserved)
        backend.emit(apps: [music])

        XCTAssertEqual(mixer.permission, .confirmed)
        XCTAssertEqual(mixer.channelRows.map(\.id), [music.id])
    }

    // A deferred gate still has to end honestly: if the probe then hears
    // nothing, the Mixer pauses with the explanation rather than opening a
    // muting Tap.
    func testDeferredGateFailureStillPausesWithReason() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)

        backend.emit(environment: .outputDeviceChanged)
        backend.emit(apps: [makeApp(101, name: "Music", bundleID: "com.example.music")])
        backend.emit(.noAudio)

        XCTAssertEqual(mixer.recovery, .accessUnconfirmed)
        XCTAssertTrue(mixer.isSuspended)
        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertEqual(backend.discoveryStartCount, 1)
    }

    // The automatic retry belongs to a Recovery, not to first-run onboarding. A
    // failed onboarding check must not start probes behind the person's back.
    func testOnboardingFailureDoesNotAutoRetryOnADeviceChange() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)
        mixer.verifyPermission()
        backend.emit(.noAudio)
        let starts = backend.startCount

        backend.emit(environment: .outputDeviceChanged)

        XCTAssertEqual(backend.startCount, starts)
        XCTAssertNil(mixer.recovery)
        XCTAssertEqual(mixer.permission, .notVerified)
    }

    // Try Again is the person's way out of a Recovery: it runs a fresh probe and
    // keeps the reason until the outcome, so Stop Waiting can return to the
    // explanation. The panel shows the check first.
    func testTryAgainFromRecoveryReGatesAndKeepsTheReasonUntilTheOutcome() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        backend.emit(apps: [makeApp(101, name: "Music", bundleID: "com.example.music")])
        backend.emit(environment: .outputDeviceChanged)
        backend.emit(.noAudio)

        mixer.verifyPermission()

        XCTAssertEqual(mixer.recovery, .accessUnconfirmed)
        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertEqual(backend.startCount, 3)
    }

    // Stop Waiting during a Recovery retry is not a silent downgrade: it returns
    // to the explanation and the paused icon.
    func testStopWaitingDuringARecoveryRetryReturnsToTheExplanation() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        backend.emit(apps: [makeApp(101, name: "Music", bundleID: "com.example.music")])
        backend.emit(environment: .outputDeviceChanged)
        backend.emit(.noAudio)

        mixer.verifyPermission()
        mixer.stopVerification()

        XCTAssertEqual(mixer.recovery, .accessUnconfirmed)
        XCTAssertEqual(mixer.permission, .notVerified)
        XCTAssertTrue(mixer.isSuspended)
    }

    // A gate that hears audio but cannot open a single Channel must not look
    // like a confirmed-but-empty mixer. It pauses with an explanation instead.
    func testFailedRebuildPausesInsteadOfShowingAnEmptyMixer() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [music])

        backend.emit(environment: .outputDeviceChanged)
        backend.channelOpeningSucceeds = false
        backend.emit(.audioObserved)
        backend.emit(apps: [music])

        XCTAssertEqual(mixer.recovery, .audioUnavailable)
        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertFalse(mixer.isPaused)
        XCTAssertTrue(mixer.isSuspended)
        XCTAssertEqual(backend.discoveryStopCount, 2)
    }

    // The same no-silent-failure rule applies when the person presses Check
    // Again: a confirmed gate that cannot rebuild must not look like an empty
    // mixer.
    func testFailedRebuildAfterCheckAgainPausesInsteadOfShowingAnEmptyMixer() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        backend.emit(apps: [music])

        mixer.verifyPermission()
        backend.channelOpeningSucceeds = false
        backend.emit(.audioObserved)
        backend.emit(apps: [music])

        XCTAssertEqual(mixer.recovery, .audioUnavailable)
        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertTrue(mixer.isSuspended)
    }

    // Once a Recovery has rebuilt its Channels, a later App that fails to open
    // is ordinary churn and must not be reported as a failed rebuild.
    func testLaterChannelFailureAfterASuccessfulRecoveryIsNotAReportedRecovery() {
        let backend = FakeAudioBackend()
        let mixer = confirmedMixer(backend)
        let music = makeApp(101, name: "Music", bundleID: "com.example.music")
        let video = makeApp(202, name: "Video", bundleID: "com.example.video")
        backend.emit(apps: [music])

        backend.emit(environment: .outputDeviceChanged)
        backend.emit(.audioObserved)
        backend.emit(apps: [music])

        backend.channelOpeningSucceeds = false
        backend.emit(apps: [music, video])

        XCTAssertNil(mixer.recovery)
        XCTAssertEqual(mixer.permission, .confirmed)
        XCTAssertEqual(mixer.channelRows.map(\.id), [music.id])
    }

    // A device change while the person's probe is still waiting restarts the
    // probe against the new output instead of leaving it on the old one.
    func testDeviceChangeDuringAnOnboardingProbeRestartsTheProbe() {
        let backend = FakeAudioBackend()
        let mixer = makeMixer(backend)
        mixer.verifyPermission()

        backend.emit(environment: .outputDeviceChanged)

        XCTAssertEqual(mixer.permission, .checking)
        XCTAssertEqual(backend.startCount, 2)
        XCTAssertNil(mixer.recovery)

        // The restarted probe is still the person's onboarding check, so its
        // failure must not claim the Mixer paused itself.
        backend.emit(.noAudio)
        XCTAssertNil(mixer.recovery)
        XCTAssertEqual(mixer.permission, .notVerified)
    }

    /// Every test gets its own Pause state, so a machine where the real app was
    /// left paused cannot change the suite's start state.
    private func makeMixer(
        _ backend: FakeAudioBackend,
        stateStore: MixerStateStore = InMemoryMixerStateStore()
    ) -> Mixer {
        Mixer(backend: backend, stateStore: stateStore)
    }

    /// A throwaway `UserDefaults` suite, removed when the test ends, so the
    /// suite never reads or writes the real app's Settings.
    private func makeUserDefaults() throws -> UserDefaults {
        let suiteName = "BossAudioTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func confirmedMixer(
        _ backend: FakeAudioBackend,
        stateStore: MixerStateStore = InMemoryMixerStateStore()
    ) -> Mixer {
        let mixer = makeMixer(backend, stateStore: stateStore)
        mixer.verifyPermission()
        backend.emit(.audioObserved)
        return mixer
    }

    private func makeApp(
        _ id: pid_t,
        name: String,
        bundleID: String,
        processObjectIDs: [AudioObjectID] = []
    ) -> AudibleApp {
        AudibleApp(
            id: id,
            name: name,
            bundleID: bundleID,
            processObjectIDs: processObjectIDs,
            icon: nil
        )
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
