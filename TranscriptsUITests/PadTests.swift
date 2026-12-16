import XCTest

/// The iPad's own layout: the sidebar, lists with the meeting beside them, and the live transcript as a sheet.
final class PadTests: AppTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad layout")
    }

    override func setUp() {
        super.setUp()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testMeetingsListWithTheMeetingBeside() {
        launch()
        wait(element("record"))
        wait(element("meeting-m-sync"))
        snapshot("iPad, meetings")
        element("meeting-m-sync").tap()
        wait(element("voices.name"))
        snapshot("iPad, meeting")
    }

    func testPeopleWithThePersonBeside() {
        launch(["-mobile.tab", "people"])
        scrollTo(element("person-p-anna"))
        element("person-p-anna").tap()
        wait(element("person.name"))
        snapshot("iPad, people")
    }

    func testTheLiveTranscriptOpensAsASheet() {
        launch()
        element("record").tap()
        wait(element("live.stop"))
        snapshot("iPad, recording")
        app.segmentedControls.buttons["Bisher"].tap()
        snapshot("iPad, recording, so far")
        element("live.close").tap()
        wait(element("live.open"))
        snapshot("iPad, recording in the sidebar")
        element("record.stop").tap()
        wait(element("record"))
    }

    func testPortraitShowsTheSameScreens() {
        XCUIDevice.shared.orientation = .portrait
        launch()
        wait(element("meeting-m-sync"))
        snapshot("iPad portrait, meetings")
        element("meeting-m-sync").tap()
        wait(element("voices.name"))
        snapshot("iPad portrait, meeting")
    }

    func testSettings() {
        launch()
        element("settings").tap()
        wait(element("settings.general"))
        element("settings.general").tap()
        snapshot("iPad, settings")
    }
}
