import AppKit
import os

struct DockItem: Equatable {
    let url: URL?
    let title: String
    /// Cocoa coordinates.
    let frame: CGRect

    /// The running app this Dock icon stands for, if any.
    var app: NSRunningApplication? {
        let apps = NSWorkspace.shared.runningApplications
        if let url {
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            if let app = apps.first(where: { $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == path }) {
                return app
            }
        }
        return apps.first { $0.activationPolicy == .regular && $0.localizedName == title }
    }
}

/// Reports the app icon under the mouse in the Dock. The Dock highlights
/// the icon under the mouse, and Accessibility tells us when that
/// highlight (the list's selected child) moves, so this costs nothing while
/// the mouse is elsewhere: no polling, no event tap.
@MainActor
final class DockWatcher {
    var onHover: ((DockItem?) -> Void)?
    private(set) var current: DockItem?

    private let log = Logger(subsystem: "app.peek.dock", category: "dock")
    private var observer: AXObserver?
    private var list: AXUIElement?
    private var attachTries = 0

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == "com.apple.dock" else { return }
            MainActor.assumeIsolated { self?.reattach() }
        }
        reattach()
    }

    /// Attaches to the running Dock, retrying for a few seconds after a
    /// Dock relaunch while its list isn't there yet.
    private func reattach() {
        detach()
        attachTries = 0
        attach()
    }

    private func attach() {
        if tryAttach() { return }
        attachTries += 1
        guard attachTries < 20 else { log.error("couldn't attach to the Dock"); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.attach() }
    }

    private func tryAttach() -> Bool {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return false }
        let pid = dock.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let list = AX.elements(app, kAXChildrenAttribute).first(where: { AX.string($0, kAXRoleAttribute) == kAXListRole }) else { return false }

        var obs: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let me = Unmanaged<DockWatcher>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { me.selectionChanged() }
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return false }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard AXObserverAddNotification(obs, list, kAXSelectedChildrenChangedNotification as CFString, refcon) == .success else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        self.list = list
        log.info("attached to the Dock (pid \(pid))")
        return true
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        list = nil
    }

    /// The app icon the Dock highlights right now, asked afresh.
    func hovered() -> DockItem? {
        list.flatMap(selectedApp)
    }

    /// Takes the Dock's highlight as it is now, without reporting it.
    func resync() {
        current = hovered()
    }

    private func selectionChanged() {
        let item = list.flatMap(selectedApp)
        guard item != current else { return }
        current = item
        onHover?(item)
    }

    private func selectedApp(in list: AXUIElement) -> DockItem? {
        guard let el = AX.elements(list, kAXSelectedChildrenAttribute).first,
              AX.string(el, kAXSubroleAttribute) == "AXApplicationDockItem",
              let frame = AX.frame(el) else { return nil }
        return DockItem(url: AX.url(el, kAXURLAttribute), title: AX.string(el, kAXTitleAttribute) ?? "", frame: flipY(frame))
    }
}
