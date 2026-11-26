// Apache 2 license - developer@infinitecontext.com

import CloudCore
import FakeRemote
import Foundation
import MountKit
import SyncCore
import Testing

/// The permission to run a file, which the program inside an app needs to start.
@Suite struct PermissionTests {
    private let root = SyncItem.rootID

    private struct Drive {
        let server = FakeRemote()
        let store: SyncStore
        let syncer: Syncer
        let mutations: Mutations
        let folder: URL

        init() throws {
            folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("PermissionTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            store = try SyncStore(url: folder.appendingPathComponent("state.sqlite"))
            syncer = Syncer(store: store, backend: server)
            mutations = Mutations(backend: server, store: store, syncer: syncer)
        }

        func local(_ text: String) throws -> URL {
            let url = folder.appendingPathComponent(UUID().uuidString)
            try Data(text.utf8).write(to: url)
            return url
        }

        func base(of id: String) throws -> String? {
            try store.item(id: id).map(ItemVersions.content(of:)).flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    @Test func aNewFileThatCanRunArrivesAbleToRun() async throws {
        for keepsPermissions in [false, true] {
            let drive = try Drive()
            if keepsPermissions { await drive.server.keepPermissions() }
            let saved = try await drive.mutations.create(
                name: "tool", parentID: root, isFolder: false, contents: try drive.local("program"),
                mayAlreadyExist: false, details: FileDetails(isExecutable: true))
            #expect(saved.isExecutable)
            let listed = try await drive.server.item(at: RemotePath("tool")!)
            #expect(listed.isExecutable)
        }
    }

    @Test func anExecutableIsReportedAsOne() async throws {
        let drive = try Drive()
        await drive.server.keepPermissions()
        await drive.server.put(RemotePath("run.sh")!, content: Data("echo".utf8))
        await drive.server.setRunnable(RemotePath("run.sh")!, true)
        await drive.server.put(RemotePath("notes.txt")!, content: Data("text".utf8))
        try await drive.syncer.refresh(folderID: root)

        #expect(try drive.store.child(of: root, named: "run.sh")?.isExecutable == true)
        #expect(try drive.store.child(of: root, named: "notes.txt")?.isExecutable == false)
    }

    /// Someone making a file runnable on the server reaches macOS, which ignores an item whose
    /// version didn't change.
    @Test func aPermissionChangedOnTheServerChangesTheMetadataVersion() async throws {
        let drive = try Drive()
        await drive.server.keepPermissions()
        await drive.server.put(RemotePath("run.sh")!, content: Data("echo".utf8))
        try await drive.syncer.refresh(folderID: root)
        let before = try #require(try drive.store.child(of: root, named: "run.sh"))

        await drive.server.setRunnable(RemotePath("run.sh")!, true)
        try await drive.syncer.refresh(folderID: root)
        let after = try #require(try drive.store.child(of: root, named: "run.sh"))

        #expect(after.isExecutable)
        #expect(ItemVersions.metadata(of: after) != ItemVersions.metadata(of: before))
        #expect(ItemVersions.content(of: after) == ItemVersions.content(of: before))
    }

    /// Everything that can't be run keeps the version macOS already has, so an upgrade sends macOS
    /// no wave of changes.
    @Test func reportingPermissionsChangesNothingElse() {
        let item = SyncItem(
            id: "a", parentID: SyncItem.rootID, name: "a.txt", kind: .file, size: 1, modified: nil,
            version: "v", versionID: "1", generation: 0)
        var runnable = item
        runnable.isExecutable = true
        #expect(ItemVersions.metadata(of: item) != ItemVersions.metadata(of: runnable))
        var folder = item
        folder.kind = .directory
        var runnableFolder = folder
        runnableFolder.isExecutable = true
        #expect(ItemVersions.metadata(of: folder) == ItemVersions.metadata(of: runnableFolder))
    }

    /// On SFTP, editing a file from the Mac never changes its permissions, whatever the Mac's copy says.
    @Test func anEditKeepsTheServersPermission() async throws {
        let drive = try Drive()
        await drive.server.keepPermissions()
        await drive.server.put(RemotePath("tool")!, content: Data("v1".utf8))
        await drive.server.setRunnable(RemotePath("tool")!, true)
        try await drive.syncer.refresh(folderID: root)
        let item = try #require(try drive.store.child(of: root, named: "tool"))

        let outcome = try await drive.mutations.modify(
            id: item.id, baseVersion: try drive.base(of: item.id), newLocation: nil,
            contents: try drive.local("v2"), failOnConflict: false, details: FileDetails(isExecutable: false))

        #expect(outcome.item.isExecutable)
        #expect(try await drive.server.item(at: RemotePath("tool")!).isExecutable)
    }

    @Test func aPermissionOnlyChangeIsNeverSentOverSFTP() async throws {
        let drive = try Drive()
        await drive.server.keepPermissions()
        await drive.server.put(RemotePath("script.sh")!, content: Data("echo".utf8))
        try await drive.syncer.refresh(folderID: root)
        let item = try #require(try drive.store.child(of: root, named: "script.sh"))

        let outcome = try await drive.mutations.setExecutable(
            id: item.id, to: true, baseVersion: try drive.base(of: item.id))

        #expect(!outcome.item.isExecutable)
        #expect(await drive.server.permissionWrites == 0)
        #expect(try await !drive.server.item(at: RemotePath("script.sh")!).isExecutable)
    }

    @Test func aChmodOnWebDAVGoesIntoTheDetails() async throws {
        let drive = try Drive()
        await drive.server.put(RemotePath("script.sh")!, content: Data("echo".utf8))
        try await drive.syncer.refresh(folderID: root)
        let item = try #require(try drive.store.child(of: root, named: "script.sh"))
        let base = try drive.base(of: item.id)

        let outcome = try await drive.mutations.setExecutable(id: item.id, to: true, baseVersion: base)

        #expect(outcome.item.isExecutable)
        #expect(!outcome.shouldFetchContent)
        #expect(await drive.server.permissionWrites == 1)
        #expect(ItemVersions.content(of: outcome.item) == ItemVersions.content(of: item))
    }

    /// Nothing to send when macOS repeats what the server already says, so nothing connects.
    @Test func anUnchangedPermissionStaysLocal() async throws {
        let drive = try Drive()
        await drive.server.put(RemotePath("a.txt")!, content: Data("a".utf8))
        try await drive.syncer.refresh(folderID: root)
        let item = try #require(try drive.store.child(of: root, named: "a.txt"))

        #expect(!Mutations.permissionChangeNeedsServer(id: item.id, isExecutable: false, store: drive.store))
        #expect(Mutations.permissionChangeNeedsServer(id: item.id, isExecutable: true, store: drive.store))
        _ = try await drive.mutations.setExecutable(id: item.id, to: false, baseVersion: try drive.base(of: item.id))
        #expect(await drive.server.permissionWrites == 0)
    }

    /// A peer saved since macOS last looked: what this Mac saw doesn't describe that version.
    @Test func aPermissionChangeOnAPeersNewerVersionWaits() async throws {
        let drive = try Drive()
        await drive.server.put(RemotePath("a.sh")!, content: Data("a".utf8))
        try await drive.syncer.refresh(folderID: root)
        let item = try #require(try drive.store.child(of: root, named: "a.sh"))
        let base = try drive.base(of: item.id)
        await drive.server.put(RemotePath("a.sh")!, content: Data("peer".utf8))

        let outcome = try await drive.mutations.setExecutable(id: item.id, to: true, baseVersion: base)

        #expect(!outcome.item.isExecutable)
        #expect(await drive.server.permissionWrites == 0)
        #expect(try drive.store.failures().isEmpty)
    }
}
