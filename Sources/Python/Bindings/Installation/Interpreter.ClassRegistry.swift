//
//  Created by Anton Spivak
//

internal import libcpython

extension Interpreter.Storage {
    func requireClassRegistry() throws -> Interpreter.ClassRegistry {
        guard let classRegistry else {
            throw Failure.unregisteredClass()
        }
        return classRegistry
    }
}

// MARK: - Interpreter.ClassRegistry

extension Interpreter {
    // All Python references in this registry belong to exactly one interpreter generation.
    final class ClassRegistry {
        let bindings: ExportPlan.Bindings

        private var typesByKey: [String: Reference] = [:]
        private var keysByTypeAddress: [UInt: String] = [:]

        private var wrapperFactory: Reference?
        private var isInstalled: Bool = false

        init(bindings: ExportPlan.Bindings) {
            self.bindings = bindings
        }

        func matches(_ object: borrowing Object, key: String) throws -> Bool {
            guard let type = typesByKey[key]
            else {
                throw Failure.unregisteredClass()
            }
            return unsafe try CPython_HasType(object.pointer, type.storage.pointer())
        }

        func classes() -> [Reference] {
            Array(typesByKey.values)
        }

        func register(
            _ type: borrowing Object,
            forKey key: String,
            in storage: Interpreter.Storage,
        ) throws {
            let address = unsafe UInt(bitPattern: type.pointer)
            guard
                !isInstalled,
                typesByKey[key] == nil,
                keysByTypeAddress[address] == nil,
                bindings.classes[key] != nil
            else {
                throw Failure.binding("Class registration is closed or invalid.")
            }

            typesByKey[key] = unsafe try storage.references.retain(type.pointer)
            keysByTypeAddress[address] = key
        }

        func registerWrapperFactory(
            _ function: borrowing Object,
            in storage: Interpreter.Storage,
        ) throws {
            guard !isInstalled, wrapperFactory == nil else {
                throw Failure.binding("Python wrapper registration is closed.")
            }
            wrapperFactory = unsafe try storage.references.retain(function.pointer)
        }

        func finishInstallation() {
            isInstalled = true
        }

        // MARK: Swift instances and Python wrappers

        @_lifetime(borrow owner)
        func wrapper<Owner: ~Copyable & ~Escapable>(
            for instance: any _PClass,
            in owner: borrowing Owner,
        ) throws -> Object {
            let classKey = String(reflecting: Swift::type(of: instance))
            guard typesByKey[classKey] != nil else {
                throw Failure.unregisteredClass()
            }

            let storage = try Interpreter.Storage.requireCurrent()
            let identity = instance._pIdentity
            try identity.claim(instance, in: storage)

            let context = Context(storage: storage)
            let wrapper: Object = if
                let weak = identity.wrapper,
                let existing = try weak.resolve(in: context)
            {
                consume existing
            } else {
                try constructWrapper(
                    for: instance,
                    classKey: classKey,
                    identity: identity,
                    in: context,
                )
            }

            return unsafe Object(owned: wrapper.release(), in: owner)
        }

        @unsafe
        func instance(for wrapper: UnsafeMutablePointer<PyObject>) throws -> any _PClass {
            let storage = try Interpreter.Storage.requireCurrent()
            let instance = unsafe try peer(of: wrapper, in: storage)
            let context = Context(storage: storage)

            guard
                let weak = instance._pIdentity.wrapper,
                let bound = try weak.resolve(in: context),
                unsafe bound.pointer == wrapper
            else {
                throw Failure.binding(
                    "The Swift payload belongs to a different Python object.",
                )
            }

            return instance
        }

        func bind(_ object: borrowing Object) throws {
            let storage = try Interpreter.Storage.requireCurrent()
            let context = Context(storage: storage)
            let instance = unsafe try peer(of: object.pointer, in: storage)
            try instance._pIdentity.bind(WeakReference(object, in: context))
        }

        @_lifetime(borrow context)
        private func constructWrapper(
            for instance: any _PClass,
            classKey: String,
            identity: Object.Identity,
            in context: borrowing Context,
        ) throws -> Object {
            guard let wrapperFactory else {
                throw Failure.unregisteredClass()
            }

            try identity.beginWrapperConstruction()
            defer { identity.endWrapperConstruction() }

            let function = try wrapperFactory.resolve(in: context)
            let key = try Object(encoding: classKey, in: context)
            let capsule = try makeCapsule(for: instance, in: context)

            return try function(key, capsule)
        }

        @_lifetime(borrow context)
        private func makeCapsule(
            for instance: any _PClass,
            in context: borrowing Context,
        ) throws -> Object {
            let retained = unsafe Unmanaged.passRetained(instance as AnyObject).toOpaque()
            let capsule = unsafe CPython_NewPeer(
                retained,
                { pointer in
                    unsafe Unmanaged<AnyObject>.fromOpaque(pointer).release()
                },
            )

            let pointer = unsafe try Object.require(capsule, "Unable to retain a Swift instance.")
            return unsafe Object(owned: pointer, in: context)
        }

        @unsafe
        private func peer(
            of wrapper: UnsafeMutablePointer<PyObject>,
            in storage: Interpreter.Storage,
        ) throws -> any _PClass {
            let key = unsafe try registeredKey(of: wrapper, in: storage)
            let payload = unsafe try peerPayload(of: wrapper, in: storage)
            guard
                let instance = payload as? any _PClass,
                String(reflecting: Swift::type(of: instance)) == key
            else {
                throw Failure.binding("The Swift object payload has a different class.")
            }

            try instance._pIdentity.claim(instance, in: storage)
            return instance
        }

        @unsafe
        private func registeredKey(
            of wrapper: UnsafeMutablePointer<PyObject>,
            in storage: Interpreter.Storage,
        ) throws -> String {
            let type = unsafe try Object.take(PyObject_Type(wrapper), in: storage)
            guard let key = keysByTypeAddress[unsafe UInt(bitPattern: type.pointer)] else {
                throw Failure.binding("Expected a registered Swift object.")
            }

            return key
        }

        @unsafe
        private func peerPayload(
            of wrapper: UnsafeMutablePointer<PyObject>,
            in storage: Interpreter.Storage,
        ) throws -> AnyObject {
            let capsule = unsafe try Object.take(
                PyObject_GetAttrString(wrapper, "_swift_peer"),
                in: storage,
            )
            let pointer = unsafe try Object.require(
                CPython_GetPeer(capsule.pointer),
                "Invalid Swift object payload.",
            )

            // The capsule owns the retained peer until we have a strong Swift reference.
            return unsafe Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
        }
    }
}
