import CoreGraphics
import CoreText
import Foundation

public enum Highlight: Hashable, Sendable {
    case category(Category)
    case kind(UInt16)
}

public struct PixelRect: Equatable, Sendable {
    public var x0, y0, x1, y1: Int
    public var width: Int { x1 - x0 }
    public var height: Int { y1 - y0 }
}

public struct TreemapStyle: Sendable {
    public var dark: Bool
    /// Pixels per point.
    public var scale: Double
    public init(dark: Bool, scale: Double) {
        self.dark = dark
        self.scale = scale
    }

    /// Categorical colours in `Category` order; "other" is a neutral.
    public static let light: [UInt32] = [0x257de0, 0xf47230, 0x00b894, 0xf2a600, 0xee7fac, 0x008a17, 0x6a4ce2, 0xec4647, 0x9a9a9a]
    public static let darkColors: [UInt32] = [0x338ced, 0xe76624, 0x00a888, 0xd28e05, 0xe24d8b, 0x0aac23, 0x9887ef, 0xeb6263, 0x7c7c7c]

    public func color(_ c: Category) -> UInt32 { (dark ? Self.darkColors : Self.light)[Int(c.rawValue)] }
    var background: UInt32 { dark ? 0x191919 : 0xffffff }
    var muted: UInt32 { dark ? 0x333333 : 0xd9d9d9 }
    var backdrop: UInt32 { dark ? 0x4a4a4a : 0x8a8a8a }
    var headerText: UInt32 { dark ? 0xefefef : 0x191919 }
    /// Nested folders alternate slightly so their edges stay visible.
    func frame(depth: Int) -> UInt32 {
        let steps: [UInt32] = dark ? [0x3a3a3a, 0x2c2c2c] : [0xd6d6d6, 0xe8e8e8]
        return steps[depth % 2]
    }
}

/// A squarified treemap whose files are shaded as "cushions" (van Wijk & van de Wetering),
/// so nested structure stays visible without drawing borders.
public final class Treemap: @unchecked Sendable {
    public enum Role: Sendable { case frame, folder, leaf }

    public struct Item: Sendable {
        public let node: NodeID
        public let rect: PixelRect
        public let role: Role
        let depth: Int32
        let ridge: SIMD4<Float> // x², y², x, y coefficients
    }

    public let root: NodeID
    public let width: Int
    public let height: Int
    /// Parents before children.
    public private(set) var items: [Item] = []
    public private(set) var image: CGImage?
    /// The node drawn at each pixel, or -1.
    private var owner: [NodeID] = []

    private let tree: FileTree
    private let style: TreemapStyle
    private let header: Double
    private let padding: Double
    private static let maxFrameDepth = 4

    public init(tree: FileTree, root: NodeID, width: Int, height: Int, style: TreemapStyle, highlight: Highlight? = nil) {
        self.tree = tree
        self.root = root
        self.width = max(1, width)
        self.height = max(1, height)
        self.style = style
        header = (15 * style.scale).rounded()
        padding = (2 * style.scale).rounded()
        if tree.isDirectory(root) {
            layout(root, x: 0, y: 0, w: Double(self.width), h: Double(self.height), ridge: .zero, bump: 0.36, depth: 0, framed: true)
        } else {
            add(root, PixelRect(x0: 0, y0: 0, x1: self.width, y1: self.height), .leaf, 0, .zero, 0.36)
        }
        render(highlight)
    }

