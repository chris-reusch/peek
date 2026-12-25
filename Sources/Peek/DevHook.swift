import AppKit

#if DEBUG

/// Debug builds only: with PEEK_DEV_FIFO=<path> set, Peek reads commands
/// from that named pipe, so the panel can be shown and screenshotted
/// without a mouse on the Dock.
///
///   show <app> [behind]         preview that app's windows; <app> is a
///                               bundle id, or a pid when two copies run
///   demo [count] [behind]       preview made-up windows (needs no permissions)
///   hide
///   dump <app>                  print the app's window list to stderr
///   dump all [front pid]        the switcher's cards: app and kind, no titles,
///                               and the one ⌘Tab starts on
///   switcher [behind]           the ⌘Tab switcher, without the keys
///   quicktab                    a quick ⌘Tab: switches without showing it
///   status                      permissions, the last snapshot error and
///                               the panel's state, written to <pipe path>.status
///
/// The Dock hover, played without a mouse on the Dock:
///   hover <app> [behind]        the Dock reports the mouse on that app's icon
///   unhover                     ... and off it
///   slide <seconds>             the Dock hides: from now on it reports a hover
///                               as it begins to slide into view, which takes
///                               that long (0: it's always in view)
///   grow <points>               the hovered icon is that much taller now, as
///                               with the Dock's magnification
///   mouse panel|icon|away|<x> <y>   where Peek thinks the mouse is
///   mouse real                  the real mouse again
///   fakewindows <count> [seconds]   every app has made-up windows, listed
///                               that slowly (a busy app); "off" for real ones
///   pick <n>                    a click on the nth card (from 0) of the
///                               switcher if it's up, else of the preview
///   close <n>                   a click on that card's close button
///   after <seconds> <command>   runs the command later
///   quit
@MainActor
final class DevHook {
    private let controller: PeekController
    private let switcher: SwitcherController
    private let path: String
    /// How long the Dock takes to slide into view.
    private var slide: TimeInterval = 0

    init(path: String, controller: PeekController, switcher: SwitcherController) {
        self.controller = controller
        self.switcher = switcher
        self.path = path
        unlink(path)
        guard mkfifo(path, 0o600) == 0 else {
            FileHandle.standardError.write("peek: can't make \(path)\n".data(using: .utf8)!)
            return
        }
        Thread.detachNewThread { [weak self] in
            while true {
                autoreleasepool {
                    // Blocks until a writer opens the pipe; EOF when it closes.
                    guard let pipe = FileHandle(forReadingAtPath: path) else { return }
                    let text = String(decoding: pipe.readDataToEndOfFile(), as: UTF8.self)
                    try? pipe.close()
                    for line in text.split(separator: "\n") {
                        let words = line.split(separator: " ").map(String.init)
                        DispatchQueue.main.async { self?.run(words) }
                    }
                }
            }
        }
    }

    /// An app by bundle id, or by pid when two copies of it run (a test
    /// copy beside yours).
    private func app(_ words: [String]) -> NSRunningApplication? {
        guard words.count > 1 else { return nil }
        if let pid = pid_t(words[1]) { return NSRunningApplication(processIdentifier: pid) }
        return NSRunningApplication.runningApplications(withBundleIdentifier: words[1]).first
    }

