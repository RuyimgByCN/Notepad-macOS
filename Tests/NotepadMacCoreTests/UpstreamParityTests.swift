import Foundation
import Testing
@testable import NotepadMacCore

@Test func importedStyleRejectsInvalidSizesAndFallsBackToTheme() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let sizes = [-1, 0, 1, 12, 99, 100, Int.max]
    let styles = sizes.enumerated().map { index, size in
        #"<WordsStyle name="test" styleID="\#(index)" fontSize="\#(size)"/>"#
    }.joined()
    try #"<NotepadPlus><LexerStyles><LexerType name="r">\#(styles)</LexerType></LexerStyles></NotepadPlus>"#
        .write(to: url, atomically: true, encoding: .utf8)
    let catalog = try StyleCatalog.load(from: url)
    let lexer = try #require(catalog.lexer(named: "r"))
    #expect(lexer.styles.map(\.fontSize) == [nil, nil, 1, 12, 99, nil, nil])
    let base = try #require(lexer.styles.first { $0.fontSize == 12 })
    #expect(base.applying(StyleOverride(fontSize: -5)).fontSize == 12)
}

@Test func preVersionedDelimitersPadShortListsAndPreserveModernSlots() throws {
    func parse(_ raw: String, version: String = "") throws -> UserDefinedLanguage {
        let xml = """
        <UserLang name="Sample" ext="smp" \(version)>
          <KeywordLists><Keywords name="Keywords1">one</Keywords><Keywords name="Delimiters">\(raw)</Keywords></KeywordLists>
        </UserLang>
        """
        return try UserDefinedLanguageIO.importLanguage(from: xml)
    }
    for raw in ["", "(", "([", "([{", "([{)", "([{)]", "([{)]}"] {
        let language = try parse(raw)
        let normalized = try #require(language.additionalKeywordLists["Delimiters"])
        let slots = normalized.split(separator: " ")
        try #require(slots.count == 24)
        for (i, slot) in [0, 3, 6, 2, 5, 8].enumerated() {
            let expected = i < raw.count ? String(Array(raw)[i]) : ""
            #expect(String(slots[slot].dropFirst(2)) == expected)
        }
        let again = try UserDefinedLanguageIO.importLanguage(from: UserDefinedLanguageIO.exportLanguage(language))
        #expect(again.additionalKeywordLists["Delimiters"] == normalized)
    }
    #expect(try parse("00(", version: #"udlVersion="2.1""#).additionalKeywordLists["Delimiters"] == "00(")
}

@Test func nonMatchingInlineAPIHasNoFallbackAndKeepsCaseInsensitiveMatches() {
    let keywords = (0..<5000).map { AutoCompletionKeyword(name: "function\($0)", isFunction: true) }
    let catalog = AutoCompletionCatalog(languageDisplayName: "API", keywords: keywords)
    #expect(catalog.inlineCandidates(prefix: "absent").isEmpty)
    #expect(catalog.inlineCandidates(prefix: "functionX").isEmpty)
    #expect(catalog.inlineCandidates(prefix: "FUNCTION4999") == ["function4999"])
    #expect(catalog.inlineCandidates(prefix: "function4999").isEmpty)
    #expect(catalog.inlineCandidates(prefix: "function49").count == 110)
}
