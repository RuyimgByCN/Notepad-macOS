import Foundation
import Testing
@testable import NotepadMacCore

@Test func commandPaletteRanksEnabledAndRecentItemsFirst() {
    let items = [
        CommandPaletteItem(id: "disabled", title: "Save Copy As", category: "File", isEnabled: false),
        CommandPaletteItem(id: "other", title: "Save All", category: "File", isEnabled: true),
        CommandPaletteItem(id: "recent", title: "Save As", category: "File", isEnabled: true)
    ]

    let emptyQuery = CommandPaletteIndex.filterAndRank(items: items, rawQuery: "", recentIDs: ["recent"])
    #expect(emptyQuery.map(\.id) == ["recent", "other", "disabled"])

    let searchSave = CommandPaletteIndex.filterAndRank(items: items, rawQuery: "save", recentIDs: ["recent"])
    #expect(searchSave.first?.id == "recent")
    #expect(searchSave.last?.id == "disabled")
}

@Test func commandPaletteSupportsSymbolFilterAndBilingualKeywords() {
    let items = [
        CommandPaletteItem(id: "cmd1", title: "查找和替换", category: "搜索", keywords: "find replace", isEnabled: true, kind: .menuCommand),
        CommandPaletteItem(id: "sym1", title: "parseCommandLineArgs", category: "Symbols", keywords: "function", isEnabled: true, kind: .functionSymbol(line: 42)),
        CommandPaletteItem(id: "sym2", title: "EditorWindowController", category: "Symbols", keywords: "type", isEnabled: true, kind: .functionSymbol(line: 10))
    ]

    let chineseMatch = CommandPaletteIndex.filterAndRank(items: items, rawQuery: "查找")
    #expect(chineseMatch.map(\.id) == ["cmd1"])

    let englishKeywordMatch = CommandPaletteIndex.filterAndRank(items: items, rawQuery: "replace")
    #expect(englishKeywordMatch.map(\.id) == ["cmd1"])

    let symbolOnly = CommandPaletteIndex.filterAndRank(items: items, rawQuery: "@parse")
    #expect(symbolOnly.map(\.id) == ["sym1"])
}

@Test func commandPaletteFormatsMacShortcuts() {
    let cmdShiftP = CommandPaletteIndex.formatShortcut(keyEquivalent: "p", modifierRawValue: (1 << 20) | (1 << 17))
    #expect(cmdShiftP == "⇧⌘P")

    let ctrlOptF3 = CommandPaletteIndex.formatShortcut(
        keyEquivalent: String(UnicodeScalar(0xF706)!),
        modifierRawValue: (1 << 18) | (1 << 19)
    )
    #expect(ctrlOptF3 == "⌃⌥F3")

    #expect(CommandPaletteIndex.formatShortcut(keyEquivalent: "", modifierRawValue: 1 << 20) == "")
}
