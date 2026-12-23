import CBulkScan
import Foundation

public typealias NodeID = Int32

public struct NodeFlags: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let directory = NodeFlags(rawValue: 1)
    public static let symlink = NodeFlags(rawValue: 2)
    public static let executable = NodeFlags(rawValue: 4)
    /// Another hard link or APFS clone of the same data was already counted; this one is 0 bytes.
    public static let sharedDuplicate = NodeFlags(rawValue: 8)
    public static let unreadable = NodeFlags(rawValue: 16)
    /// A different disk is mounted here, so its contents were left out.
    public static let otherVolume = NodeFlags(rawValue: 32)
}

/// The scanned hierarchy as parallel arrays (millions of nodes at ~50 bytes each).
/// The children of a node are contiguous, and always come after their parent.
/// Mutated only by `Scanner`; immutable once published.
public final class FileTree: @unchecked Sendable {
    public let rootPath: String
    public internal(set) var parent: [NodeID] = []
    var firstChild: [NodeID] = []
    public internal(set) var childCount: [Int32] = []
    /// Bytes occupied on disk, including descendants.
    public internal(set) var size: [Int64] = []
    /// Apparent size, including descendants.
    public internal(set) var logicalSize: [Int64] = []
    /// Number of non-directory descendants (1 for a file).
    public internal(set) var fileCount: [Int32] = []
    public internal(set) var flags: [NodeFlags] = []
    /// Index into `kinds`; meaningless for directories.
    public internal(set) var kind: [UInt16] = []
    public internal(set) var kinds: [FileKind] = []
    public internal(set) var unreadable: [NodeID] = []

    var nameOffset: [UInt32] = []
    var nameLength: [UInt16] = []
    var names: [UInt8] = []
    var order: [NodeID] = []

    init(rootPath: String) {
        self.rootPath = rootPath
        let name = Array(rootPath.utf8)
        parent = [-1]
        firstChild = [0]
        childCount = [0]
        size = [0]
        logicalSize = [0]
        fileCount = [0]
        flags = [.directory]
        kind = [0]
        nameOffset = [0]
        nameLength = [UInt16(name.count)]
        names = name
    }

    public var root: NodeID { 0 }
    public var count: Int { parent.count }

    public func isDirectory(_ n: NodeID) -> Bool { flags[Int(n)].contains(.directory) }

    /// Children, largest first.
    public func children(_ n: NodeID) -> ArraySlice<NodeID> {
        let start = Int(firstChild[Int(n)])
        return order[start..<start + Int(childCount[Int(n)])]
    }

    public func name(_ n: NodeID) -> String {
        if n == 0 { return rootPath == "/" ? "/" : (rootPath as NSString).lastPathComponent }
        let start = Int(nameOffset[Int(n)])
        return String(decoding: names[start..<start + Int(nameLength[Int(n)])], as: UTF8.self)
    }

    /// From the root down to and including `n`.
    public func ancestry(_ n: NodeID) -> [NodeID] {
        var chain = [n]
        while let last = chain.last, parent[Int(last)] >= 0 { chain.append(parent[Int(last)]) }
        return chain.reversed()
    }

    public func path(_ n: NodeID) -> String {
        let parts = ancestry(n).dropFirst().map(name)
        if parts.isEmpty { return rootPath }
        return (rootPath == "/" ? "" : rootPath) + "/" + parts.joined(separator: "/")
    }

    public func contains(_ ancestor: NodeID, _ n: NodeID) -> Bool {
        var cur = n
        while cur > ancestor { cur = parent[Int(cur)] }
        return cur == ancestor
    }

    public func category(_ n: NodeID) -> Category { kinds[Int(kind[Int(n)])].category }

    /// The kind of the biggest file inside `n`, used to colour folders too small to subdivide.
    public func dominantKind(_ n: NodeID) -> UInt16 {
        var cur = n
        while isDirectory(cur) {
            guard childCount[Int(cur)] > 0 else { return 0 }
            cur = order[Int(firstChild[Int(cur)])]
        }
        return kind[Int(cur)]
    }

    // MARK: Building

    func append(_ e: bs_entry, parent p: NodeID, namesBase: Int, flags f: NodeFlags, duplicate: Bool) {
        parent.append(p)
        firstChild.append(0)
        childCount.append(0)
        size.append(duplicate ? 0 : max(0, e.alloc))
        logicalSize.append(duplicate ? 0 : max(0, e.logical))
        fileCount.append(f.contains(.directory) ? 0 : 1)
        flags.append(f)
        kind.append(0)
        nameOffset.append(UInt32(namesBase + Int(e.name_off)))
        nameLength.append(e.name_len)
    }

    /// Classifies files, totals directories, and orders children by size.
    func finalize() {
        classify()
        // Children follow parents, so one reverse pass totals everything.
        for i in stride(from: count - 1, to: 0, by: -1) {
            let p = Int(parent[i])
            size[p] += size[i]
            logicalSize[p] += logicalSize[i]
            fileCount[p] += fileCount[i]
        }
        order = Array(0..<NodeID(count))
        let n = count
        let chunk = 1 << 15
        order.withUnsafeMutableBufferPointer { order in
            size.withUnsafeBufferPointer { size in
                firstChild.withUnsafeBufferPointer { first in
                    childCount.withUnsafeBufferPointer { counts in
                        nonisolated(unsafe) let order = order, size = size, first = first, counts = counts
                        DispatchQueue.concurrentPerform(iterations: (n + chunk - 1) / chunk) { c in
                            for i in (c * chunk)..<min(n, (c + 1) * chunk) where counts[i] > 1 {
                                let start = Int(first[i])
                                var slice = UnsafeMutableBufferPointer(rebasing: order[start..<start + Int(counts[i])])
                                slice.sort {
                                    let a = size[Int($0)], b = size[Int($1)]
                                    return a == b ? $0 < $1 : a > b
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func classify() {
        kinds = [FileKind(ext: "", category: .other), FileKind(ext: "", category: .apps)]
        var ids: [ExtensionKey: UInt16] = [:]
        names.withUnsafeBufferPointer { names in
            for i in 0..<count where !flags[i].contains(.directory) {
                let start = Int(nameOffset[i])
                let name = UnsafeBufferPointer(rebasing: names[start..<start + Int(nameLength[i])])
                var id: UInt16 = flags[i].contains(.executable) && !flags[i].contains(.symlink) ? 1 : 0
                if let key = ExtensionKey(name: name) {
                    if let known = ids[key] {
                        id = known
                    } else {
                        let ext = key.string
                        if kinds.count < Int(UInt16.max) {
                            id = UInt16(kinds.count)
                            kinds.append(FileKind(ext: ext, category: Category.byExtension[ext] ?? .other))
                            ids[key] = id
                        }
                    }
                }
                kind[i] = id
                kinds[Int(id)].bytes += size[i]
                kinds[Int(id)].count += 1
            }
        }
    }
}
