import Foundation

/// Streaming UTF-8 inspection and chunked reading utilities for large files.
public enum LargeFileLoader {
    public static let defaultChunkSize = 2 * 1024 * 1024
    public static let recommendedReadOnlyByteThreshold: Int64 = 256 * 1024 * 1024

    public struct FileEncodingInspection: Sendable, Equatable {
        public let byteCount: Int64
        public let encoding: String.Encoding
        public let hasByteOrderMark: Bool
        public let contentOffset: Int
        public let lineEnding: LineEnding
        public let isDirectUTF8: Bool

        public init(
            byteCount: Int64,
            encoding: String.Encoding,
            hasByteOrderMark: Bool,
            contentOffset: Int,
            lineEnding: LineEnding,
            isDirectUTF8: Bool
        ) {
            self.byteCount = byteCount
            self.encoding = encoding
            self.hasByteOrderMark = hasByteOrderMark
            self.contentOffset = contentOffset
            self.lineEnding = lineEnding
            self.isDirectUTF8 = isDirectUTF8
        }
    }

    public struct UTF8InspectionResult: Sendable, Equatable {
        public let byteCount: Int64
        public let hasByteOrderMark: Bool
        public let contentOffset: Int
        public let lineEnding: LineEnding
        public let isValidUTF8: Bool

        public init(
            byteCount: Int64,
            hasByteOrderMark: Bool,
            contentOffset: Int,
            lineEnding: LineEnding,
            isValidUTF8: Bool
        ) {
            self.byteCount = byteCount
            self.hasByteOrderMark = hasByteOrderMark
            self.contentOffset = contentOffset
            self.lineEnding = lineEnding
            self.isValidUTF8 = isValidUTF8
        }
    }

    public static func inspectUTF8(
        at url: URL,
        chunkSize: Int = defaultChunkSize,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) throws -> UTF8InspectionResult {
        let totalSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let effectiveChunk = max(64, chunkSize)
        var bytesReadTotal: Int64 = 0
        var hasBOM = false
        var contentOffset = 0
        var isFirstChunk = true
        var prefixBuffer = Data()

        var expectedContinuations = 0
        var continuationIndex = 0
        var leadByte: UInt8 = 0
        var isValidUTF8 = true

        var crlfCount = 0
        var lfCount = 0
        var crCount = 0
        var pendingCR = false

        func processBytes(_ bytes: UnsafeBufferPointer<UInt8>, startIndex: Int) {
            var i = startIndex
            while i < bytes.count {
                let byte = bytes[i]
                i += 1

                if byte == 0x0D {
                    if pendingCR { crCount += 1 }
                    pendingCR = true
                } else if byte == 0x0A {
                    if pendingCR {
                        crlfCount += 1
                        pendingCR = false
                    } else {
                        lfCount += 1
                    }
                } else if pendingCR {
                    crCount += 1
                    pendingCR = false
                }

                guard isValidUTF8 else { continue }

                if expectedContinuations > 0 {
                    guard byte & 0xC0 == 0x80 else {
                        isValidUTF8 = false
                        continue
                    }
                    if continuationIndex == 1 {
                        if (leadByte == 0xE0 && byte < 0xA0) ||
                            (leadByte == 0xED && byte > 0x9F) ||
                            (leadByte == 0xF0 && byte < 0x90) ||
                            (leadByte == 0xF4 && byte > 0x8F) {
                            isValidUTF8 = false
                            continue
                        }
                    }
                    expectedContinuations -= 1
                    continuationIndex += 1
                    continue
                }

                if byte < 0x80 {
                    continue
                } else if byte >= 0xC2, byte <= 0xDF {
                    leadByte = byte
                    expectedContinuations = 1
                    continuationIndex = 1
                } else if byte >= 0xE0, byte <= 0xEF {
                    leadByte = byte
                    expectedContinuations = 2
                    continuationIndex = 1
                } else if byte >= 0xF0, byte <= 0xF4 {
                    leadByte = byte
                    expectedContinuations = 3
                    continuationIndex = 1
                } else {
                    isValidUTF8 = false
                }
            }
        }

        while true {
            if Task.isCancelled {
                throw CancellationError()
            }
            guard let chunk = try handle.read(upToCount: effectiveChunk), !chunk.isEmpty else {
                break
            }
            bytesReadTotal += Int64(chunk.count)

            if isFirstChunk {
                prefixBuffer.append(chunk)
                if prefixBuffer.count < 3 && bytesReadTotal < totalSize {
                    onProgress?(bytesReadTotal, totalSize)
                    continue
                }
                isFirstChunk = false
                if prefixBuffer.starts(with: [0xEF, 0xBB, 0xBF]) {
                    hasBOM = true
                    contentOffset = 3
                }
                prefixBuffer.withUnsafeBytes { raw in
                    let buf = raw.bindMemory(to: UInt8.self)
                    processBytes(buf, startIndex: contentOffset)
                }
                prefixBuffer.removeAll(keepingCapacity: false)
            } else {
                chunk.withUnsafeBytes { raw in
                    let buf = raw.bindMemory(to: UInt8.self)
                    processBytes(buf, startIndex: 0)
                }
            }

            onProgress?(bytesReadTotal, max(totalSize, bytesReadTotal))
        }

        if isFirstChunk && !prefixBuffer.isEmpty {
            if prefixBuffer.starts(with: [0xEF, 0xBB, 0xBF]) {
                hasBOM = true
                contentOffset = 3
            }
            prefixBuffer.withUnsafeBytes { raw in
                let buf = raw.bindMemory(to: UInt8.self)
                processBytes(buf, startIndex: contentOffset)
            }
        }

        if expectedContinuations > 0 {
            isValidUTF8 = false
        }
        if pendingCR {
            crCount += 1
        }

        let lineEnding: LineEnding
        if crlfCount == 0 && lfCount == 0 && crCount == 0 {
            lineEnding = .lf
        } else if crlfCount >= lfCount && crlfCount >= crCount {
            lineEnding = .crlf
        } else {
            lineEnding = lfCount >= crCount ? .lf : .cr
        }

        return UTF8InspectionResult(
            byteCount: bytesReadTotal,
            hasByteOrderMark: hasBOM,
            contentOffset: contentOffset,
            lineEnding: lineEnding,
            isValidUTF8: isValidUTF8
        )
    }

