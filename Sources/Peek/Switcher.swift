import AppKit
import os

/// The ⌘Tab window switcher: every window of every app as a card, in the
/// middle of the screen the mouse is on.
@MainActor
final class SwitcherPanel: NSPanel {
    var onPick: ((WindowInfo) -> Void)?
    var onClose: ((WindowInfo) -> Void)?

    private let effect = NSVisualEffectView()
    private let root = FlippedView()
    private var cards: [CardView] = []

    static let pad: CGFloat = 14
    static let gap: CGFloat = 8
    /// The biggest a card's picture gets; smaller when many windows must fit.
    static let thumb = CGSize(width: 240, height: 150)

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true

        effect.material = .hudWindow
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.maskImage = PreviewPanel.roundedMask(radius: 18)
        contentView = effect
        root.autoresizingMask = [.width, .height]
        effect.addSubview(root)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var count: Int { cards.count }

    /// The window whose card is at `point` (screen coordinates).
    func window(at point: NSPoint) -> WindowInfo? {
        CardView.card(in: cards, of: self, at: point)?.info
    }
    /// Cards per row, as last laid out.
    private(set) var columns = 1

    func show(windows: [WindowInfo], selected: Int, images: (CGWindowID) -> CGImage?, behind: Bool = false) {
        cards.forEach { $0.removeFromSuperview() }
        var icons: [pid_t: NSImage] = [:]
        let fallback = NSImage(named: NSImage.applicationIconName)!
        cards = windows.map { w in
            let icon = icons[w.pid] ?? NSRunningApplication(processIdentifier: w.pid)?.icon ?? fallback
            icons[w.pid] = icon
            let card = CardView(info: w, icon: icon, image: images(w.id), showsAppIcon: true)
            card.onPick = { [weak self] in self?.onPick?($0) }
            card.onClose = { [weak self] in self?.onClose?($0) }
            root.addSubview(card)
            return card
        }
        select(selected)
        relayout()
        if behind {
            level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
            orderBack(nil)
        } else {
            level = .popUpMenu
            orderFrontRegardless()
        }
    }

    func select(_ index: Int) {
        for (i, card) in cards.enumerated() { card.selected = i == index }
    }

    func setImage(_ image: CGImage, for id: CGWindowID) {
        cards.first { $0.info.id == id }?.setImage(image)
    }

    /// Drops a closed window's card; returns its index, if it was shown.
    @discardableResult
    func remove(_ id: CGWindowID) -> Int? {
        guard let i = cards.firstIndex(where: { $0.info.id == id }) else { return nil }
        cards.remove(at: i).removeFromSuperview()
        if cards.isEmpty { orderOut(nil) } else { relayout() }
        return i
    }

    /// Rows of cards, as big as fit: the picture shrinks (to 40% at most)
    /// before the panel would outgrow the screen.
    private func relayout() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let room = screen.visibleFrame.insetBy(dx: 40, dy: 40)
        var scale: CGFloat = 1
        var card = CardView.size(thumb: Self.thumb)
        var perLine = 1, rows = 1
        while true {
            card = CardView.size(thumb: CGSize(width: Self.thumb.width * scale, height: Self.thumb.height * scale))
            perLine = max(1, min(cards.count, Int((room.width - 2 * Self.pad + Self.gap) / (card.width + Self.gap))))
            rows = (cards.count + perLine - 1) / perLine
            let height = 2 * Self.pad + CGFloat(rows) * card.height + CGFloat(rows - 1) * Self.gap
            if height <= room.height || scale <= 0.4 { break }
            scale *= 0.9
        }
        let cols = min(perLine, cards.count)
        columns = perLine
        let width = 2 * Self.pad + CGFloat(cols) * card.width + CGFloat(cols - 1) * Self.gap
        let height = 2 * Self.pad + CGFloat(rows) * card.height + CGFloat(rows - 1) * Self.gap
        for (i, c) in cards.enumerated() {
            // The last row is centred.
            let row = i / perLine
            let inRow = row == rows - 1 ? cards.count - row * perLine : perLine
            let rowWidth = CGFloat(inRow) * card.width + CGFloat(inRow - 1) * Self.gap
            let x0 = (width - rowWidth) / 2
            c.frame = CGRect(x: x0 + CGFloat(i % perLine) * (card.width + Self.gap),
                             y: Self.pad + CGFloat(row) * (card.height + Self.gap),
                             width: card.width, height: card.height)
        }
        let frame = CGRect(x: screen.visibleFrame.midX - width / 2, y: screen.visibleFrame.midY - height / 2,
                           width: min(width, room.width + 80), height: min(height, room.height + 80))
        setFrame(frame, display: true)
    }
}

