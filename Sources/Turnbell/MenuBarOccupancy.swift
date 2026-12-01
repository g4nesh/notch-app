import AppKit
import ApplicationServices

/// A snapshot of one display in Quartz global points (origin at the top left).
/// Take the snapshot on the main thread; read WindowServer and the other app on a worker.
struct MenuBarOccupancy: Equatable, Sendable {
    struct Measurement: Equatable, Sendable {
        let space: CompactWingSpace
        let barHeight: CGFloat
        var canUseCameraUnderside = false
    }

    struct Window {
        let level: Int
        let frame: CGRect
        var isWindowServer = false
        var ownerPID: Int?
    }

    let displayBounds: CGRect
    let cameraBounds: CGRect
    let minimumHeight: CGFloat
    let menuOwnerPID: pid_t?
    let menuBarUnavailable: Bool

    @MainActor
    init?(display: NSScreen, camera: CGRect) {
        guard let number = display.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let bounds = CGDisplayBounds(number.uint32Value)
        let screen = display.frame
        guard !bounds.isEmpty, !camera.isEmpty, screen.contains(camera),
              abs(bounds.width - screen.width) <= 1, abs(bounds.height - screen.height) <= 1 else { return nil }
        self.init(displayBounds: bounds,
                  cameraBounds: CGRect(x: bounds.minX + camera.minX - screen.minX,
                                       y: bounds.minY + screen.maxY - camera.maxY,
                                       width: camera.width, height: camera.height),
                  minimumHeight: max(camera.height, screen.maxY - display.visibleFrame.maxY),
                  menuOwnerPID: NSWorkspace.shared.menuBarOwningApplication?.processIdentifier,
                  menuBarUnavailable: NSApp?.currentSystemPresentationOptions.contains(.hideMenuBar) == true)
    }

    init(displayBounds: CGRect, cameraBounds: CGRect, minimumHeight: CGFloat, menuOwnerPID: pid_t?, menuBarUnavailable: Bool = false) {
        self.displayBounds = displayBounds
        self.cameraBounds = cameraBounds
        self.minimumHeight = minimumHeight
        self.menuOwnerPID = menuOwnerPID
        self.menuBarUnavailable = menuBarUnavailable
    }

