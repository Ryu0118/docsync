// swiftformat:disable redundantSwiftTestingSuite
@testable import DocSyncKit
import Foundation
import Testing

/// The concurrent code paths must produce exactly what the sequential ones produce, in the same order.
@Suite
struct ConcurrencyDeterminismTests {
    private let fm = FileManager.default

    private func makeTempDir() throws -> URL {
        let dir = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ content: String, at relativePath: String, in dir: URL) throws {
        let url = dir.appending(path: relativePath)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    /// A tree deeper than `FileCollector.splitDepth` with excluded and non-ASCII directories.
    private func makeTree(in dir: URL) throws {
        for top in 0 ..< 6 {
            for mid in 0 ..< 5 {
                for leaf in 0 ..< 4 {
                    try write("\(top)\(mid)\(leaf)", at: "pkg\(top)/mod\(mid)/deep/sub\(leaf)/f.swift", in: dir)
                }
                try write("m", at: "pkg\(top)/mod\(mid)/top.swift", in: dir)
                try write("x", at: "pkg\(top)/mod\(mid)/.build/cache.o", in: dir)
            }
            try write("t", at: "pkg\(top)/Package.swift", in: dir)
        }
        try write("x", at: "node_modules/lib/index.js", in: dir)
        try write("日本語", at: "日本語/深い/ファイル.md", in: dir)
        try write("r", at: "README.md", in: dir)
        try fm.createSymbolicLink(
            at: dir.appending(path: "link_file"),
            withDestinationURL: dir.appending(path: "README.md"),
        )
        try fm.createSymbolicLink(
            at: dir.appending(path: "link_dir"),
            withDestinationURL: dir.appending(path: "pkg0"),
        )
    }

    @Test(arguments: [[String](), ["**/.build/**", "node_modules/**"], ["pkg1/**", "**/deep/**"]])
    func concurrentCollectionEqualsSequentialCollectionInOrder(_ excludes: [String]) async throws {
        let dir = try makeTempDir()
        defer { try? fm.removeItem(at: dir) }
        try makeTree(in: dir)

        let sequential = try GlobExpander.collectAllFiles(under: dir, fileManager: fm, excludes: excludes)
        let concurrent = await GlobExpander.collectAllFilesConcurrently(under: dir, fileManager: fm, excludes: excludes)
        #expect(concurrent == sequential)
        #expect(!sequential.isEmpty)
        #expect(Set(concurrent).count == concurrent.count)
    }

    @Test
    func calculateAllEqualsPerRuleCalculateInInputOrder() async throws {
        let dir = try makeTempDir()
        defer { try? fm.removeItem(at: dir) }
        try makeTree(in: dir)
        let excludes = ["**/.build/**", "node_modules/**"]
        let allFiles = try GlobExpander.collectAllFiles(under: dir, fileManager: fm, excludes: excludes)

        var sourceLists: [[String]?] = (0 ..< 6).map { ["pkg\($0)/**/*.swift", "README.md"] }
        sourceLists.insert(nil, at: 2)
        sourceLists.append(["日本語/**", "pkg3/mod1/top.swift"])
        sourceLists.append(["**/*.swift"])

        let all = try await ChecksumCalculator.calculateAll(
            sources: sourceLists,
            relativeTo: dir,
            fileManager: fm,
            allFiles: allFiles,
        )
        let expected = try sourceLists.map { sources in
            try sources.map {
                try ChecksumCalculator.calculate(
                    sources: $0,
                    excludes: excludes,
                    relativeTo: dir,
                    fileManager: fm,
                    cachedAllFiles: nil,
                )
            }
        }
        #expect(all == expected)
        #expect(all[2] == nil)
    }

    @Test
    func rulesWithManyFilesReadConcurrentlyButHashLikeTheSequentialPath() async throws {
        let dir = try makeTempDir()
        defer { try? fm.removeItem(at: dir) }
        for index in 0 ..< 700 {
            try write(String(repeating: "line \(index)\n", count: index % 17 + 1), at: "gen/d\(index % 9)/f\(index).txt", in: dir)
        }
        let allFiles = try GlobExpander.collectAllFiles(under: dir, fileManager: fm)

        let all = try await ChecksumCalculator.calculateAll(
            sources: [["gen/**"], ["gen/d3/*.txt"]],
            relativeTo: dir,
            fileManager: fm,
            allFiles: allFiles,
        )
        let sequential = try ChecksumCalculator.calculate(sources: ["gen/**"], relativeTo: dir, fileManager: fm)
        #expect(all[0] == sequential)
        let sequentialSubset = try ChecksumCalculator.calculate(
            sources: ["gen/d3/*.txt"],
            relativeTo: dir,
            fileManager: fm,
        )
        #expect(all[1] == sequentialSubset)
    }

    @Test
    func missingFileInALargeRuleReportsTheFirstMissingPathInSortedOrder() async throws {
        let dir = try makeTempDir()
        defer { try? fm.removeItem(at: dir) }
        for index in 0 ..< 300 {
            try write("x", at: "f\(String(format: "%04d", index)).txt", in: dir)
        }
        let sources = ["f0001.txt", "f0042.txt", "f0007.txt"] + (100 ..< 200).map { "f\(String(format: "%04d", $0)).txt" }
        try fm.removeItem(at: dir.appending(path: "f0042.txt"))
        try fm.removeItem(at: dir.appending(path: "f0150.txt"))

        let expectedMissing = dir.appending(path: "f0042.txt").path(percentEncoded: false)
        await #expect(throws: ChecksumError.sourceFileNotFound(expectedMissing)) {
            try await ChecksumCalculator.calculateAll(
                sources: [sources + (200 ..< 260).map { "f\(String(format: "%04d", $0)).txt" }],
                relativeTo: dir,
                fileManager: fm,
                allFiles: [],
            )
        }
    }

