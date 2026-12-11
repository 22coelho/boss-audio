import AppKit
import SwiftUI

@main
struct BossAudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var mixer: Mixer
    @State private var launchAtLogin: LaunchAtLogin

    init() {
        // Read-only discovery snapshot for debugging and retrospective checks.
        // This path creates no taps and needs no permission.
        if CommandLine.arguments.contains("--dump-audio-processes") {
            AudioDiscovery.printDiagnostics()
            exit(0)
        }

        let mixer = Mixer(backend: CoreAudioBackend())
        _mixer = State(initialValue: mixer)
        // Reading `SMAppService.mainApp.status` never registers the app, so a
        // fresh install still defaults to off.
        _launchAtLogin = State(initialValue: LaunchAtLogin())

        // `--verify` runs the permission check without opening the panel, so a
        // headless launch can exercise the tap path.
        if CommandLine.arguments.contains("--verify") {
            DispatchQueue.main.async {
                mixer.verifyPermission()
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MixerPanel(mixer: mixer, launchAtLogin: launchAtLogin)
        } label: {
            // A template symbol keeps the item visible in either menu-bar
            // appearance; the slashed waveform is the unmistakable paused
            // state.
            Image(
                systemName: PanelPresentation.menuBarSymbolName(
                    isSuspended: mixer.isSuspended
                )
            )
            .symbolRenderingMode(.monochrome)
            .help(
                PanelPresentation.menuBarAccessibilityLabel(
                    isSuspended: mixer.isSuspended
                )
            )
            .accessibilityLabel(
                PanelPresentation.menuBarAccessibilityLabel(
                    isSuspended: mixer.isSuspended
                )
            )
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
