// Apache 2 license - developer@infinitecontext.com

import CloudCore
import FileProvider
import FileProviderShell
import Foundation
import SyncCore
import Testing

#if os(macOS)
/// What macOS is told about permissions: what it already gave every item, plus the one thing an app
/// needs, a file that can be run.
@Suite struct PermissionShellTests {
    private func item(_ kind: RemoteItem.Kind, executable: Bool = false) -> SyncItem {
        SyncItem(
            id: "1", parentID: SyncItem.rootID, name: "x", kind: kind, size: kind == .file ? 1 : nil,
            modified: nil, version: "v", versionID: "1", generation: 0, isExecutable: executable)
    }

    /// Measured on a mounted drive before this was said: files `rw-------`, folders `rwx------`.
    @Test func everythingElseKeepsWhatMacOSAlreadyGaveIt() {
        #expect(FileProviderItem(item(.file), isReadOnly: false).fileSystemFlags == [.userReadable, .userWritable])
        #expect(
            FileProviderItem(item(.directory), isReadOnly: false).fileSystemFlags
                == [.userReadable, .userWritable, .userExecutable])
    }

    @Test func aFileThatCanRunIsShownAsOne() {
        #expect(
            FileProviderItem(item(.file, executable: true), isReadOnly: false).fileSystemFlags
                == [.userReadable, .userWritable, .userExecutable])
    }

    /// A link is shown by its name on the disk, as a link, pointing where its file says.
    @Test func aLinkIsShownAsALink() {
        var link = item(.file)
        link.name = "Current.rclonelink"
        link.linkTarget = "A"
        let shown = FileProviderItem(link, isReadOnly: false)
        #expect(shown.filename == "Current")
        #expect(shown.contentType == .symbolicLink)
        #expect(shown.symlinkTargetPath == "A")
        #expect(!shown.capabilities.contains(.allowsEvicting))
    }

    /// A file that only has the ending, and nothing a link could point at, is a file.
    @Test func aFileWithTheEndingAloneIsAFile() {
        var file = item(.file)
        file.name = "notes.rclonelink"
        let shown = FileProviderItem(file, isReadOnly: false)
        #expect(shown.filename == "notes.rclonelink")
        #expect(shown.contentType != .symbolicLink)
        #expect(shown.symlinkTargetPath == nil)
    }
}
#endif
