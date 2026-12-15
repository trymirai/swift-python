//
//  Created by Anton Spivak
//

internal import libcpython

extension ExportPlan.Entry {
    func select(
        _ arguments: borrowing Object,
        marker: UInt,
    ) throws -> (body: _ExportFunction.Body, argumentIndex: Int?) {
        switch self {
        case let .single(body):
            return (body, nil)
        case let .overloads(candidates, shared):
            // A common Swift parameter list lets CPython bind once for the whole group.
            // Otherwise the wrapper passes a tuple per shape and None for arity/label mismatches.
            var match: Int?
            for (index, candidate) in candidates.enumerated() {
                if shared {
                    guard try candidate.matches(arguments, marker: marker) else {
                        continue
                    }
                } else {
                    let bound = try arguments.tupleItem(at: index)
                    if unsafe CPython_ValueTypeOf(bound.pointer) == CPython_ValueNone {
                        continue
                    }
                    guard try candidate.matches(bound, marker: marker) else {
                        continue
                    }
                }
                guard match == nil else {
                    throw Failure(.typeError, message: "Ambiguous overload of \(candidate.name).")
                }
                match = index
            }
            guard let match else {
                throw Failure(.typeError, message: "No matching overload of \(candidates[0].name).")
            }
            return (candidates[match].body, shared ? nil : match)
        }
    }
}

private extension ExportPlan.Overload {
    // Shape is already bound. Never run a user decoder or a default to choose an overload.
    func matches(_ arguments: borrowing Object, marker: UInt) throws -> Bool {
        for (index, parameter) in parameters.enumerated() {
            // The immutable tuple keeps every borrowed item alive through the match.
            let value = unsafe try Object.tupleItem(
                arguments.pointer,
                at: index,
                failure: "Unable to read Swift overload arguments.",
            )
            if UInt(bitPattern: value) == marker {
                if parameter.required {
                    return false
                }
                continue
            }
            let decoder = unsafe Decoder(value, in: arguments)
            if try !parameter.matcher.accepts(decoder) {
                return false
            }
        }
        return true
    }
}
