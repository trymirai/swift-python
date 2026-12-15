//
//  Created by Anton Spivak
//

internal import libcpython

// MARK: - Interpreter.Storage

extension Interpreter {
    @safe
    final class Storage {
        let key: UInt
        let references: Reference.Store
        private var isClosed: Bool = false

        var namespace: Reference?
        var arrayType: Reference?

        var classRegistry: Interpreter.ClassRegistry?
        var defaultArgumentMarker: UInt = 0

        let operationContext: OperationContext = .init()
        let buffers: BufferBorrows = .init()

        init(
            key: UInt,
            view: Interpreter.View,
            schedule: @escaping @Sendable () -> Void,
        ) {
            self.key = key
            self.references = Reference.Store(view: view, schedule: schedule)
        }

        // MARK: Attachment lookup

        private static var attachedScope: Interpreter.Scope? {
            guard
                let scope = Interpreter.Scope.current,
                scope.storage.key == CPython_InterpreterKey()
            else {
                return nil
            }
            return scope
        }

        static func current() -> Interpreter.Storage? {
            attachedScope?.storage
        }

        static func requireCurrent() throws -> Interpreter.Storage {
            guard let scope = attachedScope, !scope.storage.isClosed else {
                throw Failure.closed
            }

            // Task.immediate can start on the attached thread before suspending.
            guard scope.matchesTask else {
                throw Failure(.runtimeError, message: "Python is attached to another Swift task.")
            }
            try scope.storage.buffers.checkReentry()
            return scope.storage
        }

        @unsafe
        func beginBufferBorrow(
            _ buffer: UnsafePointer<Py_buffer>,
            isMutable: Bool,
        ) throws -> UInt64 {
            guard Self.current() === self, !isClosed else {
                throw Reference.wrongInterpreter()
            }
            return unsafe try buffers.beginBufferBorrow(buffer, isMutable: isMutable)
        }

        func endBufferBorrow(_ id: UInt64) {
            buffers.endBufferBorrow(id)
            releasePendingReferences()
        }

        // MARK: Interpreter teardown

        func close() {
            // All accesses have drained. Finalizers may release objects without an active scope.
            assert(buffers.isEmpty)
            isClosed = true

            classRegistry = nil
            namespace = nil
            arrayType = nil

            references.close()
            releasePendingReferences()
        }
    }
}

// MARK: Interpreter.Storage + Deferred releases

extension Interpreter.Storage {
    @unsafe
    static func release(_ pointer: UnsafeMutablePointer<PyObject>) {
        guard let state = current(), !state.buffers.isEmpty else {
            unsafe Py_DecRef(pointer)
            return
        }

        unsafe state.buffers.deferRelease(pointer)
    }

    func releasePendingReferences() {
        guard buffers.isEmpty else {
            return
        }

        references.releasePendingReferences()
        buffers.drain()
    }
}
