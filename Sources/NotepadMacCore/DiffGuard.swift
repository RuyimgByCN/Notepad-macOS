import Foundation

/// Validation errors raised before launching a text Diff window.
public enum DiffValidationError: Error, Equatable, Sendable {
    case binaryContent(title: String)
    case exceedsSizeLimit(title: String, actualBytes: Int, limitBytes: Int)
}

/// Guards text comparison against binary payloads and excessively large files.
public enum DiffGuard {
    public static let defaultMaxBytes = 20 * 1024 * 1024

    public static func isLikelyBinary(_ data: Data, sampleBytes: Int = 8192) -> Bool {
        guard !data.isEmpty else { return false }

        // UTF-16 and UTF-32 BOM-encoded text legitimately contains NUL bytes.
        if data.starts(with: [0xFF, 0xFE]) ||
            data.starts(with: [0xFE, 0xFF]) ||
            data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            return false
        }

        let sample = data.prefix(max(1, sampleBytes))
        var controlBytes = 0

        for byte in sample {
            if byte == 0x00 {
                return true
            }
            if byte < 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D && byte != 0x0C && byte != 0x1B && byte != 0x08 {
                controlBytes += 1
            }
        }

        return controlBytes * 10 > sample.count
    }

    public static func validateFile(at url: URL, maxBytes: Int = defaultMaxBytes) throws {
        let title = url.lastPathComponent
        if let rv = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = rv.fileSize,
           fileSize > maxBytes {
            throw DiffValidationError.exceedsSizeLimit(
                title: title,
                actualBytes: fileSize,
                limitBytes: maxBytes
            )
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        if let sample = try handle.read(upToCount: 8192), isLikelyBinary(sample) {
            throw DiffValidationError.binaryContent(title: title)
        }
    }

    public static func validateText(_ text: String, title: String, maxBytes: Int = defaultMaxBytes) throws {
        let byteCount = text.utf8.count
        if byteCount > maxBytes {
            throw DiffValidationError.exceedsSizeLimit(
                title: title,
                actualBytes: byteCount,
                limitBytes: maxBytes
            )
        }
        if text.utf8.contains(0x00) {
            throw DiffValidationError.binaryContent(title: title)
        }
    }
}
