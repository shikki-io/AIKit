import CoreKit
import Foundation

/// Joins route and identifier components with the POSIX separator.
package enum RoutePath {
    package static let separator = PathSeparator.posix.rawValue

    /// `components` as an absolute route.
    package static func absolute(_ components: String...) -> String {
        separator + components.joined(separator: separator)
    }

    /// `components` as one slash-joined identifier.
    package static func joined(_ components: String...) -> String {
        components.joined(separator: separator)
    }
}
