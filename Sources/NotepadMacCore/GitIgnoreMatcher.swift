import Foundation

/// A single parsed `.gitignore` pattern rule.
public struct GitIgnoreRule: Sendable, Equatable {
    public let baseDirectory: String
    public let pattern: String
    public let negated: Bool
    public let directoryOnly: Bool
    public let anchored: Bool
    private let patternComponents: [String]

    /// Parses one raw line from a `.gitignore` file anchored at `baseDirectory`
    /// (empty string for repository root, or relative path without leading/trailing `/`).
    public init?(rawLine: String, baseDirectory: String = "") {
        var line = rawLine
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        guard !line.isEmpty else { return nil }
        if line.hasPrefix("#") {
            return nil
        }

        line = Self.trimTrailingUnescapedSpaces(line)
        guard !line.isEmpty else { return nil }

        var negated = false
        if line.hasPrefix("!") {
            negated = true
            line.removeFirst()
        }

        guard !line.isEmpty else { return nil }

        var directoryOnly = false
        if line.hasSuffix("/") && !Self.isEscaped(line, at: line.index(before: line.endIndex)) {
            directoryOnly = true
            while line.hasSuffix("/") && !Self.isEscaped(line, at: line.index(before: line.endIndex)) {
                line.removeLast()
            }
        }

        guard !line.isEmpty else { return nil }

        var anchored = false
        if line.hasPrefix("/") {
            anchored = true
            while line.hasPrefix("/") {
                line.removeFirst()
            }
        }
        if Self.containsUnescapedSlash(line) {
            anchored = true
        }

        guard !line.isEmpty else { return nil }

        self.baseDirectory = Self.normalizeBaseDirectory(baseDirectory)
        self.pattern = line
        self.negated = negated
        self.directoryOnly = directoryOnly
        self.anchored = anchored
        self.patternComponents = anchored ? Self.splitUnescapedSlashes(line) : [line]
    }

    func matches(relativePath: String, isDirectory: Bool) -> Bool {
        if directoryOnly && !isDirectory {
            return false
        }

        let normalizedPath = Self.normalizeRelativePath(relativePath)
        guard !normalizedPath.isEmpty else { return false }

        let scopedPath: String
        if baseDirectory.isEmpty {
            scopedPath = normalizedPath
        } else {
            let prefix = baseDirectory + "/"
            guard normalizedPath.hasPrefix(prefix) else { return false }
            scopedPath = String(normalizedPath.dropFirst(prefix.count))
        }
        guard !scopedPath.isEmpty else { return false }

        if !anchored {
            let fileName: String
            if let slash = scopedPath.lastIndex(of: "/") {
                fileName = String(scopedPath[scopedPath.index(after: slash)...])
            } else {
                fileName = scopedPath
            }
            return Self.matchComponent(pattern, against: fileName)
        }

        let pathComponents = scopedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        return Self.matchComponents(patternComponents, 0, pathComponents, 0)
    }

    private static func normalizeBaseDirectory(_ path: String) -> String {
        var result = path
        while result.hasPrefix("/") { result.removeFirst() }
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }

    private static func normalizeRelativePath(_ path: String) -> String {
        var result = path
        while result.hasPrefix("./") { result.removeFirst(2) }
        while result.hasPrefix("/") { result.removeFirst() }
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }

    private static func isEscaped(_ string: String, at index: String.Index) -> Bool {
        var backslashCount = 0
        var cursor = index
        while cursor > string.startIndex {
            cursor = string.index(before: cursor)
            if string[cursor] == "\\" {
                backslashCount += 1
            } else {
                break
            }
        }
        return backslashCount % 2 == 1
    }

    private static func trimTrailingUnescapedSpaces(_ line: String) -> String {
        var end = line.endIndex
        while end > line.startIndex {
            let prev = line.index(before: end)
            if line[prev] == " " && !isEscaped(line, at: prev) {
                end = prev
            } else {
                break
            }
        }
        return String(line[..<end])
    }

    private static func containsUnescapedSlash(_ line: String) -> Bool {
        var escaped = false
        for ch in line {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == "/" {
                return true
            }
        }
        return false
    }

