//
//  Created by Anton Spivak
//

// MARK: - ModuleDefinition

/// A module made available to the session by the host.
package struct ModuleDefinition: Sendable {
    package typealias Function = _ExportFunction

    let name: String
    let documentation: String?
    let source: String?

    let functions: [Function]
    var aliases: [Alias] = []
    var classes: [ModuleDefinition.Class] = []
    var globals: Globals?

    package init(
        _ name: String,
        documentation: String? = nil,
        source: String? = nil,
        functions: [Function] = [],
    ) {
        self.name = name
        self.documentation = documentation
        self.source = source

        self.functions = functions
    }
}

// MARK: ModuleDefinition.Alias

extension ModuleDefinition {
    struct Alias: Sendable {
        let name: String
        let path: String
        let type: ObjectIdentifier
    }
}

// MARK: ModuleDefinition.Globals

extension ModuleDefinition {
    struct Globals: Sendable {
        let host: any ModuleHost.Type
        let fields: [Global]

        func makeInitializer() -> Function {
            let needsInstance = fields.contains(where: \.needsInstance)

            // Python invokes this once per generation, after registering all wrapper types.
            return Function("globals", call: { _, context, encoder in
                let instance = needsInstance ? try host._pMakeModule(in: context) : nil
                for (index, field) in fields.enumerated() {
                    try field.write(instance, index, &encoder)
                }
            })
        }
    }
}

// MARK: ModuleDefinition.Global

extension ModuleDefinition {
    struct Global: Sendable {
        let name: String
        let documentation: String?
        let annotation: Function.Annotation

        let needsInstance: Bool
        let write: @Sendable (borrowing (any ModuleHost)?, Int, inout Encoder) throws -> Void
    }
}
