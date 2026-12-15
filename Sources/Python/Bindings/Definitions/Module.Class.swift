//
//  Created by Anton Spivak
//

extension ModuleDefinition {
    struct Class: Sendable {
        let type: any _PClass.Type
        let module: any ModuleHost.Type

        let name: String
        let documentation: String?

        var superclass: any _PClass.Type?

        var initializers: [ModuleDefinition.Function] = []
        var methods: [ModuleDefinition.Function] = []
        var properties: [Property] = []

        var key: String {
            String(reflecting: type)
        }

        mutating func validateMembers() throws {
            methods.sort { $0.name < $1.name }
            properties.sort { $0.name < $1.name }

            var members = Set<String>()
            func record(_ name: String) throws {
                guard members.insert(name).inserted else {
                    throw Failure.binding("Duplicate class member '\(name)'.")
                }
            }

            for name in Set(methods.map(\.name)) {
                try record(name)
            }
            for property in properties {
                try record(property.name)
            }
        }
    }
}
