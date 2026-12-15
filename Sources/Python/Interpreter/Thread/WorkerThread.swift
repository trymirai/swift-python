//
//  Created by Anton Spivak
//

internal import libcpython
internal import SystemPackage

// MARK: - WorkerThread

// Worker creation is independent of the CPython state attached to a thread.
enum WorkerThread {
    // On success the entry point consumes the retained owner. On failure no thread runs.
    @unsafe
    static func start<Owner: AnyObject & Sendable>(
        retaining owner: Owner,
        entry: @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?,
    ) throws {
        let context = unsafe Unmanaged.passRetained(owner)
        let status = unsafe CPython_StartThread(entry, context.toOpaque())
        guard status == 0 else {
            unsafe context.release()
            throw Errno(rawValue: status)
        }
    }
}

// MARK: WorkerThread.Event

extension WorkerThread {
    // The C API synchronizes event state. The thread check reads thread-local storage.
    @safe
    struct Event: ~Copyable, @unchecked Sendable {
        private let pointer: OpaquePointer

        init() throws {
            guard let pointer = unsafe CPython_ThreadEvent_New() else {
                throw Failure("Unable to allocate a Python thread event.")
            }
            unsafe self.pointer = pointer
        }

        deinit {
            unsafe CPython_ThreadEvent_Free(pointer)
        }

        var isCurrent: Bool {
            unsafe CPython_ThreadEvent_IsCurrent(pointer)
        }

        borrowing func bind() {
            unsafe CPython_ThreadEvent_Bind(pointer)
        }

        borrowing func signal() {
            unsafe CPython_ThreadEvent_Signal(pointer)
        }

        borrowing func wait() {
            unsafe CPython_ThreadEvent_Wait(pointer)
        }
    }
}
