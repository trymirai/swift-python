//
//  Created by Anton Spivak
//

// Accessed under the export call's lock. Admission and completion must be atomic
// with the call phase, including when Python cancels before its next poll.
struct ImportQueue {
    private var methods: [any ImportedCallRequest] = []
    private var notified = false

    mutating func submit(
        _ method: any ImportedCallRequest,
        notifying pipe: Session.Operation.Pipe,
    ) throws {
        try notify(pipe)
        methods.append(method)
    }

    mutating func notify(_ pipe: Session.Operation.Pipe) throws {
        guard !notified else {
            return
        }
        try pipe.notify()
        notified = true
    }

    mutating func poll(
        _ pipe: Session.Operation.Pipe,
        pending: Bool,
    ) throws -> [any ImportedCallRequest]? {
        if notified {
            try pipe.consumeNotification()
            notified = false
        }
        return pending ? drain() : nil
    }

    mutating func drain() -> [any ImportedCallRequest] {
        exchange(&methods, with: [])
    }
}
