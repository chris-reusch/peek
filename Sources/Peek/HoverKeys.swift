import AppKit

/// Q and W while the mouse is on a Dock preview card: quit that app, close
/// that window. The panel never takes key focus, so the keys come from an
/// event tap, and the tap is only switched on while the panel is showing.
/// A key is swallowed only when `onKey` acts on it; otherwise it goes on to
/// the app in front as usual.
@MainActor
final class HoverKeys {
    /// Called with "q" or "w" (⌘ or not, no ⌃ ⌥); true if it acted.
    var onKey: ((String) -> Bool)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Keys whose keyDown was swallowed: their repeats and keyUp go too.
    private var held: Set<Int64> = []

    func setEnabled(_ on: Bool) {
        if on && tap == nil { create() }
        guard let tap else { return }
        // Fresh either way: a key let go while the tap was off was never seen
        // going up, and must not swallow the next press of that key.
        held = []
        CGEvent.tapEnable(tap: tap, enable: on)
    }

    /// The letter a key event types, whatever the keyboard layout.
    static func letter(_ event: CGEvent) -> String? {
        NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.lowercased()
    }

    private func create() {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, refcon in
            let keys = Unmanaged<HoverKeys>.fromOpaque(refcon!).takeUnretainedValue()
            // The tap's source is on the main run loop.
            let swallow = MainActor.assumeIsolated { keys.handle(type, event) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    /// True to swallow the event.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        case .keyDown:
            if held.contains(code) { return true } // a repeat
            // Only a fresh press acts: a key already held down when the panel
            // appeared repeats, and those repeats go on to the app in front.
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return false }
            // ⌘Q and ⌘W too: the panel doesn't take focus, so passing those
            // on would quit or close the app in front, not the one hovered.
            guard event.flags.isDisjoint(with: [.maskControl, .maskAlternate]),
                  let key = Self.letter(event), key == "q" || key == "w" else { return false }
            // Held before acting: acting hides the panel and turns the tap
            // off, which clears `held`, so nothing stays behind afterwards.
            held.insert(code)
            if onKey?(key) == true { return true }
            held.remove(code)
            return false
        case .keyUp:
            return held.remove(code) != nil
        default:
            return false
        }
    }
}
