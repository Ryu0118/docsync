import Foundation

/// Bounded, order-preserving fan-out helpers built on structured concurrency.
enum Parallel {
    /// Upper bound for the number of tasks that run at the same time.
    static var width: Int {
        max(1, ProcessInfo.processInfo.activeProcessorCount)
    }

    /// Runs `body` for every element of `inputs` with at most ``width`` tasks in flight.
    ///
    /// The returned array has the same order as `inputs` regardless of completion order, so callers
    /// that report results (or the first error) in input order stay deterministic.
    static func map<Input: Sendable, Output: Sendable>(
        _ inputs: [Input],
        width limit: Int = Parallel.width,
        _ body: @escaping @Sendable (Input) async throws -> Output,
    ) async -> [Result<Output, any Error>] {
        guard inputs.count > 1, limit > 1 else {
            var results: [Result<Output, any Error>] = []
            results.reserveCapacity(inputs.count)
            for input in inputs {
                await results.append(Result { try await body(input) })
            }
            return results
        }
        return await withTaskGroup(of: (Int, Result<Output, any Error>).self) { group in
            var results = [Result<Output, any Error>?](repeating: nil, count: inputs.count)
            var next = 0
            func enqueue() {
                guard next < inputs.count else { return }
                let index = next
                let input = inputs[index]
                next += 1
                group.addTask { await (index, Result { try await body(input) }) }
            }
            for _ in 0 ..< min(limit, inputs.count) {
                enqueue()
            }
            while let (index, result) = await group.next() {
                results[index] = result
                enqueue()
            }
            return results.compactMap(\.self)
        }
    }

    /// Splits `0 ..< count` into at most `parts` contiguous ranges of at least `minimumSize` elements.
    static func ranges(count: Int, parts: Int = Parallel.width, minimumSize: Int = 1) -> [Range<Int>] {
        guard count > 0 else { return [] }
        let size = max(minimumSize, (count + parts - 1) / max(1, parts))
        return stride(from: 0, to: count, by: size).map { $0 ..< min($0 + size, count) }
    }
}

extension Result where Failure == any Error {
    /// Async counterpart of `Result(catching:)`.
    init(_ body: () async throws -> Success) async {
        do {
            self = try await .success(body())
        } catch {
            self = .failure(error)
        }
    }
}
