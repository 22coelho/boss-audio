import CoreAudio
import XCTest

final class GainSmootherTests: XCTestCase {
    // Starting a channel fades in from silence instead of switching abruptly.
    func testRampsUpWithoutJumps() {
        let sampleRate = 48_000.0
        let rampSeconds = 0.010
        let step = Float(1 / (sampleRate * rampSeconds))
        var smoother = GainSmoother(sampleRate: sampleRate, initial: 0)

        var previous: Float = 0
        var reached = false
        for _ in 0..<2_000 {
            let gain = smoother.advance(toward: 1)
            XCTAssertGreaterThanOrEqual(gain, previous)
            XCTAssertLessThanOrEqual(gain - previous, step + 1e-6)
            previous = gain
            if gain == 1 {
                reached = true
                break
            }
        }

        XCTAssertTrue(reached, "ramp should reach the target")
        XCTAssertEqual(previous, 1, accuracy: 1e-6)
    }

    // Sliding to silence is equally continuous.
    func testRampsDownWithoutJumps() {
        let sampleRate = 48_000.0
        let rampSeconds = 0.010
        let step = Float(1 / (sampleRate * rampSeconds))
        var smoother = GainSmoother(sampleRate: sampleRate, initial: 1)

        var previous: Float = 1
        var reached = false
        for _ in 0..<2_000 {
            let gain = smoother.advance(toward: 0)
            XCTAssertLessThanOrEqual(gain, previous)
            XCTAssertLessThanOrEqual(previous - gain, step + 1e-6)
            previous = gain
            if gain == 0 {
                reached = true
                break
            }
        }

        XCTAssertTrue(reached, "ramp should reach silence")
        XCTAssertEqual(previous, 0, accuracy: 1e-6)
    }

    // A small move does not overshoot the target.
    func testSmallChangeLandsExactlyOnTarget() {
        var smoother = GainSmoother(sampleRate: 48_000, initial: 0.5)

        let gain = smoother.advance(toward: 0.5001)

        XCTAssertEqual(gain, 0.5001, accuracy: 1e-6)
    }

    // Standing still while the target is unchanged stays perfectly flat.
    func testSettledGainDoesNotDrift() {
        var smoother = GainSmoother(sampleRate: 48_000, initial: 0.25)

        for _ in 0..<1_000 {
            _ = smoother.advance(toward: 0.25)
        }

        XCTAssertEqual(smoother.current, 0.25)
    }
}

final class AudioAppGroupingTests: XCTestCase {
    private let ownPID: pid_t = 999
    private let ownBundle = "com.coelho22.boss-audio"

    // Helper Audio Processes collapse into the responsible App, and only one
    // row comes out even when helpers are the ones producing output.
    func testGroupsHelpersUnderTheirResponsibleApp() {
        let processes = [
            AudioProcessSnapshot(objectID: 10, pid: 100, bundleID: "com.example.process", isAudible: true),
            AudioProcessSnapshot(objectID: 11, pid: 101, bundleID: "com.example.process", isAudible: false),
            AudioProcessSnapshot(objectID: 12, pid: 102, bundleID: "com.example.process", isAudible: true)
        ]

        let apps = AudioAppGrouping.group(
            processes: processes,
            ownPID: ownPID,
            ownBundleID: ownBundle,
            responsiblePID: { pid in
                pid == 101 || pid == 102 ? 100 : pid
            },
            runningApp: { pid in
                pid == 100
                    ? RunningAppInfo(name: "Google Chrome", bundleID: "com.google.Chrome", icon: nil)
                    : nil
            }
        )

        XCTAssertEqual(apps.map(\.id), [100])
        XCTAssertEqual(apps.first?.processObjectIDs, [10, 11, 12])
        XCTAssertEqual(apps.first?.name, "Google Chrome")
    }