    func read() -> Measurement? {
        guard let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return nil }
        let windows = entries.compactMap { entry -> Window? in
            guard let level = entry[kCGWindowLayer as String] as? Int,
                  level >= Self.menuLevel,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  entry[kCGWindowAlpha as String] as? Double != 0 else { return nil }
            let systemBackdrop = level == Self.menuLevel && entry[kCGWindowOwnerName as String] as? String == "Window Server"
            return Window(level: level, frame: frame, isWindowServer: systemBackdrop,
                          ownerPID: entry[kCGWindowOwnerPID as String] as? Int)
        }
        return measure(windows: windows, menuItems: menuBarUnavailable ? nil : menuItemFrames())
    }

    private static let menuLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
    private static let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
    private static let gutter: CGFloat = 6

    func measure(windows: [Window], menuItems: [CGRect]?) -> Measurement {
        // The menu backdrop spans the display. Use it for height only. Status windows bound
        // each item's full native hit target, which is wider than its visible icon.
        func meetsBar(_ frame: CGRect) -> Bool {
            !frame.isEmpty && frame.intersects(displayBounds) && frame.maxY > displayBounds.minY &&
                frame.minY <= displayBounds.minY + max(6, cameraBounds.height / 2) &&
                frame.height <= max(96, minimumHeight * 2)
        }
        var height = minimumHeight
        var status: [CGRect] = []
        var hasNativeBar = false
        var obstacles: [CGRect] = []
        let ownPID = Int(ProcessInfo.processInfo.processIdentifier)
        for window in windows {
            // The notch's own panel sits one level above the status row. Keep its real status item.
            if window.level == Self.statusLevel + 1, window.ownerPID == ownPID { continue }
            let frame = window.frame
            let isBackdrop = window.isWindowServer && window.level == Self.menuLevel && meetsBar(frame) &&
                frame.minX <= displayBounds.minX + 2 &&
                frame.maxX >= displayBounds.maxX - 2
            if isBackdrop {
                hasNativeBar = true
            } else {
                obstacles.append(frame)
            }
            let isItem = window.level == Self.statusLevel && meetsBar(frame) && frame.width < displayBounds.width / 2
            if isItem { status.append(frame) }
            if isBackdrop || isItem { height = max(height, frame.maxY - displayBounds.minY) }
        }

        // Hard-hidden menus are unavailable even when the pointer reaches the top. Require
        // both AppKit's explicit state and the disappearance of the native menu backdrop.
        // Autohiding, a missing AX grant, and an unreadable title list never imply free space.
        let hidden = menuBarUnavailable && !hasNativeBar
        let titles = menuItems?.filter(meetsBar) ?? []
        // Native titles normally stay outside the cutout. Check its full horizontal span
        // against the actual hit targets before moving the centered tab up into this strip.
        let stripBottom = max(cameraBounds.maxY + 1, displayBounds.minY + height)
        let undersideClear = (hasNativeBar || hidden) && !(obstacles + (menuItems ?? [])).contains { frame in
            !frame.isEmpty && frame.maxX > cameraBounds.minX && frame.minX < cameraBounds.maxX &&
                frame.maxY > cameraBounds.maxY && frame.minY < stripBottom
        }
        guard hidden || !titles.isEmpty else {
            return Measurement(space: CompactWingSpace(leading: 0, trailing: 0), barHeight: height,
                               canUseCameraUnderside: undersideClear)
        }
        var leading = cameraBounds.minX - displayBounds.minX
        var trailing = hidden || !status.isEmpty ? displayBounds.maxX - cameraBounds.maxX : 0
        // Even in a presentation, other apps can put controls or windows beside the camera.
        let band = CGRect(x: displayBounds.minX, y: displayBounds.minY, width: displayBounds.width, height: height)
        let occupied = hidden ? obstacles.filter { $0.intersects(band) } : titles + status
        for frame in occupied {
            if frame.minX < cameraBounds.minX {
                leading = min(leading, max(0, cameraBounds.minX - frame.maxX - Self.gutter))
            }
            if frame.maxX > cameraBounds.maxX {
                trailing = min(trailing, max(0, frame.minX - cameraBounds.maxX - Self.gutter))
            }
        }
        return Measurement(space: CompactWingSpace(leading: leading, trailing: trailing), barHeight: height,
                           canUseCameraUnderside: undersideClear)
    }

    private func menuItemFrames() -> [CGRect]? {
        // Read only position and size, only for existing Accessibility grants. One slow or
        // unresponsive app falls back to the lower row. Child AX elements have independent timeouts.
        guard let menuOwnerPID, AXIsProcessTrusted() else { return nil }
        let deadline = DispatchTime.now() + .milliseconds(150)
        let timeout: Float = 0.04
        func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard DispatchTime.now() < deadline,
                  AXUIElementSetMessagingTimeout(element, timeout) == .success,
                  AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
            return result
        }
        let app = AXUIElementCreateApplication(menuOwnerPID)
        guard let bar = value(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let items = value(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement],
              !items.isEmpty, items.count <= 64 else { return nil }
        let keys = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        var frames: [CGRect] = []
        for item in items {
            var result: CFArray?
            var point = CGPoint.zero, size = CGSize.zero
            guard DispatchTime.now() < deadline,
                  AXUIElementSetMessagingTimeout(item, timeout) == .success,
                  AXUIElementCopyMultipleAttributeValues(item, keys, [], &result) == .success,
                  let values = result as? [AnyObject], values.count == 2,
                  CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID(),
                  AXValueGetValue(values[0] as! AXValue, .cgPoint, &point),
                  AXValueGetValue(values[1] as! AXValue, .cgSize, &size) else { return nil }
            frames.append(CGRect(origin: point, size: size))
        }
        return frames
    }
}
