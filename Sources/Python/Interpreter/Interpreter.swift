//
//  Created by Anton Spivak
//

internal import libcpython

// MARK: - Interpreter

// Owns a detached thread state. Create and release it on its interpreter executor.
@safe
struct Interpreter: ~Copyable {
    private let pointer: UnsafeMutablePointer<PyThreadState>

    private let isMain: Bool

    let storage: Storage
    let packagePaths: [String]

    // All interpreters share the first initialization result, including failure.
    private static let runtime = Swift::Result { try initializeRuntime() }

    init(
        isMain: Bool = false,
        packagePaths: [String] = [],
        scheduleRelease: @escaping @Sendable () -> Void = {},
    ) throws {
        try Self.runtime.get()

        let pointer = unsafe try Self.newThreadState(isMain: isMain)

        unsafe CPython_AttachThreadState(pointer)
        do {
            self.storage = try View.makeStorage(schedule: scheduleRelease)
        } catch {
            CPython_EndThreadState()
            throw error
        }
        CPython_DetachThreadState()

        unsafe self.pointer = pointer
        self.isMain = isMain
        self.packagePaths = packagePaths
    }

    deinit {
        if isMain {
            closeEventLoop()
        }

        unsafe CPython_AttachThreadState(pointer)
        storage.close()
        CPython_EndThreadState()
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

    borrowing func withThreadState<Result: ~Copyable>(_ body: () throws -> Result) rethrows
        -> Result
    {
        precondition(unsafe PyThreadState_GetUnchecked() == nil)
        unsafe CPython_AttachThreadState(pointer)
        defer { CPython_DetachThreadState() }
        return try body()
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

    private static func failure(_ status: borrowing PyStatus, default fallback: String) -> Failure {
        guard let message = unsafe status.err_msg else {
            return Failure(fallback)
        }
        return Failure(unsafe String(cString: message))
    }
}
