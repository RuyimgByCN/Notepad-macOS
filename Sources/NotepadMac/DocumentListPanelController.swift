import AppKit

enum DocumentListAction {
    case activate
    case close
    case closeOthers
    case save
    case copyFilename
    case copyPath
    case togglePin
    // Multi-select actions (operate on all selected items)
    case closeSelected
    case saveSelected
}

struct DocumentListItem: Equatable {
    let title: String
    let detail: String
    let isActive: Bool
    let isDirty: Bool
    let isPinned: Bool
    let status: DocumentStatus
    let representedObject: AnyObject?
    var identity: ObjectIdentifier? { representedObject.map(ObjectIdentifier.init) }

    init(
        title: String,
        detail: String,
        isActive: Bool,
        isDirty: Bool = false,
        isPinned: Bool = false,
        status: DocumentStatus? = nil,
        representedObject: AnyObject? = nil
    ) {
        self.title = title
        self.detail = detail
        self.isActive = isActive
        self.isDirty = isDirty
        self.isPinned = isPinned
        self.status = status ?? (isDirty ? .modified : .saved)
        self.representedObject = representedObject
    }

    static func detailText(forPath path: String?, unsavedFallback: String) -> String {
        guard let path, !path.isEmpty else {
            return unsavedFallback
        }
        return path
    }

    static func == (lhs: DocumentListItem, rhs: DocumentListItem) -> Bool {
        lhs.title == rhs.title
            && lhs.detail == rhs.detail
            && lhs.isActive == rhs.isActive
            && lhs.isDirty == rhs.isDirty
            && lhs.isPinned == rhs.isPinned
            && lhs.status == rhs.status
            && lhs.identity == rhs.identity
    }
}

