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
    private var shownPid: pid_t?
    private var pendingShow: DispatchWorkItem?
    private var pendingHide: DispatchWorkItem?
    private var clickMonitor: Any?
    private var started = false
    private var refreshTimer: Timer?

    static let showDelay = 0.08
    static let hideDelay = 0.25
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
            hide()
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

    private func dockHover(_ item: DockItem?) {
        pendingShow?.cancel()
        guard let item, let app = item.app else {
            scheduleHide()
            return
        }
        pendingHide?.cancel()
        if panel.isVisible && shownPid == app.processIdentifier { return }
        // A short wait so sweeping across the Dock doesn't flash previews;
        // none when one is already up and the mouse moves to the next icon.
        let work = DispatchWorkItem { [weak self] in self?.show(app, anchor: item.frame) }
        pendingShow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (panel.isVisible ? 0 : Self.showDelay), execute: work)
    }

    func show(_ app: NSRunningApplication, anchor: CGRect, behind: Bool = false) {
        generation += 1
        let gen = generation
        let pid = app.processIdentifier
        axQueue.async { [weak self] in
            let windows = Windows.list(pid: pid)
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.generation else { return }
                guard !windows.isEmpty else { self.hide(); return }
                self.present(app, windows: windows, anchor: anchor, behind: behind, gen: gen)
            }
        }
    }

    func present(_ app: NSRunningApplication, windows: [WindowInfo], anchor: CGRect, behind: Bool, gen: Int) {
        shownPid = app.processIdentifier
        panel.show(app: app, windows: windows, anchor: anchor, images: thumbs.cached, behind: behind)
        watchClicks()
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

    func hide() {
        generation += 1
        pendingShow?.cancel()
        pendingHide?.cancel()
        shownPid = nil
        panel.orderOut(nil)
        keys.setEnabled(false)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    /// Hides after a grace period, unless by then the mouse is in the panel
    /// or back on the same Dock icon.
    private func scheduleHide() {
        pendingHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.panel.isVisible else { return }
            if self.panel.frame.contains(NSEvent.mouseLocation) { return }
            if let pid = self.shownPid, self.dock.current?.app?.processIdentifier == pid { return }
            self.hide()
        }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hideDelay, execute: work)
    }

    /// A click anywhere else (another app, the Dock, the desktop) dismisses
    /// the panel. Clicks on the panel itself aren't global events.
    private func watchClicks() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    private func pick(_ w: WindowInfo) {
        hide()
        axQueue.async { Windows.focus(w) }
    }

    /// Drops the card once the window is really gone; an app that asks
    /// "Save changes?" keeps it, and so does the card.
    private func close(_ w: WindowInfo) {
        let gen = generation
        axQueue.async { [weak self, axQueue] in
            guard Windows.close(w) else { return }
            axQueue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard !Windows.list(pid: w.pid).contains(where: { $0.id == w.id }) else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, gen == self.generation else { return }
                    self.thumbs.forget(w.id)
                    self.panel.remove(w.id)
                    if !self.panel.isVisible { self.hide() }
                }
            }
        }
    }
}
