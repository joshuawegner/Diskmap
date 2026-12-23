// Developer tool: scanbench <folder> [treemap.png] [--dark]
// Times a scan, prints the totals, and optionally saves the treemap.
import DiskCore
import Foundation
import ImageIO

let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--") }
guard let root = args.first else {
    print("usage: scanbench <folder> [treemap.png] [--dark]")
    exit(2)
}
let clock = ContinuousClock()
var tree: FileTree!
let scanner = Scanner(root: root)
let scanTime = clock.measure { tree = scanner.run() }
let p = scanner.progress
print("scan \(scanTime)  files \(p.files)  folders \(p.folders)  nodes \(tree.count)")
print("on disk \(tree.size[0]) (\(formatBytes(tree.size[0])))  apparent \(formatBytes(tree.logicalSize[0]))  unreadable \(tree.unreadable.count)")
for c in tree.children(0).prefix(15) { print("  \(formatBytes(tree.size[Int(c)]))\t\(tree.name(c))") }
for n in tree.unreadable.prefix(5) { print("  unreadable: \(tree.path(n))") }

if args.count > 1 {
    var map: Treemap!
    let style = TreemapStyle(dark: CommandLine.arguments.contains("--dark"), scale: 2)
    let t = clock.measure { map = Treemap(tree: tree, root: 0, width: 2400, height: 1500, style: style) }
    print("treemap \(t)  items \(map.items.count)")
    let url = URL(fileURLWithPath: args[args.startIndex + 1]) as CFURL
    let out = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(out, map.image!, nil)
    CGImageDestinationFinalize(out)
}
