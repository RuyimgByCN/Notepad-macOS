import Foundation

/// Parsed Quick Open search query supporting optional `:line[:column]` suffix.
public struct QuickOpenQuery: Sendable, Equatable {
    public let fileQuery: String
    public let line: Int?
    public let column: Int?

    public init(fileQuery: String, line: Int? = nil, column: Int? = nil) {
        self.fileQuery = fileQuery
        self.line = line
        self.column = column
    }

    /// Parses inputs such as `AppMenu.swift`, `AppMenu.swift:42`, `AppMenu.swift:42:8`, or `:42`.
    public static func parse(_ raw: String) -> QuickOpenQuery {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return QuickOpenQuery(fileQuery: "")
        }

        if trimmed.hasPrefix(":") {
            let suffix = String(trimmed.dropFirst())
            let parts = suffix.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count == 1, let line = Int(parts[0]), line > 0 {
                return QuickOpenQuery(fileQuery: "", line: line, column: nil)
            }
            if parts.count == 2,
               let line = Int(parts[0]), line > 0,
               let col = Int(parts[1]), col > 0 {
                return QuickOpenQuery(fileQuery: "", line: line, column: col)
            }
            return QuickOpenQuery(fileQuery: trimmed)
        }

        // Check trailing `:line` or `:line:column`
        let components = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        if components.count >= 3 {
            let last = components[components.count - 1]
            let secondLast = components[components.count - 2]
            if let col = Int(last), col > 0, let line = Int(secondLast), line > 0 {
                let prefix = components.dropLast(2).joined(separator: ":")
                if !prefix.isEmpty {
                    return QuickOpenQuery(fileQuery: prefix, line: line, column: col)
                }
            }
        }
        if components.count >= 2 {
            let last = components[components.count - 1]
            if let line = Int(last), line > 0 {
                let prefix = components.dropLast(1).joined(separator: ":")
                if !prefix.isEmpty {
                    return QuickOpenQuery(fileQuery: prefix, line: line, column: nil)
                }
            }
        }

        return QuickOpenQuery(fileQuery: trimmed)
    }
}

/// Candidate item displayed in Quick Open.
public struct QuickOpenItem: Sendable, Equatable, Identifiable {
    public enum Source: Int, Sendable, Comparable {
        case openDocument = 0
        case workspace = 1
        case recentFile = 2

        public static func < (lhs: Source, rhs: Source) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public let id: String
    public let displayName: String
    public let relativePath: String
    public var detailPath: String
    public let url: URL?
    public let source: Source
    public let isDirty: Bool
    public let isActive: Bool

    public init(
        id: String,
        displayName: String,
        relativePath: String,
        detailPath: String? = nil,
        url: URL? = nil,
        source: Source,
        isDirty: Bool = false,
        isActive: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.relativePath = relativePath
        self.detailPath = detailPath ?? relativePath
        self.url = url
        self.source = source
        self.isDirty = isDirty
        self.isActive = isActive
    }
}

/// Fuzzy matching, deduplication, disambiguation, and workspace file collection for Quick Open.
public enum QuickOpenIndex {
    public static func fuzzyScore(query: String, candidate: QuickOpenItem) -> Int? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceBonus: Int = switch candidate.source {
        case .openDocument: 180
        case .workspace: 80
        case .recentFile: 40
        }

        if trimmed.isEmpty {
            let activePenalty = candidate.isActive ? -10 : 0
            return sourceBonus + activePenalty
        }

        let needle = Array(trimmed.lowercased())
        let nameScore = subsequenceScore(needle: needle, haystack: candidate.displayName, isBasename: true)
        let pathScore = subsequenceScore(needle: needle, haystack: candidate.relativePath, isBasename: false)

        guard let bestMatchScore = maxOptional(nameScore, pathScore) else {
            return nil
        }
        let lengthAdjustment = max(0, 80 - candidate.relativePath.count)
        return bestMatchScore + sourceBonus + lengthAdjustment
    }

