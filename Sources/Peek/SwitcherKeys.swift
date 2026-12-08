import AppKit

/// The ⌘Tab keys, taken from the system's app switcher with an event tap
/// (which needs Accessibility): ⌘Tab starts, Tab steps on (⇧Tab and ← →
/// step either way, ↑ ↓ a row), letting go of ⌘ switches, Esc cancels.
/// While the switcher is open no other key reaches the app in front.
@MainActor
final class SwitcherKeys {
    var onStart: ((_ backwards: Bool) -> Void)?
    var onStep: ((Int) -> Void)?
    /// ↑ (-1) and ↓ (+1): a row up or down.
    var onRow: ((Int) -> Void)?
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    /// Q or W pressed while the switcher is open.
    var onKey: ((String) -> Void)?

    private(set) var active = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    private enum Key {
        static let tab: Int64 = 48
        static let escape: Int64 = 53
        static let left: Int64 = 123
        static let right: Int64 = 124
        static let down: Int64 = 125
        static let up: Int64 = 126
    }

    var running: Bool { tap != nil }

    /// False if the tap can't be made (no Accessibility yet).
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, refcon in
            let keys = Unmanaged<SwitcherKeys>.fromOpaque(refcon!).takeUnretainedValue()
            // The tap's source is on the main run loop.
            let swallow = MainActor.assumeIsolated { keys.handle(type, event) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
        active = false
    }

    /// Ends the switcher without a commit (a card was clicked instead).
    func end() { active = false }

    /// True to swallow the event.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The system turns a slow tap off; turn it back on. Events went
            // by unseen meanwhile, the release of ⌘ maybe among them.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            if active && !CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand) {
                active = false
                onCommit?()
            }
            return false
        case .keyDown:
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            // ⌘ is held for as long as the switcher is open. A key without it
            // means its release went unseen: close the switcher and let the
            // key through, so typing never reaches the switcher's keys.
            if active && !flags.contains(.maskCommand) {
                active = false
                onCommit?()
                return false
            }
            if key == Key.tab && flags.contains(.maskCommand) && !flags.contains(.maskControl) && !flags.contains(.maskAlternate) {
                let back = flags.contains(.maskShift)
                if active {
                    onStep?(back ? -1 : 1)
                } else {
                    active = true
                    onStart?(back)
                }
                return true
            }
            guard active else { return false }
            switch key {
            case Key.escape:
                active = false
                onCancel?()
            case Key.left: onStep?(-1)
            case Key.right: onStep?(1)
            case Key.up: onRow?(-1)
            case Key.down: onRow?(1)
            default:
                // ⌘Q and ⌘W act on the switcher's windows, not the app in front.
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
                   let k = HoverKeys.letter(event), k == "q" || k == "w" { onKey?(k) }
            }
            return true
        case .keyUp:
            return active
        case .flagsChanged:
            if active && !event.flags.contains(.maskCommand) {
                active = false
                onCommit?()
            }
            return false
        default:
            return false
        }
    }
}
