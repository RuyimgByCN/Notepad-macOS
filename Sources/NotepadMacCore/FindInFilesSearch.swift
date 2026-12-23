import Foundation

public enum FindInFilesSearch {
    public struct DirectorySearchOptions: Sendable, Equatable {
        public var respectGitIgnore: Bool
        public var includeHiddenFiles: Bool
        public var followSymlinks: Bool
        public var maxResults: Int
        public var skipBinaryFiles: Bool

        public static let legacy = DirectorySearchOptions(
            respectGitIgnore: false,
            includeHiddenFiles: false,
            followSymlinks: false,
            maxResults: 0,
            skipBinaryFiles: false
        )

        public init(
            respectGitIgnore: Bool = true,
            includeHiddenFiles: Bool = false,
            followSymlinks: Bool = false,
            maxResults: Int = 10_000,
            skipBinaryFiles: Bool = true
        ) {
            self.respectGitIgnore = respectGitIgnore
            self.includeHiddenFiles = includeHiddenFiles
            self.followSymlinks = followSymlinks
            self.maxResults = maxResults
            self.skipBinaryFiles = skipBinaryFiles
        }
    }

    public struct DirectorySearchSummary: Sendable, Equatable {
        public let matches: [FindInFilesMatch]
        public let reachedLimit: Bool
        public let filesScanned: Int

        public init(matches: [FindInFilesMatch], reachedLimit: Bool, filesScanned: Int) {
            self.matches = matches
            self.reachedLimit = reachedLimit
            self.filesScanned = filesScanned
        }
    }

    public static func searchInDirectory(
        _ directory: URL,
        query: String,
        filters: [String],
        matchCase: Bool,
        wholeWord: Bool,
        searchMode: TextSearch.SearchMode = .normal,
        skipPaths: Set<String> = [],
        perLineResult: Bool = false,
        dotMatchesLineSeparators: Bool = false,
        directoryOptions: DirectorySearchOptions = .legacy
    ) -> [FindInFilesMatch] {
        streamSearchInDirectory(
            directory,
            query: query,
            filters: filters,
            matchCase: matchCase,
            wholeWord: wholeWord,
            searchMode: searchMode,
            skipPaths: skipPaths,
            perLineResult: perLineResult,
            dotMatchesLineSeparators: dotMatchesLineSeparators,
            directoryOptions: directoryOptions,
            batchSize: Int.max,
            onBatch: { _ in }
        ).matches
    }

    public static func streamSearchInDirectory(
        _ directory: URL,
        query: String,
        filters: [String],
        matchCase: Bool,
        wholeWord: Bool,
        searchMode: TextSearch.SearchMode = .normal,
        skipPaths: Set<String> = [],
        perLineResult: Bool = false,
        dotMatchesLineSeparators: Bool = false,
        directoryOptions: DirectorySearchOptions = .init(),
        batchSize: Int = 50,
        onBatch: @Sendable ([FindInFilesMatch]) -> Void
    ) -> DirectorySearchSummary {
        let options = TextSearch.Options(
            matchCase: matchCase,
            wholeWord: wholeWord,
            wraps: false,
            direction: .down,
            searchMode: searchMode,
            dotMatchesLineSeparators: dotMatchesLineSeparators
        )
        let findMatches = TextSearch.prepareFindAll(query, options: options)
        let rootURL = directory.standardizedFileURL
        var allResults: [FindInFilesMatch] = []
        var pendingBatch: [FindInFilesMatch] = []
        var visitedDirectories: Set<String> = [rootURL.resolvingSymlinksInPath().path]
        var reachedLimit = false
        var filesScanned = 0
        let effectiveBatchSize = max(1, batchSize)

        func flushBatch() {
            guard !pendingBatch.isEmpty else { return }
            let batch = pendingBatch
            pendingBatch.removeAll(keepingCapacity: true)
            onBatch(batch)
        }

        func walkDirectory(_ dirURL: URL, relativePath: String, ignoreStack: GitIgnoreStack) {
            if Task.isCancelled || reachedLimit { return }

            var currentStack = ignoreStack
            if directoryOptions.respectGitIgnore {
                let gitignoreURL = dirURL.appendingPathComponent(".gitignore")
                if let content = try? String(contentsOf: gitignoreURL, encoding: .utf8) {
                    currentStack = currentStack.appending(
                        gitignoreContent: content,
                        directoryRelativePath: relativePath
                    )
                }
            }

            let fmOptions: FileManager.DirectoryEnumerationOptions = directoryOptions.includeHiddenFiles
                ? []
                : [.skipsHiddenFiles]
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: fmOptions
            ) else {
                return
            }

            let sortedEntries = entries.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }

