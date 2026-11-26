// Apache 2 license - developer@infinitecontext.com

import Foundation
import UniformTypeIdentifiers

/// Whether a folder is a bundle: an app, a framework, a plug-in, or a document macOS shows as one
/// file. macOS doesn't say when it hands one over: `GLmenu.app` came as a plain folder, with each
/// of its files on its own. So this looks for itself, and gives the same answer on the Mac that
/// sends, the Mac that receives and the iPhone, from names alone.
///
/// It only ever decides how something is shown, and that a bundle leaves this Mac's disk whole or
/// not at all. What's saved, sent or deleted is the same whatever this says.
public enum BundleShape {
    /// The three things Apple counts, in order, and the first that answers decides:
    /// - `onDisk`: the Mac's own answer for the item on its disk (`isPackageKey`), which is what
    ///   Finder shows and the only one that sees a package bit. Only the Mac's app has it.
    /// - A type the system knows for this extension on a folder: an app, a framework, or a
    ///   document type some app declares as a package. Apple's rule is that the name is enough.
    /// - The layout `CFBundle` reads, for a type this device doesn't know.
    /// - Parameters:
    ///   - has: Whether something is at a path below the folder.
    ///   - names: The names in a folder below this one, or `nil` when they aren't known. Only asked
    ///     of a framework's small `Versions` folder.
    public static func isBundle(
        named name: String, onDisk: Bool? = nil, has: ([String]) -> Bool, names: ([String]) -> Set<String>?
    ) -> Bool {
        if let onDisk { return onDisk }
        let ending = (name as NSString).pathExtension
        // A folder with no extension is a bundle only to a package bit, which only the disk sees.
        guard !ending.isEmpty else { return false }
        if isKnownBundleType(ending) { return true }
        return hasBundleLayout(has: has, names: names)
    }

    /// Whether the system knows this extension on a folder as a bundle or a package.
    public static func isKnownBundleType(_ ending: String) -> Bool {
        guard let type = UTType(filenameExtension: ending, conformingTo: .directory), type.isDeclared else {
            return false
        }
        return type.conforms(to: .package) || type.conforms(to: .bundle)
    }

    /// The layouts `CFBundle` reads: an app or plug-in with `Contents/Info.plist`, a framework with
    /// its `Versions`, and a flat bundle with `Info.plist` at its top.
    static func hasBundleLayout(has: ([String]) -> Bool, names: ([String]) -> Set<String>?) -> Bool {
        if has(["Contents", "Info.plist"]) || has(["Info.plist"]) {
            return true
        }
        // `Current` is a link, which a server may not list, so a version's own resources count too.
        if has(["Versions", "Current"]) {
            return true
        }
        for version in names(["Versions"]) ?? [] where has(["Versions", version, "Resources", "Info.plist"]) {
            return true
        }
        return false
    }
}
