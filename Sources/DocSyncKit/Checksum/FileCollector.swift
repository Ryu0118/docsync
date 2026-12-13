import FileManagerProtocol
import Foundation

/// Enumerates the files under a base directory, pruning `excludes`-matched directories.
///
/// ``collectAll()`` walks the tree with a single enumerator. ``collectAllConcurrently()`` lists the
/// first ``splitDepth`` directory levels one level at a time and walks each deeper subtree with its
/// own enumerator in a separate task. Both return the files in the same order, because subtree
/// results are stitched back in directory-listing order.
struct FileCollector: Sendable {
    /// Number of directory levels that are listed shallowly before subtrees are walked in parallel.
    static let splitDepth = 2

    /// Synthetic filename appended to a directory path when probing whether an exclude
    /// pattern would cover everything under it. Picked to be extremely unlikely to collide
    /// with real source file names.
    private static let directorySkipSentinel = "__docsync_skip_probe__"

    private static let resourceKeys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]

    private enum Piece {
        case file(String)
        case directory(String)
    }

    private let base: URL
    private let fileManager: any FileManagerProtocol
    private let excludes: [GlobPattern]

    init(base: URL, fileManager: some FileManagerProtocol, excludes: [String]) {
        self.base = base
        self.fileManager = fileManager
        self.excludes = excludes.map(GlobPattern.init)
    }

    /// Walks the whole tree on the calling thread.
    func collectAll() -> [String] {
        var result: [String] = []
        walk(directory: base, prefix: "", skipsSubdirectories: false) { piece in
            if case let .file(path) = piece {
                result.append(path)
            }
        }
        return result
    }

    /// Walks the tree, fanning subtrees out over a bounded number of tasks.
    func collectAllConcurrently() async -> [String] {
        await collect(directory: base, prefix: "", depth: 0)
    }

    private func collect(directory: URL, prefix: String, depth: Int) async -> [String] {
        guard depth < Self.splitDepth else {
            var result: [String] = []
            walk(directory: directory, prefix: prefix, skipsSubdirectories: false) { piece in
                if case let .file(path) = piece {
                    result.append(path)
                }
            }
            return result
        }
        var pieces: [Piece] = []
        walk(directory: directory, prefix: prefix, skipsSubdirectories: true) { pieces.append($0) }
        let subdirectories = pieces.compactMap { piece -> String? in
            if case let .directory(path) = piece {
                path
            } else {
                nil
            }
        }
        let subtrees = await Parallel.map(subdirectories) { path in
            await collect(
                directory: base.appending(path: path, directoryHint: .isDirectory),
                prefix: path + "/",
                depth: depth + 1,
            )
        }
        var subtreeResults = subtrees.makeIterator()
        var result: [String] = []
        for piece in pieces {
            switch piece {
            case let .file(path):
                result.append(path)
            case .directory:
                if case let .success(files)? = subtreeResults.next() {
                    result.append(contentsOf: files)
                }
            }
        }
        return result
    }

    /// Enumerates `directory`, reporting files (and, when `skipsSubdirectories`, directories that are
    /// not excluded) with paths relative to `base`.
    private func walk(
        directory: URL,
        prefix: String,
        skipsSubdirectories: Bool,
        emit: (Piece) -> Void,
    ) {
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: Self.resourceKeys,
            options: skipsSubdirectories ? [.skipsSubdirectoryDescendants] : [],
            errorHandler: nil,
        ) else {
            return
        }
        while let url = enumerator.nextObject() as? URL {
            // The entry type comes from lstat-equivalent resource values: symlinks report
            // `isSymbolicLink` and are never followed. If the values are unavailable we skip the
            // entry entirely, as the `fileExists`-based code before the enumerator did.
            guard let values = try? url.resourceValues(forKeys: Set(Self.resourceKeys)) else { continue }
            let path = prefix + EnumeratedPath.relativePath(of: url, level: enumerator.level)
            switch piece(for: path, values: values, listsDirectories: skipsSubdirectories) {
            case .some(.pruned):
                enumerator.skipDescendants()
            case let .some(.report(piece)):
                emit(piece)
            case .none:
                break
            }
        }
    }

    private enum Verdict {
        case pruned
        case report(Piece)
    }

    /// Decides what to do with one enumerated entry. `nil` means the entry is ignored.
    private func piece(for path: String, values: URLResourceValues, listsDirectories: Bool) -> Verdict? {
        if values.isSymbolicLink == true {
            // Match the previous behaviour: resolve the symlink and keep it only if it
            // points at an existing non-directory. Without this, a `dir → linked-dir`
            // symlink would land in the result list and later trip ChecksumCalculator
            // when `contents(atPath:)` returns nil for a directory.
            return isFile(path: path) && !shouldExcludeFile(path: path) ? .report(.file(path)) : nil
        }
        if values.isDirectory == true {
            if shouldSkipDirectory(path: path) {
                return .pruned
            }
            return listsDirectories ? .report(.directory(path)) : nil
        }
        return shouldExcludeFile(path: path) ? nil : .report(.file(path))
    }

    /// True if `path` (a directory enumerated under `base`) is covered by any exclude pattern,
    /// in which case the enumerator can safely skip descending into it.
    ///
    /// A pattern ending in `/**` (or just `**`) covers the directory itself and everything
    /// under it. We probe matching with a sentinel suffix so a pattern like `.build/**`
    /// matches the directory `.build`.
    private func shouldSkipDirectory(path: String) -> Bool {
        guard !excludes.isEmpty else { return false }
        let probe = IndexedPath(path + "/" + Self.directorySkipSentinel)
        return excludes.contains { $0.matches(probe) }
    }

    private func shouldExcludeFile(path: String) -> Bool {
        guard !excludes.isEmpty else { return false }
        let indexed = IndexedPath(path)
        return excludes.contains { $0.matches(indexed) }
    }

    private func isFile(path: String) -> Bool {
        var isDir: ObjCBool = false
        let full = base.appending(path: path).path(percentEncoded: false)
        _ = fileManager.fileExists(atPath: full, isDirectory: &isDir)
        return !isDir.boolValue
    }
}
