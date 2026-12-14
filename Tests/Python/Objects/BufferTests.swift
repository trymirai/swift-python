//
//  Created by Anton Spivak
//

import Python
import Testing

// MARK: - BufferScale

private struct BufferScale: Python::Decodable {
    let amount: UInt8

    init(from decoder: borrowing Python::Decoder, in _: borrowing Python::Context) throws {
        amount = try decoder.decode(UInt8.self, forKey: "amount")
    }
}

// MARK: - BufferModule

@PythonExportedModule("buffers")
private enum BufferModule {
    @PythonFunction
    static func sum(_ values: Span<UInt8>) -> Int {
        values.indices.reduce(0) { total, index in total + Int(values[index]) }
    }

    @PythonFunction
    static func scale(_ values: inout MutableSpan<UInt8>, by scale: BufferScale) {
        for index in values.indices {
            values[index] *= scale.amount
        }
    }

    @PythonFunction
    static func floating(_ values: Span<Double>) -> Double {
        values.indices.reduce(0.0) { total, index in total + values[index] }
    }

    @PythonFunction
    static func text(_ text: UTF8Span) -> Int {
        text.span.count
    }

    @PythonFunction
    static func overlap(_ first: Span<UInt8>, _ second: inout MutableSpan<UInt8>) {
        if !first.isEmpty {
            second[0] = first[0]
        }
    }
}

@Test
func exportedBufferArgumentsBorrowPythonStorage() async throws {
    try await evaluateInFreshSession(
        #"""
        import buffers, array
        from unittest import TestCase

        values = bytearray([1, 2, 3])
        assert buffers.sum(values) == 6
        buffers.scale(values, by={'amount': 3})
        assert values == bytearray([3, 6, 9])

        assert buffers.sum(b'abc') == 294
        assert buffers.sum(memoryview(values)) == 18
        assert buffers.sum(b'') == 0
        assert buffers.floating(array.array('d', [1.25, 2.5])) == 3.75
        assert buffers.text('Привет\x00🐍') == len('Привет\x00🐍'.encode())

        rejects = TestCase().assertRaises
        rejects(TypeError, buffers.text, b'bad')
        rejects(BufferError, buffers.sum, [1, 2])
        rejects(BufferError, buffers.sum, memoryview(values)[::2])
        rejects(BufferError, buffers.floating, array.array('f', [1]))

        unaligned = memoryview(bytearray(17))[1:].cast('d')
        rejects(BufferError, buffers.floating, unaligned)
        rejects(BufferError, buffers.scale, b'abc', by={'amount': 2})
        rejects(BufferError, buffers.overlap, values, memoryview(values))

        # A failed borrow must leave the exporter writable.
        buffers.scale(values, by={'amount': 2})
        assert values == bytearray([6, 12, 18])
        """#,
        modules: [BufferModule.self],
    )
}

@Test
func objectFinalizersWaitForTheBufferBorrowToEnd() async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    _ = try await session.evaluate("""
    values = bytearray([0])
    observed = []

    class Watch:
        def __del__(self):
            observed.append(values[0])
    """)

    try await session.enqueue { context in
        let buffer = try context.object("values")
        var item: Python::Object? = try context.object("Watch")()

        try buffer.withMutableSpan(as: UInt8.self) { bytes in
            let isLive = item != nil
            #expect(isLive)
            item = nil
            bytes[0] = 42
        }
    }

    _ = try await session.evaluate("assert observed == [42], observed")
}

@Test
func scopedSpansMutateAndReadPythonStorage() async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    _ = try await session.evaluate("""
    values = bytearray([6, 12, 18])
    invalid_buffer = [1, 2]
    """)

    try await session.enqueue { context in
        let invalid = try context.object("invalid_buffer")
        try expectPythonFailure(.exception(.bufferError)) {
            _ = try invalid.withSpan(as: UInt8.self) { $0.count }
        }

        let object = try context.object("values")
        try object.withMutableSpan(as: UInt8.self) { span in
            span[1] = 42
            try expectPythonFailure(.exception(.runtimeError)) {
                try context.set(span.count, forKey: "unsafe_reentry")
            }
        }

        let sum = try object.withSpan(as: UInt8.self, BufferModule.sum)
        #expect(sum == 66)
    }

    _ = try await session.evaluate("assert values == bytearray([6, 42, 18])")
}
