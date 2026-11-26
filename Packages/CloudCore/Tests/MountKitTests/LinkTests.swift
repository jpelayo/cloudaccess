// Apache 2 license - developer@infinitecontext.com

import CloudCore
import FakeRemote
import Foundation
import MountKit
import SyncCore
import Testing

/// Symbolic links, which every framework inside an app has, kept as rclone keeps them.
@Suite struct LinkTests {
    private let root = SyncItem.rootID

    private struct Drive {
        let server: FakeRemote
        let store: SyncStore
        let syncer: Syncer
        let mutations: Mutations
        let folder: URL

        init(server: FakeRemote = FakeRemote()) throws {
            self.server = server
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("LinkTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            store = try SyncStore(url: folder.appendingPathComponent("state.sqlite"))
            syncer = Syncer(store: store, backend: server)
            mutations = Mutations(backend: server, store: store, syncer: syncer)
        }

        func linkFile(_ target: String) throws -> URL {
            let url = folder.appendingPathComponent(UUID().uuidString)
            try #require(LinkFile.contents(of: target)).write(to: url)
            return url
        }

        func base(of id: String) throws -> String? {
            try store.item(id: id).map(ItemVersions.content(of:)).flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    @Test func aLinkGoesToTheServerAndComesBack() async throws {
        let drive = try Drive()
        let made = try await drive.mutations.createLink(
            name: "Current", target: "A", parentID: root, contents: try drive.linkFile("A"), mayAlreadyExist: false)

        #expect(made.isLink)
        #expect(made.name == "Current.rclonelink")
        #expect(made.linkTarget == "A")
        let stored = await drive.server.content(at: RemotePath("Current.rclonelink")!)
        #expect(stored == Data("A".utf8))

        // Another Mac on the same server sees the link.
        let peer = try Drive(server: drive.server)
        try await peer.syncer.refresh(folderID: root)
        let seen = try #require(try peer.store.child(of: root, named: "Current.rclonelink"))
        #expect(seen.isLink)
        #expect(seen.linkTarget == "A")
    }

    @Test func aRenamedLinkKeepsItsServerName() async throws {
        let drive = try Drive()
        let made = try await drive.mutations.createLink(
            name: "Current", target: "A", parentID: root, contents: try drive.linkFile("A"), mayAlreadyExist: false)

        let outcome = try await drive.mutations.modify(
            id: made.id, baseVersion: try drive.base(of: made.id), newLocation: (root, "Latest"), contents: nil,
            failOnConflict: false)

        #expect(outcome.item.name == "Latest.rclonelink")
        #expect(outcome.item.isLink)
        #expect(await drive.server.content(at: RemotePath("Latest.rclonelink")!) == Data("A".utf8))
    }

    /// macOS calling a link by its name on the disk isn't a rename.
    @Test func theSameNameOnTheDiskIsNoRename() async throws {
        let drive = try Drive()
        let made = try await drive.mutations.createLink(
            name: "Current", target: "A", parentID: root, contents: try drive.linkFile("A"), mayAlreadyExist: false)
        let outcome = try await drive.mutations.modify(
            id: made.id, baseVersion: try drive.base(of: made.id), newLocation: (root, "Current"), contents: nil,
            failOnConflict: false)
        #expect(outcome.item.name == "Current.rclonelink")
    }

    @Test func aChangedTargetIsSavedAndStaysALink() async throws {
        let drive = try Drive()
        let made = try await drive.mutations.createLink(
            name: "Current", target: "A", parentID: root, contents: try drive.linkFile("A"), mayAlreadyExist: false)

        let outcome = try await drive.mutations.changeLink(
            id: made.id, target: "B", baseVersion: try drive.base(of: made.id), newLocation: nil,
            contents: try drive.linkFile("B"), failOnConflict: false)

        #expect(outcome.item.isLink)
        #expect(outcome.item.linkTarget == "B")
        #expect(await drive.server.content(at: RemotePath("Current.rclonelink")!) == Data("B".utf8))
    }

    /// `Kit` and `Kit.rclonelink` land on one name on the disk.
    @Test func aLinkAndAFileOfItsNameAreTwins() async throws {
        let drive = try Drive()
        await drive.server.put(RemotePath("Kit")!, content: Data("a file".utf8))
        try await drive.syncer.refresh(folderID: root)

        let link = try drive.linkFile("A")
        let taken = try await nameTaken {
            _ = try await drive.mutations.createLink(
                name: "Kit", target: "A", parentID: root, contents: link, mayAlreadyExist: false)
        }
        #expect(taken.holder?.name == "Kit")
        #expect(await drive.server.content(at: RemotePath("Kit.rclonelink")!) == nil)
    }

    /// A file of the link's name on the server wins, so the link shows as the file it is.
    @Test func aFileBesideALinkOfItsNameWins() async throws {
        let drive = try Drive()
        await drive.server.put(RemotePath("Kit.rclonelink")!, content: Data("A".utf8))
        await drive.server.put(RemotePath("Kit")!, content: Data("a file".utf8))
        try await drive.syncer.refresh(folderID: root)
        #expect(try drive.store.child(of: root, named: "Kit.rclonelink")?.isLink == false)
    }

    @Test func onlySmallTextIsALink() {
        #expect(LinkFile.contents(of: "Versions/Current/Kit") != nil)
        #expect(LinkFile.contents(of: "") == nil)
        #expect(LinkFile.contents(of: "two\nlines") == nil)
        #expect(LinkFile.contents(of: String(repeating: "a", count: LinkFile.longestTarget + 1)) == nil)
        #expect(LinkFile.shownName("Current.rclonelink") == "Current")
        #expect(LinkFile.shownName(".rclonelink") == ".rclonelink")
    }
}
