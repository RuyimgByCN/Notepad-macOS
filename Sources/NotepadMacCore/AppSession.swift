import Foundation

public struct SessionCaretRecord: Codable, Equatable, Sendable {
    public let identity: EditorTabIdentity
    /// UTF-16 offset of the caret/insertion point.
    public let caretLocation: Int

    public init(identity: EditorTabIdentity, caretLocation: Int) {
        self.identity = identity.normalized
        self.caretLocation = caretLocation
    }
}

public struct SessionBookmarkRecord: Codable, Equatable, Sendable {
    public let identity: EditorTabIdentity
    public let bookmarks: BookmarkSet

    public init(identity: EditorTabIdentity, bookmarks: BookmarkSet) {
        self.identity = identity.normalized
        self.bookmarks = bookmarks
    }
}

public struct SessionSnapshotFileFallback: Equatable, Sendable {
    public let snapshotID: String
    public let fileURL: URL
    public let bookmarks: BookmarkSet
    public let folds: FoldState

    public init(
        snapshotID: String,
        fileURL: URL,
        bookmarks: BookmarkSet,
        folds: FoldState = FoldState()
    ) {
        self.snapshotID = snapshotID
        self.fileURL = fileURL.standardizedFileURL
        self.bookmarks = bookmarks
        self.folds = folds
    }
}

public struct SessionTabStateRecord: Codable, Equatable, Sendable {
    public let identity: EditorTabIdentity
    public let isPinned: Bool
    public let tabColorIndex: Int?
    public let wrapsLines: Bool?

    public init(identity: EditorTabIdentity, isPinned: Bool, tabColorIndex: Int?, wrapsLines: Bool? = nil) {
        self.identity = identity.normalized
        self.isPinned = isPinned
        self.tabColorIndex = tabColorIndex
        self.wrapsLines = wrapsLines
    }
}

public struct AppSession: Codable, Equatable, Sendable {
    public static let empty = AppSession(openFiles: [], activeFile: nil)

    public let openFiles: [URL]
    public let snapshots: [DocumentSnapshot]
    public let activeFile: URL?
    public let activeSnapshotID: String?
    public let bookmarks: [SessionBookmarkRecord]
    public let folds: [SessionFoldRecord]
    public let tabStates: [SessionTabStateRecord]
    public let caretPositions: [SessionCaretRecord]

    public init(
        openFiles: [URL],
        activeFile: URL?,
        snapshots: [DocumentSnapshot] = [],
        activeSnapshotID: String? = nil,
        bookmarks: [SessionBookmarkRecord] = [],
        folds: [SessionFoldRecord] = [],
        tabStates: [SessionTabStateRecord] = [],
        caretPositions: [SessionCaretRecord] = []
    ) {
        var seen: Set<URL> = []
        let standardizedOpenFiles = openFiles.compactMap { url -> URL? in
            let standardized = url.standardizedFileURL
            return seen.insert(standardized).inserted ? standardized : nil
        }

        var seenSnapshots: Set<String> = []
        let normalizedSnapshots = snapshots.compactMap { snapshot -> DocumentSnapshot? in
            guard !snapshot.id.isEmpty, seenSnapshots.insert(snapshot.id).inserted else { return nil }
            return snapshot
        }
        let snapshotIDs = Set(normalizedSnapshots.map(\.id))
        let normalizedActiveSnapshotID = activeSnapshotID.flatMap { snapshotIDs.contains($0) ? $0 : nil }
        let validTabIdentities = Set(
            standardizedOpenFiles.map { EditorTabIdentity.file($0) }
                + normalizedSnapshots.map { EditorTabIdentity.snapshot($0.id) }
        )
        var seenBookmarkIdentities: Set<EditorTabIdentity> = []
        let normalizedBookmarks = bookmarks.compactMap { record -> SessionBookmarkRecord? in
            let normalized = SessionBookmarkRecord(identity: record.identity, bookmarks: record.bookmarks)
            guard validTabIdentities.contains(normalized.identity),
                  !normalized.bookmarks.isEmpty,
                  seenBookmarkIdentities.insert(normalized.identity).inserted
            else {
                return nil
            }
            return normalized
        }
        var seenFoldIdentities: Set<EditorTabIdentity> = []
        let normalizedFolds = folds.compactMap { record -> SessionFoldRecord? in
            let normalized = SessionFoldRecord(identity: record.identity, folds: record.folds)
            guard validTabIdentities.contains(normalized.identity),
                  !normalized.folds.isEmpty,
                  seenFoldIdentities.insert(normalized.identity).inserted
            else {
                return nil
            }
            return normalized
        }

        self.openFiles = standardizedOpenFiles
        self.snapshots = normalizedSnapshots
        self.activeSnapshotID = normalizedActiveSnapshotID ?? (standardizedOpenFiles.isEmpty ? normalizedSnapshots.first?.id : nil)
        self.bookmarks = normalizedBookmarks
        self.folds = normalizedFolds
        self.tabStates = tabStates.filter { validTabIdentities.contains($0.identity) }
        self.caretPositions = caretPositions.filter { validTabIdentities.contains($0.identity) }

        guard let first = standardizedOpenFiles.first else {
            self.activeFile = nil
            return
        }

        if self.activeSnapshotID != nil {
            self.activeFile = nil
            return
        }

        let standardizedActiveFile = activeFile?.standardizedFileURL
        self.activeFile = standardizedActiveFile.flatMap { standardizedOpenFiles.contains($0) ? $0 : nil } ?? first
    }

