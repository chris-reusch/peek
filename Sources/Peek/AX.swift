import AppKit

/// Small typed wrappers over the Accessibility C API.
enum AX {
    static func value(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v
    }

    static func string(_ el: AXUIElement, _ name: String) -> String? {
        value(el, name) as? String
    }

    static func bool(_ el: AXUIElement, _ name: String) -> Bool? {
        (value(el, name) as? NSNumber)?.boolValue
    }

    static func url(_ el: AXUIElement, _ name: String) -> URL? {
        guard let v = value(el, name) else { return nil }
        if let u = v as? URL { return u }
        if let s = v as? String { return URL(string: s) }
        return nil
    }

    static func element(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = value(el, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func elements(_ el: AXUIElement, _ name: String) -> [AXUIElement] {
        (value(el, name) as? [AXUIElement]) ?? []
    }

    /// The same, or nil if the app is too busy to answer.
    static func elementsIfAnswered(_ el: AXUIElement, _ name: String) -> [AXUIElement]? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) != .cannotComplete else { return nil }
        return (v as? [AXUIElement]) ?? []
    }

    /// AXPosition + AXSize, in AX coordinates (origin at the top left of the
    /// primary screen, y down).
    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = value(el, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = value(el, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}

/// Converts a rect between AX/CoreGraphics global coordinates (y down from
/// the top of the primary screen) and Cocoa ones (y up from its bottom).
/// The conversion is its own inverse.
func flipY(_ r: CGRect) -> CGRect {
    let h = NSScreen.screens.first?.frame.height ?? 0
    return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
}

/// Private but long-stable system calls, the same ones AltTab and DockDoor
/// use. Looked up at runtime so a missing symbol degrades instead of
/// failing to launch.
enum Private {
    typealias AXGetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    typealias MainConnection = @convention(c) () -> Int32
    typealias CopySpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    typealias GetPSN = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    typealias PostEvent = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError

    private static let hiServices = dlopen("/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices", RTLD_LAZY)
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static func load<T>(_ name: String, _ handle: UnsafeMutableRawPointer?) -> T? {
        guard let p = dlsym(handle, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    static let axGetWindow: AXGetWindow? = load("_AXUIElementGetWindow", hiServices)
    static let mainConnection: MainConnection? = load("SLSMainConnectionID", skyLight)
    static let copySpaces: CopySpaces? = load("SLSCopySpacesForWindows", skyLight)
    static let copyDisplaySpaces: CopyDisplaySpaces? = load("SLSCopyManagedDisplaySpaces", skyLight)
    static let getPSN: GetPSN? = load("GetProcessForPID", hiServices)
    static let setFront: SetFront? = load("_SLPSSetFrontProcessWithOptions", skyLight)
    static let postEvent: PostEvent? = load("SLPSPostEventRecordTo", skyLight)

    static func windowID(_ el: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let f = axGetWindow, f(el, &id) == .success, id != 0 else { return nil }
        return id
    }

    /// The Space each display shows right now; empty if that can't be told.
    static func currentSpaces() -> Set<Int> {
        guard let cid = mainConnection?(), let copy = copyDisplaySpaces,
              let displays = copy(cid)?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(displays.compactMap { display in
            let current = display["Current Space"] as? [String: Any]
            return current?["id64"] as? Int ?? current?["ManagedSpaceID"] as? Int
        })
    }

    /// Whether the window is on a Space that no display shows right now: a
    /// window on another Space. Windows an app has ordered out (closed but
    /// kept around) are on no Space. Some stay on the Space you're in while
    /// hidden: Photos keeps every "Add to album" sheet it has shown, each a
    /// 480×480 "Untitled" window. Those aren't windows you can switch to.
    /// `current` comes from `currentSpaces()`.
    static func isOnAnotherSpace(_ id: CGWindowID, current: Set<Int>) -> Bool {
        guard let cid = mainConnection?(), let copy = copySpaces,
              let spaces = copy(cid, 0x7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber]
        else { return true }
        return !spaces.isEmpty && !spaces.contains { current.contains($0.intValue) }
    }

    /// Brings one window of a process to the front, switching Space if it
    /// lives on another one. Returns false when the calls aren't available.
    static func bringToFront(pid: pid_t, window: CGWindowID) -> Bool {
        guard let getPSN, let setFront, let postEvent else { return false }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return false }
        guard setFront(&psn, window, 0x200) == .success else { return false } // kCPSUserGenerated
        // Two synthetic events that make the window key; layout from AltTab.
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        withUnsafeBytes(of: window.littleEndian) { bytes.replaceSubrange(0x3c..<0x40, with: $0) }
        for i in 0x20..<0x30 { bytes[i] = 0xff }
        bytes[0x08] = 0x01
        _ = postEvent(&psn, &bytes)
        bytes[0x08] = 0x02
        _ = postEvent(&psn, &bytes)
        return true
    }

    /// Brings a process to the front without picking a window (it may have
    /// none). Returns false when the calls aren't available.
    static func bringToFront(pid: pid_t) -> Bool {
        guard let getPSN, let setFront else { return false }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return false }
        return setFront(&psn, 0, 0x200) == .success // kCPSUserGenerated
    }
}