    public func node(x: Int, y: Int) -> NodeID? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let n = owner[y * width + x]
        return n < 0 ? nil : n
    }

    public func rect(of node: NodeID) -> PixelRect? {
        if node == root { return PixelRect(x0: 0, y0: 0, x1: width, y1: height) }
        return items.first { $0.node == node }?.rect
    }

    /// The innermost folder drawn with a title bar that contains `node`.
    public func framedFolder(containing node: NodeID) -> NodeID? {
        var frames: Set<NodeID> = []
        for i in items where i.role == .frame { frames.insert(i.node) }
        var cur = node
        while cur > root {
            if frames.contains(cur) { return cur }
            cur = tree.parent[Int(cur)]
        }
        return nil
    }

    // MARK: Layout

    private func add(_ node: NodeID, _ r: PixelRect, _ role: Role, _ depth: Int, _ ridge: SIMD4<Float>, _ bump: Float) {
        items.append(Item(node: node, rect: r, role: role, depth: Int32(depth),
                          ridge: role == .leaf ? Self.raise(ridge, r, bump) : ridge))
    }

    private static func raise(_ s: SIMD4<Float>, _ r: PixelRect, _ h: Float) -> SIMD4<Float> {
        let wx = 4 * h / Float(r.width), wy = 4 * h / Float(r.height)
        return s + SIMD4(-wx, -wy, wx * Float(r.x0 + r.x1), wy * Float(r.y0 + r.y1))
    }

    /// Fills the rectangle with the children of `dir`, in rows kept as square as possible.
    private func layout(_ dir: NodeID, x: Double, y: Double, w: Double, h: Double,
                        ridge: SIMD4<Float>, bump: Float, depth: Int, framed: Bool) {
        let children = tree.children(dir)
        let total = Double(tree.size[Int(dir)])
        guard total > 0, w >= 1, h >= 1 else { return }
        let areaPerByte = w * h / total
        var x = x, y = y, w = w, h = h
        var i = children.startIndex
        while i < children.endIndex, w > 0.5, h > 0.5 {
            let side = min(w, h)
            let largest = Double(tree.size[Int(children[i])]) * areaPerByte
            guard largest > 0 else { return }
            var sum = 0.0
            var worst = Double.infinity
            var end = i
            while end < children.endIndex {
                let area = Double(tree.size[Int(children[end])]) * areaPerByte
                guard area > 0 else { break }
                let s = sum + area
                let ratio = max(side * side * largest / (s * s), s * s / (side * side * area))
                if ratio > worst { break }
                worst = ratio
                sum = s
                end += 1
            }
            let thickness = sum / side
            var offset = 0.0
            for c in children[i..<end] {
                let length = Double(tree.size[Int(c)]) * areaPerByte / thickness
                if w >= h {
                    place(c, x: x, y: y + offset, w: thickness, h: length, ridge: ridge, bump: bump, depth: depth, framed: framed)
                } else {
                    place(c, x: x + offset, y: y, w: length, h: thickness, ridge: ridge, bump: bump, depth: depth, framed: framed)
                }
                offset += length
            }
            if w >= h { x += thickness; w -= thickness } else { y += thickness; h -= thickness }
            i = end
        }
    }

    private func place(_ node: NodeID, x: Double, y: Double, w: Double, h: Double,
                       ridge: SIMD4<Float>, bump: Float, depth: Int, framed: Bool) {
        // Rounding shared edges the same way leaves neither gaps nor overlaps.
        let r = PixelRect(x0: Int(x.rounded()), y0: Int(y.rounded()),
                          x1: min(width, Int((x + w).rounded())), y1: min(height, Int((y + h).rounded())))
        guard r.width > 0, r.height > 0 else { return }
        guard tree.isDirectory(node), r.width >= 3, r.height >= 3 else {
            add(node, r, .leaf, depth, ridge, bump)
            return
        }
        if framed, depth < Self.maxFrameDepth, w >= 70 * style.scale, h >= 44 * style.scale {
            add(node, r, .frame, depth, .zero, bump)
            layout(node, x: Double(r.x0) + padding, y: Double(r.y0) + header,
                   w: Double(r.width) - 2 * padding, h: Double(r.height) - header - padding,
                   ridge: .zero, bump: 0.36, depth: depth + 1, framed: true)
        } else {
            add(node, r, .folder, depth, ridge, bump)
            layout(node, x: x, y: y, w: w, h: h, ridge: Self.raise(ridge, r, bump), bump: bump * 0.8,
                   depth: depth + 1, framed: false)
        }
    }

    // MARK: Drawing

    private func render(_ highlight: Highlight?) {
        let w = width, h = height
        owner = [NodeID](repeating: -1, count: w * h)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let data = ctx.data else { return }
        let count = w * h
        nonisolated(unsafe) let pixels = data.bindMemory(to: UInt32.self, capacity: count)
        for i in 0..<count { pixels[i] = style.background }

        let palette: [SIMD3<Float>] = tree.kinds.indices.map { id in
            let c = tree.kinds[id].category
            let on: Bool = switch highlight {
            case nil: true
            case .category(let want): c == want
            case .kind(let want): id == Int(want)
            }
            return Self.rgb(on ? style.color(c) : style.muted)
        }

        owner.withUnsafeMutableBufferPointer { owner in
            nonisolated(unsafe) let owner = owner
            // Containers overlap each other, so paint them in order; leaves are disjoint.
            // Outermost untitled folders get a backdrop that shows where files are too small to draw.
            for item in items where item.role == .frame || (item.role == .folder && item.ridge == .zero) {
                let color = item.role == .frame ? style.frame(depth: Int(item.depth)) : style.backdrop
                for y in item.rect.y0..<item.rect.y1 {
                    let row = y * w
                    for x in item.rect.x0..<item.rect.x1 {
                        // A one-pixel gutter keeps neighbouring folders apart.
                        let edge = item.role == .frame && (x == item.rect.x1 - 1 || y == item.rect.y1 - 1)
                        pixels[row + x] = edge ? style.background : color
                        owner[row + x] = item.node
                    }
                }
            }
            items.withUnsafeBufferPointer { items in
                nonisolated(unsafe) let items = items
                let chunk = 512
                DispatchQueue.concurrentPerform(iterations: (items.count + chunk - 1) / chunk) { c in
                    for i in (c * chunk)..<min(items.count, (c + 1) * chunk) where items[i].role == .leaf {
                        let kind = self.tree.dominantKind(items[i].node)
                        Self.paint(items[i], palette[Int(kind)], pixels, owner, w)
                    }
                }
            }
        }
        drawLabels(ctx, highlight)
        image = ctx.makeImage()
    }

    private static func rgb(_ hex: UInt32) -> SIMD3<Float> {
        SIMD3(Float(hex >> 16 & 255), Float(hex >> 8 & 255), Float(hex & 255))
    }

    private static func paint(_ item: Item, _ color: SIMD3<Float>, _ pixels: UnsafeMutablePointer<UInt32>,
                              _ owner: UnsafeMutableBufferPointer<NodeID>, _ stride: Int) {
        // Light from the top left; a flat surface gets the exact palette colour.
        let light = SIMD3<Float>(-0.0990, -0.0990, 0.9901)
        let r = item.rect, s = item.ridge
        for y in r.y0..<r.y1 {
            let ny = -(2 * s.y * (Float(y) + 0.5) + s.w)
            let row = y * stride
            for x in r.x0..<r.x1 {
                let nx = -(2 * s.x * (Float(x) + 0.5) + s.z)
                let cosine = (nx * light.x + ny * light.y + light.z) / (nx * nx + ny * ny + 1).squareRoot()
                let shade = min(1.05, 0.48 + 0.55 * max(0, cosine))
                let c = clampColor(color * shade)
                pixels[row + x] = UInt32(c.x) << 16 | UInt32(c.y) << 8 | UInt32(c.z)
                owner[row + x] = item.node
            }
        }
    }

    @inline(__always) private static func clampColor(_ v: SIMD3<Float>) -> SIMD3<Float> {
        v.clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 255))
    }

    private func drawLabels(_ ctx: CGContext, _ highlight: Highlight?) {
        let k = style.scale
        let bold = CTFontCreateUIFontForLanguage(.emphasizedSystem, 10 * k, nil)!
        let regular = CTFontCreateUIFontForLanguage(.system, 10 * k, nil)!
        let headerInk = Self.cgColor(style.headerText)
        let white = Self.cgColor(0xffffff), black = Self.cgColor(0x111111)

        func makeLine(_ text: String, _ font: CTFont, _ ink: CGColor) -> CTLine {
            let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: ink] as CFDictionary
            return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
        }
        /// Draws text, shortened to fit, and returns the width used.
        @discardableResult
        func draw(_ text: String, _ font: CTFont, _ ink: CGColor, x: Double, baseline: Double, width: Double) -> Double {
            let line = makeLine(text, font, ink)
            guard let fitted = CTLineCreateTruncatedLine(line, width, .middle, makeLine("…", font, ink)) else { return 0 }
            ctx.textPosition = CGPoint(x: x, y: Double(height) - baseline)
            CTLineDraw(fitted, ctx)
            return CTLineGetTypographicBounds(fitted, nil, nil, nil)
        }

        for item in items {
            let r = item.rect
            let rw = Double(r.width), rh = Double(r.height)
            switch item.role {
            case .folder: continue
            case .frame:
                // Shorten the name, never the number: a clipped size would be misleading.
                let size = formatBytes(tree.size[Int(item.node)])
                let sizeWidth = CTLineGetTypographicBounds(makeLine(size, regular, headerInk), nil, nil, nil)
                let x = Double(r.x0) + 4 * k, baseline = Double(r.y0) + 11 * k
                let forName = rw - 8 * k - sizeWidth - 5 * k
                if forName >= 30 * k {
                    let used = draw(tree.name(item.node), bold, headerInk, x: x, baseline: baseline, width: forName)
                    draw(size, regular, headerInk, x: x + used + 5 * k, baseline: baseline, width: sizeWidth + 1)
                } else {
                    draw(tree.name(item.node), bold, headerInk, x: x, baseline: baseline, width: rw - 8 * k)
                }
            case .leaf:
                guard rw >= 56 * k, rh >= 18 * k else { continue }
                let category = tree.kinds[Int(tree.dominantKind(item.node))].category
                let kind = tree.dominantKind(item.node)
                let on: Bool = switch highlight {
                case nil: true
                case .category(let want): category == want
                case .kind(let want): kind == want
                }
                let base = Self.rgb(on ? style.color(category) : style.muted) / 255
                let luminance = 0.2126 * pow(base.x, 2.2) + 0.7152 * pow(base.y, 2.2) + 0.0722 * pow(base.z, 2.2)
                let ink = luminance > 0.34 ? black : white
                let x = Double(r.x0) + 5 * k
                draw(tree.name(item.node), regular, ink, x: x, baseline: Double(r.y0) + 13 * k, width: rw - 10 * k)
                if rh >= 32 * k {
                    draw(formatBytes(tree.size[Int(item.node)]), regular, ink, x: x, baseline: Double(r.y0) + 25 * k, width: rw - 10 * k)
                }
            }
        }
    }

    private static func cgColor(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

/// Decimal units, matching Finder.
public func formatBytes(_ bytes: Int64, locale: Locale = .current) -> String {
    let units = ["bytes", "KB", "MB", "GB", "TB", "PB"]
    var value = Double(bytes)
    var unit = 0
    while value >= 999.5, unit < units.count - 1 { value /= 1000; unit += 1 }
    if unit == 0 { return bytes == 1 ? "1 byte" : "\(bytes) bytes" }
    return String(format: value < 9.95 ? "%.1f %@" : "%.0f %@", locale: locale, value, units[unit])
}
