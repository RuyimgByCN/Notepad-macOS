import Foundation
import os
import Testing
@testable import NotepadMacCore

@Test func fileSearchCountsLogicalLinesAndUnicodeColumns() {
    let text = "😀 hit hit\r\nnone\rhit\n末尾 hit"
    let options = TextSearch.Options(matchCase: true, wraps: false)
    let matches = FindInFilesSearch.searchInContent(text, query: "hit", options: options, filePath: "test")
    #expect(matches.map(\.line) == [1, 1, 3, 4])
    #expect(matches.map(\.column) == [4, 8, 1, 4])
    #expect(matches.map(\.lineText) == ["😀 hit hit", "😀 hit hit", "hit", "末尾 hit"])
    let perLine = FindInFilesSearch.searchInContent(text, query: "hit", options: options, filePath: "test", perLineResult: true)
    #expect(perLine.map(\.line) == [1, 3, 4])
}

@Test func fileSearchTerminatesForEmptyRegexMatchesIncludingEOF() {
    let options = TextSearch.Options(wraps: false, searchMode: .regex)
    let lookahead = FindInFilesSearch.searchInContent("😀hit\nhit", query: "(?=hit)", options: options, filePath: "test")
    #expect(lookahead.map(\.line) == [1, 2])
    #expect(lookahead.map(\.column) == [3, 1])
    let allPositions = FindInFilesSearch.searchInContent("😀ab", query: "(?=.)", options: options, filePath: "test")
    #expect(allPositions.map(\.column) == [1, 3, 4])
    for (text, line, column) in [("hit", 1, 4), ("hit\r\n", 2, 1)] {
        let eof = FindInFilesSearch.searchInContent(text, query: "\\z", options: options, filePath: "test")
        #expect(eof.count == 1)
        #expect(eof.first?.line == line)
        #expect(eof.first?.column == column)
    }
}

@Test func fileSearchPreservesMultilineAndWholeWordSemantics() {
    let multiline = FindInFilesSearch.searchInContent(
        "first\nsecond\nthird", query: "first.*second",
        options: TextSearch.Options(searchMode: .regex, dotMatchesLineSeparators: true), filePath: "test"
    )
    #expect(multiline.first?.line == 1)
    #expect(multiline.first?.lineText == "first\nsecond")
    let options = TextSearch.Options(matchCase: false, wholeWord: true, searchMode: .regex)
    let findMatches = TextSearch.prepareFindAll("hit", options: options)
    #expect(findMatches("HIT hitter").map(\.location) == [0])
    #expect(findMatches("other hit").map(\.location) == [6])
    #expect(findMatches("").isEmpty)
    #expect(TextSearch.prepareFindAll("[", options: options)("hit").isEmpty)
}

@Test func fileSearchHandlesDenseResults() {
    let count = 4_000
    let matches = FindInFilesSearch.searchInContent(
        String(repeating: "hit\r\n", count: count), query: "hit",
        options: TextSearch.Options(searchMode: .regex), filePath: "test"
    )
    #expect(matches.count == count)
    #expect(matches.last?.line == count)
    #expect(matches.last?.column == 1)
}

@Test func fileSearchHonorsTaskCancellation() async {
    let task = Task.detached {
        while !Task.isCancelled { await Task.yield() }
        return FindInFilesSearch.searchInContent(
            "hit", query: "hit", options: TextSearch.Options(), filePath: "test"
        )
    }
    task.cancel()
    #expect(await task.value.isEmpty)
}

@Test func fileSearchAllowsConcurrentIndependentRegexBatches() async {
    await withTaskGroup(of: Bool.self) { group in
        for _ in 0..<16 {
            group.addTask {
                for _ in 0..<50 {
                    let matches = FindInFilesSearch.searchInContent(
                        "😀 hit\r\nhit", query: "h(it)",
                        options: TextSearch.Options(searchMode: .regex), filePath: "test"
                    )
                    if matches.map(\.line) != [1, 2] { return false }
                }
                return true
            }
        }
        for await success in group { #expect(success) }
    }
}

@Test func structuredTextUsesItsLexerAndFixedKeywordSlots() throws {
    let modelURL = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "upstream/notepad-plus-plus/PowerEditor/src/langs.model.xml")
    let catalog = try LanguageCatalog.load(from: modelURL)
    let language = try #require(catalog.language(named: "fcST"))
    #expect(language.displayName == "Structured Text")
    #expect(language.lexillaLexerName == "fcST")
    #expect(language.extensions.contains("stx"))
    #expect(language.scintillaKeywordSets.map(\.index) == [0, 1, 2, 3])
    let sparse = LanguageDefinition(name: "fcST", keywordGroups: ["instre1": ["if"], "type4": ["pragma"]])
    #expect(sparse.scintillaKeywordSets.map(\.index) == [0, 5])
}

