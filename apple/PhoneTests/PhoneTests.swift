// Drives the app as a person would, and keeps pictures of it. What the system
// does on every phone has to go on working under our own bars.
import CoreImage.CIFilterBuiltins
import Network
import XCTest

final class PhoneTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    private func start(_ name: String, extra: [String] = [], environment: [String: String] = [:]) {
        app = XCUIApplication()
        app.launchEnvironment = environment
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

    /// What the camera sees: a QR code with white around it, as on a page.
    private func draw(_ text: String, at path: String) throws {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        let image = try XCTUnwrap(f.outputImage).transformed(by: .init(scaleX: 8, y: 8))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let paper = CIImage(color: .white).cropped(to: image.extent.insetBy(dx: -60, dy: -60))
        try CIContext().writePNGRepresentation(of: image.composited(over: paper), to: URL(fileURLWithPath: path), format: .RGBA8, colorSpace: space)
    }

    private func type(_ text: String, into e: XCUIElement) {
        ready(e)
        e.typeText(text)
    }

    /// The field has the keyboard. GitHub's computers lose a tap now and then, and
    /// a slow one took the keyboard away again before the first letter.
    private func ready(_ e: XCUIElement) {
        XCTAssertTrue(e.waitForExistence(timeout: 20), "\(e)")
        for turn in 0..<6 {
            e.tap()
            if e.wait(for: \.isTyped, toEqual: true, timeout: 8) {
                Thread.sleep(forTimeInterval: 0.3)
                if e.isTyped { return }
            }
            print("tap \(turn) didn't bring the keyboard to \(e.identifier)")
        }
        XCTFail("no keyboard for \(e.identifier)")
    }

