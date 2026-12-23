import AppKit

enum DockEdge { case bottom, left, right }

/// The floating panel of window cards. It never becomes key or active, so
/// showing it doesn't take focus from the app you're in.
@MainActor
final class PreviewPanel: NSPanel {
    var onPick: ((WindowInfo) -> Void)?
    var onClose: ((WindowInfo) -> Void)?
    var onMouseExit: (() -> Void)?

    private let effect = NSVisualEffectView()
    private let root = FlippedView()
    private let header = NSTextField(labelWithString: "")
    private let headerIcon = NSImageView()
    private var cards: [CardView] = []
    private var app: NSRunningApplication?
    private var anchor = CGRect.zero

    static let pad: CGFloat = 10
    static let gap: CGFloat = 8
    static let headerHeight: CGFloat = 24
    static let thumb = CGSize(width: 208, height: 130)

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

        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.maskImage = Self.roundedMask(radius: 14)
        contentView = effect
        root.autoresizingMask = [.width, .height]
        effect.addSubview(root)

        header.font = .systemFont(ofSize: 12, weight: .semibold)
        header.textColor = .secondaryLabelColor
        header.lineBreakMode = .byTruncatingTail
        root.addSubview(headerIcon)
        root.addSubview(header)

        effect.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func mouseExited(with event: NSEvent) { onMouseExit?() }

    var shownWindows: [WindowInfo] { cards.map(\.info) }

    /// The window whose card is at `point` (screen coordinates).
    func window(at point: NSPoint) -> WindowInfo? {
        CardView.card(in: cards, of: self, at: point)?.info
    }

    /// Lays out one card per window next to the Dock icon at `anchor`
    /// (Cocoa coordinates). `behind` puts it under every other window
    /// instead, where it can be screenshotted in development unseen.
    func show(app: NSRunningApplication, windows: [WindowInfo], anchor: CGRect, images: (CGWindowID) -> CGImage?, behind: Bool = false) {
        self.app = app
        self.anchor = anchor
        header.stringValue = app.localizedName ?? ""
        headerIcon.image = app.icon
        cards.forEach { $0.removeFromSuperview() }
        let icon = app.icon ?? NSImage(named: NSImage.applicationIconName)!
        cards = windows.map { w in
            let card = CardView(info: w, icon: icon, image: images(w.id))
            card.onPick = { [weak self] in self?.onPick?($0) }
            card.onClose = { [weak self] in self?.onClose?($0) }
            root.addSubview(card)
            return card
        }
        relayout()
        if behind {
            level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
            orderBack(nil)
        } else {
            level = .popUpMenu
            orderFrontRegardless()
        }
    }

    /// The Dock icon it's for is at `icon` now.
    func follow(_ icon: CGRect) {
        anchor = icon
        relayout()
    }

    func setImage(_ image: CGImage, for id: CGWindowID) {
        cards.first { $0.info.id == id }?.setImage(image)
    }

    func remove(_ id: CGWindowID) {
        cards.removeAll { card in
            guard card.info.id == id else { return false }
            card.removeFromSuperview()
            return true
        }
        if cards.isEmpty { orderOut(nil) } else { relayout() }
    }

