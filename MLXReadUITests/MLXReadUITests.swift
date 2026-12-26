import XCTest

final class MLXReadUITests: XCTestCase {
    /// Opt-in because these checks speak public text through the user's saved
    /// local model and create a separate TextEdit document. No model is fetched.
    func testRealSelectionWhileShortcutUnavailableAndKeyboardStop() throws {
        try requireNativeAcceptance()
        let app = launchRecoveryApp("unavailable")
        defer { app.terminate() }
        let status = app.menuBars.statusItems.firstMatch
        XCTAssertTrue(waitForLabel(status, containing: "Shortcut unavailable", timeout: 6))
        XCTAssertTrue(statusText(status).contains("Ready to read"), statusText(status))

        let source = publicSelection(marker: "PUBLIC-MLXREAD-NATIVE-STOP-20261022", repeats: 5)
        status.click()
        XCTAssertTrue(app.menuItems["Read Selection"].isEnabled)
        XCTAssertTrue(app.menuItems["Shortcut: Unavailable"].exists)
        // A native menu's key equivalent must work while the source selection
        // remains in the other application.
        app.typeKey("r", modifierFlags: .command)
        XCTAssertTrue(waitForLabel(status, containing: "Speaking", timeout: 45), statusText(status))
        status.click()
        app.typeKey(XCUIKeyboardKey.downArrow, modifierFlags: [])
        attachScreen("Unavailable shortcut — keyboard focus during reading")
        XCTAssertTrue(app.menuItems["Stop"].isEnabled)
        app.typeKey(".", modifierFlags: .command)
        XCTAssertTrue(waitForLabel(status, containing: "Ready to read", timeout: 5), statusText(status))
        XCTAssertFalse(statusText(status).contains("PUBLIC-MLXREAD"))

        status.click()
        app.typeKey("r", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitForLabel(status, containing: "Starting", timeout: 2), statusText(status))
        XCTAssertTrue(waitForLabel(status, containing: "Shortcut unavailable", timeout: 5), statusText(status))
        status.click()
        XCTAssertTrue(app.menuItems["Retry Shortcut"].isEnabled)
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        // Failed recovery never starts another reading.
        XCTAssertTrue(statusText(status).contains("Ready to read"), statusText(status))
        source.activate()
        source.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        status.click()
        app.menuItems["Read Selection"].click()
        XCTAssertTrue(waitForLabel(status, containing: "Couldn’t read", timeout: 5), statusText(status))
        status.click()
        XCTAssertTrue(app.menuItems["Return to the source app."].exists)
        XCTAssertTrue(app.menuItems["Select accessible text."].exists)
        attachScreen("No selection — native recovery instructions")
    }

    func testRealRetryRecoveryAndFreshOptionEscapeSelection() throws {
        try requireNativeAcceptance()
        let app = launchRecoveryApp("recover")
        defer { app.terminate() }
        let status = app.menuBars.statusItems.firstMatch
        XCTAssertTrue(waitForLabel(status, containing: "Shortcut unavailable", timeout: 6))
        let source = publicSelection(marker: "PUBLIC-MLXREAD-NATIVE-RECOVER-20261022", repeats: 1)
        status.click()
        app.menuItems["Retry Shortcut"].click()
        XCTAssertTrue(waitForLabel(status, containing: "Starting", timeout: 2), statusText(status))
        status.click()
        XCTAssertTrue(app.menuItems["Read Selection"].isEnabled)
        app.menuItems["Read Selection"].click()
        XCTAssertTrue(waitForLabel(status, containing: "Speaking", timeout: 45), statusText(status))
        XCTAssertTrue(waitForLabel(status, containing: "shortcut: Active", timeout: 5), statusText(status))
        XCTAssertTrue(waitForLabel(status, containing: "Ready to read", timeout: 45), statusText(status))
        attachScreen("Recovered shortcut — completed public selection")

        source.activate()
        source.typeKey("a", modifierFlags: .command)
        source.typeText("PUBLIC-MLXREAD-NATIVE-FRESH-20261022. A new passage describes a blue bicycle beside the library. This is the fresh selection after shortcut recovery.")
        source.typeKey("a", modifierFlags: .command)
        source.typeKey(XCUIKeyboardKey.escape, modifierFlags: .option)
        XCTAssertTrue(waitForLabel(status, containing: "Speaking", timeout: 45), statusText(status))
        XCTAssertTrue(waitForLabel(status, containing: "Ready to read", timeout: 40), statusText(status))
        XCTAssertFalse(statusText(status).contains("PUBLIC-MLXREAD"))
    }

