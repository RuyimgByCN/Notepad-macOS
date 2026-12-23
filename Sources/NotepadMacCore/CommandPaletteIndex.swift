import Foundation

/// A single executable command or document symbol shown in the Command Palette.
public struct CommandPaletteItem: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case menuCommand
        case functionSymbol(line: Int)
    }

    public let id: String
    public let title: String
    public let category: String
    public let shortcutDisplay: String
    public let keywords: String
    public let isEnabled: Bool
    public let kind: Kind

    public init(
        id: String,
        title: String,
        category: String,
        shortcutDisplay: String = "",
        keywords: String = "",
        isEnabled: Bool = true,
        kind: Kind = .menuCommand
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.shortcutDisplay = shortcutDisplay
        self.keywords = keywords
        self.isEnabled = isEnabled
        self.kind = kind
    }
}

/// Pure indexing, fuzzy ranking, and shortcut formatting logic for Command Palette.
public enum CommandPaletteIndex {
    public static func filterAndRank(
        items: [CommandPaletteItem],
        rawQuery: String,
        recentIDs: [String] = [],
        limit: Int = 100
    ) -> [CommandPaletteItem] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let symbolOnlyMode = trimmed.hasPrefix("@")
        let query = symbolOnlyMode
            ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed

        var recentBonusByID: [String: Int] = [:]
        for (index, id) in recentIDs.enumerated() where recentBonusByID[id] == nil {
            recentBonusByID[id] = max(20, 220 - index * 10)
        }

        let candidates: [CommandPaletteItem] = symbolOnlyMode
            ? items.filter {
                if case .functionSymbol = $0.kind { return true }
                return false
            }
            : items

        if query.isEmpty {
            let sorted = candidates.sorted { lhs, rhs in
                if lhs.isEnabled != rhs.isEnabled { return lhs.isEnabled }
                let lRecent = recentBonusByID[lhs.id] ?? 0
                let rRecent = recentBonusByID[rhs.id] ?? 0
                if lRecent != rRecent { return lRecent > rRecent }
                if lhs.category != rhs.category {
                    return lhs.category.localizedCaseInsensitiveCompare(rhs.category) == .orderedAscending
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            let cap = limit > 0 ? limit : sorted.count
            return Array(sorted.prefix(cap))
        }

        let tokens = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return [] }

        var scored: [(item: CommandPaletteItem, score: Int)] = []
        scored.reserveCapacity(min(candidates.count, limit))

        for item in candidates {
            guard let matchScore = score(item: item, tokens: tokens, fullQuery: query.lowercased()) else {
                continue
            }
            let recentBonus = recentBonusByID[item.id] ?? 0
            let enabledBonus = item.isEnabled ? 1_000 : 0
            scored.append((item, enabledBonus + matchScore + recentBonus))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.item.isEnabled != rhs.item.isEnabled { return lhs.item.isEnabled }
            return lhs.item.title.localizedCaseInsensitiveCompare(rhs.item.title) == .orderedAscending
        }

        let cap = limit > 0 ? limit : scored.count
        return scored.prefix(cap).map(\.item)
    }

    /// Formats a macOS `NSEvent.ModifierFlags.rawValue` and `keyEquivalent` into display symbols (`⌃⌥⇧⌘X`).
    public static func formatShortcut(keyEquivalent: String, modifierRawValue: UInt) -> String {
        guard !keyEquivalent.isEmpty else { return "" }

        let controlFlag: UInt = 1 << 18
        let optionFlag: UInt = 1 << 19
        let shiftFlag: UInt = 1 << 17
        let commandFlag: UInt = 1 << 20

        var prefix = ""
        if modifierRawValue & controlFlag != 0 { prefix += "⌃" }
        if modifierRawValue & optionFlag != 0 { prefix += "⌥" }
        if modifierRawValue & shiftFlag != 0 { prefix += "⇧" }
        if modifierRawValue & commandFlag != 0 { prefix += "⌘" }

        let keyDisplay = displayKey(keyEquivalent)
        return prefix + keyDisplay
    }

    private static func displayKey(_ key: String) -> String {
        guard let scalar = key.unicodeScalars.first else { return key.uppercased() }
        switch scalar.value {
        case 0x0D, 0x03: return "↵"
        case 0x09: return "⇥"
        case 0x1B: return "⎋"
        case 0x7F, 0x08: return "⌫"
        case 0xF700: return "↑"
        case 0xF701: return "↓"
        case 0xF702: return "←"
        case 0xF703: return "→"
        case 0xF704...0xF713:
            return "F\(scalar.value - 0xF704 + 1)"
        case 0x20:
            return "Space"
        default:
            return key.uppercased()
        }
    }

    private static func score(item: CommandPaletteItem, tokens: [String], fullQuery: String) -> Int? {
        let lowerTitle = item.title.lowercased()
        let lowerCategory = item.category.lowercased()
        let lowerKeywords = item.keywords.lowercased()
        let combined = "\(lowerCategory) \(lowerTitle) \(lowerKeywords)"

        var total = 0
        for token in tokens {
            if let titleScore = matchField(token: token, field: lowerTitle, weight: 3) {
                total += titleScore
            } else if let catScore = matchField(token: token, field: lowerCategory, weight: 2) {
                total += catScore
            } else if let kwScore = matchField(token: token, field: lowerKeywords, weight: 2) {
                total += kwScore
            } else if let combinedScore = subsequenceMatch(needle: Array(token), haystack: Array(combined)) {
                total += combinedScore
            } else {
                return nil
            }
        }

        if lowerTitle == fullQuery {
            total += 400
        } else if lowerTitle.hasPrefix(fullQuery) {
            total += 220
        } else if lowerTitle.contains(fullQuery) {
            total += 120
        }

        if case .menuCommand = item.kind {
            total += 15
        }
        return total
    }

    private static func matchField(token: String, field: String, weight: Int) -> Int? {
        guard !field.isEmpty else { return nil }
        if field == token { return 180 * weight }
        if field.hasPrefix(token) { return 130 * weight }
        if field.contains(token) { return 90 * weight }
        if let sub = subsequenceMatch(needle: Array(token), haystack: Array(field)) {
            return sub * weight
        }
        return nil
    }

    private static func subsequenceMatch(needle: [Character], haystack: [Character]) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        var nIdx = 0
        var hIdx = 0
        var score = 40
        var consecutive = 0

        while nIdx < needle.count && hIdx < haystack.count {
            if haystack[hIdx] == needle[nIdx] {
                consecutive += 1
                score += 10 + consecutive * 6
                if hIdx == 0 || haystack[hIdx - 1] == " " || haystack[hIdx - 1] == "/" {
                    score += 18
                }
                nIdx += 1
            } else {
                consecutive = 0
            }
            hIdx += 1
        }
        return nIdx == needle.count ? score : nil
    }
}
