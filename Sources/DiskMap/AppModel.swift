import AppKit
import DiskCore
import SwiftUI

struct Volume: Identifiable {
    let url: URL
    let name: String
    let total: Int64
    let free: Int64
    var id: String { url.path }
    var used: Int64 { total - free }

    init?(_ url: URL) {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        guard let v = try? url.resourceValues(forKeys: keys), let total = v.volumeTotalCapacity, total > 0 else { return nil }
        self.url = url
        name = v.volumeLocalizedName ?? url.lastPathComponent
        self.total = Int64(total)
        free = Int64(v.volumeAvailableCapacity ?? 0)
    }

    static func mounted() -> [Volume] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        return urls.compactMap(Volume.init)
    }
}

/// Kept apart from `AppModel` so moving the mouse only redraws the status bar.
@MainActor final class HoverState: ObservableObject {
    @Published var node: NodeID?
}

@MainActor final class AppModel: ObservableObject {
    @Published private(set) var volumes = Volume.mounted()
    @Published private(set) var tree: FileTree?
    @Published private(set) var progress: ScanProgress?
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var target: URL?
    /// Set when the scan covers a whole volume rather than one folder.
    @Published private(set) var volume: Volume?
    @Published private(set) var hasFullDiskAccess = AppModel.checkFullDiskAccess()

    @Published var selection: NodeID?
    @Published var zoom: NodeID = 0
    @Published var highlight: Highlight?
    let hover = HoverState()

    private var scanner: Scanner?
    private var observers: [NSObjectProtocol] = []

    init() {
        let refresh: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                self?.volumes = Volume.mounted()
                self?.hasFullDiskAccess = AppModel.checkFullDiskAccess()
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main, using: refresh))
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: refresh))
    }

    // MARK: Scanning

    func scan(_ url: URL) {
        scanner?.cancel()
        let path = url.resolvingSymlinksInPath().path
        let scanner = Scanner(root: path)
        self.scanner = scanner
        target = url
        volume = Volume.mounted().first { $0.url.path == path }
        tree = nil
        selection = nil
        zoom = 0
        highlight = nil
        hover.node = nil
        progress = ScanProgress()
        let start = Date()

        Task {
            while self.scanner === scanner, progress != nil {
                progress = scanner.progress
                elapsed = Date().timeIntervalSince(start)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        Task {
            let result = await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: scanner.run()) }
            }
            // A newer scan, or Stop, may have replaced this one meanwhile.
            guard self.scanner === scanner else { return }
            elapsed = Date().timeIntervalSince(start)
            progress = nil
            tree = result
        }
    }

    func stop() {
        scanner?.cancel()
        scanner = nil
        progress = nil
    }

    func rescan() {
        if let target { scan(target) }
    }

    func goHome() {
        stop()
        tree = nil
        volumes = Volume.mounted()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Scan"
        if panel.runModal() == .OK, let url = panel.url { scan(url) }
    }

    // MARK: Navigation

    func zoom(to node: NodeID) {
        guard let tree else { return }
        zoom = tree.isDirectory(node) ? node : max(0, tree.parent[Int(node)])
    }

    func zoomToSelection() {
        if let selection { zoom(to: selection) }
    }

    func zoomOut() {
        if let tree, zoom > 0 { zoom = tree.parent[Int(zoom)] }
    }

    func reveal(_ node: NodeID?) {
        guard let tree, let node else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: tree.path(node))])
    }

    func contextMenu(for node: NodeID) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionItem("Reveal in Finder") { [weak self] in self?.reveal(node) })
        menu.addItem(ActionItem("Copy Path") { [weak self] in
            guard let path = self?.tree?.path(node) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(path, forType: .string)
        })
        menu.addItem(.separator())
        menu.addItem(ActionItem(tree?.isDirectory(node) == true ? "Zoom In" : "Zoom to Enclosing Folder") { [weak self] in self?.zoom(to: node) })
        if zoom > 0 { menu.addItem(ActionItem("Zoom Out") { [weak self] in self?.zoomOut() }) }
        return menu
    }

    // MARK: Full Disk Access

    /// The privacy database is readable only with Full Disk Access, and trying never prompts.
    private static func checkFullDiskAccess() -> Bool {
        let path = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}

final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

extension Category {
    /// The same colours the treemap uses, adapting to light and dark mode.
    var nsColor: NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = TreemapStyle(dark: dark, scale: 1).color(self)
            return NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }

    var color: Color { Color(nsColor: nsColor) }
}

// Foundation and the Objective-C runtime export the same names.
typealias Category = DiskCore.Category
typealias Scanner = DiskCore.Scanner
