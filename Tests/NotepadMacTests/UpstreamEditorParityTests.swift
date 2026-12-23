import AppKit
import NotepadMacCore
import Testing
@testable import NotepadMac

@MainActor
private func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants($0) }
}

@MainActor
@Test func pathCompletionHandlesCJKDirectoriesAndSaveAsUsesLeafExtension() throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appending(path: "版本.2-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "東京文档.swift")
    try Data().write(to: file)
    #expect(EditorWindowController.pathCompletions(for: directory.path + "/東京") == [file.path])
    #expect(EditorWindowController.pathCompletions(for: directory.path) == [file.path])
    #expect(EditorWindowController.pathCompletions(for: directory.path + "/不存在").isEmpty)
    let editor = EditorWindowController(languageCatalog: .loadDefault(), styleCatalog: .empty)
    defer { editor.editorSurface.teardown() }
    editor.setLanguage(named: "swift")
    let base = directory.path + "/中文"
    #expect(editor.panel(editor, userEnteredFilename: base, confirmed: true) == base + ".swift")
    for name in [base + ".txt", directory.path + "/.env"] {
        #expect(editor.panel(editor, userEnteredFilename: name, confirmed: true) == name)
    }
    #expect(editor.panel(editor, userEnteredFilename: base, confirmed: false) == base)
}

@MainActor
@Test func sameNameUDLRestoresFromSessionAndDeletionRevertsToBuiltIn() throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = UserDefinedLanguageStore(defaults: defaults)
    let custom = try #require(UserDefinedLanguage(name: "Swift", extensions: ["swift"], keywords: ["example"]))
    store.save([custom])
    let base = LanguageCatalog.loadDefault()
    let catalog = base.appendingUserDefinedLanguages(store.load())
    #expect(catalog.language(named: "swift")?.lexillaLexerName == "user")
    let directory = FileManager.default.temporaryDirectory.appending(path: suite)
    defer { try? FileManager.default.removeItem(at: directory) }
    let snapshots = SnapshotStore(directory: directory)
    let snap = try snapshots.save(DocumentSnapshotDraft(id: nil, displayName: "sample", originalFile: nil,
        text: "example", encoding: .utf8, lineEnding: .lf, languageName: "swift", isLanguageExplicitlySelected: true))
    let editor = try EditorWindowController(snapshot: snap, snapshotStore: snapshots, languageCatalog: catalog, styleCatalog: .empty)
    defer { editor.editorSurface.teardown() }
    let surface = try #require(editor.editorSurface as? ScintillaEditorSurface)
    let bridge = ScintillaDynamicBridge(target: surface.scintillaView)
    #expect(bridge.getGeneralProperty(ScintillaMessage.getLexer, parameter: 0) == 152)
    let panel = UserDefinedLanguagePanelController(store: store) {
        editor.applyLanguageCatalog(base.appendingUserDefinedLanguages(store.load()))
    }
    panel.reload()
    let views = descendants(try #require(panel.window?.contentView))
    let table = try #require(views.compactMap { $0 as? NSTableView }.first)
    table.selectRowIndexes([0], byExtendingSelection: false)
    let delete = try #require(views.compactMap { $0 as? NSButton }.first { $0.action == NSSelectorFromString("deleteLanguage:") })
    delete.performClick(nil)
    panel.close()
    #expect(UserDefinedLanguageStore(defaults: defaults).load().isEmpty)
    #expect(bridge.getGeneralProperty(ScintillaMessage.getLexer, parameter: 0) == 3)
    #expect(editor.editorSurface.text == "example")
}

@MainActor
@Test func preferencesPersistWhenPanelCloses() throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = PreferencesStore(defaults: defaults)
    let before = store.load().wrapsLines
    let panel = PreferencesPanelController(preferencesStore: store, localizationOptions: []) { _ in }
    let root = try #require(panel.window?.contentView)
    let nav = try #require(descendants(root).compactMap { $0 as? NSTableView }.first)
    let section = PreferencesPanelController.PreferenceSection.editing1.rawValue
    nav.selectRowIndexes(IndexSet(integer: section), byExtendingSelection: false)
    let views = descendants(root)
    let wrap = try #require(views.compactMap { $0 as? NSButton }.first { $0.title == Localization.string(.preferencesWrapLines) })
    wrap.performClick(nil)
    let date = PreferencesPanelController.PreferenceSection.multiInstanceDate.rawValue
    nav.selectRowIndexes(IndexSet(integer: date), byExtendingSelection: false)
    let field = try #require(descendants(root).compactMap { $0 as? NSTextField }.first { $0.isEditable })
    let window = try #require(panel.window)
    try #require(window.makeFirstResponder(field))
    let editor = try #require(field.currentEditor())
    editor.string = "yyyy-MM-dd HH:mm"
    panel.close()
    #expect(PreferencesStore(defaults: defaults).load().customDateTimeFormat == "yyyy-MM-dd HH:mm")
    #expect(PreferencesStore(defaults: defaults).load().wrapsLines == !before)
}

