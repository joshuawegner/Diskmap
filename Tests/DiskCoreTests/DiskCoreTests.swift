import XCTest
@testable import DiskCore

final class ScannerTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("diskmap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        chmod(dir.appendingPathComponent("locked").path, 0o755)
        try FileManager.default.removeItem(at: dir)
    }

    private func write(_ path: String, _ bytes: Int) throws {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }).write(to: url)
    }

    private func scan() throws -> FileTree { try XCTUnwrap(Scanner(root: dir.path).run()) }

    private func find(_ tree: FileTree, _ path: String) throws -> NodeID {
        try XCTUnwrap((0..<NodeID(tree.count)).first { tree.path($0) == dir.path + "/" + path }, path)
    }

    private func du(_ path: String) throws -> Int64 {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        p.arguments = ["-sk", path]
        p.standardOutput = pipe
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return try XCTUnwrap(Int64(out.prefix { $0.isNumber })) * 1024
    }

    func testTotalsNamesAndOrderMatchTheDisk() throws {
        try write("a/small.txt", 5_000)
        try write("a/b/big.MP4", 300_000)
        try write("ünï cödé 📁/x.swift", 20_000)
        try write("empty", 0)
        let t = try scan()
        XCTAssertEqual(t.fileCount[0], 4)
        XCTAssertEqual(t.logicalSize[0], 325_000)
        XCTAssertEqual(t.size[0], try du(dir.path))
        XCTAssertEqual(t.children(0).map(t.name), ["a", "ünï cödé 📁", "empty"])
        XCTAssertEqual(t.category(try find(t, "a/b/big.MP4")), .video)
        XCTAssertEqual(t.category(try find(t, "ünï cödé 📁/x.swift")), .code)
        XCTAssertEqual(t.kinds.reduce(0) { $0 + $1.bytes }, t.size[0])
    }

    func testHardLinksCountOnceAndSymlinksAreNotFollowed() throws {
        try write("one", 100_000)
        try FileManager.default.linkItem(at: dir.appendingPathComponent("one"), to: dir.appendingPathComponent("two"))
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("loop").path, withDestinationPath: dir.path)
        let t = try scan()
        XCTAssertEqual(t.fileCount[0], 3)
        XCTAssertEqual(t.size[0], try du(dir.path))
        XCTAssertEqual(t.flags.filter { $0.contains(.sharedDuplicate) }.count, 1)
    }

    func testClonesCountOnceUntilTheyDiverge() throws {
        try write("original", 4_000_000)
        let copy = dir.appendingPathComponent("copy").path
        XCTAssertEqual(clonefile(dir.appendingPathComponent("original").path, copy, 0), 0)
        let t = try scan()
        XCTAssertEqual(t.fileCount[0], 2)
        XCTAssertLessThan(t.size[0], 5_000_000)
        XCTAssertGreaterThanOrEqual(t.size[0], 4_000_000)
    }

    func testSparseFilesUseTheirRealSize() throws {
        let path = dir.appendingPathComponent("disk.raw").path
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data([1])))
        XCTAssertEqual(truncate(path, 1 << 30), 0)
        let t = try scan()
        XCTAssertEqual(t.logicalSize[0], 1 << 30)
        XCTAssertLessThan(t.size[0], 1 << 20)
    }

    func testUnreadableFoldersAreReported() throws {
        try write("locked/secret", 10)
        try write("open", 10)
        chmod(dir.appendingPathComponent("locked").path, 0)
        let t = try scan()
        XCTAssertEqual(t.unreadable.map(t.name), ["locked"])
        XCTAssertEqual(t.fileCount[0], 1)
    }

    func testFolderLargerThanOneKernelBuffer() throws {
        for i in 0..<6000 { FileManager.default.createFile(atPath: dir.appendingPathComponent("file-with-a-longish-name-\(i).log").path, contents: nil) }
        let t = try scan()
        XCTAssertEqual(t.fileCount[0], 6000)
        XCTAssertEqual(Set(t.children(0).map(t.name)).count, 6000)
    }

    func testCancelReturnsNil() {
        let s = Scanner(root: "/usr")
        s.cancel()
        XCTAssertNil(s.run())
    }

    func testTreemapCoversTheCanvasInProportion() throws {
        for (i, n) in [900_000, 500_000, 200_000, 100_000].enumerated() { try write("d\(i)/f.bin", n) }
        for i in 0..<50 { try write("many/\(i).txt", 8_000) }
        let t = try scan()
        let m = Treemap(tree: t, root: 0, width: 900, height: 600, style: TreemapStyle(dark: false, scale: 1))
        XCTAssertNotNil(m.image)
        var area: [NodeID: Int] = [:]
        var blank = 0
        for y in 0..<600 { for x in 0..<900 {
            if let n = m.node(x: x, y: y) { area[n, default: 0] += 1 } else { blank += 1 }
        } }
        XCTAssertLessThan(blank, 5400) // under 1%
        XCTAssertGreaterThan(try XCTUnwrap(area[find(t, "d0/f.bin")]), try XCTUnwrap(area[find(t, "d1/f.bin")]))
        for item in m.items {
            let r = item.rect
            XCTAssert(r.x0 >= 0 && r.y0 >= 0 && r.x1 <= 900 && r.y1 <= 600 && r.width > 0 && r.height > 0)
        }
        // Leaves never overlap.
        let leaves = m.items.filter { $0.role == .leaf }
        XCTAssertEqual(leaves.reduce(0) { $0 + $1.rect.width * $1.rect.height }, leaves.reduce(0) { $0 + area[$1.node, default: 0] })
    }
}

final class MountPolicyTests: XCTestCase {
    func testDeviceParsing() {
        XCTAssertEqual(MountPolicy.volume("/dev/disk3s1s1"), "/dev/disk3s1")
        XCTAssertEqual(MountPolicy.volume("/dev/disk12s5"), "/dev/disk12s5")
        XCTAssertEqual(MountPolicy.disk("/dev/disk12s5"), "/dev/disk12")
    }

    func testStartupDiskSkipsFirmlinksAndOtherDisksButKeepsTheDataVolume() {
        let p = MountPolicy(root: "/")
        XCTAssertTrue(p.firmlinked.contains(Array("/System/Volumes/Data/Users".utf8)))
        XCTAssertFalse(p.foreign.contains(Array("/System/Volumes/Data".utf8)))
        XCTAssertTrue(p.foreign.contains(Array("/dev".utf8)))
    }

    func testByteFormatting() {
        XCTAssertEqual(formatBytes(1), "1 byte")
        XCTAssertEqual(formatBytes(1_500, locale: Locale(identifier: "en_US")), "1.5 KB")
        XCTAssertEqual(formatBytes(999_999, locale: Locale(identifier: "de_DE")), "1,0 MB")
        XCTAssertEqual(formatBytes(342_000_000_000), "342 GB")
    }
}
