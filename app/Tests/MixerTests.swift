import AppKit
import CoreAudio
import XCTest

final class FakeChannelHandle: ChannelHandle {
    private(set) var gains: [Float] = []
    private(set) var isClosed = false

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
    }
}

final class FakeAudioBackend: AudioBackend {
    var onPermissionProbeOutcome: ((PermissionProbeOutcome) -> Void)?
    var onAudibleAppsChanged: (([AudibleApp]) -> Void)?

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
}

final class MixerTests: XCTestCase {
    // The first screen must not create a tap. The system prompt only appears
    // when the person presses the explicit button.
    func testStartsWithoutProbing() {
        let backend = FakeAudioBackend()
        let mixer = Mixer(backend: backend)

        XCTAssertEqual(mixer.permission, .needsPermission)
        XCTAssertTrue(mixer.channelRows.isEmpty)
        XCTAssertEqual(backend.startCount, 0)
        XCTAssertEqual(backend.discoveryStartCount, 0)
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
        XCTAssertEqual(backend.discoveryStartCount, 0)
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
        XCTAssertEqual(backend.discoveryStartCount, 1)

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
        XCTAssertEqual(backend.discoveryStartCount, 0)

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
        let mixer = Mixer(backend: backend)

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

    private func confirmedMixer(_ backend: FakeAudioBackend) -> Mixer {
        let mixer = Mixer(backend: backend)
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
