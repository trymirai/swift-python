//
//  Created by Anton Spivak
//

extension Failure {
    static func duplicateClass() -> Failure {
        binding("A Swift class was exported twice.")
    }

    static func unregisteredClass() -> Failure {
        binding("The Swift class's module is not installed in this session.")
    }

    static func binding(_ message: String) -> Failure {
        Failure(.typeError, message: message)
    }
}
