import AppKit
import FujiCullCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var bookmarkStore: BookmarkStore?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Essential for SPM executables launched via `swift run`: show in Dock and receive key focus.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.async {
            for window in NSApp.windows {
                window.backgroundColor = CullTheme.nsCanvasBackground
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        bookmarkStore?.releaseAllSecurityScopedResources()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct FujiCullApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = CullingViewModel()

    var body: some Scene {
        WindowGroup("FujiCull") {
            MainContentView(viewModel: viewModel)
                .frame(minWidth: 1180, minHeight: 720)
                .onAppear {
                    appDelegate.bookmarkStore = viewModel.bookmarkStore
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1480, height: 940)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Shoot Folder…") {
                    viewModel.promptAndOpenShootFolder()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Import from SD Card / Folder…") {
                    viewModel.showImportSheet = true
                }
                .keyboardShortcut("i", modifiers: [.command])

                Button("Configure Folders…") {
                    viewModel.showFolderSetupSheet = true
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

                Button("Settings & Preferences…") {
                    viewModel.showSettingsSheet = true
                }
                .keyboardShortcut(",", modifiers: [.command])

                Button(viewModel.isLibraryMode ? "Switch to Culling Workspace" : "Browse Final Photo Library") {
                    viewModel.toggleLibraryMode()
                }
                .keyboardShortcut("l", modifiers: [.command])

                Divider()

                Button("Rescan Shoot Folder") {
                    viewModel.rescanCurrentFolder()
                }
                .keyboardShortcut("r", modifiers: [.command])

                Divider()

                Button("Review & Execute Staged Actions…") {
                    viewModel.openReviewAndExecute()
                }
                .disabled(viewModel.pendingActionCount == 0 || viewModel.currentShootFolder == nil)
            }

            CommandGroup(replacing: .undoRedo) {
                Button("Undo Flag Change") {
                    viewModel.undoLastFlag()
                }
                .disabled(!viewModel.canUndo)

                Button("Redo Flag Change") {
                    viewModel.redoLastFlag()
                }
                .disabled(!viewModel.canRedo)
            }
        }
    }
}
