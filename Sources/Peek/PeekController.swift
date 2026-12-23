import AppKit
import os

/// Ties the Dock hover to the panel: when to show, switch and hide it, and
/// what a click on a card does.
@MainActor
final class PeekController {
    let dock = DockWatcher()
    let panel = PreviewPanel()
    let thumbs = Thumbnails()

    /// Accessibility calls can block on a busy app, so they run here, one at
    /// a time, never on the main thread.
    private let axQueue = DispatchQueue(label: "app.peek.dock.ax", qos: .userInteractive)
    /// Bumped on every show and hide; results for an older one are dropped.
    private var generation = 0
    /// The app whose preview is up or on its way, and its Dock icon.
    private var target: (pid: pid_t, icon: CGRect)?
    private var pendingShow: DispatchWorkItem?
    private var pendingHide: DispatchWorkItem?
    private var clickMonitor: Any?
    /// Checks the mouse while the panel is up (see `followMouse`).
    private var mouseTimer: Timer?
    /// When the mouse was first seen off the panel and its icon (uptime).
    private var awaySince: TimeInterval?
    private var started = false
    private var refreshTimer: Timer?

    #if DEBUG
    /// Test pipe: stands in for the mouse position.
    var devMouse: NSPoint?
    /// Test pipe: stands in for an app's window list (it may sleep, like a
    /// slow app).
    var devWindows: ((pid_t) -> [WindowInfo])?
    /// Test pipe: how many times the panel has been put up, and why it
    /// went the last few times.
    private(set) var presented = 0
    private(set) var hides: [String] = []
    /// Test pipe: real clicks don't close the panel (see PEEK_DEV_OFFLINE).
    var devOffline = false
    /// Test pipe: stands in for where the Dock has the hovered icon.
    var devIcon: (() -> CGRect)?
    #endif

    private var mouse: NSPoint {
        #if DEBUG
        if let devMouse { return devMouse }
        #endif
        return NSEvent.mouseLocation
    }

    /// Seconds since the Mac started: a clock nothing sets.
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static let showDelay = 0.08
    static let hideDelay = 0.25
    /// How often the mouse is checked while the panel is up.
    static let mouseCheckEvery: TimeInterval = 0.1
    /// How far around its Dock icon the mouse still counts as on it (the
    /// panel sits 6 points above it).
    static let iconSlack: CGFloat = 8
    /// How often an icon that's still on its way into view is looked at, and
    /// for how long at most.
    static let settleEvery: TimeInterval = 0.02
    static let settleLimit: TimeInterval = 3
    /// How often the app you're in has its windows snapshotted.
    static let refreshEvery: TimeInterval = 60

    init() {
        panel.onPick = { [weak self] w in self?.pick(w) }
        panel.onClose = { [weak self] w in self?.close(w) }
        panel.onMouseExit = { [weak self] in self?.scheduleHide() }
        keys.onKey = { [weak self] k in self?.key(k) ?? false }
    }

    /// Q and W on the card under the mouse.
    private let keys = HoverKeys()
    private func key(_ k: String) -> Bool {
        guard let w = panel.window(at: NSEvent.mouseLocation) else { return false }
        if k == "w" {
            close(w)
        } else {
            Windows.quit(pid: w.pid)
            hide("quit key")
        }
        return true
    }

    func start() {
        guard !started else { return }
        started = true
        dock.onHover = { [weak self] item in self?.dockHover(item) }
        dock.start()
        keepFrontSnapshots()
    }

