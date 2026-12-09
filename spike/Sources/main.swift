import AppKit
import CoreAudio
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var logView: NSTextView!
    private var statusLabel: NSTextField!

    private var probe: AudioChannel?
    private var channels: [AudioChannel] = []
    private var apps: [AudioApp] = []
    private var permissionConfirmed = false
    private var outputUID: String?
    private var outputName = "?"
    private var ownProcessID: AudioObjectID?
    private var probeStartedAt = Date()
    private var silenceWarned = false
    private var lastGapReport: [ObjectIdentifier: Int] = [:]
    private var lastLevelReport = Date.distantPast
    private var timer: Timer?

    private var autoMode = false
    private var autoTargetBundle: String?
    private var autoSecondBundle: String?
    private var autoHoldSeconds: Double = 0
    private var autoHoldGain: Float = 0.5
    private var autoChurnInHold = false
    private var holdTransient: AudioChannel?
    private var autoStarted = false
    private var lastAutoWaitLog = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = CommandLine.arguments
        autoMode = arguments.contains("--autorun")
        if let index = arguments.firstIndex(of: "--app"), index + 1 < arguments.count {
            autoTargetBundle = arguments[index + 1]
        }
        if let index = arguments.firstIndex(of: "--app2"), index + 1 < arguments.count {
            autoSecondBundle = arguments[index + 1]
        }
        if let index = arguments.firstIndex(of: "--gain"), index + 1 < arguments.count {
            autoHoldGain = Float(arguments[index + 1]) ?? 0.5
        }
        if let index = arguments.firstIndex(of: "--hold"), index + 1 < arguments.count {
            autoHoldSeconds = Double(arguments[index + 1]) ?? 0
        }
        autoChurnInHold = arguments.contains("--churn")

        buildWindow()
        SpikeLog.shared.sink = { [weak self] line in
            self?.appendLog(line)
        }
        SpikeLog.shared.log("=== Boss Audio Spike ===")
        SpikeLog.shared.log("bundle=\(Bundle.main.bundleIdentifier ?? "?") executable=\(ProcessInfo.processInfo.processName)")
        SpikeLog.shared.log("macOS=\(ProcessInfo.processInfo.operatingSystemVersionString)")
        SpikeLog.shared.log("log file=\(SpikeLog.shared.fileURL.path)")
        SpikeLog.shared.log("INSTRUCTIONS: grant System Audio Recording, play audio in any app, wait for PERMISSION CONFIRMED, then Add Channel and Churn.")
        if autoMode {
            SpikeLog.shared.log("AUTORUN enabled target=\(autoTargetBundle ?? "first audible app") second=\(autoSecondBundle ?? "any other audible app")")
        }

        prepareAudio()
        refreshApps()

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        probe?.destroy()
        probe = nil
        holdTransient?.destroy()
        holdTransient = nil
        removeAllChannels()
    }

    private func buildWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1020, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Boss Audio Spike"
        window.center()

        let content = NSView(frame: .zero)
        window.contentView = content

        let status = NSTextField(labelWithString: "starting…")
        status.translatesAutoresizingMaskIntoConstraints = false
        status.font = .systemFont(ofSize: 12, weight: .semibold)
        statusLabel = status

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let textView = NSTextView(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = textView
        logView = textView

        let buttons = NSStackView()
        buttons.translatesAutoresizingMaskIntoConstraints = false
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let actions: [(String, Selector)] = [
            ("Probe Permission", #selector(probePressed)),
            ("Refresh Apps", #selector(refreshPressed)),
            ("Add Channel (50%)", #selector(addPressed)),
            ("Churn 5s", #selector(churnPressed)),
            ("Remove All", #selector(removePressed)),
            ("Clear Log", #selector(clearPressed))
        ]
        for (title, action) in actions {
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
            buttons.addArrangedSubview(button)
        }

        content.addSubview(status)
        content.addSubview(scroll)
        content.addSubview(buttons)

        NSLayoutConstraint.activate([
            status.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -8),
            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            buttons.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -12),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            buttons.heightAnchor.constraint(equalToConstant: 28)
        ])

        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    private func appendLog(_ line: String) {
        guard let logView else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.textColor
        ]
        logView.textStorage?.append(NSAttributedString(string: line + "\n", attributes: attributes))
        logView.scrollToEndOfDocument(nil)
    }

    private func prepareAudio() {
        guard let device = defaultOutputDevice(), let uid = deviceUID(device) else {
            SpikeLog.shared.log("NO DEFAULT OUTPUT DEVICE — cannot run the spike")
            return
        }
        outputUID = uid
        outputName = deviceName(device) ?? uid
        SpikeLog.shared.log("default output: \(outputName) uid=\(uid) object=\(device)")
        ownProcessID = processObject(for: getpid())
        SpikeLog.shared.log("own process object: \(ownProcessID.map(String.init) ?? "nil")")
        startProbe()
    }

    private func startProbe() {
        probe?.destroy()
        probe = nil
        permissionConfirmed = false
        silenceWarned = false
        guard let outputUID else { return }

        guard let channel = AudioChannel(probeExcluding: ownProcessID, outputUID: outputUID) else {
            SpikeLog.shared.log("PROBE: creation failed")
            return
        }
        let status = channel.start()
        probe = channel
        probeStartedAt = Date()
        SpikeLog.shared.log(
            "PROBE: start=\(status) tap=\(channel.tapID) aggregate=\(channel.aggregateID) format=\(channel.formatDescription)"
        )
        if status != noErr {
            SpikeLog.shared.log("PROBE: AudioDeviceStart failed; permission may be denied")
        }
    }

    private func refreshApps() {
        let discovery = discoverApps()
        apps = discovery.apps
        for line in discovery.logLines {
            SpikeLog.shared.log(line)
        }
        SpikeLog.shared.log("audible apps: \(apps.filter(\.isAudible).count) / total \(apps.count)")
    }

    private func tick() {
        if let probe {
            if let layout = probe.state.takeLayoutDescription() {
                SpikeLog.shared.log("LAYOUT probe: \(layout)")
            }
            if !permissionConfirmed {
                let peak = probe.state.takeInputPeak()
                if peak > 0.0001 {
                    permissionConfirmed = true
                    SpikeLog.shared.log(String(format: "PERMISSION CONFIRMED: audio observed peak=%.4f", peak))
                    probe.destroy()
                    self.probe = nil
                    SpikeLog.shared.log("PROBE: stopped")
                } else if !silenceWarned, Date().timeIntervalSince(probeStartedAt) > 25 {
                    silenceWarned = true
                    SpikeLog.shared.log("PROBE: no audio after 25s. If you denied the prompt, this is the silent-failure mode; if not, play audio now.")
                }
            }
        }

        if autoMode, !autoStarted {
            tryStartAutoExperimentIfPossible()
        }

        for channel in channels {
            if let layout = channel.state.takeLayoutDescription() {
                SpikeLog.shared.log("LAYOUT \(channel.app?.name ?? "?"): \(layout)")
            }
            let gaps = channel.state.gaps()
            if let last = lastGapReport[ObjectIdentifier(channel)], gaps > last {
                SpikeLog.shared.log(
                    "CHANNEL \(channel.app?.name ?? "?"): gaps=\(gaps) (+\(gaps - last)) lastDeltaFrames=\(channel.state.lastGapFrames())"
                )
            }
            lastGapReport[ObjectIdentifier(channel)] = gaps
        }

        if !autoMode, Date().timeIntervalSince(lastLevelReport) > 2 {
            lastLevelReport = Date()
            for channel in channels {
                let inputPeak = channel.state.takeInputPeak()
                let outputPeak = channel.state.takeOutputPeak()
                if inputPeak > 0.0001 || outputPeak > 0.0001 {
                    SpikeLog.shared.log(
                        String(
                            format: "LEVEL \(channel.app?.name ?? "?"): in=%.4f out=%.4f gain=%.2f calls=%d",
                            inputPeak,
                            outputPeak,
                            channel.state.gain,
                            channel.state.calls()
                        )
                    )
                }
            }
        }

        updateStatus()
    }

    private func updateStatus() {
        let audible = apps.filter(\.isAudible).count
        statusLabel.stringValue = "permission: \(permissionConfirmed ? "CONFIRMED" : "pending")   channels: \(channels.count)   audible apps: \(audible)   output: \(outputName)"
    }

    private func tryStartAutoExperimentIfPossible() {
        guard permissionConfirmed, outputUID != nil else { return }
        guard Date().timeIntervalSince(lastAutoWaitLog) > 5 else { return }
        lastAutoWaitLog = Date()

        refreshApps()
        let ownBundle = Bundle.main.bundleIdentifier ?? ""
        let candidate = apps.first { app in
            app.isAudible
                && app.bundleID != ownBundle
                && (autoTargetBundle == nil || app.bundleID == autoTargetBundle)
        }
        guard let app = candidate else {
            logAudibleWait()
            return
        }

        if autoHoldSeconds > 0 {
            autoStarted = true
            runAutoExperiment(app, second: nil)
            return
        }

        var second: AudioApp?
        if let autoSecondBundle {
            second = apps.first {
                $0.isAudible && $0.bundleID == autoSecondBundle && $0.bundleID != app.bundleID
            }
            guard second != nil else {
                SpikeLog.shared.log("AUTO: waiting for second target \(autoSecondBundle)")
                logAudibleWait()
                return
            }
        } else {
            second = apps.first {
                $0.isAudible && $0.bundleID != app.bundleID && $0.bundleID != ownBundle
            }
        }

        autoStarted = true
        runAutoExperiment(app, second: second)
    }

    private func logAudibleWait() {
        let audible = apps.filter(\.isAudible).map { "\($0.name)[\($0.bundleID)]" }
        SpikeLog.shared.log("AUTO: waiting for an audible target. audible now: \(audible.isEmpty ? "none" : audible.joined(separator: ", "))")
    }

    private func makeAutoChannel(_ app: AudioApp, gain: Float) -> AudioChannel? {
        guard let outputUID else { return nil }
        guard let channel = AudioChannel(app: app, outputUID: outputUID, gain: gain) else {
            SpikeLog.shared.log("AUTO: channel creation failed for \(app.name)")
            return nil
        }
        let status = channel.start()
        SpikeLog.shared.log(
            "AUTO: \(app.name) start=\(status) tap=\(channel.tapID) aggregate=\(channel.aggregateID) processes=\(app.processObjectIDs.count) format=\(channel.formatDescription)"
        )
        guard status == noErr else {
            channel.destroy()
            return nil
        }
        channels.append(channel)
        return channel
    }

    private func runAutoExperiment(_ app: AudioApp, second: AudioApp?) {
        SpikeLog.shared.log("AUTO: target \(app.name) bundle=\(app.bundleID) processes=\(app.processObjectIDs.count)")
        guard let channel = makeAutoChannel(app, gain: autoHoldSeconds > 0 ? autoHoldGain : 0.5) else { return }

        if autoHoldSeconds > 0 {
            SpikeLog.shared.log(
                String(format: "AUTO HOLD: %@ at gain=%.2f for %.0fs", app.name, autoHoldGain, autoHoldSeconds)
            )
            if autoChurnInHold, let outputUID {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    SpikeLog.shared.log("HOLD CHURN START: creating second tap on the same app at gain 0")
                    self.holdTransient = AudioChannel(app: app, outputUID: outputUID, gain: 0)
                    let status = self.holdTransient?.start() ?? -1
                    SpikeLog.shared.log("HOLD CHURN: transient start=\(status)")
                    if status != noErr {
                        self.holdTransient?.destroy()
                        self.holdTransient = nil
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                    self.holdTransient?.destroy()
                    self.holdTransient = nil
                    SpikeLog.shared.log("HOLD CHURN END: transient destroyed")
                }
            }
            runHold(channel, remaining: Int(autoHoldSeconds))
            return
        }

        var other: AudioChannel?
        if let second {
            SpikeLog.shared.log("AUTO: second target \(second.name) bundle=\(second.bundleID) processes=\(second.processObjectIDs.count)")
            other = makeAutoChannel(second, gain: 0.25)
            if other == nil {
                SpikeLog.shared.log("AUTO: second channel failed; continuing with one channel")
            }
        }

        if let other {
            measureTwoPeaks(channel, other, seconds: 3) {
                self.runAutoChurn(channel, app: app, other: other)
            }
            return
        }

        measurePeaks(channel, label: "gain=0.50", seconds: 2.5) { input, output in
            self.logRatio(label: "gain=0.50", input: input, output: output, expected: 0.5)
            channel.setGain(0)
            self.measurePeaks(channel, label: "gain=0.00", seconds: 1.5) { input, output in
                self.logRatio(label: "gain=0.00", input: input, output: output, expected: 0)
                channel.setGain(1)
                self.measurePeaks(channel, label: "gain=1.00", seconds: 2.5) { input, output in
                    self.logRatio(label: "gain=1.00", input: input, output: output, expected: 1)
                    channel.setGain(0.5)
                    self.runAutoChurn(channel, app: app, other: nil)
                }
            }
        }
    }

    private func runHold(_ channel: AudioChannel, remaining: Int) {
        if remaining <= 0 {
            finishAutoExperiment(channel, other: nil)
            return
        }
        let input = channel.state.takeInputPeak()
        let output = channel.state.takeOutputPeak()
        SpikeLog.shared.log(
            String(
                format: "HOLD t=%ds gain=%.2f in=%.4f out=%.4f calls=%d gaps=%d",
                remaining,
                channel.state.gain,
                input,
                output,
                channel.state.calls(),
                channel.state.gaps()
            )
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            self.runHold(channel, remaining: remaining - 1)
        }
    }

    private func measureTwoPeaks(
        _ first: AudioChannel,
        _ second: AudioChannel,
        seconds: Double,
        then: @escaping () -> Void
    ) {
        for channel in [first, second] {
            _ = channel.state.takeInputPeak()
            _ = channel.state.takeOutputPeak()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            self.reportPeaks(first, label: "channel1 gain=0.50", expected: 0.5)
            self.reportPeaks(second, label: "channel2 gain=0.25", expected: 0.25)
            then()
        }
    }

    private func reportPeaks(_ channel: AudioChannel, label: String, expected: Float) {
        let input = channel.state.takeInputPeak()
        let output = channel.state.takeOutputPeak()
        SpikeLog.shared.log(String(format: "AUTO MEASURE %@: in=%.4f out=%.4f", label, input, output))
        logRatio(label: label, input: input, output: output, expected: expected)
    }

    private func measurePeaks(
        _ channel: AudioChannel,
        label: String,
        seconds: Double,
        then: @escaping (Float, Float) -> Void
    ) {
        _ = channel.state.takeInputPeak()
        _ = channel.state.takeOutputPeak()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            let input = channel.state.takeInputPeak()
            let output = channel.state.takeOutputPeak()
            SpikeLog.shared.log(String(format: "AUTO MEASURE %@: in=%.4f out=%.4f", label, input, output))
            then(input, output)
        }
    }

    private func logRatio(label: String, input: Float, output: Float, expected: Float) {
        guard input > 0.0005 else {
            SpikeLog.shared.log("AUTO RATIO \(label): NO INPUT (silence) — cannot verify gain")
            return
        }
        let ratio = output / input
        let verdict = abs(ratio - expected) < 0.15 ? "OK" : "MISMATCH"
        SpikeLog.shared.log(
            String(format: "AUTO RATIO %@: %.3f (expected %.2f) %@", label, ratio, expected, verdict)
        )
    }

    private func runAutoChurn(_ channel: AudioChannel, app: AudioApp, other: AudioChannel?) {
        guard let outputUID else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let firstBefore = channel.state.gaps()
            let secondBefore = other?.state.gaps() ?? 0
            SpikeLog.shared.log(
                "AUTO CHURN: baseline channel1 gaps=\(firstBefore) calls=\(channel.state.calls()) channel2 gaps=\(secondBefore) calls=\(other?.state.calls() ?? 0)"
            )
            guard let transient = AudioChannel(app: app, outputUID: outputUID, gain: 0) else {
                SpikeLog.shared.log("AUTO CHURN: transient creation failed")
                self.finishAutoExperiment(channel, other: other)
                return
            }
            let status = transient.start()
            SpikeLog.shared.log("AUTO CHURN: transient start=\(status) tap=\(transient.tapID)")
            guard status == noErr else {
                transient.destroy()
                SpikeLog.shared.log("AUTO CHURN: transient failed to start")
                self.finishAutoExperiment(channel, other: other)
                return
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let firstDuring = channel.state.gaps()
                let secondDuring = other?.state.gaps() ?? 0
                SpikeLog.shared.log(
                    "AUTO CHURN: 3s with transient channel1 gaps=\(firstDuring) (+\(firstDuring - firstBefore)) calls=\(channel.state.calls()) channel2 gaps=\(secondDuring) (+\(secondDuring - secondBefore)) calls=\(other?.state.calls() ?? 0)"
                )
                transient.destroy()
                SpikeLog.shared.log("AUTO CHURN: transient destroyed")

                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    let firstAfter = channel.state.gaps()
                    let secondAfter = other?.state.gaps() ?? 0
                    SpikeLog.shared.log(
                        "AUTO CHURN RESULT: channel1 before=\(firstBefore) after=\(firstAfter) delta=\(firstAfter - firstBefore); channel2 before=\(secondBefore) after=\(secondAfter) delta=\(secondAfter - secondBefore)"
                    )
                    self.finishAutoChurn(first: channel, other: other)
                }
            }
        }
    }

    private func finishAutoChurn(first: AudioChannel, other: AudioChannel?) {
        guard let other else {
            finishAutoExperiment(first, other: nil)
            return
        }

        let before = other.state.gaps()
        let callsBefore = other.state.calls()
        SpikeLog.shared.log("AUTO DESTROY: destroying channel1 while channel2 keeps playing")
        first.destroy()
        channels.removeAll { $0 === first }
        lastGapReport.removeValue(forKey: ObjectIdentifier(first))

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let after = other.state.gaps()
            let callsAfter = other.state.calls()
            SpikeLog.shared.log(
                "AUTO DESTROY RESULT: channel1 destroyed; channel2 gaps=\(after) (+\(after - before)) calls=\(callsBefore)->\(callsAfter)"
            )
            self.finishAutoExperiment(other, other: nil)
        }
    }

    private func finishAutoExperiment(_ channel: AudioChannel, other: AudioChannel?) {
        SpikeLog.shared.log(
            "AUTO: destroying channels; original audio should resume at full volume"
        )
        for audioChannel in [channel, other].compactMap({ $0 }) {
            audioChannel.destroy()
            channels.removeAll { $0 === audioChannel }
            lastGapReport.removeValue(forKey: ObjectIdentifier(audioChannel))
        }
        SpikeLog.shared.log("AUTO DONE")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            NSApp.terminate(nil)
        }
    }

    @objc private func probePressed() {
        SpikeLog.shared.log("RE-PROBE: restarting permission probe")
        startProbe()
    }

    @objc private func refreshPressed() {
        refreshApps()
    }

    @objc private func addPressed() {
        refreshApps()
        guard permissionConfirmed else {
            SpikeLog.shared.log("ADD refused: permission is not confirmed. Play audio during the probe first.")
            return
        }
        guard let outputUID else { return }

        let controlled = Set(channels.compactMap { $0.app?.bundleID })
        guard let app = apps.first(where: { $0.isAudible && !controlled.contains($0.bundleID) }) else {
            SpikeLog.shared.log("ADD: no un-controlled Audible app. Play audio in an app first.")
            return
        }

        guard let channel = AudioChannel(app: app, outputUID: outputUID, gain: 0.5) else {
            SpikeLog.shared.log("ADD: channel creation failed for \(app.name)")
            return
        }
        let status = channel.start()
        SpikeLog.shared.log(
            "CHANNEL \(app.name): start=\(status) tap=\(channel.tapID) aggregate=\(channel.aggregateID) processes=\(app.processObjectIDs.count) format=\(channel.formatDescription)"
        )
        if status == noErr {
            channels.append(channel)
            lastGapReport[ObjectIdentifier(channel)] = channel.state.gaps()
        } else {
            channel.destroy()
        }
    }

    @objc private func churnPressed() {
        guard permissionConfirmed, let outputUID else {
            SpikeLog.shared.log("CHURN: permission not confirmed")
            return
        }
        guard let channel = channels.first, let app = channel.app else {
            SpikeLog.shared.log("CHURN: add a channel first")
            return
        }

        let before = channel.state.gaps()
        SpikeLog.shared.log("CHURN: baseline gaps=\(before); creating transient channel for \(app.name) at gain 0")
        guard let transient = AudioChannel(app: app, outputUID: outputUID, gain: 0) else {
            SpikeLog.shared.log("CHURN: transient creation failed")
            return
        }
        let status = transient.start()
        SpikeLog.shared.log(
            "CHURN: transient start=\(status) tap=\(transient.tapID) aggregate=\(transient.aggregateID)"
        )

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let during = channel.state.gaps()
            SpikeLog.shared.log("CHURN: 1s with transient: gaps=\(during) (delta \(during - before))")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            transient.destroy()
            SpikeLog.shared.log("CHURN: transient destroyed")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let after = channel.state.gaps()
                SpikeLog.shared.log(
                    "CHURN RESULT: before=\(before) afterDestroy=\(after) totalDelta=\(after - before)"
                )
                SpikeLog.shared.log("CHURN: listen — did \(app.name) glitch or drop out?")
            }
        }
    }

    @objc private func removePressed() {
        removeAllChannels()
        SpikeLog.shared.log("REMOVE ALL: channels destroyed")
    }

    @objc private func clearPressed() {
        logView.string = ""
    }

    private func removeAllChannels() {
        for channel in channels {
            channel.destroy()
        }
        channels.removeAll()
        lastGapReport.removeAll()
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
