import AppKit
import ScreenCaptureKit

/// Window snapshots via ScreenCaptureKit, one still per window per preview
/// (no streams), at the size they're shown. The last few are kept so a
/// window that gets minimized still has a picture.
@MainActor
final class Thumbnails {
    private var content: SCShareableContent?
    private var contentAt = Date.distantPast
    private var contentTask: Task<SCShareableContent?, Never>?
    private var cache: [CGWindowID: CGImage] = [:]
    private var recent: [CGWindowID] = []
    /// Enough for every window the ⌘Tab switcher shows at once.
    private let limit = 64

    var allowed: Bool { CGPreflightScreenCaptureAccess() }
    /// Why the last snapshot failed (dev hook `status`).
    private(set) var lastError: String?

    func cached(_ id: CGWindowID) -> CGImage? { cache[id] }

    /// A snapshot about `pixels` across, or nil if the window can't be
    /// captured (minimized, gone, an app's card with no window, or no
    /// Screen Recording permission).
    func capture(_ w: WindowInfo, pixels: CGFloat) async -> CGImage? {
        guard !w.minimized, !w.windowless, allowed, let window = await shareable(w.id) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let size = window.frame.size
        let fit = min(1, pixels / max(size.width * scale, size.height * scale, 1))
        let config = SCStreamConfiguration()
        config.width = max(1, Int(size.width * scale * fit))
        config.height = max(1, Int(size.height * scale * fit))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.capturesAudio = false
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            lastError = error.localizedDescription
            return nil
        }
        store(image, for: w.id)
        return image
    }

    func forget(_ id: CGWindowID) {
        cache[id] = nil
        recent.removeAll { $0 == id }
    }

    private func store(_ image: CGImage, for id: CGWindowID) {
        cache[id] = image
        recent.removeAll { $0 == id }
        recent.append(id)
        while recent.count > limit { cache[recent.removeFirst()] = nil }
    }

    /// The window in the system's list. One that isn't in the list at hand
    /// may have opened since: then it's looked for in a new one.
    private func shareable(_ id: CGWindowID) async -> SCWindow? {
        let now = Date()
        for since in [now - 2, now] {
            if let w = await shareable(since: since)?.windows.first(where: { $0.windowID == id }) { return w }
        }
        return nil
    }

    /// The system's list of windows, no older than `since`: costly to fetch
    /// (tens of ms), so all captures share it.
    private func shareable(since: Date) async -> SCShareableContent? {
        if let content, contentAt >= since { return content }
        if let contentTask { return await contentTask.value }
        let task = Task { try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }
        contentTask = task
        let fresh = await task.value
        contentTask = nil
        content = fresh
        contentAt = Date()
        return fresh
    }
}
