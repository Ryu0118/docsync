import FileManagerProtocol
import Foundation

/// Evaluates all rules in a docsync config and reports which are in sync.
package struct CheckRunner {
    private let mode: CheckRunnerMode
    private let configURL: URL
    private let fileManager: any FileManagerProtocol
    private let configLoader: ConfigLoader

    /// Creates a runner for the given config file.
    package init(
        configURL: URL,
        mode: CheckRunnerMode = .evaluateOnly,
        fileManager: some FileManagerProtocol = FileManager.default,
    ) {
        self.mode = mode
        self.configURL = configURL
        self.fileManager = fileManager
        configLoader = ConfigLoader(fileManager: fileManager)
    }

    /// Runs the check and returns the result.
    package func run() async throws -> CheckResult {
        switch mode {
        case .claudeHook:
            await runHook(output: \.claudeHookOutput)
        case .codexHook:
            await runHook(output: \.codexHookOutput)
        case .evaluateOnly:
            try await evaluateConfig()
        case .commandLine:
            try await runCommandLine()
        }
    }

    private func runCommandLine() async throws -> CheckResult {
        let result = try await evaluateConfig()
        log(result)
        if !result.allInSync {
            throw CheckRunnerError.outOfSync
        }
        return result
    }

    private func runHook(output keyPath: KeyPath<CheckResult, ClaudeHookOutput?>) async -> CheckResult {
        do {
            let result = try await evaluateConfig()
            if let output = result[keyPath: keyPath] {
                logger.notice("\(output.jsonString)", metadata: .stdoutOutput)
            }
            return result
        } catch {
            return CheckResult(statuses: [])
        }
    }

    private func evaluateConfig() async throws -> CheckResult {
        let config = try configLoader.load(from: configURL)
        let base = configURL.deletingLastPathComponent()
        let allFiles = await GlobExpander.collectAllFilesConcurrently(
            under: base,
            fileManager: fileManager,
            excludes: config.excludes,
        )
        // Rules without a stored checksum are never expanded, so their globs must not be matched
        // (or fail) either.
        let computed = try await ChecksumCalculator.calculateAll(
            sources: config.rules.map { hasStoredChecksum($0) ? $0.sources : nil },
            relativeTo: base,
            fileManager: fileManager,
            allFiles: allFiles,
        )
        let statuses = zip(config.rules, computed).map { rule, checksum in
            status(of: rule, computed: checksum)
        }
        return CheckResult(statuses: statuses)
    }

    private func log(_ result: CheckResult) {
        for status in result.statuses {
            log(status)
        }

        if result.statuses.isEmpty || result.allInSync {
            logger.info("[docsync] ✅ all docs are in sync", metadata: .plainOutput)
        }
    }

    private func log(_ status: RuleStatus) {
        switch status {
        case let .inSync(name):
            logger.info("[docsync] ✅ in sync: \(name)", metadata: .plainOutput)
        case let .outOfSync(name, doc, message):
            let body = message ?? "sources changed since last checksum: \(doc)"
            logger.error(
                "[docsync] ❌ out of sync: \(name)\n  - \(body)\n  Update the doc if needed, then run `docsync update-checksum` to resync the checksum.",
                metadata: .plainOutput,
            )
        case let .missingChecksum(name):
            logger.warning(
                "[docsync] ⚠️  no checksum stored: \(name) (run `docsync update-checksum` first)",
                metadata: .plainOutput,
            )
        }
    }

    private func hasStoredChecksum(_ rule: DocSyncConfig.Rule) -> Bool {
        !(rule.checksum ?? "").isEmpty
    }

    private func status(of rule: DocSyncConfig.Rule, computed: String?) -> RuleStatus {
        guard let computed else { return .missingChecksum(ruleName: rule.name) }
        return computed == rule.checksum
            ? .inSync(ruleName: rule.name)
            : .outOfSync(ruleName: rule.name, doc: rule.doc, message: rule.message)
    }
}

/// Execution mode for ``CheckRunner``.
package enum CheckRunnerMode: Equatable {
    case evaluateOnly
    case commandLine
    case claudeHook
    case codexHook
}

/// Errors thrown by ``CheckRunner``.
package enum CheckRunnerError: Error, Equatable {
    case outOfSync
}
