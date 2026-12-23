import AppKit
import Foundation
import NotepadMacCore
import Testing
@testable import NotepadMac

@MainActor
@Test func appearanceRestylesOpenUDLAndRespectsExplicitSnapshotLanguage() throws {
    _ = NSApplication.shared
    let light = try #require(UserDefinedLanguage(name: "Light Notes", extensions: ["note"], keywords: ["day"]))
        .updatingKeywordForeground("0000EE")
    let dark = try #require(UserDefinedLanguage(name: "Dark Notes", extensions: ["note"], keywords: ["night"],
                                               isDarkModeTheme: true)).updatingKeywordForeground("66CCFF")
    let catalog = LanguageCatalog.fallback.appendingUserDefinedLanguages([light, dark])
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "file.note")
    let text = "day night\n"
    try text.write(to: url, atomically: true, encoding: .utf8)
    let editor = try EditorWindowController(fileURL: url, languageCatalog: catalog, styleCatalog: .empty)
    defer { editor.closeDocumentTab(); editor.window?.close() }
    let initialDarkMode = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    #expect(editor.languageDisplayName == (initialDarkMode ? dark.displayName : light.displayName))

    editor.applyLanguageAppearance(isDarkMode: false)
    let surface = try #require(editor.editorSurface as? ScintillaEditorSurface)
    let bridge = ScintillaDynamicBridge(target: surface.scintillaView)
    let lightDayStyle = try #require(bridge.getGeneralProperty(ScintillaMessage.getStyleAt, parameter: 0))
    #expect(bridge.getGeneralProperty(ScintillaMessage.getLexer, parameter: 0) == 152)
    #expect(lightDayStyle == 4)
    #expect(bridge.getGeneralProperty(ScintillaMessage.styleGetFore, parameter: lightDayStyle) == 0xEE0000)
    let selection = NSRange(location: 4, length: 5)
    surface.setSelectedRange(selection)
    editor.applyLanguageAppearance(isDarkMode: true)
    #expect(editor.languageDisplayName == dark.displayName)
    #expect(bridge.getGeneralProperty(ScintillaMessage.getStyleAt, parameter: 4) == lightDayStyle)
    #expect(bridge.getGeneralProperty(ScintillaMessage.getStyleAt, parameter: 0) != lightDayStyle)
    #expect(bridge.getGeneralProperty(ScintillaMessage.styleGetFore, parameter: lightDayStyle) == 0xFFCC66)
    #expect(surface.selectedRange == selection)
    editor.applyLanguageAppearance(isDarkMode: false)
    #expect(editor.languageDisplayName == light.displayName)

    let store = SnapshotStore(directory: directory)
    let automatic = try store.save(DocumentSnapshotDraft(
        id: nil, displayName: "Automatic", originalFile: url, text: text, encoding: .utf8,
        lineEnding: .lf, languageName: light.name, isLanguageExplicitlySelected: false
    ))
    let restored = try EditorWindowController(snapshot: automatic, snapshotStore: store, languageCatalog: catalog,
                                              styleCatalog: .empty)
    defer { restored.closeDocumentTab(); restored.window?.close() }
    restored.applyLanguageAppearance(isDarkMode: true)
    #expect(restored.languageDisplayName == dark.displayName)

    let menuItem = NSMenuItem()
    menuItem.representedObject = light.name
    restored.setSyntaxLanguage(menuItem)
    restored.applyLanguageAppearance(isDarkMode: false)
    restored.applyLanguageAppearance(isDarkMode: true)
    #expect(restored.languageDisplayName == light.displayName)
    let snapshot = try store.save(#require(restored.makeSnapshotDraft()))
    #expect(snapshot.isLanguageExplicitlySelected == true)
    let manual = try EditorWindowController(snapshot: snapshot, snapshotStore: store, languageCatalog: catalog,
                                            styleCatalog: .empty)
    defer { manual.closeDocumentTab(); manual.window?.close() }
    manual.applyLanguageAppearance(isDarkMode: true)
    #expect(manual.languageDisplayName == light.displayName)
}

