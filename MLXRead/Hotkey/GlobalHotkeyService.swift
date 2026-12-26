import Carbon
import Foundation
import os

protocol GlobalHotkeyControlling: AnyObject {
    var isRunning: Bool { get }
    func start() throws
    func stop()
}

/// Global Option–Escape via a registered system hotkey.
///
/// Registration does not observe other keystrokes and does not depend on how
/// macOS scopes keyboard-event access. An event tap does: with access granted
/// per app on macOS 27.3.1, the tap was reported as installed but the shortcut
/// did nothing, while a registered hotkey worked on the same Mac (issue #17).
///
/// - the system suppresses exactly the registered shortcut and nothing else;
/// - holding the shortcut sends one press, not repeats;
/// - registration is exclusive, so a shortcut owned by another app fails in
///   `start()` instead of firing in both apps;
/// - `stop()` unregisters it (also called on app termination).
///
/// Carbon hotkeys are not thread safe: call `start()` and `stop()` on the main
/// thread. Presses arrive there too.
final class GlobalHotkeyService: GlobalHotkeyControlling, @unchecked Sendable {
    fileprivate static let signature: OSType = 0x4D4C_5852 // MLXR
    private static let sequence = OSAllocatedUnfairLock(initialState: UInt32(0))
    private(set) var registrationID: UInt32?

    private let configuration: HotkeyConfiguration
    /// Invoked on the main queue when the shortcut fires.
    private let handler: @MainActor @Sendable () -> Void

    private var hotkey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?

    var isRunning: Bool { hotkey != nil }

    init(
        configuration: HotkeyConfiguration = .optionEscape,
        handler: @escaping @MainActor @Sendable () -> Void
    ) {
        self.configuration = configuration
        self.handler = handler
    }

    deinit {
        stop()
    }

    func start() throws {
        if isRunning { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var status = InstallEventHandler(
            GetApplicationEventTarget(),
            hotkeyPressedCallback,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
        if status == noErr {
            // A pending Carbon event can outlive its registration.
            let id = Self.sequence.withLock { value in
                value &+= 1
                return value
            }
            status = RegisterEventHotKey(
                configuration.keyCode,
                configuration.modifiers,
                EventHotKeyID(signature: Self.signature, id: id),
                GetApplicationEventTarget(),
                OptionBits(kEventHotKeyExclusive),
                &hotkey
            )
            if status == noErr { registrationID = id }
        }
        guard status == noErr else {
            stop()
            AppLogger.hotkey.error("Shortcut registration failed: \(status, privacy: .public)")
            throw UserFacingSpeechError.hotkeyInstallFailed
        }
    }

    func stop() {
        registrationID = nil
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        hotkey = nil
        eventHandler = nil
    }

    fileprivate func pressed(id: UInt32) {
        DispatchQueue.main.async { [weak self] in
            // Permission or registration may have changed during dispatch.
            guard let self, self.registrationID == id else { return }
            self.handler()
        }
    }
}

/// C-convention trampoline for the hotkey event.
private func hotkeyPressedCallback(
    _: EventHandlerCallRef?,
    event: EventRef?,
    userInfo: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userInfo else { return OSStatus(eventNotHandledErr) }
    var pressedID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &pressedID
    )
    let service = Unmanaged<GlobalHotkeyService>.fromOpaque(userInfo).takeUnretainedValue()
    guard status == noErr, pressedID.signature == GlobalHotkeyService.signature,
          pressedID.id == service.registrationID else {
        return OSStatus(eventNotHandledErr)
    }
    service.pressed(id: pressedID.id)
    return noErr
}
