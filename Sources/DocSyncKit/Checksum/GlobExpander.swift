import FileManagerProtocol
import Foundation

/// Expands glob patterns in source lists to concrete file paths.
///
/// Supported syntax:
/// - Literal paths: `Sources/Foo/Bar.swift`
/// - `*` — matches any sequence of characters within a single path component (e.g. `Sources/Rules/*Rule.swift`)
/// - `**` — matches zero or more path components recursively (e.g. `Sources/**/*.swift`)
package enum GlobExpander {
    /// Expands `patterns` relative to `base`, returning a sorted, deduplicated list of file paths.
    ///
    /// Patterns without wildcards are returned as-is (existence is validated by ``ChecksumCalculator``).
    /// Glob patterns that match zero files throw ``ChecksumError/noGlobMatches(_:)``.
    package static func expand(
        patterns: [String],
        relativeTo base: URL,
        fileManager: some FileManagerProtocol,
    ) throws -> [String] {
        try expand(
            patterns: patterns,
            excludes: [],
            relativeTo: base,
            fileManager: fileManager,
            cachedAllFiles: nil,
        )
    }

    /// Expands `patterns` while removing any glob-matched paths covered by `excludes`.
    ///
    /// Literal (non-glob) entries in `patterns` bypass `excludes` so explicit user intent
    /// always wins. `cachedAllFiles` lets callers reuse a single directory enumeration
    /// across multiple `expand` invocations sharing the same `base`. Pass
    /// `cachedAllFilesAreExcluded: true` when that list came from
    /// ``collectAllFiles(under:fileManager:excludes:)`` with the same `excludes`, so the
    /// (otherwise defensive) re-filtering of every cached path against every exclude is skipped.
    package static func expand(
        patterns: [String],
        excludes: [String],
        relativeTo base: URL,
        fileManager: some FileManagerProtocol,
        cachedAllFiles: [String]?,
        cachedAllFilesAreExcluded: Bool = false,
    ) throws -> [String] {
        let lazyAllFiles = LazyThrowing<[String]> {
            // Unless the caller says the cache is already filtered, we cannot know whether they
            // pre-applied excludes, so we re-apply here defensively. The cache-less path delegates to
            // the excludes-aware collectAllFiles so that subpath entries matching excludes
            // are dropped *before* the expensive per-path fileExists check runs.
            if let cachedAllFiles {
                guard !excludes.isEmpty, !cachedAllFilesAreExcluded else { return cachedAllFiles }
                let compiled = excludes.map(GlobPattern.init)
                return cachedAllFiles.filter { path in
                    let indexed = IndexedPath(path)
                    return !compiled.contains { $0.matches(indexed) }
                }
            }
            return try collectAllFiles(under: base, fileManager: fileManager, excludes: excludes)
        }
        return try expand(patterns: patterns) { pattern in
            let compiled = GlobPattern(pattern)
            return try lazyAllFiles.value().filter { compiled.matches($0) }
        }
    }

    /// Expands `patterns` using matches that were computed up front for the whole rule set.
    ///
    /// `table` must have been built from (at least) every glob in `patterns`; see
    /// ``globPatterns(in:)``. Behaviour is otherwise identical to the file-list based overload.
    package static func expand(patterns: [String], table: GlobMatchTable) throws -> [String] {
        try expand(patterns: patterns) { table.matches(for: $0) ?? [] }
    }

    /// The entries of `patterns` that contain wildcards (literal paths are returned as-is by `expand`).
    package static func globPatterns(in patterns: [String]) -> [String] {
        patterns.filter(isGlob)
    }

    /// Enumerates every file (not directory) under `base`. Exposed for callers that want to
    /// reuse the result across multiple ``expand(patterns:relativeTo:fileManager:cachedAllFiles:)`` calls.
    package static func collectAllFiles(
        under base: URL,
        fileManager: some FileManagerProtocol,
    ) throws -> [String] {
        try collectAllFiles(under: base, fileManager: fileManager, excludes: [])
    }

    /// Enumerates every file under `base` while skipping `excludes`-matched directories
    /// without descending into them.
    ///
    /// Uses a URL-based enumerator that prefetches the entry type, so classifying an entry never
    /// touches xattrs the way `attributesOfItem(atPath:)` does. Excluded subtrees (e.g. `.build`,
    /// `node_modules`) are pruned via ``FileManager/DirectoryEnumerator/skipDescendants()`` instead of
    /// being enumerated and filtered out afterwards.
    package static func collectAllFiles(
        under base: URL,
        fileManager: some FileManagerProtocol,
        excludes: [String],
    ) throws -> [String] {
        FileCollector(base: base, fileManager: fileManager, excludes: excludes).collectAll()
    }

    /// Same result (and order) as ``collectAllFiles(under:fileManager:excludes:)``, but the directory tree
    /// is walked by several tasks at once, bounded by the number of active processors.
    package static func collectAllFilesConcurrently(
        under base: URL,
        fileManager: some FileManagerProtocol,
        excludes: [String],
    ) async -> [String] {
        await FileCollector(base: base, fileManager: fileManager, excludes: excludes).collectAllConcurrently()
    }

    /// Returns true if `path` matches the glob `pattern`.
    ///
    /// `**` matches zero or more path components; `*` matches within a single component; `?` matches one character.
    package static func matchesGlob(pattern: String, path: String) -> Bool {
        GlobPattern(pattern).matches(path)
    }

    private static func expand(
        patterns: [String],
        matches: (String) throws -> [String],
    ) throws -> [String] {
        let expanded = try patterns.flatMap { pattern -> [String] in
            guard isGlob(pattern) else { return [pattern] }
            let matched = try matches(pattern)
            guard !matched.isEmpty else { throw ChecksumError.noGlobMatches(pattern) }
            return matched
        }
        return Array(Set(expanded)).sorted()
    }

    private static func isGlob(_ pattern: String) -> Bool {
        pattern.contains("*") || pattern.contains("?")
    }
}