    public func bookmarkSet(for identity: EditorTabIdentity) -> BookmarkSet {
        bookmarks.first { $0.identity == identity.normalized }?.bookmarks ?? BookmarkSet()
    }

    public func foldState(for identity: EditorTabIdentity) -> FoldState {
        folds.first { $0.identity == identity.normalized }?.folds ?? FoldState()
    }

    public func tabState(for identity: EditorTabIdentity) -> SessionTabStateRecord? {
        tabStates.first { $0.identity == identity.normalized }
    }

    public func caretLocation(for identity: EditorTabIdentity) -> Int? {
        caretPositions.first { $0.identity == identity.normalized }?.caretLocation
    }

    public func snapshotFileFallbacks(missingSnapshotIDs: Set<String>) -> [SessionSnapshotFileFallback] {
        snapshots.compactMap { snapshot in
            guard missingSnapshotIDs.contains(snapshot.id),
                  let originalFile = snapshot.originalFile
            else {
                return nil
            }

            return SessionSnapshotFileFallback(
                snapshotID: snapshot.id,
                fileURL: originalFile,
                bookmarks: bookmarkSet(for: .snapshot(snapshot.id)),
                folds: foldState(for: .snapshot(snapshot.id))
            )
        }
    }
}

extension AppSession {
    private enum CodingKeys: String, CodingKey {
        case openFiles
        case snapshots
        case activeFile
        case activeSnapshotID
        case bookmarks
        case folds
        case tabStates
        case caretPositions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            openFiles: try container.decodeIfPresent([URL].self, forKey: .openFiles) ?? [],
            activeFile: try container.decodeIfPresent(URL.self, forKey: .activeFile),
            snapshots: try container.decodeIfPresent([DocumentSnapshot].self, forKey: .snapshots) ?? [],
            activeSnapshotID: try container.decodeIfPresent(String.self, forKey: .activeSnapshotID),
            bookmarks: try container.decodeIfPresent([SessionBookmarkRecord].self, forKey: .bookmarks) ?? [],
            folds: try container.decodeIfPresent([SessionFoldRecord].self, forKey: .folds) ?? [],
            tabStates: try container.decodeIfPresent([SessionTabStateRecord].self, forKey: .tabStates) ?? [],
            caretPositions: try container.decodeIfPresent([SessionCaretRecord].self, forKey: .caretPositions) ?? []
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(openFiles, forKey: .openFiles)
        try container.encode(snapshots, forKey: .snapshots)
        try container.encodeIfPresent(activeFile, forKey: .activeFile)
        try container.encodeIfPresent(activeSnapshotID, forKey: .activeSnapshotID)
        try container.encode(bookmarks, forKey: .bookmarks)
        try container.encode(folds, forKey: .folds)
        try container.encode(tabStates, forKey: .tabStates)
        try container.encode(caretPositions, forKey: .caretPositions)
    }
}

public final class SessionStore {
    private enum Key {
        static let openFiles = "notepadMac.session.openFiles"
        static let activeFile = "notepadMac.session.activeFile"
        static let snapshots = "notepadMac.session.snapshots"
        static let activeSnapshotID = "notepadMac.session.activeSnapshotID"
        static let bookmarks = "notepadMac.session.bookmarks"
        static let folds = "notepadMac.session.folds"
        static let tabStates = "notepadMac.session.tabStates"
        static let caretPositions = "notepadMac.session.caretPositions"
        static let legacyMigrationVersion = "notepadMac.session.legacyMigrationVersion"
    }

    private static let currentLegacyMigrationVersion = 2

    private let defaults: UserDefaults
    private let legacyDefaults: UserDefaults?

    public init(defaults: UserDefaults = .standard, legacyDefaults: UserDefaults? = nil) {
        self.defaults = defaults
        self.legacyDefaults = legacyDefaults
    }

    public func load() -> AppSession {
        let session = load(from: defaults)
        guard defaults.integer(forKey: Key.legacyMigrationVersion) < Self.currentLegacyMigrationVersion,
              let legacyDefaults else {
            return session
        }

        let legacySession = load(from: legacyDefaults)
        guard hasRestorableContent(legacySession) else {
            finishLegacyMigration()
            return session
        }

        let migratedSession = hasRestorableContent(session)
            ? merge(session, with: legacySession)
            : legacySession
        save(migratedSession)
        finishLegacyMigration()
        return migratedSession
    }

