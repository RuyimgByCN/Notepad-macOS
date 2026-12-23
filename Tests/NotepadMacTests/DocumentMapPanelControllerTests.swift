import Testing
@testable import NotepadMac

@Test func documentMapEntryBuildsLinePreviewsAndLocations() {
    let entries = DocumentMapEntry.entries(in: "alpha\nbravo\ncharlie")

    #expect(entries == [
        DocumentMapEntry(line: 1, utf16Location: 0, preview: "alpha"),
        DocumentMapEntry(line: 2, utf16Location: 6, preview: "bravo"),
        DocumentMapEntry(line: 3, utf16Location: 12, preview: "charlie")
    ])
}

@Test func documentMapEntryPreservesEmptyTrailingLineAfterFinalNewline() {
    let entries = DocumentMapEntry.entries(in: "alpha\r\nbravo\r\n")

    #expect(entries == [
        DocumentMapEntry(line: 1, utf16Location: 0, preview: "alpha"),
        DocumentMapEntry(line: 2, utf16Location: 7, preview: "bravo"),
        DocumentMapEntry(line: 3, utf16Location: 14, preview: "")
    ])
}

@MainActor
@Test func documentMapSampledEntriesPreserveEndpointsAndNearestHighlightLookup() {
    let sampled = DocumentMapEntry.sampledEntries(lineCount: 100_000, maxEntries: 500) { zeroBased in
        "Line \(zeroBased + 1)"
    }

    #expect(sampled.count == 500)
    #expect(sampled.first?.line == 1)
    #expect(sampled.first?.utf16Location == -1)
    #expect(sampled.first?.preview == "Line 1")
    #expect(sampled.last?.line == 100_000)
    #expect(sampled.last?.preview == "Line 100000")

    let midIdx = DocumentMapPanelController.nearestEntryIndex(in: sampled, forLine: 50_000)
    #expect(sampled[midIdx].line >= 49_700 && sampled[midIdx].line <= 50_300)
}