@MainActor
final class DocumentListPanelController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    static let titleColumnInitialWidth: CGFloat = 200
    private static let detailColumnInitialWidth: CGFloat = 260
    private static let panelInitialWidth: CGFloat = 500
    private static let titleCellIdentifier = NSUserInterfaceItemIdentifier("documentListTitleCell")
    private static let detailCellIdentifier = NSUserInterfaceItemIdentifier("documentListDetailCell")

    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: DocumentListPanelController.panelInitialWidth, height: 420),
        styleMask: [.titled, .closable, .resizable, .utilityWindow],
        backing: .buffered,
        defer: false
    )
    private let titleField = NSTextField(labelWithString: "")
    private let tableView = NSTableView()
    private let titleColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
    private let detailColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("detail"))
    private let activateButton = NSButton(title: "", target: nil, action: nil)
    private let closeSelectedButton = NSButton(title: "", target: nil, action: nil)
    private let saveSelectedButton = NSButton(title: "", target: nil, action: nil)
    private var items: [DocumentListItem] = []
    private var sortedItems: [DocumentListItem] = []
    private enum SortKey { case title, detail }
    private var sortKey: SortKey?
    private var sortAscending: Bool = true
    private var onSelect: ((DocumentListItem) -> Void)?
    private var onAction: ((DocumentListItem, DocumentListAction) -> Void)?
    private var onMultiAction: (([DocumentListItem], DocumentListAction) -> Void)?

    static func titleText(for item: DocumentListItem) -> String {
        let prefix = item.isDirty ? "● " : (item.isPinned ? "📌 " : "")
        return prefix + item.title
    }

    var window: NSWindow? {
        panel
    }

    override init() {
        super.init()
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        configureContent()
        refreshLocalizedStrings()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(localizationDidChange(_:)),
            name: Localization.localizationDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func show(
        items: [DocumentListItem],
        onSelect: @escaping (DocumentListItem) -> Void,
        onAction: ((DocumentListItem, DocumentListAction) -> Void)? = nil,
        onMultiAction: (([DocumentListItem], DocumentListAction) -> Void)? = nil
    ) {
        self.onSelect = onSelect
        self.onAction = onAction
        self.onMultiAction = onMultiAction
        update(items: items)
        if let index = sortedItems.firstIndex(where: \.isActive) ?? sortedItems.indices.first {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            tableView.scrollRowToVisible(index)
        }
        updateMultiSelectButtons()
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func update(items: [DocumentListItem]) {
        guard items != self.items else { return }
        let previous = sortedItems
        let selection = tableView.selectedRowIndexes
        self.items = items
        rebuildSortedItems()
        reloadRows(previous: previous, selection: selection)
        refreshLocalizedStrings()
    }

    private func rebuildSortedItems() {
        guard let sortKey else {
            sortedItems = items
            return
        }
        sortedItems = items.sorted {
            switch sortKey {
            case .title:
                let cmp = $0.title.localizedStandardCompare($1.title)
                return sortAscending ? cmp == .orderedAscending : cmp == .orderedDescending
            case .detail:
                let cmp = $0.detail.localizedStandardCompare($1.detail)
                return sortAscending ? cmp == .orderedAscending : cmp == .orderedDescending
            }
        }
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        let previous = sortedItems
        let selection = tableView.selectedRowIndexes
        let descriptor = tableView.sortDescriptors.first
        sortAscending = descriptor?.ascending ?? true
        switch descriptor?.key {
        case "detail": sortKey = .detail
        case "title": sortKey = .title
        default: sortKey = nil
        }
        rebuildSortedItems()
        reloadRows(previous: previous, selection: selection)
    }

    private func reloadRows(previous: [DocumentListItem], selection: IndexSet) {
        let sameRowOrder = previous.count == sortedItems.count &&
            zip(previous, sortedItems).allSatisfy { old, new in
                if let identity = old.identity { return identity == new.identity }
                return old.title == new.title && old.detail == new.detail
            }
        if previous.count == sortedItems.count {
            let changedRows = IndexSet(sortedItems.indices.filter { previous[$0] != sortedItems[$0] })
            if !changedRows.isEmpty {
                tableView.reloadData(forRowIndexes: changedRows, columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
            }
        } else {
            tableView.reloadData()
        }

        let oldActive = previous.firstIndex(where: \.isActive)
        let active = sortedItems.firstIndex(where: \.isActive)
        if let active, oldActive.map({ previous[$0].identity }) != Optional.some(sortedItems[active].identity) {
            tableView.selectRowIndexes(IndexSet(integer: active), byExtendingSelection: false)
            tableView.scrollRowToVisible(active)
        } else if !sameRowOrder {
            let selectedIDs = Set(selection.compactMap { previous.indices.contains($0) ? previous[$0].identity : nil })
            var rows = IndexSet(sortedItems.indices.filter { index in
                sortedItems[index].identity.map(selectedIDs.contains) ?? false
            })
            if rows.isEmpty, let active { rows.insert(active) }
            tableView.selectRowIndexes(rows, byExtendingSelection: false)
            if rows != selection, let first = rows.first {
                tableView.scrollRowToVisible(first)
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        sortedItems.count
    }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row >= 0, row < sortedItems.count else { return nil }
        let item = sortedItems[row]
        switch tableColumn?.identifier.rawValue {
        case "detail":
            return item.detail
        default:
            return Self.titleText(for: item)
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < sortedItems.count else { return nil }
        let item = sortedItems[row]

        switch tableColumn?.identifier.rawValue {
        case "detail":
            let cell = tableView.makeView(withIdentifier: Self.detailCellIdentifier, owner: self) as? NSTableCellView
                ?? makeDetailCell()
            cell.textField?.stringValue = item.detail
            return cell
        default:
            let cell = tableView.makeView(withIdentifier: Self.titleCellIdentifier, owner: self) as? DocumentStatusCell
                ?? DocumentStatusCell(identifier: Self.titleCellIdentifier)
            cell.configure(title: Self.titleText(for: item), status: item.status)
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        nil
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        row >= 0 && row < items.count
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateMultiSelectButtons()
    }

    @objc private func localizationDidChange(_ notification: Notification) {
        refreshLocalizedStrings()
    }

    private func configureContent() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = root

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.setAccessibilityLabel(
            Localization.string(.documentListSummaryAccessibilityLabel, default: "Document list summary")
        )

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.doubleAction = #selector(activateSelectedDocument(_:))
        tableView.target = self
        tableView.menu = buildPlaceholderMenu()
        titleColumn.width = Self.titleColumnInitialWidth
        titleColumn.minWidth = 180
        titleColumn.sortDescriptorPrototype = NSSortDescriptor(key: "title", ascending: true)
        detailColumn.width = Self.detailColumnInitialWidth
        detailColumn.sortDescriptorPrototype = NSSortDescriptor(key: "detail", ascending: true)
        tableView.addTableColumn(titleColumn)
        tableView.addTableColumn(detailColumn)
        scrollView.documentView = tableView

        activateButton.translatesAutoresizingMaskIntoConstraints = false
        activateButton.bezelStyle = .rounded
        activateButton.target = self
        activateButton.action = #selector(activateSelectedDocument(_:))

        closeSelectedButton.translatesAutoresizingMaskIntoConstraints = false
        closeSelectedButton.bezelStyle = .rounded
        closeSelectedButton.target = self
        closeSelectedButton.action = #selector(closeSelectedDocuments(_:))

        saveSelectedButton.translatesAutoresizingMaskIntoConstraints = false
        saveSelectedButton.bezelStyle = .rounded
        saveSelectedButton.target = self
        saveSelectedButton.action = #selector(saveSelectedDocuments(_:))

        root.addSubview(titleField)
        root.addSubview(scrollView)
        root.addSubview(saveSelectedButton)
        root.addSubview(closeSelectedButton)
        root.addSubview(activateButton)

        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            titleField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            titleField.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),

            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scrollView.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 10),
            scrollView.bottomAnchor.constraint(equalTo: activateButton.topAnchor, constant: -12),

            saveSelectedButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            saveSelectedButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),

            closeSelectedButton.leadingAnchor.constraint(equalTo: saveSelectedButton.trailingAnchor, constant: 8),
            closeSelectedButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),

            activateButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            activateButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])
    }

    private func makeDetailCell() -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = Self.detailCellIdentifier

        let textField = NSTextField(labelWithString: "")
        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.lineBreakMode = .byTruncatingMiddle

        cell.addSubview(textField)
        cell.textField = textField

        NSLayoutConstraint.activate([
            textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])

        return cell
    }

    private func refreshLocalizedStrings() {
        panel.title = Localization.string(.documentListPanelTitle, default: "Document List")
        titleField.setAccessibilityLabel(
            Localization.string(.documentListSummaryAccessibilityLabel, default: "Document list summary")
        )
        titleField.stringValue = String(
            format: Localization.string(.documentListSummary, default: "%d open document(s)"),
            items.count
        )
        tableView.setAccessibilityLabel(
            Localization.string(.documentListTableAccessibilityLabel, default: "Open documents")
        )
        titleColumn.title = Localization.string(.documentListColumnTitle, default: "Document")
        detailColumn.title = Localization.string(.documentListColumnPath, default: "Path")
        activateButton.title = Localization.string(.documentListActivate, default: "Activate")
        activateButton.setAccessibilityLabel(
            Localization.string(.documentListActivateAccessibilityLabel, default: "Activate selected document")
        )
        updateMultiSelectButtons()
    }

    private func updateMultiSelectButtons() {
        let count = tableView.selectedRowIndexes.count
        let isMulti = count > 1
        closeSelectedButton.isHidden = !isMulti
        saveSelectedButton.isHidden = !isMulti
        if isMulti {
            closeSelectedButton.title = String(
                format: Localization.string(.documentListCloseSelected, default: "Close (%d)"),
                count
            )
            saveSelectedButton.title = String(
                format: Localization.string(.documentListSaveSelected, default: "Save (%d)"),
                count
            )
        }
    }

    private func selectedItems() -> [DocumentListItem] {
        tableView.selectedRowIndexes.compactMap { row in
            guard row < sortedItems.count else { return nil }
            return sortedItems[row]
        }
    }

    @objc private func activateSelectedDocument(_ sender: Any?) {
        let row = tableView.selectedRow
        guard row >= 0, row < sortedItems.count else { return }
        onSelect?(sortedItems[row])
    }

    @objc private func closeSelectedDocuments(_ sender: Any?) {
        let selected = selectedItems()
        guard !selected.isEmpty else { return }
        if selected.count == 1 {
            onAction?(selected[0], .close)
        } else {
            onMultiAction?(selected, .closeSelected)
        }
    }

    @objc private func saveSelectedDocuments(_ sender: Any?) {
        let selected = selectedItems()
        guard !selected.isEmpty else { return }
        if selected.count == 1 {
            onAction?(selected[0], .save)
        } else {
            onMultiAction?(selected, .saveSelected)
        }
    }

    // MARK: - Context menu (NSMenuDelegate)

    private func buildPlaceholderMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let clickedRow = tableView.clickedRow
        guard clickedRow >= 0, clickedRow < sortedItems.count else { return }

        // If the clicked row is not in the current selection, select only it.
        if !tableView.selectedRowIndexes.contains(clickedRow) {
            tableView.selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
        }

        let selectionCount = tableView.selectedRowIndexes.count

        if selectionCount > 1 {
            // Multi-select context menu
            let selected = selectedItems()
            menu.addItem(contextMenuItem(
                String(format: Localization.string(.documentListCloseSelected, default: "Close (%d)"), selectionCount),
                action: { [weak self] in self?.onMultiAction?(selected, .closeSelected) }
            ))
            menu.addItem(contextMenuItem(
                String(format: Localization.string(.documentListSaveSelected, default: "Save (%d)"), selectionCount),
                action: { [weak self] in self?.onMultiAction?(selected, .saveSelected) }
            ))
        } else {
            // Single-item context menu
            let item = sortedItems[clickedRow]
            menu.addItem(contextMenuItem(
                Localization.string(.documentListActivate, default: "Activate"),
                action: { [weak self] in self?.onAction?(item, .activate) }
            ))
            menu.addItem(contextMenuItem(
                Localization.string(.documentListClose, default: "Close"),
                action: { [weak self] in self?.onAction?(item, .close) }
            ))
            menu.addItem(contextMenuItem(
                Localization.string(.documentListCloseOthers, default: "Close Others"),
                action: { [weak self] in self?.onAction?(item, .closeOthers) }
            ))
            menu.addItem(.separator())
            menu.addItem(contextMenuItem(
                Localization.string(.documentListSave, default: "Save"),
                action: { [weak self] in self?.onAction?(item, .save) }
            ))
            menu.addItem(.separator())
            menu.addItem(contextMenuItem(
                Localization.string(.documentListCopyFilename, default: "Copy Filename"),
                action: { [weak self] in self?.onAction?(item, .copyFilename) }
            ))
            menu.addItem(contextMenuItem(
                Localization.string(.documentListCopyPath, default: "Copy Full Path"),
                action: { [weak self] in self?.onAction?(item, .copyPath) }
            ))
            menu.addItem(.separator())
            let pinTitle = item.isPinned
                ? Localization.string(.documentListUnpin, default: "Unpin")
                : Localization.string(.documentListPin, default: "Pin")
            menu.addItem(contextMenuItem(pinTitle, action: { [weak self] in self?.onAction?(item, .togglePin) }))
        }
    }

    private func contextMenuItem(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
        DocListMenuItem(title: title, action: action)
    }
}

private final class DocListMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, action: @escaping () -> Void) {
        self.handler = action
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @objc private func invoke() { handler() }
}