@MainActor
@Test func sortedDocumentListTracksActiveIdentityAcrossMovesAndClose() throws {
    _ = NSApplication.shared
    let panel = DocumentListPanelController()
    let root = try #require(panel.window?.contentView)
    let table = try #require(descendants(root).compactMap { $0 as? NSTableView }.first)
    let first = NSObject(), second = NSObject(), third = NSObject()
    func item(_ name: String, _ ref: NSObject, _ active: Bool = false) -> DocumentListItem {
        DocumentListItem(title: name, detail: name, isActive: active, status: .saved, representedObject: ref)
    }
    panel.update(items: [item("C", first, true), item("A", second), item("B", third)])
    table.sortDescriptors = [NSSortDescriptor(key: "title", ascending: true)]
    #expect(table.selectedRow == 2)
    panel.update(items: [item("B", third, true), item("A", second), item("C", first)])
    #expect(table.selectedRow == 1)
    panel.update(items: [item("C", first), item("B", third, true)])
    #expect(table.selectedRow == 0)
    #expect(table.numberOfRows == 2)
}

@MainActor
@Test func dialogSortRequiresUnpinAndRejectsStaleRows() {
    _ = NSApplication.shared
    let a = EditorWindowController(usesSharedWindow: true)
    let b = EditorWindowController(usesSharedWindow: true)
    defer { a.editorSurface.teardown(); b.editorSurface.teardown() }
    a.isPinnedToTab = true
    #expect(!AppDelegate.canApplyDialogOrder([b,a], to: [a,b]) { false })
    #expect(a.isPinnedToTab)
    #expect(AppDelegate.canApplyDialogOrder([b,a], to: [a,b]) { true })
    #expect(!AppDelegate.canApplyDialogOrder([b,a], to: [a]) { true })
    #expect(!AppDelegate.canApplyDialogOrder([a,a], to: [a,b]) { true })
}

@Test func droppedWindowFitsRightEdgeAndNegativeScreenCoordinates() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "文档 \(UUID()).swift")
    try Data().write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    for x in [-1600, 0, 1600] {
        let visible = NSRect(x: x, y: 40, width: 1600, height: 860)
        let frame = InstancePlacement.constrained(NSRect(x: x + 1550, y: -30, width: 900, height: 700), to: visible)
        #expect(visible.contains(frame))
        #expect(frame.maxX == visible.maxX)
        let args = InstancePlacement.arguments(file: file, origin: frame.origin)
        let parsed = CommandLineArgs.parse(args)
        #expect(parsed.noSession && parsed.hasLaunchTargets)
        #expect(!CommandLineArgs.shouldPersistSession(args))
        #expect(parsed.fileURLs == [file.resolvingSymlinksInPath()])
        #expect(parsed.windowX == Int(frame.minX))
        #expect(parsed.windowY == 40)
    }
}

@MainActor
@Test func translatedSortingAndWrappingUseNativeLang() throws {
    let translations = try #require(NativeLangTranslations.load(fileName: "german.xml", bundle: Localization.resourceBundle))
    #expect(translations.localizedValue(for: "preferences.wrapLines") == "Zeilenumbruch standardmäßig für jedes Dokument aktivieren")
    #expect(translations.messageBox(tag: "UnPin2Sort")?.message.contains("Angeheftete") == true)
    let french = try #require(NativeLangTranslations.load(fileName: "french.xml", bundle: Localization.resourceBundle))
    #expect(french.localizedValue(for: "window.sortTabs") == "Trier les onglets")
}

