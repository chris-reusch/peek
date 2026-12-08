import AppKit

#if DEBUG

/// Debug builds only: with PEEK_DEV_FIFO=<path> set, Peek reads commands
/// from that named pipe, so the panel can be shown and screenshotted
/// without a mouse on the Dock.
///
///   show <bundle id> [behind]   preview that app's windows
///   demo [count] [behind]       preview made-up windows (needs no permissions)
///   hide
///   dump <bundle id>               print the app's window list to stderr
///   switcher [behind]           the ⌘Tab switcher, without the keys
///   status                      permissions and the last snapshot error,
///                               written to <pipe path>.status
@MainActor
final class DevHook {
    private let controller: PeekController
    private let switcher: SwitcherController
    private let path: String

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

    private func run(_ words: [String]) {
        guard let command = words.first else { return }
        let behind = words.contains("behind")
        let screen = NSScreen.screens[0].frame
        // Where a bottom Dock's middle icon would be.
        let anchor = CGRect(x: screen.midX - 30, y: screen.minY + 4, width: 60, height: 60)
        switch command {
        case "show":
            guard words.count > 1, let app = NSRunningApplication.runningApplications(withBundleIdentifier: words[1]).first else { return }
            controller.show(app, anchor: anchor, behind: behind)
        case "demo":
            let count = words.dropFirst().compactMap { Int($0) }.first ?? 3
            demo(count: count, anchor: anchor, behind: behind)
        case "hide":
            controller.hide()
            switcher.close()
        case "switcher":
            switcher.preview(behind: behind)
        case "status":
            let report = """
                accessibility \(AXIsProcessTrusted())
                screen recording \(CGPreflightScreenCaptureAccess())
                switcher keys \(switcher.keys.running)
                last snapshot error \(controller.thumbs.lastError ?? "none")

                """
            try? report.write(toFile: path + ".status", atomically: true, encoding: .utf8)
        case "dump":
            guard words.count > 1, let app = NSRunningApplication.runningApplications(withBundleIdentifier: words[1]).first else { return }
            DispatchQueue.global().async {
                let lines = Windows.list(pid: app.processIdentifier).map {
                    "\($0.id)\t\($0.minimized ? "min" : $0.ax == nil ? "other-space" : "here")\t\(Int($0.frame.width))x\(Int($0.frame.height))\t\($0.title)"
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
                FileHandle.standardError.write(report.data(using: .utf8)!)
                // Also to a file: a copy opened from Finder has no stderr.
                if let h = FileHandle(forWritingAtPath: self.path + ".dump") ?? {
                    FileManager.default.createFile(atPath: self.path + ".dump", contents: nil)
                    return FileHandle(forWritingAtPath: self.path + ".dump")
                }() {
                    h.seekToEndOfFile()
                    h.write(report.data(using: .utf8)!)
                    try? h.close()
                }
            }
        default:
            break
        }
    }

    private func demo(count: Int, anchor: CGRect, behind: Bool) {
        let app = NSRunningApplication.current
        let titles = ["Inbox — 3 unread", "README.md", "Peek — Build Succeeded", "Untitled", "A very long window title that won't fit on the card", "Downloads"]
        let windows = (0..<count).map { i in
            WindowInfo(id: CGWindowID(900_000 + i), pid: app.processIdentifier, owner: app.processIdentifier, title: titles[i % titles.count],
                       frame: CGRect(x: 0, y: 0, width: i % 3 == 1 ? 900 : 1400, height: i % 3 == 1 ? 1100 : 900),
                       minimized: i == 3, ax: nil)
        }
        controller.present(app, windows: windows, anchor: anchor, behind: behind, gen: -1)
        for (i, w) in windows.enumerated() where i % 2 == 0 && !w.minimized {
            controller.panel.setImage(Self.swatch(hue: CGFloat(i) / CGFloat(max(count, 1)), size: w.frame.size), for: w.id)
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
