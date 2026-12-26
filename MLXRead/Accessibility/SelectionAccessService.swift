import AppKit
import ApplicationServices
import Observation

enum ShortcutStatus: Equatable {
    case permissionRequired, starting, active, unavailable

    var text: String {
        switch self {
        case .permissionRequired: return "Needs Accessibility access"
        case .starting: return "Starting…"
        case .active: return "Active"
        case .unavailable: return "Unavailable"
        }
    }

    var symbol: String {
        switch self {
        case .permissionRequired: return "xmark.circle.fill"
        case .starting: return "clock"
        case .active: return "checkmark.circle.fill"
        case .unavailable: return "exclamationmark.triangle.fill"
        }
    }

    var accessibilityDescription: String { "Option–Escape shortcut: \(text)" }
}

/// Owns Accessibility trust and the shortcut's recovery lifecycle.
/// Polling observes permission changes and shortcut registration; it never prompts.
@MainActor
@Observable
final class SelectionAccessService {
    private(set) var isTrusted: Bool
    private(set) var shortcutActive = false
    private var attemptsRemaining = 3
    private var hasPrompted = false

    /// Permission transitions only. Shortcut recovery must not interrupt speech.
    var onChange: ((Bool) -> Void)?

    private let hotkey: any GlobalHotkeyControlling
    private let checkTrust: () -> Bool
    private var monitorTask: Task<Void, Never>?

    init(
        hotkey: any GlobalHotkeyControlling,
        checkTrust: @escaping () -> Bool = { AXIsProcessTrusted() }
    ) {
        self.hotkey = hotkey
        self.checkTrust = checkTrust
        isTrusted = checkTrust()
    }

    var shortcutNeedsRetry: Bool {
        shortcutStatus == .unavailable
    }

    var shortcutStatus: ShortcutStatus {
        if !isTrusted { return .permissionRequired }
        if shortcutActive { return .active }
        return attemptsRemaining == 0 ? .unavailable : .starting
    }

    /// Action-time permission gate. A menu can outlive the last monitor tick.
    /// This read neither prompts nor installs a shortcut.
    var hasCurrentPermission: Bool { checkTrust() }

    func startMonitoring() {
        guard monitorTask == nil else { return }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        retryShortcut()
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.refresh()
            }
        }
    }

    func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
        NotificationCenter.default.removeObserver(self)
        hotkey.stop()
        shortcutActive = false
    }

    func refresh() {
        let trusted = checkTrust()
        let trustChanged = trusted != isTrusted
        isTrusted = trusted
        if trustChanged { attemptsRemaining = 3 }

        if !trusted {
            hotkey.stop()
        } else if !hotkey.isRunning, attemptsRemaining > 0 {
            attemptsRemaining -= 1
            do {
                try hotkey.start()
            } catch {
                if attemptsRemaining == 0 {
                    AppLogger.hotkey.error("Shortcut unavailable after three attempts")
                }
            }
        }
        shortcutActive = trusted && hotkey.isRunning
        if shortcutActive { attemptsRemaining = 3 }

        if trustChanged {
            AppLogger.permissions.notice("Accessibility trust changed → \(trusted ? "granted" : "revoked", privacy: .public)")
            onChange?(trusted)
        }
    }

    /// A fresh bounded attempt at launch or after explicit Retry Shortcut.
    func retryShortcut() {
        attemptsRemaining = 3
        refresh()
    }

    func requestAccess() {
        if !hasPrompted {
            hasPrompted = true
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        } else {
            openSystemSettings()
        }
    }

    func openSystemSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    @objc private func appDidBecomeActive() {
        // Returning to the app observes changed permission, but must not hide
        // an exhausted retry or start another unrequested retry cycle.
        refresh()
    }
}