    // When the private responsibility lookup is unavailable, the resolver
    // returns each PID and discovery produces one row per process instead of
    // silently dropping helpers.
    func testFallbackProducesOneRowPerProcess() {
        let processes = [
            AudioProcessSnapshot(objectID: 10, pid: 100, bundleID: "com.example.process", isAudible: true),
            AudioProcessSnapshot(objectID: 11, pid: 101, bundleID: "com.example.process", isAudible: true)
        ]

        let apps = AudioAppGrouping.group(
            processes: processes,
            ownPID: ownPID,
            ownBundleID: ownBundle,
            responsiblePID: { $0 },
            runningApp: { pid in
                RunningAppInfo(name: "App \(pid)", bundleID: "com.example.app\(pid)", icon: nil)
            }
        )

        XCTAssertEqual(apps.map(\.id), [100, 101])
        XCTAssertEqual(apps.map(\.processObjectIDs), [[10], [11]])
        XCTAssertEqual(apps.map(\.name), ["App 100", "App 101"])
    }

    // The private lookup answers -1 for processes with no owning App. That is
    // missing grouping information, so the process keeps its own identity
    // instead of collapsing every such process into one bogus row.
    func testNegativeResponsiblePIDFallsBackToTheProcess() {
        let processes = [
            AudioProcessSnapshot(objectID: 10, pid: 100, bundleID: "com.example.process", isAudible: true),
            AudioProcessSnapshot(objectID: 11, pid: 101, bundleID: "com.example.process", isAudible: true)
        ]

        let apps = AudioAppGrouping.group(
            processes: processes,
            ownPID: ownPID,
            ownBundleID: ownBundle,
            responsiblePID: { _ in -1 },
            runningApp: { pid in
                RunningAppInfo(name: "App \(pid)", bundleID: "com.example.app\(pid)", icon: nil)
            }
        )

        XCTAssertEqual(apps.map(\.id), [100, 101])
        XCTAssertEqual(apps.map(\.processObjectIDs), [[10], [11]])
    }

    // Daemons and command-line tools have no running App, so they are neither
    // listed nor tapped.
    func testProcessesWithoutARunningAppAreIgnored() {
        let processes = [
            AudioProcessSnapshot(objectID: 10, pid: 100, bundleID: "com.example.process", isAudible: true),
            AudioProcessSnapshot(objectID: 11, pid: 101, bundleID: "com.example.process", isAudible: true)
        ]

        let apps = AudioAppGrouping.group(
            processes: processes,
            ownPID: ownPID,
            ownBundleID: ownBundle,
            responsiblePID: { $0 },
            runningApp: { pid in
                pid == 100
                    ? RunningAppInfo(name: "Music", bundleID: "com.example.music", icon: nil)
                    : nil
            }
        )

        XCTAssertEqual(apps.map(\.id), [100])
        XCTAssertEqual(apps.first?.processObjectIDs, [10])
    }

    // A command-line tool can inherit a GUI app as its responsible process, but
    // it carries no bundle identity of its own and must still be ignored.
    func testProcessWithoutABundleIsIgnored() {
        let processes = [
            AudioProcessSnapshot(
                objectID: 10,
                pid: 100,
                bundleID: "",
                isAudible: true
            )
        ]

        let apps = AudioAppGrouping.group(
            processes: processes,
            ownPID: ownPID,
            ownBundleID: ownBundle,
            responsiblePID: { _ in 200 },
            runningApp: { _ in
                RunningAppInfo(name: "Terminal", bundleID: "com.apple.Terminal", icon: nil)
            }
        )

        XCTAssertTrue(apps.isEmpty)
    }

    // An app with owned Audio Processes but no output is not Audible.
    func testOnlyAudibleAppsAreReturned() {
        let processes = [
            AudioProcessSnapshot(objectID: 10, pid: 100, bundleID: "com.example.process", isAudible: false),
            AudioProcessSnapshot(objectID: 11, pid: 200, bundleID: "com.example.process", isAudible: true)
        ]

        let apps = AudioAppGrouping.group(
            processes: processes,
            ownPID: ownPID,
            ownBundleID: ownBundle,
            responsiblePID: { $0 },
            runningApp: { pid in
                RunningAppInfo(
                    name: pid == 100 ? "Quiet" : "Loud",
                    bundleID: "com.example.app\(pid)",
                    icon: nil
                )
            }
        )

        XCTAssertEqual(apps.map(\.name), ["Loud"])
    }

