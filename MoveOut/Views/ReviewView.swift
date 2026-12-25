import SwiftUI

struct ReviewView: View {
    let viewModel: EraserViewModel

    private func totalSize(_ items: [ResidualItem]) -> String {
        ByteCountFormatter.string(fromByteCount: items.reduce(0) { $0 + $1.sizeBytes }, countStyle: .file)
    }

    private func section<Trailing: View>(
        _ title: String, _ detail: String, items: [ResidualItem], @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                trailing()
                    .font(.callout)
            }
            ResidualListCard(items: items, viewModel: viewModel, selectable: true)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // App Header
            if let fp = viewModel.fingerprint {
                HStack(spacing: 14) {
                    if let icon = viewModel.appIcon {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 48, height: 48)
                    } else {
                        Image(systemName: "app.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(fp.displayName)
                                .font(.title3.weight(.semibold))
                            if let version = fp.version {
                                Text("v\(version)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.secondary.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                        }

                        if let bid = fp.bundleIdentifier {
                            Text(bid)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    Button {
                        viewModel.rescan()
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)

                    Button {
                        viewModel.reset()
                    } label: {
                        Label("Close", systemImage: "xmark.circle.fill")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .help("Cancel and choose another app")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }

            Divider()

            // Bundle ID conflict / signature mismatch warning banner
            if let fp = viewModel.fingerprint, fp.hasBundleIDConflictOrMismatch {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(.red)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fp.duplicateBundleIDPaths.isEmpty
                            ? "This app's identity could not be verified"
                            : "Another copy of this app is installed")
                            .font(.callout.weight(.semibold))
                        Text(fp.duplicateBundleIDPaths.isEmpty
                            ? "Its files are unticked in case they belong to a different app. Check each one before you select it."
                            : "Its files are unticked because the other copy uses them too: \(fp.duplicateBundleIDPaths.joined(separator: ", "))")
                            .font(.callout)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.red.opacity(0.10))

                Divider()
            }

            // Running app warning banner
            if !viewModel.runningProcesses.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(viewModel.appName) is open")
                            .font(.callout.weight(.semibold))
                        Text("Quit it before uninstalling, or it may create its files again.")
                            .font(.callout)
                    }
                    Spacer()
                    if viewModel.isQuittingApp {
                        ProgressView().controlSize(.small)
                    }
                    Button("Quit App") { viewModel.quitRunningApp() }
                        .controlSize(.small)
                        .disabled(viewModel.isBusy)
                    Button("Force Quit...") { viewModel.prompt = .forceQuit }
                        .controlSize(.small)
                        .disabled(viewModel.isBusy)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.orange.opacity(0.12))

                Divider()
            }

            // Main scrollable file list
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if !viewModel.scanLimits.isEmpty {
                        ScanLimitsNotice(viewModel: viewModel)
                    }
                    if viewModel.items.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 36))
                                .foregroundStyle(.secondary)
                            Text("No files found for this app")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 48)
                    } else {
                        // Grouped by the decision to make, not by folder
                        if !viewModel.bulkSelectableItems.isEmpty {
                            section("Belongs to \(viewModel.appName)", "Safe to remove with the app.", items: viewModel.bulkSelectableItems) {
                                if viewModel.selectedUserItems.isEmpty {
                                    Button("Select All") { viewModel.selectBulkItems() }.buttonStyle(.link)
                                } else {
                                    Button("Deselect All") { viewModel.deselectAll() }.buttonStyle(.link)
                                }
                            }
                        }
                        if !viewModel.uncertainItems.isEmpty {
                            section("Might Belong to Another App", "Select only what you recognize.", items: viewModel.uncertainItems) {
                                Text(totalSize(viewModel.uncertainItems))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if !viewModel.systemManualItems.isEmpty {
                            SystemFilesSection(viewModel: viewModel)
                                .padding(.top, 4)
                        }
                    }
                }
                .padding(16)
            }

            Divider()

            // Bottom Action Bar
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(viewModel.selectedUserItems.isEmpty ? "Nothing selected" : "\(viewModel.formattedSelectedSize) selected")
                        .font(.headline.monospacedDigit())
                    Text("\(viewModel.selectedUserItems.count) of \(viewModel.userDeletableItems.count) items")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Group {
                    Button("Delete Permanently...") { viewModel.requestUninstall(.permanentDelete) }
                    Button {
                        viewModel.requestUninstall(.moveToTrash)
                    } label: {
                        Label("Move to Trash", systemImage: "trash")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
                .disabled(viewModel.isBusy || viewModel.selectedUserItems.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }
}
