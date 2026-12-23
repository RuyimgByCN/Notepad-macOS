import AppKit
import Carbon
import NotepadMacCore
import UniformTypeIdentifiers

enum TabCloseDecision: Equatable {
    case save
    case discard
    case cancel
}

private struct ThemeResourceLoadResult: Sendable {
    let themeCatalog: ThemeCatalog
    let styleCatalog: StyleCatalog
    let selectedThemeName: String?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [EditorWindowController] = []
    private let editorWindowPresenter = EditorWindowPresenter()
    /// True once termination has begun. Set in `applicationShouldTerminate`
    /// after the terminal session snapshot is taken, so teardown-driven
    /// `saveSession()` calls (each document window closing during quit) don't
    /// re-derive the session from an empty `windows` array and wipe it.
    private var isTerminating = false

    /// True once the app has committed to terminating. Window close delegates
    /// consult this to avoid re-triggering termination while AppKit tears down
    /// each window during the quit sequence.
    var applicationIsTerminating: Bool { isTerminating }
    private var newDocumentCounter = 0
    private(set) var windowSortMode = AppMenu.WindowSortMode.none
    private var tabState = EditorTabState()
    private var languageCatalog = LanguageCatalog.loadDefault()
    private var themeCatalog = ThemeCatalog(themes: [])
    private let userDefinedLanguageStore = UserDefinedLanguageStore()
    private let themePreferencesStore = ThemePreferencesStore()
    private var styleCatalog = StyleCatalog.empty
    private let preferencesStore = PreferencesStore()
    private let stylePreferencesStore = StylePreferencesStore()
    private let sessionStore = SessionStore()
    private let snapshotStore = SnapshotStore()
    private let workspaceStore = WorkspaceStore()
    private var currentWorkspaceURL: URL?
    private lazy var localizationOptions = AppLocalizationCatalog.loadBundledOptions()
    private var snapshotSaveTimer: Timer?
    private var recentlyClosedDocuments: [URL] = []
    private var closeCompletions: [ObjectIdentifier: [() -> Void]] = [:]
    private var didCompleteLaunch = false
    private var tabContextMenuSpec: TabContextMenuSpec?
    private var editorContextMenuSpec: EditorContextMenuSpec?
private var appearanceObservation: NSKeyValueObservation?
    private lazy var preferencesPanel = PreferencesPanelController(
        preferencesStore: preferencesStore,
        localizationOptions: localizationOptions,
        languageEntries: languageCatalog.languages
            .map { (name: $0.name, displayName: $0.displayName) }
            .sorted { $0.displayName < $1.displayName }
    ) { [weak self] preferences in
        self?.applyAppPreferences(preferences)
    }
    private lazy var styleConfiguratorPanel = StyleConfiguratorPanelController(
        styleCatalog: styleCatalog,
        preferencesStore: stylePreferencesStore
    ) { [weak self] preferences in
        self?.windows.forEach { $0.applyStylePreferences(preferences) }
    }
    private lazy var hashTextPanel = HashTextPanelController()
    private let savedRunCommandStore = SavedRunCommandStore()
    let macroShortcutStore = MacroShortcutStore()
    private lazy var runCommandPanel: RunCommandPanelController = {
        let panel = RunCommandPanelController()
        panel.onSaveCommand = { [weak self] command in
            self?.savedRunCommandStore.add(command)
            self?.refreshRunMenu()
        }
        return panel
    }()
    private lazy var workspacePanel = WorkspacePanelController { [weak self] url in
        self?.openFile(url)
    }
    private lazy var workspacePanel2 = WorkspacePanelController { [weak self] url in
        self?.openFile(url)
    }
    private lazy var workspacePanel3 = WorkspacePanelController { [weak self] url in
        self?.openFile(url)
    }
    private lazy var fileBrowserPanel = WorkspacePanelController { [weak self] url in
        self?.openFile(url)
    }
    private lazy var documentListPanel = DocumentListPanelController()
    private lazy var windowsDialog = WindowsDialogController()
    private lazy var quickOpenPanel = QuickOpenPanelController()
    private lazy var commandPalettePanel = CommandPalettePanelController()
    private let documentPeeker = DocumentPeekerController()
    private lazy var tabSwitcher = TabSwitcherController()
    private var mruList: [EditorWindowController] = []
    private var ctrlTabMonitor: Any?
    private lazy var pluginsPanel = PluginsPanelController(
        documentURLProvider: { [weak self] in
            self?.activeEditorController()?.sessionFileURL
        },
        selectionProvider: { [weak self] in
            self?.activeEditorController()?.pluginSelectionContext
        },
        editScriptApplier: { [weak self] script in
            guard let controller = self?.activeEditorController() else {
                return Localization.string(.pluginsEditScriptNoEditor, default: "No active editor to apply plugin edits to.")
            }
            return controller.applyPluginEditScript(script)
        }
    )
    private let customShortcutStore = CustomShortcutStore()
    private(set) var findInFilesResultsStore = FindInFilesResultsStore()
    private lazy var foundResultsPanel: FoundResultsPanelController = {
        let panel = FoundResultsPanelController(store: findInFilesResultsStore)
        panel.onNavigateToMatch = { [weak self] match in
            self?.openFileAtLine(fileURL: URL(fileURLWithPath: match.filePath), line: match.line, column: match.column)
        }
        panel.onFindInSearchResults = { [weak self] in
            self?.showFindInFinderPanel(nil)
        }
        return panel
    }()
    private lazy var shortcutMapperPanel: ShortcutMapperPanelController = {
        let panel = ShortcutMapperPanelController(
            shortcutStore: customShortcutStore,
            macroShortcutStore: macroShortcutStore,
            savedRunCommandStore: savedRunCommandStore
        )
        panel.onShortcutsChanged = { [weak self] in
            self?.refreshRunMenu()
        }
        panel.onMacroShortcutsChanged = { [weak self] in
            self?.refreshMacroMenu()
        }
        panel.onScintillaRemapsChanged = { [weak self] in
            self?.windows.forEach { $0.reapplyScintillaKeyRemaps() }
        }
        return panel
    }()
    private lazy var userDefinedLanguagePanel = UserDefinedLanguagePanelController(
        store: userDefinedLanguageStore
    ) { [weak self] in
        guard let self else { return }
        self.reloadLanguageCatalog()
        AppMenu.refreshLanguages(catalog: self.languageCatalog, compact: preferencesStore.load().langMenuCompact)
        self.windows.forEach { $0.applyLanguageCatalog(self.languageCatalog) }
    }

    /// Open file-compare windows, tracked so closing one drops the reference.
    private var diffWindows: [DiffWindowController] = []

    private struct PendingCompareSide {
        let text: String
        let title: String
        let url: URL?
        let encoding: String.Encoding
    }

