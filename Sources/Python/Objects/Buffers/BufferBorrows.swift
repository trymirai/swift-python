//
//  Created by Anton Spivak
//

internal import libcpython

// MARK: - BufferBorrows

// Protected by the interpreter GIL. The last borrow enables Python finalizers again.
@safe
final class BufferBorrows {
    private var borrowedBuffers: [BufferBorrow] = []
    private var nextBorrowID: UInt64 = 0

    // Buffer borrows defer releases that could reenter Python.
    private var pendingBufferReleases: [UInt] = []
    private var pendingObjectReleases: [UInt] = []

    func checkReentry() throws {
        guard borrowedBuffers.isEmpty else {
            throw Failure(
                .runtimeError,
                message: "Python reentry is unavailable while a buffer is borrowed.",
            )
        }
    }

    var isEmpty: Bool {
        borrowedBuffers.isEmpty
    }

    @unsafe
    func deferRelease(_ pointer: UnsafeMutablePointer<PyObject>) {
        pendingObjectReleases.append(UInt(bitPattern: pointer))
    }

    func drain() {
        releasePendingBuffers()
        releasePendingObjects()
    }

    private func releasePendingBuffers() {
        // Releasing a buffer or object can reenter Python. Drain a detached batch.
        while !pendingBufferReleases.isEmpty {
            let buffers = exchange(&pendingBufferReleases, with: [])
            for bits in buffers {
                if let pointer = unsafe UnsafeMutablePointer<Py_buffer>(bitPattern: bits) {
                    unsafe Self.destroyBuffer(pointer)
                }
            }
        }
    }

    private func releasePendingObjects() {
        while !pendingObjectReleases.isEmpty {
            let values = exchange(&pendingObjectReleases, with: [])
            unsafe Object.decrementReferences(values)
        }
    }

    @unsafe
    func beginBufferBorrow(_ buffer: UnsafePointer<Py_buffer>, isMutable: Bool) throws -> UInt64 {
        let borrow = BufferBorrow(
            id: nextBorrowID,
            address: unsafe UInt(bitPattern: buffer.pointee.buf),
            byteCount: unsafe UInt(buffer.pointee.len),
            isMutable: isMutable,
        )
        guard !borrowedBuffers.contains(where: borrow.conflicts(with:)) else {
            throw Failure(
                .bufferError,
                message: "Overlapping writable Python buffer arguments are not allowed.",
            )
        }

        nextBorrowID &+= 1
        borrowedBuffers.append(borrow)
        return borrow.id
    }

    func endBufferBorrow(_ id: UInt64) {
        borrowedBuffers.removeAll { $0.id == id }
    }

    @unsafe
    func releaseBuffer(_ pointer: UnsafeMutablePointer<Py_buffer>) {
        if borrowedBuffers.isEmpty {
            unsafe Self.destroyBuffer(pointer)
        } else {
            pendingBufferReleases.append(UInt(bitPattern: pointer))
        }
    }

    @unsafe
    private static func destroyBuffer(_ pointer: UnsafeMutablePointer<Py_buffer>) {
        unsafe PyBuffer_Release(pointer)
        unsafe pointer.deinitialize(count: 1)
        unsafe pointer.deallocate()
    }
}

// MARK: BufferBorrows.BufferBorrow

private extension BufferBorrows {
    struct BufferBorrow {
        let id: UInt64

        let address: UInt
        let byteCount: UInt
        let isMutable: Bool

        func conflicts(with other: BufferBorrow) -> Bool {
            guard isMutable || other.isMutable, byteCount != 0, other.byteCount != 0 else {
                return false
            }

            // Subtract addresses to avoid overflowing the end of a range.
            if address >= other.address {
                return address - other.address < other.byteCount
            }
            return other.address - address < byteCount
        }
    }
}
