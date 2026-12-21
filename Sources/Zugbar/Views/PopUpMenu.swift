import AppKit

/// Shows a native menu at the mouse pointer. SwiftUI's `Menu` closes on the first click inside an NSPopover.
@MainActor
enum PopUpMenu {
    struct Item {
        var title: String
        var icon: String?
        var isHeader = false
        var isOn = false
        var isEnabled = true
        var action: () -> Void = {}
        static var separator: Item { Item(title: "") }
        static func header(_ title: String) -> Item { Item(title: title, isHeader: true) }
    }

    static func show(_ items: [Item]) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            if item.title.isEmpty {
                // Never two in a row, or one at either end.
                if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
            } else if item.isHeader {
                if #available(macOS 14, *) { menu.addItem(.sectionHeader(title: item.title)) }
            } else {
                menu.addItem(ClosureMenuItem(item))
            }
        }
        if menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ item: PopUpMenu.Item) {
        handler = item.action
        super.init(title: item.title, action: #selector(run), keyEquivalent: "")
        target = self
        isEnabled = item.isEnabled
        state = item.isOn ? .on : .off
        if let icon = item.icon { image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}
