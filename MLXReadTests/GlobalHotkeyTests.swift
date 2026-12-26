import Carbon
import XCTest
@testable import MLXRead

/// Exercises real system registration without pressing keys or needing any
/// permission. Uses ⌃⌥⇧⌘F19 so a test run never takes a shortcut in use.
@MainActor
final class GlobalHotkeyTests: XCTestCase {
    private let unusedShortcut = HotkeyConfiguration(
        keyCode: UInt32(kVK_F19),
        modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey)
    )

    func testShippedShortcutIsExactlyOptionEscape() {
        XCTAssertEqual(HotkeyConfiguration.optionEscape.keyCode, 53)
        XCTAssertEqual(HotkeyConfiguration.optionEscape.modifiers, UInt32(optionKey))
    }

    func testEachPressCallsHandlerOnceWhileRegistered() async throws {
        var presses = 0
        let service = GlobalHotkeyService(configuration: unusedShortcut) { presses += 1 }
        try service.start()
        try service.start() // already registered: no second handler
        XCTAssertTrue(service.isRunning)
        let id = try XCTUnwrap(service.registrationID)

        XCTAssertEqual(try sendPress(id: id), noErr)
        // Holding a key produces raw repeats, not additional hotkey presses.
        _ = try sendPress(id: id, kind: UInt32(kEventRawKeyRepeat))
        await drainMainQueue()
        XCTAssertEqual(presses, 1)

        XCTAssertEqual(try sendPress(id: id), noErr)
        await drainMainQueue()
        XCTAssertEqual(presses, 2)

        service.stop()
        XCTAssertFalse(service.isRunning)
        XCTAssertEqual(try sendPress(id: id), OSStatus(eventNotHandledErr))
        await drainMainQueue()
        XCTAssertEqual(presses, 2)
    }

    func testQueuedPressDoesNotSurviveRegistrationChange() async throws {
        var presses = 0
        let service = GlobalHotkeyService(configuration: unusedShortcut) { presses += 1 }
        try service.start()
        defer { service.stop() }
        let old = try XCTUnwrap(service.registrationID)
        XCTAssertEqual(try sendPress(id: old), noErr)
        service.stop()
        try service.start()
        await drainMainQueue()
        XCTAssertEqual(presses, 0)
        let current = try XCTUnwrap(service.registrationID)
        XCTAssertNotEqual(old, current)
        XCTAssertEqual(try sendPress(id: old), OSStatus(eventNotHandledErr))
        XCTAssertEqual(try sendPress(id: current), noErr)
        await drainMainQueue()
        XCTAssertEqual(presses, 1)
        XCTAssertEqual(try sendPress(id: current), noErr)
        service.stop()
        await drainMainQueue()
        XCTAssertEqual(presses, 1)
    }

    func testIgnoresOtherHotkeyIDs() async throws {
        var presses = 0
        let service = GlobalHotkeyService(configuration: unusedShortcut) { presses += 1 }
        try service.start()
        defer { service.stop() }

        let other = try XCTUnwrap(service.registrationID) &+ 1
        XCTAssertEqual(try sendPress(id: other), OSStatus(eventNotHandledErr))
        await drainMainQueue()
        XCTAssertEqual(presses, 0)
    }

    func testCollisionFailsThenRegistersOnceShortcutIsFree() throws {
        let owner = GlobalHotkeyService(configuration: unusedShortcut) {}
        let blocked = GlobalHotkeyService(configuration: unusedShortcut) {}
        try owner.start()

        XCTAssertThrowsError(try blocked.start()) {
            XCTAssertEqual($0 as? UserFacingSpeechError, .hotkeyInstallFailed)
        }
        XCTAssertFalse(blocked.isRunning)

        owner.stop()
        try blocked.start()
        XCTAssertTrue(blocked.isRunning)
        blocked.stop()
    }

    func testPermissionLossAndRegrantReregistersShortcut() async throws {
        var trusted = true
        var presses = 0
        let service = GlobalHotkeyService(configuration: unusedShortcut) { presses += 1 }
        let access = SelectionAccessService(hotkey: service, checkTrust: { trusted })
        access.refresh()
        XCTAssertTrue(access.shortcutActive)

        trusted = false
        access.refresh()
        XCTAssertFalse(service.isRunning)

        trusted = true
        access.refresh()
        XCTAssertTrue(access.shortcutActive)
        XCTAssertEqual(try sendPress(id: XCTUnwrap(service.registrationID)), noErr)
        await drainMainQueue()
        XCTAssertEqual(presses, 1)
        access.stopMonitoring()
    }

    /// Delivers the event macOS sends for a registered hotkey, inside this
    /// process only.
    private func sendPress(id: UInt32, kind: UInt32 = UInt32(kEventHotKeyPressed)) throws -> OSStatus {
        var event: EventRef?
        XCTAssertEqual(
            CreateEvent(nil, OSType(kEventClassKeyboard), kind, 0, 0, &event),
            noErr
        )
        let press = try XCTUnwrap(event)
        defer { ReleaseEvent(press) }
        var hotkeyID = EventHotKeyID(signature: 0x4D4C_5852, id: id)
        XCTAssertEqual(
            SetEventParameter(
                press, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                MemoryLayout<EventHotKeyID>.size, &hotkeyID
            ),
            noErr
        )
        return SendEventToEventTarget(press, GetApplicationEventTarget())
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
