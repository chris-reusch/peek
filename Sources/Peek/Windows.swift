import AppKit

struct WindowInfo {
    let id: CGWindowID
    /// The app the window belongs to (its Dock icon).
    let pid: pid_t
    /// The process that draws it: the app, or a helper inside the app's
    /// bundle (Steam's windows belong to "Steam Helper").
    let owner: pid_t
    let title: String
    /// CoreGraphics coordinates (y down).
    let frame: CGRect
    let minimized: Bool
    /// nil for windows on another Space, which Accessibility doesn't list.
    let ax: AXUIElement?
}

/// Lists, focuses and closes an app's windows. Every call may block on the
/// app's Accessibility server (up to `timeout` per message), so callers run
/// them off the main thread.
enum Windows {
    static let timeout: Float = 0.25

    /// The app's windows, frontmost first: Accessibility gives the ones on
    /// this Space (minimized ones too), CoreGraphics the z-order and the ones
    /// on other Spaces.
    static func list(pid: pid_t) -> [WindowInfo] {
        let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let family = Set(family(of: pid))
        // Accessibility is asked only of processes that have a window: an
        // app like Chrome has dozens of helpers, and each silent one would
        // cost a timeout.
        var askAX = [pid]
        for d in all {
            if let o = d[kCGWindowOwnerPID as String] as? pid_t, family.contains(o), !askAX.contains(o),
               (d[kCGWindowLayer as String] as? Int) == 0 { askAX.append(o) }
        }

        var ax: [CGWindowID: (el: AXUIElement, title: String, minimized: Bool)] = [:]
        for p in askAX {
            let app = AXUIElementCreateApplication(p)
            AXUIElementSetMessagingTimeout(app, timeout)
            for el in AX.elements(app, kAXWindowsAttribute) {
                guard let id = Private.windowID(el) else { continue }
                // Skip palettes, sheets and other non-document windows.
                if let sub = AX.string(el, kAXSubroleAttribute),
                   sub != kAXStandardWindowSubrole, sub != kAXDialogSubrole { continue }
                ax[id] = (el, AX.string(el, kAXTitleAttribute) ?? "", AX.bool(el, kAXMinimizedAttribute) ?? false)
            }
        }

        let currentSpaces = Private.currentSpaces()
        var out: [WindowInfo] = []
        var seen = Set<CGWindowID>()
        for d in all {
            guard let owner = d[kCGWindowOwnerPID as String] as? pid_t, family.contains(owner),
                  (d[kCGWindowLayer as String] as? Int) == 0,
                  let id = d[kCGWindowNumber as String] as? CGWindowID,
                  !seen.contains(id),
                  let b = d[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: b) else { continue }
            let cgTitle = d[kCGWindowName as String] as? String ?? ""
            if let a = ax[id] {
                seen.insert(id)
                out.append(WindowInfo(id: id, pid: pid, owner: owner, title: a.title.isEmpty ? cgTitle : a.title,
                                      frame: frame, minimized: a.minimized, ax: a.el))
            } else if !(d[kCGWindowIsOnscreen as String] as? Bool ?? false),
                      !cgTitle.isEmpty, frame.width >= 100, frame.height >= 100,
                      (d[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                      Private.isOnAnotherSpace(id, current: currentSpaces) {
                // Off screen, not known to Accessibility, and on a Space no
                // display shows: a window on another Space. A hidden window
                // on the Space you're in is an app's leftover, not one to
                // switch to. (Titles need Screen Recording.)
                seen.insert(id)
                out.append(WindowInfo(id: id, pid: pid, owner: owner, title: cgTitle, frame: frame, minimized: false, ax: nil))
            }
        }
        return out
    }

    /// The app plus the background helper apps inside its bundle. Some apps
    /// draw their windows from a helper (Steam's main window belongs to
    /// "Steam Helper"), so the app's own process has nothing to show. A
    /// regular app that lives inside another (Xcode's Simulator) stays its
    /// own app.
    static func family(of pid: pid_t) -> [pid_t] {
        guard let path = NSRunningApplication(processIdentifier: pid)?.bundleURL?.standardizedFileURL.path
        else { return [pid] }
        let prefix = path.hasSuffix("/") ? path : path + "/"
        return [pid] + NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier != pid && $0.activationPolicy != .regular && !$0.isTerminated
                && ($0.bundleURL?.standardizedFileURL.path.hasPrefix(prefix) ?? false)
        }.map(\.processIdentifier)
    }

    /// Every app's windows for the switcher: the ones on screen front to
    /// back (the one you're in first), then the rest (minimized, other
    /// Spaces) by app. Apps are asked in parallel, so one that's slow to
    /// answer costs its own timeout, not everyone's.
    static func all() -> [WindowInfo] {
        let me = getpid()
        let pids = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != me }
            .map(\.processIdentifier)
        let lock = NSLock()
        var lists: [Int: [WindowInfo]] = [:]
        DispatchQueue.concurrentPerform(iterations: pids.count) { i in
            let l = list(pid: pids[i])
            lock.withLock { lists[i] = l }
        }
        let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var rank: [CGWindowID: Int] = [:]
        for (i, d) in onScreen.enumerated() {
            if let id = d[kCGWindowNumber as String] as? CGWindowID, rank[id] == nil { rank[id] = i }
        }
        let flat = (0..<pids.count).flatMap { i in (lists[i] ?? []).map { (app: i, w: $0) } }
        return flat.sorted { a, b in
            let ra = a.w.minimized ? nil : rank[a.w.id], rb = b.w.minimized ? nil : rank[b.w.id]
            switch (ra, rb) {
            case let (x?, y?): return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return (a.app, a.w.minimized ? 1 : 0) < (b.app, b.w.minimized ? 1 : 0)
            }
        }.map(\.w)
    }

    static func focus(_ w: WindowInfo) {
        let app = NSRunningApplication(processIdentifier: w.pid)
        if app?.isHidden == true { app?.unhide() }
        if let el = w.ax {
            AXUIElementSetMessagingTimeout(el, timeout)
            if w.minimized {
                AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
        }
        if !Private.bringToFront(pid: w.owner, window: w.id) {
            app?.activate(options: [])
        }
        if let el = w.ax {
            AXUIElementPerformAction(el, kAXRaiseAction as CFString)
        }
    }

    /// Presses the window's close button, as a click would; the app may
    /// still ask to save.
    @discardableResult
    static func close(_ w: WindowInfo) -> Bool {
        guard let el = w.ax else { return false }
        AXUIElementSetMessagingTimeout(el, timeout)
        guard let button = AX.element(el, kAXCloseButtonAttribute) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    /// Quits the app as its Quit menu item would (it may still ask to save).
    /// Not Finder, which has no Quit, and not Peek.
    @discardableResult
    static func quit(pid: pid_t) -> Bool {
        guard pid != getpid(), let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier != "com.apple.finder" else { return false }
        return app.terminate()
    }
}
