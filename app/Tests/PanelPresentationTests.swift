import XCTest

final class PanelPresentationTests: XCTestCase {
    func testPausedMenuBarIconIsDimmedAndAnnounced() {
        XCTAssertEqual(PanelPresentation.brandAssetName, "MenuBarStar")
        XCTAssertEqual(
            PanelPresentation.menuBarIconOpacity(isSuspended: false),
            1
        )
        XCTAssertEqual(
            PanelPresentation.menuBarIconOpacity(isSuspended: true),
            0.45,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            PanelPresentation.menuBarAccessibilityLabel(isSuspended: false),
            "Boss Audio"
        )
        XCTAssertEqual(
            PanelPresentation.menuBarAccessibilityLabel(isSuspended: true),
            "Boss Audio, paused"
        )
    }

    func testVolumeLabelSpellsOutMuteInsteadOfRelyingOnColour() {
        XCTAssertEqual(PanelPresentation.volumeLabel(volume: 0.4, muted: false), "40%")
        XCTAssertEqual(PanelPresentation.volumeLabel(volume: 0.4, muted: true), "Muted · 40%")
    }

    func testVoiceOverValuesNameVolumeAndMute() {
        XCTAssertEqual(
            PanelPresentation.accessibilityValue(volume: 0.4, muted: false),
            "40 percent, unmuted"
        )
        XCTAssertEqual(
            PanelPresentation.accessibilityValue(volume: 0.4, muted: true),
            "40 percent, muted"
        )
        XCTAssertEqual(
            PanelPresentation.channelAccessibilityLabel(
                name: "Slack",
                volume: 0.4,
                muted: true
            ),
            "Slack, 40 percent, muted"
        )
        XCTAssertEqual(
            PanelPresentation.channelAccessibilityLabel(
                name: "Slack",
                volume: 0.4,
                muted: false
            ),
            "Slack, 40 percent, unmuted"
        )
    }

    func testDisplayedPercentClampsAndRounds() {
        XCTAssertEqual(PanelPresentation.percent(volume: 1.4), 100)
        XCTAssertEqual(PanelPresentation.percent(volume: -0.2), 0)
        XCTAssertEqual(PanelPresentation.percent(volume: 0.125), 13)
    }
}
