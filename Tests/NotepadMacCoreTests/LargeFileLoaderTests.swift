import Foundation
import os
import Testing
@testable import NotepadMacCore

@Test func largeFileLoaderInspectsUTF8AcrossChunkBoundaries() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "largefile-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Construct content > 200 bytes with 2/3/4-byte UTF-8 sequences and CRLF across 64-byte chunks
    let unit = "Hello 世界 😀\r\nSecond line 🌍\r\n"
    let text = String(repeating: unit, count: 6)
    var bytes = Data([0xEF, 0xBB, 0xBF])
    bytes.append(text.data(using: .utf8)!)
    let url = dir.appending(path: "bom-utf8.txt")
    try bytes.write(to: url)

    let progressCalls = OSAllocatedUnfairLock(initialState: 0)
    let inspection = try LargeFileLoader.inspectUTF8(at: url, chunkSize: 64) { _, _ in
        progressCalls.withLock { $0 += 1 }
    }

    #expect(inspection.hasByteOrderMark)
    #expect(inspection.contentOffset == 3)
    #expect(inspection.lineEnding == .crlf)
    #expect(inspection.isValidUTF8)
    #expect(inspection.byteCount == Int64(bytes.count))
    #expect(progressCalls.withLock { $0 } > 1)

    // Verify chunk streaming never splits multi-byte characters and round-trips byte-for-byte
    var reconstructed = Data()
    try LargeFileLoader.streamUTF8Chunks(at: url, contentOffset: inspection.contentOffset, chunkSize: 64) { chunk in
        #expect(String(data: chunk, encoding: .utf8) != nil)
        reconstructed.append(chunk)
    }
    #expect(String(data: reconstructed, encoding: .utf8) == text)
}

@Test func largeFileLoaderDetectsInvalidUTF8AndMixedLineEndings() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "largefile-bad-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let invalidURL = dir.appending(path: "invalid.txt")
    let raw = Data([0x61, 0x0D, 0x62, 0x0D, 0xFF, 0xFE, 0x63])
    try raw.write(to: invalidURL)

    let inspection = try LargeFileLoader.inspectUTF8(at: invalidURL, chunkSize: 2)
    #expect(!inspection.isValidUTF8)
    #expect(inspection.lineEnding == .cr)
    #expect(!inspection.hasByteOrderMark)
}

@Test func largeFileLoaderHonorsTaskCancellation() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "largefile-cancel-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let url = dir.appending(path: "cancel.txt")
    try Data(repeating: 0x41, count: 4096).write(to: url)

    let task = Task.detached {
        while !Task.isCancelled { await Task.yield() }
        return try LargeFileLoader.inspectUTF8(at: url, chunkSize: 64)
    }
    task.cancel()
    await #expect(throws: CancellationError.self) {
        _ = try await task.value
    }
}

@Test func largeFileLoaderStreamsGBKWithUnbrokenMultiByteAndFourByteChars() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "largefile-gbk-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Unbroken Chinese text (no spaces/newlines inside lines) + 4-byte GB18030 character 𠮷 + CRLF
    let line = String(repeating: "中文测试数据字符编码", count: 12) + "𠮷"
    let text = "\(line)\r\n\(line)\r\n"
    let rawData = try #require(text.data(using: .gbkEncoding))
    let url = dir.appending(path: "gbk-sample.txt")
    try rawData.write(to: url)

    let inspection = try LargeFileLoader.inspectFile(at: url, chunkSize: 64)
    #expect(!inspection.isDirectUTF8)
    #expect(inspection.encoding == .gbkEncoding)
    #expect(!inspection.hasByteOrderMark)
    #expect(inspection.lineEnding == .crlf)

    // Use 65-byte chunks (odd boundary!) to force mid-character splits in unbroken CJK text.
    var utf8Out = Data()
    let meta = try LargeFileLoader.streamDecodedUTF8Chunks(
        at: url,
        encoding: inspection.encoding,
        contentOffset: inspection.contentOffset,
        chunkSize: 65
    ) { chunk in
        #expect(String(data: chunk, encoding: .utf8) != nil)
        utf8Out.append(chunk)
    }
    #expect(meta.lineEnding == .crlf)
    #expect(!meta.hasByteOrderMark)
    #expect(String(data: utf8Out, encoding: .utf8) == text)

    // Round-trip streaming write back to GBK
    let savedURL = dir.appending(path: "gbk-saved.txt")
    try LargeFileLoader.writeStreamingUTF8(
        to: savedURL,
        encoding: .gbkEncoding,
        lineEnding: .crlf,
        includeByteOrderMark: false
    ) { emit in
        var offset = 0
        while offset < utf8Out.count {
            let end = min(utf8Out.count, offset + 64)
            // Find UTF-8 boundary
            var len = end - offset
            if end < utf8Out.count {
                while len > 0 && (utf8Out[offset + len] & 0xC0 == 0x80) {
                    len -= 1
                }
            }
            let slice = Array(utf8Out[offset..<(offset + len)])
            try slice.withUnsafeBufferPointer { buf in
                try emit(buf)
            }
            offset += len
        }
    }
    #expect(try Data(contentsOf: savedURL) == rawData)
}

