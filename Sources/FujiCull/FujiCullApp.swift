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

    /// Quitting mid-import or mid-execute would leave the job half done, so offer to finish first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard FileOperationActivity.shared.isActive else { return .terminateNow }

        let alert = NSAlert()
        alert.messageText = "FujiCull is still moving or copying photos"
        alert.informativeText = "Quitting now would leave the job half finished."
        alert.addButton(withTitle: "Quit When Finished")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            FileOperationActivity.shared.whenIdle {
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        }
        return .terminateCancel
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
                    viewModel.requestOpenImportWindow()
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

                Button("Refresh Folders & Library") {
                    if NSApp?.keyWindow?.title == "Import from SD Card" {
                        NotificationCenter.default.post(
                            name: Notification.Name("FujiCullRefreshImporterWindow"),
                            object: nil
                        )
                    } else {
                        viewModel.refreshWorkspaceAndLibrary()
                    }
                }
                .keyboardShortcut("r", modifiers: [.command])

                Divider()

                Button("Review & Execute Staged Actions…") {
                    viewModel.openReviewAndExecute()
                }
                .disabled(viewModel.pendingActionCount == 0 || (viewModel.editingRoot == nil && viewModel.currentShootFolder == nil))

                Button("Undo Last Execute…") {
                    viewModel.presentUndoLastExecution()
                }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(!viewModel.canUndoExecution)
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

            CommandGroup(after: .toolbar) {
                Button(viewModel.isMaximizedViewer ? "Restore Window Chrome" : "Maximize Viewer in App") {
                    viewModel.toggleMaximizeViewer()
                }

                Button(viewModel.isSystemFullScreen ? "Exit Full Screen on Mac" : "Full Screen on Mac") {
                    viewModel.toggleSystemFullScreen()
                }
                .keyboardShortcut("f", modifiers: [.command, .control])

                Button("Toggle Bottom Filmstrip") {
                    if viewModel.isLibraryMode {
                        viewModel.libraryViewModel.toggleFilmstrip()
                    } else {
                        viewModel.toggleFilmstrip()
                    }
                }
            }
        }

        // Dedicated freely resizable native macOS Window for the SD Card / Folder Importer
        Window("Import from SD Card", id: MainContentView.importerWindowID) {
            SDCardImportSheet(
                editingRoot: viewModel.editingRoot,
                finalRoot: viewModel.finalRoot,
                dayCutoffHour: viewModel.importDayCutoffHour,
                scrollSpanDays: viewModel.importScrollSpanDays,
                thumbnailWidth: viewModel.importThumbnailWidth,
                renameMode: viewModel.importRenameMode,
                zeroPadNumbers: viewModel.importZeroPadNumbers,
                openRequestCount: viewModel.importWindowRequestCounter,
                appearanceMode: viewModel.appearanceMode,
                imagePipeline: viewModel.imagePipeline,
                onDayCutoffChanged: { viewModel.setImportDayCutoffHour($0) },
                onScrollSpanChanged: { viewModel.setImportScrollSpanDays($0) },
                onThumbnailWidthChanged: { viewModel.setImportThumbnailWidth($0) },
                onWindowSizeChanged: { size in
                    viewModel.bookmarkStore.importWindowSize = size
                },
                onOpenImportedFolder: { importedURL in
                    viewModel.refreshCandidateShootFolders()
                    viewModel.openShootFolder(importedURL)
                },
                onConfigureEditingRoot: {
                    viewModel.showFolderSetupSheet = true
                }
            )
        }
        .windowStyle(.titleBar)
        .defaultSize(
            width: viewModel.bookmarkStore.importWindowSize.width,
            height: viewModel.bookmarkStore.importWindowSize.height
        )
    }
}
