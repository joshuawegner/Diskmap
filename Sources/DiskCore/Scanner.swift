import CBulkScan
import Foundation

public struct ScanProgress: Sendable {
    public var files = 0
    public var folders = 0
    public var bytes: Int64 = 0
    public var currentPath = ""
    public init() {}
}

/// Walks a directory tree with a pool of threads sharing one stack of pending folders.
public final class Scanner: @unchecked Sendable {
    private struct Work {
        let node: NodeID
        let path: [UInt8]
    }

    private struct FileIdentity: Hashable {
        let dev: Int32
        let inode: UInt64
    }

    private let root: String
    private let policy: MountPolicy
    private let threads: Int

    // Everything below is guarded by `lock`.
    private let lock = NSCondition()
    private let tree: FileTree
    private var pending: [Work]
    private var active = 0
    private var cancelled = false
    private var seenLinks: Set<FileIdentity> = []
    private var seenClones: Set<FileIdentity> = []
    private var stats = ScanProgress()
    private var lastPath: [UInt8] = []

    public init(root: String, threads: Int = ProcessInfo.processInfo.activeProcessorCount * 2) {
        self.root = root
        self.threads = max(1, threads)
        policy = MountPolicy(root: root)
        tree = FileTree(rootPath: root)
        pending = [Work(node: 0, path: Array(root.utf8))]
        bs_disable_dataless_materialization()
    }

    public var progress: ScanProgress {
        lock.lock()
        defer { lock.unlock() }
        var p = stats
        p.currentPath = String(decoding: lastPath, as: UTF8.self)
        return p
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.broadcast()
        lock.unlock()
    }

    /// Blocks until done. Returns nil if cancelled.
    public func run() -> FileTree? {
        let group = DispatchGroup()
        for _ in 0..<threads {
            group.enter()
            let t = Thread { [self] in
                work()
                group.leave()
            }
            t.qualityOfService = .userInitiated
            t.start()
        }
        group.wait()
        if cancelled { return nil }
        tree.finalize()
        return tree
    }

    private func work() {
        var dir = bs_dir()
        bs_init(&dir)
        defer { bs_free(&dir) }
        var flags: [NodeFlags] = []
        var subfolders: [(offset: Int, path: [UInt8])] = []

        lock.lock()
        defer { lock.unlock() }
        while true {
            while pending.isEmpty && active > 0 && !cancelled { lock.wait() }
            guard !cancelled, let item = pending.popLast() else {
                lock.broadcast()
                return
            }
            active += 1
            lastPath = item.path
            lock.unlock()

            let error = (item.path + [0]).withUnsafeBufferPointer { p in
                p.withMemoryRebound(to: CChar.self) { bs_read(&dir, $0.baseAddress!) }
            }
            let n = dir.count
            flags.removeAll(keepingCapacity: true)
            subfolders.removeAll(keepingCapacity: true)
            var files = 0
            for i in 0..<n {
                let e = dir.entries[i]
                var f: NodeFlags = e.exec != 0 ? .executable : []
                if Int(e.type) == BS_DIR {
                    f = .directory
                    var path = item.path
                    if path.last != UInt8(ascii: "/") { path.append(UInt8(ascii: "/")) }
                    let name = UnsafeRawPointer(dir.names + Int(e.name_off))
                    path.append(contentsOf: UnsafeRawBufferPointer(start: name, count: Int(e.name_len)))
                    if policy.foreign.contains(path) {
                        f.insert(.otherVolume)
                    } else if !policy.firmlinked.contains(path) {
                        subfolders.append((i, path))
                    }
                } else {
                    files += 1
                    if Int(e.type) == BS_SYMLINK { f.insert(.symlink) }
                }
                flags.append(f)
            }

            lock.lock()
            let first = tree.count
            let namesBase = tree.names.count
            if n > 0 {
                tree.names.append(contentsOf: UnsafeRawBufferPointer(start: dir.names, count: dir.names_len))
                for i in 0..<n {
                    let e = dir.entries[i]
                    let isFile = !flags[i].contains(.directory)
                    // Hard links, and clones made by Finder copies or by macOS itself, share one
                    // set of blocks, so only the first one found gets the bytes.
                    let duplicate = isFile
                        && ((e.nlink > 1 && !seenLinks.insert(FileIdentity(dev: e.dev, inode: e.inode)).inserted)
                            || (e.clones > 1 && e.clone_id != 0 && e.alloc > 0
                                && !seenClones.insert(FileIdentity(dev: e.dev, inode: e.clone_id)).inserted))
                    if duplicate { flags[i].insert(.sharedDuplicate) }
                    if isFile && !duplicate { stats.bytes += max(0, e.alloc) }
                    tree.append(e, parent: item.node, namesBase: namesBase, flags: flags[i], duplicate: duplicate)
                }
                tree.firstChild[Int(item.node)] = NodeID(first)
                tree.childCount[Int(item.node)] = Int32(n)
            }
            if error != 0 {
                tree.flags[Int(item.node)].insert(.unreadable)
                tree.unreadable.append(item.node)
            }
            stats.files += files
            stats.folders += 1
            for s in subfolders { pending.append(Work(node: NodeID(first + s.offset), path: s.path)) }
            active -= 1
            if pending.isEmpty ? active == 0 : !subfolders.isEmpty { lock.broadcast() }
        }
    }
}
