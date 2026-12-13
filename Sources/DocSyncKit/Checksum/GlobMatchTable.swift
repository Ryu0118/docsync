import Foundation

/// The result of matching a set of glob patterns against a file list in a single pass.
///
/// Every file is converted once and tested against all patterns, instead of re-scanning the whole
/// file list for each rule's patterns. The work is split over contiguous chunks of files that run
/// concurrently; per-pattern results are concatenated in chunk order so they keep the file list's order.
package struct GlobMatchTable: Sendable {
    private let matchesByPattern: [String: [String]]

    /// Matches every distinct glob in `patterns` against `files`.
    package init(patterns: [String], files: [String]) async {
        let unique = Array(Set(patterns)).sorted()
        guard !unique.isEmpty, !files.isEmpty else {
            matchesByPattern = Dictionary(uniqueKeysWithValues: unique.map { ($0, []) })
            return
        }
        let compiled = unique.map(GlobPattern.init)
        let chunks = Parallel.ranges(count: files.count, minimumSize: 256)
        let results = await Parallel.map(chunks) { range in
            Self.match(compiled, files: files[range])
        }
        var merged = [[String]](repeating: [], count: unique.count)
        for case let .success(perPattern) in results {
            for (index, matched) in perPattern.enumerated() {
                merged[index].append(contentsOf: matched)
            }
        }
        matchesByPattern = Dictionary(uniqueKeysWithValues: zip(unique, merged).map { ($0, $1) })
    }

    /// Files (in the original file-list order) that matched `pattern`, or nil if it was not part of the table.
    package func matches(for pattern: String) -> [String]? {
        matchesByPattern[pattern]
    }

    private static func match(_ patterns: [GlobPattern], files: ArraySlice<String>) -> [[String]] {
        var perPattern = [[String]](repeating: [], count: patterns.count)
        for file in files {
            let path = IndexedPath(file)
            for (index, pattern) in patterns.enumerated() where pattern.matches(path) {
                perPattern[index].append(file)
            }
        }
        return perPattern
    }
}