@Test func streamDirectorySearchRespectsGitIgnoreHiddenFilesBinarySkipAndLimit() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "find-stream-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    try """
    ignored.txt
    ignoredDir/
    *.log
    !keep.log
    """.write(to: root.appending(path: ".gitignore"), atomically: true, encoding: .utf8)

    try "needle one\nneedle two\n".write(to: root.appending(path: "visible.txt"), atomically: true, encoding: .utf8)
    try "needle ignored\n".write(to: root.appending(path: "ignored.txt"), atomically: true, encoding: .utf8)
    try "needle log\n".write(to: root.appending(path: "drop.log"), atomically: true, encoding: .utf8)
    try "needle keep\n".write(to: root.appending(path: "keep.log"), atomically: true, encoding: .utf8)
    try "needle hidden\n".write(to: root.appending(path: ".secret.txt"), atomically: true, encoding: .utf8)

    let ignoredDir = root.appending(path: "ignoredDir")
    try FileManager.default.createDirectory(at: ignoredDir, withIntermediateDirectories: true)
    try "needle inside ignored dir\n".write(to: ignoredDir.appending(path: "file.txt"), atomically: true, encoding: .utf8)

    // Binary file containing NUL bytes + needle text
    var binaryData = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00])
    binaryData.append("needle binary".data(using: .utf8)!)
    try binaryData.write(to: root.appending(path: "image.dat"))

    let collectedBatches = OSAllocatedUnfairLock(initialState: [[FindInFilesMatch]]())
    let summary = FindInFilesSearch.streamSearchInDirectory(
        root,
        query: "needle",
        filters: [],
        matchCase: true,
        wholeWord: false,
        directoryOptions: .init(respectGitIgnore: true, includeHiddenFiles: false, followSymlinks: false, maxResults: 100, skipBinaryFiles: true),
        batchSize: 1,
        onBatch: { batch in
            collectedBatches.withLock { $0.append(batch) }
        }
    )

    #expect(!summary.reachedLimit)
    #expect(Set(summary.matches.map { URL(fileURLWithPath: $0.filePath).lastPathComponent }) == ["keep.log", "visible.txt"])
    #expect(summary.matches.count == 3)
    #expect(collectedBatches.withLock { $0 }.flatMap { $0 } == summary.matches)

    // Verify result cap
    let capped = FindInFilesSearch.streamSearchInDirectory(
        root,
        query: "needle",
        filters: [],
        matchCase: true,
        wholeWord: false,
        directoryOptions: .init(respectGitIgnore: true, includeHiddenFiles: false, maxResults: 2),
        batchSize: 1,
        onBatch: { _ in }
    )
    #expect(capped.reachedLimit)
    #expect(capped.matches.count == 2)

    // Verify includeHiddenFiles = true finds .secret.txt while still respecting .gitignore
    let withHidden = FindInFilesSearch.searchInDirectory(
        root,
        query: "needle",
        filters: [],
        matchCase: true,
        wholeWord: false,
        directoryOptions: .init(respectGitIgnore: true, includeHiddenFiles: true, maxResults: 100)
    )
    #expect(Set(withHidden.map { URL(fileURLWithPath: $0.filePath).lastPathComponent }) == [".secret.txt", "keep.log", "visible.txt"])
}

@Test func streamDirectorySearchPreventsSymlinkCycle() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "find-symlink-\(UUID().uuidString)")
    let sub = root.appending(path: "sub")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    try "needle loop\n".write(to: sub.appending(path: "a.txt"), atomically: true, encoding: .utf8)
    let loopLink = sub.appending(path: "loop")
    try FileManager.default.createSymbolicLink(at: loopLink, withDestinationURL: root)

    let defaultMatches = FindInFilesSearch.searchInDirectory(
        root,
        query: "needle",
        filters: [],
        matchCase: true,
        wholeWord: false,
        directoryOptions: .init(followSymlinks: false)
    )
    #expect(defaultMatches.count == 1)

    let followMatches = FindInFilesSearch.searchInDirectory(
        root,
        query: "needle",
        filters: [],
        matchCase: true,
        wholeWord: false,
        directoryOptions: .init(followSymlinks: true)
    )
    #expect(followMatches.count == 1)
}
