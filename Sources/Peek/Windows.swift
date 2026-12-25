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
    /// nil for windows on another Space, which Accessibility doesn't list,
    /// and for those of an app that is too busy to answer.
    let ax: AXUIElement?
    /// Not a window: the card of an app that's open with none (LibreOffice
    /// once you've closed its last document), so ⌘Tab still gets you there.
    var windowless = false

    /// The card of an app with no window. Its id is made up from the top of
    /// the range, where no real window's is (those count up from 1).
    static func app(_ app: NSRunningApplication) -> WindowInfo {
        let pid = app.processIdentifier
        return WindowInfo(id: CGWindowID.max - CGWindowID(pid), pid: pid, owner: pid, title: app.localizedName ?? "",
                          frame: .zero, minimized: false, ax: nil, windowless: true)
    }
}

/// Lists, focuses and closes an app's windows. Every call may block on the
/// app's Accessibility server (up to `timeout` per message), so callers run
/// them off the main thread.
enum Windows {
    static let timeout: Float = 0.25

    /// The app's windows, frontmost first: Accessibility gives the ones on
    /// this Space (minimized ones too), CoreGraphics the z-order, the ones on
    /// other Spaces, and what's on screen of an app too busy to answer.
    static func list(pid: pid_t) -> [WindowInfo] {
        list(pid: pid, stacking: stacking())
    }

    /// Front to back, every window on screen. Only the on-screen list is in
    /// that order; the full one isn't (it tends to put newer windows first).
    static func stacking() -> [CGWindowID: Int] {
        let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var rank: [CGWindowID: Int] = [:]
        for (i, d) in onScreen.enumerated() {
            if let id = d[kCGWindowNumber as String] as? CGWindowID, rank[id] == nil { rank[id] = i }
        }
        return rank
    }

    private static func list(pid: pid_t, stacking rank: [CGWindowID: Int]) -> [WindowInfo] {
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
        var busy = Set<pid_t>()
        for p in askAX {
            let app = AXUIElementCreateApplication(p)
            AXUIElementSetMessagingTimeout(app, timeout)
            guard let windows = AX.elementsIfAnswered(app, kAXWindowsAttribute) else {
                busy.insert(p)
                continue
            }
            for el in windows {
                guard let id = Private.windowID(el) else { continue }
                // Skip palettes, sheets and other non-document windows.
                if let sub = AX.string(el, kAXSubroleAttribute),
                   sub != kAXStandardWindowSubrole, sub != kAXDialogSubrole { continue }
                ax[id] = (el, AX.string(el, kAXTitleAttribute) ?? "", AX.bool(el, kAXMinimizedAttribute) ?? false)
            }
        }

        let currentSpaces = Private.currentSpaces()
        // For a window with no title at all, like LibreOffice's Start Center.
        let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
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
                let title = !a.title.isEmpty ? a.title : !cgTitle.isEmpty ? cgTitle : appName
                out.append(WindowInfo(id: id, pid: pid, owner: owner, title: title,
                                      frame: frame, minimized: a.minimized, ax: a.el))
            } else if frame.width >= 100, frame.height >= 100,
                      (d[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                      d[kCGWindowIsOnscreen as String] as? Bool ?? false
                          ? busy.contains(owner)
                          : !cgTitle.isEmpty && Private.isOnAnotherSpace(id, current: currentSpaces) {
                // On screen, but its app couldn't say so. Or off screen, not
                // known to Accessibility, and on a Space no display shows: a
                // window on another Space. A hidden window on the Space you're
                // in is an app's leftover, not one to switch to. (Titles need
                // Screen Recording.)
                seen.insert(id)
                out.append(WindowInfo(id: id, pid: pid, owner: owner, title: cgTitle.isEmpty ? appName : cgTitle,
                                      frame: frame, minimized: false, ax: nil))
            }
        }
        // The ones on screen front to back, then the rest (minimized, other
        // Spaces) as they came.
        return out.enumerated().sorted { a, b in
            let ra = rank[a.element.id] ?? Int.max, rb = rank[b.element.id] ?? Int.max
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    /// The app plus the background helper apps inside its bundle. Some apps
    /// draw their windows from a helper (Steam's main window belongs to
    /// "Steam Helper"), so the app's own process has nothing to show. A
    /// regular app that lives inside another (Xcode's Simulator) stays its
    /// own app.
    static func family(of pid: pid_t) -> [pid_t] {
        guard let app = NSRunningApplication(processIdentifier: pid), let folder = folder(of: app) else { return [pid] }
        return [pid] + NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier != pid && $0.activationPolicy != .regular && !$0.isTerminated
                && ($0.bundleURL?.standardizedFileURL.path.hasPrefix(folder) ?? false)
        }.map(\.processIdentifier)
    }

    /// The other way round: the app a background helper belongs to (the
    /// innermost, if apps are nested). Anything else is its own app.
    static func app(of process: NSRunningApplication) -> NSRunningApplication {
        guard process.activationPolicy != .regular, let path = process.bundleURL?.standardizedFileURL.path
        else { return process }
        var found: (app: NSRunningApplication, folder: String)?
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            guard let folder = folder(of: app), path.hasPrefix(folder),
                  folder.count > found?.folder.count ?? 0 else { continue }
            found = (app, folder)
        }
        return found?.app ?? process
    }

