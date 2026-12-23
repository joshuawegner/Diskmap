import AppKit
import DiskCore
import SwiftUI

/// The folder list: every folder and file, largest first, loaded only as it's expanded.
struct OutlineView: NSViewRepresentable {
    @EnvironmentObject var model: AppModel
    let tree: FileTree

    func makeCoordinator() -> Coordinator { Coordinator(model: model, tree: tree) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = MenuOutlineView()
        for (id, title, width, minimum) in [("name", "Name", 170.0, 120.0), ("share", "Share of folder", 96, 60),
                                            ("size", "Size", 66, 56), ("files", "Files", 72, 50)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            column.minWidth = minimum
            column.resizingMask = id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            if id == "size" || id == "files" { column.headerCell.alignment = .right }
            outline.addTableColumn(column)
            if id == "name" { outline.outlineTableColumn = column }
        }
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.autoresizesOutlineColumn = false
        outline.rowHeight = 22
        outline.intercellSpacing = NSSize(width: 8, height: 2)
        outline.indentationPerLevel = 14
        outline.style = .fullWidth
        outline.usesAlternatingRowBackgroundColors = true
        outline.autosaveExpandedItems = false
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.target = context.coordinator
        outline.doubleAction = #selector(Coordinator.doubleClicked)
        outline.menuProvider = { [weak model] item in (item as? Item).flatMap { model?.contextMenu(for: $0.node) } }
        context.coordinator.outline = outline
        outline.expandItem(context.coordinator.item(tree.root))

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.show(model.selection)
    }

    /// NSOutlineView tracks rows by object identity, so each node gets one lasting wrapper.
    final class Item: NSObject {
        let node: NodeID
        init(_ node: NodeID) { self.node = node }
    }

    @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private let model: AppModel
        private let tree: FileTree
        private var items: [NodeID: Item] = [:]
        private var syncing = false
        weak var outline: NSOutlineView?

        init(model: AppModel, tree: FileTree) {
            self.model = model
            self.tree = tree
        }

        func item(_ node: NodeID) -> Item {
            if let known = items[node] { return known }
            let new = Item(node)
            items[node] = new
            return new
        }

        func show(_ node: NodeID?) {
            guard let outline else { return }
            let current = (outline.item(atRow: outline.selectedRow) as? Item)?.node
            guard node != current else { return }
            syncing = true
            defer { syncing = false }
            guard let node else { outline.deselectAll(nil); return }
            for ancestor in tree.ancestry(node).dropLast() { outline.expandItem(item(ancestor)) }
            let row = outline.row(forItem: item(node))
            guard row >= 0 else { return }
            outline.selectRowIndexes([row], byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }

        @objc func doubleClicked() {
            guard let outline, let clicked = outline.item(atRow: outline.clickedRow) as? Item else { return }
            model.zoom(to: clicked.node)
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let item = item as? Item else { return 1 }
            return Int(tree.childCount[Int(item.node)])
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let parent = item as? Item else { return self.item(tree.root) }
            let children = tree.children(parent.node)
            return self.item(children[children.startIndex + index])
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            guard let item = item as? Item else { return false }
            return tree.childCount[Int(item.node)] > 0
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let outline else { return }
            model.selection = (outline.item(atRow: outline.selectedRow) as? Item)?.node
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
            guard let column, let node = (item as? Item)?.node else { return nil }
            let i = Int(node)
            switch column.identifier.rawValue {
            case "name":
                let cell = reuse(outlineView, "name", make: NameCell.init)
                cell.configure(tree, node)
                return cell
            case "share":
                let cell = reuse(outlineView, "share", make: ShareCell.init)
                let whole = node == 0 ? tree.size[0] : tree.size[Int(tree.parent[i])]
                cell.fraction = whole > 0 ? Double(tree.size[i]) / Double(whole) : 0
                return cell
            default:
                let isSize = column.identifier.rawValue == "size"
                let cell = reuse(outlineView, "number", make: NumberCell.init)
                cell.label.stringValue = isSize ? formatBytes(tree.size[i])
                    : tree.isDirectory(node) ? tree.fileCount[i].formatted() : ""
                cell.label.textColor = isSize ? .labelColor : .secondaryLabelColor
                return cell
            }
        }

        private func reuse<V: NSView>(_ outline: NSOutlineView, _ id: String, make: () -> V) -> V {
            if let v = outline.makeView(withIdentifier: .init(id), owner: nil) as? V { return v }
            let v = make()
            v.identifier = .init(id)
            return v
        }
    }
}

final class MenuOutlineView: NSOutlineView {
    var menuProvider: ((Any?) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        selectRowIndexes([row], byExtendingSelection: false)
        return menuProvider?(item(atRow: row))
    }
}

private final class NameCell: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingMiddle
        label.usesSingleLineMode = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [icon, label] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor), icon.widthAnchor.constraint(equalToConstant: 18),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor), label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ tree: FileTree, _ node: NodeID) {
        let flags = tree.flags[Int(node)]
        var symbol = "doc.fill", tint = NSColor.secondaryLabelColor, note: String?
        if flags.contains(.unreadable) {
            symbol = "lock.fill"
            note = "macOS didn't allow DiskMap to read all of this folder."
        } else if flags.contains(.otherVolume) {
            symbol = "externaldrive.fill"
            note = "A different disk is mounted here, so it isn't counted."
        } else if node == 0 {
            symbol = tree.rootPath == "/" || tree.rootPath.hasPrefix("/Volumes/") ? "internaldrive.fill" : "folder.fill"
        } else if flags.contains(.directory) {
            symbol = "folder.fill"
        } else {
            tint = tree.category(node).nsColor
            if flags.contains(.symlink) { symbol = "arrowshape.turn.up.right.fill" }
            if flags.contains(.sharedDuplicate) {
                symbol = "link"
                note = "Shares its storage with an identical file already counted elsewhere."
            }
        }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: note)
        icon.contentTintColor = tint
        // Some names really do contain line breaks ("Icon\r").
        label.stringValue = tree.name(node).components(separatedBy: .controlCharacters).joined()
        toolTip = note ?? tree.path(node)
    }
}

private final class NumberCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        label.alignment = .right
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor), label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

private final class ShareCell: NSView {
    var fraction = 0.0 {
        didSet {
            needsDisplay = true
            setAccessibilityLabel(fraction.formatted(.percent.precision(.fractionLength(0))))
        }
    }

    init() { super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let text = (fraction > 0 && fraction < 0.01 ? "<1%" : fraction.formatted(.percent.precision(.fractionLength(0)))) as NSString
        let style: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let size = text.size(withAttributes: style)
        text.draw(at: NSPoint(x: bounds.maxX - size.width, y: bounds.midY - size.height / 2), withAttributes: style)

        let track = NSRect(x: 0, y: bounds.midY - 3, width: max(0, bounds.width - 36), height: 6)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).fill()
        guard fraction > 0 else { return }
        var bar = track
        bar.size.width = max(2, track.width * fraction)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).fill()
    }
}
