import Foundation

struct CommandLineArgs {
    struct FileTarget: Equatable {
        let url: URL
        let line: Int?
        let column: Int?
    }

    static let smokeSessionIsolationArgument = "--smoke-no-session-persistence"

    let fileTargets: [FileTarget]
    var fileURLs: [URL] { fileTargets.map(\.url) }
    let folderURLs: [URL]
    /// File paths passed on the command line that do not exist yet.
    let newFileURLs: [URL]
    let readStdin: Bool
    let noSession: Bool
    let noPlugin: Bool
    let alwaysOnTop: Bool
    let readOnly: Bool
    let monitoring: Bool
    let gotoLine: Int?
    let gotoColumn: Int?
    let gotoPosition: Int?
    let languageName: String?
    let openFoldersAsWorkspace: Bool
    let windowX: Int?
    let windowY: Int?
    /// Session file to open on launch (overrides any saved session)
    let openSessionURL: URL?
    /// When true, print usage and exit without launching the app
    let printHelpAndExit: Bool

    private static let helpFlags: Set<String> = ["-help", "--help", "-h", "--h"]
    private static let nonPersistingSessionFlags: Set<String> = [
        smokeSessionIsolationArgument,
        "-help", "--help", "-h", "--h",
        "-nosession", "--nosession"
    ]

    var hasLaunchTargets: Bool {
        !fileTargets.isEmpty || !newFileURLs.isEmpty || !folderURLs.isEmpty || readStdin
    }

    static func requestsHelpOnly(_ args: some Collection<String>) -> Bool {
        args.contains { helpFlags.contains($0) }
    }

    static func shouldPersistSession(_ args: some Collection<String>) -> Bool {
        !args.contains { nonPersistingSessionFlags.contains($0) }
    }

    static func splitPathLineColumn(_ raw: String) -> (path: String, line: Int, column: Int?)? {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count >= 3 {
            let colPart = parts[parts.count - 1]
            let linePart = parts[parts.count - 2]
            if let col = Int(colPart), col > 0, let line = Int(linePart), line > 0 {
                let prefix = parts.dropLast(2).joined(separator: ":")
                if !prefix.isEmpty {
                    return (prefix, line, col)
                }
            }
        }
        if parts.count >= 2 {
            let linePart = parts[parts.count - 1]
            if let line = Int(linePart), line > 0 {
                let prefix = parts.dropLast(1).joined(separator: ":")
                if !prefix.isEmpty {
                    return (prefix, line, nil)
                }
            }
        }
        return nil
    }

    static func parse(_ args: any Collection<String>) -> CommandLineArgs {
        var fileTargets: [FileTarget] = []
        var folderURLs: [URL] = []
        var newFileURLs: [URL] = []
        var readStdin = false
        var noSession = false
        var noPlugin = false
        var alwaysOnTop = false
        var readOnly = false
        var monitoring = false
        var gotoLine: Int? = nil
        var gotoColumn: Int? = nil
        var gotoPosition: Int? = nil
        var languageName: String? = nil
        var openFoldersAsWorkspace = false
        var windowX: Int? = nil
        var windowY: Int? = nil
        var openSessionURL: URL? = nil
        var printHelpAndExit = false

        var iterator = args.makeIterator()
        while let arg = iterator.next() {
            switch arg {
            case "-", "--stdin":
                readStdin = true
            case "-nosession", "--nosession":
                noSession = true
            case "-noPlugin", "--noPlugin":
                noPlugin = true
            case "-alwaysOnTop", "--alwaysOnTop":
                alwaysOnTop = true
            case "-ro", "-readOnly", "--ro", "--readOnly",
                 "-fullReadOnly", "--fullReadOnly":
                readOnly = true
            case "-monitor", "--monitor":
                monitoring = true
            case "-openFoldersAsWorkspace", "--openFoldersAsWorkspace":
                openFoldersAsWorkspace = true
            case "-multiInst", "--multiInst":
                // On macOS each launch is already a new instance; flag is accepted but no-op
                break
            case "-notabbar", "--notabbar", "-systemtray", "--systemtray",
                 "-loadingTime", "--loadingTime",
                 "-quickPrint", "--quickPrint", "-r", "--r":
                // Windows-only or unsupported flags: accepted silently
                break
            case "-help", "--help", "-h", "--h":
                printHelpAndExit = true
            case "-openSession", "--openSession":
                if let next = iterator.next() {
                    let url = URL(fileURLWithPath: next).resolvingSymlinksInPath()
                    if FileManager.default.fileExists(atPath: url.path) {
                        openSessionURL = url
                    }
                }
            case "-n", "--n":
                if let next = iterator.next(), let line = Int(next) {
                    gotoLine = line
                }
            case "-c", "--c":
                if let next = iterator.next(), let col = Int(next) {
                    gotoColumn = col
                }
            case "-p", "--p":
                if let next = iterator.next(), let pos = Int(next) {
                    gotoPosition = pos
                }
            case "-x", "--x":
                if let next = iterator.next(), let x = Int(next) {
                    windowX = x
                }
            case "-y", "--y":
                if let next = iterator.next(), let y = Int(next) {
                    windowY = y
                }
            case "-l", "--l":
                languageName = iterator.next()
            case "-lLanguage", "--lLanguage":
                languageName = iterator.next()
            case "-udl", "--udl":
                languageName = iterator.next()  // treat UDL name as language name
            default:
                if !arg.hasPrefix("-") {
                    let directURL = URL(fileURLWithPath: arg).resolvingSymlinksInPath()
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: directURL.path, isDirectory: &isDir) {
                        if isDir.boolValue {
                            folderURLs.append(directURL)
                        } else {
                            fileTargets.append(FileTarget(url: directURL, line: nil, column: nil))
                        }
                    } else if let split = splitPathLineColumn(arg) {
                        let baseURL = URL(fileURLWithPath: split.path).resolvingSymlinksInPath()
                        var baseIsDir: ObjCBool = false
                        if FileManager.default.fileExists(atPath: baseURL.path, isDirectory: &baseIsDir),
                           !baseIsDir.boolValue {
                            fileTargets.append(FileTarget(url: baseURL, line: split.line, column: split.column))
                        } else {
                            newFileURLs.append(directURL)
                        }
                    } else {
                        newFileURLs.append(directURL)
                    }
                }
            }
        }

        return CommandLineArgs(
            fileTargets: fileTargets,
            folderURLs: folderURLs,
            newFileURLs: newFileURLs,
            readStdin: readStdin,
            noSession: noSession,
            noPlugin: noPlugin,
            alwaysOnTop: alwaysOnTop,
            readOnly: readOnly,
            monitoring: monitoring,
            gotoLine: gotoLine,
            gotoColumn: gotoColumn,
            gotoPosition: gotoPosition,
            languageName: languageName,
            openFoldersAsWorkspace: openFoldersAsWorkspace,
            windowX: windowX,
            windowY: windowY,
            openSessionURL: openSessionURL,
            printHelpAndExit: printHelpAndExit
        )
    }
}
