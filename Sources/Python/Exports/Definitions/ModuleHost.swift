//
//  Created by Anton Spivak
//

// MARK: - ModuleHost

/// A Swift type exported by `PythonExportedModule`.
public protocol ModuleHost: SendableMetatype {
    @_documentation(visibility: internal)
    static var _pModuleName: String { get }

    @_documentation(visibility: internal)
    static var _pModuleDocumentation: String? { get }

    @_documentation(visibility: internal)
    static var _pModuleSource: String? { get }

    @_documentation(visibility: internal)
    static func _pMakeModule(in context: borrowing Context) throws -> Self
}

public extension ModuleHost {
    @_documentation(visibility: internal)
    static var _pModuleSource: String? {
        nil
    }

    @_documentation(visibility: internal)
    static func _pMakeModule(in _: borrowing Context) throws -> Self {
        throw Failure(
            .typeError,
            message: "Instance exports require init() or init(in:) on \(Self.self).",
        )
    }
}