    private func relayout() {
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main ?? NSScreen.screens[0]
        let edge = Self.edge(of: anchor, on: screen.frame)
        let cardSize = CardView.size(thumb: Self.thumb)

        // Cards run along the Dock and wrap when they'd leave the screen.
        let along = edge == .bottom ? screen.frame.width : screen.frame.height - Self.headerHeight
        let room = along - 40 - 2 * Self.pad + Self.gap
        let step = edge == .bottom ? cardSize.width + Self.gap : cardSize.height + Self.gap
        let perLine = max(1, min(cards.count, Int(room / step)))
        let lines = (cards.count + perLine - 1) / perLine
        let (cols, rows) = edge == .bottom ? (perLine, lines) : (lines, perLine)

        let width = 2 * Self.pad + CGFloat(cols) * cardSize.width + CGFloat(cols - 1) * Self.gap
        let height = 2 * Self.pad + Self.headerHeight + CGFloat(rows) * cardSize.height + CGFloat(rows - 1) * Self.gap

        headerIcon.frame = CGRect(x: Self.pad + 4, y: Self.pad, width: 16, height: 16)
        header.frame = CGRect(x: Self.pad + 26, y: Self.pad, width: width - 2 * Self.pad - 30, height: 16)
        for (i, card) in cards.enumerated() {
            let (col, row) = edge == .bottom ? (i % perLine, i / perLine) : (i / perLine, i % perLine)
            card.frame = CGRect(x: Self.pad + CGFloat(col) * (cardSize.width + Self.gap),
                                y: Self.pad + Self.headerHeight + CGFloat(row) * (cardSize.height + Self.gap),
                                width: cardSize.width, height: cardSize.height)
        }

        var origin: CGPoint
        switch edge {
        case .bottom: origin = CGPoint(x: anchor.midX - width / 2, y: anchor.maxY + 6)
        case .left: origin = CGPoint(x: anchor.maxX + 6, y: anchor.midY - height / 2)
        case .right: origin = CGPoint(x: anchor.minX - 6 - width, y: anchor.midY - height / 2)
        }
        let bounds = screen.frame.insetBy(dx: 8, dy: 8)
        origin.x = min(max(origin.x, bounds.minX), bounds.maxX - width)
        origin.y = min(max(origin.y, bounds.minY), bounds.maxY - height)
        setFrame(CGRect(origin: origin, size: CGSize(width: width, height: height)), display: true)
    }

    /// Whether a Dock icon that was at `was` a moment ago and is at `icon` now
    /// is in view (a hidden Dock waits beyond the screen edge), and neither
    /// slides in or out nor grows.
    static func isInPlace(_ icon: CGRect, was: CGRect) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: icon.midX, y: icon.midY)) }) else { return false }
        return edge(of: icon, on: screen.frame) == .bottom
            ? abs(icon.minY - was.minY) < 1 && abs(icon.maxY - was.maxY) < 1
            : abs(icon.minX - was.minX) < 1 && abs(icon.maxX - was.maxX) < 1
    }

    /// The Dock sits on whichever screen edge the icon is closest to.
    static func edge(of item: CGRect, on screen: CGRect) -> DockEdge {
        let bottom = item.minY - screen.minY
        let left = item.minX - screen.minX
        let right = screen.maxX - item.maxX
        if bottom <= left && bottom <= right { return .bottom }
        return left <= right ? .left : .right
    }

    static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// One window: snapshot, title, and a close button on hover.
@MainActor
final class CardView: NSView {
    let info: WindowInfo
    var onPick: ((WindowInfo) -> Void)?
    var onClose: ((WindowInfo) -> Void)?

    private let thumbView = NSView()
    private let thumb = CALayer()
    private let placeholder = CALayer()
    private let title = NSTextField(labelWithString: "")
    private let closeIcon = NSImageView()
    /// The app's icon beside the title (the switcher mixes apps).
    private let badge = NSImageView()
    private var hovering = false { didSet { updateColors() } }
    /// The switcher's current card.
    var selected = false { didSet { updateColors() } }
    private var pressed = false

    static let inset: CGFloat = 6
    static let titleHeight: CGFloat = 16
    static let closeSize: CGFloat = 18

    static func size(thumb: CGSize) -> CGSize {
        CGSize(width: thumb.width + 2 * inset, height: thumb.height + 2 * inset + 4 + titleHeight)
    }

    /// Which of `cards` (all in `window`) is at `point`, in screen coordinates.
    static func card(in cards: [CardView], of window: NSWindow, at point: NSPoint) -> CardView? {
        guard window.isVisible, window.frame.contains(point) else { return nil }
        let p = window.convertPoint(fromScreen: point)
        return cards.first { $0.bounds.contains($0.convert(p, from: nil)) }
    }

