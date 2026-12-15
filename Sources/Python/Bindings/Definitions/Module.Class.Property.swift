//
//  Created by Anton Spivak
//

extension ModuleDefinition.Class {
    struct Property: Sendable {
        let name: String
        let documentation: String?

        let getter: ModuleDefinition.Function
        let setter: ModuleDefinition.Function?
    }
}
