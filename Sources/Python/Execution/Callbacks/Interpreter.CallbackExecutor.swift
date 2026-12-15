//
//  Created by Anton Spivak
//

internal import NIOCore
import Synchronization

// MARK: - Interpreter.CallbackExecutor

extension Interpreter {
    // Nested exports need a free worker while the caller waits synchronously for Python.
    final class CallbackExecutor: TaskExecutor {
        private let workers: Workers

        init() throws {
            workers = try Workers()
        }

        deinit { workers.stop() }

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            workers.submit {
                unsafe job.runSynchronously(on: self.asUnownedTaskExecutor())
            }
        }
    }
}

// MARK: - Interpreter.CallbackExecutor.Workers

private extension Interpreter.CallbackExecutor {
    final class Workers: Sendable {
        typealias Work = @Sendable () -> Void

        private struct State {
            var jobs: CircularBuffer<Work> = .init()

            var count = 0
            var busy = 0

            var needsWorker: Bool {
                jobs.count > count - busy
            }
        }

        // Two callbacks can make progress independently even on a single-core host.
        private let limit = max(2, System.coreCount)
        private let state: Mutex = .init(State())
        private let ready: WorkerThread.Event

        init() throws {
            ready = try WorkerThread.Event()
            try state.withLock { try startWorker(in: &$0) }
        }

        func submit(_ work: @escaping Work) {
            state.withLock { state in
                state.jobs.append(work)
                if state.needsWorker, state.count < limit {
                    // Existing workers drain the queue if another thread cannot be started.
                    try? startWorker(in: &state)
                }

                // The event coalesces signals. Wake the first worker for a new batch.
                if state.jobs.count == 1 {
                    ready.signal()
                }
            }
        }

        func stop() {
            ready.signal()
        }

        private func startWorker(in state: inout State) throws {
            unsafe try WorkerThread.start(retaining: self) { pointer in
                unsafe Workers.runThread(pointer)
                return nil
            }
            state.count += 1
        }

        private static func runThread(_ pointer: UnsafeMutableRawPointer?) {
            guard let pointer = unsafe pointer else {
                return
            }
            let workers = unsafe Unmanaged<Workers>.fromOpaque(pointer).takeRetainedValue()
            workers.run()
        }

        private func run() {
            while let work = nextJob() {
                work()
                state.withLock { $0.busy -= 1 }
            }
        }

        private func nextJob() -> Work? {
            ready.wait()

            return state.withLock { state in
                guard let work = state.jobs.popFirst() else {
                    // stop() wakes one worker. Pass the signal on so the others can exit.
                    ready.signal()
                    return nil
                }

                if !state.jobs.isEmpty {
                    ready.signal()
                }
                state.busy += 1
                return work
            }
        }
    }
}