    private func requireNativeAcceptance() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MLXREAD_NATIVE_ACCEPTANCE"] == "1",
                          "Opt in with TEST_RUNNER_MLXREAD_NATIVE_ACCEPTANCE=1; requires approved Accessibility and existing voice assets.")
        continueAfterFailure = false
    }

    private func launchRecoveryApp(_ fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["MLXREAD_UITEST"] = "1"
        app.launchEnvironment["MLXREAD_UITEST_SHORTCUT"] = fixture
        app.launch()
        return app
    }

    private func publicSelection(marker: String, repeats: Int) -> XCUIApplication {
        let source = XCUIApplication(bundleIdentifier: "com.apple.TextEdit")
        source.activate()
        source.typeKey("n", modifierFlags: .command)
        let editor = source.windows.firstMatch.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "", "Only type into the newly created blank document")
        editor.click()
        let sentence = "The community garden opens at nine on Saturday. Volunteers plant herbs beside the path and water the young trees. Bring a hat and a reusable bottle. The morning ends with a picnic under the oak tree. "
        source.typeText(marker + ". " + String(repeating: sentence, count: repeats))
        source.typeKey("a", modifierFlags: .command)
        return source
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate { _, _ in element.exists && self.statusText(element).contains(text) }
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: timeout) == .completed
    }

    private func statusText(_ element: XCUIElement) -> String {
        // macOS exposes the MenuBarExtra name through the status item's title
        // or identifier; its XCUI label can be empty.
        [element.label, element.title, element.identifier, element.value as? String ?? ""].joined(separator: " ")
    }

    private func attachScreen(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testRecoveryMenuExposesCurrentStatusAndSettingsDestination() {
        let app = XCUIApplication()
        app.launchEnvironment["MLXREAD_UITEST"] = "1"
        app.launchEnvironment["MLXREAD_UITEST_SHORTCUT"] = "unavailable"
        app.launch()
        defer { app.terminate() }

        let statusItem = app.menuBars.statusItems.firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 5), app.debugDescription)
        statusItem.click()
        XCTAssertTrue(app.menuItems["Read Selection"].exists)
        XCTAssertTrue(app.menuItems["Stop"].exists)
        let permissionRoute = app.menuItems["Open Permissions…"]
        if permissionRoute.exists {
            XCTAssertFalse(app.menuItems["Read Selection"].isEnabled)
            permissionRoute.click()
            XCTAssertTrue(app.windows["Permissions"].waitForExistence(timeout: 3))
            // Reading the native accessibility tree used to recurse and crash
            // when a Label override was nested inside LabeledContent.
            XCTAssertTrue(app.buttons["Grant Access…"].exists)
            XCTAssertTrue(app.state == .runningForeground || app.state == .runningBackground)
        } else {
            XCTAssertTrue(app.menuItems["Retry Shortcut"].waitForExistence(timeout: 4))
            XCTAssertTrue(app.menuItems["Shortcut: Unavailable"].exists)
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Native recovery controls"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    /// Smoke test: the app launches as a background (menu bar) utility and stays running.
    func testLaunchAsMenuBarUtility() {
        let app = XCUIApplication()
        app.launchEnvironment["MLXREAD_UITEST"] = "1"
        app.launch()
        // LSUIElement apps are .accessory; launch() returning without throwing
        // plus a running state check is the strongest assertion available here.
        XCTAssertTrue(app.state == .runningBackground || app.state == .runningForeground)
        app.terminate()
    }
}
