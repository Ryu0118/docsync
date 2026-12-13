// swiftformat:disable redundantSwiftTestingSuite
@testable import DocSyncKit
import Testing

/// Verifies that the compiled, byte-based matcher returns exactly what the original
/// `[Character]`-based recursive matcher returned.
@Suite
struct GlobPatternEquivalenceTests {
    static let patterns: [String] = [
        "", "/", "a", "a/b", "a/b/c", "*", "**", "***", "**/", "/**", "*/*", "**/**",
        "a/**", "a/**/", "**/a", "**/a/**", "a/**/b", "a/**/**/b", "a/*/b", "x**", "**x", "*x*", "a*b*c",
        "?", "??", "a?c", "?/?", "a/?", "*.swift", ".*", "*.*", "**/*", "**/*.swift", "Sources/**/*.swift",
        "Sources/Rules/*Rule.swift", "[ab].swift", "[!a]", "docs/*.md", "docs/README.md",
        ".build/**", "**/.build/**", "**/node_modules/**", "**/*.generated.swift", "**/.DS_Store",
        "DerivedData/**", "**/DerivedData/**", ".claude/worktrees/**", "日本語/**", "日本語/*.md", "**/ファイル.md",
        "?本語", "é*", "\u{65}\u{301}*", "K*", "a\r\nb", "a?b",
    ]

    static let paths: [String] = [
        "", "/", "a", "b", "abc", "aXc", "a/b", "a/c", "a/b/c", "a/x/b", "a/x/y/b", "a//b", "/a", "a/", "xb", "a/xb",
        ".build", ".build/x", ".build/x/y", "x/.build/y", "x/y/.build/z", ".buildkit/keep.swift",
        ".hidden", ".DS_Store", "a/.DS_Store", "a.swift", "a.b.swift", "[ab].swift", "a.swift/b",
        "Sources/A.swift", "Sources/Sub/A.swift", "Sources/Rules/ARule.swift", "Sources/Rules/A/ARule.swift",
        "docs/README.md", "docs/sub/README.md", "node_modules/a.js", "x/node_modules/a.js",
        "DerivedData/a", "x/DerivedData/a", ".claude/worktrees/w/x", "Foo.generated.swift", "a/Foo.generated.swift",
        "日本語", "日本語/ファイル.md", "日本語/sub/ファイル.md", "x/日本語/a.md", "本語", "日本語/a.md",
        "\u{e9}x", "\u{65}\u{301}x", "e", "K", "\u{212A}x", "a\r\nb", "a\rb", "a\nb", "a b", "a b/c d",
        "__docsync_skip_probe__", ".build/__docsync_skip_probe__", "x/.build/__docsync_skip_probe__",
        "dir/__docsync_skip_probe__", "😀/a", "a/😀", "a😀b",
    ]

    @Test
    func compiledMatcherAgreesWithLegacyOnFixedTable() {
        for pattern in Self.patterns {
            let compiled = GlobPattern(pattern)
            for path in Self.paths {
                let expected = LegacyGlob.matches(pattern: pattern, path: path)
                #expect(compiled.matches(path) == expected, "pattern=\(pattern.debugDescription) path=\(path.debugDescription)")
                #expect(compiled.matches(IndexedPath(path)) == expected, "indexed pattern=\(pattern.debugDescription) path=\(path.debugDescription)")
                #expect(GlobExpander.matchesGlob(pattern: pattern, path: path) == expected)
            }
        }
    }

    @Test
    func compiledMatcherAgreesWithLegacyOnGeneratedInputs() {
        var generator = SplitMix(seed: 0x00D0_C5C0)
        let patternAlphabet: [String] = ["a", "b", "/", "*", "**", "?", ".", "a", "/", "é"]
        let pathAlphabet: [String] = ["a", "b", "/", ".", "a", "/", "é", "b"]
        let generatedPaths = (0 ..< 400).map { _ in generator.string(from: pathAlphabet, maxLength: 8) }
        let indexed = generatedPaths.map(IndexedPath.init)
        for _ in 0 ..< 1500 {
            let pattern = generator.string(from: patternAlphabet, maxLength: 6)
            let compiled = GlobPattern(pattern)
            for (path, prepared) in zip(generatedPaths, indexed) {
                let expected = LegacyGlob.matches(pattern: pattern, path: path)
                if compiled.matches(prepared) != expected {
                    Issue.record("pattern=\(pattern.debugDescription) path=\(path.debugDescription) expected=\(expected)")
                    return
                }
            }
        }
    }

    struct Expectation: CustomTestStringConvertible {
        let pattern: String
        let path: String
        let matches: Bool
        var testDescription: String {
            "\(pattern.debugDescription) vs \(path.debugDescription) -> \(matches)"
        }
    }

