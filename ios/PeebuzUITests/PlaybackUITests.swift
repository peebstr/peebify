import XCTest

/// Needs TEST_RUNNER_PEEBUZ_SERVER, _USER and _PASSWORD.
final class PlaybackUITests: XCTestCase {
    func testStreamDownloadAndPlay() throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let server = environment["PEEBUZ_SERVER"], let user = environment["PEEBUZ_USER"], let password = environment["PEEBUZ_PASSWORD"] else {
            throw XCTSkip("No test server")
        }
        let app = XCUIApplication()
        app.launch()
        app.buttons["Connect to server"].tap()
        for (field, text) in [(app.textFields.element(boundBy: 0), server), (app.textFields["Username"], user), (app.secureTextFields["Password"], password)] {
            field.tap()
            field.typeText(text)
        }
        app.buttons["Connect"].tap()
        XCTAssert(app.staticTexts["Studio Master"].waitForExistence(timeout: 20))
        // Relaunching dismisses iOS's save-password prompt.
        sleep(2)
        app.terminate()
        app.launch()

        let album = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Studio Master'")).firstMatch
        XCTAssert(album.waitForExistence(timeout: 20))
        shot("1 library")
        album.tap()
        XCTAssert(app.buttons["Play"].waitForExistence(timeout: 5))
        shot("2 album")
        app.buttons["Play"].firstMatch.tap()

        app.buttons.containing(NSPredicate(format: "label CONTAINS 'Deep Blue' AND label CONTAINS '24-bit'")).firstMatch.tap()
        let quality = app.buttons["quality"]
        XCTAssert(quality.waitForExistence(timeout: 5))
        XCTAssertEqual(quality.label, "FLAC · 24-bit · 48 kHz")
        let seek = app.descendants(matching: .any)["seek"]
        let before = seek.value as? String
        sleep(4)
        XCTAssertNotEqual(before, seek.value as? String, "Playback didn't advance")
        shot("3 player")
        seek.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        sleep(2)
        XCTAssert((seek.value as? String)?.hasPrefix("1:4") == true, "Seeking landed at \(seek.value ?? "")")
        app.buttons["Next"].firstMatch.tap()
        XCTAssert(app.staticTexts["Undertow"].waitForExistence(timeout: 5))
        app.buttons["Queue"].tap()
        XCTAssert(app.staticTexts["Up next"].waitForExistence(timeout: 5))
        shot("4 queue")
        app.swipeDown(velocity: .fast)
        app.buttons["Close"].firstMatch.tap()

        app.buttons["Download"].firstMatch.tap()
        XCTAssert(app.buttons["Downloaded"].waitForExistence(timeout: 30))
        shot("5 downloaded")
    }

    /// Run after the test above, with the server stopped.
    func testPlaysDownloadsOffline() throws {
        guard ProcessInfo.processInfo.environment["PEEBUZ_OFFLINE"] != nil else { throw XCTSkip("Needs a stopped server") }
        let app = XCUIApplication()
        app.launch()
        XCTAssert(app.staticTexts["Server offline. Music on this iPhone still plays."].waitForExistence(timeout: 20))
        shot("6 offline")
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'Studio Master'")).firstMatch.tap()
        app.buttons["Play"].firstMatch.tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'Deep Blue' AND label CONTAINS '24-bit'")).firstMatch.tap()
        let seek = app.descendants(matching: .any)["seek"]
        XCTAssert(seek.waitForExistence(timeout: 5))
        let before = seek.value as? String
        sleep(4)
        XCTAssertNotEqual(before, seek.value as? String, "Offline playback didn't advance")
        shot("7 offline player")
        app.buttons["Close"].firstMatch.tap()
        app.buttons["BackButton"].firstMatch.tap()

        // Needs an 'On The Phone' album in Documents, starting with a short track.
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'On The Phone'")).firstMatch.tap()
        app.buttons["Play"].firstMatch.tap()
        let second = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Local Two' AND label CONTAINS '16-bit'")).firstMatch
        XCTAssert(second.waitForExistence(timeout: 25), "The next track didn't start by itself")
        shot("8 imported")
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
