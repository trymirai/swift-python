//
//  Created by Anton Spivak
//

public extension Runtime {
    /// A snapshot of project requirements and the package sources that satisfy them.
    /// Keep the package sources available for as long as a session uses them.
    struct ProjectResources: Sendable {
        let project: Path
        let requirements: [String]
        let abi: [String]

        /// Resolved dependencies take precedence over packages supplied by the project.
        public let sources: [PackageSource]

        /// Identifies the resolution inputs. An update can keep this fingerprint.
        public let fingerprint: String

        /// The directory and manifest paths for this resolution.
        public let paths: Paths.Environment
    }
}
