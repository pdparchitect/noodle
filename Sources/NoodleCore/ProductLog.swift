import Foundation
import ProductIdentity

/// Names in the system's log for this product's parts, such as its Hub's.
public enum ProductLog {
    /// The subsystem the product's `part` logs under, such as `com.pdparchitect.noodle.hub`.
    public static func subsystem(_ part: String) -> String { ProductIdentity.current.identifier(part) }
}
