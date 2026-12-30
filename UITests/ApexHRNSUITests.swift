import XCTest

/// One picture for every designed screen and state, named after the design's own pictures.
/// Every launch shows invented data, see `Fixture`.
@MainActor
final class ApexHRNSUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
    }

    // MARK: Home

    func testHome() {
        show("01-home-dark", "homeBusy", "-lower", "YES")
        show("01-home-light", "homeBusy", "-lower", "YES", light: true)
        show("01b-home-working", "homeWorking")
        show("01c-home-quiet", "homeQuiet")
        show("01d-home-empty", "homeEmpty")
    }

    func testHomeMore() {
        show("01e-home-cached", "homeCached")
        show("01f-home-largest-text", "homeBusy", "-lower", "YES", largest: true)
        show("01g-home-search", "homeQuiet") {
            self.app.searchFields.firstMatch.tap()
            self.app.typeText("tax")
        }
        show("01h-home-scrolled", "homeBusy", "-lower", "YES") { self.app.swipeUp() }
    }

    func testHomeAway() {
        show("11-pc-offline-light", "pcOffline", "-route", "home", light: true)
        show("11b-pc-asleep", "pcAsleep", "-route", "home")
        show("11c-apex-closed", "apexClosed", "-route", "home")
        show("11d-phone-offline", "phoneOffline", "-route", "home")
        show("11e-phone-too-old", "phoneTooOld", "-route", "home")
        show("11f-pc-too-old", "pcTooOld", "-route", "home")
        show("11g-clock-wrong", "clockWrong", "-route", "home")
        show("11h-waiting-for-yes", "waitingForYes", "-route", "home")
    }

    // MARK: Asks

    func testAskBar() {
        show("03-approval-in-app-dark", "approvalLow")
        XCTAssertTrue(app.buttons["allow"].waitForExistence(timeout: 10), "a short low risk request can be allowed from the bar")
        show("03b-ask-sending-dark", "approvalSending")
        show("03d-ask-not-sent-dark", "approvalNotSent")
        show("03e-ask-high-risk", "approvalHigh")
        XCTAssertFalse(app.buttons["allow"].exists, "the bar never allows a high risk request")
        XCTAssertTrue(app.buttons["open"].waitForExistence(timeout: 10))
    }

    func testAskBarWithoutAllow() {
        show("03f-ask-pc-only", "approvalPCOnly")
        XCTAssertFalse(app.buttons["allow"].exists || app.buttons["open"].exists)
        show("03g-ask-too-large", "approvalTooLarge")
        XCTAssertFalse(app.buttons["allow"].exists)
        show("03h-ask-changed", "approvalChanged")
        XCTAssertFalse(app.buttons["allow"].exists, "a request that changed is read in the sheet")
        show("03p-ask-app", "approvalApp")
        XCTAssertFalse(app.buttons["allow"].exists, "an app prompt is read in the sheet")
    }

    func testAskBarMore() {
        show("03i-ask-many", "approvalsMany")
        show("03j-ask-largest-text", "approvalLow", largest: true)
        show("03k-ask-home-light", "approvalLow", "-route", "home", light: true)
        show("03l-ask-question", "questionConfirm")
        show("03m-ask-choice", "questionChoice")
        show("03n-ask-put-aside", "questionLater")
        show("03q-ask-warned", "approvalLow", "-mark", "warned")
        XCTAssertFalse(app.buttons["allow"].exists, "a warning is read in the sheet")
        show("03r-ask-lasting", "approvalLow", "-mark", "lasting")
        XCTAssertFalse(app.buttons["allow"].exists, "a yes that lasts is given in the sheet")
    }

    /// Results leave the bar by themselves, `-keep` holds them for the picture.
    func testAskOutcomes() {
        show("03c-ask-allowed-on-pc", "approvalAllowedOnPC", "-keep", "YES")
        show("03o-ask-expired", "approvalExpired", "-keep", "YES")
        show("03s-ask-stopped", "approvalExpired", "-mark", "stopped", "-keep", "YES")
    }

    func testApprovalSheet() {
        show("04-approval-high-risk-dark", "approvalHigh", "-route", "approval")
        readToTheEnd()
    }

    /// Whoever stands at the end of a request reads it again when the PC changes it.
    func testAllowStartsAgainWhenTheRequestChanges() {
        show("04q-approval-before-change", "approvalHigh", "-route", "approval", "-mark", "changes")
        readToTheEnd()
        let changed = sheet.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Changed'")).firstMatch
        XCTAssertTrue(changed.waitForExistence(timeout: 90), "the request changed")
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = "04r-approval-changed"
        picture.lifetime = .keepAlways
        add(picture)
        readToTheEnd()
    }

    /// All of it is on screen, so nobody has to scroll before Allow turns on.
    func testAllowWhenTheRequestFits() {
        show("04o-approval-fits", "approvalLow", "-route", "approval") { self.waitForAllow() }
        show("04p-approval-fits-largest-text", "approvalLow", "-route", "approval", "-mark", "brief", largest: true) { self.waitForAllow() }
    }

    func testApprovalScopes() {
        show("04b-approval-scopes-dark", "approvalScopes", "-route", "approval") {
            self.waitForAllow()
            self.sheet.buttons["allow"].tap()
        }
        XCTAssertTrue(app.buttons["Always allow"].waitForExistence(timeout: 10))
        show("04c-approval-deny-menu", "approvalScopes", "-route", "approval") { self.sheet.buttons["deny"].tap() }
        XCTAssertTrue(app.buttons["Never allow"].waitForExistence(timeout: 10))
        show("04d-approval-app", "approvalApp", "-route", "approval") { self.waitForAllow() }
        show("04e-approval-pc-only", "approvalPCOnly", "-route", "approval")
        XCTAssertFalse(sheet.buttons["allow"].exists)
        show("04f-approval-too-large", "approvalTooLarge", "-route", "approval")
    }

    func testApprovalShort() {
        show("04g-approval-low-light", "approvalLow", "-route", "approval", light: true) { self.waitForAllow() }
        show("04h-approval-not-sent", "approvalNotSent", "-route", "approval") { self.waitForAllow() }
        show("04i-approval-from-card", "approvalHigh") { self.app.buttons["open"].tap() }
        XCTAssertTrue(sheet.buttons["allow"].waitForExistence(timeout: 10), "Open grows the card into the sheet")
    }

    func testApprovalWarnings() {
        show("04k-approval-warned", "approvalLow", "-route", "approval", "-mark", "warned") { self.waitForAllow() }
        show("04l-approval-lasting", "approvalLow", "-route", "approval", "-mark", "lasting") { self.waitForAllow() }
        assertLasting()
        let folder = #"D:\Entwürfe 2027\Rechnungen für Müller & Söhne\Neue Ablage (Kopie)\Quartal 3"#
        show("04m-approval-folder", "approvalFolder", "-route", "approval") { self.waitForAllow() }
        let warning = sheet.descendants(matching: .any)["warning"].firstMatch
        XCTAssertTrue(warning.label.contains(folder), "the folder is named whole: \(warning.label)")
        XCTAssertTrue(sheet.buttons["allow"].isEnabled)
        assertLasting()
    }

    /// The app names neither how far nor how long. That is for the PC's warning.
    private func assertLasting() {
        XCTAssertEqual(sheet.buttons["allow"].label, "Allow")
        let row = sheet.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Lasts' AND label CONTAINS 'Beyond this request'"))
        XCTAssertTrue(row.firstMatch.exists, "the row says that it lasts")
    }

    func testApprovalLargestText() {
        show("04n-approval-folder-largest-text", "approvalFolder", "-route", "approval", largest: true)
        show("03t-ask-folder", "approvalFolder")
        XCTAssertFalse(app.buttons["allow"].exists, "a yes that opens a folder is given in the sheet")
        show("04j-approval-largest-text", "approvalHigh", "-route", "approval", largest: true)
        readToTheEnd()
    }

    func testQuestionSheet() {
        show("09-question-light", "questionChoice", "-route", "question", light: true)
        show("09b-question-several", "questionSeveral", "-route", "question")
        show("09c-question-text", "questionText", "-route", "question")
        XCTAssertFalse(app.buttons["sendAnswer"].isEnabled, "nothing is written yet")
        show("09d-question-form", "questionForm", "-route", "question")
    }

    func testQuestionSheetMore() {
        show("09e-question-change", "questionChange", "-route", "question")
        show("09h-question-loosens", "questionChoice", "-route", "question", "-mark", "loosens")
        show("09f-question-unknown", "questionUnknown", "-route", "question")
        show("09g-question-confirm", "questionConfirm", "-route", "question")
        show("09i-question-refused", "questionConfirm", "-route", "question", "-mark", "refused")
        XCTAssertFalse(app.descendants(matching: .any)["questionSheet"].firstMatch.buttons["yes"].exists, "a refused answer is not offered again")
    }

    // MARK: Chat

    func testChat() {
        show("02-chat-dark", "chatStreaming")
        assertAtEnd()
        show("02-chat-light", "chatStreaming", light: true)
        show("02b-chat-diff-dark", "chatStreaming", "-steps", "s-4")
        show("02c-chat-step-loading-dark", "chatStreaming", "-steps", "s-6")
        show("02d-chat-step-detail", "chatStreaming", "-steps", "s-5")
        show("02e-chat-thinking", "chatThinking")
    }

    func testChatEnds() {
        show("02f-chat-step", "chatStep")
        show("02g-chat-finished", "chatFinished")
        show("02h-chat-failed", "chatFailed")
        show("02i-chat-stopped", "chatStopped")
        show("02j-chat-loading", "chatLoading")
    }

    func testChatStates() {
        show("02k-chat-gone", "chatGone")
        show("02l-chat-sending", "chatSending")
        show("02m-chat-not-sent", "chatNotSent")
        show("02n-chat-notice", "chatNotice")
        show("02o-chat-long", "chatLong")
        show("02p-chat-offline", "pcOffline") {
            self.app.collectionViews.buttons.firstMatch.tap()
            _ = self.app.buttons["sliders"].waitForExistence(timeout: 10)
        }
    }

    func testChatLargestText() {
        show("02q-chat-largest-text", "chatFinished", largest: true)
        XCTAssertLessThan(app.buttons["more"].firstMatch.frame.maxY, composer.minY, "opens at the end")
        // Rows this tall are measured late, so opening is repeated.
        for turn in 1...4 {
            show("02q-again-\(turn)", "chatFinished", largest: true)
            let end = app.buttons["more"].firstMatch.frame
            XCTAssertTrue(end.maxY < composer.minY && end.minY > composer.minY - 200, "opens at the end: \(end)")
        }
    }

    func testChatScrolledUp() {
        show("02r-chat-scrolled-up", "chatStreaming") {
            self.app.swipeDown()
            self.app.swipeDown()
        }
        XCTAssertTrue(app.buttons["latest"].waitForExistence(timeout: 10), "scrolled up while a reply runs")
        app.buttons["latest"].tap()
        Thread.sleep(forTimeInterval: 1)
        assertAtEnd()
    }

    func testComposer() {
        show("05-composer-running-dark", "chatStreaming", "-draft", "Skip the snapshot tests, they are slow")
        XCTAssertTrue(app.buttons["queue"].waitForExistence(timeout: 10) && app.buttons["steer"].exists)
        assertAtEnd()
        show("05b-composer-stress-dark", "chatQueued") {
            self.app.descendants(matching: .any)["composer"].firstMatch.tap()
            self.app.typeText("Skip the snapshot tests")
        }
        show("05c-stop-menu-dark", "chatStreaming") { self.app.buttons["stop"].tap() }
        XCTAssertTrue(app.buttons["Stop after this step"].waitForExistence(timeout: 10))
    }

    func testComposerMore() {
        show("05d-stop-stopping", "chatStopping")
        show("05e-composer-idle", "chatFinished", "-draft", "Now write the release note")
        XCTAssertTrue(app.buttons["send"].isEnabled)
        show("05f-composer-largest-text", "chatStreaming", "-draft", "Skip the snapshot tests", largest: true)
        for name in ["queue", "steer"] {
            XCTAssertTrue(app.windows.firstMatch.frame.contains(app.buttons[name].frame), "\(name) is on the screen")
        }
    }

    // MARK: Sheets

    func testChatSheet() {
        show("07-chat-settings-light", "settings", "-route", "settings", light: true)
        show("07b-chat-settings-dark", "settings", "-route", "settings")
        show("07c-permission-waiting", "permissionWaiting", "-route", "settings")
        show("07d-compacting", "compacting", "-route", "settings")
        show("07e-clear-asks", "settings", "-route", "settings") { self.app.buttons["Clear transcript"].tap() }
    }

    func testChatSheetMore() {
        show("07f-access", "access", "-route", "settings") { self.app.buttons["row-Skills and tools"].tap() }
        show("07g-rename", "settings", "-route", "settings") { self.app.buttons["row-Rename"].tap() }
        show("08-helpers-dark", "helpers", "-route", "helpers") { self.app.buttons["helper-helper-1"].tap() }
        show("08b-plan", "plan", "-route", "plan")
        show("08c-plan-queued", "chatQueued", "-route", "plan")
        show("08d-tool-detail", "toolDetail", "-route", "tool")
    }

    func testNewChat() {
        show("06-new-chat-dark", "newChat", "-route", "new", "-draft", "Add a dark mode switch to Settings and remember the choice between launches")
        show("06b-new-chat-shortcuts", "newChat", "-route", "new")
        show("06c-new-chat-starting", "newChatStarting", "-route", "new", "-draft", "Add a dark mode switch")
        show("06d-new-chat-light", "newChat", "-route", "new", light: true)
    }

    func testPC() {
        show("17-pc-page-dark", "pcPage", "-route", "pc")
        show("17b-pc-switch-account-dark", "pcPage", "-route", "pc") { self.app.buttons["account-claude"].tap() }
        show("17c-usage-missing", "usageMissing", "-route", "pc")
        show("17d-update-ready", "updateReady", "-route", "pc")
    }

    func testPCMore() {
        show("17e-updating", "updating", "-route", "pc")
        show("17f-pc-light", "homeQuiet", "-route", "pc", light: true)
        show("17g-defaults", "homeQuiet", "-route", "pc") { self.app.buttons["Defaults for new chats"].tap() }
        show("17h-diagnostics", "homeQuiet", "-route", "pc") { self.app.buttons["Diagnostics"].tap() }
        show("17j-unlink-failed", "unlinkFailed", "-route", "pc") { self.app.swipeUp() }
        show("17i-unlink-asks", "homeQuiet", "-route", "pc") { self.app.buttons["Unlink this iPhone"].tap() }
    }

    func testLink() {
        show("10-link-qr", "scanning")
        show("10b-link-code-expired", "linkExpired")
        show("10c-link-linked", "homeQuiet", "-route", "linked")
        show("10d-link-removed-on-pc", "unlinkedOnPC")
    }

    func testLinkAsks() {
        show("10k-link-from-outside", "scanning", "-route", "incoming")
        XCTAssertTrue(app.buttons["Link"].waitForExistence(timeout: 10) && app.buttons["Cancel"].exists, "a link from outside asks first")
        show("10l-link-replace", "homeQuiet", "-route", "replace")
        XCTAssertTrue(app.buttons["Replace"].waitForExistence(timeout: 10))
        show("10e-link-camera-off", "scanning", "-route", "camera")
    }

    /// The real picker belongs to the system, so these photos come from the app itself. Everything after it is real.
    func testAPhotoOnlyAsks() {
        show("10m-link-photo-asks", "scanning", "-photo", "code") { self.choosePhoto(until: "Link this iPhone?") }
        XCTAssertTrue(shows("8421 0G84"), "the code to compare with the PC")
        XCTAssertTrue(shows("Studio"))
        XCTAssertEqual(linkTitle.label, "Link this iPhone?", "nothing links before the yes")
        app.buttons["Link"].tap()
        waitForTitle("Linking")
    }

    func testAPhotoWithoutOneGoodCodeSaysSo() {
        show("10n-link-photo-unreadable", "scanning", "-photo", "none") { self.choosePhoto(until: "Could not read a code in this photo") }
        XCTAssertTrue(app.buttons["choosePhoto"].isEnabled, "another one can be chosen")
        show("10o-link-photo-expired", "scanning", "-photo", "expired") { self.choosePhoto(until: "The code in this photo expired") }
        show("10p-link-photo-several", "scanning", "-photo", "several") { self.choosePhoto(until: "More than one Apex code in this photo") }
        show("10q-link-photo-foreign", "scanning", "-photo", "foreign", light: true) { self.choosePhoto(until: "No Apex code in this photo") }
        XCTAssertFalse(app.buttons["Link"].exists)
    }

    func testALinkedPhoneReplacesFromAPhoto() {
        show("17k-pc-replace-row", "homeQuiet", "-route", "pc", "-photo", "code") { self.app.swipeUp() }
        app.buttons["Replace this PC"].tap()
        waitForTitle("Scan the code on your PC")
        keep("10r-link-replace-choose")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(linkTitle.waitForNonExistence(timeout: 10), "back with the PC of before")

        show("10s-link-replace-photo-asks", "homeQuiet", "-route", "pc", "-photo", "code") {
            self.app.swipeUp()
            self.app.buttons["Replace this PC"].tap()
            self.waitForTitle("Scan the code on your PC")
            self.app.buttons["choosePhoto"].tap()
            XCTAssertTrue(self.app.buttons["Replace"].waitForExistence(timeout: 60))
        }
        XCTAssertTrue(linkTitle.label.hasPrefix("Replace "))
        XCTAssertTrue(shows("8421 0G84"), "the code to compare with the PC")
        app.buttons["Cancel"].tap()
        waitForTitle("Scan the code on your PC")
        app.buttons["choosePhoto"].tap()
        XCTAssertTrue(app.buttons["Replace"].waitForExistence(timeout: 60))
        app.buttons["Replace"].tap()
        waitForTitle("Linking")
    }

    /// The pinned ask stands below the last row, not on it.
    func testTheReplaceRowStaysClear() {
        show("17l-pc-page-with-ask", "homeBusy", "-route", "pc") { for _ in 0..<3 { self.app.swipeUp() } }
        let pill = app.descendants(matching: .any)["askPill"].firstMatch
        XCTAssertTrue(pill.exists)
        for row in ["Replace this PC", "Unlink this iPhone"] {
            XCTAssertTrue(app.buttons[row].isHittable, row)
            XCTAssertLessThanOrEqual(app.buttons[row].frame.maxY, pill.frame.minY, row)
        }
    }

    /// The same for the pages opened from there. "Notifications" opens the iPhone's own Settings.
    func testThePagesOfThePCStayClear() {
        show("17m-defaults-with-ask", "homeBusy", "-route", "pc") {
            self.app.swipeUp()
            self.app.buttons["Defaults for new chats"].tap()
            XCTAssertTrue(self.app.navigationBars["Defaults for new chats"].waitForExistence(timeout: 10))
            for _ in 0..<2 { self.app.swipeUp() }
        }
        assertAbovePill(app.staticTexts["Effort"].firstMatch, "Effort")

        show("17n-diagnostics-with-ask", "pcLogged", "-route", "pc") {
            self.app.swipeUp()
            self.app.buttons["Diagnostics"].tap()
            XCTAssertTrue(self.app.navigationBars["Diagnostics"].waitForExistence(timeout: 10))
            for _ in 0..<5 { self.app.swipeUp() }
        }
        assertAbovePill(app.cells.containing(.staticText, identifier: "stale").firstMatch, "the last row")
    }

    private func assertAbovePill(_ row: XCUIElement, _ name: String) {
        let pill = app.descendants(matching: .any)["askPill"].firstMatch
        XCTAssertTrue(pill.exists, "the ask shows")
        XCTAssertTrue(row.exists, name)
        XCTAssertLessThanOrEqual(row.frame.maxY, pill.frame.minY, "\(name) ends at \(row.frame.maxY), the ask starts at \(pill.frame.minY)")
    }

    func testLinkWaits() {
        show("10f-linking", "linking")
        show("10g-link-waiting", "linkWaiting")
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 10), "waiting can be given up")
        show("10g-link-waiting-replacing", "homeQuiet", "-route", "replacing")
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 10), "replacing a PC can be given up")
        show("10h-link-not-apex", "linkNotApex")
        show("10i-link-no-network", "linkNoNetwork")
    }

    // MARK: Helpers

    private var linkTitle: XCUIElement { app.staticTexts["linkTitle"].firstMatch }

    private func waitForTitle(_ title: String) {
        let isThere = expectation(for: NSPredicate(format: "label == %@", title), evaluatedWith: linkTitle)
        XCTAssertEqual(XCTWaiter().wait(for: [isThere], timeout: 60), .completed, title)
    }

    private func choosePhoto(until title: String) {
        app.buttons["choosePhoto"].tap()
        waitForTitle(title)
    }

    private func shows(_ text: String) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists
    }

    private func keep(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    /// The end of the reply stands right above the dock, inside the margins.
    /// What is behind a sheet stays in the list of elements.
    private var sheet: XCUIElement { app.descendants(matching: .any)["approvalSheet"].firstMatch }
    /// Allow stays off until the end of a long request was on screen.
    private func readToTheEnd() {
        let allow = sheet.buttons["allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(allow.isEnabled, "a long input is read to its end first")
        XCTAssertTrue(sheet.buttons["deny"].isEnabled)
        for _ in 0..<30 where !allow.isEnabled { app.swipeUp(velocity: .fast) }
        waitForAllow()
    }
    /// A short request can be allowed a moment after it opened.
    private func waitForAllow() {
        let allow = sheet.buttons["allow"].firstMatch
        let isOn = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: allow)
        let result = XCTWaiter().wait(for: [isOn], timeout: 20)
        XCTAssertEqual(result, .completed, "Allow turns on: \(result == .completed ? "" : String(describing: allow.value))")
    }
    private var composer: CGRect { app.descendants(matching: .any)["composer"].firstMatch.frame }

    private func assertAtEnd() {
        let step = app.buttons["step-s-6"].frame, dock = app.buttons["phase"].frame
        XCTAssertEqual(step.minX, 16, accuracy: 1, "side margin")
        XCTAssertTrue((40...120).contains(dock.minY - step.maxY), "from the last step to the dock: \(dock.minY - step.maxY)")
    }

    /// Launches one state, does what is asked there, and keeps the picture.
    private func show(
        _ name: String, _ fixture: String, _ arguments: String..., light: Bool = false, largest: Bool = false,
        settle: TimeInterval = 0.8, then act: () -> Void = {}
    ) {
        XCTContext.runActivity(named: name) { _ in
            app?.terminate()
            app = XCUIApplication()
            app.launchArguments = ["-fixture", fixture, "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-look", light ? "light" : "dark"] + arguments
            if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), name)
            act()
            if settle > 0 { Thread.sleep(forTimeInterval: settle) }
            let picture = XCTAttachment(screenshot: app.screenshot())
            picture.name = name
            picture.lifetime = .keepAlways
            add(picture)
        }
    }
}
