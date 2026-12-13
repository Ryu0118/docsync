// swiftformat:disable redundantSwiftTestingSuite
@testable import DocSyncKit
import Foundation
import Testing

@Suite
struct GlobMatchTableTests {
    private let fm = FileManager.default

    /// A file list large enough to be split across several concurrent chunks.
    private static let manyFiles: [String] = (0 ..< 1500).map { index in
        switch index % 5 {
        case 0: "Sources/Module\(index % 7)/File\(index).swift"
        case 1: "Tests/Module\(index % 7)/File\(index)Tests.swift"
        case 2: "docs/guide\(index).md"
        case 3: "日本語/ファイル\(index).md"
        default: "root\(index).txt"
        }
    }

    private static let patterns = [
        "Sources/**/*.swift", "Tests/**", "docs/*.md", "**/*.md", "日本語/*.md", "*.txt", "**/File1?.swift",
        "Sources/Module3/**", "nothing/**",
    ]

    @Test
    func tableMatchesEqualPerPatternFilteringInFileListOrder() async {
        let table = await GlobMatchTable(patterns: Self.patterns, files: Self.manyFiles)
        for pattern in Self.patterns {
            let expected = Self.manyFiles.filter { GlobPattern(pattern).matches($0) }
            #expect(table.matches(for: pattern) == expected, "pattern=\(pattern)")
        }
    }

    @Test
    func unknownPatternHasNoEntryAndEmptyInputsAreHandled() async {
        let table = await GlobMatchTable(patterns: ["a/*"], files: [])
        #expect(table.matches(for: "a/*")?.isEmpty == true)
        #expect(table.matches(for: "b/*") == nil)
        let empty = await GlobMatchTable(patterns: [], files: ["a"])
        #expect(empty.matches(for: "a/*") == nil)
    }

    @Test
    func expandThroughTableEqualsExpandThroughFileList() async throws {
        let sources = ["Sources/**/*.swift", "docs/guide2.md", "*.txt", "docs/*.md"]
        let globs = GlobExpander.globPatterns(in: sources)
        #expect(globs == ["Sources/**/*.swift", "*.txt", "docs/*.md"])
        let table = await GlobMatchTable(patterns: globs, files: Self.manyFiles)

        let viaTable = try GlobExpander.expand(patterns: sources, table: table)
        let viaFiles = try GlobExpander.expand(
            patterns: sources,
            excludes: [],
            relativeTo: URL(filePath: "/nonexistent"),
            fileManager: fm,
            cachedAllFiles: Self.manyFiles,
        )
        #expect(viaTable == viaFiles)
    }

    @Test
    func emptyMatchStillThrowsNoGlobMatches() async {
        let table = await GlobMatchTable(patterns: ["nothing/**"], files: Self.manyFiles)
        #expect(throws: ChecksumError.noGlobMatches("nothing/**")) {
            try GlobExpander.expand(patterns: ["nothing/**"], table: table)
        }
    }
}
