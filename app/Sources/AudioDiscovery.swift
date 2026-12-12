import AppKit
import CoreAudio
import Foundation

/// Finds the apps currently producing output.
///
/// One row per App: helper processes are grouped under the responsible PID (the
/// private libsystem lookup, with a per-process fallback). Processes without a
/// running app — daemons and command-line tools — are skipped, as is Boss Audio
/// itself so its own replay never feeds back into discovery.
enum AudioDiscovery {
    /// App icons are expensive to resolve (they come from LaunchServices).
    /// Discovery runs twice a second, so resolving each bundle once keeps idle
    /// work near zero. Main-thread only, like the rest of discovery; the number
    /// of apps is small, so the cache is bounded only to survive pathological
    /// churn.
    private static var iconCache: [String: NSImage] = [:]

    static func audibleApps() -> [AudibleApp] {
        groupedAudibleApps(from: processSnapshots())
    }

    /// Prints a read-only snapshot of the HAL process list and the grouped
    /// result. It creates no taps and needs no permission, so it is safe to run
    /// while audio is playing.
    static func printDiagnostics() {
        let processes = processSnapshots()
        let apps = groupedAudibleApps(from: processes)

        print(
            "responsible-PID lookup: "
                + (responsiblePIDLookupAvailable ? "available" : "unavailable (per-process fallback)")
        )
        print("own pid: \(getpid()) own bundle: \(Bundle.main.bundleIdentifier ?? "-")")
        print("processes: \(processes.count)")

        for process in processes.sorted(by: { $0.pid < $1.pid }) {
            let responsible = responsiblePID(for: process.pid)
            print(
                "  pid=\(process.pid) object=\(process.objectID)"
                    + " responsible=\(responsible)"
                    + " bundle='\(process.bundleID)'"
                    + " output=\(process.isAudible)"
            )
        }

        print("audible apps: \(apps.count)")
        for app in apps {
            let objects = app.processObjectIDs.map(String.init).joined(separator: ",")
            print(
                "  '\(app.name)' bundle=\(app.bundleID) pid=\(app.id)"
                    + " processes=[\(objects)]"
            )
        }
    }

    private static func processSnapshots() -> [AudioProcessSnapshot] {
        let processObjects = readObjectIDList(
            systemAudioObject,
            kAudioHardwarePropertyProcessObjectList
        )

        return processObjects.compactMap { object -> AudioProcessSnapshot? in
            guard let pid = readPID(object, kAudioProcessPropertyPID) else { return nil }
            let bundleID = readString(object, kAudioProcessPropertyBundleID) ?? ""
            let isAudible = (readUInt32(object, kAudioProcessPropertyIsRunningOutput) ?? 0) != 0
            return AudioProcessSnapshot(
                objectID: object,
                pid: pid,
                bundleID: bundleID,
                isAudible: isAudible
            )
        }
    }

    private static func groupedAudibleApps(from processes: [AudioProcessSnapshot]) -> [AudibleApp] {
        AudioAppGrouping.group(
            processes: processes,
            ownPID: getpid(),
            ownBundleID: Bundle.main.bundleIdentifier ?? "",
            responsiblePID: responsiblePID(for:),
            runningApp: { pid in
                guard let running = NSRunningApplication(processIdentifier: pid),
                      let bundle = running.bundleIdentifier,
                      !bundle.isEmpty
                else {
                    return nil
                }
                return RunningAppInfo(
                    name: running.localizedName ?? bundle,
                    bundleID: bundle,
                    icon: icon(for: bundle, of: running)
                )
            }
        )
    }

    /// Resolves an App's icon at most once per bundle. A running App always has
    /// an icon; if one is missing, the miss is simply retried next poll.
    private static func icon(for bundleID: String, of app: NSRunningApplication) -> NSImage? {
        if let cached = iconCache[bundleID] {
            return cached
        }
        guard let icon = app.icon else { return nil }
        if iconCache.count >= 128 {
            iconCache.removeAll(keepingCapacity: true)
        }
        iconCache[bundleID] = icon
        return icon
    }
}
