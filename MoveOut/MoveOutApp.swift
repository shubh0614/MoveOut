import AppKit
import SwiftUI

final class MoveOutAppDelegate: NSObject, NSApplicationDelegate {
    private var pendingURLs: [URL] = []
    var viewModel: EraserViewModel?

    var onOpenURLs: (([URL]) -> Void)? {
        didSet {
            guard let handler = onOpenURLs, !pendingURLs.isEmpty else { return }
            let queued = pendingURLs
            pendingURLs.removeAll()
            handler(queued)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let handler = onOpenURLs {
            handler(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }

    /// Finish deleting or restoring before quitting, so an app is never left half removed.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let viewModel, viewModel.isChangingFiles else { return .terminateNow }
        viewModel.onFilesSettled = { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct MoveOutApp: App {
    @NSApplicationDelegateAdaptor(MoveOutAppDelegate.self) private var appDelegate
    @State private var viewModel = EraserViewModel()

    var body: some Scene {
        WindowGroup("MoveOut") {
            ContentView(viewModel: viewModel)
                .onAppear {
                    appDelegate.viewModel = viewModel
                    appDelegate.onOpenURLs = { urls in
                        guard !viewModel.isBusy else { return }
                        if let appURL = urls.first(where: { $0.pathExtension.lowercased() == "app" }) {
                            viewModel.loadApplication(at: appURL)
                        }
                    }
                }
        }
        .defaultSize(width: 700, height: 580)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Application...") {
                    viewModel.pickAppFromPanel()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(viewModel.isBusy)
            }
            CommandMenu("Uninstall") {
                Button("Rescan") { viewModel.rescan() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(viewModel.isBusy || viewModel.fingerprint == nil)
                Button("Move to Trash") { viewModel.requestUninstall(.moveToTrash) }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(viewModel.isBusy || viewModel.phase != .review || viewModel.selectedUserItems.isEmpty)
                Button("Put Back") { viewModel.putBack() }
                    .disabled(viewModel.isBusy || viewModel.lastReport?.trashedItems.isEmpty ?? true)
                Divider()
                Button("Start Over") { viewModel.reset() }
                    .disabled(viewModel.isBusy || viewModel.phase == .idle)
            }
        }
    }
}
