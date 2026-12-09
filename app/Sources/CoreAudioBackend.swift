import AppKit
import CoreAudio
import Foundation

/// The real Core Audio boundary for the permission gate.
///
/// The probe creates a private, explicitly unmuted tap. It reports
/// `audioObserved` only after non-silent input buffers are seen, never from an
/// `OSStatus` alone.
final class CoreAudioBackend: AudioBackend {
    var onPermissionProbeOutcome: ((PermissionProbeOutcome) -> Void)?

    private let verificationTimeout: TimeInterval
    private let silenceThreshold: Float
    private var probe: PermissionProbe?
    private var timer: Timer?
    private var deadline = Date.distantPast
    private var terminationObserver: NSObjectProtocol?

    init(verificationTimeout: TimeInterval = 25, silenceThreshold: Float = 0.0001) {
        self.verificationTimeout = verificationTimeout
        self.silenceThreshold = silenceThreshold

        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.stopPermissionProbe()
        }
    }

    deinit {
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
        timer?.invalidate()
        probe?.destroy()
    }

    func startPermissionProbe() {
        stopPermissionProbe()

        guard let device = defaultOutputDevice(), let outputUID = deviceUID(device) else {
            report(.noOutputDevice)
            return
        }

        // The product never taps its own output. If the translation is
        // unavailable, refuse to probe rather than fall back to a global tap.
        guard let ownAudioProcess = processObject(for: getpid()) else {
            report(.failed)
            return
        }
        guard let probe = PermissionProbe.make(
            outputUID: outputUID,
            excludingProcessObject: ownAudioProcess
        ) else {
            report(.failed)
            return
        }
        self.probe = probe

        guard probe.start() else {
            report(.failed)
            return
        }

        deadline = Date().addingTimeInterval(verificationTimeout)
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopPermissionProbe() {
        timer?.invalidate()
        timer = nil
        probe?.destroy()
        probe = nil
    }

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
        onPermissionProbeOutcome?(outcome)
    }
}
