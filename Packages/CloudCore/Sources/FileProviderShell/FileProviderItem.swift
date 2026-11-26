// Apache 2 license - developer@infinitecontext.com

import CloudCore
import FileProvider
import MountKit
import SyncCore
import UniformTypeIdentifiers

public final class FileProviderItem: NSObject, NSFileProviderItem {
    private let item: SyncItem
    private let isReadOnly: Bool
    private let isUnavailable: Bool
    private let isFailed: Bool
    private let marks: ItemMarks?

    /// - Parameters:
    ///   - isUnavailable: The drive is offline and this file isn't on this Mac.
    ///   - isFailed: This item is in the panel's list of files that couldn't sync.
    ///   - marks: What a person set on it on this device, which only the iPhone hands back.
    public init(
        _ item: SyncItem, isReadOnly: Bool, isUnavailable: Bool = false, isFailed: Bool = false,
        marks: ItemMarks? = nil
    ) {
        self.item = item
        self.isReadOnly = isReadOnly
        self.isUnavailable = isUnavailable
        self.isFailed = isFailed
        self.marks = marks
    }

    public var itemIdentifier: NSFileProviderItemIdentifier {
        Identifiers.identifier(item.id)
    }

    public var parentItemIdentifier: NSFileProviderItemIdentifier {
        item.parentID.map(Identifiers.identifier) ?? .rootContainer
    }

    /// macOS aborts on an item with an empty name, and that includes the root.
    public var filename: String {
        if item.isRoot { return "root" }
        return Self.showsAsLink(item) ? LinkFile.shownName(item.name) : item.name
    }

    /// A link is one only on the Mac, where an app needs it. The iPhone runs nothing, and keeps
    /// showing the small file that holds it, as it always has.
    static func showsAsLink(_ item: SyncItem) -> Bool {
        #if os(macOS)
        item.isLink
        #else
        false
        #endif
    }

    public var contentType: UTType {
        switch item.kind {
        case .directory:
            return .folder
        case .file:
            if Self.showsAsLink(item) {
                return .symbolicLink
            }
            // `.pkgf` means nothing to the type system, and the extension before it can't say if
            // this was a package. Apple's sample, which sets the same flag, answers `.item`.
            if item.isFlattenedPackage {
                return .item
            }
            let fileExtension = (item.name as NSString).pathExtension
            return UTType(filenameExtension: fileExtension) ?? .data
        }
    }

    public var capabilities: NSFileProviderItemCapabilities {
        let all = allCapabilities
        #if os(macOS)
        // A link has no bytes of its own to give back.
        return item.isFlattenedPackage || item.isLink ? all.subtracting(.allowsEvicting) : all
        #else
        // The iPhone never sends anything, so a package there is only ever a copy of the server's,
        // and the space it takes can always be given back.
        return all
        #endif
    }

    private var allCapabilities: NSFileProviderItemCapabilities {
        if isReadOnly {
            return item.kind == .directory
                ? [.allowsReading, .allowsContentEnumerating, .allowsEvicting]
                : [.allowsReading, .allowsEvicting]
        }
        switch item.kind {
        case .directory:
            // The root is the drive itself, so it can't be renamed or deleted.
            if item.isRoot {
                return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems, .allowsEvicting]
            }
            return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems,
                    .allowsRenaming, .allowsReparenting, .allowsDeleting, .allowsEvicting]
        case .file:
            return [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting,
                    .allowsDeleting, .allowsEvicting]
        }
    }

    /// A pinned folder stays downloaded, and everything inside it inherits that. The iPhone has
    /// no pinning, so everything there is downloaded when it's opened.
    public var contentPolicy: NSFileProviderContentPolicy {
        #if os(macOS)
        item.isPinned ? .downloadEagerlyAndKeepDownloaded : .inherited
        #else
        .inherited
        #endif
    }

    #if !os(macOS)
    // Kept on the iPhone and handed back, as Apple asks. Without them Recents, tags and
    // favourites fall away. The Mac doesn't implement these, so what macOS sees there is unchanged.

    public var lastUsedDate: Date? {
        marks?.lastUsed
    }

    public var tagData: Data? {
        marks?.tags
    }

    public var favoriteRank: NSNumber? {
        marks?.favoriteRank.map { NSNumber(value: $0) }
    }
    #endif

    public var documentSize: NSNumber? {
        item.size.map(NSNumber.init(value:))
    }

    /// The file's own date when its details say, otherwise the server's. On WebDAV the server's is
    /// when the file arrived.
    public var contentModificationDate: Date? {
        item.ownModified ?? item.modified
    }

    /// Only from the file's details. Neither server keeps one of its own.
    public var creationDate: Date? {
        item.created
    }

    #if os(macOS)
    /// Where a link points, which is all a link is.
    public var symlinkTargetPath: String? {
        Self.showsAsLink(item) ? item.linkTarget : nil
    }

    /// What macOS already gave every item before this was said, measured on a mounted drive: files
    /// readable and writable by their owner, and folders openable too. The only thing added is
    /// that a file can be run, so the program inside an app arrives able to start, and nothing
    /// else on the drive changes. The iPhone runs nothing, so it keeps the system's own.
    public var fileSystemFlags: NSFileProviderFileSystemFlags {
        Self.fileSystemFlags(of: item)
    }

    public static func fileSystemFlags(of item: SyncItem) -> NSFileProviderFileSystemFlags {
        switch item.kind {
        case .directory:
            return [.userReadable, .userWritable, .userExecutable]
        case .file:
            return item.isExecutable ? [.userReadable, .userWritable, .userExecutable] : [.userReadable, .userWritable]
        }
    }
    #endif

    public var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(
            contentVersion: ItemVersions.content(of: item),
            metadataVersion: ItemVersions.metadata(of: item, isUnavailable: isUnavailable, isFailed: isFailed))
    }
}

#if os(macOS)
/// Badges are declared in the Mac extension's Info.plist only, so only the Mac shows them.
extension FileProviderItem: NSFileProviderItemDecorating {
    /// Conflict copies stand out in Finder, and so do files that failed or can't be opened offline.
    /// Finder gives apps no way to dim a file, so a badge is the closest thing.
    public var decorations: [NSFileProviderItemDecorationIdentifier]? {
        var found: [NSFileProviderItemDecorationIdentifier] = []
        if item.name.contains(" (conflict from ") {
            found.append(NSFileProviderItemDecorationIdentifier("com.infinitecontext.CloudAccess.conflict"))
        }
        if isUnavailable {
            found.append(NSFileProviderItemDecorationIdentifier("com.infinitecontext.CloudAccess.unavailable"))
        }
        if isFailed {
            found.append(NSFileProviderItemDecorationIdentifier("com.infinitecontext.CloudAccess.failed"))
        }
        return found.isEmpty ? nil : found
    }
}
#endif