    // Discovery polls twice a second. Resolving `NSRunningApplication` and its
    // icon is the expensive part, so only Audible groups may ask for it.
    func testInaudibleProcessesDoNotResolveARunningApp() {
        var resolved: [pid_t] = []
        let processes = [
            AudioProcessSnapshot(
                objectID: 10,
                pid: 100,
                bundleID: "com.example.quiet",
                isAudible: false
            ),
            AudioProcessSnapshot(
                objectID: 11,
                pid: 200,
                bundleID: "com.example.loud",
                isAudible: true
            )
        ]

        let apps = AudioAppGrouping.group(
            processes: processes,
            ownPID: ownPID,
            ownBundleID: ownBundle,
            responsiblePID: { $0 },
            runningApp: { pid in
                resolved.append(pid)
                return RunningAppInfo(
                    name: "App \(pid)",
                    bundleID: "com.example.app\(pid)",
                    icon: nil
                )
            }
        )

        XCTAssertEqual(apps.map(\.id), [200])
        XCTAssertEqual(resolved, [200])
    }

    // Boss Audio excludes both its own PID and its bundle, so its replay never
    // feeds back into discovery.
    func testOwnAppIsIgnored() {
        let processes = [
            AudioProcessSnapshot(objectID: 10, pid: ownPID, bundleID: "com.example.process", isAudible: true),
            AudioProcessSnapshot(objectID: 11, pid: 100, bundleID: "com.example.process", isAudible: true)
        ]

        let apps = AudioAppGrouping.group(
            processes: processes,
            ownPID: ownPID,
            ownBundleID: ownBundle,
            responsiblePID: { $0 },
            runningApp: { pid in
                RunningAppInfo(
                    name: pid == ownPID ? "Boss Audio" : "Music",
                    bundleID: pid == ownPID ? ownBundle : "com.example.music",
                    icon: nil
                )
            }
        )

        XCTAssertEqual(apps.map(\.id), [100])
    }

    // The panel lists apps by name, independent of HAL process order.
    func testAppsAreSortedByName() {
        let processes = [
            AudioProcessSnapshot(objectID: 10, pid: 100, bundleID: "com.example.process", isAudible: true),
            AudioProcessSnapshot(objectID: 11, pid: 200, bundleID: "com.example.process", isAudible: true)
        ]

        let apps = AudioAppGrouping.group(
            processes: processes,
            ownPID: ownPID,
            ownBundleID: ownBundle,
            responsiblePID: { $0 },
            runningApp: { pid in
                RunningAppInfo(
                    name: pid == 100 ? "Zoom" : "Audio Hijack",
                    bundleID: "com.example.app\(pid)",
                    icon: nil
                )
            }
        )

        XCTAssertEqual(apps.map(\.name), ["Audio Hijack", "Zoom"])
    }
}

final class AudibleAppEqualityTests: XCTestCase {
    // Discovery must report helper churn even when the App's name and bundle
    // are unchanged, or the Mixer would keep a stale process list.
    func testOwnedProcessesArePartOfIdentity() {
        let before = AudibleApp(
            id: 100,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [10, 11],
            icon: nil
        )
        let after = AudibleApp(
            id: 100,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [10, 12],
            icon: nil
        )

        XCTAssertNotEqual(before, after)
    }

    // The HAL does not promise a stable order within the process list.
    func testProcessOrderDoesNotMatter() {
        let first = AudibleApp(
            id: 100,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [10, 11],
            icon: nil
        )
        let second = AudibleApp(
            id: 100,
            name: "Google Chrome",
            bundleID: "com.google.Chrome",
            processObjectIDs: [11, 10],
            icon: nil
        )

        XCTAssertEqual(first, second)
    }
}
