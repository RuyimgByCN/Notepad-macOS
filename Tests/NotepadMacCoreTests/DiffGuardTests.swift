import Foundation
import Testing
@testable import NotepadMacCore

@Test func diffGuardAllowsPlainTextChineseUTF8AndUTF16BOM() throws {
    #expect(!DiffGuard.isLikelyBinary("Hello\n世界\t\r\n".data(using: .utf8)!))

    let utf16 = Data([0xFF, 0xFE, 0x48, 0x00, 0x69, 0x00])
    #expect(!DiffGuard.isLikelyBinary(utf16))

    try DiffGuard.validateText("line 1\nline 2", title: "sample.txt")
}

@Test func diffGuardRejectsBinaryAndOversizedContent() throws {
    let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
    #expect(DiffGuard.isLikelyBinary(pngHeader))

    let controlHeavy = Data(repeating: 0x03, count: 64)
    #expect(DiffGuard.isLikelyBinary(controlHeavy))

    #expect(throws: DiffValidationError.binaryContent(title: "nul.txt")) {
        try DiffGuard.validateText("abc\0def", title: "nul.txt")
    }

    #expect(throws: DiffValidationError.exceedsSizeLimit(title: "big.txt", actualBytes: 12, limitBytes: 10)) {
        try DiffGuard.validateText("123456789012", title: "big.txt", maxBytes: 10)
    }

    let tmpDir = FileManager.default.temporaryDirectory.appending(path: "diffguard-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let binURL = tmpDir.appending(path: "blob.bin")
    try pngHeader.write(to: binURL)
    #expect(throws: DiffValidationError.binaryContent(title: "blob.bin")) {
        try DiffGuard.validateFile(at: binURL)
    }

    let largeURL = tmpDir.appending(path: "large.txt")
    try Data(repeating: 0x41, count: 100).write(to: largeURL)
    #expect(throws: DiffValidationError.exceedsSizeLimit(title: "large.txt", actualBytes: 100, limitBytes: 50)) {
        try DiffGuard.validateFile(at: largeURL, maxBytes: 50)
    }
}
