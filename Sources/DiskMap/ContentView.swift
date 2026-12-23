import DiskCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("showFileTypes") private var showTypes = true

    var body: some View {
        Group {
            if let tree = model.tree {
                results(tree)
            } else if let progress = model.progress {
                ScanningView(progress: progress)
            } else {
                WelcomeView()
            }
        }
        .navigationTitle(model.tree == nil ? "DiskMap" : (model.volume?.name ?? model.target?.lastPathComponent ?? "DiskMap"))
        .toolbar {
            if model.tree != nil {
                ToolbarItemGroup(placement: .navigation) {
                    Button("Choose Disk", systemImage: "chevron.left") { model.goHome() }.help("Choose another disk or folder")
                }
                ToolbarItemGroup {
                    Button("Zoom Out", systemImage: "arrow.up.left.and.arrow.down.right") { model.zoomOut() }
                        .disabled(model.zoom == 0).help("Show the enclosing folder (⌘↑)")
                    Button("Rescan", systemImage: "arrow.clockwise") { model.rescan() }.help("Scan again (⌘R)")
                    Button("File Types", systemImage: "sidebar.right") { showTypes.toggle() }.help("Show or hide file types")
                }
            }
        }
    }

    private func results(_ tree: FileTree) -> some View {
        VStack(spacing: 0) {
            if !model.hasFullDiskAccess { AccessBanner() }
            HSplitView {
                OutlineView(tree: tree)
                    .frame(minWidth: 460, idealWidth: 480, maxWidth: 900, maxHeight: .infinity)
                VStack(spacing: 0) {
                    Breadcrumbs(tree: tree)
                    TreemapView(tree: tree).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minWidth: 320, maxWidth: .infinity)
                .layoutPriority(1)
                if showTypes {
                    FileTypesView(tree: tree).frame(minWidth: 200, idealWidth: 240, maxWidth: 340, maxHeight: .infinity)
                }
            }
            .id(ObjectIdentifier(tree))
            Divider()
            StatusBar(tree: tree, hover: model.hover)
        }
    }
}

// MARK: Start and progress

struct WelcomeView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if !model.hasFullDiskAccess { AccessBanner() }
            Spacer()
            VStack(alignment: .leading, spacing: 12) {
                Text("What do you want to scan?").font(.title2.weight(.semibold))
                ForEach(model.volumes) { VolumeRow(volume: $0) }
                HStack {
                    Button("Home Folder") { model.scan(FileManager.default.homeDirectoryForCurrentUser) }
                    Button("Choose Folder…") { model.chooseFolder() }
                }
                .padding(.top, 4)
            }
            .frame(width: 480)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.hasDirectoryPath else { return false }
            model.scan(url)
            return true
        }
    }
}

struct VolumeRow: View {
    @EnvironmentObject var model: AppModel
    let volume: Volume

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: volume.url.path)).resizable().frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 5) {
                Text(volume.name).fontWeight(.medium)
                ProgressView(value: Double(volume.used), total: Double(volume.total))
                Text("\(formatBytes(volume.used)) used, \(formatBytes(volume.free)) free of \(formatBytes(volume.total))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Scan") { model.scan(volume.url) }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct ScanningView: View {
    @EnvironmentObject var model: AppModel
    let progress: ScanProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Scanning \(model.volume?.name ?? model.target?.lastPathComponent ?? "")…").font(.title2.weight(.semibold))
            if let volume = model.volume, volume.used > 0 {
                ProgressView(value: min(1, Double(progress.bytes) / Double(volume.used)))
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            Text("\(formatBytes(progress.bytes)) in \(progress.files.formatted()) files, \(Int(model.elapsed)) s").monospacedDigit()
            Text(progress.currentPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Button("Stop") { model.stop() }.keyboardShortcut(.cancelAction).padding(.top, 6)
        }
        .frame(width: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AccessBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill").foregroundStyle(.secondary)
            Text("To see every file, turn on DiskMap under Full Disk Access, then reopen the app. Without it, macOS hides some folders and asks about others.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Open Settings") { model.openPrivacySettings() }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.quaternary.opacity(0.6))
    }
}

// MARK: Results

struct Breadcrumbs: View {
    @EnvironmentObject var model: AppModel
    let tree: FileTree

    var body: some View {
        let chain = tree.ancestry(model.zoom)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(chain, id: \.self) { node in
                    if node != chain.first { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                    Button(node == 0 ? (model.volume?.name ?? tree.name(0)) : tree.name(node)) { model.zoom(to: node) }
                        .buttonStyle(.plain)
                        .fontWeight(node == chain.last ? .semibold : .regular)
                }
                Text(formatBytes(tree.size[Int(model.zoom)])).foregroundStyle(.secondary).padding(.leading, 4)
            }
            .padding(.horizontal, 10)
        }
        .frame(height: 28)
    }
}

struct FileTypesView: View {
    @EnvironmentObject var model: AppModel
    private let groups: [Group]
    private let total: Int64