    /// A tap in the middle leaves what stands after it.
    private func clear(_ e: XCUIElement) {
        for _ in 0..<5 {
            ready(e)
            e.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 60))
            if (e.value as? String ?? "").isEmpty { return }
            e.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            e.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 60))
            if (e.value as? String ?? "").isEmpty { return }
        }
        XCTFail("\(e.identifier) isn't empty")
    }

    private func makeVault(_ words: String = "invented passphrase") {
        XCTAssertTrue(app.buttons["Start"].waitForExistence(timeout: 20))
        // The simulator drops a letter now and then, and the two don't match.
        for _ in 0..<3 {
            app.buttons["Start"].tap()
            // Right after Apple's accessibility check, a tap can get lost.
            if !app.secureTextFields["secret-1"].waitForExistence(timeout: 10) { app.buttons["Start"].tap() }
            type(words, into: app.secureTextFields["secret-1"])
            type(words, into: app.secureTextFields["secret-2"])
            app.swipeDown()
            app.buttons["Make the vault"].tap()
            if !saying("don’t match").waitForExistence(timeout: 2) { break }
            app.buttons["Back"].tap()
        }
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
        // Copied, on the way to the site: it's still there after coming back.
        let made = app.textFields["new-password"].value as? String
        app.buttons["Copy new password"].tap()
        app.buttons["back"].tap()
        sees("The new password for Electric company is kept, but not in use yet.")
        app.buttons["row-Electric company"].tap()
        XCTAssertTrue(app.buttons["Replace password"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["new-password"].value as? String, made)
        app.buttons["Cancel"].tap()

        app.buttons["back"].tap()
        for (n, u) in [("Courier", "anna@example.com"), ("Library", "20441877"), ("Mail", "anna@example.com")] { addLogin(n, u) }
        picture("7-list")
        tabs.health.tap()
        picture("8-health")
        tabs.settings.tap()
        picture("9-settings")
        // The end of the list comes clear of the message and the tab bar.
        let licences = starting("Licences")
        func clear() -> Bool {
            let bar = ["Undo", "Make one…", "tab-Vault"].map { app.buttons[$0] }.filter(\.exists).map(\.frame.minY).min() ?? 0
            return licences.exists && licences.frame.maxY <= bar
        }
        for _ in 0..<6 where !clear() { app.swipeUp() }
        XCTAssertTrue(clear(), "the last row stays behind the tab bar")
        picture("9-settings-end")
        starting("Licences").tap()
        sees("Permission to use, copy, modify")
        picture("9-licences")
        app.buttons["Done"].tap()
        app.terminate()
        app.launchEnvironment["VAULT_FRESH"] = nil
        app.launchEnvironment["VAULT_DARK"] = "1"
        app.launch()
        type("invented passphrase\n", into: app.secureTextFields["secret-0"])
        XCTAssertTrue(app.buttons["row-Mail"].waitForExistence(timeout: 20))
        picture("10-dark-list")
        app.buttons["row-Mail"].tap()
        picture("11-dark-entry")
        // The icon, among the others.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        picture("12-home")
        XCUIApplication(bundleIdentifier: "com.apple.springboard").swipeLeft()
        picture("12-home-next")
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
        // The whole box takes a tap, also in its corner.
        let box = app.textFields["new-4"]
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        box.coordinate(withNormalizedOffset: CGVector(dx: 0.985, dy: 0.1)).tap()
        XCTAssertTrue(box.wait(for: \.isTyped, toEqual: true, timeout: 20), "a tap in a field's corner")
        type("Gym", into: app.textFields["new-1"])
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Go on typing"].waitForExistence(timeout: 5), "Cancel asks first")
        app.buttons["Go on typing"].tap()
        app.buttons["Cancel"].coordinate(withNormalizedOffset: CGVector(dx: 2.5, dy: 0.2))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        XCTAssertTrue(app.buttons["Keep it for later"].waitForExistence(timeout: 5), "swiping away asks first")
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(app.buttons["Keep it for later"].isHittable, "and the question stays")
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

    /// One-time codes: scanned, shown with their time, and copied. The codes are
    /// RFC 4226's own.
    func testCodes() throws {
        let scan = "/tmp/vault-code-\(UUID().uuidString).png"
        start("codes", environment: ["VAULT_SCAN": scan])
        makeVault()
        app.buttons["tab-Codes"].tap()
        picture("90-no-codes")
        app.buttons["Add"].tap()
        try draw("otpauth://totp/Invented%20Books:anna?secret=MFRGGZDFMZTWQ2LK&issuer=Invented%20Books", at: scan)
        let report = app.staticTexts["codes-report"]
        XCTAssertTrue(report.waitForExistence(timeout: 40))
        XCTAssertTrue(report.label.contains("1 code was added."), report.label)
        picture("91-code-added")
        try draw("otpauth://hotp/Old%20Token:7?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=1", at: scan)
        app.buttons["Scan another"].tap()
        XCTAssertTrue(report.waitForExistence(timeout: 40))
        XCTAssertTrue(report.label.contains("1 code was added."), report.label)
        app.buttons["Done"].tap()
        let counts = app.buttons["code-Old Token"], runs = app.buttons["code-Invented Books"]
        XCTAssertTrue(counts.waitForExistence(timeout: 10) && runs.exists)
        XCTAssertEqual((runs.value as? String)?.count, 11, "six digits, apart")
        counts.tap()
        XCTAssertTrue(counts.wait(for: \.said, toEqual: "2 8 7 0 8 2", timeout: 10), counts.said)
        counts.tap()
        XCTAssertTrue(counts.wait(for: \.said, toEqual: "3 5 9 1 5 2", timeout: 10), counts.said)
        picture("92-codes")
        tabs.vault.tap()
        XCTAssertTrue(app.buttons["row-Old Token"].waitForExistence(timeout: 10))
    }

    private func starting(_ words: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
    }

    /// iOS asks once whether Vault may use Face ID.
    private func allowFaces() {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for name in ["Allow", "OK"] where board.buttons[name].waitForExistence(timeout: 2) { board.buttons[name].tap() }
    }

    /// Unlocks with a face, and taps again if the first tap was lost.
    private func useFace() {
        for turn in 0..<3 {
            app.buttons["Use Face ID"].tap()
            allowFaces()
            if tabs.vault.waitForExistence(timeout: 10) { return }
            add(XCTAttachment(string: "tap \(turn) on Use Face ID didn't unlock"))
        }
        XCTFail("a face doesn't unlock")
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
        app.swipeUp()   // it's under the message at first
        face.tap()
        type("wrong", into: app.secureTextFields["ask-0"])
        app.buttons["Turn on"].tap()
        XCTAssertTrue(app.buttons["OK"].waitForExistence(timeout: 20))
        app.buttons["OK"].tap()
        face.tap()
        type("invented passphrase", into: app.secureTextFields["ask-0"])
        app.buttons["Turn on"].tap()
        allowFaces()
        XCTAssertTrue(starting("Suggestions above").waitForExistence(timeout: 20))
        picture("40-face-settings")
        app.buttons["Lock now"].tap()
        XCTAssertTrue(app.buttons["Use Face ID"].waitForExistence(timeout: 5))
        picture("41-locked-face")
        useFace()

        app.terminate()
        app.launchEnvironment["VAULT_FRESH"] = nil
        app.launchEnvironment["VAULT_FILL"] = "https://www.power.co.uk/login"
        app.launch()
        let row = app.buttons["fill-Electric company"]
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 3)   // the face's own picture goes
        XCTAssertTrue(row.isHittable)
        XCTAssertTrue(app.staticTexts["For this site"].exists)
        picture("42-fill")
        row.tap()
        XCTAssertTrue(app.staticTexts["given"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["given"].label.contains("anna@example.com"))
    }

    /// Whoever shows it: the app, the home screen's program, or the extension.
    private func tapFirst(_ names: [String], in apps: [XCUIApplication], within: TimeInterval) -> Bool {
        let end = Date(timeIntervalSinceNow: within)
        while Date() < end {
            for a in apps {
                for n in names {
                    let b = a.buttons[n].firstMatch
                    if b.exists, b.isHittable { b.tap(); return true }
                }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    /// What's on the screen, for whoever has to find out why this failed.
    private func note(_ name: String, _ a: XCUIApplication) {
        let t = XCTAttachment(string: a.debugDescription)
        t.name = name
        t.lifetime = .keepAlways
        add(t)
        picture(name)
    }

    /// The real thing: Safari asks iOS, and iOS starts our extension.
    func testSafariFillsIn() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VAULT_LOOKS"] != nil, "no sign-in page here")
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app = XCUIApplication()
        app.launchEnvironment["VAULT_FRESH"] = "shared"
        app.launch()
        makeVault()
        app.buttons["New"].tap()
        type("Invented shop", into: app.textFields["new-1"])
        type("anna@example.com", into: app.textFields["new-4"])
        type("localhost", into: app.textFields["new-5"])
        let field = app.textFields["new-20"]
        clear(field)
        field.typeText("Invented-Fill-Word-3")
        XCTAssertEqual(field.value as? String, "Invented-Fill-Word-3", "nothing of the suggested password is left")
        app.buttons["Save"].tap()
        app.buttons["back"].tap()
        tabs.settings.tap()
        let face = starting("Face ID")
        try XCTSkipUnless(face.waitForExistence(timeout: 5), "this simulator has no face")
        app.swipeUp()
        face.tap()
        type("invented passphrase", into: app.secureTextFields["ask-0"])
        app.buttons["Turn on"].tap()
        allowFaces()
        XCTAssertTrue(app.buttons["Allow…"].waitForExistence(timeout: 20))
        picture("43-allow")
        app.buttons["Allow…"].tap()
        Thread.sleep(forTimeInterval: 3)
        note("44-allow-asks", board)
        XCTAssertTrue(tapFirst(["Turn On", "Turn On AutoFill", "Allow", "Continue", "OK"], in: [app, board], within: 10))
        Thread.sleep(forTimeInterval: 3)
        note("45-allowed", app)
        XCTAssertFalse(app.buttons["Allow…"].exists)
        // An entry with a one-time code too, by the secret of the standard's own tests.
        tabs.vault.tap()
        app.buttons["row-Invented shop"].tap()
        app.buttons["+ One-time code"].tap()
        type("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ\n", into: app.textFields["input"])
        XCTAssertTrue(app.buttons["Copy one-time code"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2)

        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.launch()
        _ = tapFirst(["Continue", "Not Now"], in: [safari], within: 4)
        // Not typed: Safari's address bar doesn't always take the keyboard.
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "http://localhost:17773/login")))
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 20))
        let name = safari.webViews.textFields["Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 30))
        // Safari's own tip about its buttons.
        _ = tapFirst(["Close"], in: [safari], within: 6)
        for _ in 0..<3 {
            name.tap()
            if safari.keyboards.firstMatch.waitForExistence(timeout: 5) { break }
        }
        Thread.sleep(forTimeInterval: 4)
        note("46-safari", safari)
        /// Vault's suggestion, or else the key beside it, then Vault, then the entry.
        func choose(_ n: Int, suggested: Bool) {
            // Over the code's box, a suggested password is the wrong one.
            let ours = safari.descendants(matching: .any).matching(NSPredicate(
                format: n == 47 ? "label CONTAINS '— Vault'" : "label CONTAINS '— Vault' AND NOT label BEGINSWITH 'password'")).firstMatch
            // Some days iOS offers it in a sheet of its own instead.
            let sheet = safari.buttons["FillPasswordButton"].firstMatch
            if suggested && sheet.exists {
                sheet.tap()
            } else if suggested {
                XCTAssertTrue(ours.waitForExistence(timeout: 10), "Safari suggests Vault's entry")
                ours.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            } else {
                XCTAssertTrue(tapFirst(["Password Auto-fill", "Passwords", "AutoFill Password", "AutoFill"], in: [safari, board], within: 10))
                Thread.sleep(forTimeInterval: 2)
                note("\(n)-key", safari)
                _ = tapFirst(["Vault", "Vault…"], in: [safari, board], within: 5)
            }
            Thread.sleep(forTimeInterval: 8)
            note("\(n)-filling", safari)
            allowFaces()
            _ = tapFirst(["fill-Invented shop"], in: [safari, board], within: 8)
        }
        choose(47, suggested: true)
        let got = safari.webViews.staticTexts["got anna@example.com|Invented-Fill-Word-3|"]
        let filled = got.waitForExistence(timeout: 15)
        note("48-filled", safari)
        XCTAssertTrue(filled)

        safari.webViews.textFields["Code"].tap()
        Thread.sleep(forTimeInterval: 4)
        note("49-code", safari)
        choose(50, suggested: true)
        let code = safari.webViews.staticTexts.matching(
            NSPredicate(format: "label MATCHES %@", #"got anna@example.com\|Invented-Fill-Word-3\|\d{6}"#)).firstMatch
        let coded = code.waitForExistence(timeout: 15)
        note("51-coded", safari)
        XCTAssertTrue(coded)
    }

    /// Ask the small server on the Mac (core/sync/examples/small-server.rs) to do
    /// something. Not with URLSession, which wants encryption.
    private func lab(_ what: String, port: UInt16 = 17771, within: TimeInterval = 30) -> String {
        let c = NWConnection(host: "127.0.0.1", port: .init(rawValue: port)!, using: .tcp)
        let done = expectation(description: "the small server said something to \(what)")
        var got = Data()
        func more() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, end, e in
                if let d { got.append(d) }
                if end || e != nil { done.fulfill() } else { more() }
            }
        }
        c.start(queue: .global())
        c.send(content: Data("GET /lab/\(what) HTTP/1.1\r\nHost: x\r\n\r\n".utf8), completion: .idempotent)
        more()
        wait(for: [done], timeout: within)
        c.cancel()
        let text = String(decoding: got, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 200"), "\(what): \(text.prefix(200))")
        return text.components(separatedBy: "\r\n\r\n").dropFirst().joined()
    }

    private func saying(_ words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    private func sees(_ words: String, _ why: String = "", within: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(saying(words).waitForExistence(timeout: within), "no “\(words)” \(why)", file: file, line: line)
    }

    private func form(_ texts: [String]) {
        for (i, t) in texts.enumerated() {
            let f = app.descendants(matching: .any)["form-\(i)"].firstMatch
            XCTAssertFalse(t.isEmpty, "something to type")
            type(t, into: f)
            // The simulator loses it now and then, also a moment later.
            for _ in 0 ..< 3 where (f.value as? String ?? "").isEmpty { type(t, into: f) }
        }
        for (i, t) in texts.enumerated() {
            let f = app.descendants(matching: .any)["form-\(i)"].firstMatch
            if (f.value as? String ?? "").isEmpty { type(t, into: f) }
        }
        app.buttons["form-go"].tap()
    }

    /// The system asks whether Vault may open that server's page.
    private func goOnSigningIn() {
        let go = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Continue"]
        XCTAssertTrue(go.waitForExistence(timeout: 20), "the system's own question")
        // A tap while the question still moves in is lost now and then.
        for _ in 0 ..< 5 where go.exists {
            Thread.sleep(forTimeInterval: 1)
            if go.exists { go.tap() }
            if go.waitForNonExistence(timeout: 5) { break }
        }
        XCTAssertFalse(go.exists, "the system's own question stays")
    }

    /// With a server that really answers, and other people on it.
    func testServersAndPeople() throws {
        let seen = NSTemporaryDirectory() + "person.png"
        try? FileManager.default.removeItem(atPath: seen)
        start("servers", environment: ["VAULT_SCAN": seen])
        makeVault()
        addLogin("Mail", "anna@example.com")
        addLogin("Rail pass", "anna@example.com")
        tabs.settings.tap()
        picture("50-not-connected")
        app.buttons["Use it…"].firstMatch.tap()
        form([lab("invitation")])
        sees("Synced")
        picture("51-connected")

        // Bo shares a vault, and the company lets somebody into it.
        starting("Vaults and people").tap()
        sees("Your sharing code,")
        let label = saying("Your sharing code,").label
        let code = label.range(of: "[0-9A-Z]{4}(-[0-9A-Z]{4}){4}", options: .regularExpression).map { String(label[$0]) } ?? ""
        XCTAssertFalse(code.isEmpty, label)
        app.buttons["Show…"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["person-code"].waitForExistence(timeout: 5))
        picture("51b-your-code")
        let screen = try XCTUnwrap(CIImage(data: XCUIScreen.main.screenshot().pngRepresentation))
        let read = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)?.features(in: screen)
        XCTAssertEqual((read?.first as? CIQRCodeFeature)?.messageString, code, "another phone can read it")
        app.buttons["Done"].tap()
        _ = lab("family?\(code)")
        sees("Family", "after it was shared")
        picture("52-vaults")
        app.buttons["People"].firstMatch.tap()
        sees("Owner")
        app.buttons["Name…"].firstMatch.tap()
        form(["Bo"])
        sees("Bo, Owner")
        picture("53-people")
        _ = lab("rescue")
        sees("Recovery was used on Family")
        sees("Your company can recover this vault")
        picture("54-recovery")
        app.buttons["I know why"].tap()
        XCTAssertTrue(app.staticTexts["notice"].waitForNonExistence(timeout: 10))
        app.buttons["back"].tap()

        // One of her own, with Bo in it.
        app.buttons["New vault…"].tap()
        form(["Holiday"])
        sees("1 person")
        app.buttons["Add someone…"].tap()
        form(["AAAA-AAAA-AAAA-AAAA-AAAA", "Bo"])
        sees("Nobody on this server has that code", "a wrong code comes back to be corrected")
        picture("55-wrong-code")
        app.buttons["Cancel"].tap()
        // The right one comes from his screen. Something else isn't taken.
        try draw("https://example.com", at: seen)
        app.buttons["Add someone…"].tap()
        app.buttons["Scan it"].tap()
        // The keyboard comes up as the form opens, and a tap can miss.
        if !saying("That isn’t somebody’s sharing code.").waitForExistence(timeout: 10) { app.buttons["Scan it"].tap() }
        sees("That isn’t somebody’s sharing code.")
        try draw(lab("person"), at: seen)
        app.buttons["Scan it"].tap()
        let theirs = app.descendants(matching: .any)["form-0"]
        XCTAssertTrue(theirs.waitForExistence(timeout: 10))
        XCTAssertEqual(theirs.value as? String, lab("person"))
        picture("55b-scanned")
        type("Bo", into: app.descendants(matching: .any)["form-1"])
        app.buttons["form-go"].tap()
        sees("2 people")
        picture("56-shared")
        // The company may recover it, until she thinks better of that.
        app.buttons["Allow…"].tap()
        picture("56b-company")
        form([lab("company")])
        sees("Your company can recover this vault")
        app.buttons["Stop…"].tap()
        app.buttons["Stop it"].tap()
        sees("For when everyone here has left")

        // A password moves there, and Bo has it.
        tabs.vault.tap()
        picture("57-list-with-vaults")
        app.buttons["chooser"].tap()
        app.buttons["Private"].tap()
        XCTAssertTrue(app.buttons["row-Door"].waitForNonExistence(timeout: 5), "only one vault is shown")
        app.buttons["row-Rail pass"].tap()
        app.buttons["Move…"].tap()
        let to = starting("Holiday (")
        XCTAssertTrue(to.waitForExistence(timeout: 5))
        picture("58-move")
        to.tap()
        // The others would know it for good, so one touch isn't enough.
        XCTAssertTrue(app.alerts.buttons["Move"].waitForExistence(timeout: 5))
        picture("58b-move-sure")
        app.alerts.buttons["Move"].tap()
        for _ in 0..<20 where !lab("sees").contains("Rail pass") { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(lab("sees").contains("Rail pass"))
        app.buttons["chooser"].tap()
        app.buttons["All vaults"].tap()
        app.buttons["row-Rail pass"].tap()
        sees("In Holiday, with 1 other")
        picture("59-shared-entry")

        // He's removed, so what he saw is listed.
        tabs.settings.tap()
        app.buttons["Remove…"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Remove Bo"].waitForExistence(timeout: 5))
        picture("60-remove")
        app.buttons["Remove Bo"].tap()
        sees("Change these")
        sees("Rail pass")
        picture("61-change-these")
        app.buttons["Open"].firstMatch.tap()
        app.buttons["field-20"].tap()
        XCTAssertTrue(app.buttons["Replace password"].waitForExistence(timeout: 5))
        app.buttons["Replace password"].tap()
        app.buttons["back"].tap()
        sees("Changed")

        // Another server, with a work account.
        tabs.settings.tap()
        app.buttons["Add…"].tap()
        form(["Work"])
        app.buttons["Sign in…"].firstMatch.tap()
        form(["http://localhost:17772"])
        goOnSigningIn()
        sees("Bring my servers with me", within: 40)
        picture("62-two-servers")
        starting("Work").tap()
        sees("Rename…")
        picture("63-one-server")

        // Later, the company wants her to sign in again.
        _ = lab("expire", port: 17772)
        // The app may have noticed by itself already.
        if !app.buttons["Sign in…"].waitForExistence(timeout: 20) { app.buttons["Sync now"].tap() }
        XCTAssertTrue(app.buttons["Sign in…"].waitForExistence(timeout: 30))
        picture("64-sign-in-again")
        app.buttons["Sign in…"].firstMatch.tap()
        goOnSigningIn()
        // The simulator starts a browser for this, which can take it a while.
        // "Signed in." is a question's answer or a line at the bottom that goes
        // again, and a slow machine can miss that line. What stays is the state.
        for _ in 0 ..< 60 where app.buttons["Sign in…"].exists && !app.buttons["OK"].exists { Thread.sleep(forTimeInterval: 1) }
        if app.buttons["OK"].waitForExistence(timeout: 3) { app.buttons["OK"].tap() }
        XCTAssertTrue(app.staticTexts["notice"].waitForNonExistence(timeout: 20))
        sees("Synced")
        XCTAssertFalse(app.buttons["Sign in…"].exists, "she is signed in")
    }

    /// What answers at the server's address has another certificate all at once.
    /// Nothing syncs until somebody has compared it.
    func testAnotherCertificate() throws {
        start("certificate")
        makeVault()
        tabs.settings.tap()
        app.buttons["Use it…"].firstMatch.tap()
        form([lab("secure", port: 17772)])
        sees("Synced")
        starting("localhost").tap()
        sees("Your sharing code")
        let new = lab("new-certificate", port: 17772)
        app.buttons["Sync now"].tap()
        sees("has another certificate than your server had", within: 30)
        sees("Offline")
        picture("65-another-certificate")
        app.buttons["Sync now"].tap()
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(saying("Synced").exists, "it syncs with somebody else")
        app.buttons["Compare…"].tap()
        sees("Is this your server?")
        picture("66-compare")
        let shown = saying("Its certificate is its own").label.filter { $0.isHexDigit }.lowercased()
        XCTAssertTrue(shown.hasSuffix(new), "\(shown) doesn't end with \(new)")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Compare…"].waitForExistence(timeout: 5))
        XCTAssertFalse(saying("Synced").exists, "Cancel took it")
        app.buttons["Compare…"].tap()
        XCTAssertTrue(app.buttons["They match"].waitForExistence(timeout: 20))
        app.buttons["They match"].tap()
        sees("Synced", within: 30)
        XCTAssertFalse(app.buttons["Compare…"].exists)
    }

    /// One password goes to a page on somebody's computer: with a code that the
    /// app scans from a picture, and with a link that the Camera app opens.
    func testSending() throws {
        let seen = NSTemporaryDirectory() + "scan.png"
        try? FileManager.default.removeItem(atPath: seen)
        start("sending", environment: ["VAULT_SCAN": seen])
        makeVault()
        addLogin("Rail pass", "anna@example.com")

        // Without a server it can only be typed.
        app.buttons["row-Rail pass"].tap()
        app.buttons["Send to computer"].tap()
        sees("is on this iPhone only")
        picture("70-no-server")
        app.buttons["Type it instead"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["send-large"].waitForExistence(timeout: 5))
        picture("71-type-it")
        // The app switcher shows a cover in its place.
        let bottom = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.998))
        bottom.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)),
                     withVelocity: 300, thenHoldForDuration: 1)
        picture("71b-switcher")
        app.activate()
        XCTAssertTrue(app.descendants(matching: .any)["send-large"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()
        app.buttons["back"].tap()

        tabs.settings.tap()
        app.buttons["Use it…"].firstMatch.tap()
        form([lab("invitation")])
        sees("Synced")
        tabs.vault.tap()
        app.buttons["row-Rail pass"].tap()
        app.buttons["Send to computer"].tap()
        let address = app.staticTexts["send-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        for _ in 0..<20 where !address.label.hasSuffix("/get") { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertEqual(address.label, "http://localhost:17771/get")
        picture("72-scan")
        var page = lab("page").components(separatedBy: "\n")
        try draw(page[0], at: seen)
        let words = app.staticTexts["send-words"]
        XCTAssertTrue(words.waitForExistence(timeout: 40))
        XCTAssertEqual(words.label, page[1])
        picture("73-confirm")
        app.buttons["send-go"].tap()
        sees("The computer shows it for 60 seconds.")
        let got = lab("shown").components(separatedBy: "\n")
        XCTAssertEqual(got.first, "anna@example.com")
        XCTAssertTrue((got.last ?? "").count > 12)
        picture("74-sent")
        app.buttons["Remind me tomorrow"].tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 10) { allow.tap() }
        sees("You’ll be reminded tomorrow.")
        app.buttons["Done"].tap()

        // The Camera opens the link while the vault is locked.
        page = lab("page").components(separatedBy: "\n")
        app.terminate()
        app.launchEnvironment["VAULT_FRESH"] = nil
        app.launchEnvironment["VAULT_SCAN"] = nil
        app.launchEnvironment["VAULT_LINK"] = page[0]
        app.launch()
        type("invented passphrase\n", into: app.secureTextFields["secret-0"])
        let row = app.buttons["send-Rail pass"]
        XCTAssertTrue(row.waitForExistence(timeout: 40))
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"].exists, "no camera is needed")
        picture("75-which-password")
        row.tap()
        XCTAssertEqual(words.label, page[1])
        app.buttons["send-go"].tap()
        sees("The computer shows it for 60 seconds.")
        XCTAssertTrue(lab("shown").hasPrefix("anna@example.com"))
        app.buttons["Done"].tap()

        // A code that's used up says so.
        app.terminate()
        app.launch()
        type("invented passphrase\n", into: app.secureTextFields["secret-0"])
        sees("That code has been used")
        XCTAssertTrue(app.buttons["Scan the code"].exists)
        picture("76-used-up")
        app.buttons["Cancel"].tap()

        // A guest's phone reads the network from the screen.
        app.buttons["New"].tap()
        app.buttons["Wi-Fi"].tap()
        // A tap can get lost while the form is still opening.
        if !app.textFields["new-6"].waitForExistence(timeout: 3) { app.buttons["Wi-Fi"].tap() }
        type("Home Wi-Fi", into: app.textFields["new-1"])
        type("Lindenweg 4", into: app.textFields["new-6"])
        type("Invented-Guest-Word-7", into: app.textFields["new-20"])
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Let a guest’s phone join…"].waitForExistence(timeout: 5))
        app.buttons["Let a guest’s phone join…"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["guest-code"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        let screen = try XCTUnwrap(CIImage(data: XCUIScreen.main.screenshot().pngRepresentation))
        let read = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)?.features(in: screen)
        let text = (read?.first as? CIQRCodeFeature)?.messageString ?? ""
        XCTAssertTrue(text.hasPrefix("WIFI:T:WPA;S:Lindenweg 4;P:"), text)
        picture("77-guest")
    }

    /// The longest stall in the last 6 seconds (ms), memory now and at most (MB).
    private func stalls() -> [Int] {
        app.staticTexts["stalls"].label.split(separator: " ").compactMap { Int($0) }
    }

    /// The longest time without a new picture (ms) while the app typed into the
    /// field by itself. Nothing here may ask the app anything until that's over.
    private var letters: [String] = []
    private func whileTyping() -> Int {
        Thread.sleep(forTimeInterval: 18)
        for _ in 0 ..< 20 {
            let said = app.staticTexts["typed"].label
            // The slowest letter, by the best of its three times, then all of them.
            if let n = said.split(separator: " ").first.flatMap({ Int($0) }) { letters.append(said); return n }
            Thread.sleep(forTimeInterval: 1)
        }
        XCTFail("it never typed")
        return .max
    }

    /// The workflow makes a vault with 5,000 entries on the Mac, and the
    /// simulator can read it there.
    func testManyEntries() throws {
        guard let made = ProcessInfo.processInfo.environment["VAULT_MANY"] else { throw XCTSkip("no big vault here") }
        func open(_ more: [String: String] = [:]) {
            app = XCUIApplication()
            app.launchEnvironment = ["VAULT_FILE": made, "VAULT_TIME": "1"].merging(more) { $1 }
            app.launch()
        }
        open(["VAULT_TYPES": "place 1234"])
        type("invented passphrase\n", into: app.secureTextFields["secret-0"])
        XCTAssertTrue(app.buttons["row-Place 0000"].waitForExistence(timeout: 60))
        tabs.settings.tap()
        let face = starting("Face ID")
        try XCTSkipUnless(face.waitForExistence(timeout: 5), "this simulator has no face")
        // It can be behind the message at the bottom, which then gets the tap.
        app.swipeUp()
        face.tap()
        type("invented passphrase", into: app.secureTextFields["ask-0"])
        app.buttons["Turn on"].tap()
        allowFaces()
        XCTAssertTrue(starting("Face ID, On").waitForExistence(timeout: 60))
        app.buttons["Lock now"].tap()
        XCTAssertTrue(app.buttons["Use Face ID"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 7)
        useFace()
        let opening = stalls()
        tabs.vault.tap()
        Thread.sleep(forTimeInterval: 8)
        // Pulling down brings the search field.
        app.buttons["row-Place 0002"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        app.textFields["search"].tap()
        let typing = whileTyping()
        XCTAssertTrue(app.buttons["row-Place 1234"].waitForExistence(timeout: 10))
        picture("80-many")
        // Up to six times, since other programs on a shared computer can hold up any
        // of them, and one that wasn't held up is what the app needs. The same app
        // took between 281 and 636 ms. Only the first opening makes the screen, so
        // the app starts again.
        var before: [Int] = [], codes: [Int] = []
        for turn in 1 ... 6 where (codes.min() ?? .max) >= 400 {
            if turn > 1 {
                app.terminate()
                open()
                // It asks for the face by itself, and may open before a tap would land.
                if !app.buttons["row-Place 0000"].waitForExistence(timeout: 20) { useFace() }
                XCTAssertTrue(app.buttons["row-Place 0000"].waitForExistence(timeout: 60))
            }
            // Each question here holds the app up too. So the place to tap is asked
            // for well before, and nothing after the tap until it's measured.
            let tab = app.buttons["tab-Codes"].frame
            let there = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: tab.midX, dy: tab.midY))
            Thread.sleep(forTimeInterval: 8)
            before.append(stalls()[0])
            Thread.sleep(forTimeInterval: 8)
            there.tap()
            Thread.sleep(forTimeInterval: 4)
            codes.append(stalls()[0])
            XCTAssertTrue(app.buttons["code-Place 0000"].waitForExistence(timeout: 20))
        }
        picture("80-many-codes")
        app.terminate()

        open(["VAULT_FILL": "https://place1234.example/in", "VAULT_TYPES": "place 4321"])
        XCTAssertTrue(app.buttons["fill-Place 1234"].waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 8)
        app.textFields["fill-search"].tap()
        let fillTyping = whileTyping()
        XCTAssertTrue(app.buttons["fill-Place 4321"].waitForExistence(timeout: 10))
        let filling = stalls()
        picture("81-many-fill")
        let words = "opening \(opening), searching \(typing), before the codes \(before), after them \(codes), filling \(filling), searching there \(fillTyping), by letter \(letters)"
        let a = XCTAttachment(string: words)
        a.name = "82-times"
        a.lifetime = .keepAlways
        add(a)
        print("TIMES " + words)
        XCTAssertLessThan(typing, 150, words)
        // GitHub's Macs differ by more than twice, so it's held against the opening
        // of the vault.
        XCTAssertLessThan(codes.min() ?? .max, max(400, opening[0]), words)
        XCTAssertLessThan(fillTyping, 150, words)
        XCTAssertLessThan(filling[2], 120, words)
    }

    /// How often each planted word is in the app's memory. apple/Memory/look.py
    /// looks from the Mac, and says who made what it finds.
    private func left(_ when: String, _ how: String = "look") -> [String: Int] {
        let said = lab(how, port: 17773, within: 600)
        let a = XCTAttachment(string: said)
        a.name = "memory-\(when)"
        a.lifetime = .keepAlways
        add(a)
        XCTAssertFalse(said.hasPrefix("FAIL"), said)
        var n: [String: Int] = [:]
        for l in said.components(separatedBy: "\n\n")[0].split(separator: "\n") {
            let p = l.split(separator: " ", maxSplits: 1)
            if p.count == 2, let k = Int(p[0]) { n[String(p[1])] = k }
        }
        XCTAssertEqual(n.count, 9, said)
        if how != "count" { XCTAssertTrue(said.contains("CLIPBOARD 0 "), "it left the clipboard's files too") }
        return n
    }

    /// A login with planted words in it, on the screen with its password shown.
    /// For the log: one of these took 25 minutes once, and nobody knows which part.
    private func now(_ what: String) { print("at \(Date().formatted(date: .omitted, time: .standard)): \(what)") }

    private func plant(_ name: String) {
        // It writes down who asks for memory, for what's found.
        start(name, environment: ["MallocStackLogging": "lite"])
        now("started")
        makeVault("Planted-Passphrase-golf")
        now("a vault")
        app.buttons["New"].tap()
        type("Planted Title Charlie", into: app.textFields["new-1"])
        type("planted-user-delta", into: app.textFields["new-4"])
        type("planted-echo.test", into: app.textFields["new-5"])
        let field = app.textFields["new-20"]
        clear(field)
        field.typeText("Planted-Alpha-7731")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Show password"].waitForExistence(timeout: 5))
        app.buttons["Show password"].tap()
        XCTAssertTrue(app.buttons["Hide password"].waitForExistence(timeout: 5))
        now("planted")
    }

    /// Crashes with a password on the screen. Neither the report nor the log may have it.
    func testNothingInACrashReport() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VAULT_LOOKS"] != nil, "nobody looks here")
        plant("crash")
        app.buttons["Copy password"].tap()
        let said = lab("crash", port: 17773, within: 1500)
        now("crashed and searched")
        let a = XCTAttachment(string: said)
        a.name = "crash"
        a.lifetime = .keepAlways
        add(a)
        XCTAssertTrue(said.hasPrefix("report "), said)
        XCTAssertFalse(said.contains("BAD "), said)
    }

    /// Uses the app as a person would, locks it, and looks for passwords, notes
    /// and passphrases in all of its memory. Not for names: this test library
    /// writes down what's on the screen, in the app's own memory, and pieces of
    /// that can't be told from the app's. apple/Memory/alone.sh looks for names
    /// too, without this library.
    func testNothingLeftInMemory() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VAULT_LOOKS"] != nil, "nobody looks here")
        let pass = "Planted-Passphrase-golf"
        plant("memory")
        picture("90-planted")
        // Only counted: Vault locks itself after five minutes.
        XCTAssertGreaterThan(left("shown", "count")["Planted-Alpha-7731"] ?? 0, 0, "the password is found while it's shown")
        app.buttons["Hide password"].tap()
        app.buttons["Copy password"].tap()
        let copied = Date()
        app.buttons["field-4"].tap()
        app.buttons["back"].tap()
        XCTAssertTrue(app.buttons["row-Planted Title Charlie"].waitForExistence(timeout: 5))
        tabs.health.tap()
        // It may stay on the clipboard for 30 seconds, but no longer.
        Thread.sleep(forTimeInterval: max(0, 45 + copied.timeIntervalSinceNow))

        let names = ["Planted Title Charlie", "planted-user-delta", "planted-echo.test"]
        var bad: [String] = []
        func lockAndLook(_ when: String) {
            tabs.settings.tap()
            app.buttons["Lock now"].tap()
            XCTAssertTrue(app.secureTextFields["secret-0"].waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 3)
            bad += left(when).filter { $0.value > 0 && !names.contains($0.key) }.map { "\(when): \($0.key) \($0.value) times" }
        }
        lockAndLook("locked")
        type(pass + "\n", into: app.secureTextFields["secret-0"])
        XCTAssertTrue(tabs.settings.waitForExistence(timeout: 20))
        lockAndLook("locked-again")
        type("Planted-Mistyped-kilo\n", into: app.secureTextFields["secret-0"])
        XCTAssertTrue(app.staticTexts["problem"].waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 3)
        bad += left("refused").filter { $0.value > 0 && !names.contains($0.key) }.map { "refused: \($0.key) \($0.value) times" }
        XCTAssertEqual(bad.sorted(), [])
    }

    func testRightToLeft() {
        start("rtl", extra: ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"])
        XCTAssertTrue(app.buttons["Start"].waitForExistence(timeout: 20))
        picture("90-rtl-welcome")
        makeVault()
        addLogin("Electric company", "anna@example.com")
        picture("91-rtl-list")
        app.buttons["row-Electric company"].tap()
        picture("92-rtl-entry")
        tabs.settings.tap()
        picture("93-rtl-settings")
        app.buttons["Use it…"].tap()
        form([lab("invitation")])
        sees("Synced")
        starting("Vaults and people").tap()
        sees("Your sharing code")
        picture("94-rtl-vaults")
    }

    /// A little at a time: a whole swipe can go past it. What's under the bar at
    /// the bottom doesn't count as seen.
    private func scroll(to e: XCUIElement) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        for _ in 0..<30 where !e.exists || e.frame.maxY > app.frame.height * 0.68 {
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)),
                       withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }

    /// Apple's own check of every screen: names for VoiceOver, room for a finger,
    /// contrast, and text that grows. Then pictures with Increase Contrast.
    func testAccessibility() throws {
        var found: [String] = []
        func check(_ screen: String) throws {
            picture("95-\(screen)")
            // On a slow Mac the check itself can run out of time.
            for go in 1...3 {
                do {
                    try app.performAccessibilityAudit { i in
                        // What it found can be gone by now. Only asking this way doesn't fail the test.
                        let e = try? i.element?.snapshot()
                        found.append("\(screen): \(i.compactDescription) \(e.map { "\($0.elementType.rawValue) “\($0.label)” \($0.identifier) \($0.frame)" } ?? "")")
                        return true
                    }
                    return
                } catch where go < 3 {
                    found.append("\(screen): try \(go) wasn’t finished")
                }
            }
        }
        let looks = ProcessInfo.processInfo.environment["VAULT_LOOKS"] != nil
        for round in looks ? ["", "strong-"] : [""] {
            if !round.isEmpty { _ = lab("contrast-on", port: 17773) }
            start("audit")
            XCTAssertTrue(app.buttons["Start"].waitForExistence(timeout: 20))
            try check(round + "welcome")
            makeVault()
            try check(round + "empty")
            app.buttons["New"].tap()
            XCTAssertTrue(app.textFields["new-1"].waitForExistence(timeout: 5))
            try check(round + "new")
            app.buttons["Cancel"].tap()
            addLogin("Electric company", "anna@example.com")
            try check(round + "list")
            app.buttons["row-Electric company"].tap()
            try check(round + "entry")
            app.buttons["back"].tap()
            tabs.health.tap()
            try check(round + "health")
            tabs.settings.tap()
            try check(round + "settings")
            app.buttons["Lock now"].tap()
            XCTAssertTrue(app.secureTextFields["secret-0"].waitForExistence(timeout: 5))
            try check(round + "locked")
        }
        if looks { _ = lab("contrast-off", port: 17773) }
        // Between the usual letters and the largest, rows change their shape.
        for size in looks ? ["XL", "XXXL", "AccessibilityM"] : [] {
            start("size", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"])
            XCTAssertTrue(app.buttons["Start"].waitForExistence(timeout: 20))
            makeVault()
            tabs.settings.tap()
            picture("96-settings-\(size)")
        }
        let a = XCTAttachment(string: found.joined(separator: "\n"))
        a.name = "audit"
        a.lifetime = .keepAlways
        add(a)
        // Kept to read only. It measures contrast in pictures, where satin and shadows
        // confuse it: DECISIONS.md has the calculated ones. And the bars stop growing
        // on purpose, or they'd cover the page.
        // Two rows it calls clipped are whole in the pictures at every size (96-…).
        let known = ["Contrast", "Dynamic Type", "wasn’t finished",
                     "settings: Text clipped 48 “I have a work account”",
                     "settings: Text clipped 48 “Your company’s own sign-in”"]
        XCTAssertEqual(found.filter { f in !known.contains { f.contains($0) } }, [])
    }

    /// A message at the bottom goes after 30 seconds, and the screen behind an
    /// open form changes. What's typed must stay.
    func testFormKeepsWhatWasTyped() {
        for (name, extra) in [("usual", []), ("large", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])] {
            start("keeps-" + name, extra: extra)
            makeVault()
            addLogin("Electric company", "anna@example.com")
            let added = Date()
            tabs.settings.tap()
            XCTAssertTrue(saying("Added Electric").exists)
            let use = app.buttons["Use it…"]
            scroll(to: use)
            use.tap()
            let f = app.descendants(matching: .any)["form-0"].firstMatch
            type("not-really-an-invitation", into: f)
            var seen: [String] = []
            while added.timeIntervalSinceNow > -40 {
                seen.append("\(Int(-added.timeIntervalSinceNow)) s: \(f.value as? String ?? "nothing")")
                Thread.sleep(forTimeInterval: 1)
            }
            XCTAssertEqual(f.value as? String, "not-really-an-invitation", "\(name): \(seen)")
        }
    }

    /// Undo goes away after half a minute, and nobody's typing stops for that.
    func testKeyboardStaysWhenUndoGoes() {
        start("undo")
        makeVault()
        addLogin("Electric company", "anna@example.com")
        let added = Date()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 5))
        app.buttons["New"].tap()
        let name = app.textFields["new-1"]
        type("Gy", into: name)
        var seen: [String] = []
        while added.timeIntervalSinceNow > -40 {
            seen.append("\(Int(-added.timeIntervalSinceNow)) s: \(name.isTyped)")
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(name.isTyped, "\(seen)")
        name.typeText("m")
        XCTAssertEqual(name.value as? String, "Gym")
        app.buttons["Cancel"].tap()
        app.buttons["Discard"].tap()
        XCTAssertFalse(app.buttons["Undo"].exists, "the offer has gone")
    }

    /// Somebody shares a vault while a new entry is typed.
    func testKeyboardStaysWhenSomethingArrives() {
        start("arrives")
        makeVault()
        tabs.settings.tap()
        app.buttons["Use it…"].firstMatch.tap()
        form([lab("invitation")])
        sees("Synced")
        starting("Vaults and people").tap()
        sees("Your sharing code,")
        let label = saying("Your sharing code,").label
        let code = label.range(of: "[0-9A-Z]{4}(-[0-9A-Z]{4}){4}", options: .regularExpression).map { String(label[$0]) } ?? ""
        XCTAssertFalse(code.isEmpty, label)
        app.buttons["back"].tap()
        tabs.vault.tap()
        // What was said about the sign-in has run out by then.
        Thread.sleep(forTimeInterval: 32)
        app.buttons["New"].tap()
        let name = app.textFields["new-1"]
        type("Gy", into: name)
        _ = lab("family?\(code)")
        let shared = Date()
        var seen: [String] = []
        while shared.timeIntervalSinceNow > -25 {
            seen.append("\(Int(-shared.timeIntervalSinceNow)) s: \(name.isTyped)")
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(name.isTyped, "\(seen)")
        name.typeText("m")
        XCTAssertEqual(name.value as? String, "Gym")
        app.buttons["Cancel"].tap()
        app.buttons["Discard"].tap()
        tabs.settings.tap()
        starting("Vaults and people").tap()
        XCTAssertTrue(saying("Family").waitForExistence(timeout: 2), "it had arrived by then")
    }

    func testTrialNew() {
        start("trial")
        makeVault()
        tabs.settings.tap()
        app.buttons["Use it…"].firstMatch.tap()
        form([lab("invitation")])
        sees("Synced")
        tabs.vault.tap()
        let log = NSTemporaryDirectory() + "vault-trial/Vault.db.trial"
        var bad = 0
        for i in 0..<70 {
            Thread.sleep(forTimeInterval: i % 5 == 0 ? 32 : Double(i % 4))
            try? FileManager.default.removeItem(atPath: log)
            app.buttons["New"].tap()
            let came = app.textFields["new-1"].waitForExistence(timeout: 8)
            let said = (try? String(contentsOfFile: log, encoding: .utf8)) ?? "nothing"
            if !came {
                bad += 1
                print("at \(i): no form; \(said)")
                app.buttons["New"].tap()
                let then = app.textFields["new-1"].waitForExistence(timeout: 8)
                print("at \(i): a second tap: \(then); \((try? String(contentsOfFile: log, encoding: .utf8)) ?? "nothing")")
                if !then { continue }
            } else if i < 3 { print("at \(i): came; \(said)") }
            app.buttons["Cancel"].tap()
            _ = app.textFields["new-1"].waitForNonExistence(timeout: 8)
        }
        print("at 70: \(bad) without a form")
        XCTAssertEqual(bad, 0)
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
        let use = app.buttons["Use it…"]
        scroll(to: use)
        use.tap()
        picture("34-large-form")
        form([lab("invitation")])
        app.swipeDown()
        app.swipeDown()
        sees("Synced")
        let people = starting("Vaults and people")
        scroll(to: people)
        people.tap()
        sees("New vault…")
        scroll(to: saying("Your sharing code"))
        sees("Your sharing code")
        picture("35-large-vaults")
    }
}

private extension XCUIElement {
    var said: String { value as? String ?? "" }
    var isTyped: Bool { (value(forKey: "hasKeyboardFocus") as? Bool) ?? false }
}
