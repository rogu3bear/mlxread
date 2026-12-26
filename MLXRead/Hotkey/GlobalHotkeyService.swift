import Carbon
import Foundation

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
    fileprivate static let hotkeyID = EventHotKeyID(signature: 0x4D4C_5852 /* MLXR */, id: 1)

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
            status = RegisterEventHotKey(
                configuration.keyCode,
                configuration.modifiers,
                Self.hotkeyID,
                GetApplicationEventTarget(),
                OptionBits(kEventHotKeyExclusive),
                &hotkey
            )
        }
        guard status == noErr else {
            stop()
            AppLogger.hotkey.error("Shortcut registration failed: \(status, privacy: .public)")
            throw UserFacingSpeechError.hotkeyInstallFailed
        }
    }

    func stop() {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        hotkey = nil
        eventHandler = nil
    }

    fileprivate func pressed() {
        let handler = self.handler
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler() }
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
    let expected = GlobalHotkeyService.hotkeyID
    guard status == noErr, pressedID.signature == expected.signature, pressedID.id == expected.id else {
        return OSStatus(eventNotHandledErr)
    }
    Unmanaged<GlobalHotkeyService>.fromOpaque(userInfo).takeUnretainedValue().pressed()
    return noErr
}
