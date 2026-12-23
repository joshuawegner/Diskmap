import AppKit
import DiskCore
import SwiftUI

struct TreemapView: NSViewRepresentable {
    @EnvironmentObject var model: AppModel
    let tree: FileTree

    func makeNSView(context: Context) -> TreemapNSView { TreemapNSView(model: model) }

    func updateNSView(_ view: TreemapNSView, context: Context) {
        view.update(tree: tree, zoom: model.zoom, highlight: model.highlight, selection: model.selection)
    }
}

final class TreemapNSView: NSView {
    private struct Request: Equatable {
        var tree: ObjectIdentifier
        var zoom: NodeID
        var highlight: Highlight?
        var width: Int
        var height: Int
        var dark: Bool
        var scale: Double
    }

    private let model: AppModel
    private var tree: FileTree?
    private var zoom: NodeID = 0
    private var highlight: Highlight?
    private var selection: NodeID?

    private var map: Treemap?
    private var wanted: Request?
    private var rendering = false

    private let imageLayer = CALayer()
    private let hoverLayer = CAShapeLayer()
    private let selectionHalo = CAShapeLayer()
    private let selectionLayer = CAShapeLayer()

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        imageLayer.contentsGravity = .resize
        for (shape, color, width) in [(hoverLayer, NSColor.white.withAlphaComponent(0.85), 1.5),
                                      (selectionHalo, NSColor.black, 5.0), (selectionLayer, NSColor.white, 2.5)] {
            shape.fillColor = nil
            shape.strokeColor = color.cgColor
            shape.lineWidth = width
        }
        for l in [imageLayer, hoverLayer, selectionHalo, selectionLayer] {
            l.actions = ["contents": NSNull(), "path": NSNull(), "bounds": NSNull(), "position": NSNull()]
            layer?.addSublayer(l)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Treemap. The folder list shows the same information.")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update(tree: FileTree, zoom: NodeID, highlight: Highlight?, selection: NodeID?) {
        self.tree = tree
        self.zoom = zoom
        self.highlight = highlight
        self.selection = selection
        refresh()
        updateOutlines()
    }

    override func layout() {
        super.layout()
        imageLayer.frame = bounds
        refresh()
        updateOutlines()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refresh()
    }

    // MARK: Rendering

    /// Renders off the main thread, one at a time, always ending on the latest request.
    private func refresh() {
        guard let tree, let window, bounds.width >= 1, bounds.height >= 1 else { return }
        let scale = window.backingScaleFactor
        let request = Request(tree: ObjectIdentifier(tree), zoom: zoom, highlight: highlight,
                              width: Int(bounds.width * scale), height: Int(bounds.height * scale),
                              dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, scale: scale)
        guard request != wanted else { return }
        wanted = request
        if !rendering { render(request, tree) }
    }

    private func render(_ r: Request, _ tree: FileTree) {
        rendering = true
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let map = Treemap(tree: tree, root: r.zoom, width: r.width, height: r.height,
                              style: TreemapStyle(dark: r.dark, scale: r.scale), highlight: r.highlight)
            DispatchQueue.main.async { self?.finished(map, for: r) }
        }
    }

    private func finished(_ map: Treemap, for r: Request) {
        rendering = false
        guard let wanted, let tree, wanted != r else { return show(map) }
        // Mid-resize, a slightly stale image of the same tree beats a frozen one.
        if wanted.tree == r.tree && wanted.zoom == r.zoom { show(map) }
        render(wanted, tree)
    }

    private func show(_ map: Treemap) {
        self.map = map
        imageLayer.contents = map.image
        hoverLayer.path = nil
        updateOutlines()
    }

    private func updateOutlines() {
        var path: CGPath?
        if let selection, selection != zoom { path = outline(selection, inset: 1) }
        selectionHalo.path = path
        selectionLayer.path = path
    }

    private func outline(_ node: NodeID, inset: CGFloat) -> CGPath? {
        guard let map, let r = map.rect(of: node) else { return nil }
        let sx = bounds.width / CGFloat(map.width), sy = bounds.height / CGFloat(map.height)
        let rect = CGRect(x: CGFloat(r.x0) * sx, y: CGFloat(r.y0) * sy, width: CGFloat(r.width) * sx, height: CGFloat(r.height) * sy)
        // Tiny files still need a visible marker.
        let grow = CGRect(x: min(rect.minX, rect.midX - 3), y: min(rect.minY, rect.midY - 3), width: max(rect.width, 6), height: max(rect.height, 6))
        return CGPath(rect: grow.insetBy(dx: min(inset, grow.width / 4), dy: min(inset, grow.height / 4)), transform: nil)
    }

    // MARK: Mouse

    private func node(at event: NSEvent) -> NodeID? {
        guard let map, bounds.width > 0, bounds.height > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        return map.node(x: Int(p.x / bounds.width * CGFloat(map.width)), y: Int(p.y / bounds.height * CGFloat(map.height)))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let n = node(at: event)
        guard n != model.hover.node else { return }
        model.hover.node = n
        hoverLayer.path = n.flatMap { outline($0, inset: 0.75) }
    }

    override func mouseExited(with event: NSEvent) {
        model.hover.node = nil
        hoverLayer.path = nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let tree, let n = node(at: event) else { return }
        if event.clickCount == 2 {
            // Into the titled folder under the pointer, or failing that one level towards the file.
            if let folder = map?.framedFolder(containing: n), folder != zoom {
                model.zoom(to: folder)
            } else if let step = tree.ancestry(n).first(where: { $0 > zoom && tree.contains(zoom, $0) }), tree.isDirectory(step) {
                model.zoom(to: step)
            }
        } else {
            model.selection = n
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let n = node(at: event) else { return nil }
        model.selection = n
        return model.contextMenu(for: n)
    }
}
