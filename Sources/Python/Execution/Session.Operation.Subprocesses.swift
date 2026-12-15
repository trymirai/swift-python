//
//  Created by Anton Spivak
//

internal import libcpython
internal import SystemPackage

// MARK: - Session.Operation.Subprocesses

extension Session.Operation {
    // Native synchronization protects process admission and signalling. Only the session
    // executor registers or waits for children, and the operation retains the handle until they join.
    @safe
    final class Subprocesses: @unchecked Sendable {
        let handle: OpaquePointer

        init() throws {
            guard let handle = unsafe CPython_NewSubprocesses() else {
                throw Failure("Unable to allocate the Python subprocess scope.")
            }
            unsafe self.handle = handle
        }

        deinit {
            unsafe CPython_FreeSubprocesses(handle)
        }

        // Joining a live child can block forever if Python has stopped draining its pipe.
        func checkOpenPipes() throws {
            if unsafe CPython_SubprocessesHaveOpenPipes(handle) {
                throw Failure(
                    "Python returned with a running subprocess and an open PIPE. "
                        + "Call communicate() or redirect the stream to a file.",
                )
            }
        }

        func stop() {
            unsafe CPython_StopSubprocesses(handle)
        }

        func join() throws {
            let error = unsafe CPython_JoinSubprocesses(handle)
            guard error == 0 else {
                throw Errno(rawValue: error)
            }
        }
    }
}