    /// An app's bundle, as the start of the path of everything inside it.
    private static func folder(of app: NSRunningApplication) -> String? {
        guard let path = app.bundleURL?.standardizedFileURL.path else { return nil }
        return path.hasSuffix("/") ? path : path + "/"
    }

    /// The app you're in. macOS names the process in front, which can be a
    /// helper: in Steam it's "Steam Helper", while the cards say Steam.
    @MainActor
    static func frontApp() -> NSRunningApplication? {
        NSWorkspace.shared.frontmostApplication.map(app(of:))
    }

    /// Every app's windows for the switcher: the ones on screen front to
    /// back (the one you're in first), then the rest (minimized, other
    /// Spaces) by app, then the apps open with no window. Apps are asked in
    /// parallel, so one that's slow to answer costs its own timeout, not
    /// everyone's. `front` is the app you're in (`frontApp()`).
    static func all(front: pid_t?) -> [WindowInfo] {
        let me = getpid()
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != me }
        let rank = stacking()
        let lock = NSLock()
        var lists: [Int: [WindowInfo]] = [:]
        DispatchQueue.concurrentPerform(iterations: apps.count) { i in
            let l = list(pid: apps[i].processIdentifier, stacking: rank)
            lock.withLock { lists[i] = l }
        }
        let flat = (0..<apps.count).flatMap { i in (lists[i] ?? []).map { (app: i, w: $0) } }
        var out = flat.sorted { a, b in
            let ra = a.w.minimized ? nil : rank[a.w.id], rb = b.w.minimized ? nil : rank[b.w.id]
            switch (ra, rb) {
            case let (x?, y?): return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return (a.app, a.w.minimized ? 1 : 0) < (b.app, b.w.minimized ? 1 : 0)
            }
        }.map(\.w)
        // An app open with no window gets a card too, as the system's ⌘Tab
        // lists it: at the end, or first if it's the app you're in, so a
        // quick ⌘Tab still takes you to the window on top.
        for (i, app) in apps.enumerated() where lists[i]?.isEmpty ?? true {
            if app.processIdentifier == front { out.insert(.app(app), at: 0) } else { out.append(.app(app)) }
        }
        return out
    }

    static func focus(_ w: WindowInfo) {
        let app = NSRunningApplication(processIdentifier: w.pid)
        if app?.isHidden == true { app?.unhide() }
        if w.windowless { return reopen(app) }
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

    /// What a click on the app's Dock icon does: brings it forward and asks
    /// it to reopen, so an app with no window shows one (LibreOffice its
    /// Start Center).
    private static func reopen(_ app: NSRunningApplication?) {
        guard let app else { return }
        if !Private.bringToFront(pid: app.processIdentifier) { app.activate(options: []) }
        guard let url = app.bundleURL else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: config)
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

    /// Closes the window, then looks for it every quarter of a second, for
    /// up to three, and calls `gone` once it isn't there any more: some take
    /// a while (an animation, a slow app, "Save changes?"). Works on `queue`;
    /// calls back on the main one.
    static func close(_ w: WindowInfo, on queue: DispatchQueue, gone: @escaping @MainActor () -> Void) {
        func look(_ tries: Int) {
            queue.asyncAfter(deadline: .now() + 0.25) {
                if list(pid: w.pid).contains(where: { $0.id == w.id }) {
                    if tries > 1 { look(tries - 1) }
                } else {
                    DispatchQueue.main.async { gone() }
                }
            }
        }
        queue.async { if close(w) { look(12) } }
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
