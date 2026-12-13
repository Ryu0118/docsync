// swiftformat:disable redundantSwiftTestingSuite
@testable import DocSyncKit
import Foundation
import Testing

@Suite
struct EnumeratedPathTests {
    struct Case: CustomTestStringConvertible {
        let path: String
        let isDirectory: Bool
        let level: Int
        let expected: String
        var testDescription: String {
            "\(path) level \(level)"
        }
    }

    @Test(arguments: [
        Case(path: "/root/a.swift", isDirectory: false, level: 1, expected: "a.swift"),
        Case(path: "/root/Sources/a.swift", isDirectory: false, level: 2, expected: "Sources/a.swift"),
        // Directory URLs carry a trailing slash that must not count as a component.
        Case(path: "/root/Sources", isDirectory: true, level: 1, expected: "Sources"),
        Case(path: "/root/Sources/Sub", isDirectory: true, level: 2, expected: "Sources/Sub"),
        // A base with a trailing slash yields a doubled slash in front of the first component.
        Case(path: "/root//Sources/a.swift", isDirectory: false, level: 2, expected: "Sources/a.swift"),
        Case(path: "/root/日本語/ファイル 1.md", isDirectory: false, level: 2, expected: "日本語/ファイル 1.md"),
    ])
    func relativePathTakesTheLastLevelComponents(_ testCase: Case) {
        let url = URL(filePath: testCase.path, directoryHint: testCase.isDirectory ? .isDirectory : .notDirectory)
        #expect(EnumeratedPath.relativePath(of: url, level: testCase.level) == testCase.expected)
    }
}
