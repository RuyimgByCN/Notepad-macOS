import AppKit
import NotepadMacCore

@MainActor
final class FindInFilesPanelController: NSWindowController, NSWindowDelegate {
    private enum SearchScope {
        case directory
        case fileList([URL], title: String)
    }

    private weak var editor: EditorWindowController?
    private let resultsStore: FindInFilesResultsStore
    private var onResultsUpdated: (() -> Void)?
    private var searchScope: SearchScope = .directory
    private var searchTask: Task<Void, Never>?
    private var streamContinuation: AsyncStream<[FindInFilesMatch]>.Continuation?
    private var searchID = UUID()

    private let findField = NSTextField(string: "")
    private let directoryField = NSTextField(string: "")
    private let filterField = NSTextField(string: "")
    private let findLabel = NSTextField(labelWithString: "")
    private let directoryLabel = NSTextField(labelWithString: "")
    private let filterLabel = NSTextField(labelWithString: "")
    private let matchCaseButton = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let wholeWordButton = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let purgeBeforeSearchButton = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let ignoreUnsavedButton = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let respectGitIgnoreButton = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let includeHiddenFilesButton = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    /// Called to collect dirty (unsaved) file paths from open editors for filtering
    var getDirtyFilePaths: (() -> Set<String>)?
    private let searchModeControl = NSSegmentedControl()
    private let replaceField = NSTextField(string: "")
    private let replaceLabel = NSTextField(labelWithString: "")
    private let findButton = NSButton(title: "", target: nil, action: nil)
    private let replaceAllButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)
    private let browseButton = NSButton(title: "", target: nil, action: nil)
    private let statusField = NSTextField(labelWithString: "")
    private let resultsScrollView = NSScrollView()
    private let resultsTable = CopyableTableView()
    private var results: [FindInFilesMatch] = []

    init(
        editor: EditorWindowController,
        resultsStore: FindInFilesResultsStore,
        onResultsUpdated: (() -> Void)? = nil
    ) {
        self.editor = editor
        self.resultsStore = resultsStore
        self.onResultsUpdated = onResultsUpdated

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 460),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.minSize = NSSize(width: 500, height: 350)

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
        streamContinuation?.finish()
        searchTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    func windowWillClose(_ notification: Notification) {
        cancelSearch()
    }

    private func cancelSearch() {
        streamContinuation?.finish()
        streamContinuation = nil
        searchTask?.cancel()
        searchTask = nil
        searchID = UUID()
        replaceAllButton.isEnabled = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(searchRoot: URL? = nil) {
        cancelSearch()
        searchScope = .directory
        applySearchScopeUI()
        refreshLocalizedStrings()
        if let root = searchRoot {
            directoryField.stringValue = root.path
        } else if directoryField.stringValue.isEmpty,
                  let editorURL = editor?.sessionFileURL {
            // Auto-fill directory from active document's directory
            directoryField.stringValue = editorURL.deletingLastPathComponent().path
        }
        populateFindFieldFromSelection()
        presentPanel()
    }

    func show(fileURLs: [URL], title: String) {
        cancelSearch()
        searchScope = .fileList(fileURLs, title: title)
        applySearchScopeUI()
        refreshLocalizedStrings()
        window?.title = title
        populateFindFieldFromSelection()
        presentPanel()
    }

    private func populateFindFieldFromSelection() {
        if let editor {
            let sel = editor.editorSurface.selectedRange
            let text = editor.editorSurface.text as NSString
            if sel.length > 0, NSMaxRange(sel) <= text.length {
                findField.stringValue = text.substring(with: sel)
            }
        }
    }

    private func presentPanel() {
        showWindow(nil)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(findField)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func applySearchScopeUI() {
        switch searchScope {
        case .directory:
            directoryLabel.isHidden = false
            directoryField.isHidden = false
            browseButton.isHidden = false
            filterLabel.isHidden = false
            filterField.isHidden = false
            respectGitIgnoreButton.isHidden = false
            includeHiddenFilesButton.isHidden = false
        case .fileList:
            directoryLabel.isHidden = true
            directoryField.isHidden = true
            browseButton.isHidden = true
            filterLabel.isHidden = true
            filterField.isHidden = true
            respectGitIgnoreButton.isHidden = true
            includeHiddenFilesButton.isHidden = true
        }
    }

    @objc private func localizationDidChange(_ notification: Notification) {
        refreshLocalizedStrings()
    }

    private func refreshLocalizedStrings() {
        window?.title = Localization.string(.findInFilesPanelTitle, default: "Find in Files")
        findLabel.stringValue = Localization.string(.findInFilesFindLabel, default: "Find what:")
        directoryLabel.stringValue = Localization.string(.findInFilesDirectoryLabel, default: "Directory:")
        filterLabel.stringValue = Localization.string(.findInFilesFilterLabel, default: "Filter:")
        matchCaseButton.title = Localization.string(.findMatchCase, default: "Match Case")
        wholeWordButton.title = Localization.string(.findWholeWord, default: "Whole Word")
        purgeBeforeSearchButton.title = Localization.string(.findInFilesPurgeBeforeSearch, default: "Purge before each search")
        ignoreUnsavedButton.title = Localization.string(.findInFilesIgnoreUnsaved, default: "Skip files with unsaved changes")
        respectGitIgnoreButton.title = Localization.string(.findInFilesRespectGitIgnore, default: "Respect .gitignore")
        includeHiddenFilesButton.title = Localization.string(.findInFilesIncludeHidden, default: "Include hidden files")
        searchModeControl.setLabel(Localization.string(.findModeNormal, default: "Normal"), forSegment: 0)
        searchModeControl.setLabel(Localization.string(.findModeExtended, default: "Extended"), forSegment: 1)
        searchModeControl.setLabel(Localization.string(.findModeRegex, default: "Regex"), forSegment: 2)
        findButton.title = Localization.string(.findInFilesFindButton, default: "Find All")
        replaceAllButton.title = Localization.string(.findInFilesReplaceAllButton, default: "Replace All")
        cancelButton.title = Localization.string(.alertCancel, default: "Cancel")
        browseButton.title = Localization.string(.findInFilesBrowse, default: "Browse...")
        replaceLabel.stringValue = Localization.string(.findReplaceLabel, default: "Replace:")
        replaceField.placeholderString = Localization.string(.findInFilesReplacePlaceholder, default: "Replacement text")
        findField.placeholderString = Localization.string(.findInFilesFindPlaceholder, default: "Search term")
        directoryField.placeholderString = Localization.string(.findInFilesDirectoryPlaceholder, default: "Directory path")
        filterField.placeholderString = Localization.string(.findInFilesFilterPlaceholder, default: "*.txt, *.swift")
        purgeBeforeSearchButton.state = .on
        findField.setAccessibilityLabel(Localization.string(.findInFilesFindLabel, default: "Find what:"))
        directoryField.setAccessibilityLabel(Localization.string(.findInFilesDirectoryLabel, default: "Directory:"))
        filterField.setAccessibilityLabel(Localization.string(.findInFilesFilterLabel, default: "Filter:"))
    }

    private func configureContent() {
        guard let contentView = window?.contentView else { return }

        findButton.target = self
        findButton.action = #selector(performFind(_:))
        replaceAllButton.target = self
        replaceAllButton.action = #selector(performReplaceAll(_:))
        replaceAllButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(closePanel(_:))
        browseButton.target = self
        browseButton.action = #selector(browseDirectory(_:))

        filterField.stringValue = "*"

        // Configure results table
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
        column.title = ""
        resultsTable.addTableColumn(column)
        resultsTable.headerView = nil
        resultsTable.style = .plain
        resultsTable.usesAlternatingRowBackgroundColors = true
        resultsTable.target = self
        resultsTable.doubleAction = #selector(resultDoubleClicked(_:))
        resultsTable.dataSource = self
        resultsTable.delegate = self
        resultsTable.allowsMultipleSelection = true
        resultsTable.onCopy = { [weak self] in self?.copySelectedResults() ?? false }
        resultsTable.menu = buildResultsContextMenu()
        resultsScrollView.documentView = resultsTable
        resultsScrollView.hasVerticalScroller = true
        resultsScrollView.hasHorizontalScroller = true
        resultsScrollView.borderType = .bezelBorder
        resultsTable.columnAutoresizingStyle = .noColumnAutoresizing

        searchModeControl.segmentCount = 3
        searchModeControl.trackingMode = .selectOne
        searchModeControl.selectedSegment = 0
        searchModeControl.setLabel(Localization.string(.findModeNormal, default: "Normal"), forSegment: 0)
        searchModeControl.setLabel(Localization.string(.findModeExtended, default: "Extended"), forSegment: 1)
        searchModeControl.setLabel(Localization.string(.findModeRegex, default: "Regex"), forSegment: 2)

        respectGitIgnoreButton.state = .on
        includeHiddenFilesButton.state = .off

        let allViews: [NSView] = [
            findLabel, findField,
            replaceLabel, replaceField,
            directoryLabel, directoryField, browseButton,
            filterLabel, filterField,
            matchCaseButton, wholeWordButton, purgeBeforeSearchButton, ignoreUnsavedButton,
            respectGitIgnoreButton, includeHiddenFilesButton,
            searchModeControl,
            findButton, replaceAllButton, cancelButton,
            statusField,
            resultsScrollView
        ]

        for view in allViews {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }

        NSLayoutConstraint.activate([
            // Find field
            findLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            findLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            findLabel.widthAnchor.constraint(equalToConstant: 72),

            findField.leadingAnchor.constraint(equalTo: findLabel.trailingAnchor, constant: 8),
            findField.centerYAnchor.constraint(equalTo: findLabel.centerYAnchor),
            findField.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),

            // Replace field
            replaceLabel.leadingAnchor.constraint(equalTo: findLabel.leadingAnchor),
            replaceLabel.topAnchor.constraint(equalTo: findLabel.bottomAnchor, constant: 12),
            replaceLabel.widthAnchor.constraint(equalToConstant: 72),

            replaceField.leadingAnchor.constraint(equalTo: replaceLabel.trailingAnchor, constant: 8),
            replaceField.centerYAnchor.constraint(equalTo: replaceLabel.centerYAnchor),
            replaceField.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),

            // Directory field
            directoryLabel.leadingAnchor.constraint(equalTo: findLabel.leadingAnchor),
            directoryLabel.topAnchor.constraint(equalTo: replaceLabel.bottomAnchor, constant: 12),
            directoryLabel.widthAnchor.constraint(equalToConstant: 72),

            directoryField.leadingAnchor.constraint(equalTo: directoryLabel.trailingAnchor, constant: 8),
            directoryField.centerYAnchor.constraint(equalTo: directoryLabel.centerYAnchor),
            directoryField.trailingAnchor.constraint(equalTo: browseButton.leadingAnchor, constant: -8),

            browseButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            browseButton.centerYAnchor.constraint(equalTo: directoryField.centerYAnchor),

            // Filter field
            filterLabel.leadingAnchor.constraint(equalTo: findLabel.leadingAnchor),
            filterLabel.topAnchor.constraint(equalTo: directoryLabel.bottomAnchor, constant: 12),
            filterLabel.widthAnchor.constraint(equalToConstant: 72),

            filterField.leadingAnchor.constraint(equalTo: filterLabel.trailingAnchor, constant: 8),
            filterField.centerYAnchor.constraint(equalTo: filterLabel.centerYAnchor),
            filterField.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),

            // Checkboxes
            matchCaseButton.leadingAnchor.constraint(equalTo: findField.leadingAnchor),
            matchCaseButton.topAnchor.constraint(equalTo: filterLabel.bottomAnchor, constant: 12),

            wholeWordButton.leadingAnchor.constraint(equalTo: matchCaseButton.trailingAnchor, constant: 20),
            wholeWordButton.centerYAnchor.constraint(equalTo: matchCaseButton.centerYAnchor),

            purgeBeforeSearchButton.leadingAnchor.constraint(equalTo: findField.leadingAnchor),
            purgeBeforeSearchButton.topAnchor.constraint(equalTo: matchCaseButton.bottomAnchor, constant: 8),

            ignoreUnsavedButton.leadingAnchor.constraint(equalTo: purgeBeforeSearchButton.trailingAnchor, constant: 16),
            ignoreUnsavedButton.centerYAnchor.constraint(equalTo: purgeBeforeSearchButton.centerYAnchor),

            respectGitIgnoreButton.leadingAnchor.constraint(equalTo: findField.leadingAnchor),
            respectGitIgnoreButton.topAnchor.constraint(equalTo: purgeBeforeSearchButton.bottomAnchor, constant: 8),

            includeHiddenFilesButton.leadingAnchor.constraint(equalTo: respectGitIgnoreButton.trailingAnchor, constant: 16),
            includeHiddenFilesButton.centerYAnchor.constraint(equalTo: respectGitIgnoreButton.centerYAnchor),

            searchModeControl.leadingAnchor.constraint(equalTo: findField.leadingAnchor),
            searchModeControl.topAnchor.constraint(equalTo: respectGitIgnoreButton.bottomAnchor, constant: 8),

            // Buttons
            findButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            findButton.topAnchor.constraint(equalTo: searchModeControl.bottomAnchor, constant: 14),

            replaceAllButton.trailingAnchor.constraint(equalTo: findButton.leadingAnchor, constant: -12),
            replaceAllButton.centerYAnchor.constraint(equalTo: findButton.centerYAnchor),

            cancelButton.trailingAnchor.constraint(equalTo: replaceAllButton.leadingAnchor, constant: -12),
            cancelButton.centerYAnchor.constraint(equalTo: findButton.centerYAnchor),

            // Status
            statusField.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            statusField.topAnchor.constraint(equalTo: findButton.bottomAnchor, constant: 14),

            // Results
            resultsScrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            resultsScrollView.topAnchor.constraint(equalTo: statusField.bottomAnchor, constant: 8),
            resultsScrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            resultsScrollView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -18),
        ])
    }

    @objc private func performReplaceAll(_ sender: Any?) {
        let query = findField.stringValue
        let replacement = replaceField.stringValue
        let directory = directoryField.stringValue

        guard !query.isEmpty, !directory.isEmpty else {
            NSSound.beepUnlessMuted()
            return
        }

        let dirURL = URL(fileURLWithPath: directory)
        guard FileManager.default.fileExists(atPath: directory),
              (try? dirURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        else {
            statusField.stringValue = Localization.string(.findInFilesInvalidDirectory, default: "Invalid directory")
            return
        }

        // Confirm before replacing
        let alert = NSAlert()
        alert.messageText = Localization.string(.findInFilesReplaceAllButton, default: "Replace All")
        alert.informativeText = String(
            format: Localization.string(.findInFilesReplaceConfirm, default: "Replace all occurrences of \"%@\" with \"%@\" in \"%@\"?"),
            query, replacement, directory
        )
        alert.addButton(withTitle: Localization.string(.findInFilesReplaceAllButton, default: "Replace All"))
        alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let matchCase = matchCaseButton.state == .on
        let wholeWord = wholeWordButton.state == .on
        let modes: [TextSearch.SearchMode] = [.normal, .extended, .regex]
        let searchMode = modes[max(0, min(searchModeControl.selectedSegment, modes.count - 1))]

        if searchMode == .regex, let problem = TextSearch.regexPatternProblem(query) {
            statusField.stringValue = String(format: Localization.string(.findStatusInvalidRegex, default: "Invalid regex — %@"), problem)
            return
        }
        let filters = FindInFilesSearch.parseFilters(filterField.stringValue)
        let options = TextSearch.Options(matchCase: matchCase, wholeWord: wholeWord, wraps: false, direction: .down, searchMode: searchMode)

        statusField.stringValue = Localization.string(.findInFilesSearching, default: "Replacing...")
        var totalReplaced = 0
        var filesModified = 0

        guard let enumerator = FileManager.default.enumerator(
            at: dirURL, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return }

        for case let fileURL as URL in enumerator {
            guard let rv = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                  rv.isRegularFile == true else { continue }
            if !filters.isEmpty, !FindInFilesSearch.matchesFilter(fileURL.lastPathComponent, filters: filters) { continue }
            guard let loaded = try? TextFileCodec.read(fileURL) else { continue }
            let result = TextSearch.replaceAll(query, with: replacement, in: loaded.text, options: options)
            guard result.count > 0 else { continue }
            try? TextFileCodec.write(result.text, to: fileURL, encoding: loaded.encoding, lineEnding: loaded.lineEnding,
                                     includeByteOrderMark: loaded.hasByteOrderMark)
            totalReplaced += result.count
            filesModified += 1
        }

        statusField.stringValue = String(
            format: Localization.string(.findInFilesReplaceResult, default: "%d replacement(s) in %d file(s)"),
            totalReplaced, filesModified
        )
        results.removeAll()
        resultsStore.clear()
        resultsTable.reloadData()
    }

    @objc private func performFind(_ sender: Any?) {
        cancelSearch()
        let query = findField.stringValue
        guard !query.isEmpty else {
            NSSound.beepUnlessMuted()
            return
        }

        let matchCase = matchCaseButton.state == .on
        let wholeWord = wholeWordButton.state == .on
        let modes: [TextSearch.SearchMode] = [.normal, .extended, .regex]
        let searchMode = modes[max(0, min(searchModeControl.selectedSegment, modes.count - 1))]

        if searchMode == .regex, let problem = TextSearch.regexPatternProblem(query) {
            statusField.stringValue = String(format: Localization.string(.findStatusInvalidRegex, default: "Invalid regex — %@"), problem)
            return
        }

        statusField.stringValue = Localization.string(.findInFilesSearching, default: "Searching...")
        results.removeAll()
        resultsTable.reloadData()

        let perLine = editor?.preferencesStore.load().perLineResultInFind ?? false
        let purge = purgeBeforeSearchButton.state == .on
        let currentSearchID = searchID
        let resultsSearchID = resultsStore.beginSearch()
        replaceAllButton.isEnabled = false

        switch searchScope {
        case .directory:
            let directory = directoryField.stringValue
            guard !directory.isEmpty else {
                replaceAllButton.isEnabled = true
                NSSound.beepUnlessMuted()
                return
            }
            let dirURL = URL(fileURLWithPath: directory)
            guard FileManager.default.fileExists(atPath: directory),
                  (try? dirURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            else {
                replaceAllButton.isEnabled = true
                statusField.stringValue = Localization.string(.findInFilesInvalidDirectory, default: "Invalid directory")
                return
            }
            let skipPaths: Set<String> = ignoreUnsavedButton.state == .on
                ? (getDirtyFilePaths?() ?? []) : []
            let filters = FindInFilesSearch.parseFilters(filterField.stringValue)
            let directoryOptions = FindInFilesSearch.DirectorySearchOptions(
                respectGitIgnore: respectGitIgnoreButton.state == .on,
                includeHiddenFiles: includeHiddenFilesButton.state == .on
            )
            let (stream, continuation) = AsyncStream.makeStream(of: [FindInFilesMatch].self)
            streamContinuation = continuation

            let workerTask = Task.detached(priority: .userInitiated) {
                let summary = FindInFilesSearch.streamSearchInDirectory(
                    dirURL, query: query, filters: filters, matchCase: matchCase,
                    wholeWord: wholeWord, searchMode: searchMode,
                    skipPaths: skipPaths, perLineResult: perLine,
                    directoryOptions: directoryOptions,
                    onBatch: { batch in
                        continuation.yield(batch)
                    }
                )
                continuation.finish()
                return summary
            }

            searchTask = Task { [weak self] in
                for await batch in stream {
                    guard let self, self.searchID == currentSearchID, !Task.isCancelled else { break }
                    self.results.append(contentsOf: batch)
                    self.resultsTable.reloadData()
                    self.statusField.stringValue = String(
                        format: Localization.string(.findInFilesSearchingCount, default: "Searching... (%d)"),
                        self.results.count
                    )
                }

                let summary = await workerTask.value
                guard let self, self.searchID == currentSearchID, !workerTask.isCancelled else { return }
                self.searchTask = nil
                self.streamContinuation = nil
                self.replaceAllButton.isEnabled = true
                self.results = summary.matches
                self.resultsTable.reloadData()
                self.fitResultsColumnToContent()
                if self.resultsStore.isCurrentSearch(resultsSearchID) {
                    self.resultsStore.setResults(summary.matches, purgeFirst: purge)
                    self.onResultsUpdated?()
                }

                if summary.matches.isEmpty {
                    self.statusField.stringValue = Localization.string(.findInFilesNoResults, default: "No results found")
                } else if summary.reachedLimit {
                    self.statusField.stringValue = String(
                        format: Localization.string(.findInFilesResultLimitReached, default: "%d result(s) found (limit reached)"),
                        summary.matches.count
                    )
                } else {
                    self.statusField.stringValue = String(
                        format: Localization.string(.findInFilesResultCount, default: "%d result(s) found"),
                        summary.matches.count
                    )
                }
            }

        case let .fileList(urls, _):
            guard !urls.isEmpty else {
                replaceAllButton.isEnabled = true
                statusField.stringValue = Localization.string(.findInFilesNoResults, default: "No results found")
                return
            }
            let workerTask = Task.detached(priority: .userInitiated) {
                FindInFilesSearch.searchInFiles(
                    urls, query: query, matchCase: matchCase, wholeWord: wholeWord,
                    searchMode: searchMode, perLineResult: perLine
                )
            }
            searchTask = Task { [weak self] in
                let foundResults = await workerTask.value
                guard let self, self.searchID == currentSearchID, !workerTask.isCancelled else { return }
                self.searchTask = nil
                self.replaceAllButton.isEnabled = true
                self.results = foundResults
                self.resultsTable.reloadData()
                self.fitResultsColumnToContent()
                if self.resultsStore.isCurrentSearch(resultsSearchID) {
                    self.resultsStore.setResults(foundResults, purgeFirst: purge)
                    self.onResultsUpdated?()
                }

                if foundResults.isEmpty {
                    self.statusField.stringValue = Localization.string(.findInFilesNoResults, default: "No results found")
                } else {
                    self.statusField.stringValue = String(
                        format: Localization.string(.findInFilesResultCount, default: "%d result(s) found"),
                        foundResults.count
                    )
                }
            }
        }
    }

    private func buildResultsContextMenu() -> NSMenu {
        let menu = NSMenu()
        let copyItem = menu.addItem(
            withTitle: Localization.string(.foundResultsCopySelected, default: "Copy"),
            action: #selector(copySelected(_:)),
            keyEquivalent: "c"
        )
        copyItem.target = self
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: Localization.string(.foundResultsOpenAll, default: "Open All Files"), action: #selector(openAllResultFiles(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: Localization.string(.foundResultsCopyPathnames, default: "Copy Pathnames"), action: #selector(copyResultPathnames(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: Localization.string(.foundResultsCopyAll, default: "Copy All"), action: #selector(copyAllResults(_:)), keyEquivalent: "").target = self
        return menu
    }

    @objc private func openAllResultFiles(_ sender: Any?) {
        let paths = Set(results.map { $0.filePath })
        for path in paths {
            NotificationCenter.default.post(
                name: .findInFilesOpenFile,
                object: nil,
                userInfo: ["filePath": path, "line": 1]
            )
        }
    }

    @objc private func copyResultPathnames(_ sender: Any?) {
        let paths = Array(Set(results.map { $0.filePath })).sorted()
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    @objc private func copyAllResults(_ sender: Any?) {
        let text = results.map { "\($0.filePath):\($0.line): \($0.lineText)" }.joined(separator: "\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func copySelected(_ sender: Any?) {
        if !copySelectedResults() {
            NSSound.beep()
        }
    }

    /// Copies the selected result rows; with no selection, copies all.
    /// Returns false when there is nothing to copy.
    @discardableResult
    func copySelectedResults() -> Bool {
        let selection = resultsTable.selectedRowIndexes
        let selected: [FindInFilesMatch] = selection.isEmpty
            ? results
            : selection.compactMap { results.indices.contains($0) ? results[$0] : nil }
        guard !selected.isEmpty else { return false }
        let text = selected
            .map { "\($0.filePath):\($0.line): \($0.lineText)" }
            .joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return true
    }

    @objc private func closePanel(_ sender: Any?) {
        if searchTask != nil {
            cancelSearch()
            statusField.stringValue = Localization.string(.findInFilesCancelled, default: "Search cancelled")
            return
        }
        window?.close()
    }

    @objc private func browseDirectory(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        directoryField.stringValue = url.path
    }

    @objc private func resultDoubleClicked(_ sender: Any?) {
        let row = resultsTable.clickedRow
        guard row >= 0, row < results.count else { return }

        let result = results[row]
        openResult(result)
    }

    private func openResult(_ result: FindInFilesMatch) {
        NotificationCenter.default.post(
            name: .findInFilesOpenFile,
            object: nil,
            userInfo: [
                "filePath": result.filePath,
                "line": result.line,
                "column": result.column
            ]
        )
    }
}

extension Notification.Name {
    static let findInFilesOpenFile = Notification.Name("findInFilesOpenFile")
}

// MARK: - Layout helpers

extension FindInFilesPanelController {
    private func fitResultsColumnToContent() {
        guard let column = resultsTable.tableColumns.first else { return }
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let padding: CGFloat = 12
        let viewWidth = resultsScrollView.bounds.width
        let minWidth = viewWidth > 0 ? viewWidth : 400
        let contentWidth = results.reduce(CGFloat(0)) { maxW, result in
            let displayName = (result.filePath as NSString).lastPathComponent
            let text = "\(displayName):\(result.line): \(result.lineText)"
            let w = (text as NSString).size(withAttributes: attrs).width + padding
            return max(maxW, w)
        }
        column.width = max(minWidth, contentWidth)
    }
}

// MARK: - NSTableView DataSource & Delegate

extension FindInFilesPanelController: NSTableViewDataSource, NSTableViewDelegate {
    nonisolated func numberOfRows(in tableView: NSTableView) -> Int {
        MainActor.assumeIsolated { results.count }
    }

    nonisolated func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        MainActor.assumeIsolated {
            guard row < results.count else { return nil }

            let result = results[row]
            let cellIdentifier = NSUserInterfaceItemIdentifier("ResultCell")

            let cell = tableView.makeView(withIdentifier: cellIdentifier, owner: nil) as? NSTableCellView
                ?? {
                    let newCell = NSTableCellView()
                    newCell.identifier = cellIdentifier
                    let textField = NSTextField(labelWithString: "")
                    textField.lineBreakMode = .byClipping
                    textField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                    newCell.addSubview(textField)
                    textField.translatesAutoresizingMaskIntoConstraints = false
                    NSLayoutConstraint.activate([
                        textField.leadingAnchor.constraint(equalTo: newCell.leadingAnchor, constant: 4),
                        textField.trailingAnchor.constraint(equalTo: newCell.trailingAnchor, constant: -4),
                        textField.topAnchor.constraint(equalTo: newCell.topAnchor, constant: 2),
                        textField.bottomAnchor.constraint(equalTo: newCell.bottomAnchor, constant: -2)
                    ])
                    newCell.textField = textField
                    return newCell
                }()

            let displayName = (result.filePath as NSString).lastPathComponent
            cell.textField?.stringValue = "\(displayName):\(result.line): \(result.lineText)"
            cell.toolTip = result.filePath
            return cell
        }
    }

    nonisolated func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        20
    }
}
