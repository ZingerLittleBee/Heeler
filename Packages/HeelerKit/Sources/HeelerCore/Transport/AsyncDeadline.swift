import Foundation

package enum AsyncDeadlineError: Error, Equatable {
    case timedOut
}

/// Runs one asynchronous operation against a deadline, on the wall clock unless
/// `sleep` says otherwise.
package struct ErasedSendable: Sendable {
    package let value: any Sendable

    package init(_ value: any Sendable) {
        self.value = value
    }

    package func unwrap<Value: Sendable>(as _: Value.Type = Value.self) throws -> Value {
        guard let typed = value as? Value else {
            throw ErasedSendableError.unexpectedResultType
        }
        return typed
    }
}

private enum ErasedSendableError: Error {
    case unexpectedResultType
}

package enum AsyncDeadline {
    package static func run<Value: Sendable>(
        for timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onTimeout: @escaping @Sendable () async -> Void = {},
        onCancel: @escaping @Sendable () async -> Void = {},
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let erased = try await runErased(
            for: timeout,
            sleep: sleep,
            onTimeout: onTimeout,
            onCancel: onCancel,
            operation: { ErasedSendable(try await operation()) })
        return try erased.unwrap(as: Value.self)
    }

    @inline(never)
    package static func runErased(
        for timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onTimeout: @escaping @Sendable () async -> Void = {},
        onCancel: @escaping @Sendable () async -> Void = {},
        operation: @escaping @Sendable () async throws -> ErasedSendable
    ) async throws -> ErasedSendable {
        let resolution = AsyncDeadlineResolution()
        let operationTask = Task {
            let result: Result<ErasedSendable, any Error>
            do {
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }
            await resolution.resolve(with: result)
        }
        let timeoutTask = Task {
            do {
                try await sleep(timeout)
            } catch {
                return
            }
            if await resolution.resolve(with: .failure(AsyncDeadlineError.timedOut)) {
                operationTask.cancel()
                Task { await onTimeout() }
            }
        }

        defer {
            operationTask.cancel()
            timeoutTask.cancel()
        }
        return try await withTaskCancellationHandler {
            let value = try await resolution.value()
            try Task.checkCancellation()
            return value
        } onCancel: {
            operationTask.cancel()
            timeoutTask.cancel()
            Task {
                await resolution.resolve(with: .failure(CancellationError()))
                await onCancel()
            }
        }
    }
}

private actor AsyncDeadlineResolution {
    private var result: Result<ErasedSendable, any Error>?
    private var waiter: CheckedContinuation<ErasedSendable, any Error>?

    func value() async throws -> ErasedSendable {
        if let result {
            return try result.get()
        }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    @discardableResult
    func resolve(with result: Result<ErasedSendable, any Error>) -> Bool {
        guard self.result == nil else { return false }
        self.result = result
        if let waiter {
            self.waiter = nil
            waiter.resume(with: result)
        }
        return true
    }
}
