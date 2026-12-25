import SwiftUI

struct ResultView: View {
    @Bindable var viewModel: EraserViewModel

    private var allClean: Bool {
        viewModel.items.isEmpty && viewModel.scanLimits.isEmpty
    }

    private var title: String {
        let count = viewModel.items.count
        if count > 0 { return "\(count) \(count == 1 ? "Item" : "Items") Left" }
        if !allClean { return "Nothing Else Found, but the Check Was Limited" }
        return viewModel.hasRescannedAfterDelete ? "Checked Again: No Leftovers Found" : "No Leftovers Found"
    }

    private func summary(_ report: UninstallReport) -> String {
        let count = report.deletedItems.count
        let items = "\(count) \(count == 1 ? "item" : "items")"
        return report.deletionMode == .moveToTrash
            ? "\(items) moved to Trash (\(report.formattedSizeRemoved)). Empty the Trash to free the space."
            : "\(items) permanently deleted (\(report.formattedSizeRemoved) freed)."
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Status Summary
            HStack(spacing: 14) {
                Image(systemName: allClean ? "checkmark.seal.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(allClean ? .green : .orange)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                    if let report = viewModel.lastReport {
                        Text(summary(report))
                            .font(.callout)
                    }
                }

                Spacer()

                if viewModel.lastReport?.trashedItems.isEmpty == false {
                    Button("Put Back") { viewModel.putBack() }
                        .help("Move these items out of the Trash, back to where they were")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(allClean ? Color.green.opacity(0.08) : Color.orange.opacity(0.08))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !viewModel.scanLimits.isEmpty {
                        ScanLimitsNotice(viewModel: viewModel)
                    }

                    // Background items that were stopped
                    if let report = viewModel.lastReport, !report.unloadedLaunchAgents.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "bolt.slash.fill")
                                .foregroundStyle(.blue)
                            Text("Stopped background items: \(report.unloadedLaunchAgents.joined(separator: ", "))")
                                .font(.callout)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.blue.opacity(0.07))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    // Failed deletions (if any)
                    if let report = viewModel.lastReport, !report.failedItems.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Could Not Remove (\(report.failedItems.count))")
                                .font(.callout.weight(.semibold))
                            Text(viewModel.hasFullDiskAccess
                                ? "Close anything using these files and try again, or remove them in Finder."
                                : "Turn on Full Disk Access in System Settings and reopen MoveOut, or remove them in Finder.")
                                .font(.callout)
                                .foregroundStyle(.secondary)

                            VStack(spacing: 0) {
                                ForEach(report.failedItems, id: \.item.id) { entry in
                                    HStack(spacing: 10) {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.red)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.item.displayPath)
                                                .font(.callout)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Text(entry.errorMessage)
                                                .font(.callout)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button {
                                            viewModel.revealInFinder(entry.item.url)
                                        } label: {
                                            Label("Show \(entry.item.url.lastPathComponent) in Finder", systemImage: "magnifyingglass.circle")
                                                .labelStyle(.iconOnly)
                                        }
                                        .buttonStyle(.borderless)
                                        .help("Show in Finder")
                                    }
                                    .padding(8)
                                    if entry.item.id != report.failedItems.last?.item.id {
                                        Divider()
                                    }
                                }
                            }
                            .background(Color.red.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.red.opacity(0.25), lineWidth: 1)
                            )
                        }
                    }

                    if !viewModel.systemManualItems.isEmpty {
                        SystemFilesSection(viewModel: viewModel)
                    }

                    // Files left unticked earlier, or created again since
                    if !viewModel.userDeletableItems.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Files You Can Still Remove (\(viewModel.userDeletableItems.count))")
                                .font(.headline)
                            ResidualListCard(items: viewModel.userDeletableItems, viewModel: viewModel)
                        }
                    }

                    // All-clean confirmation card
                    if allClean {
                        VStack(spacing: 10) {
                            if let icon = viewModel.appIcon {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 48, height: 48)
                                    .opacity(0.45)
                            }
                            if let fp = viewModel.fingerprint {
                                Text("\(fp.displayName) and every file found for it have been removed.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    }
                }
                .padding(18)
            }

            Divider()

            // The main button is the useful next step: finish the job, or move on
            HStack {
                Button {
                    viewModel.rescan()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }

                Spacer()

                if viewModel.userDeletableItems.isEmpty {
                    Button("Uninstall Another App") { viewModel.reset() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Uninstall Another App") { viewModel.reset() }
                    Button("Review & Remove...") { viewModel.reviewRemainingItems() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }
}
