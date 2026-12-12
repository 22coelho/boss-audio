import AppKit
import CoreAudio
import Foundation

/// An app the backend found to be producing output.
///
/// Helper processes are collapsed into the responsible app, so one `AudibleApp`
/// owns every Audio Process that reports under it. The identity is the
/// responsible PID because it survives helper churn within one app launch.
struct AudibleApp: Identifiable {
    let id: pid_t
    let name: String
    let bundleID: String

    /// Every process object the app owns, so one tap covers its helpers too.
    let processObjectIDs: [AudioObjectID]

    let icon: NSImage?
}

extension AudibleApp: Equatable {
    /// Icons come from `NSRunningApplication` and are not meaningfully
    /// comparable. Identity, labels and the owned Audio Processes are what
    /// drive the mixer: a helper appearing or disappearing makes a tap's
    /// process list stale, so it must count as a change.
    static func == (lhs: AudibleApp, rhs: AudibleApp) -> Bool {
        lhs.id == rhs.id
            && lhs.name == rhs.name
            && lhs.bundleID == rhs.bundleID
            && Set(lhs.processObjectIDs) == Set(rhs.processObjectIDs)
    }
}

/// One Audio Process as discovery reads it, before helper grouping.
struct AudioProcessSnapshot: Equatable {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let isAudible: Bool
}

/// The running App a PID belongs to.
struct RunningAppInfo {
    let name: String
    let bundleID: String
    let icon: NSImage?
}

/// Collapses Audio Processes into one `AudibleApp` per App.
///
/// `responsiblePID` is the seam tests use to simulate the private libsystem
/// lookup being unavailable: when it returns each process's own PID, every
/// process becomes its own row instead of being grouped under its App.
enum AudioAppGrouping {
    static func group(
        processes: [AudioProcessSnapshot],
        ownPID: pid_t,
        ownBundleID: String,
        responsiblePID: (pid_t) -> pid_t,
        runningApp: (pid_t) -> RunningAppInfo?
    ) -> [AudibleApp] {
        struct Group {
            var objectIDs: [AudioObjectID]
            var isAudible: Bool
        }

        var groups: [pid_t: Group] = [:]

        for process in processes {
            guard process.pid != ownPID else { continue }
            // A real App process carries a bundle identity. Daemons and
            // command-line tools may expose an Audio Process but no bundle, so
            // they are never listed or tapped.
            guard !process.bundleID.isEmpty else { continue }

            // The private lookup answers -1 when no responsible App owns the
            // process (launchd daemons). That is "no grouping information",
            // not a group key: fall back to the process's own identity.
            let responsible = responsiblePID(process.pid)
            let owner = responsible > 0 ? responsible : process.pid

            if var group = groups[owner] {
                if !group.objectIDs.contains(process.objectID) {
                    group.objectIDs.append(process.objectID)
                }
                group.isAudible = group.isAudible || process.isAudible
                groups[owner] = group
            } else {
                groups[owner] = Group(
                    objectIDs: [process.objectID],
                    isAudible: process.isAudible
                )
            }
        }

        return groups
            .compactMap { pid, group -> AudibleApp? in
                // Only an Audible App needs its running-app identity and icon.
                // Idle polls therefore do no LaunchServices work for apps that
                // are not producing output.
                guard group.isAudible,
                      let app = runningApp(pid),
                      !app.bundleID.isEmpty,
                      app.bundleID != ownBundleID
                else { return nil }
                return AudibleApp(
                    id: pid,
                    name: app.name,
                    bundleID: app.bundleID,
                    processObjectIDs: group.objectIDs,
                    icon: app.icon
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