@MainActor
@Test func plainTextHighlightUsesUpstreamDefaultStyleColors() throws {
    let languageCatalog = try LanguageCatalog.load(from: upstreamLanguageModelURL())
    let styleCatalog = try StyleCatalog.load(from: upstreamStyleModelURL())
    let language = try #require(languageCatalog.language(named: "normal"))
    let controller = EditorWindowController(
        languageCatalog: languageCatalog,
        styleCatalog: styleCatalog
    )
    defer { controller.editorSurface.teardown() }

    controller.editorSurface.text = "Plain text"
    controller.editorSurface.applyHighlight(
        language: language,
        styleCatalog: styleCatalog,
        stylePreferences: .empty,
        highlighter: SyntaxHighlighter()
    )

    let segments = controller.editorSurface.styledSegments(ofSelection: NSRange(location: 0, length: 5))
    let segment = try #require(segments.first)

    #expect(segment.foreColor == 0x000000)
    #expect(segment.backColor == 0xFFFFFF)
}

@MainActor
@Test func scintillaTextSetterReplacesTextThroughBytePath() throws {
    let controller = EditorWindowController(
        languageCatalog: try LanguageCatalog.load(from: upstreamLanguageModelURL()),
        styleCatalog: try StyleCatalog.load(from: upstreamStyleModelURL())
    )
    defer { controller.editorSurface.teardown() }

    controller.editorSurface.text = "before\0中间\nafter"

    #expect(controller.editorSurface.text == "before\0中间\nafter")
    #expect(controller.editorSurface.documentByteCount == "before\0中间\nafter".utf8.count)

    controller.editorSurface.text = ""

    #expect(controller.editorSurface.text == "")
    #expect(controller.editorSurface.documentByteCount == 0)
}

@MainActor
@Test func scintillaDirectUTF8DataLoadPreservesBytesAndSkipsBOM() throws {
    let controller = EditorWindowController(
        languageCatalog: try LanguageCatalog.load(from: upstreamLanguageModelURL()),
        styleCatalog: try StyleCatalog.load(from: upstreamStyleModelURL())
    )
    defer { controller.editorSurface.teardown() }

    let text = "before\0中间\nafter"
    let data = Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)
    controller.editorSurface.replaceText(withUTF8Data: data, contentOffset: 3)

    #expect(controller.editorSurface.text == text)
    #expect(controller.editorSurface.documentByteCount == text.utf8.count)
}

@MainActor
@Test func editorWindowOpensLargeUTF8FileThroughDirectDataPath() throws {
    let directory = URL(filePath: NSTemporaryDirectory()).appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let defaultsName = "test.largeUTF8Open.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: defaultsName))
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let preferencesStore = PreferencesStore(defaults: defaults)
    preferencesStore.save(AppPreferences(largeFileSizeMB: 1))

    let line = "直接打开 UTF-8 large file\r\n"
    let text = String(repeating: line, count: 50_000)
    let fileURL = directory.appending(path: "large.log")
    try (Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)).write(to: fileURL)

    let controller = try EditorWindowController(
        fileURL: fileURL,
        languageCatalog: try LanguageCatalog.load(from: upstreamLanguageModelURL()),
        styleCatalog: try StyleCatalog.load(from: upstreamStyleModelURL()),
        preferencesStore: preferencesStore
    )
    defer { controller.editorSurface.teardown() }

    #expect(controller.editorSurface.documentByteCount == text.utf8.count)
    #expect(controller.documentEncoding == .utf8)
    #expect(controller.lineEndingDisplayName == "CRLF")
}