    private struct Group: Identifiable {
        let category: Category
        let bytes: Int64
        let kinds: [(id: UInt16, kind: FileKind)]
        var id: UInt8 { category.rawValue }
    }

    init(tree: FileTree) {
        total = max(1, tree.size[0])
        groups = Category.allCases.map { category in
            let kinds = tree.kinds.enumerated().filter { $0.element.category == category && $0.element.bytes > 0 }
                .map { (id: UInt16($0.offset), kind: $0.element) }
                .sorted { $0.kind.bytes > $1.kind.bytes }
            return Group(category: category, bytes: kinds.reduce(0) { $0 + $1.kind.bytes }, kinds: Array(kinds.prefix(12)))
        }
        .filter { $0.bytes > 0 }
        .sorted { $0.bytes > $1.bytes }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("File types").fontWeight(.semibold)
                Spacer()
                if model.highlight != nil { Button("Show All") { model.highlight = nil }.controlSize(.small) }
            }
            .padding(.horizontal, 12).frame(height: 28)
            List {
                ForEach(groups) { group in
                    DisclosureGroup {
                        ForEach(group.kinds, id: \.id) { entry in
                            row(label(entry.kind), entry.kind.bytes, .kind(entry.id), swatch: nil)
                                .help("\(entry.kind.count.formatted()) files")
                        }
                    } label: {
                        row(group.category.title, group.bytes, .category(group.category), swatch: group.category.color)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private func label(_ kind: FileKind) -> String {
        if !kind.ext.isEmpty { return "." + kind.ext }
        return kind.category == .apps ? "Programs without extension" : "No extension"
    }

    private func row(_ title: String, _ bytes: Int64, _ highlight: Highlight, swatch: Color?) -> some View {
        let active = model.highlight == highlight
        return Button {
            model.highlight = active ? nil : highlight
        } label: {
            HStack(spacing: 6) {
                if let swatch { RoundedRectangle(cornerRadius: 3).fill(swatch).frame(width: 12, height: 12) }
                Text(title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Text(formatBytes(bytes)).foregroundStyle(.secondary).monospacedDigit()
            }
            .fontWeight(active ? .semibold : .regular)
            .padding(.vertical, 2).padding(.horizontal, 4)
            .background(active ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct StatusBar: View {
    @EnvironmentObject var model: AppModel
    let tree: FileTree
    @ObservedObject var hover: HoverState
    @State private var showDetails = false

    var body: some View {
        HStack(spacing: 8) {
            if let node = hover.node ?? model.selection {
                Text(tree.path(node)).lineLimit(1).truncationMode(.middle)
                Text(detail(node)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            } else {
                Text("Click to select, double-click to zoom in, right-click for more.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button { showDetails.toggle() } label: {
                HStack(spacing: 4) {
                    Text("\(formatBytes(tree.size[0])) in \(Int(tree.fileCount[0]).formatted()) files")
                    Image(systemName: "info.circle")
                }
            }
            .buttonStyle(.plain).fixedSize()
            .popover(isPresented: $showDetails, arrowEdge: .top) { ScanDetails(tree: tree) }
        }
        .font(.callout)
        .padding(.horizontal, 12).frame(height: 28)
    }

    private func detail(_ node: NodeID) -> String {
        let i = Int(node)
        var text = formatBytes(tree.size[i])
        // Sparse, compressed and cloud-only files take less room than their length suggests.
        let logical = tree.logicalSize[i]
        if abs(logical - tree.size[i]) > max(1_000_000, logical / 10) { text += " on disk (\(formatBytes(logical)) of content)" }
        if tree.isDirectory(node) { text += ", \(Int(tree.fileCount[i]).formatted()) files" }
        return text
    }
}

struct ScanDetails: View {
    @EnvironmentObject var model: AppModel
    let tree: FileTree

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 4) {
                line("Found in files", formatBytes(tree.size[0]))
                if let v = model.volume {
                    line("Used on this disk", formatBytes(v.used))
                    if v.used > tree.size[0] { line("Not accounted for", formatBytes(v.used - tree.size[0])) }
                    line("Free", formatBytes(v.free))
                }
                line("Scan time", String(format: "%.1f s", locale: .current, model.elapsed))
            }
            if model.volume != nil {
                Text("Space that isn't accounted for is usually Time Machine snapshots, file system overhead and folders macOS keeps private. Exact copies that share storage are counted once.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !tree.unreadable.isEmpty {
                Divider()
                Text(tree.unreadable.count == 1 ? "1 folder couldn't be read" : "\(tree.unreadable.count.formatted()) folders couldn't be read").fontWeight(.medium)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(tree.unreadable, id: \.self) { node in
                            Button(tree.path(node)) { model.selection = node }
                                .buttonStyle(.plain).font(.caption).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(180, CGFloat(tree.unreadable.count) * 18))
            }
        }
        .padding(14).frame(width: 380)
    }

    private func line(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }
}
