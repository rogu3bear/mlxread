import AppKit

/// Passive clipboard fallback: reads whatever text is already on the
/// pasteboard. Unlike `ClipboardSelectionReader` it sends no keystrokes and
/// never modifies the clipboard; the text may be arbitrarily stale.
final class RawClipboardReader: ClipboardTextReading, Sendable {
    static func accepts(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        types.contains(.string) && !types.contains {
            ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"].contains($0.rawValue)
        }
    }

    func captureSelection() async -> SelectionCaptureResult {
        let text = await MainActor.run { () -> String? in
            guard !Task.isCancelled, AXIsProcessTrusted() else { return nil }
            let board = NSPasteboard.general
            let version = board.changeCount
            guard Self.accepts(board.types ?? []) else { return nil }
            let value = board.string(forType: .string)
            return version == board.changeCount ? value : nil
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noSelection }
        return .text(text, source: .clipboard)
    }
}
