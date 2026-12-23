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
    /// The Dock it's attached to.
    private var attached: pid_t?
    private var attachTries = 0
    private var retry: DispatchWorkItem?
    private var running: NSKeyValueObservation?

    func start() {
        // The Dock is started again now and then (after "killall Dock", or a
        // crash). It isn't an app with a Dock icon itself, so no "did launch"
        // notification comes for it; the list of running apps has it.
        running = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.followDock() }
        }
        followDock()
    }

    private var dock: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
            .first { !$0.isTerminated }?.processIdentifier
    }

    /// Attaches to the Dock that's running, unless it is already. (Now and
    /// then, as apps start and quit, the list of running apps is without the
    /// Dock for a moment, though it goes on running: then nothing changes.)
    private func followDock() {
        guard let dock, dock != attached else { return }
        detach()
        attachTries = 0
        attach()
    }

    /// Tries for a few seconds: a Dock that has just started doesn't have its
    /// list yet.
    private func attach() {
        retry?.cancel()
        if tryAttach() { return }
        attachTries += 1
        guard attachTries < 20 else { log.error("couldn't attach to the Dock"); return }
        let work = DispatchWorkItem { [weak self] in self?.attach() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func tryAttach() -> Bool {
        guard let pid = dock else { return false }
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
        attached = pid
        log.info("attached to the Dock (pid \(pid))")
        return true
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        list = nil
        attached = nil
        current = nil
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