    /// macOS won't capture a window on a desktop you're not on (a
    /// full-screen game, say), so the app you're in has its windows
    /// snapshotted while they're on screen: a moment after you switch to it,
    /// then every minute. Its cards then show that picture once you've left.
    private func keepFrontSnapshots() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // After the switch (and any Space animation) has settled.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.snapshotFront() }
        }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: Self.refreshEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.snapshotFront() }
        }
    }

    private func snapshotFront() {
        guard thumbs.allowed, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != getpid(), app.activationPolicy == .regular else { return }
        let pid = app.processIdentifier
        // Big enough for the ⌘Tab cards, the larger of the two.
        let pixels = max(SwitcherPanel.thumb.width, SwitcherPanel.thumb.height) * (NSScreen.main?.backingScaleFactor ?? 2)
        axQueue.async { [weak self] in
            // Only what's on this desktop: the rest can't be captured anyway.
            let windows = Windows.list(pid: pid).filter { $0.ax != nil && !$0.minimized }
            DispatchQueue.main.async { [weak self] in
                for w in windows {
                    Task { [weak self] in _ = await self?.thumbs.capture(w, pixels: pixels) }
                }
            }
        }
    }

    func dockHover(_ item: DockItem?, behind: Bool = false) {
        pendingShow?.cancel()
        guard let item, let app = item.app else {
            scheduleHide()
            return
        }
        pendingHide?.cancel()
        if panel.isVisible && target?.pid == app.processIdentifier { return }
        // A short wait so sweeping across the Dock doesn't flash previews;
        // none when one is already up and the mouse moves to the next icon.
        let seen = uptime
        let work = DispatchWorkItem { [weak self] in self?.show(app, anchor: item.frame, seen: seen, behind: behind) }
        pendingShow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (panel.isVisible ? 0 : Self.showDelay), execute: work)
    }

    /// `anchor` is the app's Dock icon, as `seen` at that time.
    func show(_ app: NSRunningApplication, anchor: CGRect, seen: TimeInterval = 0, behind: Bool = false, pinned: Bool = false) {
        generation += 1
        let gen = generation
        let pid = app.processIdentifier
        target = (pid, anchor)
        #if DEBUG
        let list = devWindows ?? Windows.list
        #else
        let list = Windows.list
        #endif
        axQueue.async { [weak self] in
            let windows = list(pid)
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.generation else { return }
                guard !windows.isEmpty else { self.hide("no windows"); return }
                let present = { self.present(app, windows: windows, anchor: $0, behind: behind, pinned: pinned, gen: gen) }
                if pinned { present(anchor) } else { self.whenInPlace(anchor, seen: seen, gen: gen, then: present) }
            }
        }
    }

    /// Calls `then` with where the hovered icon is once it stays there. A
    /// Dock that hides says the mouse is on an icon when it has only begun to
    /// slide into view: a preview put above the icon right then would end up
    /// on top of the Dock.
    private func whenInPlace(_ icon: CGRect, seen: TimeInterval, since: TimeInterval? = nil, gen: Int, then: @escaping (CGRect) -> Void) {
        guard gen == generation else { return }
        let now = uptime, since = since ?? now
        var (icon, seen) = (icon, seen)
        // (Two looks within one frame of the animation would find it still.)
        if now - seen >= Self.settleEvery, let new = iconNow() {
            if PreviewPanel.isInPlace(new, was: icon) { then(new); return }
            (icon, seen) = (new, now)
        }
        if now - since > Self.settleLimit {
            if PreviewPanel.isInPlace(icon, was: icon) && mouseIsHome() { then(icon) } else { hide("the Dock stayed away") }
            return
        }
        let wait = now - seen >= Self.settleEvery ? Self.settleEvery : Self.settleEvery - (now - seen)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            self?.whenInPlace(icon, seen: seen, since: since, gen: gen, then: then)
        }
    }

    /// Where the icon the preview is for is now, if the Dock says the mouse is
    /// on it.
    private func iconNow() -> CGRect? {
        #if DEBUG
        if let devIcon { return devIcon() }
        #endif
        guard let target, let now = dock.hovered(), now.app?.processIdentifier == target.pid else { return nil }
        return now.frame
    }

    /// `pinned` keeps it up wherever the mouse is (the test pipe's
    /// screenshots); otherwise it goes when the mouse does.
    func present(_ app: NSRunningApplication, windows: [WindowInfo], anchor: CGRect, behind: Bool, pinned: Bool = false, gen: Int) {
        #if DEBUG
        presented += 1
        #endif
        target = (app.processIdentifier, anchor)
        panel.show(app: app, windows: windows, anchor: anchor, images: thumbs.cached, behind: behind)
        watchClicks()
        if !pinned { followMouse() }
        if !behind { keys.setEnabled(true) }
        let pixels = max(PreviewPanel.thumb.width, PreviewPanel.thumb.height) * (panel.backingScaleFactor)
        for w in windows where !w.minimized {
            Task { [weak self] in
                guard let image = await self?.thumbs.capture(w, pixels: pixels),
                      let self, gen == self.generation else { return }
                self.panel.setImage(image, for: w.id)
            }
        }
    }

    /// `why` is kept in debug builds, for the test pipe's status.
    func hide(_ why: String = "asked") {
        #if DEBUG
        hides.append(why)
        if hides.count > 6 { hides.removeFirst() }
        #endif
        generation += 1
        pendingShow?.cancel()
        pendingHide?.cancel()
        target = nil
        panel.orderOut(nil)
        keys.setEnabled(false)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        mouseTimer?.invalidate()
        mouseTimer = nil
        // The Dock may never have said the mouse left the icon; a stale
        // highlight would swallow the next hover on it.
        dock.resync()
    }

    /// Hides after a grace period, unless by then the mouse is on the panel
    /// or back on its Dock icon. A preview still on its way goes too: a busy
    /// app's window list can take longer than the grace period.
    private func scheduleHide() {
        pendingHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.target != nil, !self.mouseIsHome() else { return }
            self.hide("left")
        }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hideDelay, execute: work)
    }

    /// While the panel is up, the mouse is checked a few times a second, and
    /// the panel goes once the mouse has been off it and off its Dock icon
    /// for the grace period. Events alone miss cases: the Dock doesn't always
    /// say when the mouse leaves an icon, a busy app's preview can turn up
    /// after the mouse has left, and a mouse that never enters the panel
    /// never leaves it either.
    private func followMouse() {
        awaySince = nil
        guard mouseTimer == nil else { return }
        mouseTimer = Timer.scheduledTimer(withTimeInterval: Self.mouseCheckEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkMouse() }
        }
    }

    private func checkMouse() {
        guard panel.isVisible else {
            mouseTimer?.invalidate()
            mouseTimer = nil
            return
        }
        // An icon that has moved or grown since (magnification) isn't covered.
        if !panel.frame.contains(mouse), let target, let now = iconNow(), panel.frame.intersects(now) {
            self.target = (target.pid, now)
            panel.follow(now)
        }
        if mouseIsHome() {
            awaySince = nil
            return
        }
        let now = uptime
        guard let since = awaySince else {
            awaySince = now
            return
        }
        if now - since >= Self.hideDelay { hide("mouse away") }
    }

    /// Whether the mouse is on the panel, or on (or just beside) the Dock
    /// icon the preview is for.
    private func mouseIsHome() -> Bool {
        guard let target else { return false }
        let m = mouse
        if panel.isVisible && panel.frame.contains(m) { return true }
        if target.icon.insetBy(dx: -Self.iconSlack, dy: -Self.iconSlack).contains(m) { return true }
        // The icon may have moved since it was hovered (magnification, or an
        // app that opened or quit): ask the Dock where it is now.
        guard let now = iconNow(), now.insetBy(dx: -Self.iconSlack, dy: -Self.iconSlack).contains(m) else { return false }
        self.target = (target.pid, now)
        return true
    }

    /// A click anywhere else (another app, the Dock, the desktop) dismisses
    /// the panel. Clicks on the panel itself aren't global events.
    private func watchClicks() {
        #if DEBUG
        if devOffline { return }
        #endif
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide("click") }
        }
    }

    #if DEBUG
    /// Test pipe: a click on the card at `index`.
    func devPick(_ index: Int) {
        let shown = panel.shownWindows
        guard shown.indices.contains(index) else { return }
        pick(shown[index])
    }

    /// Test pipe: a click on the close button of the card at `index`.
    func devClose(_ index: Int) {
        let shown = panel.shownWindows
        guard shown.indices.contains(index) else { return }
        close(shown[index])
    }
    #endif

    private func pick(_ w: WindowInfo) {
        hide("picked")
        axQueue.async { Windows.focus(w) }
    }

    /// Drops the card once the window is really gone; an app that asks
    /// "Save changes?" keeps it, and so does the card.
    private func close(_ w: WindowInfo) {
        let gen = generation
        Windows.close(w, on: axQueue) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.thumbs.forget(w.id)
            self.panel.remove(w.id)
            if !self.panel.isVisible { self.hide("last card closed") }
        }
    }
}
