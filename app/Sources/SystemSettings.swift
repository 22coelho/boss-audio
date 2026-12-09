import AppKit
import Foundation

enum SystemSettings {
    /// macOS 26 exposes a system-audio-only list in the privacy pane.
    static let audioRecordingURL = URL(
        string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AudioCapture"
    )!

    /// Older builds used a different extension and anchor.
    private static let fallbackURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    )!

    static func openAudioRecording() {
        if !NSWorkspace.shared.open(audioRecordingURL) {
            NSWorkspace.shared.open(fallbackURL)
        }
    }
}
