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

@Test func legacyDetectionBoundsSampleAndValidatesTheEntireFile() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
    defer { try? FileManager.default.removeItem(at: url) }
    let header = String(repeating: "ASCII header\r\n", count: 2048)
    let body = String(repeating: "第一章中文小说。", count: 1024)
    let text = header + body + "\r\n尾声"
    var data = try #require(text.data(using: .gbkEncoding))
    let sample = LegacyEncodingDetector.detectionSample(in: data)
    #expect(sample.count <= 8192)
    #expect(sample.first == body.data(using: .gbkEncoding)?.first)
    try data.write(to: url)
    let file = try TextFileCodec.read(url, openAnsiAsUtf8: true)
    #expect(file.encoding == .gbkEncoding)
    #expect(file.text == text)
    #expect(file.lineEnding == .crlf)

    // A valid prefix must not silently mask a truncated character beyond the sample.
    data.append(0x81)
    try data.write(to: url)
    #expect(try TextFileCodec.read(url).encoding != .gbkEncoding)
}

@Test func legacyDetectionHandlesSplitGB18030Characters() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
    defer { try? FileManager.default.removeItem(at: url) }
    for split in 1...3 {
        let prefix = String(repeating: "中", count: (LegacyEncodingDetector.sampleLimit - split) / 2)
        let text = prefix + (split == 2 ? "" : "A") + "𠮷" + String(repeating: "中文小说", count: 1024)
        let data = try #require(text.data(using: .gbkEncoding))
        try data.write(to: url)
        let file = try TextFileCodec.read(url)
        #expect(file.encoding == .gbkEncoding)
        #expect(file.text == text)
    }
}
