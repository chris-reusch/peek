import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller = PeekController()
    private lazy var switcher = SwitcherController(thumbs: controller.thumbs)
    private var statusItem: NSStatusItem?
    private var trustTimer: Timer?
    #if DEBUG
    private var devHook: DevHook?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "Peek")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        switcher.willShow = { [weak self] in self?.controller.hide("switcher") }
        // Every Accessibility call gives up after half a second (the default
        // is about six), so a busy app or Dock can't stall Peek, nor the key
        // taps that run on its main thread.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
        // The test pipe exists only in debug builds: a release must not let
        // another program drive it with Peek's permissions.
        #if DEBUG
        let dev = ProcessInfo.processInfo.environment["PEEK_DEV_FIFO"]
        if let dev { devHook = DevHook(path: dev, controller: controller, switcher: switcher) }
        // PEEK_DEV_OFFLINE: the test pipe only. No Dock watching, no ⌘Tab,
        // and clicks don't close the panel, so a test copy run beside the
        // real Peek leaves the person at the Mac alone.
        if ProcessInfo.processInfo.environment["PEEK_DEV_OFFLINE"] != nil {
            controller.devOffline = true
            return
        }
        #else
        let dev: String? = nil
        #endif

        // Without Accessibility there's no Dock to watch; ask once, then
        // check every couple of seconds until it's granted.
        if AXIsProcessTrusted() {
            controller.start()
            switcher.start()
        } else {
            if dev == nil { askForAccessibility() }
            trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                guard AXIsProcessTrusted() else { return }
                timer.invalidate()
                MainActor.assumeIsolated {
                    self?.controller.start()
                    self?.switcher.start()
                }
            }
        }
        // Optional: without it the cards show the app icon instead of a
        // snapshot. macOS asks only once per app.
        if dev == nil && !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        if dev == nil { openAtLoginOnce() }
    }

    static let loginSetKey = "openAtLoginSet"

    /// Peek opens at login unless you've turned that off: the first launch
    /// from /Applications turns it on, once; after that the menu decides.
    private func openAtLoginOnce() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.loginSetKey),
              Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        defaults.set(true, forKey: Self.loginSetKey)
        if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
    }

    private func askForAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        menu.addItem(withTitle: "Peek \(version)", action: nil, keyEquivalent: "")
        menu.addItem(.separator())

        let ax = AXIsProcessTrusted()
        let axItem = menu.addItem(withTitle: ax ? "Accessibility: allowed" : "Allow Accessibility…",
                                  action: ax ? nil : #selector(openAccessibility), keyEquivalent: "")
        axItem.target = self
        let rec = CGPreflightScreenCaptureAccess()
        let recItem = menu.addItem(withTitle: rec ? "Screen Recording: allowed" : "Allow Screen Recording (for snapshots)…",
                                   action: rec ? nil : #selector(openScreenRecording), keyEquivalent: "")
        recItem.target = self
        menu.addItem(.separator())

        let switcherItem = menu.addItem(withTitle: "⌘Tab Shows Every Window", action: #selector(toggleSwitcher), keyEquivalent: "")
        switcherItem.target = self
        switcherItem.state = SwitcherController.enabled ? .on : .off
        menu.addItem(.separator())

        let login = menu.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Peek", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    /// The page where apps get Accessibility: "Accessibility" until macOS
    /// split it, now "System & App Protection Override" (the old link opens
    /// the new "Accessibility" page, which lists only screen readers and
    /// such).
    @objc private func openAccessibility() {
        askForAccessibility()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility")!)
    }

    @objc private func openScreenRecording() {
        CGRequestScreenCaptureAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture")!)
    }

    /// Off gives ⌘Tab back to the system's app switcher.
    @objc private func toggleSwitcher() {
        SwitcherController.enabled.toggle()
        if SwitcherController.enabled {
            if AXIsProcessTrusted() { switcher.start() }
        } else {
            switcher.stop()
        }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        UserDefaults.standard.set(true, forKey: Self.loginSetKey)
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Couldn't change Open at Login"
            alert.runModal()
        }
    }
}
