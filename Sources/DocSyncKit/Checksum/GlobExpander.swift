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
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let enumerator = fileManager.enumerator(
            at: base,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: nil,
        ) else {
            return []
        }
        let compiledExcludes = excludes.map(GlobPattern.init)
        var result: [String] = []
        while let url = enumerator.nextObject() as? URL {
            // The entry type comes from lstat-equivalent resource values: symlinks report
            // `isSymbolicLink` and are never followed. If the values are unavailable we skip the
            // entry entirely, as the `fileExists`-based code before the enumerator did.
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let path = EnumeratedPath.relativePath(of: url, level: enumerator.level)
            if values.isSymbolicLink == true {
                // Match the previous behaviour: resolve the symlink and keep it only if it
                // points at an existing non-directory. Without this, a `dir → linked-dir`
                // symlink would land in the result list and later trip ChecksumCalculator
                // when `contents(atPath:)` returns nil for a directory.
                if isFile(path: path, base: base, fileManager: fileManager),
                   !shouldExcludeFile(path: path, excludes: compiledExcludes)
                {
                    result.append(path)
                }
            } else if values.isDirectory == true {
                if shouldSkipDirectory(path: path, excludes: compiledExcludes) {
                    enumerator.skipDescendants()
                }
            } else if !shouldExcludeFile(path: path, excludes: compiledExcludes) {
                result.append(path)
            }
        }
        return result
    }

    /// True if `path` (a directory enumerated under `base`) is covered by any exclude pattern,
    /// in which case the enumerator can safely skip descending into it.
    ///
    /// A pattern ending in `/**` (or just `**`) covers the directory itself and everything
    /// under it. We probe matching with a sentinel suffix so a pattern like `.build/**`
    /// matches the directory `.build`.
    private static func shouldSkipDirectory(path: String, excludes: [GlobPattern]) -> Bool {
        guard !excludes.isEmpty else { return false }
        let probe = IndexedPath(path + "/" + directorySkipSentinel)
        return excludes.contains { $0.matches(probe) }
    }

    private static func shouldExcludeFile(path: String, excludes: [GlobPattern]) -> Bool {
        guard !excludes.isEmpty else { return false }
        let indexed = IndexedPath(path)
        return excludes.contains { $0.matches(indexed) }
    }

    /// Synthetic filename appended to a directory path when probing whether an exclude
    /// pattern would cover everything under it. Picked to be extremely unlikely to collide
    /// with real source file names.
    private static let directorySkipSentinel = "__docsync_skip_probe__"

    /// Returns true if `path` matches the glob `pattern`.
    ///
    /// `**` matches zero or more path components; `*` matches within a single component; `?` matches one character.
    package static func matchesGlob(pattern: String, path: String) -> Bool {
        GlobPattern(pattern).matches(path)
    }

    private static func isGlob(_ pattern: String) -> Bool {
        pattern.contains("*") || pattern.contains("?")
    }

    private static func isFile(path: String, base: URL, fileManager: some FileManagerProtocol) -> Bool {
        var isDir: ObjCBool = false
        let full = base.appending(path: path).path(percentEncoded: false)
        _ = fileManager.fileExists(atPath: full, isDirectory: &isDir)
        return !isDir.boolValue
    }
}