@MainActor
@Test func scintillaNativeFindSelectsLargeDocumentMatchesWithWrapAndUnicode() throws {
    let controller = EditorWindowController(
        languageCatalog: try LanguageCatalog.load(from: upstreamLanguageModelURL()),
        styleCatalog: try StyleCatalog.load(from: upstreamStyleModelURL())
    )
    defer { controller.editorSurface.teardown() }
    guard controller.editorSurface is ScintillaEditorSurface else { return }

    let prefix = String(repeating: "普通日志行\n", count: 100_000)
    let target = "目标🚀value"
    controller.editorSurface.text = prefix + target + "\n尾部"
    controller.editorSurface.setSelectedRange(NSRange(location: 0, length: 0))

    #expect(controller.performFind(
        query: target,
        options: TextSearch.Options(matchCase: true, wraps: false, direction: .down)
    ))
    #expect(controller.editorSurface.selectedRange == NSRange(
        location: prefix.utf16.count,
        length: target.utf16.count
    ))
    #expect(controller.editorSurface.selectedLineCount == 1)

    #expect(controller.performFind(
        query: target,
        options: TextSearch.Options(matchCase: true, wraps: true, direction: .down)
    ))
    #expect(controller.editorSurface.selectedRange.location == prefix.utf16.count)

    let words = "Cat scatter\ncat CAT"
    controller.editorSurface.text = words
    controller.editorSurface.setSelectedRange(NSRange(location: words.utf16.count, length: 0))
    #expect(controller.performFind(
        query: "cat",
        options: TextSearch.Options(
            matchCase: false,
            wholeWord: true,
            wraps: false,
            direction: .up
        )
    ))
    #expect(controller.editorSurface.selectedRange == (words as NSString).range(of: "CAT"))

    let scopedMatch = (words as NSString).range(of: "cat", options: [], range: NSRange(location: 4, length: 11))
    controller.editorSurface.setSelectedRange(NSRange(location: 0, length: 0))
    #expect(controller.performFind(
        query: "cat",
        options: TextSearch.Options(
            matchCase: true,
            wraps: false,
            direction: .down,
            searchRange: NSRange(location: 4, length: 11)
        )
    ))
    #expect(controller.editorSurface.selectedRange == scopedMatch)

    controller.editorSurface.setSelectedRange(NSRange(location: 0, length: words.utf16.count))
    #expect(controller.editorSurface.selectedLineCount == 2)
}

@MainActor
@Test func scintillaJavascriptLanguageSwitchAfterEditingReturns() throws {
    let controller = EditorWindowController(
        languageCatalog: try LanguageCatalog.load(from: upstreamLanguageModelURL()),
        styleCatalog: try StyleCatalog.load(from: upstreamStyleModelURL())
    )
    defer { controller.editorSurface.teardown() }

    controller.editorSurface.text = "const answer = 42\nfunction show() { return answer }\n"
    controller.setLanguage(named: "javascript")

    #expect(controller.languageDisplayName.lowercased() == "javascript")
    #expect(controller.editorSurface.text.contains("function show"))
}

@MainActor
@Test(arguments: [false, true], [false, true])
func scintillaUDLRestylingPreservesViewport(wrapsLines: Bool, pooled: Bool) async throws {
    let suite = "EditorHighlightingTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = PreferencesStore(defaults: defaults)
    preferences.save(AppPreferences().withWrapsLines(wrapsLines))
    let baseCatalog = try LanguageCatalog.load(from: upstreamLanguageModelURL())
    let userLanguage = try #require(UserDefinedLanguage(
        name: "viewport", extensions: ["viewport"], keywords: ["example"]
    ))
    let controller = EditorWindowController(
        languageCatalog: baseCatalog.appendingUserDefinedLanguages([userLanguage]),
        styleCatalog: try StyleCatalog.load(from: upstreamStyleModelURL()),
        preferencesStore: preferences,
        usesSharedWindow: pooled
    )
    let presenter = EditorWindowPresenter()
    defer {
        presenter.remove(controller)
        controller.closeDocumentTab()
        presenter.window?.close()
    }
    let line = String(repeating: "中文 🚀 example ", count: 12) + "\n"
    controller.editorSurface.text = String(repeating: line, count: 300)
    controller.setLanguage(named: userLanguage.name)
    presenter.present(controller)
    let surface = try #require(controller.editorSurface as? ScintillaEditorSurface)
    let bridge = ScintillaDynamicBridge(target: surface.scintillaView)
    let selection = NSRange(location: line.utf16.count * 105 + 5, length: 3)
    surface.setSelectedRange(selection)
    for _ in 0..<2 {
        bridge.setGeneralProperty(ScintillaMessage.scrollVertical, parameter: 100, value: wrapsLines ? 1 : 0)
        bridge.setGeneralProperty(ScintillaMessage.setXOffset, parameter: wrapsLines ? 0 : 120, value: 0)
        try await Task.sleep(for: .milliseconds(30))
    }
    let expected = ScintillaDocumentViewState(capturing: bridge)
    #expect(expected.firstVisibleDocumentLine == 100)
    #expect(expected.firstVisibleSubLine == (wrapsLines ? 1 : 0))
    #expect(expected.xOffset == (wrapsLines ? 0 : 120))

    for color in ["AA5500", "2255AA", "AA5500"] {
        controller.applyLanguageCatalog(baseCatalog.appendingUserDefinedLanguages([
            userLanguage.updatingKeywordForeground(color)
        ]))
        try await Task.sleep(for: .milliseconds(30))
        let actual = ScintillaDocumentViewState(capturing: bridge)
        #expect(actual.firstVisibleDocumentLine == expected.firstVisibleDocumentLine)
        #expect(actual.firstVisibleSubLine == expected.firstVisibleSubLine)
        #expect(actual.xOffset == expected.xOffset)
        #expect(surface.selectedRange == selection)
    }
}

