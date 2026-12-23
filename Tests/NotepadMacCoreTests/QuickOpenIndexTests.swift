import Foundation
import Testing
@testable import NotepadMacCore

@Test func quickOpenQueryParsesFileLineAndColumn() {
    #expect(QuickOpenQuery.parse("AppMenu.swift") == QuickOpenQuery(fileQuery: "AppMenu.swift", line: nil, column: nil))
    #expect(QuickOpenQuery.parse("AppMenu.swift:42") == QuickOpenQuery(fileQuery: "AppMenu.swift", line: 42, column: nil))
    #expect(QuickOpenQuery.parse("AppMenu.swift:42:8") == QuickOpenQuery(fileQuery: "AppMenu.swift", line: 42, column: 8))
    #expect(QuickOpenQuery.parse(":120") == QuickOpenQuery(fileQuery: "", line: 120, column: nil))
    #expect(QuickOpenQuery.parse(":120:4") == QuickOpenQuery(fileQuery: "", line: 120, column: 4))
    #expect(QuickOpenQuery.parse("foo:bar.swift:15") == QuickOpenQuery(fileQuery: "foo:bar.swift", line: 15, column: nil))
    #expect(QuickOpenQuery.parse("AppMenu.swift:0") == QuickOpenQuery(fileQuery: "AppMenu.swift:0", line: nil, column: nil))
    #expect(QuickOpenQuery.parse("AppMenu.swift:abc") == QuickOpenQuery(fileQuery: "AppMenu.swift:abc", line: nil, column: nil))
}

@Test func quickOpenFilterDeduplicatesDisambiguatesAndRanks() {
    let urlA = URL(fileURLWithPath: "/repo/Sources/Core/Index.swift")
    let urlB = URL(fileURLWithPath: "/repo/Sources/UI/Index.swift")
    let urlOpen = URL(fileURLWithPath: "/repo/Sources/Core/AppPreferences.swift")

    let items = [
        QuickOpenItem(id: "ws-dup", displayName: "Index.swift", relativePath: "Sources/Core/Index.swift", url: urlA, source: .workspace),
        QuickOpenItem(id: "recent-dup", displayName: "Index.swift", relativePath: "Sources/Core/Index.swift", url: urlA, source: .recentFile),
        QuickOpenItem(id: "ws-b", displayName: "Index.swift", relativePath: "Sources/UI/Index.swift", url: urlB, source: .workspace),
        QuickOpenItem(id: "open-1", displayName: "AppPreferences.swift", relativePath: "Sources/Core/AppPreferences.swift", url: urlOpen, source: .openDocument, isDirty: true)
    ]

    let allRanked = QuickOpenIndex.filterAndRank(items: items, query: QuickOpenQuery(fileQuery: ""))
    #expect(allRanked.count == 3)
    // Open document ranks first when query is empty
    #expect(allRanked.first?.displayName == "AppPreferences.swift")

    let indexMatches = QuickOpenIndex.filterAndRank(items: items, query: QuickOpenQuery(fileQuery: "idx"))
    #expect(indexMatches.count == 2)
    // Disambiguated paths are preserved for duplicate basenames
    #expect(Set(indexMatches.map(\.detailPath)) == ["Sources/Core/Index.swift", "Sources/UI/Index.swift"])
    #expect(indexMatches.allSatisfy { $0.source == .workspace })
}

@Test func quickOpenCollectFilesRespectsGitIgnoreAndScale() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "quickopen-\(UUID().uuidString)")
    let srcDir = root.appending(path: "src")
    let buildDir = root.appending(path: "build")
    try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: buildDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    try "build/\n*.tmp\n".write(to: root.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
    try "a".write(to: srcDir.appending(path: "main.swift"), atomically: true, encoding: .utf8)
    try "b".write(to: srcDir.appending(path: "scratch.tmp"), atomically: true, encoding: .utf8)
    try "c".write(to: buildDir.appending(path: "artifact.o"), atomically: true, encoding: .utf8)

    let collected = QuickOpenIndex.collectFiles(inRoots: [root])
    #expect(collected.map(\.lastPathComponent) == ["main.swift"])
}

@Test func quickOpenHandlesHundredThousandSyntheticItems() {
    var items: [QuickOpenItem] = []
    items.reserveCapacity(100_000)
    for idx in 0..<100_000 {
        let name = idx == 77_777 ? "TargetEditorPanel.swift" : "ModuleFile_\(idx).swift"
        items.append(QuickOpenItem(
            id: "ws:\(idx)",
            displayName: name,
            relativePath: "Sources/Mod\(idx % 50)/\(name)",
            url: URL(fileURLWithPath: "/repo/Sources/Mod\(idx % 50)/\(name)"),
            source: .workspace
        ))
    }

    let ranked = QuickOpenIndex.filterAndRank(
        items: items,
        query: QuickOpenQuery.parse("TargetPanel:12"),
        limit: 50
    )
    #expect(ranked.first?.displayName == "TargetEditorPanel.swift")
}