@Test func largeFileLoaderStreamsCJKBig5ShiftJisEucJpEucKrWindows949() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "largefile-cjk-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let cases: [(String, String.Encoding, String)] = [
        ("big5.txt", .big5, String(repeating: "繁體中文測試編碼資料", count: 15)),
        ("sjis.txt", .shiftJIS, String(repeating: "日本語テスト文字列データ", count: 15)),
        ("eucjp.txt", .japaneseEUC, String(repeating: "日本語ＥＵＣテストデータ", count: 15)),
        ("euckr.txt", .EUC_KR, String(repeating: "한국어테스트문자열데이터", count: 15)),
        ("cp949.txt", .windowsCP949Encoding, String(repeating: "한글데이터똠방각하", count: 15)),
    ]

    for (name, encoding, text) in cases {
        let raw = try #require(text.data(using: encoding))
        let url = dir.appending(path: name)
        try raw.write(to: url)

        var utf8Out = Data()
        _ = try LargeFileLoader.streamDecodedUTF8Chunks(at: url, encoding: encoding, chunkSize: 67) { chunk in
            #expect(String(data: chunk, encoding: .utf8) != nil)
            utf8Out.append(chunk)
        }
        #expect(String(data: utf8Out, encoding: .utf8) == text)

        let outURL = dir.appending(path: "out-\(name)")
        try LargeFileLoader.writeStreamingUTF8(
            to: outURL,
            encoding: encoding,
            lineEnding: .lf,
            includeByteOrderMark: false
        ) { emit in
            try utf8Out.withUnsafeBytes { rawBuf in
                try emit(rawBuf.bindMemory(to: UInt8.self))
            }
        }
        #expect(try Data(contentsOf: outURL) == raw)
    }
}

@Test func largeFileLoaderStreamsUTF16SurrogatePairsAcrossOddAndBoundaryChunks() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "largefile-utf16-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Put 4-byte emoji surrogate pairs right at 64/65-byte boundaries!
    let text = String(repeating: "A😀B🚀C", count: 40) + "\r\nLine2"

    for (encoding, bom): (String.Encoding, [UInt8]) in [
        (.utf16LittleEndian, [0xFF, 0xFE]),
        (.utf16BigEndian, [0xFE, 0xFF]),
    ] {
        let payload = try #require(text.data(using: encoding))
        var fileData = Data(bom)
        fileData.append(payload)
        let url = dir.appending(path: "utf16-\(encoding.rawValue).txt")
        try fileData.write(to: url)

        let inspection = try LargeFileLoader.inspectFile(at: url, chunkSize: 65)
        #expect(!inspection.isDirectUTF8)
        #expect(inspection.encoding == encoding)
        #expect(inspection.hasByteOrderMark)
        #expect(inspection.contentOffset == 2)
        #expect(inspection.lineEnding == .crlf)

        var utf8Out = Data()
        let meta = try LargeFileLoader.streamDecodedUTF8Chunks(
            at: url,
            encoding: .utf16,
            chunkSize: 65
        ) { chunk in
            #expect(String(data: chunk, encoding: .utf8) != nil)
            utf8Out.append(chunk)
        }
        #expect(meta.hasByteOrderMark)
        #expect(meta.lineEnding == .crlf)
        #expect(String(data: utf8Out, encoding: .utf8) == text)

        // Write back as `.utf16` with BOM in 2 separate UTF-8 chunks; BOM must appear only once!
        let outURL = dir.appending(path: "out-\(encoding.rawValue).txt")
        try LargeFileLoader.writeStreamingUTF8(
            to: outURL,
            encoding: encoding,
            lineEnding: .crlf,
            includeByteOrderMark: true
        ) { emit in
            let mid = utf8Out.count / 2
            var split = mid
            while split > 0 && (utf8Out[split] & 0xC0 == 0x80) {
                split -= 1
            }
            let p1 = Array(utf8Out[..<split])
            let p2 = Array(utf8Out[split...])
            try p1.withUnsafeBufferPointer { try emit($0) }
            try p2.withUnsafeBufferPointer { try emit($0) }
        }
        #expect(try Data(contentsOf: outURL) == fileData)
    }

    // Also test BOM-less UTF-16 LE detection
    let noBOMText = "Hello world\nSecond line\nThird line\n"
    let noBOMData = try #require(noBOMText.data(using: .utf16LittleEndian))
    let noBOMURL = dir.appending(path: "utf16-nobom.txt")
    try noBOMData.write(to: noBOMURL)
    let noBOMInspect = try LargeFileLoader.inspectFile(at: noBOMURL)
    #expect(noBOMInspect.encoding == .utf16LittleEndian)
    #expect(!noBOMInspect.hasByteOrderMark)
    #expect(noBOMInspect.contentOffset == 0)
}

