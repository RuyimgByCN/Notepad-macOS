import AppKit

/// Lightweight Ctrl+Tab document switcher, shown as a floating HUD panel.
/// The panel appears when Ctrl+Tab is pressed, cycles items on repeated Tab,
/// and activates the selected document when Ctrl is released.
@MainActor
final class TabSwitcherController: NSObject {
    struct Item {
        let title: String
        var status: DocumentStatus
        let representedObject: AnyObject?
    }

    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
        styleMask: [.titled, .nonactivatingPanel, .utilityWindow],
        backing: .buffered,
        defer: false
    )
    private let tableView = NSTableView()
    private let nameCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))

    private var items: [Item] = []
    private var selectedIndex = 0
    private weak var ownerWindow: NSWindow?

    var window: NSWindow? { panel }

    var onConfirm: ((Item) -> Void)?

    override init() {
        super.init()
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.title = "Documents"
        panel.minSize = NSSize(width: 200, height: 100)
        configureContent()
        NotificationCenter.default.addObserver(self, selector: #selector(applicationDidResignActive(_:)),
                                               name: NSApplication.didResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidResignKey(_:)),
                                               name: NSWindow.didResignKeyNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func applicationDidResignActive(_ notification: Notification) {
        cancel()
    }

    @objc private func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === ownerWindow else { return }
        cancel()
    }

    func show(items: [Item], selectedIndex: Int, ownerWindow: NSWindow?) {
        self.ownerWindow = ownerWindow
        self.items = items
        self.selectedIndex = max(0, min(selectedIndex, items.count - 1))
        tableView.reloadData()
        if self.selectedIndex < items.count {
            tableView.selectRowIndexes(IndexSet(integer: self.selectedIndex), byExtendingSelection: false)
            tableView.scrollRowToVisible(self.selectedIndex)
        }
        if !panel.isVisible {
            panel.center()
            panel.orderFront(nil)
        }
    }

    func selectNext() {
        guard !items.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % items.count
        tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
        tableView.scrollRowToVisible(selectedIndex)
    }

    func selectPrevious() {
        guard !items.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + items.count) % items.count
        tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
        tableView.scrollRowToVisible(selectedIndex)
    }

    func refreshVisibleStatuses(_ status: (Item) -> DocumentStatus) {
        guard isVisible else { return }
        var changedRows = IndexSet()
        for index in items.indices {
            let next = status(items[index])
            if next != items[index].status {
                items[index].status = next
                changedRows.insert(index)
            }
        }
        if !changedRows.isEmpty {
            tableView.reloadData(forRowIndexes: changedRows, columnIndexes: IndexSet(integer: 0))
        }
    }

    func confirmAndHide() {
        guard isVisible else { return }
        let idx = tableView.selectedRow
        let item = items.indices.contains(idx) ? items[idx] : nil
        cancel()
        if let item { onConfirm?(item) }
    }

    func cancel() {
        panel.orderOut(nil)
        items = []
        ownerWindow = nil
    }

    var isVisible: Bool { panel.isVisible }

    // MARK: - Private

    private func configureContent() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = root

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        root.addSubview(scroll)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.allowsMultipleSelection = false
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.headerView = nil
        tableView.dataSource = self
        tableView.delegate = self

        nameCol.isEditable = false
        nameCol.minWidth = 100
        tableView.addTableColumn(nameCol)

        scroll.documentView = tableView

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
        ])
    }
}

extension TabSwitcherController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let item = items[row]
        let cell = tableView.makeView(withIdentifier: nameCol.identifier, owner: self) as? DocumentStatusCell
            ?? DocumentStatusCell(identifier: nameCol.identifier)
        cell.configure(title: item.title, status: item.status)
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { true }
}
