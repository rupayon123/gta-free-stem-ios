import UIKit
import XCTest

/// Real installed app and reviewed bundle; run only on the disposable named QA simulator.
@MainActor
final class HighSchoolJourneys: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.rupayonhaldar.gtafreestem")
    override func setUpWithError() throws { continueAfterFailure = false }
    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    private func reveal(_ item: XCUIElement, in application: XCUIApplication? = nil, swipeX: CGFloat = 0.5, preferDownWhenMissing: Bool = false) {
        let surface = application ?? app
        for step in 0..<16 {
            let bounds = surface.frame
            let navigation = surface.navigationBars.firstMatch
            let top = navigation.exists ? max(bounds.minY + 40, navigation.frame.maxY) : bounds.minY + 80
            var bottom = bounds.maxY - 40
            let keyboard = surface.keyboards.firstMatch
            if keyboard.exists { bottom = min(bottom, keyboard.frame.minY) }
            let identifier = item.exists ? item.identifier : ""
            let choicesOpen = surface.descendants(matching: .any).matching(identifier: "navigation-choices").firstMatch.exists
            let isFooter = identifier.hasPrefix("tab-") && !choicesOpen
            let isNavigationControl = !identifier.isEmpty && surface.navigationBars.descendants(matching: .any)
                .matching(identifier: identifier).firstMatch.exists
            if application == nil && !isFooter && !choicesOpen {
                let footer = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-'")).firstMatch
                if footer.exists && footer.isHittable { bottom = min(bottom, footer.frame.minY) }
            }
            let frame = item.exists ? item.frame : .zero
            // XCTest previously called an offscreen guide button at y910..959 hittable,
            // then tapped y934 below the actual footer (y839..914), in the Home gesture area.
            // Require its centre in the observed content viewport before accepting a hit.
            if item.exists && item.isHittable && (isFooter || isNavigationControl || (frame.midY >= top && frame.midY < bottom)) { return }
            let swipeUp = frame.height > 0 ? frame.midY >= (top + bottom) / 2 : (!preferDownWhenMissing && step < 8)
            let height = max(80, bottom - top)
            let origin = surface.coordinate(withNormalizedOffset: .zero)
            let high = origin.withOffset(CGVector(dx: bounds.width * swipeX, dy: top - bounds.minY + height * 0.2))
            let low = origin.withOffset(CGVector(dx: bounds.width * swipeX, dy: top - bounds.minY + height * 0.8))
            if swipeUp { low.press(forDuration: 0.05, thenDragTo: high) }
            else { high.press(forDuration: 0.05, thenDragTo: low) }
        }
        let snapshot = XCTAttachment(screenshot: surface.screenshot()); snapshot.name = "unreachable-control"; snapshot.lifetime = .keepAlways; add(snapshot)
        let hierarchy = XCTAttachment(string: surface.debugDescription); hierarchy.name = "unreachable-control-hierarchy"; hierarchy.lifetime = .keepAlways; add(hierarchy)
        XCTFail("The requested control did not enter the observed content viewport after bounded scrolling.")
    }
    private func tap(_ id: String) {
        if id.hasPrefix("tab-") && id != "tab-navigation-menu" {
            let menu = element("tab-navigation-menu")
            if menu.exists && menu.isHittable { menu.tap() }
        }
        let item = element(id)
        reveal(item)
        XCTAssertTrue(item.waitForExistence(timeout: 5), id)
        XCTAssertTrue(item.isHittable, id); item.tap()
    }
    private func launchSchool() {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_CA"]
        app.launch()
        // The shell and its footer can appear after launch returns. Wait for an
        // actual navigation control before deciding which footer is active.
        let footerControl = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-")).firstMatch
        XCTAssertTrue(footerControl.waitForExistence(timeout: 15))
        reveal(footerControl)
        XCTAssertTrue(footerControl.isHittable)
        tap("tab-highSchool")
        // Lazy pathway cards enter the accessibility tree as the user scrolls,
        // especially at the largest system text size.
        let firstPathway = element("school-pathway-volunteer")
        reveal(firstPathway)
        XCTAssertTrue(firstPathway.waitForExistence(timeout: 15))
    }
    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }
    private func back() {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(button.waitForExistence(timeout: 5)); button.tap()
    }
    private func choose(_ id: String, _ value: String) {
        tap(id)
        let choice = app.buttons.matching(NSPredicate(format: "label == %@", value)).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), value); choice.tap()
    }
    func test22LiveSearchFiltersAndClearsWithoutSubmitting() {
        app.launchArguments = ["-frontend-layout-review", "-review-screen", "home",
                               "-review-language", "en", "-screenshot-mode"]
        app.launch()
        capture("home")
        tap("tab-browse")
        let solarRobot = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Details: Sample: Build a Solar Robot")).firstMatch
        let familyStudio = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Details: Sample: Family Space Design Studio")).firstMatch
        XCTAssertTrue(solarRobot.waitForExistence(timeout: 15))
        capture("browse")
        let query = app.textFields["browse-query"]
        XCTAssertTrue(query.isHittable)
        query.tap()
        query.typeText("no matching activity 7902")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: solarRobot)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 7), .completed)
        capture("search-no-results")
        app.buttons["browse-query-clear"].tap()
        XCTAssertTrue(solarRobot.waitForExistence(timeout: 10))
        XCTAssertTrue(familyStudio.exists)
        tap("browse-filters")
        for id in ["filter-city", "filter-age", "filter-activity"] {
            let basic = element(id)
            XCTAssertTrue(basic.waitForExistence(timeout: 5) && basic.isHittable, id)
        }
        for id in ["filter-query", "filter-program-source"] {
            let advanced = element(id)
            XCTAssertFalse(advanced.exists && advanced.isHittable, id)
        }
        let supportSwitches = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'support-filter-'"))
        XCTAssertTrue(supportSwitches.allElementsBoundByIndex.allSatisfy { !$0.isHittable })
        let community = app.switches["Black-focused"]
        XCTAssertFalse(community.exists && community.isHittable)
        XCTAssertEqual(element("done-filters").label, "Show results")
        capture("filter")
        tap("filter-more-options")
        let sheetQuery = element("filter-query")
        reveal(sheetQuery)
        XCTAssertTrue(sheetQuery.isHittable)
        tap("done-filters")
        XCTAssertTrue(element("tab-browse").waitForExistence(timeout: 5))
    }

    func test27EventAlertSummaryShowsOverlapOnceAndOpensDetails() {
        app.launchArguments = ["-frontend-layout-review", "-review-screen", "event-alerts", "-review-language", "en"]
        app.launch()
        let summary = element("latest-event-summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 15))
        XCTAssertTrue(summary.label.contains("New free events: 1"))
        XCTAssertEqual(app.switches["general-event-alert-toggle"].value as? String, "0")
        tap("latest-event-summary")

        let matches = app.buttons.matching(identifier: "alert-event-sample-solar-robot")
        XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(matches.count, 1)
        let row = matches.element
        XCTAssertTrue(row.label.contains("New find"))
        XCTAssertTrue(row.label.contains("Robotics club"))
        XCTAssertTrue(row.label.contains("Weekend picks"))
        capture("alerts-overlapping-event-summary")
        row.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Sample: Build a Solar Robot"].exists)
        capture("alerts-matched-event-details")
    }

    func test26BrowseSoftwareKeyboardAndFooterClearance() {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_CA"]
        app.launch()
        let footer = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-'")).firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 25))
        tap("tab-browse")
        let query = app.textFields["browse-query"]
        reveal(query)
        let clear = app.buttons["browse-query-clear"]
        if clear.exists { clear.tap() }
        query.tap()
        let text = "zzqzx7902"
        query.typeText(text)
        XCTAssertEqual(query.value as? String, text)

        let keyboard = app.keyboards.firstMatch
        let letter = keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", "q")).firstMatch
        XCTAssertTrue(letter.waitForExistence(timeout: 5) && letter.isHittable, "Show the English software keyboard on the QA iPhone.")
        XCTAssertTrue(keyboard.frame.contains(letter.frame))
        XCTAssertFalse(footer.exists)
        XCTAssertTrue(query.isHittable)
        XCTAssertGreaterThanOrEqual(query.frame.minY, app.navigationBars.firstMatch.frame.maxY)
        XCTAssertLessThanOrEqual(query.frame.maxY, keyboard.frame.minY)

        func captureScreen(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        captureScreen("browse-query-software-keyboard")

        let scroll = app.scrollViews.containing(.textField, identifier: "browse-query").firstMatch
        XCTAssertTrue(scroll.exists)
        func scrollForwardToShow(_ item: XCUIElement, above lowerEdge: CGFloat) {
            let top = max(scroll.frame.minY, app.navigationBars.firstMatch.frame.maxY)
            let bottom = min(scroll.frame.maxY, lowerEdge)
            XCTAssertGreaterThan(bottom, top)
            let viewport = CGRect(x: scroll.frame.minX, y: top, width: scroll.frame.width, height: bottom - top)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let x = viewport.midX - app.frame.minX
            let high = origin.withOffset(CGVector(dx: x, dy: top - app.frame.minY + viewport.height * 0.2))
            let low = origin.withOffset(CGVector(dx: x, dy: bottom - app.frame.minY - viewport.height * 0.2))
            for _ in 0..<8 {
                if item.exists && item.isHittable && viewport.contains(item.frame) { return }
                low.press(forDuration: 0.05, thenDragTo: high)
            }
            XCTAssertTrue(item.exists && item.isHittable && viewport.contains(item.frame), "The complete control must fit inside the visible scroll area.")
        }
        let noMatches = app.staticTexts["No opportunities match these filters."].firstMatch
        scrollForwardToShow(noMatches, above: keyboard.frame.minY)
        XCTAssertTrue(letter.isHittable)
        XCTAssertFalse(footer.exists)
        captureScreen("browse-empty-above-software-keyboard")

        app.typeText(XCUIKeyboardKey.return.rawValue)
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: keyboard)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
        XCTAssertTrue(footer.waitForExistence(timeout: 5) && footer.isHittable)
        XCTAssertEqual(query.value as? String, text)
        XCTAssertLessThanOrEqual(scroll.frame.maxY, footer.frame.minY)
        scrollForwardToShow(app.buttons["Reset"], above: scroll.frame.maxY)
        captureScreen("browse-empty-footer-restored")
    }

    func test23RealCatalogueHomeBrowseAndMap() {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_CA"]
        let start = Date()
        app.launch()
        XCTAssertTrue(app.buttons["tab-home"].waitForExistence(timeout: 25))
        print("HOME_SHELL_WALL_SECONDS \(Date().timeIntervalSince(start))")
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists)
        capture("real-home")
        let browseAll = app.buttons["home-browse-all"]
        XCTAssertTrue(browseAll.isHittable, "The primary Home action must be available without scrolling")
        browseAll.tap()
        XCTAssertTrue(app.textFields["browse-query"].waitForExistence(timeout: 10))
        capture("real-browse")
        let map = app.buttons["Map"].firstMatch
        reveal(map)
        XCTAssertTrue(map.isHittable)
        map.tap()
        let locations = element("map-show-locations")
        XCTAssertTrue(locations.waitForExistence(timeout: 25))
        reveal(locations, swipeX: 0.02)
        capture("real-map")
        let fallback = element("map-list-fallback")
        reveal(fallback, swipeX: 0.02)
        fallback.tap()
        XCTAssertTrue(app.buttons["List"].firstMatch.isSelected)
    }

    func test24ReviewedOrganizerShortcutFindsDatedVirtualEvent() throws {
        let reviewEnd = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-13T23:00:00Z"))
        try XCTSkipIf(Date() >= reviewEnd, "The November reviewed event tranche has ended")
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_CA"]
        app.launch()
        XCTAssertTrue(app.buttons["tab-home"].waitForExistence(timeout: 30))
        let organizer = "University Health Network STEM Pathways"
        let shortcut = app.buttons[organizer]
        reveal(shortcut)
        XCTAssertTrue(shortcut.isHittable)
        capture("reviewed-provider-shortcuts")
        shortcut.tap()

        let query = app.textFields["browse-query"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        XCTAssertEqual(query.value as? String, organizer)
        let listing = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Details: STEM Talks: Neuroscience"
        )).firstMatch
        reveal(listing)
        XCTAssertTrue(listing.isHittable)
        capture("reviewed-uhn-results")
        listing.tap()

        let description = app.staticTexts["listing-full-description"]
        XCTAssertTrue(description.waitForExistence(timeout: 10))
        XCTAssertTrue(description.label.contains("grades 7–12"))
        XCTAssertTrue(app.links["Open program page"].exists)
        capture("reviewed-uhn-detail")
        back()

        tap("browse-filters")
        tap("filter-more-options")
        tap("filter-program-source")
        let libraries = app.buttons["Libraries only"].firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 5))
        libraries.tap()
        XCTAssertTrue(app.staticTexts["0 results"].waitForExistence(timeout: 10))
        capture("reviewed-source-libraries")
        tap("reset-filters")
        let source = element("filter-program-source")
        reveal(source)
        XCTAssertTrue(source.isHittable, "Reset should leave More filters open")
        XCTAssertTrue(source.label.contains("All") || (source.value as? String) == "All")
        tap("done-filters")
    }

    func test25ReviewedPeelEventAppearsInListAndMap() throws {
        let eventEnd = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-03-13T20:00:00Z"))
        try XCTSkipIf(Date() >= eventEnd, "The March 2027 Seedy Saturday listing has ended")
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_CA"]
        app.launch()
        XCTAssertTrue(app.buttons["tab-home"].waitForExistence(timeout: 30))
        let shortcut = app.buttons["Brampton Horticultural Society"]
        reveal(shortcut)
        XCTAssertTrue(shortcut.isHittable)
        shortcut.tap()

        let query = app.textFields["browse-query"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        XCTAssertEqual(query.value as? String, "Brampton Horticultural Society")

        func selectSource(_ title: String) {
            tap("browse-filters")
            tap("filter-more-options")
            tap("filter-program-source")
            let option = app.buttons[title].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            tap("done-filters")
        }

        let listing = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Details: Seedy Saturday and Garden Show"
        )).firstMatch
        reveal(listing)
        XCTAssertTrue(listing.isHittable)
        selectSource("Beyond libraries")
        XCTAssertTrue(listing.waitForExistence(timeout: 10))

        let map = app.buttons["Map"].firstMatch
        reveal(map)
        map.tap()
        let recenter = element("map-show-locations")
        reveal(recenter)
        XCTAssertTrue(recenter.waitForExistence(timeout: 10))
        capture("reviewed-peel-map")
        let fallback = element("map-list-fallback")
        reveal(fallback, swipeX: 0.02)
        fallback.tap()
        XCTAssertTrue(listing.waitForExistence(timeout: 10))

        selectSource("Libraries only")
        XCTAssertTrue(app.staticTexts["0 results"].waitForExistence(timeout: 10))
        XCTAssertFalse(listing.exists)
        XCTAssertEqual(query.value as? String, "Brampton Horticultural Society")

        selectSource("All")
        XCTAssertTrue(listing.waitForExistence(timeout: 10))
    }

    func test00ActivitiesTransitionIsUsable() {
        launchSchool(); tap("school-open-activities")
        capture("00-activities-transition")
        XCTAssertEqual(app.state, .runningForeground)
        reveal(element("browse-query"))
        XCTAssertTrue(element("browse-query").exists)
        let query = element("browse-query")
        query.tap(); query.typeText("QA keyboard transition")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(element("tab-highSchool").exists, "The main-page keyboard hides its footer")
        tap("browse-filters")
        tap("filter-more-options")
        let sheetQuery = element("filter-query")
        tap("filter-query")
        sheetQuery.typeText(" modal")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        capture("00-main-keyboard-to-modal")
        tap("done-filters")
        let keyboardGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [keyboardGone], timeout: 5), .completed)
        XCTAssertTrue(element("tab-highSchool").waitForExistence(timeout: 5))
        XCTAssertTrue(element("tab-highSchool").isHittable, "The footer returns after the modal keyboard")
        capture("00-footer-restored")
        tap("school-return-hub")
        XCTAssertTrue(element("school-pathway-volunteer").waitForExistence(timeout: 5))
    }
    func test01GuideFiltersAndExistingSavedActivityNavigation() {
        let presetName = "QA school " + String(UUID().uuidString.prefix(8))
        launchSchool()
        XCTAssertFalse(element("school-untranslated-notice").exists)
        capture("01-real-guide-light")
        for key in ["volunteer", "learning", "leadership-careers", "funding"] {
            tap("school-pathway-" + key)
            XCTAssertTrue(app.staticTexts["Optional guide filters"].waitForExistence(timeout: 5))
            let firstRecord = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'school-record-'")).firstMatch
            reveal(firstRecord); XCTAssertTrue(firstRecord.exists)
            capture("02-pathway-" + key); back()
        }
        tap("school-pathway-volunteer")
        choose("school-filter-age", "18"); choose("school-filter-grade", "Grade 12")
        choose("school-filter-region", "York"); choose("school-filter-delivery", "Includes online activity")
        let yres = element("school-record-yres-volunteer-success-program")
        reveal(yres); XCTAssertTrue(yres.exists); capture("03-grade12-age18-york-online")
        yres.tap(); XCTAssertTrue(app.staticTexts["Commitment"].waitForExistence(timeout: 5))
        reveal(app.staticTexts["Commitment"])
        capture("04-real-yres-conditions"); back(); back()
        tap("school-open-activities")
        capture("04b-activities-after-transition")
        XCTAssertEqual(app.state, .runningForeground)
        reveal(element("browse-query"))
        XCTAssertTrue(element("browse-query").waitForExistence(timeout: 5))
        if element("browse-query-clear").exists { tap("browse-query-clear") }
        tap("browse-filters")
        tap("filter-more-options")
        tap("filter-query")
        element("filter-query").typeText("QA pathway archive")
        // Save belongs to the scrollable sheet; Show results returns to Browse.
        tap("save-named-search")
        let name = element("saved-search-name"); XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap(); name.typeText(presetName)
        tap("confirm-save-search")
        let confirmation = element("filter-save-confirmed")
        reveal(confirmation)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
        tap("done-filters"); tap("school-return-hub")
        tap("school-open-activities"); tap("browse-filters")
        tap("saved-filter-picker")
        let saved = app.buttons[presetName]; XCTAssertTrue(saved.waitForExistence(timeout: 5)); saved.tap()
        let restoredQuery = element("filter-query")
        XCTAssertFalse(restoredQuery.exists && restoredQuery.isHittable, "Choosing a saved filter should leave More filters closed")
        tap("filter-more-options")
        reveal(restoredQuery)
        let queryRestored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "QA pathway archive"), object: restoredQuery)
        XCTAssertEqual(XCTWaiter.wait(for: [queryRestored], timeout: 5), .completed)
        capture("05-existing-preset-retained"); tap("done-filters"); tap("school-return-hub")
        XCTAssertTrue(element("school-pathway-volunteer").exists)
    }
    private func dismissHoursKeyboard() {
        XCTAssertTrue(["Record completed work", "Edit completed work", "Add hours", "Edit hours"].contains { app.navigationBars[$0].exists })
        if app.keyboards.firstMatch.exists {
            let done = app.buttons["hours-keyboard-done"]
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            done.tap()
            let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
            XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        }
        XCTAssertTrue(["Record completed work", "Edit completed work", "Add hours", "Edit hours"].contains { app.navigationBars[$0].exists })
    }
    private func openNotebook() {
        // Switching tabs preserves the School navigation stack. After Delete All
        // the notebook may already be open; inspect that real screen before tapping.
        let notebook = app.navigationBars["My completed hours"]
        if notebook.exists && notebook.isHittable { return }
        tap("school-hours-notebook")
    }
    private func fill(_ id: String, _ value: String) { tap(id); element(id).typeText(value) }
    func test02ActualNotebookEditRelaunchCsvCancelAndDeleteAll() {
        launchSchool()
        // The disposable QA app may retain the previous failed run's records.
        // Reset through the actual Delete All flow before asserting exact totals.
        tap("tab-account"); tap("account-delete-all-local"); tap("account-confirm-delete-all")
        XCTAssertTrue(element("account-operation-message").waitForExistence(timeout: 10))
        tap("tab-highSchool"); openNotebook(); tap("hours-add")
        fill("hours-provider", "QA Library"); fill("hours-role", "Completed sorting QA")
        fill("hours-minutes", "30"); fill("hours-notes", "Completed work recorded by QA")
        dismissHoursKeyboard()
        tap("hours-save")
        XCTAssertTrue(app.staticTexts["Completed sorting QA"].waitForExistence(timeout: 10))
        capture("06-notebook-committed")
        let edit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hours-edit-'")).firstMatch
        reveal(edit); edit.tap()
        let minutes = element("hours-minutes")
        reveal(minutes)
        XCTAssertEqual(minutes.value as? String, "30")
        // Use normal keyboard replacement rather than the system's optional
        // long-press edit menu, whose animation waits dominated the failed trace.
        minutes.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        // UI-focus flags aren't keyboard-first-responder proof on this iOS runtime.
        // Route real keyboard input through the application, without targeting a field.
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(minutes.value as? String, "3", "Keyboard input must reach the actual minutes field")
        app.typeText(XCUIKeyboardKey.delete.rawValue + "45")
        XCTAssertEqual(minutes.value as? String, "45")
        dismissHoursKeyboard()
        tap("hours-save")
        XCTAssertTrue(app.staticTexts["0 h 45 min self-recorded"].waitForExistence(timeout: 10))
        app.terminate(); launchSchool(); openNotebook()
        XCTAssertTrue(app.staticTexts["0 h 45 min self-recorded"].waitForExistence(timeout: 10))
        capture("07-notebook-relaunch")
        tap("hours-export-latest")
        let save = app.buttons["DOCPicker.actionButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), "The actual system export picker must open")
        XCTAssertTrue(save.isEnabled)
        let filename = app.textFields["DOCPicker.filenameTextField"]
        capture("08-system-csv-chooser")
        if !filename.exists {
            // iOS 27 opens inside On My iPhone without exposing the filename.
            // Return through the observed native Browse back control first.
            let browse = app.navigationBars.buttons["Browse"].firstMatch
            if browse.exists && browse.isHittable { browse.tap() }
        }
        capture("08b-system-csv-root")
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "08b-system-csv-root-hierarchy"; hierarchy.lifetime = .keepAlways; add(hierarchy)
        // The suggested filename is a FileExporter construction contract. Assert
        // its native field only on system presentations that actually expose it.
        if filename.exists {
            XCTAssertEqual(filename.value as? String, "gta-hours-notebook")
        }
        let cancel = app.buttons.matching(NSPredicate(format: "label == %@", "Cancel")).firstMatch
        if cancel.exists && cancel.isHittable { cancel.tap() }
        else {
            // Cancel the native sheet by pulling its header down, never Save.
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            top.press(forDuration: 0.1, thenDragTo: bottom)
        }
        let pickerGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [pickerGone], timeout: 5), .completed)
        XCTAssertTrue(app.staticTexts["0 h 45 min self-recorded"].waitForExistence(timeout: 10))
        XCTAssertFalse(filename.exists)
        tap("tab-account"); tap("account-delete-all-local"); tap("account-confirm-delete-all")
        XCTAssertTrue(element("account-operation-message").waitForExistence(timeout: 10))
        tap("tab-highSchool"); openNotebook()
        XCTAssertTrue(app.staticTexts["0 h 0 min self-recorded"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Completed sorting QA"].exists)
        app.terminate(); launchSchool(); openNotebook()
        XCTAssertTrue(app.staticTexts["0 h 0 min self-recorded"].waitForExistence(timeout: 10))
        capture("09-delete-all-no-resurrection")
    }
    func test06SetRealSystemReduceMotion() {
        // Run before increasing text size; the Settings switch is the real OS setting.
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        let accessibility = settings.cells.containing(.staticText, identifier: "Accessibility").firstMatch
        reveal(accessibility, in: settings); accessibility.tap()
        let motion = settings.buttons["MOTION_TITLE"]
        reveal(motion, in: settings)
        XCTAssertTrue(motion.isHittable); motion.tap()
        XCTAssertTrue(settings.navigationBars["Motion"].waitForExistence(timeout: 10))
        let reduced = settings.switches["Reduce Motion"]
        XCTAssertTrue(reduced.waitForExistence(timeout: 10))
        if reduced.value as? String != "1" {
            // The exposed switch spans its whole row; its centre is the label.
            // Tap the observed native toggle at the right edge of that row.
            reduced.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        }
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: reduced)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        XCTAssertEqual(reduced.value as? String, "1")
        let shot = XCTAttachment(screenshot: settings.screenshot())
        shot.name = "real-settings-reduce-motion"; shot.lifetime = .keepAlways; add(shot)
        settings.terminate()
    }
    func test03DarkLargestTextAndRealSystemReducedMotion() {
        // The previous Settings stage enables the real OS option; check that it persisted.
        XCTAssertTrue(UIAccessibility.isReduceMotionEnabled)
        launchSchool(); capture("10-dark-largest-text-reduced-motion-guide")
        let compactMenu = element("tab-navigation-menu")
        XCTAssertTrue(compactMenu.exists && compactMenu.isHittable)
        XCTAssertLessThanOrEqual(compactMenu.frame.height, app.frame.height * 0.20)
        tap("school-pathway-volunteer")
        choose("school-filter-age", "18"); choose("school-filter-grade", "Grade 12")
        let yres = element("school-record-yres-volunteer-success-program")
        reveal(yres); yres.tap(); capture("11-dark-largest-text-provider-conditions")
        back(); back(); openNotebook(); tap("hours-add")
        XCTAssertTrue(app.navigationBars["Add hours"].waitForExistence(timeout: 5))
        fill("hours-provider", "QA accessibility"); fill("hours-role", "Completed QA work")
        // Dismiss the real keyboard before scrolling to the next field when
        // accessibility text leaves only a short form viewport above it.
        dismissHoursKeyboard()
        fill("hours-minutes", "15")
        capture("12-dark-largest-text-keyboard")
        dismissHoursKeyboard()
        tap("hours-save")
        XCTAssertTrue(app.staticTexts["0 h 15 min self-recorded"].waitForExistence(timeout: 10))
        capture("13-dark-largest-text-notebook")
    }

    func test07LargestTextNavigationMenu() {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_CA"]
        app.launch()
        let menu = element("tab-navigation-menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 10)); XCTAssertTrue(menu.isHittable)
        XCTAssertLessThanOrEqual(menu.frame.height, app.frame.height * 0.20)
        for (key, label) in [("home", "Home"), ("browse", "Browse"), ("highSchool", "High School"), ("support", "Support"), ("account", "Profile")] {
            let currentLabel = menu.label
            menu.tap()
            var selectedCount = 0
            for choice in ["home", "browse", "highSchool", "support", "account"] {
                let option = element("tab-" + choice)
                XCTAssertTrue(option.waitForExistence(timeout: 5), choice)
                if option.isSelected {
                    selectedCount += 1
                    XCTAssertEqual(option.label, currentLabel)
                }
            }
            XCTAssertEqual(selectedCount, 1, "Exactly the current destination is selected")
            capture("max-navigation-options-" + key)
            let done = element("navigation-done")
            XCTAssertTrue(done.waitForExistence(timeout: 5)); done.tap()
            XCTAssertEqual(menu.label, currentLabel, "Closing choices keeps the current destination")
            menu.tap()
            let choice = element("tab-" + key)
            reveal(choice)
            XCTAssertTrue(choice.isHittable); choice.tap()
            XCTAssertTrue(menu.waitForExistence(timeout: 5)); XCTAssertEqual(menu.label, label)
        }
    }

    func test08SaveActualCsvFromLatestNotebook() {
        // This is invoked only on a newly created disposable QA simulator.
        launchSchool(); openNotebook(); tap("hours-add")
        fill("hours-provider", "QA, Library"); fill("hours-role", "QA sorting")
        fill("hours-minutes", "30"); fill("hours-notes", "Checked, \"done\"")
        dismissHoursKeyboard(); tap("hours-save")
        XCTAssertTrue(app.staticTexts["QA sorting"].waitForExistence(timeout: 10))
        let edit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hours-edit-'")).firstMatch
        reveal(edit); edit.tap()
        let minutes = element("hours-minutes"); reveal(minutes)
        XCTAssertEqual(minutes.value as? String, "30")
        minutes.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(minutes.value as? String, "3")
        app.typeText(XCUIKeyboardKey.delete.rawValue + "45")
        XCTAssertEqual(minutes.value as? String, "45")
        dismissHoursKeyboard(); tap("hours-save")
        XCTAssertTrue(app.staticTexts["0 h 45 min self-recorded"].waitForExistence(timeout: 10))
        tap("hours-export-latest")
        let picker = app.otherElements["Browse View (Picker)"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        let local = app.cells["DOC.sidebar.item.On My iPhone"]
        if local.exists && local.isHittable { local.tap() }
        let save = app.buttons["DOCPicker.actionButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 10)); XCTAssertTrue(save.isEnabled)
        capture("csv-actual-save-destination")
        save.tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: picker)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 10), .completed)
        let success = app.staticTexts["Exported the latest saved records. This is not school approval."]
        reveal(success)
        XCTAssertTrue(success.waitForExistence(timeout: 10))
        capture("csv-actual-save-completed")
    }

    func test09CancelCsvAfterActualSave() {
        // Runner compares the saved file and notebook bytes before and after this test.
        launchSchool(); openNotebook()
        XCTAssertTrue(app.staticTexts["0 h 45 min self-recorded"].waitForExistence(timeout: 10))
        tap("hours-export-latest")
        let picker = app.otherElements["Browse View (Picker)"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        let browse = app.navigationBars.buttons["Browse"].firstMatch
        if browse.exists && browse.isHittable { browse.tap() }
        let cancel = app.buttons.matching(NSPredicate(format: "label == %@", "Cancel")).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5)); XCTAssertTrue(cancel.isHittable)
        capture("csv-actual-cancel-root")
        cancel.tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: picker)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 10), .completed)
        XCTAssertTrue(app.staticTexts["0 h 45 min self-recorded"].waitForExistence(timeout: 10))
    }

    func test10BottomContentRemainsAboveNavigation() {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_CA", "-navigation-diagnostic"]
        app.launch()
        let footer = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-")).firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 15))

        func check(_ item: XCUIElement, _ name: String) {
            // Detail contains an interactive map. Start vertical scrolling in
            // the page gutter so the map does not consume the drag as a pan.
            let swipeX: CGFloat = name == "detail" ? 0.02 : 0.5
            reveal(item, swipeX: swipeX)
            XCTAssertTrue(item.exists, name)
            let identity = item.identifier.isEmpty ? item.label : item.identifier
            let scroll = app.scrollViews.containing(item.elementType, identifier: identity).firstMatch
            XCTAssertTrue(scroll.exists, name)
            XCTAssertLessThanOrEqual(scroll.frame.maxY, footer.frame.minY, name)
            let bar = app.navigationBars.firstMatch
            let top = bar.exists ? max(scroll.frame.minY, bar.frame.maxY) : scroll.frame.minY
            let height = scroll.frame.maxY - top
            XCTAssertGreaterThan(height, 0, name)
            let viewport = CGRect(x: scroll.frame.minX, y: top, width: scroll.frame.width, height: height)
            // reveal() places the centre onscreen. The entire final row must clear
            // the scroll edge, including the padding above the first tab button.
            if item.frame.maxY > viewport.maxY {
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let x = viewport.minX - app.frame.minX + viewport.width * swipeX
                let low = origin.withOffset(CGVector(dx: x, dy: top - app.frame.minY + height * 0.7))
                let high = origin.withOffset(CGVector(dx: x, dy: top - app.frame.minY + height * 0.3))
                low.press(forDuration: 0.05, thenDragTo: high)
            }
            XCTAssertTrue(item.isHittable, name)
            XCTAssertTrue(viewport.contains(item.frame), "\(name) is clipped inside the visible scroll area")
            capture("bottom-" + name)
        }

        check(element("home-content-end"), "home")
        let homeNote = app.staticTexts["For every age and interest. Check the provider’s page for eligibility and registration."]
        check(homeNote, "home-note")
        tap("tab-browse")
        let clearQuery = app.buttons["browse-query-clear"]
        if clearQuery.exists { tap("browse-query-clear") }
        let firstListing = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Details: ")).firstMatch
        reveal(firstListing)
        XCTAssertTrue(firstListing.waitForExistence(timeout: 15))
        let visibleTitle = String(firstListing.label.dropFirst("Details: ".count)).components(separatedBy: ". Category: ").first ?? ""
        XCTAssertFalse(visibleTitle.isEmpty, "Use the title of a real visible result for the bounded search")
        firstListing.tap()
        check(app.buttons["opportunity-save"], "detail")
        back()
        let options = element("browse-options")
        let alerts = element("browse-alerts")
        if options.exists {
            options.tap()
            XCTAssertTrue(alerts.waitForExistence(timeout: 5) && alerts.isHittable)
            alerts.tap()
            tap("alerts-done")
        } else {
            reveal(alerts)
            XCTAssertTrue(alerts.isHittable)
        }
        let query = element("browse-query")
        reveal(query)
        query.tap()
        query.typeText(visibleTitle + XCUIKeyboardKey.return.rawValue)
        let keyboardHidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [keyboardHidden], timeout: 10), .completed)
        check(element("browse-last-result-source"), "browse")
        tap("browse-filters")
        tap("filter-community-options")
        let community = app.switches["Black-focused"]
        reveal(community)
        XCTAssertTrue(community.isHittable, "Community focus should be reachable in its own group")
        tap("done-filters")

        tap("tab-highSchool")
        check(element("school-open-activities"), "school")
        tap("school-hours-notebook")
        check(element("hours-export-latest"), "notebook")

        tap("tab-support")
        check(element("support-terms-link"), "support")
        tap("tab-account")
        let languages = app.staticTexts["Languages"].firstMatch
        reveal(languages)
        XCTAssertTrue(languages.exists && languages.isHittable)
        XCTAssertFalse(app.staticTexts["Site language"].exists)
        check(element("account-support-link"), "account")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func test16MacTranslationReplayLongTextAndFooter() {
        for (language, title, lastWords, darkLarge) in [
            ("zh", "数据分析基础学习圈", "者应承诺遵守课程的持续时间，并每周参加一次课程。 完成课程的学习者将能够：获得数字徽章 下载完成证书", false),
            ("fr", "Cercles d'apprentissage essentiels en analyse de données", "umérique et télécharger un certificat de réussite.", false),
            ("ar", "دائرة التعلم الأساسية لتحليل البيانات", "رة من: الحصول على شارة رقمية وتنزيل شهادة الإكمال.", true)
        ] {
            app.launchArguments = ["-frontend-layout-review", "-review-screen", "home", "-review-language", language,
                                   "-screenshot-mode", "-review-mac-translation-replay"] + (darkLarge ? ["-review-dark", "-review-large-text"] : [])
            app.launch()
            let initialNavigation = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-'")).firstMatch
            XCTAssertTrue(initialNavigation.waitForExistence(timeout: 20), "Navigation must finish loading before selecting Browse")
            tap("tab-browse")
            let listing = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            // At accessibility text sizes the lazy result lies below the initial viewport.
            reveal(listing, swipeX: 0.02)
            XCTAssertTrue(listing.waitForExistence(timeout: 30), "Mac-replayed title should appear in Browse")
            capture("mac-replay-\(language)-browse"); listing.tap()
            let description = app.staticTexts["listing-full-description"]
            let translated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", lastWords), object: description)
            XCTAssertEqual(XCTWaiter.wait(for: [translated], timeout: 30), .completed, "Complete replay must include the last sentence")
            let original = app.buttons["listing-show-original"]
            reveal(original, swipeX: 0.02)
            let footer = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-'")).firstMatch
            XCTAssertTrue(original.isHittable)
            XCTAssertTrue(footer.exists && footer.isHittable)
            XCTAssertLessThanOrEqual(original.frame.maxY, footer.frame.minY - 20, "Description end and original control must clear the footer")
            capture("mac-replay-\(language)-detail-end")
            original.tap()
            XCTAssertTrue(description.label.contains("Interested in learning about data analytics?"), "Original source remains available")
            app.terminate()
        }
    }

    func test21ReviewedYouthBundleDisplaysAndRestoresOriginal() {
        app.launchArguments = ["-frontend-layout-review", "-review-screen", "home", "-review-language", "pa", "-screenshot-mode"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-'")).firstMatch.waitForExistence(timeout: 20))
        tap("tab-highSchool"); tap("school-pathway-volunteer")
        let row = element("school-record-yres-volunteer-success-program")
        reveal(row)
        let title = app.staticTexts.matching(NSPredicate(format: "label == %@", "ਵਲੰਟੀਅਰ ਸਫਲਤਾ ਪ੍ਰੋਗਰਾਮ — 120 ਘੰਟਿਆਂ ਦੀ ਵਚਨਬੱਧਤਾ")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20), "Reviewed bundled title must appear without Apple model support")
        row.tap()
        let audience = app.staticTexts.matching(NSPredicate(format: "label == %@", "ਉਮਰ 12–30 ਸਾਲ। 1 ਅਕਤੂਬਰ 2026 ਤੋਂ ਵਲੰਟੀਅਰਾਂ ਨੂੰ ਘੱਟੋ-ਘੱਟ 120 ਘੰਟੇ ਪੂਰੇ ਕਰਨ ਦੀ ਵਚਨਬੱਧਤਾ ਕਰਨੀ ਪਵੇਗੀ।")).firstMatch
        XCTAssertTrue(audience.waitForExistence(timeout: 20), "Reviewed audience text must appear in selected language")
        let original = app.buttons["school-listing-original"]
        reveal(original); original.tap()
        XCTAssertFalse(audience.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Ages 12–30.")).firstMatch.exists)
        app.terminate()
    }

    func test20LocalizedNotebookSavesAndSurvivesRelaunch() {
        let nonce = UUID().uuidString
        app.launchArguments = ["-frontend-layout-review", "-review-screen", "home", "-review-language", "fr",
                               "-screenshot-mode", "-review-notebook-nonce", nonce]
        func openIsolatedNotebook() {
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-'")).firstMatch.waitForExistence(timeout: 20))
            tap("tab-highSchool"); tap("school-hours-notebook")
        }
        app.launch(); openIsolatedNotebook(); tap("hours-add")
        fill("hours-provider", "QA Library")
        fill("hours-role", "QA completed work")
        fill("hours-minutes", "45")
        if app.keyboards.firstMatch.exists {
            let done = app.buttons["hours-keyboard-done"]
            XCTAssertTrue(done.waitForExistence(timeout: 5)); done.tap()
        }
        tap("hours-save")
        XCTAssertTrue(app.staticTexts["QA completed work"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["0 h 45 min consignées par vous"].exists, "The localized total must reflect saved actual minutes")
        app.terminate()
        app.launch(); openIsolatedNotebook()
        XCTAssertTrue(app.staticTexts["QA completed work"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["0 h 45 min consignées par vous"].exists, "The isolated notebook must survive relaunch")
        app.terminate()
    }

    func test19LocalizedGuideAndNotebook() {
        for (language, headline, notice, editorNotice, editorTitle, darkLarge) in [
            ("zh", "探索下一步。", "这些是您自己的记录，不是已签署的学校表格，也不表示小时数已获批准。", "请输入实际时间，而非提供方估计的投入时间。是否符合要求及是否批准由学校决定。", "添加小时数", false),
            ("fr", "Trouvez votre prochaine étape.", "Ce sont vos propres dossiers, et non un formulaire scolaire signé ni une confirmation d’heures approuvées.", "Indiquez le temps réel, et non l’engagement estimé par un fournisseur. Votre école décide de l’admissibilité et de l’approbation.", "Ajouter des heures", false),
            ("ar", "اكتشف خطوتك التالية.", "هذه سجلاتك الخاصة، وليست نموذجًا مدرسيًا موقّعًا أو تأكيدًا لساعات معتمدة.", "أدخل الوقت الفعلي، لا الالتزام الذي تقدره الجهة المقدمة. تقرر مدرستك الأهلية والموافقة.", "إضافة ساعات", true)
        ] {
            app.launchArguments = ["-frontend-layout-review", "-review-screen", "home", "-review-language", language,
                                   "-screenshot-mode", "-review-translation-fixture"] + (darkLarge ? ["-review-dark", "-review-large-text"] : [])
            app.launch()
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-'")).firstMatch.waitForExistence(timeout: 20))
            tap("tab-highSchool")
            XCTAssertTrue(app.staticTexts[headline].waitForExistence(timeout: 15), "Guide label should use the selected language")
            tap("school-hours-notebook")
            let noticeView = app.staticTexts.matching(NSPredicate(format: "label == %@", notice)).firstMatch
            reveal(noticeView); XCTAssertTrue(noticeView.exists)
            let add = app.buttons["hours-add"]
            reveal(add)
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: add)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed); add.tap()
            XCTAssertTrue(app.navigationBars[editorTitle].waitForExistence(timeout: 10), "The localized editor title must remain accessible")
            if darkLarge {
                let size = element("hours-editor-type-size")
                XCTAssertEqual(size.value as? String, "accessibility3-or-larger", "The presented editor must inherit the large text setting")
            }
            let editor = app.staticTexts.matching(NSPredicate(format: "label == %@", editorNotice)).firstMatch
            reveal(editor); XCTAssertTrue(editor.exists)
            capture("localized-guide-notebook-\(language)")
            app.terminate()
        }
    }

    func test18YouthPublicFieldsUseSharedTranslation() {
        app.launchArguments = ["-frontend-layout-review", "-review-screen", "home", "-review-language", "zh",
                               "-screenshot-mode", "-review-translation-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-'")).firstMatch.waitForExistence(timeout: 20))
        tap("tab-highSchool")
        tap("school-pathway-volunteer")
        let row = element("school-record-yres-volunteer-success-program")
        reveal(row)
        let title = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "[LAYOUT FIXTURE zh-Hans] Volunteer Success Program")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 30), "The visible public title should use shared translation")
        row.tap()
        let audience = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "[LAYOUT FIXTURE zh-Hans] Ages 12–30.")).firstMatch
        XCTAssertTrue(audience.waitForExistence(timeout: 30), "Provider audience text must be translated as its own source field")
        let original = app.buttons["school-listing-original"]
        reveal(original); original.tap()
        XCTAssertFalse(audience.exists, "Original control must replace fixture output")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Ages 12–30.")).firstMatch.exists)
        app.terminate()
    }

    func test17LanguageChangeReplacesMacReplayText() {
        app.launchArguments = ["-frontend-layout-review", "-review-screen", "home", "-review-language", "zh",
                               "-screenshot-mode", "-review-mac-translation-replay"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-'")).firstMatch.waitForExistence(timeout: 20))
        tap("tab-browse")
        let oldTitle = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "数据分析基础学习圈")).firstMatch
        reveal(oldTitle); XCTAssertTrue(oldTitle.exists)
        tap("tab-account")
        // SwiftUI exposes the navigation picker as the second localized language text.
        let languagePicker = app.staticTexts.matching(identifier: "语言").element(boundBy: 1)
        reveal(languagePicker); XCTAssertTrue(languagePicker.isHittable); languagePicker.tap()
        let french = app.buttons["Français - French"].firstMatch
        reveal(french); XCTAssertTrue(french.isHittable); french.tap()
        tap("tab-browse")
        let newTitle = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Cercles d'apprentissage essentiels en analyse de données")).firstMatch
        reveal(newTitle); XCTAssertTrue(newTitle.exists)
        XCTAssertFalse(oldTitle.exists, "A prior language must not remain in the visible listing")
        newTitle.tap()
        let body = app.staticTexts["listing-full-description"]
        let translated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "certificat de réussite."), object: body)
        XCTAssertEqual(XCTWaiter.wait(for: [translated], timeout: 30), .completed)
        XCTAssertFalse(body.label.contains("下载完成证书"))
        capture("mac-replay-language-switch-fr")
        app.terminate()
    }

    func test15TranslationCancellationShowsOriginalAndCanResume() {
        app.launchArguments = ["-frontend-layout-review", "-review-screen", "home", "-review-language", "zh",
                               "-review-support", "-screenshot-mode", "-review-translation-fixture-hold"]
        app.launch()
        tap("tab-browse")
        let listing = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Sample: Build a Solar Robot")).firstMatch
        XCTAssertTrue(listing.waitForExistence(timeout: 20))
        reveal(listing); listing.tap()
        let cancel = app.buttons["listing-translation-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 20))
        reveal(cancel, swipeX: 0.02); cancel.tap()
        let original = app.staticTexts["listing-full-description"]
        XCTAssertTrue(original.label.contains("Fictional preview listing created by GTA FREE STEM"))
        let resume = app.buttons["listing-translation-resume"]
        reveal(resume, swipeX: 0.02)
        XCTAssertTrue(resume.isHittable)
        resume.tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        app.terminate()
    }

    func test14TranslationLayoutFixtureAcrossLanguages() {
        for (language, locale, extra) in [
            ("zh", "zh-Hans", [String]()),
            ("fr", "fr", [String]()),
            ("ar", "ar", ["-review-dark", "-review-large-text"])
        ] {
            app.launchArguments = ["-frontend-layout-review", "-review-screen", "home", "-review-language", language,
                                   "-review-support", "-screenshot-mode", "-review-translation-fixture"] + extra
            app.launch()
            tap("tab-browse")
            let marker = "[LAYOUT FIXTURE \(locale)]"
            let listing = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", marker)).firstMatch
            XCTAssertTrue(listing.waitForExistence(timeout: 30), "Fixture title should reach a visible result")
            reveal(listing)
            capture("translation-fixture-\(language)-browse")
            listing.tap()
            let description = app.staticTexts["listing-full-description"]
            let translated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", marker), object: description)
            XCTAssertEqual(XCTWaiter.wait(for: [translated], timeout: 30), .completed, "Fixture content should reach the full detail description")
            reveal(description, swipeX: 0.02)
            capture("translation-fixture-\(language)-detail")
            app.terminate()
        }
    }

    func test13SupportFilterUpdatesResultsSavesAndRestoresWithoutLeavingBrowse() {
        app.launchArguments = ["-frontend-layout-review", "-review-screen", "home",
                               "-review-language", "en", "-review-support", "-screenshot-mode"]
        app.launch()
        tap("tab-browse")
        tap("browse-filters")
        tap("filter-accessibility-options")
        let sensory = app.switches["support-filter-sensory-friendly"]
        reveal(sensory)
        print("SUPPORT_SWITCH_BEFORE_TAP \(sensory.debugDescription)")
        sensory.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        print("SUPPORT_SWITCH_AFTER_TAP value=\(String(describing: sensory.value))")
        capture("support-switch-after-tap")
        XCTAssertEqual(sensory.value as? String, "1", "The sensory-friendly switch must turn on")
        let count = element("filter-result-count")
        let showsOne = app.staticTexts["1 result"].waitForExistence(timeout: 10)
        print("SUPPORT_FILTER_DIAGNOSTIC switch=\(String(describing: sensory.value)) label=\(count.label) value=\(String(describing: count.value)) count=\(count.debugDescription)")
        capture("support-filter-actual")
        XCTAssertTrue(showsOne, "The sensory-friendly sample must produce exactly one result")
        capture("support-filter-light")
        reveal(element("save-named-search"))
        reveal(sensory, preferDownWhenMissing: true)
        XCTAssertEqual(sensory.value as? String, "1", "The switch must stay on while scrolling")
        tap("save-named-search")
        let name = app.textFields["saved-search-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5)); name.tap()
        let previous = name.value as? String ?? ""
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
        name.typeText("Sample sensory filter")
        let confirm = app.buttons["confirm-save-search"]
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertTrue(confirm.isHittable, "Save must stay visible while naming the filter")
        capture("save-filter-keyboard")
        confirm.tap()
        let confirmation = element("filter-save-confirmed")
        reveal(confirmation)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
        tap("reset-filters")
        reveal(sensory, preferDownWhenMissing: true)
        XCTAssertEqual(sensory.value as? String, "0", "Reset should clear the switch and leave Accessibility open")
        tap("saved-filter-picker")
        let savedPreset = app.buttons["Sample sensory filter"]
        XCTAssertTrue(savedPreset.waitForExistence(timeout: 5))
        savedPreset.tap()
        reveal(sensory)
        XCTAssertEqual(sensory.value as? String, "1")
        reveal(count, swipeX: 0.02, preferDownWhenMissing: true)
        XCTAssertTrue(app.staticTexts["1 result"].waitForExistence(timeout: 10))
        tap("done-filters")
        let listing = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Details: Sample: Build a Solar Robot")).firstMatch
        reveal(listing); listing.tap()
        let evidence = app.staticTexts["Sample: a quieter activity with a quiet break space."]
        reveal(evidence, swipeX: 0.02)
        XCTAssertTrue(evidence.exists && evidence.isHittable)
        let footer = app.buttons["tab-home"]
        XCTAssertTrue(footer.exists)
        func revealEntireRow(_ row: XCUIElement) {
            reveal(row, swipeX: 0.02)
            if row.frame.maxY > footer.frame.minY - 24 {
                // The generic helper finds a tappable centre. Scroll a partly
                // visible row fully clear of the footer before checking its bounds.
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.70))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.40))
                start.press(forDuration: 0.05, thenDragTo: end)
            }
            XCTAssertTrue(row.exists && row.isHittable)
            XCTAssertLessThanOrEqual(row.frame.maxY, footer.frame.minY - 24)
        }

        let visibleDate = app.staticTexts["support-last-checked"].firstMatch
        revealEntireRow(visibleDate)
        XCTAssertTrue(visibleDate.label.contains(String(Calendar.current.component(.year, from: .now))), "The sample check should show its current year")
        XCTAssertNil(visibleDate.label.range(of: #"\d{4}-\d{2}-\d{2}T"#, options: .regularExpression), "Provider checks should use a readable date")
        let source = app.links["support-evidence-source-0"]
        revealEntireRow(source)
        XCTAssertGreaterThanOrEqual(source.frame.height, 44)
        capture("support-detail-light")
        app.terminate()
    }

    func test12AlertPreferencesOpenWithoutPermissionPromptInLightAndDarkRTL() {
        var normalAlertHeight: CGFloat = 0
        var normalFilterHeight: CGFloat = 0
        for (language, extra, name) in [
            ("en", [String](), "alerts-light"),
            ("en", ["-review-large-text"], "alerts-light-large"),
            ("ar", ["-review-dark", "-review-large-text"], "alerts-dark-large-rtl")
        ] {
            app.launchArguments = ["-frontend-layout-review", "-review-screen", "home-saved",
                                   "-review-language", language] + extra
            app.launch()
            tap("tab-browse")
            XCTAssertTrue(element("browse-query").waitForExistence(timeout: 15))
            let alerts = element("browse-alerts")
            if UIDevice.current.userInterfaceIdiom == .phone && app.frame.width < 600 && extra.contains("-review-large-text") {
                let options = element("browse-options")
                XCTAssertTrue(options.waitForExistence(timeout: 5) && options.isHittable)
                XCTAssertFalse(alerts.exists)
                let count = element("browse-result-count")
                let scroll = app.scrollViews.containing(.textField, identifier: "browse-query").firstMatch
                XCTAssertTrue(count.exists && scroll.exists && scroll.frame.contains(count.frame),
                              "The full result count must be visible before opening Browse options or scrolling.")
                options.tap()
                XCTAssertTrue(element("feed-last-updated").waitForExistence(timeout: 5),
                              "The feed date must be readable in Browse options.")
                capture(name.replacingOccurrences(of: "alerts", with: "browse-options"))
            }
            XCTAssertTrue(alerts.waitForExistence(timeout: 15))
            reveal(alerts)
            alerts.tap()
            let daily = app.switches["daily-reminder-toggle"]
            XCTAssertTrue(daily.waitForExistence(timeout: 10))
            XCTAssertTrue(daily.isHittable)
            XCTAssertEqual(daily.value as? String, "0", "Reminders must be opt-in")
            let dailyHeight = daily.frame.height
            if extra.isEmpty { normalAlertHeight = dailyHeight }
            if extra.contains("-review-large-text"), language == "en" {
                XCTAssertGreaterThan(dailyHeight, normalAlertHeight * 1.15, "The alert switch row must grow at accessibility text sizes")
            }
            print("ALERT_DYNAMIC_TYPE language=\(language) large=\(extra.contains("-review-large-text")) rowHeight=\(dailyHeight)")
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            XCTAssertFalse(springboard.alerts.firstMatch.exists, "Opening settings must not request notification permission")
            capture(name)
            let savedToggle = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@", "saved-filter-alert-")).firstMatch
            reveal(savedToggle)
            XCTAssertTrue(savedToggle.exists && savedToggle.isHittable)
            XCTAssertEqual(savedToggle.value as? String, "0", "Existing saved filters must stay opted out")
            tap("alerts-done")
            tap("browse-filters")
            tap("filter-accessibility-options")
            let support = app.switches["support-filter-sensory-friendly"]
            reveal(support)
            XCTAssertTrue(support.exists && support.isHittable)
            let filterHeight = support.frame.height
            if extra.isEmpty { normalFilterHeight = filterHeight }
            if extra.contains("-review-large-text"), language == "en" {
                XCTAssertGreaterThan(filterHeight, normalFilterHeight * 1.15, "The filter switch row must grow at accessibility text sizes")
            }
            print("FILTER_DYNAMIC_TYPE language=\(language) large=\(extra.contains("-review-large-text")) rowHeight=\(filterHeight)")
            capture(name.replacingOccurrences(of: "alerts", with: "filters"))
            app.terminate()
        }
    }

    func test11SampleAccessibilityNotesInLightAndDarkRTL() {
        let sample = "Sample: Step-free entrance; contact the provider for details."
        for (language, extra, heading, name) in [
            ("en", [String](), "Accessibility notes from the source", "notes-light"),
            ("ar", ["-review-dark", "-review-large-text"], "ملاحظات إمكانية الوصول من المصدر", "notes-dark-large-rtl")
        ] {
            app.launchArguments = ["-frontend-layout-review", "-review-screen", "calendar",
                                   "-review-language", language, "-review-accessibility-notes"] + extra
            app.launch()
            let note = app.staticTexts[sample]
            XCTAssertTrue(note.waitForExistence(timeout: 15), "The labelled app-owned sample must load")
            reveal(note)
            XCTAssertTrue(note.isHittable)
            capture(name + "-content")
            let header = app.staticTexts[heading]
            reveal(header)
            XCTAssertTrue(header.isHittable)
            capture(name + "-heading")
            app.terminate()
        }
    }

    func test05PhysicalPhoneReadOnlyJourney() {
        // Explicitly select only this test on an owner phone: no deletion, CSV write,
        // recorded-hours mutation, saved-filter write, fixture, or language override.
        app.launchArguments = []
        app.launch()
        let footerControl = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-")).firstMatch
        XCTAssertTrue(footerControl.waitForExistence(timeout: 15))
        reveal(footerControl); XCTAssertTrue(footerControl.isHittable)
        for tab in ["home", "browse", "highSchool"] {
            tap("tab-" + tab)
            capture("phone-" + tab)
        }
        let firstPathway = element("school-pathway-volunteer")
        reveal(firstPathway)
        XCTAssertTrue(firstPathway.waitForExistence(timeout: 10))
        for key in ["volunteer", "learning", "leadership-careers", "funding"] {
            tap("school-pathway-" + key)
            XCTAssertTrue(app.staticTexts["Optional guide filters"].waitForExistence(timeout: 5))
            capture("phone-pathway-" + key)
            back()
        }
        openNotebook()
        XCTAssertTrue(app.navigationBars["My completed hours"].waitForExistence(timeout: 10))
        capture("phone-notebook-read-only")
        tap("tab-account"); capture("phone-account-existing-settings")
        tap("tab-home")
        XCTAssertEqual(app.state, .runningForeground)
    }
    func test04NearLimitFictionalNotebookResponsiveness() {
        // Invoke separately only after the harness validates and stages the 2,000-entry fixture.
        launchSchool()
        for pass in 1...2 {
            let start = ProcessInfo.processInfo.systemUptime
            openNotebook()
            let total = app.staticTexts["33 h 20 min self-recorded"]
            XCTAssertTrue(total.waitForExistence(timeout: 15))
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let receipt = XCTAttachment(string: "Fictional 2000-entry archive; open \(pass); visible total after \(elapsed) seconds; includes UI automation overhead.")
            receipt.name = "near-limit-open-\(pass)"; receipt.lifetime = .keepAlways; add(receipt)
            XCTAssertLessThan(elapsed, 20)
            for _ in 0..<5 { app.swipeUp() }
            capture("14-near-limit-scroll-\(pass)")
            // Tab navigation preserves the notebook stack; return to the guide
            // explicitly before checking that the tab round-trip is responsive.
            back()
            tap("tab-account"); tap("tab-highSchool")
            XCTAssertTrue(element("school-pathway-volunteer").waitForExistence(timeout: 5))
        }
    }

}

// The separately staged near-limit fixture is never part of the app bundle or an owner data store.