    private static func splitUnescapedSlashes(_ line: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var escaped = false
        for ch in line {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                current.append(ch)
                escaped = true
                continue
            }
            if ch == "/" {
                if !current.isEmpty {
                    parts.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            parts.append(current)
        }
        return parts
    }

    private static func matchComponents(
        _ patternComps: [String],
        _ pIdx: Int,
        _ pathComps: [String],
        _ sIdx: Int
    ) -> Bool {
        if pIdx == patternComps.count {
            return sIdx == pathComps.count
        }

        let p = patternComps[pIdx]
        if p == "**" {
            // Trailing `/**` only matches descendants, not the parent directory itself.
            if pIdx == patternComps.count - 1 {
                return sIdx < pathComps.count
            }
            // Intermediate `**/` matches zero or more directory segments.
            var nextS = sIdx
            while nextS <= pathComps.count {
                if matchComponents(patternComps, pIdx + 1, pathComps, nextS) {
                    return true
                }
                nextS += 1
            }
            return false
        }

        guard sIdx < pathComps.count else { return false }
        guard matchComponent(p, against: pathComps[sIdx]) else { return false }
        return matchComponents(patternComps, pIdx + 1, pathComps, sIdx + 1)
    }

    private static func matchComponent(_ pattern: String, against text: String) -> Bool {
        let pChars = Array(pattern)
        let tChars = Array(text)
        return matchChars(pChars, 0, tChars, 0)
    }

    private static func matchChars(_ p: [Character], _ pi: Int, _ t: [Character], _ ti: Int) -> Bool {
        var pIdx = pi
        var tIdx = ti

        while pIdx < p.count {
            let pch = p[pIdx]
            if pch == "\\" {
                guard pIdx + 1 < p.count, tIdx < t.count, p[pIdx + 1] == t[tIdx] else {
                    return false
                }
                pIdx += 2
                tIdx += 1
                continue
            }

            if pch == "*" {
                while pIdx < p.count && p[pIdx] == "*" {
                    pIdx += 1
                }
                if pIdx == p.count {
                    return true
                }
                var nextT = tIdx
                while nextT <= t.count {
                    if matchChars(p, pIdx, t, nextT) {
                        return true
                    }
                    nextT += 1
                }
                return false
            }

            guard tIdx < t.count else { return false }

            if pch == "?" {
                pIdx += 1
                tIdx += 1
                continue
            }

            if pch == "[" {
                if let (matched, nextP) = matchBracketClass(p, from: pIdx, char: t[tIdx]) {
                    guard matched else { return false }
                    pIdx = nextP
                    tIdx += 1
                    continue
                }
            }

            guard pch == t[tIdx] else { return false }
            pIdx += 1
            tIdx += 1
        }

        return tIdx == t.count
    }

    private static func matchBracketClass(
        _ p: [Character],
        from startIndex: Int,
        char target: Character
    ) -> (matched: Bool, nextIndex: Int)? {
        var i = startIndex + 1
        guard i < p.count else { return nil }

        var inverted = false
        if p[i] == "!" || p[i] == "^" {
            inverted = true
            i += 1
        }

        var found = false
        var first = true
        while i < p.count {
            if p[i] == "]" && !first {
                return (inverted ? !found : found, i + 1)
            }
            first = false

            let low: Character
            if p[i] == "\\" && i + 1 < p.count {
                low = p[i + 1]
                i += 2
            } else {
                low = p[i]
                i += 1
            }

            if i + 1 < p.count && p[i] == "-" && p[i + 1] != "]" {
                i += 1 // skip '-'
                let high: Character
                if p[i] == "\\" && i + 1 < p.count {
                    high = p[i + 1]
                    i += 2
                } else {
                    high = p[i]
                    i += 1
                }
                if low <= target && target <= high {
                    found = true
                }
            } else if target == low {
                found = true
            }
        }
        return nil
    }
}

/// Evaluates nested `.gitignore` rules along a directory hierarchy.
public struct GitIgnoreStack: Sendable, Equatable {
    public let rules: [GitIgnoreRule]

    public init(rules: [GitIgnoreRule] = []) {
        self.rules = rules
    }

    /// Parses `.gitignore` file contents located in `directoryRelativePath`
    /// and appends its rules onto the current stack.
    public func appending(gitignoreContent: String, directoryRelativePath: String) -> GitIgnoreStack {
        let parsed = gitignoreContent
            .split(separator: "\n", omittingEmptySubsequences: false)
            .compactMap { GitIgnoreRule(rawLine: String($0), baseDirectory: directoryRelativePath) }
        guard !parsed.isEmpty else { return self }
        return GitIgnoreStack(rules: rules + parsed)
    }

    /// Returns `true` if `relativePath` should be ignored.
    /// Always ignores `.git` directories/entries and checks ancestor directories
    /// so files inside an ignored directory remain ignored.
    public func isIgnored(relativePath: String, isDirectory: Bool) -> Bool {
        let normalized = normalize(relativePath)
        guard !normalized.isEmpty else { return false }

        let components = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if components.contains(".git") {
            return true
        }

        // Check ancestor directories top-down: if any ancestor directory is ignored,
        // descendants cannot be re-included unless the ancestor itself is not ignored.
        if components.count > 1 {
            var prefix = ""
            for idx in 0..<(components.count - 1) {
                prefix = prefix.isEmpty ? components[idx] : "\(prefix)/\(components[idx])"
                if evaluateEntry(relativePath: prefix, isDirectory: true) {
                    return true
                }
            }
        }

        return evaluateEntry(relativePath: normalized, isDirectory: isDirectory)
    }

    private func evaluateEntry(relativePath: String, isDirectory: Bool) -> Bool {
        var ignored = false
        for rule in rules where rule.matches(relativePath: relativePath, isDirectory: isDirectory) {
            ignored = !rule.negated
        }
        return ignored
    }

    private func normalize(_ path: String) -> String {
        var result = path
        while result.hasPrefix("./") { result.removeFirst(2) }
        while result.hasPrefix("/") { result.removeFirst() }
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }
}
