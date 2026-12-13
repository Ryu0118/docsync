import Crypto
import FileManagerProtocol
import Foundation

/// Computes a deterministic SHA-256 checksum over a set of source files.
package enum ChecksumCalculator {
    /// Returns a lowercase hex SHA-256 digest over the resolved sources.
    ///
    /// Sources are sorted alphabetically after glob expansion. Each file contributes
    /// its relative path (UTF-8, null-terminated) followed by its contents to the hash,
    /// so adding or renaming a file changes the checksum even if contents are identical.
    package static func calculate(
        sources: [String],
        relativeTo base: URL,
        fileManager: some FileManagerProtocol,
    ) throws -> String {
        try calculate(
            sources: sources,
            excludes: [],
            relativeTo: base,
            fileManager: fileManager,
            cachedAllFiles: nil,
        )
    }

    /// Accepts top-level `excludes` and an optional `cachedAllFiles` to amortise directory
    /// enumeration across rules. Literal entries in `sources` bypass `excludes`. Set
    /// `cachedAllFilesAreExcluded` when `cachedAllFiles` already had `excludes` applied.
    package static func calculate(
        sources: [String],
        excludes: [String],
        relativeTo base: URL,
        fileManager: some FileManagerProtocol,
        cachedAllFiles: [String]?,
        cachedAllFilesAreExcluded: Bool = false,
    ) throws -> String {
        let resolved = try GlobExpander.expand(
            patterns: sources,
            excludes: excludes,
            relativeTo: base,
            fileManager: fileManager,
            cachedAllFiles: cachedAllFiles,
            cachedAllFilesAreExcluded: cachedAllFilesAreExcluded,
        )
        return try digest(of: resolved, relativeTo: base, fileManager: fileManager)
    }

    /// Computes the checksum of every source list concurrently and returns them in input order.
    ///
    /// `allFiles` must already have the config's excludes applied (see
    /// ``GlobExpander/collectAllFilesConcurrently(under:fileManager:excludes:)``). A `nil` entry
    /// is skipped and yields `nil` (used for rules that have no stored checksum to compare with).
    /// All globs are matched against `allFiles` in a single pass, then rules are hashed with at most
    /// one task per active processor. If several rules fail, the error of the first one in input
    /// order is thrown, so the outcome does not depend on scheduling.
    package static func calculateAll(
        sources sourceLists: [[String]?],
        relativeTo base: URL,
        fileManager: some FileManagerProtocol,
        allFiles: [String],
    ) async throws -> [String?] {
        let table = await GlobMatchTable(
            patterns: sourceLists.flatMap { GlobExpander.globPatterns(in: $0 ?? []) },
            files: allFiles,
        )
        let results = await Parallel.map(sourceLists) { sources -> String? in
            guard let sources else { return nil }
            let resolved = try GlobExpander.expand(patterns: sources, table: table)
            return try await digestConcurrently(of: resolved, relativeTo: base, fileManager: fileManager)
        }
        return try results.map { try $0.get() }
    }

    /// Rules with at least this many files read their contents concurrently.
    private static let concurrentReadThreshold = 128
    private static let readChunkSize = 32

    private static func digest(
        of resolved: [String],
        relativeTo base: URL,
        fileManager: some FileManagerProtocol,
    ) throws -> String {
        var hasher = SHA256()
        for path in resolved {
            try update(&hasher, path: path, data: read(path, relativeTo: base, fileManager: fileManager))
        }
        return hex(hasher)
    }

    /// Hashes the same byte stream as ``digest(of:relativeTo:fileManager:)``, but reads file contents for a window of
    /// files at a time concurrently. The SHA-256 stream itself is fed strictly in path order, so the
    /// digest (and which missing file is reported first) is unchanged.
    private static func digestConcurrently(
        of resolved: [String],
        relativeTo base: URL,
        fileManager: some FileManagerProtocol,
    ) async throws -> String {
        guard resolved.count >= concurrentReadThreshold else {
            return try digest(of: resolved, relativeTo: base, fileManager: fileManager)
        }
        var hasher = SHA256()
        let window = Parallel.width * readChunkSize
        for windowStart in stride(from: 0, to: resolved.count, by: window) {
            let windowPaths = Array(resolved[windowStart ..< min(windowStart + window, resolved.count)])
            let chunks = Parallel.ranges(count: windowPaths.count, minimumSize: readChunkSize)
            let reads = await Parallel.map(chunks) { range in
                windowPaths[range].map { read($0, relativeTo: base, fileManager: fileManager) }
            }
            for (range, result) in zip(chunks, reads) {
                for (path, contents) in try zip(windowPaths[range], result.get()) {
                    try update(&hasher, path: path, data: contents)
                }
            }
        }
        return hex(hasher)
    }

    private static func read(
        _ path: String,
        relativeTo base: URL,
        fileManager: some FileManagerProtocol,
    ) -> FileContents {
        let full = base.appending(path: path).path(percentEncoded: false)
        return FileContents(fullPath: full, data: fileManager.contents(atPath: full))
    }

    private static func update(_ hasher: inout SHA256, path: String, data: FileContents) throws {
        guard let bytes = data.data else {
            throw ChecksumError.sourceFileNotFound(data.fullPath)
        }
        hasher.update(data: Data(path.utf8))
        hasher.update(data: Data([0x00]))
        hasher.update(data: bytes)
    }

    private static func hex(_ hasher: SHA256) -> String {
        hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private struct FileContents: Sendable {
        let fullPath: String
        let data: Data?
    }
}

/// Errors thrown by ``ChecksumCalculator`` and ``GlobExpander``.
package enum ChecksumError: LocalizedError, Equatable {
    case sourceFileNotFound(String)
    case noGlobMatches(String)

    /// Human-readable description of the error.
    package var errorDescription: String? {
        switch self {
        case let .sourceFileNotFound(path):
            "Source file not found: \(path)"
        case let .noGlobMatches(pattern):
            "Glob pattern matched no files: \(pattern)"
        }
    }
}
