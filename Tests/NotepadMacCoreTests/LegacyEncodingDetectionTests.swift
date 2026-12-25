import Foundation
import Testing
@testable import NotepadMacCore

@Test func legacyDetectionReopensGBKWithoutConversion() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
    defer { try? FileManager.default.removeItem(at: url) }
    // “中文小说” is also valid CP1252. Use fixed bytes independent of the encoder.
    let original = Data([0xD6, 0xD0, 0xCE, 0xC4, 0xD0, 0xA1, 0xCB, 0xB5])
    try original.write(to: url)
    let loaded = try TextFileCodec.read(url)
    #expect(loaded.encoding == .gbkEncoding)
    #expect(loaded.text == "中文小说")
    #expect(try LargeFileLoader.inspectFile(at: url).encoding == loaded.encoding)
    #expect(try TextFileCodec.read(url, forcingEncoding: .windowsCP1252).text == "ÖÐÎÄÐ¡Ëµ")
    try TextFileCodec.write(loaded.text, to: url, encoding: loaded.encoding, lineEnding: loaded.lineEnding)
    #expect(try Data(contentsOf: url) == original)
    #expect(try TextFileCodec.read(url, openAnsiAsUtf8: true).text == "中文小说")
}

@Test func legacyDetectionPreservesOtherEncodings() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
    defer { try? FileManager.default.removeItem(at: url) }
    let cases: [(String.Encoding, String)] = [
        (.gbkEncoding, "第一章 天地玄黄，宇宙洪荒。\r\n这是一本从网上下载的中文小说。"),
        (.gbkEncoding, "简体中文𠀀测试"),
        (.big5, "繁體中文小說，這是一段測試文字。"),
        (.shiftJIS, "日本語の文章です。今日は晴れです。"),
        (.EUC_KR, "한국어 문서입니다."),
        (.windowsCP1252, "café déjà vu"),
        (.windowsCP1252, "éè"),
        (.utf8, "中文小说"),
    ]
    for (encoding, text) in cases {
        let bytes = try #require(text.data(using: encoding))
        try bytes.write(to: url)
        let loaded = try TextFileCodec.read(url)
        // These Korean bytes fall in the shared EUC-KR / Windows-949 repertoire.
        let expected = encoding == .EUC_KR ? [encoding, .windowsCP949Encoding] : [encoding]
        #expect(expected.contains(loaded.encoding), "\(text)")
        #expect(loaded.text == text)
        #expect(!loaded.hasByteOrderMark)
        #expect(loaded.lineEnding == LineEnding.detect(in: text))
        try TextFileCodec.write(loaded.text, to: url, encoding: loaded.encoding, lineEnding: loaded.lineEnding)
        #expect(try Data(contentsOf: url) == bytes)
    }
}
