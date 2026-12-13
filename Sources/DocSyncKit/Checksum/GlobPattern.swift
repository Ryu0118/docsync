import Foundation

/// A path prepared once so that many glob patterns can be matched against it cheaply.
///
/// Pure ASCII paths are matched on their UTF-8 bytes. Any other path keeps its `[Character]`
/// form so matching stays identical to Swift's grapheme-cluster semantics (canonical equivalence,
/// `?` consuming one extended grapheme cluster).
package struct IndexedPath: Sendable {
    /// The original path string.
    package let string: String
    let bytes: [UInt8]
    /// Non-nil only for paths that cannot be matched byte-wise.
    let characters: [Character]?

    /// Prepares `string` for repeated matching.
    package init(_ string: String) {
        self.string = string
        let bytes = Array(string.utf8)
        self.bytes = bytes
        characters = bytes.allSatisfy(GlobPattern.isByteMatchable) ? nil : Array(string)
    }
}

/// A glob pattern compiled once and matched many times.
///
/// Semantics (identical to the original `Character`-based matcher):
/// - `*` matches any run of characters within a single path component
/// - `**` matches any run of characters including `/`; one `/` directly after it is optional
/// - `?` matches exactly one character that is not `/`
/// - everything else (including `[` and `]`) is a literal
package struct GlobPattern: Sendable {
    /// The pattern text as written in the config.
    package let source: String
    private let bytes: [UInt8]
    private let characters: [Character]
    private let isByteMatchable: Bool
    private let prefilter: Prefilter

    /// Compiles `source` once.
    package init(_ source: String) {
        self.source = source
        let bytes = Array(source.utf8)
        self.bytes = bytes
        characters = Array(source)
        isByteMatchable = bytes.allSatisfy(Self.isByteMatchable)
        prefilter = Prefilter(pattern: bytes)
    }

    /// True if `byte` can never be part of a multi-scalar grapheme cluster or a canonical-equivalence pair.
    static func isByteMatchable(_ byte: UInt8) -> Bool {
        byte < 0x80 && byte != 0x0D
    }

    /// Returns true if `path` matches this pattern.
    package func matches(_ path: String) -> Bool {
        matches(IndexedPath(path))
    }

    /// Returns true if the prepared `path` matches this pattern.
    package func matches(_ path: IndexedPath) -> Bool {
        if isByteMatchable, path.characters == nil {
            guard prefilter.mightMatch(path.bytes) else { return false }
            return bytes.withUnsafeBufferPointer { pattern in
                path.bytes.withUnsafeBufferPointer { text in
                    GlobMatcher.match(pattern, 0, text, 0, .bytes)
                }
            }
        }
        let text = path.characters ?? Array(path.string)
        return characters.withUnsafeBufferPointer { pattern in
            text.withUnsafeBufferPointer { text in
                GlobMatcher.match(pattern, 0, text, 0, .characters)
            }
        }
    }

    /// Cheap necessary conditions derived from the literal parts of a pattern.
    ///
    /// Every literal byte of a pattern must appear in the path unchanged, so the leading literal,
    /// the trailing literal, and the longest inner literal run must all be present. A `/` right
    /// after a `*` is never treated as required because `**/` makes that slash optional.
    private struct Prefilter: Sendable {
        let isLiteral: Bool
        let prefix: [UInt8]
        let suffix: [UInt8]
        let longestRun: [UInt8]

        init(pattern: [UInt8]) {
            let star = UInt8(ascii: "*")
            let question = UInt8(ascii: "?")
            let slash = UInt8(ascii: "/")
            let required = pattern.indices.map { index -> Bool in
                let byte = pattern[index]
                if byte == star || byte == question {
                    return false
                }
                return !(byte == slash && index > 0 && pattern[index - 1] == star)
            }
            isLiteral = !required.contains(false)
            let first = required.firstIndex(of: false) ?? pattern.count
            let last = required.lastIndex(of: false).map { $0 + 1 } ?? 0
            prefix = Array(pattern[..<first])
            suffix = Array(pattern[last...])
            var best = 0 ..< 0
            var start: Int?
            for index in 0 ... pattern.count {
                let isRequired = index < pattern.count && required[index]
                if isRequired, start == nil {
                    start = index
                }
                if !isRequired, let begin = start {
                    if index - begin > best.count {
                        best = begin ..< index
                    }
                    start = nil
                }
            }
            longestRun = Array(pattern[best])
        }

        func mightMatch(_ path: [UInt8]) -> Bool {
            if isLiteral {
                return path == prefix
            }
            guard path.count >= prefix.count + suffix.count, path.starts(with: prefix) else { return false }
            if !suffix.isEmpty, !path.suffix(suffix.count).elementsEqual(suffix) {
                return false
            }
            return longestRun.isEmpty || Self.contains(path, longestRun)
        }

        private static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
            guard let head = needle.first, haystack.count >= needle.count else { return false }
            return haystack.withUnsafeBufferPointer { text in
                needle.withUnsafeBufferPointer { run in
                    for start in 0 ... (text.count - run.count) where text[start] == head {
                        var offset = 1
                        while offset < run.count, text[start + offset] == run[offset] {
                            offset += 1
                        }
                        if offset == run.count {
                            return true
                        }
                    }
                    return false
                }
            }
        }
    }
}