    private func load(from defaults: UserDefaults) -> AppSession {
        let openFiles = defaults.stringArray(forKey: Key.openFiles)?
            .map { URL(fileURLWithPath: $0) } ?? []
        let activeFile = defaults.string(forKey: Key.activeFile)
            .map { URL(fileURLWithPath: $0) }
        let snapshots = (defaults.data(forKey: Key.snapshots))
            .flatMap { try? JSONDecoder().decode([DocumentSnapshot].self, from: $0) } ?? []
        let activeSnapshotID = defaults.string(forKey: Key.activeSnapshotID)
        let bookmarks = (defaults.data(forKey: Key.bookmarks))
            .flatMap { try? JSONDecoder().decode([SessionBookmarkRecord].self, from: $0) } ?? []
        let folds = (defaults.data(forKey: Key.folds))
            .flatMap { try? JSONDecoder().decode([SessionFoldRecord].self, from: $0) } ?? []
        let tabStates = (defaults.data(forKey: Key.tabStates))
            .flatMap { try? JSONDecoder().decode([SessionTabStateRecord].self, from: $0) } ?? []
        let caretPositions = (defaults.data(forKey: Key.caretPositions))
            .flatMap { try? JSONDecoder().decode([SessionCaretRecord].self, from: $0) } ?? []

        return AppSession(
            openFiles: openFiles,
            activeFile: activeFile,
            snapshots: snapshots,
            activeSnapshotID: activeSnapshotID,
            bookmarks: bookmarks,
            folds: folds,
            tabStates: tabStates,
            caretPositions: caretPositions
        )
    }

    private func hasRestorableContent(_ session: AppSession) -> Bool {
        !session.snapshots.isEmpty || session.openFiles.contains {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    private func merge(_ current: AppSession, with legacy: AppSession) -> AppSession {
        let currentBookmarkIdentities = Set(current.bookmarks.map(\.identity))
        let currentFoldIdentities = Set(current.folds.map(\.identity))
        let currentTabStateIdentities = Set(current.tabStates.map(\.identity))
        let currentCaretIdentities = Set(current.caretPositions.map(\.identity))

        return AppSession(
            openFiles: current.openFiles + legacy.openFiles,
            activeFile: current.activeFile ?? legacy.activeFile,
            snapshots: current.snapshots + legacy.snapshots,
            activeSnapshotID: current.activeSnapshotID
                ?? (current.activeFile == nil ? legacy.activeSnapshotID : nil),
            bookmarks: current.bookmarks + legacy.bookmarks.filter {
                !currentBookmarkIdentities.contains($0.identity)
            },
            folds: current.folds + legacy.folds.filter {
                !currentFoldIdentities.contains($0.identity)
            },
            tabStates: current.tabStates + legacy.tabStates.filter {
                !currentTabStateIdentities.contains($0.identity)
            },
            caretPositions: current.caretPositions + legacy.caretPositions.filter {
                !currentCaretIdentities.contains($0.identity)
            }
        )
    }

    private func finishLegacyMigration() {
        defaults.set(Self.currentLegacyMigrationVersion, forKey: Key.legacyMigrationVersion)
        defaults.synchronize()
    }

    public func save(_ session: AppSession) {
        defaults.set(session.openFiles.map(\.path), forKey: Key.openFiles)
        defaults.set(session.activeFile?.path, forKey: Key.activeFile)
        defaults.set(session.activeSnapshotID, forKey: Key.activeSnapshotID)

        if session.snapshots.isEmpty {
            defaults.removeObject(forKey: Key.snapshots)
        } else if let data = try? JSONEncoder().encode(session.snapshots) {
            defaults.set(data, forKey: Key.snapshots)
        }

        if session.bookmarks.isEmpty {
            defaults.removeObject(forKey: Key.bookmarks)
        } else if let data = try? JSONEncoder().encode(session.bookmarks) {
            defaults.set(data, forKey: Key.bookmarks)
        }

        if session.folds.isEmpty {
            defaults.removeObject(forKey: Key.folds)
        } else if let data = try? JSONEncoder().encode(session.folds) {
            defaults.set(data, forKey: Key.folds)
        }

        if session.tabStates.isEmpty {
            defaults.removeObject(forKey: Key.tabStates)
        } else if let data = try? JSONEncoder().encode(session.tabStates) {
            defaults.set(data, forKey: Key.tabStates)
        }

        if session.caretPositions.isEmpty {
            defaults.removeObject(forKey: Key.caretPositions)
        } else if let data = try? JSONEncoder().encode(session.caretPositions) {
            defaults.set(data, forKey: Key.caretPositions)
        }

        defaults.synchronize()
    }

    public func clear() {
        defaults.removeObject(forKey: Key.openFiles)
        defaults.removeObject(forKey: Key.activeFile)
        defaults.removeObject(forKey: Key.snapshots)
        defaults.removeObject(forKey: Key.activeSnapshotID)
        defaults.removeObject(forKey: Key.bookmarks)
        defaults.removeObject(forKey: Key.folds)
        defaults.removeObject(forKey: Key.tabStates)
        defaults.removeObject(forKey: Key.caretPositions)
        defaults.synchronize()
    }
}
