// Apache 2 license - developer@infinitecontext.com

import Foundation

/// A list in which every file of one bundle is a single row, so an app reads as the app, not as
/// `CodeResources`, `PkgInfo` and a dozen more names that say nothing to anyone.
public enum BundleRow<Element> {
    case single(Element)
    /// - path: Where the bundle is on the drive.
    case bundle(path: String, members: [Element])

    /// What the row is called: the bundle's own name, or nil for a file on its own.
    public var bundleName: String? {
        guard case .bundle(let path, _) = self else { return nil }
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The folder a bundle is in, or nil at the top of the drive and for a file on its own.
    public var bundleFolder: String? {
        guard case .bundle(let path, _) = self else { return nil }
        let parts = path.split(separator: "/")
        return parts.count > 1 ? parts.dropLast().joined(separator: "/") : nil
    }

    public var members: [Element] {
        switch self {
        case .single(let element): [element]
        case .bundle(_, let members): members
        }
    }

    /// Groups a list, keeping its order: each bundle stands where its first file was.
    /// - Parameter apart: What keeps two rows of one bundle apart, such as uploaded and deleted.
    public static func rows(
        _ elements: [Element], apart: (Element) -> String = { _ in "" }, bundle: (Element) -> String?
    ) -> [BundleRow] {
        var rows: [BundleRow] = []
        var places: [String: Int] = [:]
        for element in elements {
            guard let path = bundle(element) else {
                rows.append(.single(element))
                continue
            }
            let place = path + "\n" + apart(element)
            if let index = places[place], case .bundle(_, var members) = rows[index] {
                members.append(element)
                rows[index] = .bundle(path: path, members: members)
            } else {
                places[place] = rows.count
                rows.append(.bundle(path: path, members: [element]))
            }
        }
        return rows
    }
}