    /// Streams UTF-8 file bytes starting from `contentOffset`, aligning chunk boundaries
    /// so multi-byte UTF-8 characters are never split across chunks.
    public static func streamUTF8Chunks(
        at url: URL,
        contentOffset: Int,
        chunkSize: Int = 4 * 1024 * 1024,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil,
        onChunk: (Data) -> Void
    ) throws {
        let totalSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let safeOffset = max(0, contentOffset)
        if safeOffset > 0 {
            try handle.seek(toOffset: UInt64(safeOffset))
        }

        let effectiveChunk = max(64, chunkSize)
        var carryover = Data()
        var processedBytes = Int64(safeOffset)

        while true {
            if Task.isCancelled {
                throw CancellationError()
            }
            guard let chunk = try handle.read(upToCount: effectiveChunk), !chunk.isEmpty else {
                break
            }

            var combined: Data
            if carryover.isEmpty {
                combined = chunk
            } else {
                combined = carryover
                combined.append(chunk)
                carryover.removeAll(keepingCapacity: true)
            }

            let splitIndex = utf8SafeSplitIndex(in: combined)
            if splitIndex < combined.count {
                carryover = Data(combined[splitIndex...])
                let ready = combined.prefix(splitIndex)
                if !ready.isEmpty {
                    onChunk(ready)
                }
            } else {
                onChunk(combined)
            }

            processedBytes += Int64(chunk.count)
            onProgress?(processedBytes, max(totalSize, processedBytes))
        }

        if !carryover.isEmpty {
            if Task.isCancelled {
                throw CancellationError()
            }
            onChunk(carryover)
        }
    }

    private static func utf8SafeSplitIndex(in data: Data) -> Int {
        let count = data.count
        guard count > 0 else { return 0 }

        // Look back at most 3 bytes to see if the trailing bytes form an incomplete sequence.
        let minScan = max(0, count - 4)
        var index = count - 1
        while index >= minScan {
            let byte = data[index]
            if byte & 0xC0 != 0x80 {
                let expectedLength: Int
                if byte < 0x80 {
                    expectedLength = 1
                } else if byte >= 0xC2 && byte <= 0xDF {
                    expectedLength = 2
                } else if byte >= 0xE0 && byte <= 0xEF {
                    expectedLength = 3
                } else if byte >= 0xF0 && byte <= 0xF4 {
                    expectedLength = 4
                } else {
                    expectedLength = 1
                }
                let available = count - index
                return available < expectedLength ? index : count
            }
            if index == minScan { break }
            index -= 1
        }
        return count
    }

