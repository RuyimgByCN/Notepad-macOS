import AppKit
import NotepadMacCore

@MainActor
final class QuickOpenPanelController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    enum SelectionOutcome {
        case openItem(QuickOpenItem, line: Int?, column: Int?)
        case goToLineInActive(line: Int, column: Int?)
    }

    private let searchField = NSTextField(string: "")
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    private var baseItems: [QuickOpenItem] = []
    private var allItems: [QuickOpenItem] = []
    private var displayedItems: [QuickOpenItem] = []
    private var onSelect: ((SelectionOutcome) -> Void)?

    private var scanTask: Task<Void, Never>?
    private var filterTask: Task<Void, Never>?
    private var sessionID = UUID()
    private var filterGeneration = 0

    init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.minSize = NSSize(width: 460, height: 280)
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
        scanTask?.cancel()
        filterTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func windowWillClose(_ notification: Notification) {
        cancelTasks()
    }

    func show(
        baseItems: [QuickOpenItem],
        workspaceRoots: [URL],
        onSelect: @escaping (SelectionOutcome) -> Void
    ) {
        cancelTasks()
        sessionID = UUID()
        let activeSessionID = sessionID

        self.baseItems = baseItems
        self.allItems = baseItems
        self.onSelect = onSelect
        searchField.stringValue = ""
        refreshLocalizedStrings()

        scheduleFilter(rawQuery: "")

        if !workspaceRoots.isEmpty {
            statusLabel.stringValue = Localization.string(.quickOpenIndexing, default: "Indexing workspace...")
            let roots = workspaceRoots
            scanTask = Task.detached(priority: .userInitiated) { [weak self] in
                let collected = QuickOpenIndex.collectFiles(inRoots: roots)
                guard !Task.isCancelled else { return }

                let workspaceItems = collected.map { url -> QuickOpenItem in
                    let rel = Self.relativePath(for: url, under: roots)
                    return QuickOpenItem(
                        id: "ws:\(url.path)",
                        displayName: url.lastPathComponent,
                        relativePath: rel,
                        url: url,
                        source: .workspace
                    )
                }

                await MainActor.run { [weak self] in
                    guard let self, self.sessionID == activeSessionID else { return }
                    self.allItems = self.baseItems + workspaceItems
                    self.statusLabel.stringValue = ""
                    self.scheduleFilter(rawQuery: self.searchField.stringValue)
                }
            }
        } else {
            statusLabel.stringValue = ""
        }

        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(searchField)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func cancelTasks() {
        scanTask?.cancel()
        scanTask = nil
        filterTask?.cancel()
        filterTask = nil
    }

    nonisolated private static func relativePath(for url: URL, under roots: [URL]) -> String {
        let filePath = url.standardizedFileURL.path
        for root in roots {
            let rootPath = root.standardizedFileURL.path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            if filePath.hasPrefix(prefix) {
                return String(filePath.dropFirst(prefix.count))
            }
        }
        return url.path
    }

    private func configureContent() {
        guard let contentView = window?.contentView else { return }

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.delegate = self
        searchField.font = .systemFont(ofSize: 14)
        searchField.focusRingType = .default

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("QuickOpenColumn"))
        column.title = ""
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.rowHeight = 40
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
        window?.title = Localization.string(.quickOpenTitle, default: "Quick Open")
        searchField.placeholderString = Localization.string(
            .quickOpenPlaceholder,
            default: "Type file name, path, or :line[:column]"
        )
        searchField.setAccessibilityLabel(Localization.string(.quickOpenTitle, default: "Quick Open"))
        tableView.setAccessibilityLabel(Localization.string(.quickOpenResultsAccessibility, default: "Quick Open results"))
        hintLabel.stringValue = Localization.string(
            .quickOpenHint,
            default: "↑ ↓ Select  ↵ Open  Esc Close"
        )
    }

    private func scheduleFilter(rawQuery: String) {
        filterTask?.cancel()
        filterGeneration += 1
        let generation = filterGeneration
        let activeSessionID = sessionID
        let itemsSnapshot = allItems
        let query = QuickOpenQuery.parse(rawQuery)

        if itemsSnapshot.count < 500 {
            let ranked = QuickOpenIndex.filterAndRank(items: itemsSnapshot, query: query, limit: 120)
            applyFilteredResults(ranked, query: query)
            return
        }

        filterTask = Task.detached(priority: .userInitiated) { [weak self] in
            let ranked = QuickOpenIndex.filterAndRank(items: itemsSnapshot, query: query, limit: 120)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.sessionID == activeSessionID,
                      self.filterGeneration == generation else { return }
                self.applyFilteredResults(ranked, query: query)
            }
        }
    }

    private func applyFilteredResults(_ items: [QuickOpenItem], query: QuickOpenQuery) {
        displayedItems = items
        tableView.reloadData()
        if !displayedItems.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
        if query.fileQuery.isEmpty, let line = query.line {
            statusLabel.stringValue = String(
                format: Localization.string(.quickOpenGoToLineHint, default: "Go to line %d in current file"),
                line
            )
        } else if scanTask == nil {
            statusLabel.stringValue = String(
                format: Localization.string(.quickOpenMatchCount, default: "%d item(s)"),
                displayedItems.count
            )
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        scheduleFilter(rawQuery: searchField.stringValue)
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
        let query = QuickOpenQuery.parse(searchField.stringValue)
        if query.fileQuery.isEmpty, let line = query.line {
            let callback = onSelect
            close()
            callback?(.goToLineInActive(line: line, column: query.column))
            return
        }

        let row = tableView.selectedRow
        guard row >= 0, row < displayedItems.count else {
            NSSound.beepUnlessMuted()
            return
        }
        let chosen = displayedItems[row]
        let callback = onSelect
        close()
        callback?(.openItem(chosen, line: query.line, column: query.column))
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    nonisolated func numberOfRows(in tableView: NSTableView) -> Int {
        MainActor.assumeIsolated { displayedItems.count }
    }

    nonisolated func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        MainActor.assumeIsolated {
            guard row >= 0, row < displayedItems.count else { return nil }
            let item = displayedItems[row]
            let identifier = NSUserInterfaceItemIdentifier("QuickOpenCell")

            let cell: QuickOpenItemCellView
            if let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? QuickOpenItemCellView {
                cell = reused
            } else {
                cell = QuickOpenItemCellView()
                cell.identifier = identifier
            }

            let sourceTag: String
            switch item.source {
            case .openDocument:
                sourceTag = item.isDirty
                    ? Localization.string(.quickOpenBadgeOpenDirty, default: "Open • Modified")
                    : Localization.string(.quickOpenBadgeOpen, default: "Open")
            case .workspace:
                sourceTag = Localization.string(.quickOpenBadgeWorkspace, default: "Workspace")
            case .recentFile:
                sourceTag = Localization.string(.quickOpenBadgeRecent, default: "Recent")
            }

            let titleText = item.isDirty ? "• \(item.displayName)" : item.displayName
            cell.configure(title: titleText, subtitle: item.detailPath, badge: sourceTag)
            cell.toolTip = item.url?.path ?? item.relativePath
            return cell
        }
    }
}

@MainActor
private final class QuickOpenItemCellView: NSTableCellView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle

        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingMiddle

        badgeLabel.font = .systemFont(ofSize: 10, weight: .medium)
        badgeLabel.textColor = .tertiaryLabelColor
        badgeLabel.alignment = .right
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        for view in [titleLabel, subtitleLabel, badgeLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: badgeLabel.leadingAnchor, constant: -8),

            badgeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            badgeLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(title: String, subtitle: String, badge: String) {
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        badgeLabel.stringValue = badge
    }
}