/// What ⌘Tab does: list the windows (off the main thread), show them, keep
/// the selection, and switch on release. A quick ⌘Tab that's let go before
/// the list is in still switches, to the window behind the current one.
@MainActor
final class SwitcherController {
    let keys = SwitcherKeys()
    let panel = SwitcherPanel()
    private let thumbs: Thumbnails
    /// Listing and focusing, one at a time, never on the main thread.
    private let queue = DispatchQueue(label: "app.peek.dock.switcher", qos: .userInteractive)
    private var windows: [WindowInfo] = []
    private var selected = 0
    private var generation = 0
    private var backwards = false
    /// Steps taken before the list arrived.
    private var pendingSteps = 0
    private var commitWhenLoaded = false
    private var mouseAtShow = NSPoint.zero
    /// Called before the switcher shows (to hide the Dock previews).
    var willShow: (() -> Void)?

    static let enabledKey = "switcherEnabled"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    init(thumbs: Thumbnails) {
        self.thumbs = thumbs
        keys.onStart = { [weak self] back in self?.begin(backwards: back) }
        keys.onStep = { [weak self] d in self?.step(d) }
        keys.onRow = { [weak self] d in self?.row(d) }
        keys.onCommit = { [weak self] in self?.commit() }
        keys.onCancel = { [weak self] in self?.close() }
        keys.onKey = { [weak self] k in self?.key(k) }
        panel.onPick = { [weak self] w in
            self?.keys.end()
            self?.switchTo(w)
        }
        panel.onClose = { [weak self] w in self?.closeWindow(w) }
    }

    /// Starts taking ⌘Tab, if it's turned on; false without Accessibility.
    @discardableResult
    func start() -> Bool {
        guard Self.enabled else { return true }
        return keys.start()
    }

    func stop() {
        keys.stop()
        close()
    }

    func begin(backwards: Bool) {
        generation += 1
        let gen = generation
        windows = []
        pendingSteps = 0
        commitWhenLoaded = false
        self.backwards = backwards
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        queue.async { [weak self] in
            let all = Windows.all(front: front)
            DispatchQueue.main.async { [weak self] in self?.loaded(all, front: front, gen: gen) }
        }
    }

