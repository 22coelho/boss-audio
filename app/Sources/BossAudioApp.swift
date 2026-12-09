import AppKit
import SwiftUI

@main
struct BossAudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var mixer = Mixer(backend: CoreAudioBackend())

    var body: some Scene {
        MenuBarExtra {
            MixerPanel(mixer: mixer)
        } label: {
            Image(systemName: "speaker.wave.2.fill")
                .accessibilityLabel("Boss Audio")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // LSUIElement hides the Dock icon and app menu. Setting the policy here
        // keeps that true even if the bundle is launched in an unusual way.
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
