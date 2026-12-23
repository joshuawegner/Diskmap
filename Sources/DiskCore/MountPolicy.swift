import Darwin
import Foundation

/// Decides which directories a scan must not enter so that every byte is counted once.
///
/// macOS splits the startup disk into several APFS volumes that share one pool of space.
/// All of them belong in a scan of "/", but the user-data volume is visible twice: at its
/// real mount point, and through "firmlinks" such as /Users. Mounted disk images, network
/// shares and external drives take no space on this disk, so they're skipped.
struct MountPolicy {
    /// Skipped because something else is mounted there.
    private(set) var foreign: Set<[UInt8]> = []
    /// Skipped because the same content appears elsewhere in the scan.
    private(set) var firmlinked: Set<[UInt8]> = []

    init(root: String) {
        var fs = statfs()
        guard statfs(root, &fs) == 0 else { return }
        let home = Self.volume(Self.string(&fs.f_mntfromname))

        var list: UnsafeMutablePointer<statfs>?
        let n = Int(getmntinfo_r_np(&list, MNT_NOWAIT))
        defer { free(list) }
        guard n > 0, let list else { return }

        // The system volume is mounted a second time during updates; never count that copy.
        var system = statfs()
        var seen: Set<String> = [home]
        if statfs("/", &system) == 0 { seen.insert(Self.volume(Self.string(&system.f_mntfromname))) }
        for i in 0..<n {
            let point = Self.string(&list[i].f_mntonname)
            let source = Self.volume(Self.string(&list[i].f_mntfromname))
            if point == root || point == "/" { continue }
            let sameDisk = source.hasPrefix("/dev/disk") && Self.disk(source) == Self.disk(home)
            // `insert` fails for a second mount of a volume (e.g. a snapshot of the system).
            if sameDisk && seen.insert(source).inserted { continue }
            foreign.insert(Array(point.utf8))
        }

        if root == "/", let table = try? String(contentsOfFile: "/usr/share/firmlinks", encoding: .utf8) {
            for line in table.split(separator: "\n") {
                guard let target = line.split(separator: "\t").last else { continue }
                firmlinked.insert(Array("/System/Volumes/Data/\(target)".utf8))
            }
        }
    }

    private static func string<T>(_ tuple: inout T) -> String {
        withUnsafeBytes(of: &tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// "/dev/disk3s1s1" (a snapshot) -> "/dev/disk3s1"
    static func volume(_ device: String) -> String {
        guard device.hasPrefix("/dev/disk") else { return device }
        let parts = device.dropFirst("/dev/disk".count).split(separator: "s")
        return "/dev/disk" + parts.prefix(2).joined(separator: "s")
    }

    /// "/dev/disk3s1" -> "/dev/disk3"
    static func disk(_ device: String) -> String {
        guard device.hasPrefix("/dev/disk") else { return device }
        return "/dev/disk" + device.dropFirst("/dev/disk".count).prefix { $0 != "s" }
    }
}