    @Test
    func theFirstFailingRuleInInputOrderWinsRegardlessOfScheduling() async throws {
        let dir = try makeTempDir()
        defer { try? fm.removeItem(at: dir) }
        try write("x", at: "ok.txt", in: dir)
        let lists: [[String]?] = [["ok.txt"], ["nope/*.txt"], ["ok.txt"], ["missing.txt"], ["also-nope/**"]]
        for _ in 0 ..< 20 {
            await #expect(throws: ChecksumError.noGlobMatches("nope/*.txt")) {
                try await ChecksumCalculator.calculateAll(
                    sources: lists,
                    relativeTo: dir,
                    fileManager: fm,
                    allFiles: ["ok.txt"],
                )
            }
        }
    }

    @Test
    func checkRunnerKeepsRuleOrderAcrossManyRules() async throws {
        let dir = try makeTempDir()
        defer { try? fm.removeItem(at: dir) }
        var yaml = "rules:\n"
        var expected: [RuleStatus] = []
        for index in 0 ..< 60 {
            try write("content \(index)", at: "src/s\(index).txt", in: dir)
            let good = try ChecksumCalculator.calculate(sources: ["src/s\(index).txt"], relativeTo: dir, fileManager: fm)
            let checksum: String
            switch index % 3 {
            case 0:
                checksum = good
                expected.append(.inSync(ruleName: "rule\(index)"))
            case 1:
                checksum = "deadbeef"
                expected.append(.outOfSync(ruleName: "rule\(index)", doc: "d\(index).md", message: nil))
            default:
                checksum = ""
                expected.append(.missingChecksum(ruleName: "rule\(index)"))
            }
            yaml += "  - name: rule\(index)\n    sources:\n      - \"src/s\(index).tx?\"\n    doc: d\(index).md\n    checksum: \"\(checksum)\"\n"
        }
        let configURL = dir.appending(path: "docsync.yml")
        try yaml.write(to: configURL, atomically: true, encoding: .utf8)

        for _ in 0 ..< 5 {
            let result = try await CheckRunner(configURL: configURL).run()
            #expect(result.statuses == expected)
        }
    }

    @Test
    func updateRunnerWritesTheSameChecksumsAsSequentialCalculation() async throws {
        let dir = try makeTempDir()
        defer { try? fm.removeItem(at: dir) }
        try makeTree(in: dir)
        let excludes = ["**/.build/**"]
        var yaml = "excludes:\n  - \"**/.build/**\"\nrules:\n"
        for top in 0 ..< 6 {
            yaml += "  - name: pkg\(top)\n    sources:\n      - \"pkg\(top)/**/*.swift\"\n    doc: d.md\n"
        }
        let configURL = dir.appending(path: "docsync.yml")
        try yaml.write(to: configURL, atomically: true, encoding: .utf8)

        try await UpdateRunner(configURL: configURL).run()

        let config = try ConfigLoader(fileManager: fm).load(from: configURL)
        #expect(config.rules.map(\.name) == (0 ..< 6).map { "pkg\($0)" })
        for (top, rule) in config.rules.enumerated() {
            let expected = try ChecksumCalculator.calculate(
                sources: ["pkg\(top)/**/*.swift"],
                excludes: excludes,
                relativeTo: dir,
                fileManager: fm,
                cachedAllFiles: nil,
            )
            #expect(rule.checksum == expected)
        }
    }
}
