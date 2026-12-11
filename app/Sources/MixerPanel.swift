import AppKit
import SwiftUI

struct MixerPanel: View {
    let mixer: Mixer
    let launchAtLogin: LaunchAtLogin

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .background(WindowFocusConfigurator())
        .onAppear {
            launchAtLogin.refresh()
            PanelFocus.activate()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Boss Audio")
                    .font(.headline)
                Text("Per-app volume, no extra install")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var content: some View {
        if mixer.isPaused {
            paused
        } else if mixer.permission == .checking {
            // A Recovery retry keeps its reason until the outcome, but the
            // panel shows progress instead of a Try Again button that cannot
            // act. Stop Waiting then returns to the explanation.
            checking
        } else if let recovery = mixer.recovery {
            recoveryView(recovery)
        } else {
            switch mixer.permission {
            case .needsPermission:
                needsPermission
            case .checking:
                checking
            case .confirmed:
                confirmed
            case .notVerified:
                notVerified
            case .noOutputDevice:
                noOutputDevice
            }
        }
    }

    /// A Recovery paused the Mixer after the audio environment changed. No Tap
    /// is alive, so every App is already playing directly; this screen says so
    /// before explaining what went wrong.
    private func recoveryView(_ reason: RecoveryReason) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Mixer paused", systemImage: "pause.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)

            explanation("Boss Audio handed every app back to direct playback, so nothing is stuck silent.")

