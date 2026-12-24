// Drives the app as a person would, and keeps pictures of it. What the system
// does on every phone has to go on working under our own bars.
import XCTest

final class PhoneTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    private func start(_ name: String, extra: [String] = []) {
        app = XCUIApplication()
        app.launchEnvironment["VAULT_FILE"] = NSTemporaryDirectory() + "vault-\(name)/Vault.db"
        app.launchEnvironment["VAULT_FRESH"] = "1"
        app.launchArguments = extra
        app.launch()
    }

    private func picture(_ name: String) {
        Thread.sleep(forTimeInterval: 0.6)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func type(_ text: String, into e: XCUIElement) {
        XCTAssertTrue(e.waitForExistence(timeout: 5), "\(e)")
        e.tap()
        e.typeText(text)
    }

    private func makeVault() {
        XCTAssertTrue(app.buttons["Start"].waitForExistence(timeout: 20))
        app.buttons["Start"].tap()
        type("invented passphrase", into: app.secureTextFields["secret-1"])
        type("invented passphrase", into: app.secureTextFields["secret-2"])
        app.swipeDown()
        app.buttons["Make the vault"].tap()
        XCTAssertTrue(app.buttons["New"].waitForExistence(timeout: 30))
    }

    private func addLogin(_ name: String, _ user: String) {
        app.buttons["New"].tap()
        type(name, into: app.textFields["new-1"])
        type(user, into: app.textFields["new-4"])
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["title"].waitForExistence(timeout: 5))
        app.buttons["back"].tap()
        XCTAssertTrue(app.buttons["row-\(name)"].waitForExistence(timeout: 5))
    }

    private var tabs: (vault: XCUIElement, health: XCUIElement, settings: XCUIElement) {
        (app.buttons["tab-Vault"], app.buttons["tab-Health"], app.buttons["tab-Settings"])
    }

    func testTour() {
        start("tour")
        XCTAssertTrue(app.buttons["Start"].waitForExistence(timeout: 20))
        picture("1-welcome")
        makeVault()
        picture("2-empty")
        app.buttons["New"].tap()
        XCTAssertTrue(app.textFields["new-1"].waitForExistence(timeout: 5))
        picture("3-new")
        type("Electric company", into: app.textFields["new-1"])
        type("anna@example.com", into: app.textFields["new-4"])
        type("power.example.com", into: app.textFields["new-5"])
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["title"].waitForExistence(timeout: 5))
        picture("4-entry")
        app.buttons["Show password"].tap()
        picture("5-shown")
        app.buttons["Copy password"].tap()
        XCTAssertTrue(app.staticTexts["message"].label.contains("30 seconds"))
        app.buttons["Hide password"].tap()

        // Changing a value in its place, and taking that back.
        app.buttons["field-4"].tap()
        let input = app.textFields["input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.typeText("x\n")
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["field-4"].value as? String, "anna@example.comx")
        app.buttons["Undo"].tap()
        XCTAssertEqual(app.buttons["field-4"].value as? String, "anna@example.com")
        app.buttons["field-20"].tap()
        XCTAssertTrue(app.buttons["Replace password"].waitForExistence(timeout: 5))
        picture("6-replace")
        app.buttons["Cancel"].tap()

        app.buttons["back"].tap()
        for (n, u) in [("Courier", "anna@example.com"), ("Library", "20441877"), ("Mail", "anna@example.com")] { addLogin(n, u) }
        picture("7-list")
        tabs.health.tap()
        picture("8-health")
        tabs.settings.tap()
        picture("9-settings")
        app.terminate()
        app.launchEnvironment["VAULT_FRESH"] = nil
        app.launchEnvironment["VAULT_DARK"] = "1"
        app.launch()
        type("invented passphrase\n", into: app.secureTextFields["secret-0"])
        XCTAssertTrue(app.buttons["row-Mail"].waitForExistence(timeout: 20))
        picture("10-dark-list")
        app.buttons["row-Mail"].tap()
        picture("11-dark-entry")
    }

    func testWhatPhonesDo() {
        start("behaves")
        makeVault()
        for n in ["Aa", "Bb", "Cc"] { addLogin(n, "anna") }
        let row = app.buttons["row-Bb"], title = app.buttons["title"]

        // Swiping back, and changing one's mind halfway.
        row.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)),
                   withVelocity: 60, thenHoldForDuration: 0.4)
        XCTAssertTrue(title.waitForExistence(timeout: 3) && title.isHittable, "a short swipe stays")
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "swiping back goes back")

        // Each tab keeps its place, and tapping the open one returns to its start.
        row.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        tabs.settings.tap()
        XCTAssertTrue(app.buttons["Lock now"].waitForExistence(timeout: 5))
        tabs.vault.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5), "the tab kept its place")
        tabs.vault.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "tapping it again returns to the list")

        // Actions behind a row, and under a long touch.
        row.swipeLeft()
        XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: 5))
        picture("20-swipe-actions")
        app.buttons["Copy"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == 'message' AND label CONTAINS '30 seconds'"))
            .firstMatch.waitForExistence(timeout: 5), "copying from behind a row")
        XCTAssertTrue(app.buttons["Copy"].waitForNonExistence(timeout: 5))
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Copy sign-in name"].waitForExistence(timeout: 5))
        XCTAssertFalse(title.exists, "a long touch opens the menu and not the entry")
        picture("21-long-touch")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()

        // Pulling down brings the search field.
        XCTAssertFalse(app.textFields["search"].exists)
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        type("cc", into: app.textFields["search"])
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "the search narrows the list")
        picture("22-search")
        app.buttons["Clear"].tap()

        // Swiping the sheet away asks about what was typed, and it comes back.
        app.buttons["New"].tap()
        type("Gym", into: app.textFields["new-1"])
        app.buttons["Cancel"].coordinate(withNormalizedOffset: CGVector(dx: 2.5, dy: 0.2))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        XCTAssertTrue(app.buttons["Keep it for later"].waitForExistence(timeout: 5), "swiping away asks first")
        picture("23-keep-draft")
        app.buttons["Keep it for later"].tap()
        XCTAssertTrue(app.buttons["New"].waitForExistence(timeout: 5))
        app.buttons["New"].tap()
        XCTAssertTrue(app.textFields["new-1"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["new-1"].value as? String, "Gym")
        app.buttons["Cancel"].tap()
        app.buttons["Discard"].tap()

        // Locking leaves nothing on the screen.
        tabs.settings.tap()
        app.buttons["Lock now"].tap()
        XCTAssertTrue(app.buttons["Unlock"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["row-Bb"].exists)
        picture("24-locked")
        type("wrong\n", into: app.secureTextFields["secret-0"])
        XCTAssertTrue(app.staticTexts["problem"].waitForExistence(timeout: 20))
        type("invented passphrase\n", into: app.secureTextFields["secret-0"])
        XCTAssertTrue(app.buttons["New"].waitForExistence(timeout: 20))
    }

    /// Which kind of row leaves a long touch to its menu.
    func testLongTouchOnBothKinds() {
        for kind in ["press", "tap"] {
            start("rows-\(kind)")
            app.terminate()
            app.launchEnvironment["VAULT_ROWS"] = kind == "press" ? "1" : nil
            app.launch()
            makeVault()
            addLogin("Aa", "anna")
            app.buttons["row-Aa"].press(forDuration: 1.2)
            picture("50-\(kind)")
            print("LONGTOUCH \(kind): entry \(app.buttons["title"].exists), menu \(app.buttons["Copy sign-in name"].exists)")
        }
    }

    private func starting(_ words: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
    }

    /// iOS asks once whether Vault may use Face ID.
    private func allowFaces() {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for name in ["Allow", "OK"] where board.buttons[name].waitForExistence(timeout: 2) { board.buttons[name].tap() }
    }

    /// The simulator's stand-in for a face is started by the workflow. The
    /// extension's screen runs inside the app here, with the extension's code.
    func testFaceAndFilling() throws {
        start("face")
        makeVault()
        app.buttons["New"].tap()
        type("Electric company", into: app.textFields["new-1"])
        type("anna@example.com", into: app.textFields["new-4"])
        type("power.co.uk", into: app.textFields["new-5"])
        app.buttons["Save"].tap()
        app.buttons["back"].tap()
        addLogin("Library", "20441877")

        tabs.settings.tap()
        let face = starting("Face ID")
        try XCTSkipUnless(face.waitForExistence(timeout: 5), "this simulator has no face")
        face.tap()
        type("wrong", into: app.secureTextFields["ask-0"])
        app.buttons["Turn on"].tap()
        XCTAssertTrue(app.buttons["OK"].waitForExistence(timeout: 20))
        app.buttons["OK"].tap()
        face.tap()
        type("invented passphrase", into: app.secureTextFields["ask-0"])
        app.buttons["Turn on"].tap()
        XCTAssertTrue(starting("Suggestions above").waitForExistence(timeout: 20))
        picture("40-face-settings")
        app.buttons["Lock now"].tap()
        XCTAssertTrue(app.buttons["Use Face ID"].waitForExistence(timeout: 5))
        picture("41-locked-face")
        app.buttons["Use Face ID"].tap()
        allowFaces()
        XCTAssertTrue(tabs.vault.waitForExistence(timeout: 20))

        app.terminate()
        app.launchEnvironment["VAULT_FRESH"] = nil
        app.launchEnvironment["VAULT_FILL"] = "https://www.power.co.uk/login"
        app.launch()
        let row = app.buttons["fill-Electric company"]
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["For this site"].exists)
        picture("42-fill")
        row.tap()
        XCTAssertTrue(app.staticTexts["given"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["given"].label.contains("anna@example.com"))
    }

    func testLargestLetters() {
        start("large", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(app.buttons["Start"].waitForExistence(timeout: 20))
        picture("30-large-welcome")
        makeVault()
        addLogin("Electric company", "anna@example.com")
        picture("31-large-list")
        app.buttons["row-Electric company"].tap()
        picture("32-large-entry")
        tabs.settings.tap()
        picture("33-large-settings")
    }
}
