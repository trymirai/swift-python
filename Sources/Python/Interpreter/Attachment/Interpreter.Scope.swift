//
//  Created by Anton Spivak
//

internal import libcpython

extension Interpreter {
    // Installed only for a synchronous attachment. Python's GIL protects storage.
    @safe
    final class Scope {
        let storage: Interpreter.Storage
        let execution: Session.Operation?

        @unsafe
        private let task: UnsafeCurrentTask?

        var invocation: Context.Invocation?
        private var callbackExecutor: Interpreter.CallbackExecutor?

        var streams: Session.Stream.Descriptors?
        private var constructedWrappers: [Reference] = []

        // A nested Swift callback releases only the wrappers it constructed.
        func withConstructionScope<Result: ~Copyable>(_ body: () throws -> Result) rethrows
            -> Result
        {
            let boundary = constructedWrappers.count
            defer {
                constructedWrappers.removeSubrange(boundary...)
                storage.releasePendingReferences()
            }
            return try body()
        }

        func retainConstructedWrapper(_ wrapper: borrowing Object) throws {
            let reference = unsafe try storage.references.retain(wrapper.pointer)
            constructedWrappers.append(reference)
        }

        @unsafe
        private init(
            storage: Interpreter.Storage,
            execution: Session.Operation?,
            streams: Session.Stream.Descriptors?,
            task: UnsafeCurrentTask?,
        ) {
            self.storage = storage
            self.execution = execution
            unsafe self.task = task

            self.streams = streams
        }

        static var current: Scope? {
            guard let pointer = unsafe CPython_CurrentScope() else {
                return nil
            }
            return unsafe Unmanaged<Scope>.fromOpaque(pointer).takeUnretainedValue()
        }

        var matchesTask: Bool {
            unsafe withUnsafeCurrentTask { unsafe $0 == task }
        }

        // A synchronous call back into Python gets its own attachment. Swift callbacks
        // started there can run while the outer attachment's workers wait for them.
        func executorForCallbacks() throws -> Interpreter.CallbackExecutor {
            if let callbackExecutor {
                return callbackExecutor
            }

            let executor = try Interpreter.CallbackExecutor()
            callbackExecutor = executor
            return executor
        }

        // The GIL keeps the registered thread state alive for the duration of the evaluation.
        func withEvaluation<Result: ~Copyable>(
            inheritingOperation: Bool = false,
            _ body: () throws -> Result,
        ) throws -> Result {
            guard let execution else {
                return try body()
            }

            return try execution.interruption.withEvaluation(in: storage.key) {
                try storage.operationContext.withValue(
                    execution,
                    forCallback: inheritingOperation,
                    body,
                )
            }
        }

        static func run<Result: ~Copyable>(
            storage: Interpreter.Storage,
            execution: Session.Operation?,
            streams: Session.Stream.Descriptors? = nil,
            _ body: (Scope) throws -> Result,
        ) rethrows -> Result {
            // withUnsafeCurrentTask requires a copyable return value.
            var result: Result?
            unsafe try withUnsafeCurrentTask { task in
                let scope = unsafe Scope(
                    storage: storage,
                    execution: execution,
                    streams: streams,
                    task: task,
                )
                result = try scope.withInstalledScope(body)
            }
            return result!
        }

        private func withInstalledScope<Result: ~Copyable>(
            _ body: (Scope) throws -> Result,
        ) rethrows -> Result {
            let current = unsafe CPython_Scope(
                context: Unmanaged.passUnretained(self).toOpaque(),
                subprocesses: execution?.subprocesses.handle,
            )
            let previous = unsafe CPython_SetScope(current)
            defer {
                _ = unsafe CPython_SetScope(previous)
                withExtendedLifetime(self) {}
            }

            return try body(self)
        }
    }
}