            switch reason {
            case .accessUnconfirmed:
                explanation(
                    "The audio output changed and Boss Audio couldn't confirm System Audio Recording access. Access may have been revoked, or nothing was playing at that moment."
                )

                Text(
                    "Play audio in another app and choose Try Again. If it still can't hear audio, open System Settings › Privacy & Security › Screen & System Audio Recording and turn on Boss Audio."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    tryAgainButton

                    Button("Open System Settings") {
                        SystemSettings.openAudioRecording()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens the system audio recording privacy pane")
                }

            case .audioUnavailable:
                explanation(
                    "Boss Audio couldn't reconnect to the audio output after it changed. Connect an output device or choose one in System Settings › Sound."
                )

                tryAgainButton
            }
        }
    }

    private func explanation(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var tryAgainButton: some View {
        Button("Try Again") {
            mixer.verifyPermission()
        }
        .buttonStyle(.borderedProminent)
    }

    /// Paused is its own screen: no Tap exists, so every App is playing
    /// directly and there is nothing to show a meter for.
    private var paused: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Paused", systemImage: "pause.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            Text("Every app is playing directly. Boss Audio is not reading or changing any audio.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if mixer.permission != .confirmed {
                Text("Resume checks System Audio Recording access first.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button("Resume") {
                mixer.resume()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHint("Rebuilds every channel at its saved volume")
        }
    }

    private var needsPermission: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Allow Boss Audio to hear your audio")
                .font(.subheadline.weight(.semibold))

            Text(
                "macOS asks for System Audio Recording access so Boss Audio can copy each app's audio, apply its volume, and play it back. Audio is processed only on this Mac and is never recorded or sent anywhere."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Text("Boss Audio confirms access only after it hears real audio. Nothing is changed before then.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Allow System Audio Access") {
                mixer.verifyPermission()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHint("Opens the macOS permission prompt")
        }
    }

    private var checking: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Waiting for audio")
                    .font(.subheadline.weight(.semibold))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Waiting for audio")

            Text(
                "Play something in another app. If macOS shows a permission prompt, choose Allow. Boss Audio confirms as soon as it hears audio."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Button("Stop Waiting") {
                mixer.stopVerification()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityHint("Shows what to do if the permission was denied")
        }
    }

    private var confirmed: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Permission confirmed", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)

            if mixer.channelRows.isEmpty {
                Text("Play audio in another app and it will appear here with its own volume.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(mixer.channelRows) { row in
                        channelRow(row)
                    }
                }
                .focusSection()
            }

            masterControls

            HStack(spacing: 8) {
                Button("Pause") {
                    mixer.pause()
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Restores every app's direct audio until you resume")

                Button("Check Again") {
                    mixer.verifyPermission()
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Checks that System Audio Recording access still works")
            }
            .focusSection()
        }
    }

    private func channelRow(_ row: ChannelRow) -> some View {
        HStack(spacing: 10) {
            appIcon(row)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(row.name)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(row.isMuted ? .secondary : .primary)
                        .lineLimit(1)
                        // One announcement carries the app, its Volume and its
                        // mute state, so a muted row never reads as merely quiet.
                        .accessibilityLabel(
                            PanelPresentation.channelAccessibilityLabel(
                                name: row.name,
                                volume: row.volume,
                                muted: row.isMuted
                            )
                        )

                    Spacer(minLength: 6)

                    volumeBadge(row)

                    muteButton(isMuted: row.isMuted, name: row.name) {
                        mixer.setMuted(!row.isMuted, for: row.id)
                    }
                }

                levelMeter(row)

                Slider(
                    value: Binding(
                        get: {
                            Double(mixer.channelRows.first(where: { $0.id == row.id })?.volume ?? row.volume)
                        },
                        set: { mixer.setVolume(Float($0), for: row.id) }
                    ),
                    in: 0...1
                )
                .controlSize(.small)
                .accessibilityLabel("Volume for \(row.name)")
                .accessibilityValue(
                    PanelPresentation.accessibilityValue(
                        volume: row.volume,
                        muted: row.isMuted
                    )
                )
                .accessibilityHint("Adjusts only \(row.name)'s audio")
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(row.isMuted ? Color.orange.opacity(0.10) : Color.secondary.opacity(0.10))
        )
        .accessibilityElement(children: .contain)
    }

    /// The visible Volume reading. A muted row says “Muted” in words and in a
    /// capsule as well as the orange tint, so the state survives greyscale,
    /// colour blindness and a quick glance.
    private func volumeBadge(_ row: ChannelRow) -> some View {
        Text(PanelPresentation.volumeLabel(volume: row.volume, muted: row.isMuted))
            .font(.caption.monospacedDigit())
            .foregroundStyle(row.isMuted ? .orange : .secondary)
            .padding(.horizontal, row.isMuted ? 6 : 0)
            .padding(.vertical, row.isMuted ? 2 : 0)
            .background(
                Capsule()
                    .fill(Color.orange.opacity(row.isMuted ? 0.18 : 0))
            )
            .accessibilityHidden(true)
    }

    /// A live meter of that Channel's output. Mute takes it to zero because the
    /// meter is measured after gain, so a silent app never looks active.
    private func levelMeter(_ row: ChannelRow) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.15))

                Capsule()
                    .fill(row.isMuted ? Color.secondary : Color.accentColor)
                    .frame(width: geometry.size.width * meterFraction(row.meterLevel))
            }
        }
        .frame(height: 4)
        .animation(.linear(duration: 0.06), value: row.meterLevel)
        .accessibilityHidden(true)
    }

    private var masterControls: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Text("Master")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(mixer.masterMuted ? .secondary : .primary)
                    .accessibilityLabel("Master")
                    .accessibilityValue(
                        PanelPresentation.accessibilityValue(
                            volume: mixer.masterVolume,
                            muted: mixer.masterMuted
                        )
                    )

                Spacer(minLength: 6)

                Text(
                    PanelPresentation.volumeLabel(
                        volume: mixer.masterVolume,
                        muted: mixer.masterMuted
                    )
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(mixer.masterMuted ? .orange : .secondary)
                .accessibilityHidden(true)

                muteButton(isMuted: mixer.masterMuted, name: "Master") {
                    mixer.setMasterMuted(!mixer.masterMuted)
                }
            }

            Slider(
                value: Binding(
                    get: { Double(mixer.masterVolume) },
                    set: { mixer.setMasterVolume(Float($0)) }
                ),
                in: 0...1
            )
            .controlSize(.small)
            .accessibilityLabel("Master volume")
            .accessibilityValue(
                PanelPresentation.accessibilityValue(
                    volume: mixer.masterVolume,
                    muted: mixer.masterMuted
                )
            )
            .accessibilityHint("Adjusts every app together, separately from macOS System Volume")
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.accentColor.opacity(0.08))
        )
        .accessibilityElement(children: .contain)
        .focusSection()
    }

    private func muteButton(
        isMuted: Bool,
        name: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(
                    Circle()
                        .fill(Color.secondary.opacity(isMuted ? 0.20 : 0.08))
                )
        }
        .buttonStyle(.plain)
        .foregroundStyle(isMuted ? Color.orange : Color.secondary)
        .accessibilityLabel(isMuted ? "Unmute \(name)" : "Mute \(name)")
    }

    private func meterFraction(_ meterLevel: Float) -> CGFloat {
        // A square root makes quiet material visible without hiding loud peaks.
        CGFloat(sqrt(min(1, max(0, meterLevel))))
    }

    @ViewBuilder
    private func appIcon(_ row: ChannelRow) -> some View {
        Group {
            if let icon = row.icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: "app.fill")
                    .resizable()
                    .scaledToFit()
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }

    private var notVerified: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Couldn't confirm access", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)

            Text(
                "Boss Audio couldn't complete the check. Either nothing was playing, System Audio Recording access isn't granted, or the audio system was unavailable. Your audio was not changed."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Text(
                "Play audio in another app and choose Try Again. If it still can't hear audio, open System Settings › Privacy & Security › Screen & System Audio Recording and turn on Boss Audio."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Try Again") {
                    mixer.verifyPermission()
                }
                .buttonStyle(.borderedProminent)

                Button("Open System Settings") {
                    SystemSettings.openAudioRecording()
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Opens the system audio recording privacy pane")
            }
        }
    }

    private var noOutputDevice: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("No audio output device", systemImage: "speaker.slash.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)

            Text(
                "Boss Audio couldn't find an output device. Connect one or choose one in System Settings › Sound, then try again."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Button("Try Again") {
                mixer.verifyPermission()
            }
            .buttonStyle(.bordered)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            launchAtLoginControl

            HStack(alignment: .center, spacing: 8) {
                Text("Audio stays on this Mac.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Spacer()

                Button("Quit Boss Audio") {
                    mixer.shutdown()
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .focusSection()
    }

    private var launchAtLoginControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(
                "Launch at Login",
                isOn: Binding(
                    get: { launchAtLogin.isOn },
                    set: { launchAtLogin.setEnabled($0) }
                )
            )
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(launchAtLogin.isUnavailable)
            .accessibilityHint("Starts Boss Audio when you log in")

            if launchAtLogin.needsApproval {
                HStack(spacing: 6) {
                    Text("Approve Boss Audio in Login Items.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Button("Open Login Items") {
                        launchAtLogin.openSystemSettings()
                    }
                    .buttonStyle(.link)
                    .font(.caption2)
                    .accessibilityHint("Opens Login Items in System Settings")
                }
            } else if launchAtLogin.isUnavailable {
                Text("Launch at Login isn't available for this copy of Boss Audio.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let error = launchAtLogin.lastError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A `MenuBarExtra` panel in an accessory app is not always the key window,
/// which leaves its native controls unable to take keyboard focus. Activating
/// the app and keying the panel on every open makes Tab, Space, Return and the
/// arrow keys work without a second click.
private enum PanelFocus {
    static func activate() {
        NSApp.activate()
        DispatchQueue.main.async {
            guard let window = NSApp.windows.first(where: {
                $0.isVisible && $0.canBecomeKey
            }) else { return }
            acceptKeyFocus(window)
            window.makeKey()
        }
    }

    /// A `MenuBarExtra` panel defaults to taking key focus only when it needs
    /// one, which can leave the previous app holding the keyboard.
    static func acceptKeyFocus(_ window: NSWindow?) {
        (window as? NSPanel)?.becomesKeyOnlyIfNeeded = false
    }
}

/// The panel accepts key focus even though it has no text field. Without this,
/// clicking the menu-bar item can leave focus with the previous app, so the
/// first Tab does nothing.
private struct WindowFocusConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            PanelFocus.acceptKeyFocus(view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
