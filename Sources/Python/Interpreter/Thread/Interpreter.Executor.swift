//
//  Created by Anton Spivak
//

import Synchronization

// MARK: - Interpreter.Executor

extension Interpreter {
    // Runs Swift actor jobs on the same OS thread for the lifetime of an interpreter.
    final class Executor: SerialExecutor {
        private struct Queue {
            var jobs: [UnownedJob] = []
            var isFinishing: Bool = false

            mutating func append(_ job: UnownedJob) -> Bool {
                precondition(!isFinishing)
                let needsWakeup = jobs.isEmpty
                jobs.append(job)
                return needsWakeup
            }
        }

        private let queue: Mutex<Queue> = .init(Queue())
        private let event: WorkerThread.Event

        init() throws {
            self.event = try WorkerThread.Event()

            unsafe try WorkerThread.start(retaining: self) { context in
                unsafe Interpreter.Executor.enter(context)
            }
        }

        func enqueue(_ job: consuming ExecutorJob) {
            let queued = UnownedJob(job)
            let needsWakeup = queue.withLock { $0.append(queued) }
            if needsWakeup {
                event.signal()
            }
        }

        func checkIsolated() {
            precondition(event.isCurrent)
        }

        func isIsolatingCurrentContext() -> Bool? {
            event.isCurrent
        }

        func finish() {
            queue.withLock { $0.isFinishing = true }
            event.signal()
        }

        private static func enter(_ context: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
            guard let context = unsafe context else {
                return nil
            }
            let executor = unsafe Unmanaged<Interpreter.Executor>.fromOpaque(context)
                .takeRetainedValue()
            executor.event.bind()
            executor.drain()
            return nil
        }

        private func drain() {
            let executor = unsafe asUnownedSerialExecutor()
            var jobs = [UnownedJob]()

            while true {
                event.wait()

                // Run the detached batch without the lock. New jobs can wake the next pass.
                let finishing = queue.withLock { queue in
                    swap(&jobs, &queue.jobs)
                    return queue.isFinishing
                }

                for job in jobs {
                    unsafe job.runSynchronously(on: executor)
                }

                if finishing {
                    return
                }
                jobs.removeAll(keepingCapacity: true)
            }
        }
    }
}
