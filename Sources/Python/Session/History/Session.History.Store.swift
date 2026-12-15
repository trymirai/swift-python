//
//  Created by Anton Spivak
//

internal import _NIOFileSystem
import Synchronization
internal import SystemPackage

// MARK: - Session.History.Store

extension Session.History {
    // The session owns input history across interpreter resets.
    final class Store: Sendable {
        let configuration: Session.History

        private let state: Mutex<State> = .init(State())

        init(_ configuration: Session.History) throws {
            try configuration.inputs.validate()
            try configuration.outputs.validate()
            self.configuration = configuration
        }

        func reserveNumber() throws -> Int {
            try state.withLock { try $0.reserveNumber() }
        }

        func save(_ source: String, number: Int, destination: Runtime.Path?) async throws {
            let input = try await Input(source, destination: destination)

            // The source becomes visible in In only after the redirected file is written.
            let expired = state.withLock { state in
                state.insert(input, number: number, limit: configuration.inputs.limit)
            }

            if let expired {
                try await FileSystem.shared.removeItem(at: expired)
            }
        }

        func close() {
            state.withLock { $0.close() }
        }
    }
}

// MARK: - Session.History.Store.Input

private extension Session.History.Store {
    enum Input: Sendable {
        case memory(String)
        case file(FilePath)

        init(_ source: String, destination: Runtime.Path?) async throws {
            guard let destination else {
                self = .memory(source)
                return
            }

            try await source.write(
                toFileAt: destination.file,
                options: .newFile(replaceExisting: false, permissions: .ownerReadWrite),
            )
            self = .file(destination.file)
        }

        var filePath: FilePath? {
            if case let .file(path) = self {
                path
            } else {
                nil
            }
        }

        func read() throws -> String {
            switch self {
            case let .memory(source):
                return source
            case let .file(path):
                let descriptor = try FileDescriptor.open(
                    path,
                    .readOnly,
                    options: [.closeOnExec, .noFollow],
                )
                defer { try? descriptor.close() }
                return try String(decoding: descriptor.readAllBytes(), as: UTF8.self)
            }
        }
    }
}

// MARK: - Session.History.Store.State

private extension Session.History.Store {
    struct State {
        private var isClosed: Bool = false
        private var number: Int = 0

        private(set) var inputs: [Int: Input] = [:]

        // Reservations may run out of numerical order. The ring follows insertion order,
        // matching Python's Out even after it wraps.
        private var order: [Int] = []
        private var oldest: Int = 0

        var keys: [Int] {
            guard oldest > 0 else {
                return order
            }
            return Array(order[oldest...] + order[..<oldest])
        }

        mutating func close() {
            isClosed = true
            inputs.removeAll()
            order.removeAll()
            oldest = 0
        }

        private func requireOpen() throws {
            guard !isClosed else {
                throw Failure.closed
            }
        }

        mutating func reserveNumber() throws -> Int {
            try requireOpen()
            guard number < Int.max else {
                throw Failure("The session exhausted its history numbers.")
            }
            number += 1
            return number
        }

        func input(_ number: Int) throws -> Input {
            try requireOpen()
            guard let input = inputs[number] else {
                throw Failure(.keyError, message: String(number))
            }
            return input
        }

        mutating func insert(_ input: Input, number: Int, limit: Int) -> FilePath? {
            inputs[number] = input

            // Remove a redirected file only when the last entry using its path expires.
            guard
                let expired = appendNumber(number, limit: limit),
                let file = inputs.removeValue(forKey: expired)?.filePath,
                !inputs.values.contains(where: { $0.filePath == file })
            else {
                return nil
            }
            return file
        }

        private mutating func appendNumber(_ number: Int, limit: Int) -> Int? {
            guard limit > 0, order.count == limit else {
                order.append(number)
                return nil
            }

            let expired = exchange(&order[oldest], with: number)
            oldest = (oldest + 1) % limit
            return expired
        }
    }
}

// MARK: - Session.History.Store + Object.Callable

extension Session.History.Store: Object.Callable {
    @_lifetime(borrow attachment)
    func call(
        _ arguments: borrowing Object,
        in attachment: borrowing Interpreter.Attachment,
    ) throws -> Object {
        switch try arguments.tupleItem(at: 0).string() {
        case "count":
            return try Object(encoding: state.withLock { $0.inputs.count }, in: attachment)
        case "keys":
            return try Object(encoding: state.withLock { $0.keys }, in: attachment)
        case "get":
            let number = try arguments.tupleItem(at: 1).decode(as: Int.self)
            let input = try state.withLock { try $0.input(number) }

            // Redirected inputs can block on disk. Read only after releasing the history lock.
            return try Object(encoding: input.read(), in: attachment)
        default:
            throw Failure(.valueError, message: "Unknown input history command.")
        }
    }
}

// MARK: - FileDescriptor + Reading

private extension FileDescriptor {
    func readAllBytes() throws -> [UInt8] {
        var bytes = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)

        while true {
            let count = try buffer.withUnsafeMutableBytes { try unsafe read(into: $0) }
            if count == 0 {
                return bytes
            }
            bytes.append(contentsOf: buffer.prefix(count))
        }
    }
}
