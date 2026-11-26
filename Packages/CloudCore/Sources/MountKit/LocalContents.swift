// Apache 2 license - developer@infinitecontext.com

import CloudCore
import Foundation
import UniformTypeIdentifiers

/// What's really at a path macOS hands over, whatever its name or type says. Nothing goes to the
/// server until this has looked, because a document can be a folder, and the name can't tell.
public enum LocalContents: Equatable, Sendable {
    case file(size: Int64, modified: Date?)
    case not(LocalKind)
    case unreadable(String)

    /// Looks at the path itself, without following a link, then proves the file can be read.
    public static func inspect(_ url: URL) -> LocalContents {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            return .unreadable(reason(error))
        }
        switch attributes[.type] as? FileAttributeType {
        case .typeRegular:
            break
        case .typeDirectory:
            let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
            return .not(isPackage ? .package : .folder)
        case .typeSymbolicLink:
            return .not(.link)
        default:
            return .not(.other)
        }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            _ = try handle.read(upToCount: 1)
        } catch {
            return .unreadable(reason(error))
        }
        return .file(
            size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
            modified: attributes[.modificationDate] as? Date)
    }

    private static func reason(_ error: Error) -> String {
        let plain = error as NSError
        let underlying = plain.userInfo[NSUnderlyingErrorKey] as? NSError
        return (underlying ?? plain).localizedDescription
    }
}

/// Whether what macOS is creating is a folder. Apple says a template can call one `.folder` or
/// `.package`, and an app came as `.folder` with nothing attached, each of its files after it on
/// their own. A package called by its type, with nothing attached, is the same kind of folder.
/// Anything with contents attached goes as a file, or is refused as one if it's really a folder:
/// making only the folder there would leave out what it holds.
public enum CreatedShape {
    public static func isFolder(type: UTType?, contents: URL?, name: String) -> Bool {
        if type == .folder { return true }
        guard contents == nil, !FlattenedPackage.isFlattened(name), let type else { return false }
        return type.conforms(to: .directory)
    }
}