/// The special elements of the glob grammar for one element type.
private struct GlobSymbols<Element: Equatable & Sendable>: Sendable {
    let star: Element
    let question: Element
    let slash: Element
}

extension GlobSymbols<UInt8> {
    static let bytes = Self(star: UInt8(ascii: "*"), question: UInt8(ascii: "?"), slash: UInt8(ascii: "/"))
}

extension GlobSymbols<Character> {
    static let characters = Self(star: "*", question: "?", slash: "/")
}

private enum GlobMatcher {
    /// Backtracking glob matcher shared by the byte and the grapheme-cluster paths.
    static func match<Element: Equatable & Sendable>(
        _ pattern: UnsafeBufferPointer<Element>,
        _ patternStart: Int,
        _ text: UnsafeBufferPointer<Element>,
        _ textStart: Int,
        _ symbols: GlobSymbols<Element>,
    ) -> Bool {
        var patIdx = patternStart
        var textIdx = textStart
        while patIdx < pattern.count {
            let element = pattern[patIdx]
            if element == symbols.star {
                return matchStar(pattern, patIdx, text, textIdx, symbols)
            }
            guard textIdx < text.count else { return false }
            if element == symbols.question {
                guard text[textIdx] != symbols.slash else { return false }
            } else {
                guard element == text[textIdx] else { return false }
            }
            patIdx += 1
            textIdx += 1
        }
        return textIdx == text.count
    }

    /// Handles the `*` / `**` at `patternIndex`.
    static func matchStar<Element: Equatable & Sendable>(
        _ pattern: UnsafeBufferPointer<Element>,
        _ patternIndex: Int,
        _ text: UnsafeBufferPointer<Element>,
        _ textIndex: Int,
        _ symbols: GlobSymbols<Element>,
    ) -> Bool {
        var attempt = textIndex
        if patternIndex + 1 < pattern.count, pattern[patternIndex + 1] == symbols.star {
            var next = patternIndex + 2
            if next < pattern.count, pattern[next] == symbols.slash {
                next += 1
            }
            while true {
                if match(pattern, next, text, attempt, symbols) {
                    return true
                }
                if attempt >= text.count {
                    return false
                }
                attempt += 1
            }
        }
        let next = patternIndex + 1
        while attempt < text.count, text[attempt] != symbols.slash {
            if match(pattern, next, text, attempt, symbols) {
                return true
            }
            attempt += 1
        }
        return match(pattern, next, text, attempt, symbols)
    }
}
