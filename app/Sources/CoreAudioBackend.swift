import AppKit
import CoreAudio
import Foundation

/// The real Core Audio boundary: permission probe, app discovery and channels.
///
/// The probe creates a private, explicitly unmuted tap. It reports
/// `audioObserved` only after non-silent input buffers are seen, never from an
/// `OSStatus` alone.
///
/// It also watches the audio environment: the default output device, a
/// `coreaudiod` restart and system wake all invalidate live Channels and are
/// reported to the `Mixer` for Recovery (ADR-0007).
final class CoreAudioBackend: AudioBackend {
    var onPermissionProbeOutcome: ((PermissionProbeOutcome) -> Void)?
    var onAudibleAppsChanged: (([AudibleApp]) -> Void)?
    var onAudioEnvironmentChanged: ((AudioEnvironmentChange) -> Void)?

    private let verificationTimeout: TimeInterval
    private let silenceThreshold: Float
    private var probe: PermissionProbe?
    private var timer: Timer?
    private var deadline = Date.distantPast

    private var discoveryTimer: Timer?
    private var lastAudibleApps: [AudibleApp]?
    /// Set while Discovery is wanted. The first report is synchronous and may
    /// stop Discovery again, so the timer is installed only if this is still
    /// true afterwards.
    private var isDiscovering = false

    /// Poll cadence while at least one App is Audible. Fast enough that a row
    /// appears and disappears promptly.
    private static let activeDiscoveryInterval: TimeInterval = 0.5
    /// Poll cadence while the mixer is idle. The HAL property reads are mach
    /// round trips, so halving them when there is nothing to show keeps idle
    /// CPU near zero; a newly playing App can wait one interval.
    private static let idleDiscoveryInterval: TimeInterval = 1.0

    private struct EnvironmentListener {
        let objectID: AudioObjectID
        let address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private var environmentListeners: [EnvironmentListener] = []
    private var wakeObserver: NSObjectProtocol?
    private var environmentMonitoringComplete = false

    /// Time given to `coreaudiod` after a reset before the new HAL graph is
    /// probed and the listeners are re-established.
    private static let serviceRestartSettleDelay: TimeInterval = 0.5
    /// How many times listener registration is retried while `coreaudiod`
    /// finishes coming back after a reset.
    private static let serviceRestartRegistrationAttempts = 5

    init(verificationTimeout: TimeInterval = 25, silenceThreshold: Float = 0.0001) {
        self.verificationTimeout = verificationTimeout
        self.silenceThreshold = silenceThreshold
    }

    deinit {
        timer?.invalidate()
        probe?.destroy()
        discoveryTimer?.invalidate()
        stopMonitoringEnvironment()
    }

    // MARK: Permission probe

    func startPermissionProbe() {
        stopPermissionProbe()
        // Monitoring starts with the first probe, after the Mixer has wired its
        // callback, and then lives for as long as the backend.
        if !environmentMonitoringComplete {
            startMonitoringEnvironment()
        }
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
        isDiscovering = true
        refreshAudibleApps()

        // A report can stop Discovery again (a Recovery that cannot rebuild).
        // Do not install a timer that would keep polling after that.
        guard isDiscovering else { return }
        scheduleDiscoveryPoll(after: nextDiscoveryInterval)
    }

    func stopDiscovery() {
        isDiscovering = false
        discoveryTimer?.invalidate()
        discoveryTimer = nil
        lastAudibleApps = nil
    }

    /// An idle mixer polls at half the active rate: the property reads are
    /// synchronous HAL calls, and none of them can predict when an App starts
    /// producing output without this poll.
    private var nextDiscoveryInterval: TimeInterval {
        (lastAudibleApps?.isEmpty ?? true)
            ? Self.idleDiscoveryInterval
            : Self.activeDiscoveryInterval
    }

    private func scheduleDiscoveryPoll(after interval: TimeInterval) {
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            guard let self, self.isDiscovering else { return }
            self.refreshAudibleApps()
            guard self.isDiscovering else { return }
            self.scheduleDiscoveryPoll(after: self.nextDiscoveryInterval)
        }
        RunLoop.main.add(timer, forMode: .common)
        discoveryTimer = timer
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

    // MARK: Environment monitoring

    /// Registers the HAL property listeners and the wake observer that tell the
    /// `Mixer` its Channels are stale. Returns false when the HAL refused one of
    /// them, which happens while `coreaudiod` is still coming back.
    @discardableResult
    private func startMonitoringEnvironment() -> Bool {
        stopMonitoringEnvironment()

        let outputListener = listen(for: kAudioHardwarePropertyDefaultOutputDevice) {
            [weak self] in
            self?.report(.outputDeviceChanged)
        }

        // A reset also drops the listeners themselves. Re-establish them on the
        // next main-queue turn so the block does not remove itself while it is
        // running, and give `coreaudiod` a moment to come back before the gate
        // probes the new graph.
        let restartListener = listen(for: kAudioHardwarePropertyServiceRestarted) {
            [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.serviceRestartSettleDelay) {
                self?.handleServiceRestarted()
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.report(.wokeFromSleep)
        }

        environmentMonitoringComplete = outputListener && restartListener && wakeObserver != nil
        return environmentMonitoringComplete
    }

    private func stopMonitoringEnvironment() {
        environmentMonitoringComplete = false
        for listener in environmentListeners {
            var address = listener.address
            AudioObjectRemovePropertyListenerBlock(
                listener.objectID,
                &address,
                DispatchQueue.main,
                listener.block
            )
        }
        environmentListeners.removeAll()

        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    @discardableResult
    private func listen(
        for selector: AudioObjectPropertySelector,
        handler: @escaping () -> Void
    ) -> Bool {
        var address = audioPropertyAddress(selector)
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        let status = AudioObjectAddPropertyListenerBlock(
            systemAudioObject,
            &address,
            DispatchQueue.main,
            block
        )
        guard status == noErr else {
            Log.error("environment: could not listen for \(selector) status=\(status)")
            return false
        }
        environmentListeners.append(
            EnvironmentListener(objectID: systemAudioObject, address: address, block: block)
        )
        return true
    }

    private func handleServiceRestarted(attempt: Int = 0) {
        // The reset invalidated every listener, so rebuild them before
        // reporting. While `coreaudiod` is still down registration fails; keep
        // retrying briefly, because without the listeners nothing would notice
        // the output coming back.
        let restored = startMonitoringEnvironment()
        guard restored else {
            guard attempt < Self.serviceRestartRegistrationAttempts else {
                Log.error("environment: listeners unavailable after \(attempt) retries")
                report(.systemAudioRestarted)
                return
            }
            if attempt == 0 {
                Log.info("environment: re-registering listeners after service restart")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.serviceRestartSettleDelay) {
                self.handleServiceRestarted(attempt: attempt + 1)
            }
            return
        }
        report(.systemAudioRestarted)
    }

    private func report(_ change: AudioEnvironmentChange) {
        Log.notice("environment changed: \(change)")
        onAudioEnvironmentChanged?(change)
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
