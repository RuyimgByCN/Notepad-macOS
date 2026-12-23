import AppKit
import NotepadMacCore

@MainActor
final class CommandPalettePanelController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static let recentIDsDefaultsKey = "notepadMac.commandPalette.recentIDs"
    private static let maxRecentIDs = 20

    private struct MenuEntry {
        let item: CommandPaletteItem
        let menuItem: NSMenuItem?
        let target: AnyObject?
        let symbolRange: NSRange?
        let symbolLine: Int?
    }

    private let searchField = NSTextField(string: "")
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    private var allEntriesByID: [String: MenuEntry] = [:]
    private var allItems: [CommandPaletteItem] = []
    private var displayedItems: [CommandPaletteItem] = []
    private var onSelectSymbol: ((Int, NSRange) -> Void)?

    init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.minSize = NSSize(width: 480, height: 280)
        super.init(window: panel)
        panel.delegate = self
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

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(
        functionSymbols: [FunctionListSymbol],
        onSelectSymbol: @escaping (Int, NSRange) -> Void
    ) {
        self.onSelectSymbol = onSelectSymbol
        rebuildCommandIndex(functionSymbols: functionSymbols)
        searchField.stringValue = ""
        refreshLocalizedStrings()
        applyFilter(rawQuery: "")

        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(searchField)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func rebuildCommandIndex(functionSymbols: [FunctionListSymbol]) {
        allEntriesByID.removeAll(keepingCapacity: true)
        var items: [CommandPaletteItem] = []

        if let mainMenu = NSApp.mainMenu {
            collectMenuItems(from: mainMenu.items, categoryPath: [], into: &items)
        }

        let symbolsCategory = Localization.string(.commandPaletteCategorySymbols, default: "Symbols")
        for symbol in functionSymbols {
            let id = "symbol:\(symbol.line):\(symbol.name)"
            let item = CommandPaletteItem(
                id: id,
                title: symbol.name,
                category: symbolsCategory,
                shortcutDisplay: "L\(symbol.line)",
                keywords: "\(symbol.kind == .type ? "type class struct" : "function method") line \(symbol.line)",
                isEnabled: true,
                kind: .functionSymbol(line: symbol.line)
            )
            allEntriesByID[id] = MenuEntry(
                item: item,
                menuItem: nil,
                target: nil,
                symbolRange: symbol.range,
                symbolLine: symbol.line
            )
            items.append(item)
        }

        allItems = items
    }

    private func collectMenuItems(
        from menuItems: [NSMenuItem],
        categoryPath: [String],
        into items: inout [CommandPaletteItem]
    ) {
        let recentAction = #selector(AppDelegate.openRecentFile(_:))
        let selfAction = #selector(AppDelegate.showCommandPalette(_:))

        for menuItem in menuItems {
            if menuItem.isSeparatorItem || menuItem.isHidden { continue }
            let cleanTitle = menuItem.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { continue }

            if let submenu = menuItem.submenu, !submenu.items.isEmpty {
                let nextPath = categoryPath.isEmpty ? [cleanTitle] : categoryPath + [cleanTitle]
                collectMenuItems(from: submenu.items, categoryPath: nextPath, into: &items)
                continue
            }

            guard let action = menuItem.action else { continue }
            if action == recentAction || action == selfAction { continue }

            let resolvedTarget: AnyObject? = menuItem.target as AnyObject?
                ?? NSApp.target(forAction: action, to: nil, from: menuItem) as AnyObject?
            let isEnabled: Bool
            if let validator = resolvedTarget as? NSMenuItemValidation {
                isEnabled = validator.validateMenuItem(menuItem)
            } else if resolvedTarget == nil {
                isEnabled = false
            } else {
                isEnabled = menuItem.isEnabled
            }

            let category = categoryPath.isEmpty ? "App" : categoryPath.joined(separator: " › ")
            let shortcut = CommandPaletteIndex.formatShortcut(
                keyEquivalent: menuItem.keyEquivalent,
                modifierRawValue: menuItem.keyEquivalentModifierMask.rawValue
            )
            let selectorName = NSStringFromSelector(action)
            let id = "cmd:\(category):\(selectorName):\(cleanTitle)"

            guard allEntriesByID[id] == nil else { continue }

            let item = CommandPaletteItem(
                id: id,
                title: cleanTitle,
                category: category,
                shortcutDisplay: shortcut,
                keywords: selectorName,
                isEnabled: isEnabled,
                kind: .menuCommand
            )
            allEntriesByID[id] = MenuEntry(
                item: item,
                menuItem: menuItem,
                target: resolvedTarget,
                symbolRange: nil,
                symbolLine: nil
            )
            items.append(item)
        }
    }

    private func configureContent() {
        guard let contentView = window?.contentView else { return }

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.delegate = self
        searchField.font = .systemFont(ofSize: 14)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("CommandPaletteColumn"))
        column.title = ""
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.rowHeight = 28
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(confirmSelection(_:))
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.alignment = .right

        contentView.addSubview(searchField)
        contentView.addSubview(scrollView)
        contentView.addSubview(statusLabel)
        contentView.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            searchField.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            searchField.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            searchField.heightAnchor.constraint(equalToConstant: 28),

            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            scrollView.bottomAnchor.constraint(equalTo: hintLabel.topAnchor, constant: -8),

            statusLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            statusLabel.centerYAnchor.constraint(equalTo: hintLabel.centerYAnchor),

            hintLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: statusLabel.trailingAnchor, constant: 8),
            hintLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10)
        ])
    }

    @objc private func localizationDidChange(_ notification: Notification) {
        refreshLocalizedStrings()
    }

    private func refreshLocalizedStrings() {
        window?.title = Localization.string(.commandPaletteTitle, default: "Command Palette")
        searchField.placeholderString = Localization.string(
            .commandPalettePlaceholder,
            default: "Type a command, or @ to jump to symbol..."
        )
        searchField.setAccessibilityLabel(Localization.string(.commandPaletteTitle, default: "Command Palette"))
        tableView.setAccessibilityLabel(Localization.string(.commandPaletteResultsAccessibility, default: "Command Palette results"))
        hintLabel.stringValue = Localization.string(
            .commandPaletteHint,
            default: "↑ ↓ Select  ↵ Run  Esc Close  (@ Symbols)"
        )
    }

    private func applyFilter(rawQuery: String) {
        let recentIDs = UserDefaults.standard.stringArray(forKey: Self.recentIDsDefaultsKey) ?? []
        displayedItems = CommandPaletteIndex.filterAndRank(
            items: allItems,
            rawQuery: rawQuery,
            recentIDs: recentIDs,
            limit: 120
        )
        tableView.reloadData()
        if !displayedItems.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
        statusLabel.stringValue = String(
            format: Localization.string(.commandPaletteMatchCount, default: "%d command(s)"),
            displayedItems.count
        )
    }

    private func recordRecentCommand(_ id: String) {
        var recent = UserDefaults.standard.stringArray(forKey: Self.recentIDsDefaultsKey) ?? []
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > Self.maxRecentIDs {
            recent.removeLast(recent.count - Self.maxRecentIDs)
        }
        UserDefaults.standard.set(recent, forKey: Self.recentIDsDefaultsKey)
    }

    func controlTextDidChange(_ obj: Notification) {
        applyFilter(rawQuery: searchField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(delta: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(delta: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            confirmSelection(nil)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        default:
            return false
        }
    }

    private func moveSelection(delta: Int) {
        guard !displayedItems.isEmpty else { return }
        let current = tableView.selectedRow
        let target = current < 0
            ? 0
            : max(0, min(displayedItems.count - 1, current + delta))
        tableView.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
        tableView.scrollRowToVisible(target)
    }

    @objc private func confirmSelection(_ sender: Any?) {
        let row = tableView.selectedRow
        guard row >= 0, row < displayedItems.count else {
            NSSound.beepUnlessMuted()
            return
        }
        let chosen = displayedItems[row]
        guard chosen.isEnabled, let entry = allEntriesByID[chosen.id] else {
            NSSound.beepUnlessMuted()
            return
        }

        switch chosen.kind {
        case let .functionSymbol(line):
            let range = entry.symbolRange ?? NSRange(location: 0, length: 0)
            let callback = onSelectSymbol
            close()
            callback?(line, range)
        case .menuCommand:
            guard let menuItem = entry.menuItem, let action = menuItem.action else {
                NSSound.beepUnlessMuted()
                return
            }
            recordRecentCommand(chosen.id)
            let target = entry.target
            close()
            NSApp.sendAction(action, to: target, from: menuItem)
        }
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    nonisolated func numberOfRows(in tableView: NSTableView) -> Int {
        MainActor.assumeIsolated { displayedItems.count }
    }

    nonisolated func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        MainActor.assumeIsolated {
            guard row >= 0, row < displayedItems.count else { return nil }
            let item = displayedItems[row]
            let identifier = NSUserInterfaceItemIdentifier("CommandPaletteCell")

            let cell: CommandPaletteCellView
            if let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? CommandPaletteCellView {
                cell = reused
            } else {
                cell = CommandPaletteCellView()
                cell.identifier = identifier
            }
            cell.configure(
                category: item.category,
                title: item.title,
                shortcut: item.shortcutDisplay,
                isEnabled: item.isEnabled
            )
            return cell
        }
    }
}

@MainActor
private final class CommandPaletteCellView: NSTableCellView {
    private let categoryLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        categoryLabel.font = .systemFont(ofSize: 11, weight: .medium)
        categoryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.lineBreakMode = .byTruncatingTail

        shortcutLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        shortcutLabel.alignment = .right
        shortcutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        for view in [categoryLabel, titleLabel, shortcutLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            categoryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            categoryLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: categoryLabel.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: shortcutLabel.leadingAnchor, constant: -8),

            shortcutLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(category: String, title: String, shortcut: String, isEnabled: Bool) {
        categoryLabel.stringValue = "[\(category)]"
        titleLabel.stringValue = title
        shortcutLabel.stringValue = shortcut
        categoryLabel.textColor = isEnabled ? .secondaryLabelColor : .tertiaryLabelColor
        titleLabel.textColor = isEnabled ? .labelColor : .tertiaryLabelColor
        shortcutLabel.textColor = isEnabled ? .secondaryLabelColor : .tertiaryLabelColor
    }
}