            for entry in sortedEntries {
                if Task.isCancelled || reachedLimit { break }

                let name = entry.lastPathComponent
                if name == ".git" { continue }
                if !directoryOptions.includeHiddenFiles, name.hasPrefix(".") { continue }

                guard let rv = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]) else {
                    continue
                }
                let isSymlink = rv.isSymbolicLink == true
                if isSymlink && !directoryOptions.followSymlinks {
                    continue
                }

                let effectiveURL = isSymlink ? entry.resolvingSymlinksInPath() : entry
                let effectiveValues: URLResourceValues
                if isSymlink {
                    guard let targetRV = try? effectiveURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]) else {
                        continue
                    }
                    effectiveValues = targetRV
                } else {
                    effectiveValues = rv
                }

                let isDirectory = effectiveValues.isDirectory == true
                let isRegularFile = effectiveValues.isRegularFile == true
                let entryRelPath = relativePath.isEmpty ? name : "\(relativePath)/\(name)"

                if directoryOptions.respectGitIgnore && currentStack.isIgnored(relativePath: entryRelPath, isDirectory: isDirectory) {
                    continue
                }

                if isDirectory {
                    let canonicalPath = effectiveURL.resolvingSymlinksInPath().path
                    if visitedDirectories.insert(canonicalPath).inserted {
                        walkDirectory(entry, relativePath: entryRelPath, ignoreStack: currentStack)
                    }
                    continue
                }

                guard isRegularFile else { continue }
                if !skipPaths.isEmpty, skipPaths.contains(entry.path) { continue }
                if !filters.isEmpty, !matchesFilter(name, filters: filters) { continue }
                if directoryOptions.skipBinaryFiles, isLikelyBinaryFile(at: effectiveURL) { continue }

                filesScanned += 1
                var fileMatches = searchFile(at: effectiveURL, findMatches: findMatches, perLineResult: perLineResult)
                if Task.isCancelled { break }
                if !fileMatches.isEmpty {
                    if isSymlink {
                        // Report the path relative to the searched directory rather than resolved symlink target.
                        fileMatches = fileMatches.map {
                            FindInFilesMatch(filePath: entry.path, line: $0.line, column: $0.column, lineText: $0.lineText)
                        }
                    }
                    if directoryOptions.maxResults > 0 {
                        let remaining = directoryOptions.maxResults - allResults.count
                        if remaining <= 0 {
                            reachedLimit = true
                            break
                        }
                        if fileMatches.count >= remaining {
                            if fileMatches.count > remaining {
                                fileMatches = Array(fileMatches.prefix(remaining))
                            }
                            reachedLimit = true
                        }
                    }
                    allResults.append(contentsOf: fileMatches)
                    pendingBatch.append(contentsOf: fileMatches)
                    if pendingBatch.count >= effectiveBatchSize || reachedLimit {
                        flushBatch()
                    }
                }
            }
        }

        walkDirectory(rootURL, relativePath: "", ignoreStack: GitIgnoreStack())
        if !Task.isCancelled {
            flushBatch()
        }

        return DirectorySearchSummary(
            matches: allResults,
            reachedLimit: reachedLimit,
            filesScanned: filesScanned
        )
    }

    private static func isLikelyBinaryFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let sample = try? handle.read(upToCount: 8192), !sample.isEmpty else {
            return false
        }
        // UTF-16 and UTF-32 BOMs legitimately contain NUL bytes.
        if sample.starts(with: [0xFF, 0xFE]) || sample.starts(with: [0xFE, 0xFF]) ||
            sample.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            return false
        }
        return sample.contains(0x00)
    }

    public static func searchInFiles(
        _ fileURLs: [URL],
        query: String,
        matchCase: Bool,
        wholeWord: Bool,
        searchMode: TextSearch.SearchMode = .normal,
        perLineResult: Bool = false
    ) -> [FindInFilesMatch] {
        let options = TextSearch.Options(
            matchCase: matchCase,
            wholeWord: wholeWord,
            wraps: false,
            direction: .down,
            searchMode: searchMode
        )

        var allResults: [FindInFilesMatch] = []
        let findMatches = TextSearch.prepareFindAll(query, options: options)
        for fileURL in fileURLs {
            if Task.isCancelled { break }
            allResults.append(contentsOf: searchFile(at: fileURL, findMatches: findMatches, perLineResult: perLineResult))
        }
        return allResults
    }

    public static func searchFile(
        at fileURL: URL,
        query: String,
        options: TextSearch.Options,
        perLineResult: Bool = false
    ) -> [FindInFilesMatch] {
        searchFile(at: fileURL, findMatches: TextSearch.prepareFindAll(query, options: options), perLineResult: perLineResult)
    }

    private static func searchFile(
        at fileURL: URL,
        findMatches: (String) -> [NSRange],
        perLineResult: Bool
    ) -> [FindInFilesMatch] {
        let content: String
        if let loaded = try? TextFileCodec.read(fileURL) {
            content = loaded.text
        } else if let decoded = try? String(contentsOf: fileURL, encoding: .utf8) {
            content = decoded
        } else {
            return []
        }
        return searchInContent(content, findMatches: findMatches, filePath: fileURL.path, perLineResult: perLineResult)
    }

    public static func searchInContent(
        _ content: String,
        query: String,
        options: TextSearch.Options,
        filePath: String,
        perLineResult: Bool = false
    ) -> [FindInFilesMatch] {
        searchInContent(content, findMatches: TextSearch.prepareFindAll(query, options: options), filePath: filePath, perLineResult: perLineResult)
    }

    private static func searchInContent(
        _ content: String,
        findMatches: (String) -> [NSRange],
        filePath: String,
        perLineResult: Bool
    ) -> [FindInFilesMatch] {
        var results: [FindInFilesMatch] = []
        let nsContent = content as NSString
        var lineNumber = 1
        var lineRange = nsContent.lineRange(for: NSRange(location: 0, length: 0))
        var lastResultLine = 0
        var cachedSnippetRange: NSRange?
        var cachedSnippet = ""

        for range in findMatches(content) {
            if Task.isCancelled { break }
            // Walk forward through logical lines once, including CRLF and an
            // empty final line. Cache the snippet when a line has many hits.
            while range.location >= NSMaxRange(lineRange), lineRange.length > 0 {
                let nextLine = nsContent.lineRange(for: NSRange(location: NSMaxRange(lineRange), length: 0))
                guard nextLine.location > lineRange.location else { break }
                lineRange = nextLine
                lineNumber += 1
            }
            if perLineResult, lastResultLine == lineNumber { continue }
            let snippetRange = NSMaxRange(range) <= NSMaxRange(lineRange)
                ? lineRange : nsContent.lineRange(for: range)
            if cachedSnippetRange != snippetRange {
                cachedSnippet = nsContent.substring(with: snippetRange).trimmingCharacters(in: .newlines)
                cachedSnippetRange = snippetRange
            }
            results.append(FindInFilesMatch(
                filePath: filePath,
                line: lineNumber,
                column: range.location - lineRange.location + 1,
                lineText: cachedSnippet
            ))
            lastResultLine = lineNumber
        }

        return results
    }

    public static func matchesFilter(_ filename: String, filters: [String]) -> Bool {
        for filter in filters {
            let pattern = filter
                .replacingOccurrences(of: ".", with: "\\.")
                .replacingOccurrences(of: "*", with: ".*")
                .replacingOccurrences(of: "?", with: ".")
            if filename.range(of: "^\(pattern)$", options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    public static func parseFilters(_ filter: String) -> [String] {
        filter
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