    // MARK: - Multi-encoding streaming inspection, decoding, and atomic writing

    private static let encodingSampleByteLimit = 256 * 1024

    /// Inspects a file of any supported encoding using bounded head sampling and streaming
    /// UTF-8 validation without loading the entire file into a `String`.
    public static func inspectFile(
        at url: URL,
        openAnsiAsUtf8: Bool = false,
        chunkSize: Int = defaultChunkSize,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) throws -> FileEncodingInspection {
        let handle = try FileHandle(forReadingFrom: url)
        let sample = (try handle.read(upToCount: encodingSampleByteLimit)) ?? Data()
        try? handle.close()

        let fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? sample.count)

        if sample.isEmpty {
            return FileEncodingInspection(
                byteCount: 0,
                encoding: .utf8,
                hasByteOrderMark: false,
                contentOffset: 0,
                lineEnding: .lf,
                isDirectUTF8: true
            )
        }

        if sample.starts(with: [0xEF, 0xBB, 0xBF]) {
            let utf8 = try inspectUTF8(at: url, chunkSize: chunkSize, onProgress: onProgress)
            if utf8.isValidUTF8 {
                return FileEncodingInspection(
                    byteCount: utf8.byteCount,
                    encoding: .utf8,
                    hasByteOrderMark: true,
                    contentOffset: 3,
                    lineEnding: utf8.lineEnding,
                    isDirectUTF8: true
                )
            }
        }

        if sample.starts(with: [0xFF, 0xFE]) {
            let eol = detectLineEnding(inSample: sample.dropFirst(2), encoding: .utf16LittleEndian)
            return FileEncodingInspection(
                byteCount: fileSize,
                encoding: .utf16LittleEndian,
                hasByteOrderMark: true,
                contentOffset: 2,
                lineEnding: eol,
                isDirectUTF8: false
            )
        }

        if sample.starts(with: [0xFE, 0xFF]) {
            let eol = detectLineEnding(inSample: sample.dropFirst(2), encoding: .utf16BigEndian)
            return FileEncodingInspection(
                byteCount: fileSize,
                encoding: .utf16BigEndian,
                hasByteOrderMark: true,
                contentOffset: 2,
                lineEnding: eol,
                isDirectUTF8: false
            )
        }

        if sample.looksLikeUTF16LittleEndian {
            let eol = detectLineEnding(inSample: sample, encoding: .utf16LittleEndian)
            return FileEncodingInspection(
                byteCount: fileSize,
                encoding: .utf16LittleEndian,
                hasByteOrderMark: false,
                contentOffset: 0,
                lineEnding: eol,
                isDirectUTF8: false
            )
        }

        if sample.looksLikeUTF16BigEndian {
            let eol = detectLineEnding(inSample: sample, encoding: .utf16BigEndian)
            return FileEncodingInspection(
                byteCount: fileSize,
                encoding: .utf16BigEndian,
                hasByteOrderMark: false,
                contentOffset: 0,
                lineEnding: eol,
                isDirectUTF8: false
            )
        }

        let utf8 = try inspectUTF8(at: url, chunkSize: chunkSize, onProgress: onProgress)
        if utf8.isValidUTF8 {
            return FileEncodingInspection(
                byteCount: utf8.byteCount,
                encoding: .utf8,
                hasByteOrderMark: utf8.hasByteOrderMark,
                contentOffset: utf8.contentOffset,
                lineEnding: utf8.lineEnding,
                isDirectUTF8: true
            )
        }

        let isTruncatedSample = fileSize > Int64(sample.count)
        let detected = detectLegacyEncoding(inSample: sample, isTruncatedSample: isTruncatedSample)
        let eol = detectLineEnding(inSample: sample, encoding: detected)
        _ = openAnsiAsUtf8 // Valid UTF-8 already succeeded above.