@MainActor
@Test func scintillaRawNativeTextChangeNotificationIsIgnored() throws {
    let controller = EditorWindowController(
        languageCatalog: try LanguageCatalog.load(from: upstreamLanguageModelURL()),
        styleCatalog: try StyleCatalog.load(from: upstreamStyleModelURL())
    )
    defer { controller.editorSurface.teardown() }

    NotificationCenter.default.post(
        name: NSText.didChangeNotification,
        object: controller.editorSurface.notificationObject
    )

    #expect(!controller.hasUnsavedChanges)

    NotificationCenter.default.post(
        name: NSText.didChangeNotification,
        object: controller.editorSurface.notificationObject,
        userInfo: [EditorSurfaceNotificationKey.programmaticTextChange: false]
    )

    #expect(controller.hasUnsavedChanges)
}

@MainActor
@Test func scintillaXmlFoldStaysCollapsedAfterEditingAndAutoCloseInsertion() throws {
    let controller = EditorWindowController(
        languageCatalog: try LanguageCatalog.load(from: upstreamLanguageModelURL()),
        styleCatalog: try StyleCatalog.load(from: upstreamStyleModelURL())
    )
    defer { controller.editorSurface.teardown() }

    controller.editorSurface.text = "<root>\n  <child>value</child>\n</root>\n"
    controller.setLanguage(named: "xml")
    #expect(controller.editorSurface.toggleFold(atLine: 1))
    #expect(controller.editorSurface.foldState.isCollapsed(line: 1))

    NotificationCenter.default.post(
        name: NSText.didChangeNotification,
        object: controller.editorSurface.notificationObject,
        userInfo: [EditorSurfaceNotificationKey.programmaticTextChange: false]
    )

    #expect(controller.editorSurface.foldState.isCollapsed(line: 1))

    controller.editorSurface.setSelectedRange(NSRange(location: controller.editorSurface.text.utf16.count, length: 0))
    controller.editorSurface.insertAutoPairClose("</tail>")

    #expect(controller.editorSurface.foldState.isCollapsed(line: 1))
}

@MainActor
@Test func fallbackXmlHighlightUsesUpstreamStringColor() throws {
    let languageCatalog = try LanguageCatalog.load(from: upstreamLanguageModelURL())
    let language = try #require(languageCatalog.language(named: "xml"))
    let textView = NSTextView()
    textView.string = #"<root attr="value">text</root>"#

    SyntaxHighlighter().apply(language: language, to: textView)

    let storage = try #require(textView.textStorage)
    let valueRange = (textView.string as NSString).range(of: #""value""#)
    let color = try #require(storage.attribute(.foregroundColor, at: valueRange.location, effectiveRange: nil) as? NSColor)

    #expect(rgbValue(of: color) == 0x8000FF)
}

@Test func foldMarginBoxTreeShowsNestedXmlHeaderMarkers() {
    let symbols = foldMarginSymbols(for: FoldMarginStyle.box.rawValue)

    #expect(symbols[25] == 13)
    #expect(symbols[26] == 15)
    #expect(symbols[27] == 11)
}

@Test func foldMarginArrowStyleKeepsUpstreamEmptyNestedMarkers() {
    let symbols = foldMarginSymbols(for: FoldMarginStyle.arrow.rawValue)

    #expect(symbols[25] == 5)
    #expect(symbols[26] == 5)
    #expect(symbols[27] == 5)
}

private func upstreamLanguageModelURL() -> URL {
    URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "upstream/notepad-plus-plus/PowerEditor/src/langs.model.xml")
}

private func upstreamStyleModelURL() -> URL {
    URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "upstream/notepad-plus-plus/PowerEditor/src/stylers.model.xml")
}

private func rgbValue(of color: NSColor) -> Int? {
    guard let converted = color.usingColorSpace(.sRGB) else {
        return nil
    }
    let red = Int(round(converted.redComponent * 255))
    let green = Int(round(converted.greenComponent * 255))
    let blue = Int(round(converted.blueComponent * 255))
    return (red << 16) | (green << 8) | blue
}

