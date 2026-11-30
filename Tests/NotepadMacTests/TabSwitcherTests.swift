import AppKit
import Testing
@testable import NotepadMac

@MainActor
@Test func tabSwitcherCancelsOnApplicationDeactivationWithoutConfirmingStaleSelection() {
    _ = NSApplication.shared
    let switcher = TabSwitcherController()
    var confirmations = 0
    switcher.onConfirm = { _ in confirmations += 1 }
    let items = [TabSwitcherController.Item(title: "Document", status: .saved, representedObject: nil)]
    switcher.show(items: items, selectedIndex: 0, ownerWindow: nil)
    #expect(switcher.isVisible)
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
    #expect(!switcher.isVisible)
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    #expect(!switcher.isVisible)
    switcher.confirmAndHide()
    #expect(confirmations == 0)

    switcher.show(items: items, selectedIndex: 0, ownerWindow: nil)
    switcher.confirmAndHide()
    #expect(confirmations == 1)
    #expect(!switcher.isVisible)
}

@MainActor
@Test func tabSwitcherCancelsWhenItsOwnerLosesKeyWindow() {
    _ = NSApplication.shared
    let owner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                         styleMask: [.titled], backing: .buffered, defer: false)
    owner.isReleasedWhenClosed = false
    defer { owner.close() }
    let switcher = TabSwitcherController()
    switcher.show(items: [.init(title: "Document", status: .saved, representedObject: nil)], selectedIndex: 0, ownerWindow: owner)
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: switcher.window)
    #expect(switcher.isVisible)
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: owner)
    #expect(!switcher.isVisible)
}

@MainActor
@Test func tabSwitcherRefreshesStatusIconsWithoutChangingItsSelection() throws {
    _ = NSApplication.shared
    let switcher = TabSwitcherController()
    defer { switcher.cancel() }
    switcher.show(items: [
        .init(title: "Read only", status: .editorReadOnly, representedObject: nil),
        .init(title: "Changed", status: .modified, representedObject: nil)
    ], selectedIndex: 1, ownerWindow: nil)
    let table = NSTableView()
    let initial = try #require(switcher.tableView(table, viewFor: nil, row: 0) as? NSTableCellView)
    #expect(initial.imageView?.image?.accessibilityDescription == "Read-only editor")
    switcher.refreshVisibleStatuses { $0.status == .modified ? .monitoring : .fileReadOnly }
    let updated = try #require(switcher.tableView(table, viewFor: nil, row: 1) as? NSTableCellView)
    #expect(updated.imageView?.image?.accessibilityDescription == "Monitoring file")
    var selected: TabSwitcherController.Item?
    switcher.onConfirm = { selected = $0 }
    switcher.confirmAndHide()
    #expect(selected?.title == "Changed")
    #expect(selected?.status == .monitoring)
}
