import AppKit
import CoreAudio
import Foundation

/// The real Core Audio boundary: permission probe, app discovery and channels.
///
/// The probe creates a private, explicitly unmuted tap. It reports
/// `audioObserved` only after non-silent input buffers are seen, never from an
/// `OSStatus` alone.
final class CoreAudioBackend: AudioBackend {
    var onPermissionProbeOutcome: ((PermissionProbeOutcome) -> Void)?
    var onAudibleAppsChanged: (([AudibleApp]) -> Void)?

    private let verificationTimeout: TimeInterval
    private let silenceThreshold: Float
    private var probe: PermissionProbe?
    private var timer: Timer?
    private var deadline = Date.distantPast
    private var terminationObserver: NSObjectProtocol?

    private var discoveryTimer: Timer?
    private var lastAudibleApps: [AudibleApp]?

    init(verificationTimeout: TimeInterval = 25, silenceThreshold: Float = 0.0001) {
        self.verificationTimeout = verificationTimeout
        self.silenceThreshold = silenceThreshold

        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.stopPermissionProbe()
            self?.stopDiscovery()
        }
    }

    deinit {
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
        timer?.invalidate()
        probe?.destroy()
        discoveryTimer?.invalidate()
    }

    // MARK: Permission probe

    func startPermissionProbe() {
        stopPermissionProbe()
        Log.info("permission probe: starting")

        guard let device = defaultOutputDevice(), let outputUID = deviceUID(device) else {
            Log.error("permission probe: no output device")
            report(.noOutputDevice)
            return
        }

        // The product never taps its own output. If the translation is
        // unavailable, refuse to probe rather than fall back to a global tap.
        guard let ownAudioProcess = processObject(for: getpid()) else {
            Log.error("permission probe: no audio process for own PID")
            report(.failed)
            return
        }
        guard let probe = PermissionProbe.make(
            outputUID: outputUID,
            excludingProcessObject: ownAudioProcess
        ) else {
            Log.error("permission probe: could not create the tap or aggregate")
            report(.failed)
            return
        }
        self.probe = probe

        guard probe.start() else {
            Log.error("permission probe: could not start the aggregate")
            report(.failed)
            return
        }

        Log.info("permission probe: listening for \(self.verificationTimeout)s on \(outputUID)")
        deadline = Date().addingTimeInterval(verificationTimeout)
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopPermissionProbe() {
        if probe != nil {
            Log.debug("permission probe: stopped")
        }
        timer?.invalidate()
        timer = nil
        probe?.destroy()
        probe = nil
    }

    // MARK: Discovery

    func startDiscovery() {
        stopDiscovery()
        Log.info("discovery: started")
        refreshAudibleApps()

        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshAudibleApps()
        }
        RunLoop.main.add(timer, forMode: .common)
        discoveryTimer = timer
    }

    func stopDiscovery() {
        discoveryTimer?.invalidate()
        discoveryTimer = nil
        lastAudibleApps = nil
    }

    // MARK: Channels

    func openChannel(for app: AudibleApp, gain: Float) -> ChannelHandle? {
        guard let device = defaultOutputDevice(), let outputUID = deviceUID(device) else {
            Log.error("channel: no output device for \(app.name)")
            return nil
        }
        guard let channel = AudioChannel(app: app, outputUID: outputUID, gain: gain) else {
            Log.error("channel: creation failed for \(app.name)")
            return nil
        }
        guard channel.start() else {
            Log.error("channel: start failed for \(app.name)")
            channel.close()
            return nil
        }
        return channel
    }

    // MARK: Internals

    private func poll() {
        guard let probe else {
            stopPermissionProbe()
            return
        }

        if probe.takePeak() > silenceThreshold {
            report(.audioObserved)
        } else if Date() >= deadline {
            report(.noAudio)
        }
    }

    private func report(_ outcome: PermissionProbeOutcome) {
        stopPermissionProbe()
        Log.notice("permission probe: outcome \(outcome)")
        onPermissionProbeOutcome?(outcome)
    }

    private func refreshAudibleApps() {
        let apps = AudioDiscovery.audibleApps()
        guard apps != lastAudibleApps else { return }
        lastAudibleApps = apps
        let names = apps.isEmpty ? "none" : apps.map(\.name).joined(separator: ", ")
        Log.info("audible apps: \(names)")
        onAudibleAppsChanged?(apps)
    }
}