    /// Shows `windows` as the switcher would, without the keys (dev hook).
    func preview(behind: Bool) {
        generation += 1
        let gen = generation
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        queue.async { [weak self] in
            let all = Windows.all(front: front)
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.generation else { return }
                self.windows = all
                self.selected = all.count > 1 ? 1 : 0
                self.present(behind: behind, gen: gen)
            }
        }
    }

    /// `front`: the app you were in when ⌘Tab went down.
    private func loaded(_ all: [WindowInfo], front: pid_t?, gen: Int) {
        guard gen == generation, keys.active || commitWhenLoaded else { return }
        windows = all
        guard !all.isEmpty else { return close() }
        // The first card is normally the window you're in, so ⌘Tab starts on
        // the next. If the app you're in shows nothing here (its windows
        // are minimized), the first card is already somewhere else.
        let next = all[0].pid == front ? 1 : 0
        selected = wrap((backwards ? all.count - 1 : min(next, all.count - 1)) + pendingSteps)
        if commitWhenLoaded { return commit() }
        willShow?()
        present(behind: false, gen: gen)
    }

    private func present(behind: Bool, gen: Int) {
        mouseAtShow = NSEvent.mouseLocation
        panel.show(windows: windows, selected: selected, images: thumbs.cached, behind: behind)
        let pixels = max(SwitcherPanel.thumb.width, SwitcherPanel.thumb.height) * panel.backingScaleFactor
        for w in windows where !w.minimized {
            Task { [weak self] in
                guard let image = await self?.thumbs.capture(w, pixels: pixels),
                      let self, gen == self.generation else { return }
                self.panel.setImage(image, for: w.id)
            }
        }
    }

    private func step(_ d: Int) {
        guard !windows.isEmpty else { pendingSteps += d; return }
        selected = wrap(selected + d)
        panel.select(selected)
    }

    /// A row down (+1) or up (-1), same column; past the last row it
    /// comes round to the first, and the other way.
    private func row(_ d: Int) {
        let n = windows.count, cols = panel.columns
        guard n > 0, cols < n else { return }
        let lastRow = (n - 1) / cols
        var r = selected / cols + d
        if r > lastRow { r = 0 } else if r < 0 { r = lastRow }
        selected = min(r * cols + selected % cols, n - 1)
        panel.select(selected)
    }

    private func commit() {
        guard !windows.isEmpty else { commitWhenLoaded = true; return }
        switchTo(windows[selected])
    }

    #if DEBUG
    /// Test pipe: a click on the card at `index`.
    func devPick(_ index: Int) {
        guard windows.indices.contains(index) else { return }
        switchTo(windows[index])
    }
    #endif

    private func switchTo(_ w: WindowInfo) {
        close()
        queue.async { Windows.focus(w) }
    }

    func close() {
        generation += 1
        panel.orderOut(nil)
        windows = []
    }

    /// ⌘Q and ⌘W with the switcher open (⌘ is still held): quit the app or
    /// close the window under the mouse, or else the selected one. The
    /// mouse counts only once it has moved since the switcher opened: the
    /// panel appears under wherever it happened to be resting.
    private func key(_ k: String) {
        guard !windows.isEmpty else { return }
        let mouse = NSEvent.mouseLocation
        let w = (mouse != mouseAtShow ? panel.window(at: mouse) : nil) ?? windows[selected]
        if k == "w" { closeWindow(w) } else { quitApp(w.pid) }
    }

    /// The card's ✕: closes the window, and drops the card once it's gone
    /// (an app asking "Save changes?" keeps it).
    private func closeWindow(_ w: WindowInfo) {
        let gen = generation
        queue.async { [weak self] in
            guard Windows.close(w) else { return }
            Thread.sleep(forTimeInterval: 0.3)
            guard !Windows.list(pid: w.pid).contains(where: { $0.id == w.id }) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.generation else { return }
                self.drop(w.id)
            }
        }
    }

    /// Asks the app to quit, and drops all its cards once it has (checked
    /// for 2 s; one that asks "Save changes?" first keeps them).
    private func quitApp(_ pid: pid_t) {
        guard Windows.quit(pid: pid) else { return }
        waitForQuit(pid, gen: generation, tries: 8)
    }

    private func waitForQuit(_ pid: pid_t, gen: Int, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, gen == self.generation else { return }
            if let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
                if tries > 1 { self.waitForQuit(pid, gen: gen, tries: tries - 1) }
                return
            }
            for w in self.windows where w.pid == pid { self.drop(w.id) }
        }
    }

    /// Takes a window that's gone out of the list and the panel.
    private func drop(_ id: CGWindowID) {
        guard let i = panel.remove(id) else { return }
        thumbs.forget(id)
        windows.remove(at: i)
        if windows.isEmpty { keys.end(); return close() }
        if selected >= i { selected = wrap(selected - (selected > i ? 1 : 0)) }
        panel.select(selected)
    }

    private func wrap(_ i: Int) -> Int {
        let n = windows.count
        return n == 0 ? 0 : ((i % n) + n) % n
    }
}