@MainActor
@Test func reinstallingMenusAfterLanguageChangePreservesSortCheckmark() throws {
    _ = NSApplication.shared
    let delegate = AppDelegate()
    let original = Localization.currentLocalizationFileName
    let oldMenu = NSApp.mainMenu
    let oldWindows = NSApp.windowsMenu
    let oldHelp = NSApp.helpMenu
    let oldServices = NSApp.servicesMenu
    defer {
        Localization.apply(localizationFileName: original, postNotification: false)
        NSApp.mainMenu = oldMenu
        NSApp.windowsMenu = oldWindows
        NSApp.helpMenu = oldHelp
        NSApp.servicesMenu = oldServices
    }
    func sortItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.filter { $0.action == #selector(AppDelegate.setWindowSort(_:)) } +
            menu.items.compactMap(\.submenu).flatMap { sortItems($0) }
    }
    let mode = AppMenu.WindowSortMode.nameDesc
    for lang in ["english.xml", "chineseSimplified.xml"] {
        Localization.apply(localizationFileName: lang, postNotification: false)
        AppMenu.install(delegate: delegate, catalog: .fallback, themeCatalog: ThemeCatalog(themes: []), selectedThemeName: nil)
        let menu = try #require(NSApp.mainMenu)
        let items = sortItems(menu)
        let selected = try #require(items.first { $0.tag == mode.rawValue })
        if lang == "english.xml" { delegate.setWindowSort(selected) }
        #expect(items.filter { $0.state == .on }.map(\.tag) == [mode.rawValue])
    }
}

@MainActor
@Test func middleButtonClosesBackgroundTabAndRestoresEditorFocus() throws {
    _ = NSApplication.shared
    let presenter = EditorWindowPresenter()
    let current = EditorWindowController(usesSharedWindow: true)
    let background = EditorWindowController(usesSharedWindow: true)
    presenter.present(current)
    let window = try #require(current.window)
    defer { presenter.remove(current); window.close(); background.editorSurface.teardown() }
    var closes = 0
    let button = EditorTabButton(item: background.tabItem, isActive: false, onSelect: {}, onClose: {
        closes += 1
        background.closeDocumentTab()
    }, onContextAction: { _ in })
    window.contentView?.addSubview(button)
    window.makeFirstResponder(nil)
    let cg = try #require(CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown, mouseCursorPosition: .zero, mouseButton: .center))
    let event = try #require(NSEvent(cgEvent: cg))
    button.otherMouseDown(with: event)
    #expect(closes == 1)
    #expect(presenter.activeController === current)
    let focused = try #require(window.firstResponder as? NSView)
    #expect(focused.isDescendant(of: current.editorSurface.view))
}

@MainActor
@Test func dialogButtonAppliesFullSortedListNotJustSelection() throws {
    _ = NSApplication.shared
    let dialog = WindowsDialogController()
    let window = try #require(dialog.window)
    defer { window.orderOut(nil) }
    var result: [String] = []
    let items = ["Z", "A"].map { WindowsDialogItem(title: $0, path: "", fileType: "", fileSize: "", modifiedDate: "",
                                                   isDirty: false, isActive: $0 == "Z", representedObject: nil) }
    dialog.configure(items: items) { action, sorted in
        if case .sortTabs = action { result = sorted.map(\.title) }
    }
    let root = try #require(window.contentView)
    let views = descendants(root)
    let table = try #require(views.compactMap { $0 as? NSTableView }.first)
    let button = try #require(views.compactMap { $0 as? NSButton }.first { $0.action == NSSelectorFromString("sortTabsClicked:") })
    #expect(!button.isEnabled)
    table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
    table.selectRowIndexes([0], byExtendingSelection: false)
    button.performClick(nil)
    #expect(result == ["A", "Z"])
}

@MainActor
@Test func dragOutsideWindowRoutesToInstanceInsteadOfTabReorder() throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 440, height: 220),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let bar = EditorTabBarView(frame: NSRect(x: 0, y: 0, width: 440, height: EditorTabBarView.barHeight))
    window.contentView?.addSubview(bar)
    let tabs = ["one", "two"].map { EditorTabItem(identity: .file(URL(fileURLWithPath: "/tmp/" + $0)), title: $0) }
    bar.update(state: EditorTabState(items: tabs, activeIdentity: tabs[0].identity))
    bar.layoutSubtreeIfNeeded()
    var detached: (EditorTabIdentity, NSPoint)?
    bar.onDropTabOutsideWindow = { detached = ($0, $1) }
    bar.onReorderTab = { _, _ in Issue.record("Unexpected in-window reorder") }
    let button = try #require(descendants(bar).compactMap { $0 as? EditorTabButton }.first { $0.item == tabs[0] })
    let start = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
    let drop = NSPoint(x: window.frame.width + 160, y: start.y)
    func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    button.mouseDown(with: try event(.leftMouseDown, start))
    button.mouseDragged(with: try event(.leftMouseDragged, drop))
    button.mouseUp(with: try event(.leftMouseUp, drop))
    #expect(detached?.0 == tabs[0].identity)
    #expect(detached?.1 == window.convertPoint(toScreen: drop))
}
