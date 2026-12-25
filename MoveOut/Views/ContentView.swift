import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var viewModel: EraserViewModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            // Shown on the first screen only; later screens say exactly what could not be checked
            if viewModel.phase == .idle, !viewModel.hasFullDiskAccess {
                HStack(spacing: 10) {
                    Image(systemName: "hand.raised.fill")
                        .foregroundStyle(.orange)
                    Text("Turn on **Full Disk Access** so MoveOut can check every folder, then reopen the app.")
                        .font(.callout)
                    Spacer()
                    Button("Open Settings") {
                        PermissionsChecker.openFullDiskAccessSettings()
                    }
                    .controlSize(.small)
                    Button {
                        viewModel.refreshPermissions()
                    } label: {
                        Label("Check Again", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help("Re-check Full Disk Access permission")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.orange.opacity(0.12))

                Divider()
            }

            // Main Phase Router
            Group {
                switch viewModel.phase {
                case .idle:
                    AppPickerView(
                        isTargeted: isDropTargeted,
                        errorMessage: viewModel.errorMessage,
                        onPick: { viewModel.loadApplication(at: $0) },
                        onBrowse: { viewModel.pickAppFromPanel() }
                    )

                case .scanning(let appName, let isRescan):
                    VStack(spacing: 14) {
                        ProgressView()
                            .controlSize(.large)
                        Text(isRescan ? "Rescanning for \(appName) leftovers..." : "Scanning \(appName)...")
                            .font(.headline)
                        Text("Looking through your Library and system folders")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .review:
                    ReviewView(viewModel: viewModel)

                case .deleting:
                    progress(viewModel.deletionMode == .moveToTrash ? "Moving items to Trash..." : "Permanently deleting items...")

                case .restoring:
                    progress("Putting items back...")

                case .completed:
                    ResultView(viewModel: viewModel)
                }
            }
        }
        .frame(minWidth: 640, minHeight: 520)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            viewModel.refreshPermissions()
            viewModel.refreshRunningProcesses()
        }
        .onReceive(runningAppsChanged) { _ in
            viewModel.refreshRunningProcesses()
        }
        .alert(
            promptTitle,
            isPresented: Binding(get: { viewModel.prompt != nil }, set: { if !$0 { viewModel.prompt = nil } }),
            presenting: viewModel.prompt,
            actions: promptButtons,
            message: promptMessage
        )
    }

    private var runningAppsChanged: some Publisher<Notification, Never> {
        let center = NSWorkspace.shared.notificationCenter
        return center.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .merge(with: center.publisher(for: NSWorkspace.didTerminateApplicationNotification))
            .receive(on: DispatchQueue.main)
    }

    private func progress(_ title: String) -> some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text(title)
                .font(.headline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var promptTitle: String {
        switch viewModel.prompt {
        case .permanentDelete: "Delete Permanently?"
        case .appRunning: "\(viewModel.appName) Is Open"
        case .forceQuit: "Force Quit \(viewModel.appName)?"
        case .message(let title, _): title
        case nil: ""
        }
    }

    @ViewBuilder
    private func promptButtons(_ prompt: EraserViewModel.Prompt) -> some View {
        switch prompt {
        case .permanentDelete:
            Button("Cancel", role: .cancel) {}
            // The action can raise another prompt, so let this alert close first
            Button("Delete Permanently", role: .destructive) { Task { viewModel.executeUninstall() } }
        case .appRunning:
            Button("Quit and Continue") { viewModel.quitRunningApp(thenUninstall: true) }
            Button("Cancel", role: .cancel) {}
        case .forceQuit:
            Button("Cancel", role: .cancel) {}
            Button("Force Quit", role: .destructive) { viewModel.quitRunningApp(force: true) }
        case .message:
            Button("OK", role: .cancel) {}
        }
    }

    private func promptMessage(_ prompt: EraserViewModel.Prompt) -> Text {
        switch prompt {
        case .permanentDelete:
            let count = viewModel.selectedUserItems.count
            return Text("This erases \(count) selected \(count == 1 ? "item" : "items") (\(viewModel.formattedSelectedSize)) without using the Trash. You can't undo this.")
        case .appRunning:
            return Text("It needs to close first, or it may create its files again.")
        case .forceQuit:
            return Text("Any unsaved work in the app will be lost.")
        case .message(_, let detail):
            return Text(detail)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !viewModel.isBusy else { return false }
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let directURL = item as? URL {
                url = directURL
            } else {
                url = nil
            }

            if let url {
                Task { @MainActor in
                    viewModel.loadApplication(at: url)
                }
            }
        }
        return true
    }
}
