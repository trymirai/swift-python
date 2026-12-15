//
//  Created by Anton Spivak
//

extension ExportPlan {
    func install(in attachment: borrowing Interpreter.Attachment) throws {
        let storage = attachment.storage
        let registry = Interpreter.ClassRegistry(bindings: bindings)
        storage.classRegistry = registry

        let exports = try Object.import(module: "_swift_python_runtime.exports", in: attachment)
        let marker = try exports.value(forAttribute: "_DEFAULT")
        storage.defaultArgumentMarker = unsafe UInt(bitPattern: marker.pointer)

        let install = try exports(methodNamed: "install")
        let invoke = try Object.makeFunction(Interpreter.ExportDispatcher(dispatch), in: attachment)
        let metadata = try Object(encoding: schema, in: attachment)

        _ = try install(metadata, invoke)
        registry.finishInstallation()
    }
}
