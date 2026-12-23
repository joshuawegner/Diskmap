import AppKit
import DiskCore
import SwiftUI

@main
struct DiskMapApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("DiskMap", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 560)
                .onAppear {
                    // `DiskMap --scan <folder>` starts straight away.
                    let args = CommandLine.arguments
                    if let i = args.firstIndex(of: "--scan"), i + 1 < args.count, model.tree == nil {
                        model.scan(URL(fileURLWithPath: args[i + 1]))
                    }
                }
        }
        .defaultSize(width: 1360, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Scan Folder…") { model.chooseFolder() }.keyboardShortcut("o")
                Button("Rescan") { model.rescan() }.keyboardShortcut("r").disabled(model.tree == nil)
                Divider()
                Button("Reveal in Finder") { model.reveal(model.selection) }
                    .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.selection == nil)
            }
            CommandGroup(before: .sidebar) {
                Button("Zoom to Selection") { model.zoomToSelection() }
                    .keyboardShortcut(.downArrow).disabled(model.selection == nil)
                Button("Zoom Out") { model.zoomOut() }
                    .keyboardShortcut(.upArrow).disabled(model.zoom == 0)
                Divider()
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
