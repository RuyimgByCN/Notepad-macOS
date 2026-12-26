import AppKit
import NotepadMacCore
import Testing
@testable import NotepadMac

// Issue #1. Include synchronous editor setup, not just the encoding detector.
// For a local size sweep run GBK_OPEN_EXTENDED=1 swift test --filter gbkNovelOpen
@MainActor
@Test func gbkNovelOpen() throws {
    _ = NSApplication.shared
    let suite = "test.gbkOpen.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = PreferencesStore(defaults: defaults)
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
    defer { try? FileManager.default.removeItem(at: url) }
    let line = "第一章 春风又绿江南岸。夜色渐深，窗外下起了小雨。少年推开木门，忽然听见远处有人喊道：“等等我！”他回头望去，只见一盏灯在小路上摇晃。\r\n"
    let lineBytes = try #require(line.data(using: .gbkEncoding))
    let extended = ProcessInfo.processInfo.environment["GBK_OPEN_EXTENDED"] == "1"
    for size in extended ? [4, 10, 50] : [4] {
        try autoreleasepool {
            let text = String(repeating: line, count: size * 1024 * 1024 / lineBytes.count)
            let bytes = try #require(text.data(using: .gbkEncoding))
            try bytes.write(to: url)

            let start = ContinuousClock.now
            let editor = try EditorWindowController(
                fileURL: url, languageCatalog: .fallback, styleCatalog: .empty, preferencesStore: preferences
            )
            let elapsed = start.duration(to: .now)
            defer { editor.closeDocumentTab(); editor.window?.close() }
            print("GBK editor open (\(bytes.count) bytes): \(elapsed)")
            // A generous budget catches the original multi-second stall without timing fixture setup.
            #expect(elapsed < .seconds(3 * size / 4))
            #expect(!editor.isLargeFile)
            #expect(editor.encodingDisplayName == TextEncodingOption.gbk.displayName)
            #expect(editor.editorSurface.text == text)
        }
    }
}
