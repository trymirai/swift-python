//
//  Created by Anton Spivak
//

internal import libcpython
internal import SystemPackage

// MARK: - PThread

// Owns a detached thread state. Create and release it on its interpreter executor.
@safe
struct PThread: ~Copyable {
    private let pointer: UnsafeMutablePointer<PyThreadState>
    private let isMain: Bool

    let storage: Interpreter.Storage

    // All interpreters share the first initialization result, including failure.
    private static let runtime = Swift::Result { try initializeRuntime() }

    init(
        session: Session? = nil,
        scheduleRelease: @escaping @Sendable () -> Void = {},
    ) throws {
        try Self.runtime.get()

        let isMain = session?.interpreter == .main
        let pointer = unsafe try Self.newThreadState(isMain: isMain)

        unsafe CPython_AttachThreadState(pointer)
        do {
            self.storage = try Interpreter.View.makeStorage(
                session: session,
                schedule: scheduleRelease,
            )
        } catch {
            CPython_EndThreadState()
            throw error
        }
        CPython_DetachThreadState()

        unsafe self.pointer = pointer
        self.isMain = isMain
    }

    deinit {
        if isMain {
            closeEventLoop()
        }

        unsafe CPython_AttachThreadState(pointer)
        storage.close()
        CPython_EndThreadState()
    }

    private static func initializeRuntime() throws {
        let status = unsafe CPython_InitializeRuntime()
        if unsafe PyStatus_Exception(status) != 0 {
            throw unsafe failure(status, default: "Unable to initialize Python.")
        }
    }

    @unsafe
    private static func newThreadState(isMain: Bool) throws -> UnsafeMutablePointer<PyThreadState> {
        var pointer: UnsafeMutablePointer<PyThreadState>?
        let status = unsafe CPython_NewThreadState(&pointer, isMain)
        guard unsafe PyStatus_Exception(status) == 0, let pointer = unsafe pointer else {
            throw unsafe failure(status, default: "Unable to create a Python interpreter.")
        }
        return unsafe pointer
    }

    private borrowing func closeEventLoop() {
        // The main interpreter survives session close, so its atexit handlers won't run yet.
        try? withAttached { attachment in
            let module = try Object.import(
                module: "_swift_python_runtime.async_support",
                in: attachment,
            )
            _ = try module(methodNamed: "close_loop")()
        }
    }

    // MARK: Synchronous attachments

    borrowing func withAttached<Result: Sendable & ~Copyable>(
        _ body: (borrowing Attachment) throws -> Result,
    ) rethrows -> Result {
        try withScope(execution: nil) { _ in try withCurrentAttachment(body) }
    }

    borrowing func withAttached<Result: Sendable & ~Copyable>(
        execution: Interpreter.Control,
        _ body: (borrowing Attachment) throws -> Result,
    ) throws -> Result {
        try withScope(execution: execution) { scope in
            try scope.withEvaluation { try withCurrentAttachment(body) }
        }
    }

    private borrowing func withCurrentAttachment<Result: ~Copyable>(
        _ body: (borrowing Attachment) throws -> Result,
    ) rethrows -> Result {
        storage.releasePendingReferences()
        return try Self.withAttachment(to: storage, body)
    }

    private borrowing func withScope<Result: ~Copyable>(
        execution: Interpreter.Control?,
        _ body: (Scope) throws -> Result,
    ) rethrows -> Result {
        precondition(unsafe PyThreadState_GetUnchecked() == nil)
        unsafe CPython_AttachThreadState(pointer)
        defer { CPython_DetachThreadState() }

        return try Scope.run(storage: storage, execution: execution, body)
    }

    // CPython enters Swift callbacks with the originating state already attached.
    // This scope borrows that attachment without releasing it on return.
    @unsafe
    static func withCallbackAttachment<Result>(
        _ body: (borrowing Attachment) throws -> Result,
    ) throws -> Result {
        let storage = try Interpreter.Storage.requireCurrent()
        return try withAttachment(to: storage, body)
    }

    private static func withAttachment<Result: ~Copyable>(
        to storage: Interpreter.Storage,
        _ body: (borrowing Attachment) throws -> Result,
    ) rethrows -> Result {
        try storage.withConstructionScope { try body(Attachment(storage)) }
    }

    private static func failure(_ status: borrowing PyStatus, default fallback: String) -> Failure {
        guard let message = unsafe status.err_msg else {
            return Failure(fallback)
        }
        return Failure(unsafe String(cString: message))
    }
}

// MARK: PThread + Worker threads

extension PThread {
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

// MARK: PThread.Attachment

extension PThread {
    struct Attachment: ~Copyable, ~Escapable {
        let storage: Interpreter.Storage

        var context: Context {
            Context(storage: storage)
        }

        @_lifetime(borrow storage)
        fileprivate init(_ storage: borrowing Interpreter.Storage) {
            self.storage = copy storage
        }
    }
}
