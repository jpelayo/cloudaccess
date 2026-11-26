// Apache 2 license - developer@infinitecontext.com

import CloudCore
import Testing

@Suite struct BundleShapeTests {
    /// A folder's contents as paths, for the checks to look into.
    private func check(_ name: String, onDisk: Bool? = nil, holding paths: [String] = []) -> Bool {
        let held = Set(paths)
        return BundleShape.isBundle(named: name, onDisk: onDisk) { relative in
            let wanted = relative.joined(separator: "/")
            return held.contains { $0 == wanted || $0.hasPrefix(wanted + "/") }
        } names: { relative in
            let prefix = relative.joined(separator: "/") + "/"
            return Set(held.compactMap { path -> String? in
                guard path.hasPrefix(prefix) else { return nil }
                return path.dropFirst(prefix.count).split(separator: "/").first.map(String.init)
            })
        }
    }

    @Test func anAppIsABundle() {
        #expect(check("GLmenu.app", holding: ["Contents/Info.plist", "Contents/MacOS/GLmenu"]))
        // Finder shows any folder ending in .app as one, so the name is enough, as Apple says.
        #expect(check("Empty.app"))
    }

    @Test func aFrameworkIsABundle() {
        #expect(check("Kit.framework", holding: ["Versions/A/Kit", "Versions/A/Resources/Info.plist"]))
        // A type this device doesn't know, by its layout alone.
        #expect(check("Kit.unknownframeworktype", holding: ["Versions/A/Resources/Info.plist"]))
        #expect(check("Kit.unknownframeworktype", holding: ["Versions/Current"]))
    }

    @Test func aFolderOfAnUnknownTypeNeedsTheLayout() {
        #expect(!check("Photos.2024", holding: ["one.jpg", "two.jpg"]))
        #expect(!check("Notes.unknownfolderkind", holding: ["Contents/notes.txt"]))
        #expect(check("Plugin.unknownpluginkind", holding: ["Contents/Info.plist"]))
    }

    @Test func aFolderWithNoExtensionIsOnlyABundleToTheDisk() {
        #expect(!check("Contents", holding: ["Info.plist"]))
        #expect(check("Contents", onDisk: true))
    }

    /// The Mac's own answer comes first, both ways.
    @Test func theMacsOwnAnswerComesFirst() {
        #expect(!check("Tool.app", onDisk: false, holding: ["Contents/Info.plist"]))
        #expect(check("Odd folder", onDisk: true))
    }

    /// Only names it was given are looked at, so it can never send anyone to the server.
    @Test func detectionAsksForNamesOnly() {
        var asked: [[String]] = []
        _ = BundleShape.isBundle(named: "Thing.unknownkind") { relative in
            asked.append(relative)
            return false
        } names: { relative in
            asked.append(relative)
            return []
        }
        #expect(asked.allSatisfy { $0.first == "Contents" || $0.first == "Versions" || $0 == ["Info.plist"] })
        // A folder with no extension isn't looked into at all.
        asked = []
        _ = BundleShape.isBundle(named: "Plain") { relative in
            asked.append(relative)
            return false
        } names: { _ in nil }
        #expect(asked.isEmpty)
    }
}
