import AppKit
import ApplicationServices

/// A snapshot of one display in Quartz global points (origin at the top left).
/// Take the snapshot on the main thread; read WindowServer and the other app on a worker.
struct MenuBarOccupancy: Equatable, Sendable {
    struct Measurement: Equatable, Sendable {
        let space: CompactWingSpace
        let barHeight: CGFloat
        let compactSpace: CompactWingSpace
        let shoulderRoom: CGFloat

        init(space: CompactWingSpace, barHeight: CGFloat, compactSpace: CompactWingSpace? = nil,
             shoulderRoom: CGFloat? = nil) {
            self.space = space
            self.barHeight = barHeight
            self.compactSpace = compactSpace ?? space
            self.shoulderRoom = shoulderRoom ?? min(self.compactSpace.leading, self.compactSpace.trailing)
        }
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
    private static let cursorLevel = Int(CGWindowLevelForKey(.cursorWindow))
    private static let gutter: CGFloat = 6
    // Enough for two agent marks, a player logo and their padding on the wider wing.
    static let compactAllowance: CGFloat = 96

    func measure(windows: [Window], menuItems: [CGRect]?) -> Measurement {
        // The menu backdrop spans the display. Use it for height only. Status windows bound
        // each item's full native hit target, which is wider than its visible icon.
        func meetsBar(_ frame: CGRect) -> Bool {
            !frame.isEmpty && frame.intersects(displayBounds) && frame.maxY > displayBounds.minY &&
                frame.minY <= displayBounds.minY + max(6, cameraBounds.height / 2) &&
                frame.height <= max(96, minimumHeight * 2)
        }
        var height = minimumHeight
        var hasStatusItems = false
        var hasNativeBar = false
        var obstacles: [CGRect] = []
        var menuWindows: [CGRect] = []
        let ownPID = Int(ProcessInfo.processInfo.processIdentifier)
        let compactBand = CGRect(x: displayBounds.minX, y: displayBounds.minY,
                                 width: displayBounds.width, height: cameraBounds.maxY - displayBounds.minY)
        for window in windows {
            // The system cursor can appear in the window list. Neither it nor our panel
            // should displace a wing as the pointer approaches a control.
            guard window.level < Self.cursorLevel else { continue }
            if window.level == Self.statusLevel + 1, window.ownerPID == ownPID { continue }

            let frame = window.frame
            guard !frame.isEmpty, frame.intersects(displayBounds) else { continue }
            let inBar = meetsBar(frame)
            let spansBar = inBar && frame.minX <= displayBounds.minX + 2 && frame.maxX >= displayBounds.maxX - 2
            let isBackdrop = window.isWindowServer && window.level == Self.menuLevel && spansBar
            let isItem = window.level == Self.statusLevel && inBar && frame.width < displayBounds.width / 2
            if isBackdrop {
                hasNativeBar = true
            } else {
                if menuBarUnavailable { obstacles.append(frame) }
                // Chrome and other apps can paint a display-wide strip at the status-panel
                // level. It describes the row's backing, not the location of an individual icon.
                let isRowBacking = spansBar && window.level <= Self.statusLevel + 1
                if !isRowBacking { menuWindows.append(frame) }
            }
            if isItem { hasStatusItems = true }
            if isBackdrop || isItem { height = max(height, frame.maxY - displayBounds.minY) }
        }

        let hidden = menuBarUnavailable && !hasNativeBar
        let titles = menuItems?.filter(meetsBar) ?? []
        let left = cameraBounds.minX - displayBounds.minX
        let right = displayBounds.maxX - cameraBounds.maxX
        func clearance(_ occupied: [CGRect], leading: CGFloat, trailing: CGFloat) -> CompactWingSpace {
            var leading = leading
            var trailing = trailing
            for frame in occupied {
                if frame.minX < cameraBounds.minX {
                    leading = min(leading, max(0, cameraBounds.minX - frame.maxX - Self.gutter))
                }
                if frame.maxX > cameraBounds.maxX {
                    trailing = min(trailing, max(0, frame.minX - cameraBounds.maxX - Self.gutter))
                }
            }
            return CompactWingSpace(leading: leading, trailing: trailing)
        }

        // Compact indicators use a bounded allowance beside the cutout when app title
        // geometry is unavailable. Actual status targets still limit each side separately.
        let limit = hidden || !titles.isEmpty ? CGFloat.infinity : Self.compactAllowance
        func intersecting(_ band: CGRect) -> [CGRect] {
            menuWindows.filter {
                let overlap = $0.intersection(band)
                return overlap.width > 0 && overlap.height > 0
            }
        }
        let compact = clearance(titles + intersecting(compactBand), leading: min(left, limit), trailing: min(right, limit))

        // Expanded controls need positive title clearance. Hard-hidden presentation mode
        // is distinct from autohide, where moving the pointer can immediately reveal menus.
        var expanded = CompactWingSpace(leading: 0, trailing: 0)
        let band = CGRect(x: displayBounds.minX, y: displayBounds.minY, width: displayBounds.width, height: height)
        let row = clearance(titles + intersecting(band), leading: left, trailing: right)
        if hidden {
            expanded = clearance(obstacles.filter { $0.intersects(band) }, leading: left, trailing: right)
        } else if !titles.isEmpty {
            expanded = CompactWingSpace(leading: row.leading, trailing: hasStatusItems ? row.trailing : 0)
        }
        // The silhouette can grow evenly on both sides up to the first occupied side.
        // A control below the camera's lower edge still constrains this full-height strip.
        let shoulders = hidden ? expanded : row
        return Measurement(space: expanded, barHeight: height, compactSpace: compact,
                           shoulderRoom: min(limit, shoulders.leading, shoulders.trailing))
    }

    private func menuItemFrames() -> [CGRect]? {
        // Read only position and size for existing Accessibility grants. Don't block the
        // panel on one slow app. Child AX elements have independent timeouts.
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