        return FileEncodingInspection(
            byteCount: fileSize,
            encoding: detected,
            hasByteOrderMark: false,
            contentOffset: 0,
            lineEnding: eol,
            isDirectUTF8: false
        )
    }

    /// Streams any supported encoding from `url` as valid, character-aligned UTF-8 byte chunks.
    @discardableResult
    public static func streamDecodedUTF8Chunks(
        at url: URL,
        encoding: String.Encoding,
        contentOffset: Int? = nil,
        chunkSize: Int = defaultChunkSize,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil,
        onChunk: (Data) -> Void
    ) throws -> (lineEnding: LineEnding, hasByteOrderMark: Bool) {
        let totalSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        var eolCounter = StreamingLineEndingCounter()

        if encoding == .utf8 {
            let header = readPrefix(at: url, count: 3)
            let hasBOM = header.starts(with: [0xEF, 0xBB, 0xBF])
            let effectiveOffset = contentOffset ?? (hasBOM ? 3 : 0)
            try streamUTF8Chunks(
                at: url,
                contentOffset: effectiveOffset,
                chunkSize: max(64, chunkSize),
                onProgress: onProgress
            ) { chunk in
                eolCounter.consumeUTF8(chunk)
                onChunk(chunk)
            }
            return (eolCounter.finalize(), hasBOM)
        }

        if encoding == .utf16 || encoding == .utf16LittleEndian || encoding == .utf16BigEndian {
            let header = readPrefix(at: url, count: 2)
            let hasLEBOM = header.starts(with: [0xFF, 0xFE])
            let hasBEBOM = header.starts(with: [0xFE, 0xFF])
            let hasBOM = hasLEBOM || hasBEBOM
            let effectiveOffset = contentOffset ?? (hasBOM ? 2 : 0)

            let decodeEncoding: String.Encoding
            switch encoding {
            case .utf16LittleEndian:
                decodeEncoding = .utf16LittleEndian
            case .utf16BigEndian:
                decodeEncoding = .utf16BigEndian
            default:
                decodeEncoding = hasBEBOM ? .utf16BigEndian : .utf16LittleEndian
            }
            let isLittleEndian = decodeEncoding == .utf16LittleEndian

            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            if effectiveOffset > 0 {
                try handle.seek(toOffset: UInt64(effectiveOffset))
            }

            let effectiveChunk = max(64, chunkSize)
            var carryover = Data()
            var processedBytes = Int64(effectiveOffset)

            while true {
                if Task.isCancelled { throw CancellationError() }
                guard let chunk = try handle.read(upToCount: effectiveChunk), !chunk.isEmpty else {
                    break
                }
                var combined = carryover
                if combined.isEmpty {
                    combined = chunk
                } else {
                    combined.append(chunk)
                    carryover.removeAll(keepingCapacity: true)
                }

                let splitIndex = utf16SafeSplitIndex(in: combined, isLittleEndian: isLittleEndian)
                if splitIndex < combined.count {
                    carryover = Data(combined[splitIndex...])
                }
                if splitIndex > 0 {
                    let ready = combined.prefix(splitIndex)
                    guard let decoded = String(data: ready, encoding: decodeEncoding) else {
                        throw TextFileCodec.ReadError.unsupportedEncoding
                    }
                    let utf8 = Data(decoded.utf8)
                    if !utf8.isEmpty {
                        eolCounter.consumeUTF8(utf8)
                        onChunk(utf8)
                    }
                }
                processedBytes += Int64(chunk.count)
                onProgress?(processedBytes, max(totalSize, processedBytes))
            }

            if !carryover.isEmpty {
                if Task.isCancelled { throw CancellationError() }
                guard let decoded = String(data: carryover, encoding: decodeEncoding) else {
                    throw TextFileCodec.ReadError.unsupportedEncoding
                }
                let utf8 = Data(decoded.utf8)
                if !utf8.isEmpty {
                    eolCounter.consumeUTF8(utf8)
                    onChunk(utf8)
                }
            }

            return (eolCounter.finalize(), hasBOM)
        }

        let header = readPrefix(at: url, count: 3)
        let hasBOM = header.starts(with: [0xEF, 0xBB, 0xBF])
            || header.starts(with: [0xFF, 0xFE])
            || header.starts(with: [0xFE, 0xFF])
        let effectiveOffset = max(0, contentOffset ?? 0)

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        if effectiveOffset > 0 {
            try handle.seek(toOffset: UInt64(effectiveOffset))
        }

        let effectiveChunk = max(64, chunkSize)
        var processedBytes = Int64(effectiveOffset)
        let variableWidth = isVariableWidthMultiByte(encoding)

        if !variableWidth {
            while true {
                if Task.isCancelled { throw CancellationError() }
                guard let chunk = try handle.read(upToCount: effectiveChunk), !chunk.isEmpty else {
                    break
                }
                guard let decoded = TextFileCodec.decode(chunk, encoding: encoding) else {
                    throw TextFileCodec.ReadError.unsupportedEncoding
                }
                let utf8 = Data(decoded.utf8)
                if !utf8.isEmpty {
                    eolCounter.consumeUTF8(utf8)
                    onChunk(utf8)
                }
                processedBytes += Int64(chunk.count)
                onProgress?(processedBytes, max(totalSize, processedBytes))
            }
            return (eolCounter.finalize(), hasBOM)
        }

        var carryover = Data()
        while true {
            if Task.isCancelled { throw CancellationError() }
            guard let chunk = try handle.read(upToCount: effectiveChunk), !chunk.isEmpty else {
                break
            }
            var combined = carryover
            if combined.isEmpty {
                combined = chunk
            } else {
                combined.append(chunk)
                carryover.removeAll(keepingCapacity: true)
            }

            let (decodedString, consumedCount) = try decodeLongestValidPrefix(in: combined, encoding: encoding)
            if consumedCount < combined.count {
                carryover = Data(combined[consumedCount...])
            }
            if !decodedString.isEmpty {
                let utf8 = Data(decodedString.utf8)
                eolCounter.consumeUTF8(utf8)
                onChunk(utf8)
            }

            processedBytes += Int64(chunk.count)
            onProgress?(processedBytes, max(totalSize, processedBytes))
        }

        if !carryover.isEmpty {
            if Task.isCancelled { throw CancellationError() }
            guard let decoded = TextFileCodec.decode(carryover, encoding: encoding) else {
                throw TextFileCodec.ReadError.unsupportedEncoding
            }
            let utf8 = Data(decoded.utf8)
            if !utf8.isEmpty {
                eolCounter.consumeUTF8(utf8)
                onChunk(utf8)
            }
        }

        return (eolCounter.finalize(), hasBOM)
    }

    /// Streams UTF-8 byte chunks into an atomic temporary file using `encoding`, `lineEnding`,
    /// and `includeByteOrderMark`, then atomically replaces `url`.
    public static func writeStreamingUTF8(
        to url: URL,
        encoding: String.Encoding,
        lineEnding: LineEnding,
        includeByteOrderMark: Bool,
        streamChunks: ((UnsafeBufferPointer<UInt8>) throws -> Void) throws -> Void
    ) throws {
        let parentDir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempURL = parentDir.appendingPathComponent(".\(url.lastPathComponent).notepadmac.tmp.\(UUID().uuidString)")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        var movedTemp = false
        defer {
            if !movedTemp {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        let chunkEncoding: String.Encoding = (encoding == .utf16) ? .utf16LittleEndian : encoding
        let bomBytes: [UInt8]?
        if includeByteOrderMark {
            switch encoding {
            case .utf8: bomBytes = [0xEF, 0xBB, 0xBF]
            case .utf16, .utf16LittleEndian: bomBytes = [0xFF, 0xFE]
            case .utf16BigEndian: bomBytes = [0xFE, 0xFF]
            default: bomBytes = nil
            }
        } else {
            bomBytes = nil
        }

        let handle = try FileHandle(forWritingTo: tempURL)
        do {
            if let bomBytes {
                try handle.write(contentsOf: Data(bomBytes))
            }

            let eolBytes = Array(lineEnding.rawValue.utf8)
            var pendingCR = false

            func writeNormalizedUTF8Bytes(_ normalized: Data) throws {
                guard !normalized.isEmpty else { return }
                if chunkEncoding == .utf8 {
                    try handle.write(contentsOf: normalized)
                } else {
                    let chunkText = String(decoding: normalized, as: UTF8.self)
                    guard let encoded = TextFileCodec.encode(chunkText, encoding: chunkEncoding) else {
                        throw TextFileCodec.ReadError.unsupportedEncoding
                    }
                    if !encoded.isEmpty {
                        try handle.write(contentsOf: encoded)
                    }
                }
            }

            try streamChunks { buffer in
                guard !buffer.isEmpty else { return }
                var normalized = Data()
                normalized.reserveCapacity(buffer.count + 8)

                for byte in buffer {
                    if byte == 0x0D {
                        if pendingCR {
                            normalized.append(contentsOf: eolBytes)
                        }
                        pendingCR = true
                    } else if byte == 0x0A {
                        normalized.append(contentsOf: eolBytes)
                        pendingCR = false
                    } else {
                        if pendingCR {
                            normalized.append(contentsOf: eolBytes)
                            pendingCR = false
                        }
                        normalized.append(byte)
                    }
                }

                try writeNormalizedUTF8Bytes(normalized)
            }

            if pendingCR {
                try writeNormalizedUTF8Bytes(Data(eolBytes))
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: url)
        }
        movedTemp = true
    }

    // MARK: - Private multi-encoding helpers

    private struct StreamingLineEndingCounter {
        private var crlfCount = 0
        private var lfCount = 0
        private var crCount = 0
        private var pendingCR = false

        mutating func consumeUTF8(_ data: Data) {
            data.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                for byte in bytes {
                    if byte == 0x0D {
                        if pendingCR { crCount += 1 }
                        pendingCR = true
                    } else if byte == 0x0A {
                        if pendingCR {
                            crlfCount += 1
                            pendingCR = false
                        } else {
                            lfCount += 1
                        }
                    } else if pendingCR {
                        crCount += 1
                        pendingCR = false
                    }
                }
            }
        }

        mutating func finalize() -> LineEnding {
            if pendingCR {
                crCount += 1
                pendingCR = false
            }
            if crlfCount == 0 && lfCount == 0 && crCount == 0 { return .lf }
            if crlfCount >= lfCount && crlfCount >= crCount { return .crlf }
            return lfCount >= crCount ? .lf : .cr
        }
    }

    private static func readPrefix(at url: URL, count: Int) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: count)) ?? Data()
    }

    private static func utf16SafeSplitIndex(in data: Data, isLittleEndian: Bool) -> Int {
        var usable = data.count - (data.count % 2)
        guard usable >= 2 else { return 0 }
        let lastCodeUnit: UInt16
        if isLittleEndian {
            lastCodeUnit = UInt16(data[usable - 2]) | (UInt16(data[usable - 1]) << 8)
        } else {
            lastCodeUnit = (UInt16(data[usable - 2]) << 8) | UInt16(data[usable - 1])
        }
        if (0xD800...0xDBFF).contains(lastCodeUnit) {
            usable -= 2
        }
        return max(0, usable)
    }

    private static func isVariableWidthMultiByte(_ encoding: String.Encoding) -> Bool {
        switch encoding {
        case .gbkEncoding, .big5, .shiftJIS, .japaneseEUC, .EUC_KR, .windowsCP949Encoding:
            true
        default:
            false
        }
    }

    private static func decodeLongestValidPrefix(in data: Data, encoding: String.Encoding) throws -> (String, Int) {
        let count = data.count
        guard count > 0 else { return ("", 0) }

        // Fast path: in GBK/GB18030, Big5, Shift-JIS, EUC-JP/KR, CP949, every byte < 0x30
        // is guaranteed to be a standalone 1-byte ASCII scalar, making index + 1 a safe boundary.
        let minScan = max(0, count - 4096)
        var scan = count - 1
        while scan >= minScan {
            if data[scan] < 0x30 {
                let candidateCount = scan + 1
                if let decoded = TextFileCodec.decode(data.prefix(candidateCount), encoding: encoding) {
                    return (decoded, candidateCount)
                }
                break
            }
            if scan == minScan { break }
            scan -= 1
        }

        // Fallback for uninterrupted multi-byte streams: back off 0...3 bytes (max GB18030 char = 4 bytes).
        for backoff in 0...3 {
            let candidateCount = count - backoff
            if candidateCount <= 0 {
                return ("", 0)
            }
            if let decoded = TextFileCodec.decode(data.prefix(candidateCount), encoding: encoding) {
                return (decoded, candidateCount)
            }
        }

        throw TextFileCodec.ReadError.unsupportedEncoding
    }

    private static func detectLegacyEncoding(inSample sample: Data, isTruncatedSample: Bool) -> String.Encoding {
        let alignedSample = boundaryAlignedSample(sample, isTruncatedSample: isTruncatedSample)
        let cjkEncodings: [UInt] = [
            String.Encoding.gbkEncoding.rawValue,
            String.Encoding.big5.rawValue,
            String.Encoding.shiftJIS.rawValue,
            String.Encoding.japaneseEUC.rawValue,
            String.Encoding.EUC_KR.rawValue,
            String.Encoding.windowsCP949Encoding.rawValue,
        ]
        let latinEncodings: [UInt] = [
            String.Encoding.windowsCP1252.rawValue,
            String.Encoding.isoLatin1.rawValue,
            String.Encoding.macOSRoman.rawValue,
        ]

        // Prefer CJK detection via ICU/Foundation statistical recognizer before falling back to Latin.
        for trim in 0...(isTruncatedSample ? 3 : 0) {
            let candidateData = trim == 0 ? alignedSample : alignedSample.dropLast(min(trim, alignedSample.count))
            guard !candidateData.isEmpty else { continue }
            var usedLossy: ObjCBool = false
            let detected = NSString.stringEncoding(
                for: candidateData,
                encodingOptions: [
                    .allowLossyKey: false,
                    .suggestedEncodingsKey: cjkEncodings + latinEncodings,
                ],
                convertedString: nil,
                usedLossyConversion: &usedLossy
            )
            if detected != 0, !usedLossy.boolValue {
                return String.Encoding(rawValue: detected)
            }
        }

        for encoding in [String.Encoding.gbkEncoding, .big5, .shiftJIS, .japaneseEUC, .EUC_KR, .windowsCP949Encoding] {
            for trim in 0...(isTruncatedSample ? 3 : 0) {
                let candidateData = trim == 0 ? alignedSample : alignedSample.dropLast(min(trim, alignedSample.count))
                guard !candidateData.isEmpty else { continue }
                if String(data: candidateData, encoding: encoding) != nil {
                    return encoding
                }
            }
        }

        for encoding in [String.Encoding.windowsCP1252, .isoLatin1, .macOSRoman] {
            if String(data: sample, encoding: encoding) != nil {
                return encoding
            }
        }
        return .isoLatin1
    }

    private static func boundaryAlignedSample(_ sample: Data, isTruncatedSample: Bool) -> Data {
        guard isTruncatedSample, sample.count > 16 else { return sample }
        let minScan = sample.count / 2
        var idx = sample.count - 1
        while idx >= minScan {
            if sample[idx] < 0x30 {
                return sample.prefix(idx + 1)
            }
            idx -= 1
        }
        return sample
    }

    private static func detectLineEnding(inSample sample: Data, encoding: String.Encoding) -> LineEnding {
        if encoding == .utf16 || encoding == .utf16LittleEndian || encoding == .utf16BigEndian {
            let evenLength = utf16SafeSplitIndex(
                in: sample,
                isLittleEndian: encoding != .utf16BigEndian
            )
            let aligned = evenLength > 0 ? sample.prefix(evenLength) : sample
            if let decoded = TextFileCodec.decode(aligned, encoding: encoding) {
                return LineEnding.detect(in: decoded)
            }
            return .lf
        }

        let trimmed = boundaryAlignedSample(sample, isTruncatedSample: sample.count >= encodingSampleByteLimit)
        if let decoded = TextFileCodec.decode(trimmed, encoding: encoding) {
            return LineEnding.detect(in: decoded)
        }
        for trim in 1...3 where trimmed.count > trim {
            if let decoded = TextFileCodec.decode(trimmed.dropLast(trim), encoding: encoding) {
                return LineEnding.detect(in: decoded)
            }
        }
        return .lf
    }
}

private extension Data {
    var looksLikeUTF16LittleEndian: Bool {
        utf16ZeroByteScore(evenOffsets: false) >= 0.35
    }

    var looksLikeUTF16BigEndian: Bool {
        utf16ZeroByteScore(evenOffsets: true) >= 0.35
    }

    func utf16ZeroByteScore(evenOffsets: Bool) -> Double {
        guard count >= 4 else { return 0 }
        var matchingZeroes = 0
        var sampledPairs = 0
        var index = 0
        while index + 1 < count, sampledPairs < 256 {
            let zeroOffset = evenOffsets ? index : index + 1
            if self[zeroOffset] == 0 {
                matchingZeroes += 1
            }
            sampledPairs += 1
            index += 2
        }
        guard sampledPairs > 0 else { return 0 }
        return Double(matchingZeroes) / Double(sampledPairs)
    }
}