    public static func filterAndRank(
        items: [QuickOpenItem],
        query: QuickOpenQuery,
        limit: Int = 100
    ) -> [QuickOpenItem] {
        // Deduplicate by normalized path (falling back to item id for untitled buffers).
        var dedupedByKey: [String: QuickOpenItem] = [:]
        var dedupedOrder: [String] = []
        for item in items {
            let key = item.url?.standardizedFileURL.path ?? "id:\(item.id)"
            if let existing = dedupedByKey[key] {
                if item.source < existing.source {
                    dedupedByKey[key] = QuickOpenItem(
                        id: item.id,
                        displayName: item.displayName,
                        relativePath: item.relativePath,
                        detailPath: item.detailPath,
                        url: item.url,
                        source: item.source,
                        isDirty: item.isDirty || existing.isDirty,
                        isActive: item.isActive || existing.isActive
                    )
                }
            } else {
                dedupedByKey[key] = item
                dedupedOrder.append(key)
            }
        }

        let uniqueItems = dedupedOrder.compactMap { dedupedByKey[$0] }

        // Disambiguate items sharing the same displayName by showing parent path details.
        var nameCounts: [String: Int] = [:]
        for item in uniqueItems {
            nameCounts[item.displayName, default: 0] += 1
        }
        let disambiguated = uniqueItems.map { item -> QuickOpenItem in
            var copy = item
            if (nameCounts[item.displayName] ?? 0) > 1 {
                if !item.relativePath.isEmpty && item.relativePath != item.displayName {
                    copy.detailPath = item.relativePath
                } else if let path = item.url?.deletingLastPathComponent().path, !path.isEmpty {
                    copy.detailPath = path
                }
            } else if copy.detailPath.isEmpty {
                copy.detailPath = item.relativePath
            }
            return copy
        }

        var scored: [(item: QuickOpenItem, score: Int)] = []
        scored.reserveCapacity(min(disambiguated.count, limit))

        for item in disambiguated {
            if let score = fuzzyScore(query: query.fileQuery, candidate: item) {
                scored.append((item, score))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let nameOrder = lhs.item.displayName.localizedCaseInsensitiveCompare(rhs.item.displayName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.item.relativePath.localizedCaseInsensitiveCompare(rhs.item.relativePath) == .orderedAscending
        }

        let cap = limit > 0 ? limit : scored.count
        return scored.prefix(cap).map(\.item)
    }

    /// Recursively collects candidate files under workspace roots while honoring `.gitignore`,
    /// skipping `.git` and symlinks, and stopping cleanly on cancellation or `maxFiles`.
    public static func collectFiles(
        inRoots roots: [URL],
        respectGitIgnore: Bool = true,
        includeHiddenFiles: Bool = false,
        maxFiles: Int = 100_000
    ) -> [URL] {
        var collected: [URL] = []
        var seenFilePaths: Set<String> = []
        var visitedDirectories: Set<String> = []

        func walkDirectory(_ dirURL: URL, relativePath: String, ignoreStack: GitIgnoreStack) {
            if Task.isCancelled || collected.count >= maxFiles { return }

            var currentStack = ignoreStack
            if respectGitIgnore {
                let gitignoreURL = dirURL.appendingPathComponent(".gitignore")
                if let content = try? String(contentsOf: gitignoreURL, encoding: .utf8) {
                    currentStack = currentStack.appending(
                        gitignoreContent: content,
                        directoryRelativePath: relativePath
                    )
                }
            }

            let options: FileManager.DirectoryEnumerationOptions = includeHiddenFiles ? [] : [.skipsHiddenFiles]
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: options
            ) else {
                return
            }

            for entry in entries {
                if Task.isCancelled || collected.count >= maxFiles { break }

                let name = entry.lastPathComponent
                if name == ".git" { continue }
                if !includeHiddenFiles, name.hasPrefix(".") { continue }

                guard let rv = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]) else {
                    continue
                }
                if rv.isSymbolicLink == true { continue }

                let isDir = rv.isDirectory == true
                let isFile = rv.isRegularFile == true
                let relPath = relativePath.isEmpty ? name : "\(relativePath)/\(name)"

                if respectGitIgnore && currentStack.isIgnored(relativePath: relPath, isDirectory: isDir) {
                    continue
                }

                if isDir {
                    let canonical = entry.resolvingSymlinksInPath().path
                    if visitedDirectories.insert(canonical).inserted {
                        walkDirectory(entry, relativePath: relPath, ignoreStack: currentStack)
                    }
                } else if isFile {
                    let standardized = entry.standardizedFileURL
                    if seenFilePaths.insert(standardized.path).inserted {
                        collected.append(standardized)
                    }
                }
            }
        }

        for root in roots {
            if Task.isCancelled || collected.count >= maxFiles { break }
            let standardizedRoot = root.standardizedFileURL
            let canonical = standardizedRoot.resolvingSymlinksInPath().path
            guard visitedDirectories.insert(canonical).inserted else { continue }
            walkDirectory(standardizedRoot, relativePath: "", ignoreStack: GitIgnoreStack())
        }

        return collected
    }

    private static func maxOptional(_ a: Int?, _ b: Int?) -> Int? {
        switch (a, b) {
        case let (lhs?, rhs?): max(lhs, rhs)
        case let (lhs?, nil): lhs
        case let (nil, rhs?): rhs
        case (nil, nil): nil
        }
    }

    private static func subsequenceScore(needle: [Character], haystack: String, isBasename: Bool) -> Int? {
        guard !needle.isEmpty else { return 0 }
        let rawChars = Array(haystack)
        let lowerChars = Array(haystack.lowercased())
        guard lowerChars.count >= needle.count else { return nil }

        var nIdx = 0
        var hIdx = 0
        var score = isBasename ? 240 : 60
        var consecutive = 0
        var firstMatchIndex: Int?

        while nIdx < needle.count && hIdx < lowerChars.count {
            if lowerChars[hIdx] == needle[nIdx] {
                if firstMatchIndex == nil {
                    firstMatchIndex = hIdx
                }
                score += 20
                consecutive += 1
                score += consecutive * 12

                if hIdx == 0 {
                    score += isBasename ? 80 : 30
                } else {
                    let prevRaw = rawChars[hIdx - 1]
                    let currRaw = rawChars[hIdx]
                    if prevRaw == "/" || prevRaw == "_" || prevRaw == "-" || prevRaw == "." || prevRaw == " " {
                        score += 36
                    } else if prevRaw.isLowercase && currRaw.isUppercase {
                        score += 28
                    }
                }
                nIdx += 1
            } else {
                consecutive = 0
                score -= 1
            }
            hIdx += 1
        }

        guard nIdx == needle.count else { return nil }
        if firstMatchIndex == 0 && lowerChars.count == needle.count {
            score += isBasename ? 150 : 60
        }
        return score
    }
}