    init(info: WindowInfo, icon: NSImage, image: CGImage?, showsAppIcon: Bool = false) {
        self.info = info
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9

        thumb.cornerRadius = 5
        thumb.masksToBounds = true
        thumb.contentsGravity = .resizeAspect
        thumb.opacity = info.minimized ? 0.55 : 1
        placeholder.contents = icon
        placeholder.contentsGravity = .resizeAspect
        thumb.addSublayer(placeholder)
        thumbView.layer = thumb // layer-hosting: the view shows exactly this layer
        thumbView.wantsLayer = true
        addSubview(thumbView)

        title.stringValue = info.title.isEmpty ? "Untitled" : info.title
        title.font = .systemFont(ofSize: 11)
        title.lineBreakMode = .byTruncatingTail
        title.alignment = .center
        title.textColor = info.minimized ? .secondaryLabelColor : .labelColor
        addSubview(title)

        if showsAppIcon {
            badge.image = icon
            badge.imageScaling = .scaleProportionallyUpOrDown
            addSubview(badge)
        }

        closeIcon.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        closeIcon.symbolConfiguration = .init(pointSize: 15, weight: .regular).applying(.init(hierarchicalColor: .labelColor))
        closeIcon.isHidden = true
        addSubview(closeIcon)

        if let image { setImage(image) }
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func setImage(_ image: CGImage) {
        thumb.contents = image
        placeholder.isHidden = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let box = CGRect(x: Self.inset, y: Self.inset, width: bounds.width - 2 * Self.inset,
                         height: bounds.height - 2 * Self.inset - 4 - Self.titleHeight)
        // Fit the window's shape into the box, so the corners round the
        // picture and not empty space.
        let aspect = info.frame.height > 0 ? info.frame.width / info.frame.height : 1.6
        var fit = box.size
        if fit.width / fit.height > aspect { fit.width = fit.height * aspect } else { fit.height = fit.width / aspect }
        thumbView.frame = CGRect(x: box.midX - fit.width / 2, y: box.midY - fit.height / 2, width: fit.width, height: fit.height)
        let iconSide = min(48, fit.width * 0.6, fit.height * 0.6)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeholder.frame = CGRect(x: (fit.width - iconSide) / 2, y: (fit.height - iconSide) / 2, width: iconSide, height: iconSide)
        CATransaction.commit()
        if badge.superview != nil {
            // Icon and title centred together under the picture.
            let side = Self.titleHeight
            // (A truncating label's intrinsic width is capped by its frame.)
            let full = title.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: 10_000, height: Self.titleHeight)).width ?? box.width
            let textWidth = min(ceil(full) + 2, box.width - side - 4)
            let x = box.midX - (side + 4 + textWidth) / 2
            badge.frame = CGRect(x: x, y: box.maxY + 4, width: side, height: side)
            title.frame = CGRect(x: x + side + 4, y: box.maxY + 4, width: textWidth, height: Self.titleHeight)
        } else {
            title.frame = CGRect(x: Self.inset, y: box.maxY + 4, width: box.width, height: Self.titleHeight)
        }
        closeIcon.frame = CGRect(x: thumbView.frame.minX - 5, y: thumbView.frame.minY - 5, width: Self.closeSize, height: Self.closeSize)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = selected ? NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor
                : hovering ? NSColor.labelColor.withAlphaComponent(0.1).cgColor : NSColor.clear.cgColor
            thumb.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        }
        closeIcon.isHidden = !(hovering && info.ax != nil)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The card takes every click inside it; the close icon is just a picture.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        let p = convert(event.locationInWindow, from: nil)
        guard pressed, bounds.contains(p) else { return }
        if !closeIcon.isHidden, closeIcon.frame.insetBy(dx: -4, dy: -4).contains(p) {
            onClose?(info)
        } else {
            onPick?(info)
        }
    }
}