    private var pendingCompareLeft: PendingCompareSide?
    private var pendingCompareRight: PendingCompareSide?
    private var hasCompletedSessionBootstrap = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        finishLaunchingIfNeeded()
    }

    func finishLaunchingIfNeeded() {
        guard !didCompleteLaunch else { return }
        didCompleteLaunch = true

        if CommandLineArgs.shouldPersistSession(CommandLine.arguments) {
            do {
                try LegacyInstallationMigrator().migrate()
            } catch {
                NSLog("Notepad Mac legacy installation migration failed: \(error)")
            }
        }

        if CommandLine.arguments.contains("--smoke-diff") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.presentCompare(
                    leftText: "111\nline2",
                    leftTitle: "新文件1",
                    rightText: "112\nline2",
                    rightTitle: "新文件2"
                )
            }
        }

        NSWindow.allowsAutomaticWindowTabbing = true

        // Pre-warm ObjC/UIFoundation class hierarchy before any Scintilla views render.
        // On macOS 26+ (ARM64), UIFoundation class metadata resides in __AUTH_CONST which is
        // hardware write-protected. The ObjC runtime's lazy class realization (realizeClassWithoutSwift)
        // fails with KERN_PROTECTION_FAILURE if triggered for the first time inside drawRect.
        // Accessing these constants here forces safe realization outside the paint cycle.
        _ = NSText.didChangeNotification
        _ = NSTextView.didChangeSelectionNotification

        let preferences = preferencesStore.load()
        applyAppearanceMode(preferences.appearanceMode)
        // On first launch (preferences at default), detect system language so the UI
        // starts in the user's language instead of always defaulting to English.
        let effectiveLocalizationFileName: String
        if preferences.localizationFileName == AppPreferences.defaultValue.localizationFileName {
            effectiveLocalizationFileName = Self.systemDefaultLocalizationFileName()
        } else {
            effectiveLocalizationFileName = preferences.localizationFileName
        }
        Localization.apply(localizationFileName: effectiveLocalizationFileName, postNotification: false)
        reloadLanguageCatalog()
        // Load style catalog synchronously before files are opened, so highlighting works
        styleCatalog = StyleCatalog.loadDefault()
        // Open files that were deferred from openFile: before didFinishLaunching
        if !deferredOpenURLs.isEmpty {
            let urls = deferredOpenURLs
            deferredOpenURLs = []
            urls.forEach { openFile($0) }
        }
        Task { [weak self, selectedThemeName = self.selectedThemeName] in
            // Async theme loading runs in parallel without blocking file opening
            let result = await Task.detached(priority: .userInitiated) {
                Self.loadThemeResources(selectedThemeName: selectedThemeName)
            }.value
            self?.applyLoadedThemeResources(result)
        }
        AppMenu.install(
            delegate: self,
            catalog: languageCatalog,
            themeCatalog: themeCatalog,
            selectedThemeName: nil
        )
        // Rebuild the system recent-documents record from our custom backup if
        // macOS cleared it during an upgrade (signature/location change).
        restoreRecentFilesFromBackup()
        refreshRecentFilesMenu()
        installTerminationHandlers()
        installCtrlTabMonitor()
        installWorkspaceFindInFiles()
        installAppearanceObserver()
        refreshRunMenu()
        refreshMacroMenu()
        tabContextMenuSpec = TabContextMenuSpec.loadFromUserDirectory()
        editorContextMenuSpec = EditorContextMenuSpec.loadFromUserDirectory()
        // Apply custom shortcuts after main menu is built
        DispatchQueue.main.async { [weak self] in
            self?.shortcutMapperPanel.applyStoredShortcuts()
        }

        let args = CommandLine.arguments.dropFirst()
        let parsedArgs = CommandLineArgs.parse(args)

        if parsedArgs.printHelpAndExit {
            printCommandLineHelp()
            NSApp.terminate(nil)
            return
        }

        hasCompletedSessionBootstrap = true
        var openedTargets: [(controller: EditorWindowController, target: CommandLineArgs.FileTarget)] = []

        if let sessionURL = parsedArgs.openSessionURL, !parsedArgs.noSession {
            loadSessionFile(sessionURL)
        } else if !parsedArgs.hasLaunchTargets {
            if parsedArgs.noSession { newDocument(nil) }
            else { restoreSessionOrNewDocument() }
        } else {
            for target in parsedArgs.fileTargets {
                if let controller = openFile(target.url, persistSession: true) {
                    openedTargets.append((controller, target))
                }
            }
            promptToCreateNewFiles(parsedArgs.newFileURLs)
            for folderURL in parsedArgs.folderURLs {
                loadWorkspaceFolder(folderURL)
            }
            if parsedArgs.readStdin {
                let data = FileHandle.standardInput.readDataToEndOfFile()
                let stdinText = String(data: data, encoding: .utf8)
                    ?? TextFileCodec.decode(data, encoding: .windowsCP1252)
                    ?? String(decoding: data, as: UTF8.self)
                let controller = makeNewDocument()
                controller.populateFromStandardInput(stdinText)
            }
        }
        if !parsedArgs.noSession { restoreWorkspace() }

        // Apply command-line view options (deferred to let windows settle)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let active = self.activeEditorController()
            if parsedArgs.alwaysOnTop {
                active?.setAlwaysOnTop(true)
            }
            if parsedArgs.readOnly {
                active?.setReadOnly(true)
            }
            if parsedArgs.monitoring {
                active?.enableMonitoringMode()
            }
            if let langName = parsedArgs.languageName {
                active?.setLanguage(named: langName)
            }
            for entry in openedTargets {
                if let line = entry.target.line {
                    entry.controller.goToLine(line, column: entry.target.column)
                }
            }
            if let pos = parsedArgs.gotoPosition {
                active?.goToScintillaPosition(pos)
            } else if let line = parsedArgs.gotoLine {
                active?.goToLine(line, column: parsedArgs.gotoColumn)
            }
            // Apply -x/-y window position
            if let x = parsedArgs.windowX, let window = active?.window {
                let y = parsedArgs.windowY.map { CGFloat($0) } ?? window.frame.origin.y
                let origin = NSPoint(x: CGFloat(x), y: y)
                let screen = NSScreen.screens.first { $0.frame.contains(origin) } ?? window.screen ?? NSScreen.main
                if let screen {
                    let frame = NSRect(origin: origin, size: window.frame.size)
                    window.setFrame(InstancePlacement.constrained(frame, to: screen.visibleFrame), display: true)
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Map the user's system language to a bundled native-lang XML file.
    /// Returns the default (English) when the system language is not explicitly supported.
    private static func systemDefaultLocalizationFileName() -> String {
        // Read the user's raw language preference (AppleLanguages) instead of Locale.current.
        // Locale.current is resolved through app-bundle localization negotiation: the packaged
        // .app's main bundle has no top-level zh-Hans.lproj (Chinese resources live in the nested
        // NotepadMac_NotepadMac.bundle) and CFBundleDevelopmentRegion=en, so the system resolves
        // Locale.current to "en" even on a zh-Hans system — defeating first-launch detection.
        // preferredLanguages is the unmodified user preference and is unaffected by that negotiation.
        let preferred = Locale.preferredLanguages.first ?? ""
        let code = Locale(identifier: preferred).language.languageCode?.identifier ?? ""
        if code.hasPrefix("zh") {
            return "chinesesimplified.xml"
        }
        return AppPreferences.defaultValue.localizationFileName
    }

    func applicationWillTerminate(_ notification: Notification) {
        snapshotSaveTimer?.invalidate()
        saveSession()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let dirtyWindows = windows.filter { $0.hasUnsavedChanges }
        guard !dirtyWindows.isEmpty else {
            beginTermination()
            return .terminateNow
        }

        // Ask user to save each dirty document
        for controller in dirtyWindows {
            activate(controller)
            let title = controller.tabItem.title
            let alert = NSAlert()
            alert.messageText = String(
                format: Localization.string(.fileCloseUnsavedChangesTitle, default: "Save \"%@\"?"),
                title
            )
            alert.informativeText = Self.quitUnsavedChangesInformativeText(documentTitle: title)
            alert.addButton(withTitle: Localization.string(.fileSave, default: "Save"))
            alert.addButton(withTitle: Localization.string(.alertDontSave, default: "Don't Save"))
            alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                // Save
                guard controller.saveDocumentForTermination() else { return .terminateCancel }
            case .alertSecondButtonReturn:
                // Don't Save — continue
                break
            default:
                // Cancel
                return .terminateCancel
            }
        }
        beginTermination()
        return .terminateNow
    }

    /// Captures the terminal session snapshot while document windows are still
    /// alive, then arms ``isTerminating`` so teardown-driven ``saveSession()``
    /// calls (as AppKit closes each window during quit) don't overwrite it.
    /// `applicationShouldTerminate(_:)` is the first termination hook and runs
    /// before any window teardown, unlike `applicationWillTerminate(_:)`.
    private func beginTermination() {
        saveSession()
        isTerminating = true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(openInNewInstance(_:)), #selector(moveToNewInstance(_:)):
            return activeEditorController()?.sessionFileURL != nil
        case #selector(closeAllDocuments(_:)):
            return windows.count > 0
        case #selector(closeOtherDocuments(_:)):
            return windows.count > 1
        case #selector(closeUnchangedDocuments(_:)):
            return windows.contains { !$0.hasUnsavedChanges }
        case #selector(saveAllDocuments(_:)):
            return !windows.isEmpty
        case #selector(restoreLastClosedDocument(_:)):
            return !recentlyClosedDocuments.isEmpty
        case #selector(copyAllDocumentNames(_:)):
            return !windows.isEmpty
        case #selector(copyAllDocumentPaths(_:)):
            return windows.contains(where: { $0.sessionFileURL != nil })
        case #selector(toggleWindowTabPin(_:)):
            return activeEditorController() != nil
        case #selector(setWindowSort(_:)):
            return !windows.isEmpty
        case #selector(setWindowTabColor(_:)):
            return activeEditorController() != nil
        case #selector(showFileBrowser(_:)):
            return activeEditorController()?.sessionFileURL != nil
        case #selector(showDocumentList(_:)):
            return !windows.isEmpty
        case #selector(compareActiveWithDisk(_:)):
            return activeEditorController()?.sessionFileURL != nil
        case #selector(compareActiveWithClipboard(_:)):
            return activeEditorController() != nil
        case #selector(compareSelectionWithClipboard(_:)):
            return activeEditorController()?.selectedPlainText != nil
        case #selector(moveToOtherView(_:)):
            if let current = activeEditorController() {
                return current.hostedController != nil
                    || (windows.count >= 2 && !current.secondPaneExists)
            }
            return false
        default:
            return true
        }
    }

    /// File URLs queued from openFile: before didFinishLaunching completes.
    /// Deferred so the style catalog is loaded before files are highlighted.
    private var deferredOpenURLs: [URL] = []

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        if didCompleteLaunch {
            openFile(url)
        } else {
            deferredOpenURLs.append(url)
        }
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0) }
        if didCompleteLaunch {
            urls.forEach { openFile($0) }
        } else {
            deferredOpenURLs.append(contentsOf: urls)
        }
        sender.reply(toOpenOrPrint: .success)
    }

    @objc private func handleQuitAppleEvent(
        _ event: NSAppleEventDescriptor,
        withReplyEvent replyEvent: NSAppleEventDescriptor
    ) {
        terminateFromExternalRequest()
    }

    @objc func newDocument(_ sender: Any?) {
        makeNewDocument()
    }

    /// File > New and Paste: create an untitled document and insert the current
    /// clipboard text. If the clipboard has no plain text, only the new document
    /// is created (matching upstream Notepad++ behavior).
    @objc func newDocumentAndPaste(_ sender: Any?) {
        let controller = makeNewDocument()
        if NSPasteboard.general.string(forType: .string) != nil {
            controller.pasteAsPlainText(nil)
        }
    }

    @discardableResult
    private func makeNewDocument() -> EditorWindowController {
        // Chinese: 新文件1 / 新文件2; English & other: Untitled1 / Untitled2.
        let prefix = Localization.string(.editorNewDocumentPrefix, default: "Untitled")
        // Find lowest unused numbered name across all open untitled tabs.
        let usedNumbers = Set(windows.compactMap { w -> Int? in
            let title = w.tabItem.title
            guard title.hasPrefix(prefix), let n = Int(title.dropFirst(prefix.count)) else { return nil }
            return n
        })
        let n = (1...).first { !usedNumbers.contains($0) } ?? (newDocumentCounter + 1)
        newDocumentCounter = max(newDocumentCounter, n)
        let controller = EditorWindowController(
            untitledDisplayName: "\(prefix)\(n)",
            languageCatalog: languageCatalog,
            styleCatalog: styleCatalog,
            preferencesStore: preferencesStore,
            stylePreferencesStore: stylePreferencesStore,
            usesSharedWindow: true
        )
        let prefs = preferencesStore.load()
        if !prefs.defaultNewDocumentLanguageName.isEmpty {
            controller.setLanguage(named: prefs.defaultNewDocumentLanguageName)
        }
        show(controller)
        return controller
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if preferencesStore.load().openDirectoryFollowsDocument {
            panel.directoryURL = activeEditorController()?.sessionFileURL?.deletingLastPathComponent()
        }
        // Add "Open as Read-Only" accessory checkbox
        let readOnlyBox = NSButton(checkboxWithTitle: Localization.string(.fileOpenAsReadOnly, default: "Open as Read Only"), target: nil, action: nil)
        readOnlyBox.state = .off
        panel.accessoryView = readOnlyBox

        panel.begin { [weak self] response in
            guard response == .OK, let self else { return }
            let isReadOnly = readOnlyBox.state == .on
            self.openURLs(panel.urls, readOnly: isReadOnly)
        }
    }

    /// Open a list of URLs, prompting the user first if there are more than the batch threshold.
    func openURLs(_ urls: [URL], batchThreshold: Int = 200, readOnly: Bool = false) {
        guard !urls.isEmpty else { return }
        if urls.count > batchThreshold {
            let alert = NSAlert()
            alert.messageText = String(
                format: Localization.string(.fileOpenManyTitle, default: "Open %d Files?"),
                urls.count
            )
            alert.informativeText = String(
                format: Localization.string(
                    .fileOpenManyMessage,
                    default: "You are about to open %d files. This may take a while and use significant memory."
                ),
                urls.count
            )
            alert.addButton(withTitle: Localization.string(.fileOpenManyOpenAll, default: "Open All"))
            alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        for url in urls {
            if let controller = openFile(url, persistSession: true), readOnly {
                controller.setReadOnly(true)
            }
        }
    }

    @objc func saveAllDocuments(_ sender: Any?) {
        let prefs = preferencesStore.load()
        let dirtyCount = windows.filter(\.hasUnsavedChanges).count
        if prefs.saveAllConfirm && dirtyCount > 0 {
            let alert = NSAlert()
            alert.messageText = String(
                format: Localization.string(.fileSaveAllConfirmTitle, default: "Save %d modified file(s)?"),
                dirtyCount
            )
            alert.informativeText = Localization.string(
                .fileSaveAllConfirmMessage,
                default: "All unsaved changes will be written to disk."
            )
            alert.addButton(withTitle: Localization.string(.fileSaveAllConfirmButton, default: "Save All"))
            alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        saveDocumentsInOrder(windows.filter(\.hasUnsavedChanges), returningTo: activeEditorController())
    }

    private func saveDocumentsInOrder(
        _ documents: [EditorWindowController], returningTo original: EditorWindowController?
    ) {
        guard let document = documents.first else {
            if let original, windows.contains(where: { $0 === original }) { activate(original) }
            return
        }
        document.saveDocument { [weak self] saved in
            guard saved else { return }
            // Save panels share the presentation window; wait for the previous
            // sheet to finish dismissing before presenting the next document.
            DispatchQueue.main.async {
                self?.saveDocumentsInOrder(Array(documents.dropFirst()), returningTo: original)
            }
        }
    }

    @objc func closeAllDocuments(_ sender: Any?) {
        closeDocumentControllers(windows)
    }

    @objc func closeOtherDocuments(_ sender: Any?) {
        guard let activeController = activeEditorController() else { return }
        closeDocumentControllers(windows.filter { $0 !== activeController })
    }

    @objc func closeDocumentsToRight(_ sender: Any?) {
        guard let activeController = activeEditorController() else { return }
        let ordered = orderedWindows()
        guard let activeIndex = ordered.firstIndex(where: { $0 === activeController }) else { return }
        let toClose = Array(ordered[activeIndex...].dropFirst())
        closeDocumentControllers(toClose)
    }

    @objc func closeDocumentsToLeft(_ sender: Any?) {
        guard let activeController = activeEditorController() else { return }
        let ordered = orderedWindows()
        guard let activeIndex = ordered.firstIndex(where: { $0 === activeController }) else { return }
        let toClose = Array(ordered[..<activeIndex])
        closeDocumentControllers(toClose)
    }

    @objc func closeAllButPinnedDocuments(_ sender: Any?) {
        let toClose = windows.filter { !$0.isPinnedToTab }
        closeDocumentControllers(toClose)
    }

    @objc func closeUnchangedDocuments(_ sender: Any?) {
        closeDocumentControllers(windows.filter { !$0.hasUnsavedChanges }, label: Localization.string(.fileCloseUnchanged, default: "Close Unchanged"))
    }

    @objc func restoreLastClosedDocument(_ sender: Any?) {
        while let closedURL = recentlyClosedDocuments.popLast() {
            if FileManager.default.fileExists(atPath: closedURL.path) {
                openFile(closedURL)
                return
            }
        }
    }

    @objc func openRecentFile(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let path = item.representedObject as? String
        else {
            return
        }

        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: url.path) {
            openFile(url)
        }
    }

    // MARK: - File compare (diff)

    private func pendingSide(from controller: EditorWindowController) -> PendingCompareSide? {
        PendingCompareSide(
            text: controller.documentPlainText,
            title: controller.compareDisplayName,
            url: controller.compareFileURL,
            encoding: controller.documentEncoding
        )
    }

    private func selectLeftCompareFile(from controller: EditorWindowController) {
        guard let side = pendingSide(from: controller) else { return }
        pendingCompareLeft = side
        showCompareSelectionStatus(leftSelected: true)
        tryOpenPendingCompare()
    }

    private func selectRightCompareFile(from controller: EditorWindowController) {
        guard let side = pendingSide(from: controller) else { return }
        pendingCompareRight = side
        showCompareSelectionStatus(leftSelected: false)
        tryOpenPendingCompare()
    }

    private func showCompareSelectionStatus(leftSelected: Bool) {
        let message: String
        if pendingCompareLeft != nil, pendingCompareRight == nil {
            message = Localization.string(.diffSelectRightPending, default: "Left file selected. Select the right compare file.")
        } else if pendingCompareRight != nil, pendingCompareLeft == nil {
            message = Localization.string(.diffSelectLeftPending, default: "Right file selected. Select the left compare file.")
        } else if leftSelected {
            message = Localization.string(.diffSelectRightPending, default: "Left file selected. Select the right compare file.")
        } else {
            message = Localization.string(.diffSelectLeftPending, default: "Right file selected. Select the left compare file.")
        }
        if let controller = activeEditorController() {
            controller.showTransientStatus(message)
        }
    }

    private func tryOpenPendingCompare() {
        guard let left = pendingCompareLeft, let right = pendingCompareRight else { return }
        pendingCompareLeft = nil
        pendingCompareRight = nil
        presentCompare(
            leftText: left.text,
            leftTitle: left.title,
            rightText: right.text,
            rightTitle: right.title,
            leftURL: left.url,
            rightURL: right.url,
            leftEncoding: left.encoding,
            rightEncoding: right.encoding
        )
    }

    /// Search > Compare > Compare Files... — pick two files on disk.
    @objc func compareFiles(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = Localization.string(.diffCompareFiles, default: "Compare Files...")
        if panel.runModal() == .OK {
            let urls = panel.urls
            guard urls.count >= 2 else {
                presentSimpleAlert(
                    title: Localization.string(.diffMenu, default: "Compare"),
                    message: Localization.string(
                        .diffNeedTwoFiles,
                        default: "Select at least two files to compare."
                    )
                )
                return
            }
            presentCompare(leftURL: urls[0], rightURL: urls[1])
        }
    }

    /// Search > Compare > Compare Active Document with... — current doc vs a file.
    @objc func compareActiveWith(_ sender: Any?) {
        guard let active = activeEditorController() else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = Localization.string(.diffCompareActiveWith, default: "Compare Active Document with...")
        if panel.runModal() == .OK, let url = panel.url {
            presentCompare(
                leftText: active.documentPlainText,
                leftTitle: active.compareDisplayName,
                rightURL: url
            )
        }
    }

    /// Search > Compare > Compare Two Open Documents... — pick two open docs.
    @objc func compareTwoOpenDocuments(_ sender: Any?) {
        let controllers = orderedWindows()
        guard controllers.count >= 2 else {
            presentSimpleAlert(
                title: Localization.string(.diffCompareTwoOpen, default: "Compare Two Open Documents..."),
                message: Localization.string(
                    .diffNeedTwoOpenDocuments,
                    default: "Open at least two documents before comparing."
                )
            )
            return
        }

        guard let selection = pickTwoOpenDocumentsForCompare(from: controllers) else { return }
        presentCompare(leftController: selection.left, rightController: selection.right)
    }

    private struct OpenDocumentCompareSelection {
        let left: EditorWindowController
        let right: EditorWindowController
    }

    /// When exactly two documents are open, compare them directly. Otherwise show
    /// left/right pickers so the user chooses which buffers to diff.
    private func pickTwoOpenDocumentsForCompare(
        from controllers: [EditorWindowController]
    ) -> OpenDocumentCompareSelection? {
        guard controllers.count >= 2 else { return nil }
        if controllers.count == 2 {
            return OpenDocumentCompareSelection(left: controllers[0], right: controllers[1])
        }

        let leftPopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26), pullsDown: false)
        let rightPopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26), pullsDown: false)
        for controller in controllers {
            leftPopup.addItem(withTitle: controller.compareDisplayName)
            leftPopup.lastItem?.representedObject = controller
            rightPopup.addItem(withTitle: controller.compareDisplayName)
            rightPopup.lastItem?.representedObject = controller
        }

        let activeIndex = controllers.firstIndex(where: { $0 === activeEditorController() }) ?? 0
        leftPopup.selectItem(at: activeIndex)
        let defaultRightIndex = Self.defaultRightDocumentIndex(
            leftIndex: activeIndex,
            documentCount: controllers.count
        )
        rightPopup.selectItem(at: defaultRightIndex)

        let leftLabel = NSTextField(labelWithString: Localization.string(.diffPickerLeft, default: "Left file:"))
        let rightLabel = NSTextField(labelWithString: Localization.string(.diffPickerRight, default: "Right file:"))
        for label in [leftLabel, rightLabel] {
            label.font = .systemFont(ofSize: NSFont.systemFontSize)
            label.alignment = .right
        }

        let grid = NSGridView(views: [
            [leftLabel, leftPopup],
            [rightLabel, rightPopup],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 64))
        accessory.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: accessory.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: accessory.trailingAnchor),
            grid.topAnchor.constraint(equalTo: accessory.topAnchor),
            grid.bottomAnchor.constraint(equalTo: accessory.bottomAnchor),
            leftPopup.widthAnchor.constraint(equalToConstant: 360),
            rightPopup.widthAnchor.constraint(equalToConstant: 360),
        ])

        let alert = NSAlert()
        alert.messageText = Localization.string(.diffCompareTwoOpen, default: "Compare Two Open Documents...")
        alert.informativeText = Localization.string(
            .diffCompareTwoOpenPickerHint,
            default: "Choose the left and right documents to compare."
        )
        alert.accessoryView = accessory
        alert.addButton(withTitle: Localization.string(.diffCompareAction, default: "Compare"))
        alert.addButton(withTitle: Localization.string(.diffOptionsCancel, default: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        guard let left = leftPopup.selectedItem?.representedObject as? EditorWindowController,
              let right = rightPopup.selectedItem?.representedObject as? EditorWindowController
        else { return nil }

        if left === right {
            presentSimpleAlert(
                title: Localization.string(.diffCompareTwoOpen, default: "Compare Two Open Documents..."),
                message: Localization.string(
                    .diffSameDocumentSelected,
                    default: "Choose two different documents."
                )
            )
            return nil
        }
        return OpenDocumentCompareSelection(left: left, right: right)
    }

    /// Pick a default right-hand document distinct from the chosen left index.
    nonisolated static func defaultRightDocumentIndex(leftIndex: Int, documentCount: Int) -> Int {
        guard documentCount > 1 else { return 0 }
        let clampedLeft = min(max(leftIndex, 0), documentCount - 1)
        return (clampedLeft + 1) % documentCount
    }

    private func presentCompare(
        leftController: EditorWindowController,
        rightController: EditorWindowController
    ) {
        presentCompare(
            leftText: leftController.documentPlainText,
            leftTitle: leftController.compareDisplayName,
            rightText: rightController.documentPlainText,
            rightTitle: rightController.compareDisplayName,
            leftURL: leftController.compareFileURL,
            rightURL: rightController.compareFileURL,
            leftEncoding: leftController.documentEncoding,
            rightEncoding: rightController.documentEncoding
        )
    }

    /// Search > Compare > Compare Active Document with Saved on Disk.
    @objc func compareActiveWithDisk(_ sender: Any?) {
        guard let active = activeEditorController(), let url = active.sessionFileURL else {
            presentSimpleAlert(
                title: Localization.string(.diffMenu, default: "Compare"),
                message: Localization.string(.diffNoDiskFileMessage, default: "The active document has not been saved to disk yet.")
            )
            return
        }
        do {
            try DiffGuard.validateFile(at: url)
            let disk = try TextFileCodec.read(url)
            let diskTitle = String(
                format: Localization.string(.diffDiskSuffix, default: "%@ (Disk)"),
                active.compareDisplayName
            )
            let currentTitle = String(
                format: Localization.string(.diffCurrentSuffix, default: "%@ (Current)"),
                active.compareDisplayName
            )
            presentCompare(
                leftText: disk.text,
                leftTitle: diskTitle,
                rightText: active.documentPlainText,
                rightTitle: currentTitle,
                leftURL: url,
                rightURL: url,
                leftEncoding: disk.encoding,
                rightEncoding: active.documentEncoding
            )
        } catch let error as DiffValidationError {
            presentDiffValidationError(error)
        } catch {
            NSApp.presentError(error)
        }
    }

    /// Search > Compare > Compare Active Document with Clipboard.
    @objc func compareActiveWithClipboard(_ sender: Any?) {
        guard let active = activeEditorController() else { return }
        guard let clipboardText = NSPasteboard.general.string(forType: .string), !clipboardText.isEmpty else {
            presentSimpleAlert(
                title: Localization.string(.diffMenu, default: "Compare"),
                message: Localization.string(.diffEmptyClipboardMessage, default: "The clipboard does not contain any text.")
            )
            return
        }
        presentCompare(
            leftText: clipboardText,
            leftTitle: Localization.string(.diffClipboardTitle, default: "Clipboard"),
            rightText: active.documentPlainText,
            rightTitle: active.compareDisplayName,
            leftURL: nil,
            rightURL: active.compareFileURL,
            leftEncoding: .utf8,
            rightEncoding: active.documentEncoding
        )
    }

    /// Search > Compare > Compare Selection with Clipboard.
    @objc func compareSelectionWithClipboard(_ sender: Any?) {
        guard let active = activeEditorController(), let selection = active.selectedPlainText else {
            presentSimpleAlert(
                title: Localization.string(.diffMenu, default: "Compare"),
                message: Localization.string(.diffEmptySelectionMessage, default: "Select text in the active document before comparing with clipboard.")
            )
            return
        }
        guard let clipboardText = NSPasteboard.general.string(forType: .string), !clipboardText.isEmpty else {
            presentSimpleAlert(
                title: Localization.string(.diffMenu, default: "Compare"),
                message: Localization.string(.diffEmptyClipboardMessage, default: "The clipboard does not contain any text.")
            )
            return
        }
        let selectionTitle = String(
            format: Localization.string(.diffSelectionTitle, default: "%@ (Selection)"),
            active.compareDisplayName
        )
        presentCompare(
            leftText: clipboardText,
            leftTitle: Localization.string(.diffClipboardTitle, default: "Clipboard"),
            rightText: selection,
            rightTitle: selectionTitle,
            leftURL: nil,
            rightURL: nil,
            leftEncoding: .utf8,
            rightEncoding: active.documentEncoding
        )
    }

    private func presentDiffValidationError(_ error: DiffValidationError) {
        let message: String
        switch error {
        case let .binaryContent(title):
            message = String(
                format: Localization.string(
                    .diffBinaryRejectedMessage,
                    default: "\"%@\" appears to be a binary file and cannot be compared as text."
                ),
                title
            )
        case let .exceedsSizeLimit(title, actualBytes, limitBytes):
            let actualStr = ByteCountFormatter.string(fromByteCount: Int64(actualBytes), countStyle: .file)
            let limitStr = ByteCountFormatter.string(fromByteCount: Int64(limitBytes), countStyle: .file)
            message = String(
                format: Localization.string(
                    .diffSizeLimitMessage,
                    default: "\"%@\" (%@) exceeds the text comparison limit (%@)."
                ),
                title, actualStr, limitStr
            )
        }
        presentSimpleAlert(
            title: Localization.string(.diffMenu, default: "Compare"),
            message: message
        )
    }

    /// Load and compare two disk files side by side.
    private func presentCompare(leftURL: URL, rightURL: URL) {
        do {
            try DiffGuard.validateFile(at: leftURL)
            try DiffGuard.validateFile(at: rightURL)
            let left = try TextFileCodec.read(leftURL)
            let right = try TextFileCodec.read(rightURL)
            presentCompare(
                leftText: left.text, leftTitle: leftURL.lastPathComponent,
                rightText: right.text, rightTitle: rightURL.lastPathComponent,
                leftURL: leftURL, rightURL: rightURL,
                leftEncoding: left.encoding, rightEncoding: right.encoding
            )
        } catch let error as DiffValidationError {
            presentDiffValidationError(error)
        } catch {
            NSApp.presentError(error)
        }
    }

    /// Compare a text buffer against a disk file.
    private func presentCompare(leftText: String, leftTitle: String, rightURL: URL) {
        do {
            try DiffGuard.validateFile(at: rightURL)
            let right = try TextFileCodec.read(rightURL)
            presentCompare(
                leftText: leftText, leftTitle: leftTitle,
                rightText: right.text, rightTitle: rightURL.lastPathComponent,
                leftURL: nil, rightURL: rightURL,
                leftEncoding: .utf8, rightEncoding: right.encoding
            )
        } catch let error as DiffValidationError {
            presentDiffValidationError(error)
        } catch {
            NSApp.presentError(error)
        }
    }

    /// Build and show the compare window for two text buffers.
    private func presentCompare(
        leftText: String,
        leftTitle: String,
        rightText: String,
        rightTitle: String,
        leftURL: URL? = nil,
        rightURL: URL? = nil,
        leftEncoding: String.Encoding = .utf8,
        rightEncoding: String.Encoding = .utf8
    ) {
        do {
            try DiffGuard.validateText(leftText, title: leftTitle)
            try DiffGuard.validateText(rightText, title: rightTitle)
        } catch let error as DiffValidationError {
            presentDiffValidationError(error)
            return
        } catch {
            NSApp.presentError(error)
            return
        }

        let controller = DiffWindowController(
            left: leftText,
            right: rightText,
            leftTitle: leftTitle,
            rightTitle: rightTitle,
            leftURL: leftURL,
            rightURL: rightURL,
            leftEncoding: leftEncoding,
            rightEncoding: rightEncoding
        )
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.diffWindows.removeAll { $0 === controller }
        }
        diffWindows.append(controller)
        controller.showWindow(self)
        controller.finishWindowPresentation()
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openFileAtLine(fileURL: URL, line: Int, column: Int? = nil) {
        if let controller = existingController(for: fileURL) {
            if editorWindowPresenter.activeController === controller {
                editorWindowPresenter.present(controller)
            } else {
                activate(controller)
            }
            controller.goToLine(line, column: column)
        } else {
            openFile(fileURL, persistSession: true)?.goToLine(line, column: column)
        }
    }

    func showFoundResultsPanel() {
        foundResultsPanel.show()
    }

    @objc func showFoundResultsPanel(_ sender: Any?) {
        showFoundResultsPanel()
    }

    @objc func showFindInProjectsPanel(_ sender: Any?) {
        guard let workspace = workspaceStore.load() else {
            presentSimpleAlert(
                title: Localization.string(.findInProjectsNoWorkspaceTitle, default: "No Workspace"),
                message: Localization.string(.findInProjectsNoWorkspaceMessage, default: "Open a workspace before searching in projects.")
            )
            return
        }
        let fileURLs = workspace.allFileURLs()
        guard !fileURLs.isEmpty else {
            presentSimpleAlert(
                title: Localization.string(.findInProjectsNoFilesTitle, default: "No Project Files"),
                message: Localization.string(.findInProjectsNoFilesMessage, default: "The current workspace does not contain any files.")
            )
            return
        }
        presentFindInFileList(
            fileURLs: fileURLs,
            title: Localization.string(.findInProjectsPanelTitle, default: "Find in Projects")
        )
    }

    @objc func showFindInFinderPanel(_ sender: Any?) {
        let paths = findInFilesResultsStore.uniqueFilePaths()
        guard !paths.isEmpty else {
            presentSimpleAlert(
                title: Localization.string(.findInFinderNoResultsTitle, default: "No Search Results"),
                message: Localization.string(.findInFinderNoResultsMessage, default: "Run Find in Files first, or open Found Results with matching files.")
            )
            return
        }
        let fileURLs = paths.map { URL(fileURLWithPath: $0) }
        presentFindInFileList(
            fileURLs: fileURLs,
            title: Localization.string(.findInFinderPanelTitle, default: "Find in Search Results")
        )
    }

    private func presentFindInFileList(fileURLs: [URL], title: String) {
        if let controller = activeEditorController() ?? windows.first {
            controller.showFindInFilesPanel(fileURLs: fileURLs, title: title)
            return
        }
        newDocument(nil)
        windows.last?.showFindInFilesPanel(fileURLs: fileURLs, title: title)
    }

    private func presentSimpleAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }

    @discardableResult
    func navigateFoundResult(forward: Bool) -> Bool {
        guard findInFilesResultsStore.hasResults else { return false }
        let match = forward
            ? findInFilesResultsStore.selectNext()
            : findInFilesResultsStore.selectPrevious()
        guard let match else { return false }
        foundResultsPanel.revealSelectedMatch()
        openFileAtLine(fileURL: URL(fileURLWithPath: match.filePath), line: match.line, column: match.column)
        return true
    }

    @objc func clearRecentFiles(_ sender: Any?) {
        NSDocumentController.shared.clearRecentDocuments(sender)
        UserDefaults.standard.removeObject(forKey: Self.recentFilesBackupKey)
        refreshRecentFilesMenu()
    }

    @objc func saveSessionToFile(_ sender: Any?) {
        let session = buildSessionState().session

        guard let data = try? JSONEncoder().encode(session) else {
            NSApp.presentError(NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(EINVAL),
                userInfo: [NSLocalizedDescriptionKey: "Failed to encode session."]
            ))
            return
        }

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "session.json"
        panel.allowedContentTypes = [.json]
        let anchorWindow = activeEditorWindow() ?? NSApp.keyWindow ?? NSApp.mainWindow

        if let anchorWindow {
            panel.beginSheetModal(for: anchorWindow) { response in
                guard response == .OK, let url = panel.url else { return }
                do {
                    try data.write(to: url)
                } catch {
                    NSApp.presentError(error)
                }
            }
        } else {
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url)
            } catch {
                NSApp.presentError(error)
            }
        }
    }

    @objc func loadSession(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        let anchorWindow = activeEditorWindow() ?? NSApp.keyWindow ?? NSApp.mainWindow

        if let anchorWindow {
            panel.beginSheetModal(for: anchorWindow) { [weak self] response in
                guard let self, response == .OK, let url = panel.url else { return }
                self.loadSessionFile(url)
            }
        } else {
            guard panel.runModal() == .OK, let url = panel.url else { return }
            loadSessionFile(url)
        }
    }

    private func loadSessionFile(_ url: URL) {
        do {
            let data = try Data(contentsOf: url)
            let session = try JSONDecoder().decode(AppSession.self, from: data)

            closeDocumentControllers(windows, label: Localization.string(.fileLoadSession, default: "Load Session")) {
                self.restoreSession(session)
            }
        } catch {
            NSApp.presentError(error)
        }
    }

    private func openFile(_ url: URL) {
        _ = openFile(url, persistSession: true)
    }

    func openFile(at url: URL) {
        openFile(url)
    }

    @discardableResult
    private func openFile(_ url: URL, persistSession: Bool) -> EditorWindowController? {
        // Resolve macOS aliases (Finder alias files) and symlinks to their real path.
        // URL.resolvingSymlinksInPath() handles POSIX symlinks; URL(resolvingAliasFileAt:)
        // additionally resolves Finder/.alias bundle files.
        let resolvedAlias = (try? URL(resolvingAliasFileAt: url, options: [])) ?? url
        let url = resolvedAlias.resolvingSymlinksInPath()

        // Handle directory URLs
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            let prefs = preferencesStore.load()
            if prefs.folderDropOpensAsWorkspace {
                loadWorkspaceFolder(url)
            } else if prefs.folderDropRecursiveOpen {
                openFolderRecursively(url)
            }
            // Don't open directories as text files regardless
            return nil
        }

        // Session/workspace extension routing
        let ext = url.pathExtension.lowercased()
        if ext == "npsession" {
            loadSessionFile(url)
            return nil
        }
        if ext == "npproj" {
            do {
                let workspace = try WorkspaceDocument.load(from: url)
                workspacePanel.show(workspace: workspace, url: url)
            } catch { NSApp.presentError(error) }
            return nil
        }
        // XML files: peek to detect workspace
        if ext == "xml", let snippet = try? String(contentsOf: url, encoding: .utf8).prefix(256),
           snippet.contains("<NotepadPlus") || snippet.contains("<Project") {
            do {
                let workspace = try WorkspaceDocument.load(from: url)
                workspacePanel.show(workspace: workspace, url: url)
            } catch { /* fall through to open as text */ }
            return nil
        }

        if let existingController = existingController(for: url) {
            activate(existingController)
            if persistSession {
                saveSession()
                registerRecentDocument(url)
            }
            return existingController
        }

        do {
            let controller = try EditorWindowController(
                fileURL: url,
                languageCatalog: languageCatalog,
                styleCatalog: styleCatalog,
                preferencesStore: preferencesStore,
                stylePreferencesStore: stylePreferencesStore,
                usesSharedWindow: true
            )
            show(controller, persistSession: persistSession)
            if persistSession {
                registerRecentDocument(url)
            }
            return controller
        } catch {
            NSApp.presentError(error)
            return nil
        }
    }

    @discardableResult
    private func openSnapshot(_ snapshot: DocumentSnapshot, persistSession: Bool) -> EditorWindowController? {
        do {
            let controller = try EditorWindowController(
                snapshot: snapshot,
                snapshotStore: snapshotStore,
                languageCatalog: languageCatalog,
                styleCatalog: styleCatalog,
                preferencesStore: preferencesStore,
                stylePreferencesStore: stylePreferencesStore,
                usesSharedWindow: true
            )
            show(controller, persistSession: persistSession)
            return controller
        } catch {
            NSApp.presentError(error)
            return nil
        }
    }

    private func registerRecentDocument(_ url: URL) {
        let standardizedURL = url.standardizedFileURL
        NSDocumentController.shared.noteNewRecentDocumentURL(standardizedURL)
        saveRecentFileToBackup(standardizedURL)
        refreshRecentFilesMenu()
    }

    /// Persists a recently opened file URL to a custom UserDefaults array, so
    /// the recent-files menu can be rebuilt after macOS clears the system-level
    /// `NSRecentDocumentRecords` (which happens when the app's code signature
    /// or install location changes, e.g. a DMG upgrade replaces the bundle).
    private func saveRecentFileToBackup(_ url: URL) {
        let path = url.path
        var urls = UserDefaults.standard.stringArray(forKey: Self.recentFilesBackupKey) ?? []
        urls.removeAll { $0 == path }
        urls.insert(path, at: 0)
        let maxCount = max(1, preferencesStore.load().recentFilesMaxCount)
        if urls.count > maxCount { urls.removeLast(urls.count - maxCount) }
        UserDefaults.standard.set(urls, forKey: Self.recentFilesBackupKey)
    }

    /// Re-feeds the backed-up recent file URLs into NSDocumentController when the
    /// system record is empty (e.g. after an upgrade). Called once at launch.
    private func restoreRecentFilesFromBackup() {
        let systemURLs = NSDocumentController.shared.recentDocumentURLs
        guard systemURLs.isEmpty else { return }
        let paths = UserDefaults.standard.stringArray(forKey: Self.recentFilesBackupKey) ?? []
        // noteNewRecentDocumentURL inserts at the front, so feed oldest-first
        // to preserve the backed-up ordering (most recent at top).
        for path in paths.reversed() {
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path) else { continue }
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        }
    }

    private static let recentFilesBackupKey = "notepadMac.recentFiles.urls"

    private func rememberClosedDocument(_ controller: EditorWindowController) {
        guard let fileURL = controller.sessionFileURL else { return }
        let standardizedURL = fileURL.standardizedFileURL
        recentlyClosedDocuments.removeAll { $0 == standardizedURL }
        recentlyClosedDocuments.append(standardizedURL)

        if recentlyClosedDocuments.count > 20 {
            recentlyClosedDocuments.removeFirst(recentlyClosedDocuments.count - 20)
        }
    }

    @objc func showPreferences(_ sender: Any?) {
        preferencesPanel.show()
    }

    @objc func showStyleConfigurator(_ sender: Any?) {
        styleConfiguratorPanel.show()
    }

    @objc func openWorkspaceFile(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [UTType(filenameExtension: "npproj") ?? .data, .xml]
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.loadWorkspaceFile(url)
        }
    }

    @objc func openFolderAsWorkspace(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.loadWorkspaceFolder(url)
        }
    }

    @objc func showCommandPalette(_ sender: Any?) {
        let activeController = activeEditorController()
        let symbols = activeController?.currentFunctionSymbols() ?? []
        commandPalettePanel.show(functionSymbols: symbols) { [weak self] line, _ in
            self?.activeEditorController()?.goToLine(line, column: nil)
        }
    }

    @objc func showQuickOpen(_ sender: Any?) {
        let activeController = activeEditorController()
        let activeIdentity = activeController?.tabIdentity.normalized
        var baseItems: [QuickOpenItem] = []

        for controller in orderedWindows() {
            let url = controller.sessionFileURL
            let name = controller.compareDisplayName
            let relPath = url?.path ?? name
            let id = url.map { "open:\($0.path)" } ?? "open-id:\(ObjectIdentifier(controller).hashValue)"
            baseItems.append(QuickOpenItem(
                id: id,
                displayName: name,
                relativePath: relPath,
                detailPath: relPath,
                url: url,
                source: .openDocument,
                isDirty: controller.hasUnsavedChanges,
                isActive: controller.tabIdentity.normalized == activeIdentity
            ))
        }

        let panels = [workspacePanel, workspacePanel2, workspacePanel3, fileBrowserPanel]
        let workspaceRoots = panels.flatMap(\.workspaceRootURLs)
        for url in panels.flatMap(\.workspaceFileURLs) {
            baseItems.append(QuickOpenItem(
                id: "ws-tree:\(url.path)",
                displayName: url.lastPathComponent,
                relativePath: url.path,
                detailPath: url.path,
                url: url,
                source: .workspace
            ))
        }

        var recentURLs = NSDocumentController.shared.recentDocumentURLs
        let backupPaths = UserDefaults.standard.stringArray(forKey: Self.recentFilesBackupKey) ?? []
        for path in backupPaths {
            let url = URL(fileURLWithPath: path)
            if !recentURLs.contains(url) {
                recentURLs.append(url)
            }
        }
        for url in recentURLs {
            baseItems.append(QuickOpenItem(
                id: "recent:\(url.path)",
                displayName: url.lastPathComponent,
                relativePath: url.path,
                detailPath: url.path,
                url: url,
                source: .recentFile
            ))
        }

        quickOpenPanel.show(baseItems: baseItems, workspaceRoots: workspaceRoots) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case let .goToLineInActive(line, column):
                self.activeEditorController()?.goToLine(line, column: column)
            case let .openItem(item, line, column):
                if let url = item.url {
                    if let line {
                        self.openFileAtLine(fileURL: url, line: line, column: column)
                    } else {
                        self.openFile(url)
                    }
                } else if let target = self.orderedWindows().first(where: {
                    "open-id:\(ObjectIdentifier($0).hashValue)" == item.id
                }) {
                    self.activate(target)
                    if let line {
                        target.goToLine(line, column: column)
                    }
                }
            }
        }
    }

    @objc func showDocumentList(_ sender: Any?) {
        windows.forEach { $0.refreshFileReadOnlyStatus() }
        documentListPanel.show(
            items: currentDocumentListItems(windows: orderedWindows(), activeIdentity: activeEditorController()?.tabIdentity),
            onSelect: { [weak self] item in
                guard let controller = item.representedObject as? EditorWindowController else { return }
                self?.activate(controller)
            },
            onAction: { [weak self] item, action in
                self?.handleDocumentListAction(item: item, action: action)
            },
            onMultiAction: { [weak self] items, action in
                self?.handleDocumentListMultiAction(items: items, action: action)
            }
        )
    }

    @objc func showWindowsDialog(_ sender: Any?) {
        windowsDialog.show(
            items: currentWindowsDialogItems(),
            onAction: { [weak self] action, items in
                self?.handleWindowsDialogAction(action, items: items)
            }
        )
    }

    private func currentWindowsDialogItems() -> [WindowsDialogItem] {
        let activeIdentity = activeEditorController()?.tabIdentity.normalized
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .short
        dateFormatter.timeStyle = .short
        return orderedWindows().map { controller in
            let sizeStr = WindowsDialogItem.fileSizeString(controller.windowListSortContentLength)
            let dateStr: String
            let sortDate = controller.windowListSortDate
            dateStr = sortDate == .distantPast ? "" : dateFormatter.string(from: sortDate)
            return WindowsDialogItem(
                title: controller.windowListSortName,
                path: controller.sessionFileURL?.path ?? "",
                fileType: controller.windowListSortType,
                fileSize: sizeStr,
                modifiedDate: dateStr,
                isDirty: controller.hasUnsavedChanges,
                isActive: controller.tabIdentity.normalized == activeIdentity,
                representedObject: controller
            )
        }
    }

    static func canApplyDialogOrder(_ proposed: [EditorWindowController],
                                    to current: @autoclosure () -> [EditorWindowController],
                                    confirmUnpin: () -> Bool) -> Bool {
        if proposed.contains(where: \.isPinnedToTab), !confirmUnpin() { return false }
        // A modal confirmation may have allowed the open documents to change.
        let live = current()
        return proposed.count == live.count &&
            Set(proposed.map(ObjectIdentifier.init)) == Set(live.map(ObjectIdentifier.init))
    }

    private func handleWindowsDialogAction(_ action: WindowsDialogAction, items: [WindowsDialogItem]) {
        let controllers = items.compactMap { $0.representedObject as? EditorWindowController }
        switch action {
        case .activate:
            if let first = controllers.first { activate(first) }
        case .save:
            saveDocumentsInOrder(controllers, returningTo: activeEditorController())
        case .close:
            // Closing a specific document from the windows dialog targets
            // individual tabs, not the whole app.
            if controllers.count == 1, let controller = controllers.first {
                closeTab(identity: controller.tabIdentity)
            } else {
                closeDocumentControllers(controllers)
            }
        case .sortTabs:
            guard Self.canApplyDialogOrder(controllers, to: windows, confirmUnpin: {
                let text = Localization.messageBox(tag: "UnPin2Sort",
                    defaultTitle: Localization.string("window.unpinTitle", default: "Sort Tabs"),
                    defaultMessage: Localization.string("window.unpinMessage", default: "Unpin all tabs before sorting?"))
                let alert = NSAlert()
                alert.messageText = text.title
                alert.informativeText = text.message
                alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))
                alert.addButton(withTitle: Localization.string("window.unpinSort", default: "Unpin and Sort"))
                return alert.runModal() == .alertSecondButtonReturn
            }) else { return }
            controllers.forEach { $0.isPinnedToTab = false }
            windows = controllers
            windowSortMode = .none
            rebuildTabState()
        case .copyFilename:
            let names = controllers.map(\.windowListSortName).joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(names, forType: .string)
        case .copyPath:
            let paths = controllers.compactMap { $0.sessionFileURL?.path }.joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(paths, forType: .string)
        }
    }

    @objc func showProjectPanel2(_ sender: Any?) {
        workspacePanel2.window?.title = "Project Panel 2"
        workspacePanel2.window?.makeKeyAndOrderFront(nil)
    }

    @objc func showProjectPanel3(_ sender: Any?) {
        workspacePanel3.window?.title = "Project Panel 3"
        workspacePanel3.window?.makeKeyAndOrderFront(nil)
    }

    /// Open a workspace file in Project Panel 2.
    @objc func openWorkspaceInPanel2(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.xml]
        panel.title = "Open Workspace for Project Panel 2"
        panel.runModal()
        guard let url = panel.url else { return }
        openWorkspaceURL(url, in: workspacePanel2)
    }

    /// Open a workspace file in Project Panel 3.
    @objc func openWorkspaceInPanel3(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.xml]
        panel.title = "Open Workspace for Project Panel 3"
        panel.runModal()
        guard let url = panel.url else { return }
        openWorkspaceURL(url, in: workspacePanel3)
    }

    private func openWorkspaceURL(_ url: URL, in panel: WorkspacePanelController) {
        do {
            let workspace = try WorkspaceDocument.load(from: url)
            panel.show(workspace: workspace, url: url)
            panel.window?.makeKeyAndOrderFront(nil)
        } catch {
            NSApp.presentError(error)
        }
    }

    @objc func showFileBrowser(_ sender: Any?) {
        guard let fileURL = activeEditorController()?.sessionFileURL else { return }
        let folderURL = fileURL.deletingLastPathComponent()
        do {
            let workspace = try WorkspaceDocument.folderWorkspace(from: folderURL)
            fileBrowserPanel.show(workspace: workspace, expandStateRoot: folderURL)
            fileBrowserPanel.startWatching(url: folderURL) { [weak self] in
                guard let self else { return }
                if let updated = try? WorkspaceDocument.folderWorkspace(from: folderURL) {
                    self.fileBrowserPanel.show(workspace: updated, expandStateRoot: folderURL)
                }
            }
        } catch {
            NSApp.presentError(error)
        }
    }

    @objc func syncZoomToAll(_ sender: Any?) {
        guard let sourceController = activeEditorController() else { return }
        let targetFontSize = sourceController.currentFontSize
        windows.filter { $0 !== sourceController }.forEach { $0.applyFontSize(targetFontSize) }
    }

    @objc func setReadOnlyForAll(_ sender: Any?) {
        allEditorControllers().forEach { $0.setReadOnly(true, notify: false) }
        rebuildTabState()
    }

    @objc func clearReadOnlyForAll(_ sender: Any?) {
        allEditorControllers().forEach { $0.setReadOnly(false, notify: false) }
        rebuildTabState()
    }

    @objc func copyAllFilenames(_ sender: Any?) {
        let names = allEditorControllers().compactMap { $0.sessionFileURL?.lastPathComponent }
        guard !names.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(names.joined(separator: "\n"), forType: .string)
    }

    @objc func copyAllFilePaths(_ sender: Any?) {
        let paths = allEditorControllers().compactMap { $0.sessionFileURL?.path }
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    @objc func locateCurrentFile(_ sender: Any?) {
        guard let fileURL = activeEditorController()?.sessionFileURL else { return }
        let folderURL = fileURL.deletingLastPathComponent()
        if fileBrowserPanel.window?.isVisible != true {
            do {
                let workspace = try WorkspaceDocument.folderWorkspace(from: folderURL)
                fileBrowserPanel.show(workspace: workspace, expandStateRoot: folderURL)
                fileBrowserPanel.startWatching(url: folderURL) { [weak self] in
                    guard let self else { return }
                    if let updated = try? WorkspaceDocument.folderWorkspace(from: folderURL) {
                        self.fileBrowserPanel.show(workspace: updated, expandStateRoot: folderURL)
                    }
                }
            } catch {
                NSApp.presentError(error)
                return
            }
        }
        fileBrowserPanel.locateFile(fileURL)
    }

    @objc func saveWorkspace(_ sender: Any?) {
        guard let workspace = workspaceStore.load() else { return }
        if let url = currentWorkspaceURL {
            try? workspace.write(to: url)
        } else {
            saveWorkspaceAs(sender)
        }
    }

    @objc func saveWorkspaceAs(_ sender: Any?) {
        guard let workspace = workspaceStore.load() else { return }
        let panel = NSSavePanel()
        panel.title = Localization.string(.workspaceSaveAs, default: "Save Workspace As...")
        panel.allowedContentTypes = [.init(filenameExtension: "nppworkspace") ?? .data]
        panel.nameFieldStringValue = "workspace.nppworkspace"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try workspace.write(to: url)
            currentWorkspaceURL = url
        } catch {
            NSApp.presentError(error)
        }
    }

    @objc func closeWorkspace(_ sender: Any?) {
        workspaceStore.clear()
        workspacePanel.clear()
        currentWorkspaceURL = nil
    }

    @objc func showPluginAdmin(_ sender: Any?) {
        pluginsPanel.show()
    }

    @objc func showShortcutMapper(_ sender: Any?) {
        shortcutMapperPanel.show()
    }

    /// Window > Open in New Instance: launches a separate app instance with
    /// the current file. The new instance runs with -nosession so the two
    /// instances do not fight over session state.
    @objc func openInNewInstance(_ sender: Any?) {
        launchNewInstanceWithActiveDocument(closeCurrentTab: false)
    }

    /// Window > Move to New Instance: Open in New Instance plus closing the
    /// document in this instance.
    @objc func moveToNewInstance(_ sender: Any?) {
        launchNewInstanceWithActiveDocument(closeCurrentTab: true)
    }

    private func launchNewInstanceWithActiveDocument(closeCurrentTab: Bool) {
        guard let controller = activeEditorController() else { return }
        launchInstance(for: controller, closeCurrentTab: closeCurrentTab, drop: nil)
    }

    private func launchInstance(for controller: EditorWindowController, closeCurrentTab: Bool, drop: NSPoint?) {
        guard let fileURL = controller.sessionFileURL, FileManager.default.isReadableFile(atPath: fileURL.path) else {
            NSSound.beep()
            return
        }
        if controller.hasUnsavedChanges {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = fileURL.lastPathComponent
            alert.informativeText = Localization.string(
                .windowNewInstanceUnsaved,
                default: "Save the document before opening it in a new instance."
            )
            alert.runModal()
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        var origin: NSPoint?
        if let drop, let visible = NSScreen.screens.first(where: { $0.frame.contains(drop) })?.visibleFrame,
           let size = editorWindowPresenter.window?.frame.size {
            let frame = NSRect(x: drop.x - size.width / 2, y: drop.y - size.height + 18,
                               width: size.width, height: size.height)
            origin = InstancePlacement.constrained(frame, to: visible).origin
        }
        configuration.arguments = InstancePlacement.arguments(file: fileURL, origin: origin)
        let identity = controller.tabIdentity
        NSWorkspace.shared.openApplication(
            at: Bundle.main.bundleURL,
            configuration: configuration
        ) { [weak self] _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = Localization.string(
                        .windowNewInstanceLaunchFailed,
                        default: "Could not launch a new instance."
                    )
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                    return
                }
                if closeCurrentTab, controller.sessionFileURL == fileURL,
                   !controller.hasUnsavedChanges, self.windows.contains(where: { $0 === controller }) {
                    self.closeTab(identity: identity)
                }
            }
        }
    }

    /// Settings > Validate shortcuts.xml...: pick a shortcuts.xml file and
    /// report structural and key-mapping issues found by the core validator.
    @objc func validateShortcutsXML(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.xml]
        panel.title = Localization.string(.appValidateShortcutsXML, default: "Validate shortcuts.xml...")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let report: ShortcutsXMLCodec.ValidationReport
        do {
            let data = try Data(contentsOf: url)
            report = ShortcutsXMLCodec.validate(data)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = url.lastPathComponent
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }

        let alert = NSAlert()
        alert.messageText = url.lastPathComponent
        if report.isValid {
            alert.alertStyle = .informational
            alert.informativeText = String(
                format: Localization.string(
                    .shortcutsXMLValidationPassed,
                    default: "Validation passed: %d shortcuts, no issues found."
                ),
                report.shortcutCount
            )
        } else {
            alert.alertStyle = .warning
            let header = String(
                format: Localization.string(
                    .shortcutsXMLValidationFailed,
                    default: "Validation found %d issue(s) in %d shortcuts:"
                ),
                report.issues.count,
                report.shortcutCount
            )
            let detail = report.issues.prefix(20).map(\.message).joined(separator: "\n")
            let truncated = report.issues.count > 20 ? "\n…" : ""
            alert.informativeText = header + "\n\n" + detail + truncated
        }
        alert.runModal()
    }

    /// Replaces the found-results list and brings the results panel forward
    /// (used by the Find dialog's "Find All ..." buttons).
    func publishFoundResults(_ matches: [FindInFilesMatch], purgeFirst: Bool = true) {
        findInFilesResultsStore.setResults(matches, purgeFirst: purgeFirst)
        showFoundResultsPanel()
    }

    func replaceInAllOpenDocuments(query: String, replacement: String, options: TextSearch.Options) -> Int {
        var totalCount = 0
        for controller in windows {
            totalCount += controller.performReplaceAll(query: query, replacement: replacement, options: options)
        }
        return totalCount
    }

    @objc func openPluginsFolder(_ sender: Any?) {
        guard let dir = PluginCatalog.userPluginDirectory() else { return }
        // Create the directory if it doesn't exist
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc func importPlugin(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = Localization.string(.pluginsImportTitle, default: "Select Plugin Directory")
        panel.prompt = Localization.string(.pluginsImportButton, default: "Import")
        panel.message = Localization.string(.pluginsImportMessage, default: "Select a folder containing notepad-mac-plugin.json")
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.pluginsPanel.importPlugin(from: url)
        }
    }

    @objc func showUserDefinedLanguages(_ sender: Any?) {
        userDefinedLanguagePanel.show()
    }

    @objc func openUDLDirectory(_ sender: Any?) {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
        let udlDir = appSupport.appending(path: "NotepadMac/userDefinedLanguages")
        try? fm.createDirectory(at: udlDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(udlDir)
    }

    @objc func showMD5Generator(_ sender: Any?) {
        showHashGenerator(.md5)
    }

    @objc func showSHA1Generator(_ sender: Any?) {
        showHashGenerator(.sha1)
    }

    @objc func showSHA256Generator(_ sender: Any?) {
        showHashGenerator(.sha256)
    }

    @objc func showSHA512Generator(_ sender: Any?) {
        showHashGenerator(.sha512)
    }

    @objc func generateMD5FromFiles(_ sender: Any?) {
        generateHashFromFiles(.md5)
    }

    @objc func generateSHA1FromFiles(_ sender: Any?) {
        generateHashFromFiles(.sha1)
    }

    @objc func generateSHA256FromFiles(_ sender: Any?) {
        generateHashFromFiles(.sha256)
    }

    @objc func generateSHA512FromFiles(_ sender: Any?) {
        generateHashFromFiles(.sha512)
    }

    @objc func showRunCommandPanel(_ sender: Any?) {
        let controller = activeEditorController()
        runCommandPanel.show(
            documentURL: controller?.sessionFileURL,
            variableContext: controller?.runCommandVariableContext
        )
    }

    @objc func executeSavedRunCommand(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let command = item.representedObject as? SavedRunCommand else { return }
        let editorController = activeEditorController()
        let ctx = editorController?.runCommandVariableContext
        let docURL = editorController?.sessionFileURL
        let environment = buildRunEnvironment(for: docURL)
        Task { @MainActor in
            let expandedLine = ctx.map {
                RunCommandSupport.expandVariables(in: command.commandLine, context: $0)
            } ?? command.commandLine
            do {
                let plan = try RunCommandSupport.plan(
                    commandLine: expandedLine,
                    documentURL: docURL,
                    environment: environment
                )
                _ = try await RunCommandSupport.execute(plan, environment: environment)
            } catch {
                NSApp.presentError(error)
            }
        }
    }

    private func buildRunEnvironment(for documentURL: URL?) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if let url = documentURL, url.isFileURL {
            env["NOTEPAD_MAC_DOCUMENT_PATH"] = url.path
            env["NOTEPAD_MAC_DOCUMENT_DIRECTORY"] = url.deletingLastPathComponent().path
            env["NOTEPAD_MAC_DOCUMENT_NAME"] = url.lastPathComponent
        }
        return env
    }

    private func refreshRunMenu() {
        AppMenu.refreshRunMenu(
            delegate: self,
            savedCommands: savedRunCommandStore.load()
        )
    }

    func refreshMacroMenu() {
        // Macros are stored per-editor; gather from the active editor's macroStore
        let macros: [MacroRecording]
        if let editor = activeEditorController() {
            macros = editor.namedMacros()
        } else {
            macros = []
        }
        AppMenu.refreshMacroMenu(
            delegate: self,
            namedMacros: macros,
            shortcuts: macroShortcutStore.load()
        )
    }

    @objc func playNamedMacroFromMenu(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let macroName = item.representedObject as? String,
              let editor = activeEditorController() else { return }
        editor.playNamedMacroByName(macroName)
    }

    private func printCommandLineHelp() {
        print(HelpSupport.commandLineArgumentsText(appName: "NotepadMac"))
    }

    @objc func showCommandLineArguments(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = Localization.string(.helpCommandLinePanelTitle, default: "Command Line Arguments")
        alert.informativeText = HelpSupport.commandLineArgumentsText(appName: "NotepadMac")
        alert.addButton(withTitle: Localization.string(.alertOK, default: "OK"))
        alert.runModal()
    }

    @objc func openHomePage(_ sender: Any?) {
        NSWorkspace.shared.open(HelpSupport.url(for: .home))
    }

    @objc func openProjectPage(_ sender: Any?) {
        NSWorkspace.shared.open(HelpSupport.url(for: .projectPage))
    }

    @objc func openOnlineUserManual(_ sender: Any?) {
        NSWorkspace.shared.open(HelpSupport.url(for: .userManual))
    }

    @objc func openForum(_ sender: Any?) {
        NSWorkspace.shared.open(HelpSupport.url(for: .forum))
    }

    @objc func openDownloadsPage(_ sender: Any?) {
        NSWorkspace.shared.open(HelpSupport.url(for: .downloads))
    }

    // MARK: - Update channel (GitHub Releases)

    private var updateRepositorySlug: String? {
        if let override = UserDefaults.standard.string(
            forKey: UpdateChecker.repositoryOverrideDefaultsKey
        ), !override.trimmingCharacters(in: .whitespaces).isEmpty {
            return override
        }
        if let fromInfo = Bundle.main.object(
            forInfoDictionaryKey: UpdateChecker.defaultRepositorySlugInfoKey
        ) as? String, !fromInfo.trimmingCharacters(in: .whitespaces).isEmpty {
            return fromInfo
        }
        return "RuyimgByCN/Notepad-macOS"
    }

    @objc func checkForUpdates(_ sender: Any?) {
        guard let slug = updateRepositorySlug,
              let feedURL = UpdateChecker.releasesAPIURL(repositorySlug: slug)
        else {
            // No release channel configured yet: explain and offer the
            // downloads page, matching the documented interim behavior.
            let alert = NSAlert()
            alert.messageText = Localization.string(
                .helpUpdateNoChannelTitle, default: "No update channel configured")
            alert.informativeText = Localization.string(
                .helpUpdateNoChannelBody,
                default: "This build has no release feed yet. You can open the Notepad Mac downloads page instead.")
            alert.addButton(withTitle: Localization.string(
                .helpUpdateOpenDownloads, default: "Open Downloads Page"))
            alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))
            if alert.runModal() == .alertFirstButtonReturn {
                openDownloadsPage(sender)
            }
            return
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        if let proxyDictionary = UpdaterProxyStore().load().connectionProxyDictionary {
            configuration.connectionProxyDictionary = proxyDictionary
        }
        let session = URLSession(configuration: configuration)
        var request = URLRequest(url: feedURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        let currentVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

        let task = session.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                self?.presentUpdateCheckResult(
                    currentVersion: currentVersion,
                    data: data,
                    response: response,
                    error: error
                )
            }
        }
        task.resume()
    }

    private func presentUpdateCheckResult(
        currentVersion: String,
        data: Data?,
        response: URLResponse?,
        error: Error?
    ) {
        let alert = NSAlert()
        if let error {
            alert.alertStyle = .warning
            alert.messageText = Localization.string(
                .helpUpdateCheckFailedTitle, default: "Update check failed")
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }
        if let http = response as? HTTPURLResponse, http.statusCode == 404 {
            alert.messageText = Localization.string(
                .helpUpdateNoReleasesTitle, default: "No releases published")
            alert.informativeText = Localization.string(
                .helpUpdateNoReleasesBody,
                default: "The configured repository has no published releases yet.")
            alert.runModal()
            return
        }
        guard let data, let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            alert.alertStyle = .warning
            alert.messageText = Localization.string(
                .helpUpdateCheckFailedTitle, default: "Update check failed")
            alert.informativeText = Localization.string(
                .helpUpdateUnexpectedResponse, default: "The update feed returned an unexpected response.")
            alert.runModal()
            return
        }
        do {
            let releases = try UpdateChecker.decodeReleases(from: data)
            switch try UpdateChecker.evaluate(currentVersion: currentVersion, releases: releases) {
            case .upToDate:
                alert.messageText = Localization.string(
                    .helpUpdateUpToDateTitle, default: "You're up to date")
                alert.informativeText = String(
                    format: Localization.string(
                        .helpUpdateUpToDateBody, default: "Version %@ is the latest published release."),
                    currentVersion
                )
                alert.runModal()
            case .noPublishedReleases:
                alert.messageText = Localization.string(
                    .helpUpdateNoReleasesTitle, default: "No releases published")
                alert.informativeText = Localization.string(
                    .helpUpdateNoReleasesBody,
                    default: "The configured repository has no published releases yet.")
                alert.runModal()
            case .updateAvailable(let release):
                alert.messageText = Localization.string(
                    .helpUpdateAvailableTitle, default: "Update available")
                alert.informativeText = String(
                    format: Localization.string(
                        .helpUpdateAvailableBody,
                        default: "Version %@ is available (you have %@)."),
                    release.tagName,
                    currentVersion
                )
                alert.addButton(withTitle: Localization.string(
                    .helpUpdateDownload, default: "Download"))
                alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))
                if alert.runModal() == .alertFirstButtonReturn,
                   let target = release.dmgAssetURL ?? release.htmlURL {
                    NSWorkspace.shared.open(target)
                }
            }
        } catch {
            alert.alertStyle = .warning
            alert.messageText = Localization.string(
                .helpUpdateCheckFailedTitle, default: "Update check failed")
            alert.informativeText = Localization.string(
                .helpUpdateUnexpectedResponse, default: "The update feed returned an unexpected response.")
            alert.runModal()
        }
    }

    @objc func setUpdaterProxy(_ sender: Any?) {
        let store = UpdaterProxyStore()
        let current = store.load()

        let alert = NSAlert()
        alert.messageText = Localization.string(
            .helpSetUpdaterProxyTitle, default: "Set Updater Proxy")
        alert.informativeText = Localization.string(
            .helpSetUpdaterProxyBody,
            default: "The proxy is used only for update checks.")

        let container = NSStackView(frame: NSRect(x: 0, y: 0, width: 280, height: 80))
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 8

        let enabledCheckbox = NSButton(
            checkboxWithTitle: Localization.string(
                .helpSetUpdaterProxyEnable, default: "Use a proxy for update checks"),
            target: nil,
            action: nil
        )
        enabledCheckbox.state = current.isEnabled ? .on : .off

        let hostField = NSTextField(string: current.host)
        hostField.placeholderString = Localization.string(
            .helpSetUpdaterProxyHostPlaceholder, default: "Proxy host (e.g. 127.0.0.1)")
        hostField.frame = NSRect(x: 0, y: 0, width: 280, height: 24)

        let portField = NSTextField(string: String(current.port))
        portField.placeholderString = Localization.string(
            .helpSetUpdaterProxyPortPlaceholder, default: "Port")
        portField.frame = NSRect(x: 0, y: 0, width: 280, height: 24)

        container.addArrangedSubview(enabledCheckbox)
        container.addArrangedSubview(hostField)
        container.addArrangedSubview(portField)
        hostField.widthAnchor.constraint(equalToConstant: 280).isActive = true
        portField.widthAnchor.constraint(equalToConstant: 280).isActive = true
        alert.accessoryView = container

        alert.addButton(withTitle: Localization.string(.alertOK, default: "OK"))
        alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let settings = UpdaterProxySettings(
            isEnabled: enabledCheckbox.state == .on,
            host: hostField.stringValue.trimmingCharacters(in: .whitespaces),
            port: Int(portField.stringValue.trimmingCharacters(in: .whitespaces)) ?? current.port
        )
        store.save(settings)
    }

    @objc func showDebugInfo(_ sender: Any?) {
        let active = activeEditorController()
        let _ = preferencesStore.load()
        let debugText = HelpSupport.debugInfoText(
            documentName: active?.windowListSortName ?? Localization.string(.editorUntitledDocumentName, default: "Untitled"),
            documentPath: active?.sessionFileURL?.path,
            editorBackend: active?.editorBackendDisplayName ?? "Unknown",
            supportsFolding: active?.supportsToolbarFoldingCommands ?? false,
            documentEncoding: active?.encodingDisplayName,
            documentLineEnding: active?.lineEndingDisplayName,
            documentLanguage: active?.languageDisplayName,
            activePluginCount: 0,
            savedCommandCount: savedRunCommandStore.load().count,
            namedMacroCount: active?.namedMacros().count ?? 0,
            currentTheme: active?.currentThemeName,
            scintillaVersion: active?.scintillaVersion,
            lexillaVersion: active?.lexillaVersion,
            preferencesPath: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("NotepadMac/preferences.json").path
        )
        let alert = NSAlert()
        alert.messageText = Localization.string(.helpDebugInfoPanelTitle, default: "Debug Info")
        alert.informativeText = debugText
        alert.addButton(withTitle: Localization.string(.helpDebugInfoCopy, default: "Copy to Clipboard"))
        alert.addButton(withTitle: Localization.string(.alertOK, default: "OK"))
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(debugText, forType: .string)
        }
    }

    @objc func showAbout(_ sender: Any?) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
        let alert = NSAlert()
        alert.messageText = Localization.string(.helpAbout, default: "About Notepad Mac")
        alert.informativeText = HelpSupport.aboutText(
            appName: "Notepad Mac",
            version: version,
            subtitle: Localization.string(.helpAboutSubtitle, default: "Native macOS prototype"),
            buildDate: Bundle.main.object(forInfoDictionaryKey: "NotepadMacBuildDate") as? String
        )
        alert.addButton(withTitle: Localization.string(.alertOK, default: "OK"))
        alert.runModal()
    }

    @objc func copyAllDocumentNames(_ sender: Any?) {
        let names = orderedWindows().map { $0.windowListSortName }
        guard !names.isEmpty else {
            return
        }
        copyToPasteboard(names.joined(separator: "\n"))
    }

    @objc func copyAllDocumentPaths(_ sender: Any?) {
        let paths = orderedWindows().compactMap { $0.sessionFileURL?.path }
        guard !paths.isEmpty else {
            return
        }
        copyToPasteboard(paths.joined(separator: "\n"))
    }

    @objc func activateWindowFromList(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let controller = item.representedObject as? EditorWindowController
        else {
            return
        }
        activate(controller)
    }

    // MARK: - Tab Navigation

    @objc func activateNextTab(_ sender: Any?) {
        let ordered = orderedWindows()
        guard ordered.count > 1, let active = activeEditorController() else { return }
        guard let index = ordered.firstIndex(where: { $0 === active }) else { return }
        let nextIndex = (index + 1) % ordered.count
        activate(ordered[nextIndex])
    }

    @objc func activatePreviousTab(_ sender: Any?) {
        let ordered = orderedWindows()
        guard ordered.count > 1, let active = activeEditorController() else { return }
        guard let index = ordered.firstIndex(where: { $0 === active }) else { return }
        let prevIndex = (index - 1 + ordered.count) % ordered.count
        activate(ordered[prevIndex])
    }

    @objc func activateTabByIndex(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let index = item.representedObject as? Int
        else { return }
        let ordered = orderedWindows()
        guard index < ordered.count else { return }
        activate(ordered[index])
    }

    @objc func activateFirstTab(_ sender: Any?) {
        let ordered = orderedWindows()
        guard !ordered.isEmpty else { return }
        activate(ordered[0])
    }

    @objc func activateLastTab(_ sender: Any?) {
        let ordered = orderedWindows()
        guard !ordered.isEmpty else { return }
        activate(ordered[ordered.count - 1])
    }

    // MARK: - Tab Reorder

    @objc func moveTabForward(_ sender: Any?) {
        moveTab(by: 1)
    }

    @objc func moveTabBackward(_ sender: Any?) {
        moveTab(by: -1)
    }

    @objc func moveTabToStart(_ sender: Any?) {
        moveActiveTabToEdge(start: true)
    }

    @objc func moveTabToEnd(_ sender: Any?) {
        moveActiveTabToEdge(start: false)
    }

    private func moveActiveTabToEdge(start: Bool) {
        guard let active = activeEditorController() else { return }
        reorderWindow(active, to: start ? 0 : windows.count - 1, toGroupEdge: true)
    }

    private func moveTab(by offset: Int) {
        guard let active = activeEditorController(),
              let index = orderedWindows().firstIndex(where: { $0 === active }) else { return }
        reorderWindow(active, to: index + offset)
    }

    private func reorderWindow(_ controller: EditorWindowController, to target: Int, toGroupEdge: Bool = false) {
        var ordered = orderedWindows()
        guard let source = ordered.firstIndex(where: { $0 === controller }) else { return }
        let state = EditorTabState(items: ordered.map(\.tabItem))
        guard let destination = state.moveDestination(from: source, toward: target, toGroupEdge: toGroupEdge) else { return }
        ordered.remove(at: source)
        ordered.insert(controller, at: destination)
        windows = ordered
        windowSortMode = .none
        rebuildTabState()
    }

    // MARK: - Print Now

    @objc func printNow(_ sender: Any?) {
        guard let activeController = activeEditorController() else { return }
        activeController.printNow()
    }

    @objc func toggleWindowTabPin(_ sender: Any?) {
        guard let activeController = activeEditorController() else {
            return
        }

        activeController.isPinnedToTab = !activeController.isPinnedToTab
        rebuildTabState(activeIdentity: activeController.tabIdentity)
    }

    @objc func setWindowSort(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let mode = AppMenu.WindowSortMode(rawValue: item.tag)
        else {
            return
        }

        windowSortMode = mode
        rebuildTabState(activeIdentity: activeEditorController()?.tabIdentity)
    }

    @objc func setWindowTabColor(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let activeController = activeEditorController()
        else {
            return
        }

        activeController.tabColorIndex = item.tag == 0 ? nil : item.tag
        rebuildTabState(activeIdentity: activeController.tabIdentity)
    }

    @objc func selectTheme(_ sender: Any?) {
        guard let item = sender as? NSMenuItem else { return }
        let currentDark = themePreferencesStore.load().darkModeThemeName

        if let themeName = item.representedObject as? String,
           let theme = themeCatalog.theme(named: themeName),
           let catalog = try? themeCatalog.loadStyleCatalog(for: theme) {
            themePreferencesStore.save(ThemePreferences(selectedThemeName: theme.name, darkModeThemeName: currentDark))
            applyStyleCatalog(catalog)
        } else {
            themePreferencesStore.save(ThemePreferences(selectedThemeName: nil, darkModeThemeName: currentDark))
            applyStyleCatalog(.loadDefault())
        }

        AppMenu.refreshThemes(themeCatalog: themeCatalog, selectedThemeName: selectedThemeName)
    }

    @objc func setCurrentThemeAsDarkMode(_ sender: Any?) {
        let current = themePreferencesStore.load()
        themePreferencesStore.save(ThemePreferences(
            selectedThemeName: current.selectedThemeName,
            darkModeThemeName: current.selectedThemeName
        ))
        let name = current.selectedThemeName ?? "Default Style"
        AppMenu.refreshThemes(themeCatalog: themeCatalog, selectedThemeName: selectedThemeName)
        // Notify user
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isDark { loadThemeResources() }
        _ = name  // suppress unused warning
    }

    @objc func clearDarkModeTheme(_ sender: Any?) {
        let current = themePreferencesStore.load()
        themePreferencesStore.save(ThemePreferences(selectedThemeName: current.selectedThemeName, darkModeThemeName: nil))
        AppMenu.refreshThemes(themeCatalog: themeCatalog, selectedThemeName: selectedThemeName)
    }

    private func show(_ controller: EditorWindowController) {
        show(controller, persistSession: true)
    }

    private func show(_ controller: EditorWindowController, persistSession: Bool) {
        controller.onRequestPresentation = { [weak self, weak controller] in
            guard let controller else { return }
            self?.activate(controller)
        }
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            let wasVisible = controller.window?.isVisible == true
            self.windows.removeAll { $0 === controller }
            self.removeMRU(controller)
            self.rebuildTabState()
            self.saveSession()
            self.rememberClosedDocument(controller)
            self.consumeCloseCompletions(for: controller)
            // If this tab's window was the visible one, show the next tab or open a new document.
            if wasVisible && !self.applicationIsTerminating {
                let activeId = self.tabState.activeIdentity
                let next = self.windows.first { $0.tabIdentity == activeId } ?? self.windows.first
                if let next {
                    self.activate(next)
                } else {
                    // Last tab closed
                    if self.preferencesStore.load().tabbarExitOnLastTab {
                        NSApp.terminate(nil)
                    } else {
                        // Keep the shared window usable after closing its last document.
                        self.newDocument(nil)
                    }
                    // Note: red X / ⌘W / toolbar close no longer reach here —
                    // windowShouldClose intercepts them and terminates the app.
                }
            }
            self.editorWindowPresenter.remove(controller)
            controller.isClosingSingleTab = false
        }
        controller.onContentChange = { [weak self] in
            self?.scheduleSnapshotSave()
        }
        controller.onDirtyStateChange = { [weak self] in
            // Refresh saved/unsaved tab icons as soon as the flag flips;
            // keep the currently active tab selection unchanged.
            self?.rebuildTabState()
        }
        controller.onSessionStateChange = { [weak self] in
            self?.saveSession()
        }
        controller.onDocumentStatusChange = { [weak self] in
            self?.rebuildTabState()
        }
        controller.onActivate = { [weak self, weak controller] in
            guard let controller else { return }
            self?.rebuildTabState(activeIdentity: controller.tabIdentity)
        }
        controller.onTabPeek = { [weak self] identity, screenRect in
            guard let self else { return }
            guard let identity, let target = self.windows.first(where: { $0.tabIdentity == identity }),
                  target !== self.activeEditorController()
            else {
                self.documentPeeker.hide()
                return
            }
            self.documentPeeker.show(
                title: target.windowListSortName,
                previewText: DocumentPeekerController.previewExcerpt(from: target.editorSurface.text),
                near: screenRect
            )
        }
        controller.onTabSelect = { [weak self] identity in
            self?.activateTab(identity: identity)
        }
        controller.onTabClose = { [weak self] identity in
            self?.closeTab(identity: identity)
        }
        controller.onTabContextAction = { [weak self] identity, action in
            self?.handleTabContextAction(identity: identity, action: action)
        }
        controller.onNewDocument = { [weak self] in
            DispatchQueue.main.async { self?.newDocument(nil) }
        }
        controller.onDropTabOutsideWindow = { [weak self] identity, point in
            guard let self, let target = self.windows.first(where: { $0.tabIdentity == identity }),
                  !target.isPinnedToTab else { return }
            self.launchInstance(for: target, closeCurrentTab: true, drop: point)
        }
        controller.onReorderTab = { [weak self] identity, targetIndex in
            guard let self else { return }
            let ordered = self.orderedWindows()
            guard let target = ordered.first(where: { $0.tabIdentity == identity }) else { return }
            self.reorderWindow(target, to: targetIndex)
        }

        controller.applyTabContextMenuSpec(tabContextMenuSpec)
        controller.applyEditorContextMenuSpec(editorContextMenuSpec)
        windows.append(controller)
        rebuildTabState()
        // Switch the shared presentation window to this document.
        activate(controller)

        if persistSession {
            saveSession()
        }
    }

    private func existingController(for url: URL) -> EditorWindowController? {
        let standardizedURL = url.standardizedFileURL
        return windows.first { $0.sessionFileURL == standardizedURL }
    }

    /// View > Move to Other View: parks the active document into the
    /// neighboring tab's window as a second pane (upstream dual-view
    /// semantics mapped onto the shared-tab-strip window model). Invoking
    /// it again from the host window moves the document back out.
    @objc func moveToOtherView(_ sender: Any?) {
        guard let current = activeEditorController() else {
            NSSound.beep()
            return
        }
        // Host window: collapse the pane and reopen the parked document.
        if current.hostedController != nil {
            let released = current.releaseHostedDocument(reactivateReleased: true)
            rebuildTabState()
            if let released { activate(released) }
            return
        }
        let ordered = orderedWindows()
        guard ordered.count >= 2,
              let currentIndex = ordered.firstIndex(where: { $0 === current })
        else {
            NSSound.beep()
            return
        }
        // Prefer the previous tab as host, then the next, skipping windows
        // already involved in a clone or hosted pane.
        let eligible: (EditorWindowController) -> Bool = {
            $0 !== current && $0.hostingController == nil && !$0.secondPaneExists
        }
        let before = ordered[..<currentIndex].reversed().first(where: eligible)
        let after = ordered[(currentIndex + 1)...].first(where: eligible)
        guard let host = before ?? after else {
            NSSound.beep()
            return
        }
        guard host.hostDocumentInOtherView(from: current) else {
            NSSound.beep()
            return
        }
        activate(host)
        host.focusHostedPane()
        rebuildTabState()
    }

    private func activate(_ controller: EditorWindowController) {
        // A parked document lives in its host window's second pane.
        if let host = controller.hostingController {
            activate(host)
            host.focusHostedPane()
            return
        }
        editorWindowPresenter.present(controller)
        guard editorWindowPresenter.activeController === controller else { return }
        trackMRU(controller)
        rebuildTabState(activeIdentity: controller.tabIdentity)
    }

    private func activateTab(identity: EditorTabIdentity) {
        guard let controller = windows.first(where: { $0.tabIdentity == identity }) else { return }
        activate(controller)
    }

    private func closeTab(identity: EditorTabIdentity) {
        guard let controller = windows.first(where: { $0.tabIdentity == identity }) else { return }
        guard controller.hasUnsavedChanges else {
            closeTabForcibly(controller)
            return
        }

        activate(controller)
        let title = controller.tabItem.title
        let alert = NSAlert()
        alert.messageText = String(
            format: Localization.string(.fileCloseUnsavedChangesTitle, default: "Save \"%@\"?"),
            title
        )
        alert.informativeText = Self.quitUnsavedChangesInformativeText(documentTitle: title)
        alert.addButton(withTitle: Localization.string(.fileSave, default: "Save"))
        alert.addButton(withTitle: Localization.string(.alertDontSave, default: "Don't Save"))
        alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))

        guard let window = controller.window ?? controller.hostingController?.window else { return }
        alert.beginSheetModal(for: window) { [weak self, weak controller] response in
            guard let self, let controller else { return }
            switch Self.tabCloseDecision(for: response) {
            case .save:
                controller.saveDocument { saved in
                    if saved {
                        DispatchQueue.main.async { self.closeTabForcibly(controller) }
                    }
                }
            case .discard:
                DispatchQueue.main.async { self.closeTabForcibly(controller) }
            case .cancel:
                break
            }
        }
    }

    static func tabCloseDecision(for response: NSApplication.ModalResponse) -> TabCloseDecision {
        switch response {
        case .alertFirstButtonReturn: .save
        case .alertSecondButtonReturn: .discard
        default: .cancel
        }
    }

    private func closeTabForcibly(_ controller: EditorWindowController) {
        guard windows.contains(where: { $0 === controller }) else { return }
        controller.isClosingSingleTab = true
        controller.closeDocumentTab()
    }

    private func handleTabContextAction(identity: EditorTabIdentity, action: TabContextAction) {
        let ordered = orderedWindows()
        guard let targetController = ordered.first(where: { $0.tabIdentity == identity }) else { return }
        let targetIndex = ordered.firstIndex(where: { $0 === targetController }) ?? 0

        switch action {
        case .closeOthers:
            closeDocumentControllers(ordered.filter { $0 !== targetController })
        case .closeAllButPinned:
            closeDocumentControllers(ordered.filter { $0 !== targetController && !$0.isPinnedToTab })
        case .closeUnchanged:
            closeDocumentControllers(ordered.filter { !$0.tabItem.isDirty })
        case .closeToLeft:
            closeDocumentControllers(Array(ordered[..<targetIndex]))
        case .closeToRight:
            closeDocumentControllers(Array(ordered[ordered.index(after: targetIndex)...]))
        case .copyFilename:
            if case .file(let url) = identity {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.lastPathComponent, forType: .string)
            }
        case .copyFullPath:
            if case .file(let url) = identity {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
        case .openContainingFolder:
            if case .file(let url) = identity {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case .togglePin:
            targetController.isPinnedToTab.toggle()
            rebuildTabState()
        case .setColor(let colorIndex):
            targetController.tabColorIndex = colorIndex
            rebuildTabState()
        case .moveToStart:
            reorderWindow(targetController, to: 0, toGroupEdge: true)
        case .moveToEnd:
            reorderWindow(targetController, to: ordered.count - 1, toGroupEdge: true)
        case .moveForward:
            reorderWindow(targetController, to: targetIndex + 1)
        case .moveBackward:
            reorderWindow(targetController, to: targetIndex - 1)
        case .copyDirectoryPath:
            if case .file(let url) = identity {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.deletingLastPathComponent().path, forType: .string)
            }
        case .openContainingFolderInTerminal:
            if case .file(let url) = identity {
                let dir = url.deletingLastPathComponent()
                let script = "tell application \"Terminal\" to do script \"cd \\\"\(dir.path)\\\"\" activate"
                NSAppleScript(source: script)?.executeAndReturnError(nil)
            }
        case .save:
            activate(targetController)
            targetController.saveDocument(nil)
        case .saveAs:
            activate(targetController)
            targetController.saveDocumentAs(nil)
        case .rename:
            activate(targetController)
            targetController.renameDocument(nil)
        case .moveToTrash:
            activate(targetController)
            targetController.moveToTrash(nil)
        case .reload:
            activate(targetController)
            targetController.reloadFromDisk(nil)
        case .print:
            activate(targetController)
            targetController.printDocument(nil)
        case .toggleReadOnly:
            activate(targetController)
            targetController.setReadOnly(!targetController.editorSurface.isReadOnly)
        case .selectLeftCompareFile:
            selectLeftCompareFile(from: targetController)
        case .selectRightCompareFile:
            selectRightCompareFile(from: targetController)
        }
    }

    private func rebuildTabState(activeIdentity: EditorTabIdentity? = nil) {
        let orderedWindows = orderedWindows()
        let resolvedActive = activeIdentity ?? activeEditorController()?.tabIdentity
        tabState = EditorTabState(
            items: orderedWindows.map(\.tabItem),
            activeIdentity: resolvedActive
        )

        // Push updated tab state to all window tab bars
        for controller in windows {
            controller.updateTabBar(tabState)
        }

        refreshDocumentListPanel(windows: orderedWindows, activeIdentity: tabState.activeIdentity)
        tabSwitcher.refreshVisibleStatuses { item in
            (item.representedObject as? EditorWindowController)?.documentStatus ?? item.status
        }
        refreshWindowsDialog()

        AppMenu.refreshWindowMenu(
            windows: orderedWindows,
            activeIdentity: resolvedActive,
            sortMode: windowSortMode
        )
    }

    func orderedWindows() -> [EditorWindowController] {
        switch windowSortMode {
        case .none:
            return windows
        case .nameAsc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortName)
        case .nameDesc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortName, ascending: false)
        case .pathAsc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortPath)
        case .pathDesc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortPath, ascending: false)
        case .typeAsc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortType)
        case .typeDesc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortType, ascending: false)
        case .sizeAsc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortSize)
        case .sizeDesc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortSize, ascending: false)
        case .dateAsc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortDate)
        case .dateDesc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortDate, ascending: false)
        case .contentLengthAsc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortContentLength)
        case .contentLengthDesc:
            return orderedWindows(pinned: windows.filter(\.isPinnedToTab), unpinned: windows.filter { !$0.isPinnedToTab }, sortKey: \.windowListSortContentLength, ascending: false)
        }
    }

    private func orderedWindows<T: Comparable>(
        pinned: [EditorWindowController],
        unpinned: [EditorWindowController],
        sortKey: KeyPath<EditorWindowController, T>,
        ascending: Bool = true
    ) -> [EditorWindowController] {
        func sortedWindows(_ list: [EditorWindowController]) -> [EditorWindowController] {
            list.enumerated().sorted { lhs, rhs in
                let lhsValue = lhs.element[keyPath: sortKey]
                let rhsValue = rhs.element[keyPath: sortKey]
                if lhsValue != rhsValue {
                    return ascending ? lhsValue < rhsValue : lhsValue > rhsValue
                }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }

        return sortedWindows(pinned) + sortedWindows(unpinned)
    }

    // String-based sort using localized comparison
    private func orderedWindows(
        pinned: [EditorWindowController],
        unpinned: [EditorWindowController],
        sortKey: KeyPath<EditorWindowController, String>,
        ascending: Bool = true
    ) -> [EditorWindowController] {
        func sortedWindows(_ list: [EditorWindowController]) -> [EditorWindowController] {
            list.enumerated().sorted { lhs, rhs in
                let lhsValue = lhs.element[keyPath: sortKey]
                let rhsValue = rhs.element[keyPath: sortKey]
                let order = lhsValue.localizedCaseInsensitiveCompare(rhsValue)
                if order != .orderedSame {
                    return ascending ? order == .orderedAscending : order == .orderedDescending
                }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }

        return sortedWindows(pinned) + sortedWindows(unpinned)
    }

    private func currentDocumentListItems(
        windows: [EditorWindowController], activeIdentity: EditorTabIdentity?
    ) -> [DocumentListItem] {
        let activeIdentity = activeIdentity?.normalized
        let unsavedFallback = Localization.string(.documentListUnsaved, default: "Unsaved document")

        return windows.map { controller in
            DocumentListItem(
                title: controller.windowListTitle,
                detail: DocumentListItem.detailText(
                    forPath: controller.sessionFileURL?.path,
                    unsavedFallback: unsavedFallback
                ),
                isActive: controller.tabIdentity.normalized == activeIdentity,
                isDirty: controller.hasUnsavedChanges,
                isPinned: controller.isPinnedToTab,
                status: controller.documentStatus,
                representedObject: controller
            )
        }
    }

    private func refreshWindowsDialog() {
        guard windowsDialog.window?.isVisible == true else { return }
        windowsDialog.update(items: currentWindowsDialogItems())
    }

    private func refreshDocumentListPanel(
        windows: [EditorWindowController], activeIdentity: EditorTabIdentity?
    ) {
        guard documentListPanel.window?.isVisible == true else { return }
        documentListPanel.update(items: currentDocumentListItems(windows: windows, activeIdentity: activeIdentity))
    }

    private func handleDocumentListAction(item: DocumentListItem, action: DocumentListAction) {
        guard let controller = item.representedObject as? EditorWindowController else { return }
        switch action {
        case .activate:
            activate(controller)
        case .close:
            // Closing from the document list targets a single tab.
            closeTab(identity: controller.tabIdentity)
        case .closeOthers:
            closeDocumentControllers(windows.filter { $0 !== controller })
        case .save:
            controller.saveDocument(nil)
        case .copyFilename:
            if let url = controller.sessionFileURL {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.lastPathComponent, forType: .string)
            }
        case .copyPath:
            if let url = controller.sessionFileURL {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
        case .togglePin:
            controller.isPinnedToTab.toggle()
            rebuildTabState()
        case .closeSelected, .saveSelected:
            break // handled by onMultiAction
        }
    }

    private func handleDocumentListMultiAction(items: [DocumentListItem], action: DocumentListAction) {
        let controllers = items.compactMap { $0.representedObject as? EditorWindowController }
        switch action {
        case .closeSelected:
            closeDocumentControllers(controllers)
        case .saveSelected:
            controllers.forEach { $0.saveDocument(nil) }
        default:
            break
        }
    }

    private func applyAppPreferences(_ preferences: AppPreferences) {
        let currentLocalizationFileName = Localization.currentLocalizationFileName

        if currentLocalizationFileName != preferences.localizationFileName {
            Localization.apply(localizationFileName: preferences.localizationFileName)
            AppMenu.install(
                delegate: self,
                catalog: languageCatalog,
                themeCatalog: themeCatalog,
                selectedThemeName: themePreferencesStore.load().selectedThemeName
            )
            windows.forEach { $0.refreshLocalization() }
        }

        windows.forEach { $0.applyPreferences(preferences) }
        applyAppearanceMode(preferences.appearanceMode)
        refreshRecentFilesMenu()
        AppMenu.refreshLanguages(catalog: languageCatalog, compact: preferences.langMenuCompact)
    }

    private func applyAppearanceMode(_ mode: Int) {
        switch mode {
        case 1:
            NSApp.appearance = NSAppearance(named: .aqua)
        case 2:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        default:
            NSApp.appearance = nil // follow system
        }
    }

    private func refreshRecentFilesMenu() {
        let prefs = preferencesStore.load()
        AppMenu.refreshRecentFiles(
            maxCount: prefs.recentFilesMaxCount,
            showFullPath: prefs.recentFilesShowFullPath,
            customDisplayLength: prefs.recentFilesCustomDisplayLength,
            inSubmenu: prefs.recentFilesInSubmenu
        )
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func showHashGenerator(_ algorithm: HashAlgorithm) {
        hashTextPanel.show(algorithm: algorithm)
    }

    private func generateHashFromFiles(_ algorithm: HashAlgorithm) {
        let panel = NSOpenPanel()
        panel.title = String(
            format: Localization.string(.toolsHashGenerateFromFilesTitleFormat, default: "Generate %@ digest from files"),
            locale: Locale.current,
            algorithm.displayName
        )
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        do {
            let report = try HashToolSupport.fileDigestReport(for: panel.urls, using: algorithm)
            showHashFileReport(report, algorithm: algorithm)
        } catch {
            NSApp.presentError(error)
        }
    }

    private func showHashFileReport(_ report: String, algorithm: HashAlgorithm) {
        let alert = NSAlert()
        alert.messageText = String(
            format: Localization.string(.toolsHashGenerateFromFilesTitleFormat, default: "Generate %@ digest from files"),
            locale: Locale.current,
            algorithm.displayName
        )
        alert.addButton(withTitle: Localization.string(.toolsHashCopyToClipboard, default: "Copy to Clipboard"))
        alert.addButton(withTitle: Localization.string(.toolsHashClose, default: "Close"))

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 220))
        scrollView.borderType = .bezelBorder
        scrollView.hasVerticalScroller = true

        let textView = NSTextView(frame: scrollView.bounds)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.string = report
        textView.setAccessibilityLabel(
            Localization.string(.toolsHashResultAccessibilityLabel, default: "Hash digest result")
        )
        scrollView.documentView = textView
        alert.accessoryView = scrollView

        if alert.runModal() == .alertFirstButtonReturn {
            copyToPasteboard(report)
        }
    }

    func allEditorControllers() -> [EditorWindowController] {
        windows
    }

    /// Returns the file paths of all open documents that have unsaved changes.
    func collectDirtyFilePaths() -> Set<String> {
        Set(allEditorControllers().compactMap { ctrl -> String? in
            guard ctrl.hasUnsavedChanges, let url = ctrl.sessionFileURL else { return nil }
            return url.path
        })
    }

    func activeEditorController() -> EditorWindowController? {
        if let keyWindow = NSApp.keyWindow,
           let controller = windows.first(where: { $0.window === keyWindow }) {
            return controller
        }

        if let mainWindow = NSApp.mainWindow,
           let controller = windows.first(where: { $0.window === mainWindow }) {
            return controller
        }

        return windows.last(where: { $0.window?.isVisible == true })
    }

    @discardableResult
    private func closeDocumentControllers(
        _ controllers: [EditorWindowController],
        label: String? = nil,
        completion: @escaping () -> Void = {}
    ) -> Bool {
        let existingControllers = controllers.filter { controller in
            windows.contains(where: { $0 === controller })
        }
        guard !existingControllers.isEmpty else {
            completion()
            return false
        }

        let unsaved = existingControllers.filter(\.hasUnsavedChanges)
        let labelText = label ?? Localization.string(.fileClose, default: "Close")

        if !unsaved.isEmpty {
            confirmCloseUnsavedChanges(label: labelText, count: unsaved.count) {
                self.closeDocumentControllersForcibly(existingControllers, completion: completion)
            }
            return true
        }

        closeDocumentControllersForcibly(existingControllers, completion: completion)
        return true
    }

    private func closeDocumentControllersForcibly(
        _ controllers: [EditorWindowController],
        completion: @escaping () -> Void
    ) {
        guard !controllers.isEmpty else {
            completion()
            return
        }

        var remaining = controllers.count
        for controller in controllers {
            addCloseCompletion(for: controller) {
                remaining -= 1
                if remaining == 0 {
                    completion()
                }
            }
            controller.close()
        }
    }

    private func addCloseCompletion(for controller: EditorWindowController, _ completion: @escaping () -> Void) {
        let id = ObjectIdentifier(controller)
        closeCompletions[id, default: []].append(completion)
    }

    private func consumeCloseCompletions(for controller: EditorWindowController) {
        let id = ObjectIdentifier(controller)
        let completions = closeCompletions.removeValue(forKey: id) ?? []
        completions.forEach { $0() }
    }

    private func confirmCloseUnsavedChanges(label: String, count: Int, confirm: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = Localization.string(.fileCloseUnsavedChangesTitle, default: "Unsaved Changes")
        alert.informativeText = Self.closeUnsavedChangesInformativeText(label: label, count: count)
        alert.addButton(withTitle: Localization.string(.alertOK, default: "OK"))
        alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))
        guard let anchorWindow = NSApp.mainWindow ?? NSApp.keyWindow ?? windows.last?.window else {
            confirm()
            return
        }
        alert.beginSheetModal(for: anchorWindow) { response in
            if response == .alertFirstButtonReturn {
                confirm()
            }
        }
    }

    static func quitUnsavedChangesInformativeText(documentTitle: String) -> String {
        String(
            format: Localization.string(
                .fileQuitUnsavedChangesMessage,
                default: "Your changes to \"%@\" will be lost if you don't save them."
            ),
            locale: Locale.current,
            documentTitle
        )
    }

    static func closeUnsavedChangesInformativeText(label: String, count: Int) -> String {
        String(
            format: Localization.string(
                .fileCloseUnsavedChangesMessage,
                default: "There are %d unsaved document(s) in the selected group. Do you want to %@ without saving?"
            ),
            locale: Locale.current,
            count,
            label
        )
    }

    private func applyStyleCatalog(_ catalog: StyleCatalog) {
        styleCatalog = catalog
        styleConfiguratorPanel.updateStyleCatalog(catalog)
        windows.forEach { $0.applyStyleCatalog(catalog) }
    }

    private func loadThemeResources() {
        let selectedThemeName = selectedThemeName
        Task { [weak self, selectedThemeName] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.loadThemeResources(selectedThemeName: selectedThemeName)
            }.value
            self?.applyLoadedThemeResources(result)
        }
    }

    @objc func importStyleTheme(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.xml]
        panel.message = Localization.string(.settingsImportThemeMessage, default: "Choose a Notepad++ XML theme file to import.")
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.importThemeFile(url)
        }
    }

    private func importThemeFile(_ url: URL) {
        let destDir = ThemeCatalog.userThemesDirectory
        do {
            try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            let destURL = destDir.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: url, to: destURL)
        } catch {
            NSApp.presentError(error)
            return
        }
        // Reload theme catalog and apply new theme
        Task { @MainActor [weak self] in
            let themeName = url.deletingPathExtension().lastPathComponent
            let result = await Task.detached(priority: .userInitiated) {
                Self.loadThemeResources(selectedThemeName: themeName)
            }.value
            self?.applyLoadedThemeResources(result)
        }
    }

    // MARK: - Context Menu XML Editing

    @objc func editContextMenuXML(_ sender: Any?) {
        openOrCreateUserConfigFile(
            named: "contextMenu.xml",
            template: """
            <NotepadPlus>
                <ScintillaContextMenu>
                    <!-- Add menu items here. Example:
                    <Item MenuEntryName="Edit" MenuItemName="Cut" />
                    <Item id="0" />
                    -->
                </ScintillaContextMenu>
            </NotepadPlus>
            """
        )
    }

    @objc func editTabContextMenuXML(_ sender: Any?) {
        openOrCreateUserConfigFile(
            named: "tabContextMenu.xml",
            template: """
            <NotepadPlus>
                <TabContextMenu>
                    <!-- Add menu items here. Example:
                    <Item MenuEntryName="File" MenuItemName="Close" />
                    <Item id="0" />
                    -->
                </TabContextMenu>
            </NotepadPlus>
            """
        )
    }

    @objc func reloadContextMenus(_ sender: Any?) {
        tabContextMenuSpec = TabContextMenuSpec.loadFromUserDirectory()
        editorContextMenuSpec = EditorContextMenuSpec.loadFromUserDirectory()
        for controller in windows {
            controller.applyTabContextMenuSpec(tabContextMenuSpec)
            controller.applyEditorContextMenuSpec(editorContextMenuSpec)
        }
    }

    private func openOrCreateUserConfigFile(named filename: String, template: String) {
        guard let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return }
        let dir = support.appendingPathComponent("NotepadMac")
        let url = dir.appendingPathComponent(filename)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                try template.write(to: url, atomically: true, encoding: .utf8)
            }
        } catch {
            NSApp.presentError(error)
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func reloadLanguageCatalog() {
        languageCatalog = LanguageCatalog.loadDefault()
            .appendingUserDefinedLanguages(userDefinedLanguageStore.load())
    }

    // MARK: - Workspace Find in Files

    private func installAppearanceObserver() {
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.handleAppearanceChange() }
        }
    }

    private func handleAppearanceChange() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        windows.forEach { $0.applyLanguageAppearance(isDarkMode: isDark) }
        if themePreferencesStore.load().darkModeThemeName != nil {
            loadThemeResources()
        }
    }

    private func installWorkspaceFindInFiles() {
        let handler: (URL) -> Void = { [weak self] url in
            self?.showFindInFilesPanel(searchRoot: url)
        }
        workspacePanel.onFindInFiles = handler
        fileBrowserPanel.onFindInFiles = handler
    }

    private func showFindInFilesPanel(searchRoot: URL) {
        if let controller = activeEditorController() {
            controller.showFindInFilesPanel(searchRoot: searchRoot)
        } else if let controller = windows.first {
            controller.showFindInFilesPanel(searchRoot: searchRoot)
        }
    }

    // MARK: - MRU and Ctrl+Tab

    private func trackMRU(_ controller: EditorWindowController) {
        mruList.removeAll { $0 === controller }
        mruList.insert(controller, at: 0)
    }

    private func removeMRU(_ controller: EditorWindowController) {
        mruList.removeAll { $0 === controller }
    }

    private func mruOrderedWindows() -> [EditorWindowController] {
        let windowSet = Set(windows.map { ObjectIdentifier($0) })
        let mruSet = Set(mruList.map { ObjectIdentifier($0) })
        let rest = windows.filter { !mruSet.contains(ObjectIdentifier($0)) }
        let valid = mruList.filter { windowSet.contains(ObjectIdentifier($0)) }
        return valid + rest
    }

    private func installCtrlTabMonitor() {
        tabSwitcher.onConfirm = { [weak self] item in
            guard let controller = item.representedObject as? EditorWindowController else { return }
            self?.activate(controller)
        }

        ctrlTabMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handleCtrlTabEvent(event)
        }
    }

    private func handleCtrlTabEvent(_ event: NSEvent) -> NSEvent? {
        // Tab key = keyCode 48
        let isTab = event.type == .keyDown && event.keyCode == 48
        let isCtrl = event.modifierFlags.contains(.control)
        let isShift = event.modifierFlags.contains(.shift)

        if event.type == .flagsChanged {
            // Ctrl released while switcher is visible → confirm
            if tabSwitcher.isVisible && !event.modifierFlags.contains(.control) {
                tabSwitcher.confirmAndHide()
                return nil
            }
            return event
        }

        guard isTab && isCtrl else { return event }

        // Build MRU item list (exclude current active if only 1 doc)
        let allControllers = windows
        guard allControllers.count > 1 else { return event }

        // When document switcher is disabled, switch directly without overlay UI
        guard preferencesStore.load().showDocSwitcher else {
            let mruIds = mruList.map { ObjectIdentifier($0) }
            let sorted = allControllers.sorted { a, b in
                let ai = mruIds.firstIndex(of: ObjectIdentifier(a)) ?? Int.max
                let bi = mruIds.firstIndex(of: ObjectIdentifier(b)) ?? Int.max
                return ai < bi
            }
            // Find current active, then pick next/prev in MRU order
            if let currentActive = sorted.first {
                let currentIdx = sorted.firstIndex(of: currentActive) ?? 0
                let targetIdx: Int
                if isShift {
                    targetIdx = currentIdx > 0 ? currentIdx - 1 : sorted.count - 1
                } else {
                    targetIdx = currentIdx < sorted.count - 1 ? currentIdx + 1 : 0
                }
                activate(sorted[targetIdx])
            }
            return nil
        }

        if tabSwitcher.isVisible {
            if isShift { tabSwitcher.selectPrevious() } else { tabSwitcher.selectNext() }
            return nil
        }

        let mruIds = mruList.map { ObjectIdentifier($0) }
        let sorted = allControllers.sorted { a, b in
            let ai = mruIds.firstIndex(of: ObjectIdentifier(a)) ?? Int.max
            let bi = mruIds.firstIndex(of: ObjectIdentifier(b)) ?? Int.max
            return ai < bi
        }
        let items = sorted.map { controller in
            controller.refreshFileReadOnlyStatus()
            return TabSwitcherController.Item(
                title: controller.windowListSortName,
                status: controller.documentStatus,
                representedObject: controller
            )
        }

        let startIndex = min(isShift ? items.count - 1 : 1, items.count - 1)
        tabSwitcher.show(items: items, selectedIndex: startIndex, ownerWindow: NSApp.keyWindow)
        return nil
    }

    private func installTerminationHandlers() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleQuitAppleEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEQuitApplication)
        )
    }

    private func terminateFromExternalRequest() {
        snapshotSaveTimer?.invalidate()
        saveSession()
        NSApp.terminate(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if NSApp.isRunning {
                NSApp.stop(nil)
            }
        }
    }

    private var selectedThemeName: String? {
        let prefs = themePreferencesStore.load()
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return prefs.effectiveThemeName(isDarkMode: isDark)
    }

    private func applyLoadedThemeResources(_ result: ThemeResourceLoadResult) {
        themeCatalog = result.themeCatalog
        applyStyleCatalog(result.styleCatalog)
        AppMenu.refreshThemes(themeCatalog: result.themeCatalog, selectedThemeName: result.selectedThemeName)
    }

    nonisolated private static func loadThemeResources(selectedThemeName: String?) -> ThemeResourceLoadResult {
        let themeCatalog = ThemeCatalog.loadDefault()
        let styleCatalog = loadInitialStyleCatalog(themeCatalog: themeCatalog, selectedThemeName: selectedThemeName)
        return ThemeResourceLoadResult(
            themeCatalog: themeCatalog,
            styleCatalog: styleCatalog,
            selectedThemeName: selectedThemeName
        )
    }

    nonisolated private static func loadInitialStyleCatalog(
        themeCatalog: ThemeCatalog,
        selectedThemeName: String?
    ) -> StyleCatalog {
        guard let themeName = selectedThemeName,
              let theme = themeCatalog.theme(named: themeName),
              let catalog = try? themeCatalog.loadStyleCatalog(for: theme)
        else {
            return .loadDefault()
        }

        return catalog
    }

    private func activeEditorWindow() -> NSWindow? {
        activeEditorController()?.window
    }

    private func promptToCreateNewFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        for url in urls {
            let alert = NSAlert()
            alert.messageText = url.lastPathComponent
            alert.informativeText = String(
                format: Localization.string(
                    .fileCreateNewPromptMessage,
                    default: "\"%@\" does not exist. Create a new file at this path?"
                ),
                url.path
            )
            alert.addButton(withTitle: Localization.string(.fileCreateNewPromptCreate, default: "Create"))
            alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { continue }
            // Create an empty file at the path
            FileManager.default.createFile(atPath: url.path, contents: nil)
            openFile(url)
        }
    }

    private func restoreSessionOrNewDocument() {
        let prefs = preferencesStore.load()
        if prefs.rememberLastSession {
            restoreSession(sessionStore.load())
        } else if prefs.newDocumentOnLaunch {
            newDocument(nil)
        }
        // else: start with empty state (no windows)
    }

    private func restoreSession(_ session: AppSession) {
        let prefs = preferencesStore.load()
        let skipFileCheck = prefs.noCheckRecentAtLaunch || prefs.keepAbsentFilesInSession
        let existingFiles = skipFileCheck
            ? session.openFiles
            : session.openFiles.filter { FileManager.default.fileExists(atPath: $0.path) }
        let existingSnapshots = session.snapshots.filter { FileManager.default.fileExists(atPath: $0.backupFile.path) }
        let existingSnapshotIDs = Set(existingSnapshots.map(\.id))
        let missingSnapshotIDs = Set(session.snapshots.map(\.id)).subtracting(existingSnapshotIDs)
        let existingFileSet = Set(existingFiles.map(\.standardizedFileURL))
        let snapshotFileFallbacks = session.snapshotFileFallbacks(missingSnapshotIDs: missingSnapshotIDs)
            .filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
            .filter { !existingFileSet.contains($0.fileURL.standardizedFileURL) }

        guard !existingFiles.isEmpty || !existingSnapshots.isEmpty || !snapshotFileFallbacks.isEmpty else {
            newDocument(nil)
            return
        }

        let restoredControllers = existingFiles.compactMap { fileURL -> EditorWindowController? in
            guard let controller = openFile(fileURL, persistSession: false) else { return nil }
            controller.restoreBookmarks(session.bookmarkSet(for: .file(fileURL)))
            controller.restoreFolds(session.foldState(for: .file(fileURL)))
            applyTabState(session.tabState(for: .file(fileURL)), to: controller)
            if let caret = session.caretLocation(for: .file(fileURL)) {
                controller.restoreCaretPosition(caret)
            }
            return controller
        }
        let restoredSnapshotControllers = existingSnapshots.compactMap { snapshot -> EditorWindowController? in
            guard let controller = openSnapshot(snapshot, persistSession: false) else { return nil }
            controller.restoreBookmarks(session.bookmarkSet(for: .snapshot(snapshot.id)))
            controller.restoreFolds(session.foldState(for: .snapshot(snapshot.id)))
            applyTabState(session.tabState(for: .snapshot(snapshot.id)), to: controller)
            if let caret = session.caretLocation(for: .snapshot(snapshot.id)) {
                controller.restoreCaretPosition(caret)
            }
            return controller
        }
        let fallbackSnapshotControllers = snapshotFileFallbacks.compactMap { fallback -> (snapshotID: String, controller: EditorWindowController)? in
            guard let controller = openFile(fallback.fileURL, persistSession: false) else { return nil }
            controller.restoreBookmarks(fallback.bookmarks)
            controller.restoreFolds(fallback.folds)
            applyTabState(session.tabState(for: .snapshot(fallback.snapshotID)), to: controller)
            return (fallback.snapshotID, controller)
        }
        let allRestoredControllers = restoredControllers
            + restoredSnapshotControllers
            + fallbackSnapshotControllers.map(\.controller)

        guard !allRestoredControllers.isEmpty else {
            newDocument(nil)
            return
        }

        if let activeSnapshotID = session.activeSnapshotID,
           let activeController = restoredSnapshotControllers.first(where: { $0.sessionSnapshotID == activeSnapshotID }) {
            activate(activeController)
        } else if let activeSnapshotID = session.activeSnapshotID,
                  let activeController = fallbackSnapshotControllers.first(where: { $0.snapshotID == activeSnapshotID })?.controller {
            activate(activeController)
        } else if let activeFile = session.activeFile,
           let activeController = restoredControllers.first(where: { $0.sessionFileURL == activeFile }) {
            activate(activeController)
        }

        saveSession()
    }

    private func restoreWorkspace() {
        guard let workspace = workspaceStore.load() else { return }
        workspacePanel.show(workspace: workspace)
    }

    private func loadWorkspaceFile(_ url: URL) {
        do {
            currentWorkspaceURL = url
            let ws = try WorkspaceDocument.load(from: url)
            workspaceStore.save(ws)
            workspacePanel.show(workspace: ws, url: url)
        } catch {
            NSApp.presentError(error)
        }
    }

    func openFolderURLAsWorkspace(_ url: URL) {
        loadWorkspaceFolder(url)
    }

    private func loadWorkspaceFolder(_ url: URL) {
        do {
            let workspace = try WorkspaceDocument.folderWorkspace(from: url)
            workspaceStore.save(workspace)
            workspacePanel.show(workspace: workspace, expandStateRoot: url)
            workspacePanel.startWatching(url: url) { [weak self] in
                guard let self else { return }
                if let updated = try? WorkspaceDocument.folderWorkspace(from: url) {
                    self.workspaceStore.save(updated)
                    self.workspacePanel.show(workspace: updated, expandStateRoot: url)
                }
            }
        } catch {
            NSApp.presentError(error)
        }
    }

    private func openFolderRecursively(_ folderURL: URL) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var fileURLs: [URL] = []
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            fileURLs.append(fileURL)
        }

        guard !fileURLs.isEmpty else { return }

        if fileURLs.count > 200 {
            let alert = NSAlert()
            alert.messageText = String(
                format: Localization.string(.fileOpenFolderManyTitle, default: "Open %d files?"),
                fileURLs.count
            )
            alert.informativeText = String(
                format: Localization.string(
                    .fileOpenFolderManyMessage,
                    default: "The folder '%@' contains %d files. Opening all of them may slow down the application."
                ),
                folderURL.lastPathComponent,
                fileURLs.count
            )
            alert.addButton(withTitle: Localization.string(.fileOpenManyOpenAll, default: "Open All"))
            alert.addButton(withTitle: Localization.string(.alertCancel, default: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }

        for url in fileURLs {
            openFile(url)
        }
    }

    private func showWorkspace(_ workspace: WorkspaceDocument) {
        workspaceStore.save(workspace)
        workspacePanel.show(workspace: workspace)
    }

    private func scheduleSnapshotSave() {
        let prefs = preferencesStore.load()
        guard prefs.rememberLastSession, prefs.snapshotModeEnabled else { return }

        snapshotSaveTimer?.invalidate()
        let interval = TimeInterval(prefs.periodicBackupIntervalSeconds)
        snapshotSaveTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.saveSession()
            }
        }
    }

    private func saveSession() {
        guard hasCompletedSessionBootstrap else { return }
        guard CommandLineArgs.shouldPersistSession(CommandLine.arguments) else { return }
        // During termination, document windows close one by one (each firing
        // its onClose → saveSession). The terminal snapshot is already taken in
        // beginTermination() while windows were still alive, so skip here to
        // avoid re-deriving an empty session and wiping it.
        guard !isTerminating else { return }
        snapshotSaveTimer?.invalidate()
        snapshotSaveTimer = nil

        let state = buildSessionState()

        do {
            try snapshotStore.prune(keeping: state.snapshots)
        } catch {
            NSLog("Failed to prune document snapshots: \(String(describing: error))")
        }

        if state.session.openFiles.isEmpty && state.session.snapshots.isEmpty {
            // Don't wipe the persisted session when the live state is empty.
            // buildSessionState() yields an empty result when every open
            // document is a clean untitled file (no sessionFileURL, not dirty)
            // — clearing here would permanently discard the user's last
            // restored file session on the next save trigger. Only clear when
            // there are genuinely no windows left (user closed everything),
            // so an explicit "close all" still resets the session.
            if windows.isEmpty {
                sessionStore.clear()
            }
        } else {
            sessionStore.save(state.session)
        }
    }

    private func buildSessionState() -> (session: AppSession, snapshots: [DocumentSnapshot]) {
        var openFiles: [URL] = []
        var snapshots: [DocumentSnapshot] = []
        var bookmarkRecords: [SessionBookmarkRecord] = []
        var foldRecords: [SessionFoldRecord] = []
        var tabStateRecords: [SessionTabStateRecord] = []
        var caretRecords: [SessionCaretRecord] = []

        for controller in windows {
            if let draft = controller.makeSnapshotDraft() {
                do {
                    let snapshot = try snapshotStore.save(draft)
                    controller.markSnapshotSaved(snapshot)
                    snapshots.append(snapshot)
                    appendBookmarkRecord(from: controller, to: &bookmarkRecords)
                    appendFoldRecord(from: controller, to: &foldRecords)
                    appendTabStateRecord(from: controller, snapshotID: snapshot.id, to: &tabStateRecords)
                    appendCaretRecord(from: controller, snapshotID: snapshot.id, to: &caretRecords)
                } catch {
                    NSLog("Failed to save document snapshot: \(String(describing: error))")
                    if let fileURL = controller.sessionFileURL {
                        openFiles.append(fileURL)
                        appendBookmarkRecord(from: controller, to: &bookmarkRecords)
                        appendFoldRecord(from: controller, to: &foldRecords)
                        appendTabStateRecord(from: controller, fileURL: fileURL, to: &tabStateRecords)
                        appendCaretRecord(from: controller, fileURL: fileURL, to: &caretRecords)
                    }
                }
            } else if let fileURL = controller.sessionFileURL {
                openFiles.append(fileURL)
                appendBookmarkRecord(from: controller, to: &bookmarkRecords)
                appendFoldRecord(from: controller, to: &foldRecords)
                appendTabStateRecord(from: controller, fileURL: fileURL, to: &tabStateRecords)
                appendCaretRecord(from: controller, fileURL: fileURL, to: &caretRecords)
            }
        }

        let activeSnapshotID = activeSessionSnapshotID()
        let session = AppSession(
            openFiles: openFiles,
            activeFile: activeSnapshotID == nil ? activeSessionFileURL() : nil,
            snapshots: snapshots,
            activeSnapshotID: activeSnapshotID,
            bookmarks: bookmarkRecords,
            folds: foldRecords,
            tabStates: tabStateRecords,
            caretPositions: caretRecords
        )

        return (session, snapshots)
    }

    private func activeSessionSnapshotID() -> String? {
        if let keyWindow = NSApp.keyWindow,
           let controller = windows.first(where: { $0.window === keyWindow }) {
            return controller.sessionSnapshotID
        }

        return nil
    }

    private func appendBookmarkRecord(
        from controller: EditorWindowController,
        to bookmarkRecords: inout [SessionBookmarkRecord]
    ) {
        let bookmarks = controller.sessionBookmarks
        guard !bookmarks.isEmpty else { return }
        bookmarkRecords.append(SessionBookmarkRecord(identity: controller.tabIdentity, bookmarks: bookmarks))
    }

    private func appendFoldRecord(
        from controller: EditorWindowController,
        to foldRecords: inout [SessionFoldRecord]
    ) {
        let folds = controller.sessionFolds
        guard !folds.isEmpty else { return }
        foldRecords.append(SessionFoldRecord(identity: controller.tabIdentity, folds: folds))
    }

    private func appendCaretRecord(
        from controller: EditorWindowController,
        snapshotID: String? = nil,
        fileURL: URL? = nil,
        to records: inout [SessionCaretRecord]
    ) {
        let caretLoc = controller.editorSurface.selectedRange.location
        guard caretLoc > 0 else { return }
        let identity: EditorTabIdentity
        if let id = snapshotID {
            identity = .snapshot(id)
        } else if let url = fileURL {
            identity = .file(url)
        } else {
            return
        }
        records.append(SessionCaretRecord(identity: identity, caretLocation: caretLoc))
    }

    private func applyTabState(_ state: SessionTabStateRecord?, to controller: EditorWindowController) {
        guard let state else { return }
        controller.isTabPinned = state.isPinned
        controller.tabColorIndex = state.tabColorIndex
        if let wrapsLines = state.wrapsLines { controller.setLineWrap(wrapsLines) }
    }

    private func appendTabStateRecord(
        from controller: EditorWindowController,
        snapshotID: String? = nil,
        fileURL: URL? = nil,
        to records: inout [SessionTabStateRecord]
    ) {
        let identity: EditorTabIdentity
        if let id = snapshotID {
            identity = .snapshot(id)
        } else if let url = fileURL {
            identity = .file(url)
        } else {
            return
        }
        records.append(SessionTabStateRecord(
            identity: identity,
            isPinned: controller.isTabPinned,
            tabColorIndex: controller.tabColorIndex,
            wrapsLines: controller.wrapsLines
        ))
    }

    private func activeSessionFileURL() -> URL? {
        if let keyWindow = NSApp.keyWindow,
           let controller = windows.first(where: { $0.window === keyWindow }),
           let fileURL = controller.sessionFileURL {
            return fileURL
        }

        return windows.compactMap { $0.sessionFileURL }.last
    }
}

extension NSSound {
    static func beepUnlessMuted() {
        guard !UserDefaults.standard.bool(forKey: "notepadMac.muteAllSounds") else { return }
        NSSound.beep()
    }
}
