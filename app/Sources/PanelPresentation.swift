import Foundation

/// Pure presentation strings shared by the panel and the menu-bar item.
enum PanelPresentation {
    static func menuBarSymbolName(isSuspended: Bool) -> String {
        isSuspended ? "waveform.slash" : "waveform"
    }

    static func menuBarAccessibilityLabel(isSuspended: Bool) -> String {
        isSuspended ? "Boss Audio, paused" : "Boss Audio"
    }

    /// The integer percentage both the row and VoiceOver read. Clamped so a
    /// stray value can never render as “-3%” or “140%”.
    static func percent(volume: Float) -> Int {
        let clamped = min(1, max(0, volume))
        return Int((clamped * 100).rounded())
    }

    /// The visible row label. A muted row says “Muted” in words, so the state
    /// does not depend on the orange tint alone.
    static func volumeLabel(volume: Float, muted: Bool) -> String {
        let value = "\(percent(volume: volume))%"
        return muted ? "Muted · \(value)" : value
    }

    /// Spelled-out percent for VoiceOver, which reads “40%” poorly.
    static func accessibilityValue(volume: Float, muted: Bool) -> String {
        let value = "\(percent(volume: volume)) percent"
        return muted ? "\(value), muted" : value
    }

    /// The one announcement that carries an app, its Volume and its mute state.
    static func channelAccessibilityLabel(
        name: String,
        volume: Float,
        muted: Bool
    ) -> String {
        "\(name), \(accessibilityValue(volume: volume, muted: muted))"
    }
}