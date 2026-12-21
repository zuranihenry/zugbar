import AppKit

/// The window is either wide, with the map beside the column, or as narrow as the column alone. Dragging it, it goes
/// from one to the other with nothing in between, and stays narrow while the map is off.
@MainActor
final class WindowShape: NSObject, NSWindowDelegate {
    nonisolated static let widestColumn: CGFloat = 460
    nonisolated static let narrowestWithMap: CGFloat = 700
    nonisolated private static let column: CGFloat = 380
    nonisolated private static let smallest = NSSize(width: 340, height: 420)
    private static let key = "windowSizeWithMap"
    private static let withoutMapKey = "windowIsWithoutMap"

    weak var window: NSWindow? {
        didSet {
            guard let window else { return }
            window.delegate = self
            isFullScreen = window.styleMask.contains(.fullScreen)
            window.collectionBehavior.insert(.fullScreenPrimary)
            setFloating(isFloating)
            // From a time when any width would do.
            var frame = window.frame
            frame.size.width = Self.width(near: frame.width)
            if frame != window.frame { window.setFrame(frame, display: false) }
            if hasMap == true, isWithoutMap { widen() } else { narrow() }
        }
    }

    private var isFloating = false
    /// Not known before the window's content is there.
    private var hasMap: Bool?
    /// Narrow only because the map went, so it's wide again once that's back, also after a restart.
    private var isWithoutMap: Bool {
        get { UserDefaults.standard.bool(forKey: Self.withoutMapKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.withoutMapKey) }
    }
    /// From before it goes there until it's back: its own frame says nothing in between.
    private var isFullScreen = false
    /// Whether there's room for the map once it's back from full screen.
    private var isWideOutside = false

    /// Asked for before there's a window, too.
    func setFloating(_ isFloating: Bool) {
        self.isFloating = isFloating
        window?.level = isFloating ? .floating : .normal
    }

    /// With the map off there's nothing beside the column: the window is only as wide.
    func setMap(_ isOn: Bool) {
        guard isOn != hasMap else { return }
        hasMap = isOn
        if isOn, isWithoutMap { widen() } else { narrow() }
    }

    private func narrow() {
        guard hasMap == false, !isFullScreen, let window, window.frame.width >= Self.narrowestWithMap else { return }
        keepSize()
        isWithoutMap = true
        // The column stays where it is.
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: Self.column, height: window.frame.height)), display: true)
    }

    private func keepSize() {
        guard !isFullScreen, let window, window.frame.width >= Self.narrowestWithMap else { return }
        UserDefaults.standard.set(NSStringFromSize(window.frame.size), forKey: Self.key)
    }

    /// Makes room for the map, as much as there was the last time.
    func widen() {
        guard let window else { return }
        guard !isFullScreen else { return isWideOutside = true }
        isWithoutMap = false
        guard window.frame.width < Self.narrowestWithMap else { return }
        let size = UserDefaults.standard.string(forKey: Self.key).map(NSSizeFromString) ?? NSSize(width: 1080, height: 720)
        // The top left corner stays; at the edge of the screen it moves over.
        var frame = NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: max(size.width, Self.narrowestWithMap), height: size.height)
        if let area = window.screen?.visibleFrame {
            frame.size.width = min(frame.width, area.width)
            frame.size.height = min(frame.height, area.height)
            frame.origin.x = max(min(frame.minX, area.maxX - frame.width), area.minX)
            frame.origin.y = max(window.frame.maxY - frame.height, area.minY)
        }
        window.setFrame(frame, display: true)
    }

    func windowWillStartLiveResize(_ notification: Notification) { keepSize() }

    /// All of the screen, also without the map: else it would only be as wide as the column.
    func window(_ window: NSWindow, willUseFullScreenContentSize size: NSSize) -> NSSize { size }

    func windowWillEnterFullScreen(_ notification: Notification) {
        keepSize()
        isFullScreen = true
        isWideOutside = (window?.frame.width ?? 0) >= Self.narrowestWithMap
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) { isFullScreen = false }

    /// The map may have come or gone meanwhile. Without it the window is already back at the column's width.
    func windowDidExitFullScreen(_ notification: Notification) {
        isFullScreen = false
        if hasMap == false {
            isWithoutMap = isWithoutMap || isWideOutside
            narrow()
        } else if isWideOutside {
            widen()
        }
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame frame: NSRect) -> NSRect {
        hasMap != false ? frame : NSRect(x: window.frame.minX, y: frame.minY, width: min(window.frame.width, Self.widestColumn), height: frame.height)
    }

    /// The window's own smallest size doesn't last: its content sets it back.
    func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
        let width = Self.width(near: size.width)
        return NSSize(width: hasMap != false ? width : min(width, Self.widestColumn), height: max(size.height, Self.smallest.height))
    }

    nonisolated static func width(near width: CGFloat) -> CGFloat {
        guard width > widestColumn, width < narrowestWithMap else { return max(width, smallest.width) }
        return width < (widestColumn + narrowestWithMap) / 2 ? widestColumn : narrowestWithMap
    }
}