    /// Hand-written expectations, independent of the legacy oracle.
    @Test(arguments: [
        Expectation(pattern: "*", path: "a", matches: true),
        Expectation(pattern: "*", path: "a/b", matches: false),
        Expectation(pattern: "*", path: "", matches: true),
        Expectation(pattern: "**", path: "a/b/c", matches: true),
        Expectation(pattern: "**", path: "", matches: true),
        Expectation(pattern: "a/**", path: "a/b/c", matches: true),
        Expectation(pattern: "a/**", path: "a/", matches: true),
        Expectation(pattern: "a/**", path: "a", matches: false),
        Expectation(pattern: "**/a", path: "a", matches: true),
        Expectation(pattern: "**/a", path: "x/y/a", matches: true),
        Expectation(pattern: "**/a/**", path: "x/a/y", matches: true),
        Expectation(pattern: "**/a/**", path: "x/b/y", matches: false),
        Expectation(pattern: "**/.build/**", path: ".build/x", matches: true),
        Expectation(pattern: ".build/**", path: "x/.build/y", matches: false),
        Expectation(pattern: "a/**/b", path: "a/b", matches: true),
        Expectation(pattern: "a/**/b", path: "a/x/y/b", matches: true),
        Expectation(pattern: "?", path: "a", matches: true),
        Expectation(pattern: "?", path: "/", matches: false),
        Expectation(pattern: "?", path: "", matches: false),
        Expectation(pattern: "a?c", path: "abc", matches: true),
        Expectation(pattern: "a?c", path: "a/c", matches: false),
        Expectation(pattern: "[ab].swift", path: "[ab].swift", matches: true),
        Expectation(pattern: "[ab].swift", path: "a.swift", matches: false),
        Expectation(pattern: ".*", path: ".hidden", matches: true),
        Expectation(pattern: "*.swift", path: ".swift", matches: true),
        Expectation(pattern: "日本語/**", path: "日本語/ファイル.md", matches: true),
        Expectation(pattern: "?本語", path: "日本語", matches: true),
        Expectation(pattern: "?", path: "日本", matches: false),
        Expectation(pattern: "é*", path: "e\u{301}x", matches: true),
        Expectation(pattern: "docs/*.md", path: "docs/a/b.md", matches: false),
    ])
    func handWrittenExpectations(_ expectation: Expectation) {
        #expect(GlobPattern(expectation.pattern).matches(expectation.path) == expectation.matches)
        #expect(GlobExpander.matchesGlob(pattern: expectation.pattern, path: expectation.path) == expectation.matches)
    }
}

/// Deterministic generator so failures are reproducible.
private struct SplitMix {
    var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func string(from alphabet: [String], maxLength: Int) -> String {
        let length = Int(next() % UInt64(maxLength + 1))
        return (0 ..< length).map { _ in alphabet[Int(next() % UInt64(alphabet.count))] }.joined()
    }
}

/// Verbatim copy of the matcher that shipped before the compiled matcher (docsync 0.3.x).
private enum LegacyGlob {
    static func matches(pattern: String, path: String) -> Bool {
        matchGlob(pattern: Array(pattern), patternIndex: 0, path: Array(path), pathIndex: 0)
    }

    private static func matchGlob(pattern: [Character], patternIndex: Int, path: [Character], pathIndex: Int) -> Bool {
        var patIdx = patternIndex
        var pathIdx = pathIndex
        while patIdx < pattern.count {
            let char = pattern[patIdx]
            if char == "*" {
                return matchStar(pattern: pattern, patternIndex: patIdx, path: path, pathIndex: pathIdx)
            }
            if char == "?" {
                guard pathIdx < path.count, path[pathIdx] != "/" else { return false }
            } else {
                guard pathIdx < path.count, char == path[pathIdx] else { return false }
            }
            patIdx += 1
            pathIdx += 1
        }
        return pathIdx == path.count
    }

    private static func matchStar(pattern: [Character], patternIndex: Int, path: [Character], pathIndex: Int) -> Bool {
        let isDoublestar = patternIndex + 1 < pattern.count && pattern[patternIndex + 1] == "*"
        if isDoublestar {
            var nextPatIdx = patternIndex + 2
            if nextPatIdx < pattern.count, pattern[nextPatIdx] == "/" {
                nextPatIdx += 1
            }
            var tryPathIdx = pathIndex
            while true {
                if matchGlob(pattern: pattern, patternIndex: nextPatIdx, path: path, pathIndex: tryPathIdx) {
                    return true
                }
                if tryPathIdx >= path.count {
                    break
                }
                tryPathIdx += 1
            }
            return false
        }
        let nextPatIdx = patternIndex + 1
        var tryPathIdx = pathIndex
        while tryPathIdx < path.count, path[tryPathIdx] != "/" {
            if matchGlob(pattern: pattern, patternIndex: nextPatIdx, path: path, pathIndex: tryPathIdx) {
                return true
            }
            tryPathIdx += 1
        }
        return matchGlob(pattern: pattern, patternIndex: nextPatIdx, path: path, pathIndex: tryPathIdx)
    }
}
