#if DEBUG
import Foundation

/// Deterministic shortcut registration failures for native recovery tests. Capture,
/// Accessibility trust, model loading, and playback remain production paths.
/// This fixture is absent from Release and requires both UI-test flags.
final class ShortcutRecoveryFixture: GlobalHotkeyControlling {
    private let hotkey: any GlobalHotkeyControlling
    private let recovers: Bool
    private var attempts = 0

    init(hotkey: any GlobalHotkeyControlling, recovers: Bool) {
        self.hotkey = hotkey
        self.recovers = recovers
    }

    var isRunning: Bool { hotkey.isRunning }

    func start() throws {
        attempts += 1
        // Exhaust initial recovery; keep the explicit retry pending for two
        // monitor ticks before registering the real shortcut on attempt six.
        guard recovers, attempts >= 6 else {
            throw UserFacingSpeechError.hotkeyInstallFailed
        }
        try hotkey.start()
    }

    func stop() { hotkey.stop() }
}
#endif
