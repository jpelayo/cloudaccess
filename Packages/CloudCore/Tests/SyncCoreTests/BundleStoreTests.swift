// Apache 2 license - developer@infinitecontext.com

import CloudCore
import Foundation
import SyncCore
import Testing

/// What this Mac's records say about bundles, with nothing asked of the server.
@Suite struct BundleStoreTests {
    private let root = SyncItem.rootID

    private func makeStore() throws -> SyncStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try SyncStore(url: folder.appendingPathComponent("drive.sqlite"))
    }

    /// Records a folder or file at a path, making the folders above it as needed.
    @discardableResult
    private func record(_ text: String, folder: Bool = false, size: Int64 = 10, in store: SyncStore) throws -> SyncItem {
        var parent = root
        var walked: [String] = []
        let names = text.split(separator: "/").map(String.init)
        for (index, name) in names.enumerated() {
            walked.append(name)
            let isLast = index == names.count - 1
            if let known = try store.child(of: parent, named: name) {
                parent = known.id
                if isLast { return known }
                continue
            }
            let isFolder = !isLast || folder
            let entry = RemoteItem(
                path: RemotePath(walked.joined(separator: "/"))!, kind: isFolder ? .directory : .file,
                size: isFolder ? nil : size, modified: nil, versionID: isFolder ? nil : "1")
            let saved = try store.recordCreated(entry, in: parent)
            if isLast { return saved }
            parent = saved.id
        }
        throw SyncError.itemNotFound(text)
    }

    @Test func aFileInsideAnAppBelongsToTheApp() throws {
        let store = try makeStore()
        let program = try record("Apps/Tool.app/Contents/MacOS/Tool", in: store)
        try record("Apps/Tool.app/Contents/Info.plist", in: store)

        #expect(store.enclosingBundle(of: program.id)?.name == "Tool.app")
        #expect(store.bundlePath(of: program.id) == "/Apps/Tool.app")
    }

    @Test func aBundleInsideABundleBelongsToTheOuterOne() throws {
        let store = try makeStore()
        let helper = try record("Tool.app/Contents/Library/LoginItems/Helper.app/Contents/MacOS/Helper", in: store)
        #expect(store.enclosingBundle(of: helper.id)?.name == "Tool.app")
    }

    @Test func aPlainFolderIsNoBundle() throws {
        let store = try makeStore()
        let file = try record("Notes/2024/plan.txt", in: store)
        #expect(store.enclosingBundle(of: file.id) == nil)
    }

    /// A type this Mac doesn't know is a bundle by its layout, as `CFBundle` reads it.
    @Test func anUnknownTypeIsABundleByItsLayout() throws {
        let store = try makeStore()
        let inside = try record("Thing.cloudaccesstestbundle/Contents/Resources/a.png", in: store)
        #expect(store.enclosingBundle(of: inside.id) == nil)
        try record("Thing.cloudaccesstestbundle/Contents/Info.plist", in: store)
        #expect(store.enclosingBundle(of: inside.id)?.name == "Thing.cloudaccesstestbundle")
    }

    @Test func aFailureInAFileThatNeverArrivedStillFindsItsBundle() throws {
        let store = try makeStore()
        let macOS = try record("Tool.app/Contents/MacOS", folder: true, in: store)
        try store.recordFailure(
            id: SyncFailure.unsentID(name: "Tool", parentID: macOS.id), name: "Tool", message: "refused")
        let failure = try #require(try store.failures().first)
        #expect(store.enclosingBundle(of: failure)?.name == "Tool.app")
        #expect(store.bundlePath(of: failure) == "/Tool.app")
    }

    /// An app with some of its files gone from this Mac won't open offline.
    @Test func aBundleIsEvictedWholeOrNotAtAll() throws {
        let store = try makeStore()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let program = try record("Tool.app/Contents/MacOS/Tool", in: store)
        let plist = try record("Tool.app/Contents/Info.plist", in: store)
        let loose = try record("old.txt", in: store)
        try store.markLocal(id: program.id, size: 10, now: now.addingTimeInterval(-60))
        try store.markLocal(id: plist.id, size: 10, now: now.addingTimeInterval(-7200))
        try store.markLocal(id: loose.id, size: 10, now: now.addingTimeInterval(-7200))

        // The app was opened a minute ago, so none of it is idle, even its old plist.
        #expect(try store.copiesToRemove(idleFor: 3600, sizeLimit: nil, now: now) == [loose.id])
        // Once all of it is idle, it all goes together.
        let later = now.addingTimeInterval(7200)
        #expect(Set(try store.copiesToRemove(idleFor: 3600, sizeLimit: nil, now: later))
            == [program.id, plist.id, loose.id])
        // Over a size limit, the whole app counts, and goes whole.
        let overLimit = try store.copiesToRemove(idleFor: nil, sizeLimit: 15, now: now)
        #expect(overLimit.contains(loose.id))
        #expect(overLimit.contains(program.id) == overLimit.contains(plist.id))
    }

    /// Transfers and finished files carry their bundle, so the app can show one row for it.
    @Test func whatFinishedRemembersItsBundle() throws {
        let store = try makeStore()
        try store.noteFinished(.uploaded, name: "Tool", size: 5, bundle: "Tool.app")
        try store.noteFinished(.uploaded, name: "notes.txt", size: 5)
        let recent = try store.recentActivity()
        #expect(recent.first { $0.name == "Tool" }?.bundle == "Tool.app")
        #expect(recent.first { $0.name == "notes.txt" }?.bundle == nil)

        try store.recordTransfer(
            id: "t", name: "Tool", direction: .upload, done: 1, total: 2, started: Date(), bundle: "Tool.app")
        #expect(try store.liveTransfers().first?.bundle == "Tool.app")
    }

    /// The same bytes are the same link. A target that couldn't be read once mustn't turn a link
    /// into a file, which macOS would take as a delete and a create.
    @Test func aLinkWhoseTargetWasntReadStaysALink() throws {
        let store = try makeStore()
        var link = RemoteItem(
            path: RemotePath("Current.rclonelink")!, kind: .file, size: 1, modified: nil, versionID: "1",
            linkTarget: "A")
        _ = try store.apply(listing: [link], in: root, generation: nil)
        let first = try #require(try store.child(of: root, named: "Current.rclonelink"))
        #expect(first.isLink)

        link.linkTarget = nil
        _ = try store.apply(listing: [link], in: root, generation: nil)
        let second = try #require(try store.child(of: root, named: "Current.rclonelink"))
        #expect(second.id == first.id)
        #expect(second.isLink)

        // New bytes that aren't a link are a file now, under a new identity, as macOS needs.
        link.versionID = "2"
        _ = try store.apply(listing: [link], in: root, generation: nil)
        let third = try #require(try store.child(of: root, named: "Current.rclonelink"))
        #expect(!third.isLink)
        #expect(third.id != first.id)
    }
}