private func foldMarginSymbols(for style: Int) -> [Int: Int] {
    Dictionary(
        uniqueKeysWithValues: ScintillaFoldMarginMarkerStyle
            .symbols(forRawValue: style)
            .map { (Int($0.markerNumber), Int($0.symbol)) }
    )
}

// MARK: - Smart highlight trigger conditions

/// Drives the controller's private selection-changed path by posting the same
/// SCIUpdateUI notification Scintilla emits on selection change.
@MainActor
private func postSCIUpdateUI(on controller: EditorWindowController) {
    NotificationCenter.default.post(
        name: Notification.Name("SCIUpdateUI"),
        object: controller.editorSurface.notificationObject
    )
}

@MainActor
@Test func smartHighlightOnlyAppliesWhenSelectionExists() throws {
    let controller = EditorWindowController(
        languageCatalog: try LanguageCatalog.load(from: upstreamLanguageModelURL()),
        styleCatalog: try StyleCatalog.load(from: upstreamStyleModelURL())
    )
    defer { controller.editorSurface.teardown() }

    // Document with the token "foo" appearing twice.
    controller.editorSurface.text = "foo bar foo"

    // 1) Bare caret move (no selection) must NOT highlight the word under the
    //    caret — mirrors upstream SmartHighlighter::highlightView, which clears
    //    and returns when SCI_GETSELECTIONEMPTY.
    controller.editorSurface.setSelectedRange(NSRange(location: 0, length: 0))
    postSCIUpdateUI(on: controller)
    #expect(controller.editorSurface.hasSmartHighlightApplied == false)

    // 2) Double-click-style selection of the first "foo" highlights occurrences.
    controller.editorSurface.setSelectedRange(NSRange(location: 0, length: 3))
    postSCIUpdateUI(on: controller)
    #expect(controller.editorSurface.hasSmartHighlightApplied == true)

    // 3) Collapsing the selection back to a caret clears the highlight again.
    controller.editorSurface.setSelectedRange(NSRange(location: 0, length: 0))
    postSCIUpdateUI(on: controller)
    #expect(controller.editorSurface.hasSmartHighlightApplied == false)
}

@MainActor
@Test func trimTrailingWhitespaceKeepsViewportAwayFromCaret() throws {
    let controller = EditorWindowController()
    defer { controller.editorSurface.teardown() }
    let surface = try #require(controller.editorSurface as? ScintillaEditorSurface)
    surface.text = String(repeating: "text  \n", count: 200)
    surface.restoreViewPosition(EditorViewPosition(
        selectedRange: NSRange(location: 0, length: 0),
        firstVisibleLine: 70
    ))
    let before = surface.captureViewPosition()
    try #require(before.firstVisibleLine > 0)

    controller.trimTrailingWhitespace(nil)

    #expect(surface.text == String(repeating: "text\n", count: 200))
    #expect(surface.captureViewPosition().firstVisibleLine == before.firstVisibleLine)
    #expect(surface.selectedRange.location == 0)
}

@MainActor
@Test func searchResultColumnsLandOnDistinctUTF16PositionsAndStayOnTheLine() {
    let controller = EditorWindowController()
    defer { controller.editorSurface.teardown() }
    controller.editorSurface.text = "header\r\n🚀 hit, hit\r\nnext"
    controller.goToLine(2, column: 4)
    #expect(controller.editorSurface.selectedRange.location == "header\r\n🚀 ".utf16.count)
    controller.goToLine(2, column: 9)
    #expect(controller.editorSurface.selectedRange.location == "header\r\n🚀 hit, ".utf16.count)
    controller.goToLine(2, column: 1_000)
    #expect(controller.editorSurface.selectedRange.location == "header\r\n🚀 hit, hit".utf16.count)
    controller.goToLine(2, column: 2)
    #expect(controller.editorSurface.selectedRange.location == "header\r\n".utf16.count)
    controller.goToLine(10, column: Int.max)
    #expect(controller.editorSurface.selectedRange.location == controller.editorSurface.text.utf16.count)
}

