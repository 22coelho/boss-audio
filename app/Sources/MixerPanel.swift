import AppKit
import SwiftUI

struct MixerPanel: View {
    let mixer: Mixer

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
    }

    @ViewBuilder
    private var content: some View {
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
        VStack(alignment: .leading, spacing: 10) {
            Label("Permission confirmed", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)

            Text("Boss Audio heard your audio and can adjust each app. Nothing was changed during this check.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Turned access off in System Settings? Use Check Again to catch it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Check Again") {
                mixer.verifyPermission()
            }
            .buttonStyle(.bordered)
            .accessibilityHint("Checks that System Audio Recording access still works")
        }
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
}