@Test func largeFileLoaderStreamsSingleByteCustomCodePagesSplitEOLAndFailureSafety() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "largefile-oem-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Custom code pages (OEM 720, OEM 858, OEM 861) + Windows-1252
    let samples: [(TextEncodingOption, String)] = [
        (.dosCP720, String(repeating: "مرحبا 123 ", count: 16)),
        (.dosCP858, String(repeating: "café €100 ", count: 16)),
        (.dosCP861, String(repeating: "Þórður á Íslandi ", count: 16)),
        (.windowsCP1252, String(repeating: "résumé naïve café ", count: 16)),
    ]

    for (option, text) in samples {
        let encoded = try #require(TextFileCodec.encode(text, encoding: option.encoding))
        let url = dir.appending(path: "\(option.rawValue).txt")
        try encoded.write(to: url)

        var utf8Out = Data()
        _ = try LargeFileLoader.streamDecodedUTF8Chunks(at: url, encoding: option.encoding, chunkSize: 64) { chunk in
            utf8Out.append(chunk)
        }
        #expect(String(data: utf8Out, encoding: .utf8) == text)

        let outURL = dir.appending(path: "out-\(option.rawValue).txt")
        try LargeFileLoader.writeStreamingUTF8(
            to: outURL,
            encoding: option.encoding,
            lineEnding: .lf,
            includeByteOrderMark: false
        ) { emit in
            try utf8Out.withUnsafeBytes { try emit($0.bindMemory(to: UInt8.self)) }
        }
        #expect(try Data(contentsOf: outURL) == encoded)
    }

    // Split CRLF across chunk boundary (`\r` at end of chunk 1, `\n` at start of chunk 2)
    let splitURL = dir.appending(path: "split-eol.txt")
    try LargeFileLoader.writeStreamingUTF8(
        to: splitURL,
        encoding: .utf8,
        lineEnding: .crlf,
        includeByteOrderMark: false
    ) { emit in
        try Array("alpha\r".utf8).withUnsafeBufferPointer { try emit($0) }
        try Array("\nbeta\r".utf8).withUnsafeBufferPointer { try emit($0) }
    }
    #expect(try Data(contentsOf: splitURL) == Data("alpha\r\nbeta\r\n".utf8))

    // Failure safety: unrepresentable characters must throw and leave original file intact
    let guardedURL = dir.appending(path: "guarded.txt")
    try Data("ORIGINAL".utf8).write(to: guardedURL)
    #expect(throws: TextFileCodec.ReadError.unsupportedEncoding) {
        try LargeFileLoader.writeStreamingUTF8(
            to: guardedURL,
            encoding: .ascii,
            lineEnding: .lf,
            includeByteOrderMark: false
        ) { emit in
            try Array("中文".utf8).withUnsafeBufferPointer { try emit($0) }
        }
    }
    #expect(try Data(contentsOf: guardedURL) == Data("ORIGINAL".utf8))
}
