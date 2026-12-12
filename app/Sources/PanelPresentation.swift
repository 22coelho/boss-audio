import Foundation

/// Pure presentation strings shared by the panel and the menu-bar item.
enum PanelPresentation {
    /// The custom template star, used by both the panel header and the
    /// menu-bar item. A template asset lets macOS tint the item for light,
    /// dark and high-contrast menu bars.
    static let brandAssetName = "MenuBarStar"

    /// Paused keeps the same star and dims it instead of swapping to a second
    /// drawing. VoiceOver still supplies the explicit paused state.
    static func menuBarIconOpacity(isSuspended: Bool) -> Double {
        isSuspended ? 0.45 : 1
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

    /// Spelled-out percent for VoiceOver, which reads “40%” poorly. The state is
    /// always spoken, so an unmuted row is not merely a row with no “muted”.
    static func accessibilityValue(volume: Float, muted: Bool) -> String {
        let value = "\(percent(volume: volume)) percent"
        return "\(value), \(muted ? "muted" : "unmuted")"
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