@MainActor
@Test func findPreviewHighlightsVisibleRegexMatchesAndClearsWithoutTouchingManualMarks() throws {
    let controller = EditorWindowController()
    defer { controller.editorSurface.teardown() }
    let surface = try #require(controller.editorSurface as? ScintillaEditorSurface)
    let bridge = ScintillaDynamicBridge(target: surface.scintillaView)
    surface.text = "🚀 hit42 Hit93\n" + String(repeating: "hit12\n", count: 200)
    let offset = "🚀 ".utf8.count
    let end = surface.documentByteCount - "hit12\n".utf8.count
    surface.markAllWithIndicator(.style1, ranges: [NSRange(location: 3, length: 5)])
    surface.updateFindPreview(#"hit\d+"#, options: .init(matchCase: true, searchMode: .regex))

    func preview(at byte: Int) -> Int {
        bridge.integerMessage(ScintillaMessage.indicatorValueAt, wParam: ScintillaEditorSurface.findPreviewIndicator, lParam: byte) ?? 0
    }
    #expect(preview(at: offset) != 0)
    #expect(preview(at: offset + 6) == 0)
    #expect(preview(at: end) == 0)
    surface.clearFindPreview()
    #expect(preview(at: offset) == 0)
    #expect(surface.indicatorRanges(.style1) == [NSRange(location: 3, length: 5)])
}

@MainActor
@Test func multiPasteRealizesEachVirtualCaretBeforeInsertingText() throws {
    let controller = EditorWindowController()
    defer { controller.editorSurface.teardown() }
    let surface = try #require(controller.editorSurface as? ScintillaEditorSurface)
    let bridge = ScintillaDynamicBridge(target: surface.scintillaView)
    surface.text = "a\nb"
    surface.applyVirtualSpace(true)
    surface.applyMultiEditEnabled(true)
    surface.applyMultiPasteMode(1)
    bridge.setGeneralProperty(ScintillaMessage.setSelection, parameter: 1, value: 1)
    bridge.setGeneralProperty(ScintillaMessage.addSelection, parameter: 3, value: 3)
    for (selection, spaces) in [(0, 2), (1, 4)] {
        bridge.setGeneralProperty(ScintillaMessage.setSelectionNCaretVirtualSpace, parameter: selection, value: spaces)
        bridge.setGeneralProperty(ScintillaMessage.setSelectionNAnchorVirtualSpace, parameter: selection, value: spaces)
    }

    // Scintilla's native Cocoa paste reads the general pasteboard.
    let clipboard = NSPasteboard.general
    let savedItems = try (clipboard.pasteboardItems ?? []).map { item in
        let copy = NSPasteboardItem()
        for type in item.types {
            let data = try #require(item.data(forType: type))
            copy.setData(data, forType: type)
        }
        return copy
    }
    clipboard.clearContents()
    defer {
        clipboard.clearContents()
        if !savedItems.isEmpty { clipboard.writeObjects(savedItems) }
    }
    try #require(clipboard.setString("X", forType: .string))
    bridge.setGeneralProperty(ScintillaMessage.paste, parameter: 0, value: 0)

    #expect(surface.text == "a  X\nb    X")
}

@MainActor
@Test func upstreamDigitSeparatorsAndRSubstylesSurviveLexerChanges() throws {
    _ = NSApplication.shared
    let catalog = try LanguageCatalog.load(from: upstreamLanguageModelURL())
    let editor = EditorWindowController(languageCatalog: catalog, styleCatalog: try StyleCatalog.load(from: upstreamStyleModelURL()))
    defer { editor.editorSurface.teardown() }
    let surface = try #require(editor.editorSurface as? ScintillaEditorSurface)
    let bridge = ScintillaDynamicBridge(target: surface.scintillaView)
    func style(_ byte: Int) -> Int? {
        bridge.getGeneralProperty(ScintillaMessage.getStyleIndexAt, parameter: byte)
    }
    for language in ["cs", "java", "actionscript", "swift", "go", "javascript", "javascript.js", "typescript"] {
        editor.editorSurface.text = "1_234_567\n"
        editor.setLanguage(named: language)
        #expect((0..<9).allSatisfy { style($0) == 4 }, "numeric token in \(language)")
    }
    for _ in 0..<2 {
        editor.editorSurface.text = "..deparseOpts x\n"
        editor.setLanguage(named: "r")
        #expect(style(0) == 128)
        #expect(style(14) == 9)
        #expect(bridge.getGeneralProperty(ScintillaMessage.styleGetFore, parameter: 128) == 0x0060BF)
        editor.editorSurface.text = "1'234\n"
        editor.setLanguage(named: "cpp")
        #expect(style(1) == 4)
    }
}
