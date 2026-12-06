import Foundation

/// User-facing errors. Every case must map to an actionable message.
/// None of these ever embed selected text.
enum UserFacingSpeechError: Error, Equatable, LocalizedError {
    case accessibilityPermissionMissing
    case noSelectionFound
    case selectionNotExposed
    case clipboardFallbackFailed
    case modelDownloadFailed(String)
    case modelFilesIncomplete
    case modelLoadFailed
    case incompatibleVoice
    case audioDeviceUnavailable
    case synthesisCancelled
    case synthesisFailed
    case hotkeyInstallFailed

    var errorDescription: String? {
        switch self {
        case .accessibilityPermissionMissing:
            return "Accessibility permission is missing. Grant access in System Settings → Privacy & Security → Accessibility."
        case .noSelectionFound:
            return "No selected text was found. Return to the source app, select accessible text, then choose Read Selection again."
        case .selectionNotExposed:
            return "The source app does not expose its selection. Return to that app, select accessible text, then choose Read Selection again. Clipboard fallback can be enabled in Settings."
        case .clipboardFallbackFailed:
            return "The clipboard fallback could not capture a selection. Return to the source app, select accessible text, then choose Read Selection again."
        case .modelDownloadFailed(let detail):
            return "Model download failed: \(detail)"
        case .modelFilesIncomplete:
            return "Model files are incomplete. Remove and re-download the model in Settings → Models."
        case .modelLoadFailed:
            return "The speech model could not load. Check the voice assets in Settings → Models, then try again."
        case .incompatibleVoice:
            return "This voice cannot read the selected language. Choose a compatible voice in Settings → Voice."
        case .audioDeviceUnavailable:
            return "No audio output device is available."
        case .synthesisCancelled:
            return "Speech was cancelled."
        case .synthesisFailed:
            return "Speech synthesis failed. Return to the source app and choose Read Selection to try again."
        case .hotkeyInstallFailed:
            return "The global shortcut could not be installed. This usually means Accessibility permission is missing."
        }
    }
}
