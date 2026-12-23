import Foundation
import Testing
@testable import NotepadMac

@Test func commandLineArgsParsesFileLineColumnDirectoryAndStdin() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "cli-args-\(UUID().uuidString)")
    let subDir = dir.appending(path: "sub folder")
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let fileA = subDir.appending(path: "中文 文件.swift")
    try "let x = 1\n".write(to: fileA, atomically: true, encoding: .utf8)

    // Real file containing a colon in its filename must NOT be split into path:line
    let colonFile = dir.appending(path: "notes:10.txt")
    try "hello\n".write(to: colonFile, atomically: true, encoding: .utf8)

    let parsed = CommandLineArgs.parse([
        "\(fileA.path):42:8",
        colonFile.path,
        subDir.path,
        "--stdin",
        dir.appending(path: "missing.txt").path
    ])

    #expect(parsed.fileTargets == [
        CommandLineArgs.FileTarget(url: fileA.resolvingSymlinksInPath(), line: 42, column: 8),
        CommandLineArgs.FileTarget(url: colonFile.resolvingSymlinksInPath(), line: nil, column: nil)
    ])
    #expect(parsed.fileURLs == [
        fileA.resolvingSymlinksInPath(),
        colonFile.resolvingSymlinksInPath()
    ])
    #expect(parsed.folderURLs == [subDir.resolvingSymlinksInPath()])
    #expect(parsed.readStdin == true)
    #expect(parsed.newFileURLs == [dir.appending(path: "missing.txt").resolvingSymlinksInPath()])
}

@Test func commandLineArgsPreservesDashStdinAndLegacyFlags() {
    let parsed = CommandLineArgs.parse([
        "-nosession",
        "-ro",
        "-n", "12",
        "-c", "5",
        "-"
    ])

    #expect(parsed.noSession)
    #expect(parsed.readOnly)
    #expect(parsed.gotoLine == 12)
    #expect(parsed.gotoColumn == 5)
    #expect(parsed.readStdin)
}

@Test func commandLineArgsDisablesSessionPersistenceForHelpAndNoSessionFlags() {
    for flag in ["-help", "--help", "-h", "--h"] {
        #expect(CommandLineArgs.requestsHelpOnly([flag]))
        #expect(!CommandLineArgs.shouldPersistSession(["NotepadMac", flag]))
    }
    for flag in ["-nosession", "--nosession", CommandLineArgs.smokeSessionIsolationArgument] {
        #expect(!CommandLineArgs.requestsHelpOnly([flag]))
        #expect(!CommandLineArgs.shouldPersistSession(["NotepadMac", flag]))
    }
    #expect(!CommandLineArgs.requestsHelpOnly(["/tmp/a.txt"]))
    #expect(CommandLineArgs.shouldPersistSession(["NotepadMac", "/tmp/a.txt"]))
}
