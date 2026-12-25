import Carbon

/// The global shortcut definition. Shipped default: Option–Escape.
/// Kept as a value type so it can become user-configurable without touching
/// the hotkey service.
struct HotkeyConfiguration: Equatable, Sendable {
    /// Virtual key code (kVK_*).
    var keyCode: UInt32
    /// Carbon modifier mask. The system matches it exactly, so ⌘⌥⎋ or ⇧⌥⎋
    /// never trigger ⌥⎋.
    var modifiers: UInt32

    static let optionEscape = HotkeyConfiguration(
        keyCode: UInt32(kVK_Escape),
        modifiers: UInt32(optionKey)
    )
}
