import SwiftUI

/// A bordered list of found files. Shared by the review and result screens.
struct ResidualListCard: View {
    let items: [ResidualItem]
    let viewModel: EraserViewModel
    var selectable = false

    private var isSystem: Bool { items.first?.scope == .systemManual }

    var body: some View {
        // Lazy: an installer can list thousands of files
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                ResidualRowView(
                    item: item,
                    isCopied: viewModel.copiedCommandItemID == item.id,
                    onToggle: selectable ? { viewModel.toggleSelection(for: item.id) } : nil,
                    onReveal: { viewModel.revealInFinder(item.url) },
                    onCopyLaunchctl: item.isLaunchDaemonOrSystemAgent ? { viewModel.copyLaunchctlCommand(for: item) } : nil
                )
                if item.id != items.last?.id {
                    Divider().padding(.leading, 36)
                }
            }
        }
        .background(isSystem ? Color.orange.opacity(0.05) : Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSystem ? Color.orange.opacity(0.25) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

/// System files the user removes in Finder. Shared by the review and result screens.
struct SystemFilesSection: View {
    let viewModel: EraserViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text("Remove in Finder (\(viewModel.systemManualItems.count))")
            } icon: {
                Image(systemName: "lock.shield.fill").foregroundStyle(.orange)
            }
            .font(.headline)

            Text("These need your password, which MoveOut never asks for. Show each one in Finder, press ⌘ Delete, then rescan.")
                .font(.callout)
                .foregroundStyle(.secondary)

            ResidualListCard(items: viewModel.systemManualItems, viewModel: viewModel)
        }
    }
}

/// Says what the scan could not check, so a short list is not mistaken for a clean Mac.
struct ScanLimitsNotice: View {
    let viewModel: EraserViewModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "eye.slash.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("Some places could not be checked")
                    .font(.callout.weight(.semibold))
                ForEach(viewModel.scanLimits, id: \.self) { limit in
                    Text(limit).font(.callout)
                }
            }
            Spacer()
            if !viewModel.unreadableFolders.isEmpty, !viewModel.hasFullDiskAccess {
                Button("Open Settings") { PermissionsChecker.openFullDiskAccessSettings() }
                    .controlSize(.small)
                    .help("Turn on Full Disk Access for MoveOut, then reopen it")
            }
        }
        .padding(12)
        .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct ResidualRowView: View {
    let item: ResidualItem
    let isCopied: Bool
    let onToggle: (() -> Void)?
    let onReveal: () -> Void
    let onCopyLaunchctl: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            if item.scope == .systemManual {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(width: 16)
                    .help("System file: remove it in Finder")
                    .accessibilityLabel("System file")
            } else if let onToggle {
                Toggle(isOn: Binding(get: { item.isSelected }, set: { _ in onToggle() })) {
                    Text("\(item.url.lastPathComponent), \(item.category.rawValue), \(item.formattedSize)")
                }
                .labelsHidden()
                .toggleStyle(.checkbox)
                .accessibilityHint(item.confidence == .high ? "" : item.confidence.badgeHint)
            }

            Image(systemName: item.category.symbolName)
                .foregroundStyle(item.scope == .systemManual ? .orange : .secondary)
                .frame(width: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.url.lastPathComponent)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if item.confidence != .high {
                        Text(item.confidence.rawValue)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(badgeColor.opacity(0.2), in: Capsule())
                            .help("\(item.confidence.badgeHint) (\(item.matchReason))")
                    }
                }

                Text(item.displayPath)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.url.path)
            }

            Spacer(minLength: 8)

            Text(item.formattedSize)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)

            if let onCopyLaunchctl {
                Button(action: onCopyLaunchctl) {
                    Label(isCopied ? "Copied" : "Copy Stop Command", systemImage: isCopied ? "checkmark" : "terminal")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help(isCopied ? "Copied" : "Copy the Terminal command that stops this background item")
            }

            Button(action: onReveal) {
                Label("Show \(item.url.lastPathComponent) in Finder", systemImage: "magnifyingglass.circle")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
    }

    private var badgeColor: Color {
        switch item.confidence {
        case .high: return .green
        case .sharedGroup: return .red
        case .prefixMatch, .nameMatch: return .orange
        case .packageReceipt: return .blue
        }
    }
}
