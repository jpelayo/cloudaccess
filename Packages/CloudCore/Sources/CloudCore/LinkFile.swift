// Apache 2 license - developer@infinitecontext.com

import Foundation

/// How a symbolic link is kept on a server: a small file named `name.rclonelink` holding the
/// link's target, as rclone's own `--links` keeps one. Every framework inside an app has links, so
/// without them an app arrives broken. The engine reads one only when it's small text and no file
/// of the link's own name is beside it.
///
/// A link has two names, as a flattened package does: the server's ends in `.rclonelink`, and the
/// Mac's disk shows it without. Everything that changes the server uses the first.
public enum LinkFile {
    public static let suffix = ".rclonelink"
    /// The longest target kept, as the engine reads it.
    public static let longestTarget = 1024

    public static func isLinkName(_ name: String) -> Bool {
        name.hasSuffix(suffix) && name.count > suffix.count
    }

    /// The name on the Mac's disk.
    public static func shownName(_ name: String) -> String {
        isLinkName(name) ? String(name.dropLast(suffix.count)) : name
    }

    /// The name on the server, for a link macOS calls `name`.
    public static func serverName(_ name: String) -> String {
        name + suffix
    }

    /// What a link's file holds, or nil for a target the engine wouldn't read back as one.
    public static func contents(of target: String) -> Data? {
        let data = Data(target.utf8)
        guard !data.isEmpty, data.count <= longestTarget, !target.contains(where: { "\0\n\r".contains($0) }) else {
            return nil
        }
        return data
    }
}
