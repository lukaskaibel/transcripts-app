import XCTest

/// Every screen of the iPhone app, on the made-up meetings of the demo mode.
final class PhoneTests: AppTestCase {
    override func setUpWithError() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone layout")
    }

    // MARK: Today and the meetings

    func testTodayShowsTheDayPlanAndEveryMeeting() {
        launch()
        wait(app.navigationBars["Heute"])
        wait(element("meeting-m-sync"))
        XCTAssertTrue(element("meeting-m-sync").label.contains("Weekly Produkt-Sync"), element("meeting-m-sync").label)
        XCTAssertTrue(element("meeting-m-sync").label.contains("Neue Zusammenfassung"), element("meeting-m-sync").label)
        wait(element("record"))
        snapshot("Today")

        element("agenda.tomorrow").tap()
        wait(element("planned-e-daily"))
        wait(element("planned-e-hoffmann"))
        snapshot("Today, tomorrow unfolded")
    }

    /// The meeting that starts in a few minutes stands in a box of its own, with the button to record it.
    func testTheNextMeetingIsTheOneToTap() {
        launch(["-demo.soon", "4"])
        wait(element("spotlight.record"))
        snapshot("Today, about to start")
        element("spotlight.record").tap()
        wait(element("live.stop"))
        element("live.stop").tap()
    }

    func testAMeetingShowsSummaryVoicesAndTranscript() {
        launch()
        element("meeting-m-sync").tap()
        wait(element("voices.name"))
        snapshot("Meeting")
        app.swipeUp(velocity: .slow)
        snapshot("Meeting, tasks")
        app.swipeUp(velocity: .fast)
        // The transcript follows the summary on the same page.
        scrollTo(labelled("Sprecher 4", type: .button), maxSwipes: 30)
        snapshot("Meeting, transcript")
        element("meeting.more").tap()
        wait(button("Umbenennen …"))
        snapshot("Meeting, menu")
    }

    func testTheCirclesListEveryoneWhoSpoke() {
        launch()
        element("meeting-m-sync").tap()
        wait(element("meeting.bubbles"))
        element("meeting.bubbles").tap()
        wait(element("voices.close"))
        snapshot("Everyone who spoke")
        // Lines that may not be the speaker's lead to the question about them.
        let review = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "voices.review.")).firstMatch
        wait(review)
        review.tap()
        wait(element("review.yes"))
        snapshot("Lines in doubt")
        element("voices.back").tap()
        waitGone(element("review.yes"))
    }

    func testAPlannedMeetingOffersToRecordIt() {
        launch()
        element("agenda.tomorrow").tap()
        element("planned-e-hoffmann").tap()
        wait(button("Aufnehmen"))
        snapshot("Upcoming meeting")
    }

    func testTheSummaryGoesThroughTheTopicsAndCopiesTheTasks() {
        launch()
        element("meeting-m-sync").tap()
        let copy = element("summary.tasks.copy")
        scrollTo(copy)
        copy.tap()
        wait(labelled("Aufgaben kopiert"))
        // Every part has its own button on the phone, where there is no pointer to show it; the topics come last.
        wait(element("summary.decisions.copy"))
        let topics = element("summary.topics.copy")
        scrollTo(topics)
        wait(labelled("Sync-Engine und Excel-Export"))
        snapshot("Meeting, topics")
    }

    func testAMeetingCanBeRenamed() {
        launch()
        element("meeting-m-sync").tap()
        element("meeting.more").tap()
        button("Umbenennen …").tap()
        let alert = app.alerts.firstMatch
        wait(alert)
        // The field has the keyboard, with the cursor after the title.
        let field = alert.textFields.firstMatch
        wait(field)
        field.typeText(" 2")
        alert.buttons["Sichern"].tap()
        waitGone(alert)
        wait(labelled("Weekly Produkt-Sync 2"))
    }

    func testAVoiceGetsANameFromTheTranscript() {
        launch()
        element("meeting-m-sync").tap()
        // A voice without a name keeps its label; a tap asks who said the passage, and leads to naming the voice.
        let speaker = labelled("Sprecher 4", type: .button)
        scrollTo(speaker, maxSwipes: 30)
        speaker.tap()
        wait(element("passage.other"))
        snapshot("Who said a passage")
        element("passage.voice").tap()
        wait(labelled("Ist das Jonas Weber?"))
        snapshot("Naming from the transcript")
        element("naming.other").tap()
        wait(element("person.search"))
        snapshot("Picking a person")
        element("person.Jonas Weber").tap()
        waitGone(labelled("Sprecher 4", type: .button))
    }

    func testVoicesAreNamedOneAfterAnother() {
        launch()
        element("meeting-m-sync").tap()
        element("voices.name").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        wait(labelled("Ist das Jonas Weber?"))
        snapshot("Naming a voice")
        element("naming.yes").tap()
        waitGone(labelled("Ist das Jonas Weber?"))
        wait(element("naming.other"))
        snapshot("Naming the next voice")
    }

    // MARK: Recording

    func testRecordingRunsBehindTheTabsAndStops() {
        launch()
        element("record").tap()
        wait(element("live.stop"))
        wait(labelled("Sprint Planning 43"))
        snapshot("Recording")
        element("live.mark").tap()
        element("live.pause").tap()
        waitForLabel(element("live.pause"), containing: "Fortsetzen")
        snapshot("Recording, paused")
        app.segmentedControls.buttons["Bisher"].tap()
        snapshot("Recording, so far")
        element("live.close").tap()
        wait(element("live.open"))
        snapshot("Recording behind the tabs")
        element("live.open").tap()
        wait(element("live.stop"))
        element("live.stop").tap()
        wait(element("record"))
        snapshot("Recording stopped")
    }

    /// The recording shows outside the app: in the Dynamic Island and on the Lock Screen, with buttons that work.
    func testRecordingShowsInTheDynamicIsland() {
        launch()
        element("record").tap()
        wait(element("live.stop"))
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // The system draws the Live Activity in its own language, whatever the app's.
        func button(_ names: String...) -> XCUIElement {
            springboard.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
        }
        Thread.sleep(forTimeInterval: 3)
        snapshot("Dynamic Island")

        // A long press opens it.
        let island = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 22))
        island.press(forDuration: 1.2)
        let pause = button("Pause")
        XCTAssertTrue(pause.waitForExistence(timeout: 5), "No pause button in the island")
        snapshot("Dynamic Island, expanded")
        pause.tap()
        Thread.sleep(forTimeInterval: 2)
        snapshot("Dynamic Island, paused")
        island.press(forDuration: 1.2)
        let resume = button("Weiter", "Resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 5), "The recording didn't pause")
        snapshot("Dynamic Island, paused, expanded")
        resume.tap()
        Thread.sleep(forTimeInterval: 1)

        // The Lock Screen's view, as Notification Center shows it.
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0)).withOffset(CGVector(dx: 0, dy: 4))
        top.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.7)))
        let stop = button("Beenden", "Stop")
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "No recording on the Lock Screen")
        snapshot("Lock Screen")
        stop.tap()
        Thread.sleep(forTimeInterval: 1.5)
        snapshot("Lock Screen, stopped")
        XCUIDevice.shared.press(.home)

        // Stopped in the app too.
        app.activate()
        wait(element("record"))
        XCTAssertFalse(element("live.stop").exists)
        snapshot("Recording stopped from the island")
    }

    // MARK: People

    func testPeopleShowVoicesAndAPerson() {
        launch(["-mobile.tab", "people"])
        wait(app.navigationBars["Personen"])
        wait(element("people.nameAll"))
        snapshot("People")
        scrollTo(element("person-p-anna"))
        snapshot("People, known")
        element("person-p-anna").tap()
        wait(element("person.name"))
        snapshot("Person")
        element("person.more").tap()
        button("Stimmproben …").tap()
        wait(element("voices.close"))
        snapshot("Person, voice")
    }

    func testACircleOnTheVoiceMapGoesCloserToThePerson() {
        launch(["-mobile.tab", "people"])
        wait(element("people.map"))
        let anna = element("people.map").buttons["Anna Berger"]
        wait(anna)
        XCTAssertTrue(anna.isHittable)
        anna.tap()
        // Closer first, with a few words; the rest is one tap further.
        wait(element("glance.open"))
        snapshot("People, closer")
        element("glance.open").tap()
        wait(element("person.name"))
        XCTAssertEqual(element("person.name").value as? String, "Anna Berger")
    }

    func testSearchFindsMeetingsAndLines() {
        launch(["-mobile.tab", "search"])
        let field = app.searchFields.firstMatch
        wait(field)
        snapshot("Search")
        field.tap()
        field.typeText("Release")
        wait(labelled("Im Transkript"))
        snapshot("Search, results")
    }

    func testSettingsHaveEveryPage() {
        launch()
        element("settings").tap()
        wait(element("settings.general"))
        snapshot("Settings")
        for page in ["general", "meetings", "recognition", "summary"] {
            element("settings.\(page)").tap()
            Thread.sleep(forTimeInterval: 0.6)
            snapshot("Settings, \(page)")
            goBack()
        }
        element("settings.done").tap()
    }

    func testOnboarding() {
        launch(["-demo.onboarding", "YES"])
        wait(element("onboarding.name"))
        snapshot("Onboarding")
    }
}
