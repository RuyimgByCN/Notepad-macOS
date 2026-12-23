import Foundation
import Testing
@testable import NotepadMacCore

@Test func gitIgnoreIgnoresCommentsBlankLinesAndGitDir() {
    let stack = GitIgnoreStack().appending(
        gitignoreContent: """
        # comment line

        *.log
        \\#literal-hash.txt
        """,
        directoryRelativePath: ""
    )

    #expect(stack.isIgnored(relativePath: ".git", isDirectory: true))
    #expect(stack.isIgnored(relativePath: ".git/config", isDirectory: false))
    #expect(stack.isIgnored(relativePath: "debug.log", isDirectory: false))
    #expect(stack.isIgnored(relativePath: "sub/app.log", isDirectory: false))
    #expect(stack.isIgnored(relativePath: "#literal-hash.txt", isDirectory: false))
    #expect(!stack.isIgnored(relativePath: "main.swift", isDirectory: false))
}

@Test func gitIgnoreHandlesNegationDirectoryOnlyAndTrailingSpaces() {
    let stack = GitIgnoreStack().appending(
        gitignoreContent: """
        *.log
        !important.log
        build/
        spaced\\\u{20}
        """,
        directoryRelativePath: ""
    )

    #expect(stack.isIgnored(relativePath: "a.log", isDirectory: false))
    #expect(!stack.isIgnored(relativePath: "important.log", isDirectory: false))
    // `build/` matches directories, not regular files named `build`
    #expect(stack.isIgnored(relativePath: "build", isDirectory: true))
    #expect(stack.isIgnored(relativePath: "src/build", isDirectory: true))
    #expect(stack.isIgnored(relativePath: "build/output.o", isDirectory: false))
    #expect(!stack.isIgnored(relativePath: "build", isDirectory: false))
    #expect(stack.isIgnored(relativePath: "spaced ", isDirectory: false))
}

@Test func gitIgnoreHandlesAnchoredAndDoubleStarPatterns() {
    let stack = GitIgnoreStack().appending(
        gitignoreContent: """
        /rootOnly.txt
        docs/*.md
        **/generated/**
        a/**/z.txt
        """,
        directoryRelativePath: ""
    )

    #expect(stack.isIgnored(relativePath: "rootOnly.txt", isDirectory: false))
    #expect(!stack.isIgnored(relativePath: "nested/rootOnly.txt", isDirectory: false))

    #expect(stack.isIgnored(relativePath: "docs/guide.md", isDirectory: false))
    #expect(!stack.isIgnored(relativePath: "docs/sub/guide.md", isDirectory: false))

    #expect(stack.isIgnored(relativePath: "generated/foo.swift", isDirectory: false))
    #expect(stack.isIgnored(relativePath: "pkg/generated/sub/bar.swift", isDirectory: false))

    #expect(stack.isIgnored(relativePath: "a/z.txt", isDirectory: false))
    #expect(stack.isIgnored(relativePath: "a/b/c/z.txt", isDirectory: false))
    #expect(!stack.isIgnored(relativePath: "x/a/z.txt", isDirectory: false))
}

@Test func gitIgnoreNestedRulesScopeAndOverrideParent() {
    var stack = GitIgnoreStack().appending(
        gitignoreContent: """
        *.tmp
        """,
        directoryRelativePath: ""
    )
    stack = stack.appending(
        gitignoreContent: """
        !keep.tmp
        local.dat
        """,
        directoryRelativePath: "Sources/Sub"
    )

    #expect(stack.isIgnored(relativePath: "root.tmp", isDirectory: false))
    #expect(stack.isIgnored(relativePath: "Sources/Sub/drop.tmp", isDirectory: false))
    #expect(!stack.isIgnored(relativePath: "Sources/Sub/keep.tmp", isDirectory: false))
    #expect(stack.isIgnored(relativePath: "Sources/Sub/local.dat", isDirectory: false))
    #expect(!stack.isIgnored(relativePath: "Sources/Other/local.dat", isDirectory: false))
}

@Test func gitIgnoreSupportsCharacterClassesAndQuestionMark() {
    let stack = GitIgnoreStack().appending(
        gitignoreContent: """
        file?.txt
        part[0-9].bin
        [!a-z].dat
        """,
        directoryRelativePath: ""
    )

    #expect(stack.isIgnored(relativePath: "file1.txt", isDirectory: false))
    #expect(!stack.isIgnored(relativePath: "file12.txt", isDirectory: false))
    #expect(stack.isIgnored(relativePath: "part7.bin", isDirectory: false))
    #expect(!stack.isIgnored(relativePath: "parta.bin", isDirectory: false))
    #expect(stack.isIgnored(relativePath: "9.dat", isDirectory: false))
    #expect(!stack.isIgnored(relativePath: "k.dat", isDirectory: false))
}