    private func run(_ words: [String]) {
        guard let command = words.first else { return }
        let behind = words.contains("behind")
        let screen = NSScreen.screens[0].frame
        // Where a bottom Dock's middle icon would be.
        let anchor = CGRect(x: screen.midX - 30, y: screen.minY + 4, width: 60, height: 60)
        switch command {
        case "show":
            guard let app = app(words) else { return }
            controller.show(app, anchor: anchor, behind: behind, pinned: true)
        case "demo":
            let count = words.dropFirst().compactMap { Int($0) }.first ?? 3
            demo(count: count, anchor: anchor, behind: behind)
        case "hide":
            controller.hide("hide command")
            switcher.close()
        case "switcher":
            switcher.preview(behind: behind)
        case "quicktab":
            // ⌘Tab pressed and let go at once (the keys themselves are off).
            switcher.keys.onStart?(false)
            switcher.keys.onCommit?()
        case "hover":
            guard let app = app(words) else { return }
            let icon = Self.sliding(to: anchor, in: slide)
            controller.devIcon = icon
            controller.dockHover(DockItem(url: app.bundleURL, title: app.localizedName ?? "", frame: icon()), behind: behind)
        case "unhover":
            controller.dockHover(nil)
        case "slide":
            slide = words.dropFirst().first.flatMap(Double.init) ?? 0
        case "grow":
            guard let points = words.dropFirst().first.flatMap(Double.init), let icon = controller.devIcon else { return }
            controller.devIcon = {
                var r = icon()
                r.size.height += points
                return r
            }
        case "mouse":
            switch words.dropFirst().first {
            case "panel": controller.devMouse = CGPoint(x: controller.panel.frame.midX, y: controller.panel.frame.midY)
            case "icon": controller.devMouse = CGPoint(x: anchor.midX, y: anchor.midY)
            case "away": controller.devMouse = CGPoint(x: screen.minX + 40, y: screen.maxY - 40)
            case "real", nil: controller.devMouse = nil
            default:
                guard words.count > 2, let x = Double(words[1]), let y = Double(words[2]) else { return }
                controller.devMouse = CGPoint(x: x, y: y)
            }
        case "fakewindows":
            guard words.dropFirst().first != "off" else { controller.devWindows = nil; return }
            let count = words.count > 1 ? Int(words[1]) ?? 3 : 3
            let delay = words.count > 2 ? Double(words[2]) ?? 0 : 0
            controller.devWindows = { pid in
                Thread.sleep(forTimeInterval: delay)
                return Self.demoWindows(count: count, pid: pid)
            }
        case "after":
            guard words.count > 2, let seconds = Double(words[1]) else { return }
            let rest = Array(words.dropFirst(2))
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.run(rest) }
        case "pick":
            guard words.count > 1, let i = Int(words[1]) else { return }
            if switcher.panel.isVisible { switcher.devPick(i) } else { controller.devPick(i) }
        case "close":
            guard words.count > 1, let i = Int(words[1]) else { return }
            controller.devClose(i)
        case "quit":
            NSApp.terminate(nil)
        case "status":
            let report = """
                accessibility \(AXIsProcessTrusted())
                screen recording \(CGPreflightScreenCaptureAccess())
                switcher keys \(switcher.keys.running)
                last snapshot error \(controller.thumbs.lastError ?? "none")
                panel visible \(controller.panel.isVisible)
                panel off the icon \(controller.panel.isVisible && !controller.panel.frame.intersects(controller.devIcon?() ?? anchor))
                panel presented \(controller.presented)
                hides \(controller.hides.joined(separator: ", "))

                """
            try? report.write(toFile: path + ".status", atomically: true, encoding: .utf8)
        case "dump" where words.dropFirst().first == "all":
            // The switcher's cards in order: app and kind, no window titles,
            // and the one ⌘Tab starts on. As if the process with this pid (an
            // app, or a helper of one) were in front.
            let inFront = words.count > 2
                ? pid_t(words[2]).flatMap { NSRunningApplication(processIdentifier: $0) }.map(Windows.app(of:))
                : Windows.frontApp()
            let front = inFront?.processIdentifier
            DispatchQueue.global().async {
                let all = Windows.all(front: front)
                let lines = all.enumerated().map { i, w in
                    let kind = w.windowless ? "app" : w.minimized ? "min" : w.ax == nil ? "other-space or busy" : "here"
                    return "\(i)\t\(w.pid)\t\(NSRunningApplication(processIdentifier: w.pid)?.localizedName ?? "?")\t\(kind)"
                }
                let start = SwitcherController.start(in: all, front: front)
                self.append("all \(lines.count) cards, starts on \(start)\n" + lines.joined(separator: "\n") + "\n")
            }
        case "dump":
            guard let app = app(words) else { return }
            DispatchQueue.global().async {
                let lines = Windows.list(pid: app.processIdentifier).map {
                    "\($0.id)\t\($0.minimized ? "min" : $0.ax == nil ? "other-space or busy" : "here")\t\(Int($0.frame.width))x\(Int($0.frame.height))\t\($0.title)"
                }
                // What Accessibility itself returns, to tell "no windows" from
                // "Accessibility not answering".
                let el = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(el, Windows.timeout)
                let ax = AX.elements(el, kAXWindowsAttribute).map {
                    "ax window id \(Private.windowID($0).map(String.init) ?? "none") subrole \(AX.string($0, kAXSubroleAttribute) ?? "none") title \(AX.string($0, kAXTitleAttribute) ?? "none")"
                }
                let report = "\(words[1]) pid \(app.processIdentifier): \(lines.count) windows\n" + lines.joined(separator: "\n")
                    + "\n" + ax.joined(separator: "\n") + "\n"
                self.append(report)
            }
        default:
            break
        }
    }

    /// To stderr and to <pipe path>.dump: a copy opened from Finder has no
    /// stderr.
    private nonisolated func append(_ report: String) {
        FileHandle.standardError.write(report.data(using: .utf8)!)
        if let h = FileHandle(forWritingAtPath: path + ".dump") ?? {
            FileManager.default.createFile(atPath: path + ".dump", contents: nil)
            return FileHandle(forWritingAtPath: path + ".dump")
        }() {
            h.seekToEndOfFile()
            h.write(report.data(using: .utf8)!)
            try? h.close()
        }
    }

    /// Where an icon is that slides into view from below the screen, starting
    /// now, on its way to `rest`.
    private static func sliding(to rest: CGRect, in seconds: TimeInterval) -> () -> CGRect {
        let start = ProcessInfo.processInfo.systemUptime
        let hidden = rest.maxY + 5
        return {
            guard seconds > 0 else { return rest }
            let t = min(1, (ProcessInfo.processInfo.systemUptime - start) / seconds)
            return rest.offsetBy(dx: 0, dy: -hidden * (1 - t * t * (3 - 2 * t)))
        }
    }

    private func demo(count: Int, anchor: CGRect, behind: Bool) {
        let app = NSRunningApplication.current
        let windows = Self.demoWindows(count: count, pid: app.processIdentifier)
        controller.present(app, windows: windows, anchor: anchor, behind: behind, pinned: true, gen: -1)
        for (i, w) in windows.enumerated() where i % 2 == 0 && !w.minimized {
            controller.panel.setImage(Self.swatch(hue: CGFloat(i) / CGFloat(max(count, 1)), size: w.frame.size), for: w.id)
        }
    }

    nonisolated static func demoWindows(count: Int, pid: pid_t) -> [WindowInfo] {
        let titles = ["Inbox — 3 unread", "README.md", "Peek — Build Succeeded", "Untitled", "A very long window title that won't fit on the card", "Downloads"]
        return (0..<count).map { i in
            WindowInfo(id: CGWindowID(900_000 + i), pid: pid, owner: pid, title: titles[i % titles.count],
                       frame: CGRect(x: 0, y: 0, width: i % 3 == 1 ? 900 : 1400, height: i % 3 == 1 ? 1100 : 900),
                       minimized: i == 3, ax: nil)
        }
    }

    private static func swatch(hue: CGFloat, size: CGSize) -> CGImage {
        let w = Int(size.width / 4), h = Int(size.height / 4)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(NSColor(hue: hue, saturation: 0.5, brightness: 0.85, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(NSColor(white: 1, alpha: 0.85).cgColor)
        ctx.fill(CGRect(x: 0, y: h - 22, width: w, height: 22))
        return ctx.makeImage()!
    }
}
#endif
