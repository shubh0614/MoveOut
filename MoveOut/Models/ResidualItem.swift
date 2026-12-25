import Foundation

enum ResidualCategory: String, CaseIterable, Identifiable, Sendable {
    case application = "Application"
    case appSupport = "Application Support"
    case caches = "Caches"
    case preferences = "Preferences"
    case containers = "Containers & App Groups"
    case savedState = "Saved State & Web Data"
    case logs = "Logs"
    case launchItems = "Launch Agents & Daemons"
    case systemHelpers = "Privileged Helpers & Extensions"
    case tempFiles = "Temporary & Darwin Cache"
    case pkgFiles = "Installer Package Files"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .application: return "app.fill"
        case .appSupport: return "folder.fill"
        case .caches: return "archivebox.fill"
        case .preferences: return "slider.horizontal.3"
        case .containers: return "shippingbox.fill"
        case .savedState: return "clock.arrow.circlepath"
        case .logs: return "doc.text.fill"
        case .launchItems: return "bolt.circle.fill"
        case .systemHelpers: return "lock.shield.fill"
        case .tempFiles: return "trash.circle.fill"
        case .pkgFiles: return "doc.zipper"
        }
    }
}

enum MatchConfidence: String, Sendable, Comparable {
    case high = "Exact Match"
    case sharedGroup = "May Be Shared"
    case prefixMatch = "Similar ID"
    case nameMatch = "Same Name"
    case packageReceipt = "From Installer"

    private var sortRank: Int {
        switch self {
        case .high: return 4
        case .sharedGroup: return 3
        case .prefixMatch: return 2
        case .packageReceipt: return 1
        case .nameMatch: return 0
        }
    }

    static func < (lhs: MatchConfidence, rhs: MatchConfidence) -> Bool {
        lhs.sortRank < rhs.sortRank
    }

    var badgeHint: String {
        switch self {
        case .high:
            return "Belongs to this app."
        case .sharedGroup:
            return "Other apps from the same developer may use this folder too. Select it only if you are removing all of them."
        case .prefixMatch:
            return "The ID starts the same way. It could belong to a related app, such as a beta version."
        case .nameMatch:
            return "The name matches this app, but the ID is missing. Check that it is the right one."
        case .packageReceipt:
            return "Added by this app's installer. Another app may use it too, so check before deleting it in Finder."
        }
    }
}

enum RemovalScope: Sendable, Equatable {
    /// Can be moved to Trash or permanently deleted directly by MoveOut.
    case userDeletable
    /// Lives in /Library or root-owned location; user deletes via Finder (zero privilege escalation).
    case systemManual
}

struct ResidualItem: Identifiable, Sendable, Equatable {
    let id: UUID
    let url: URL
    let category: ResidualCategory
    let sizeBytes: Int64
    let confidence: MatchConfidence
    let scope: RemovalScope
    let matchReason: String
    let isLaunchDaemonOrSystemAgent: Bool
    var isSelected: Bool

    init(
        id: UUID = UUID(),
        url: URL,
        category: ResidualCategory,
        sizeBytes: Int64,
        confidence: MatchConfidence,
        scope: RemovalScope,
        matchReason: String,
        isSelected: Bool? = nil
    ) {
        self.id = id
        self.url = url
        self.category = category
        self.sizeBytes = sizeBytes
        self.confidence = confidence
        self.scope = scope
        self.matchReason = matchReason
        let canonicalLower = SafetyGuard.canonicalPath(for: url).lowercased()
        self.isLaunchDaemonOrSystemAgent = canonicalLower.hasPrefix("/library/launchdaemons/")
            || canonicalLower.hasPrefix("/library/launchagents/")
        if let isSelected {
            self.isSelected = isSelected
        } else {
            // ONLY auto-select exact high-confidence user-deletable items.
            // Shared App Groups, prefix matches, name matches, and system items are NEVER auto-checked.
            self.isSelected = (scope == .userDeletable && confidence == .high)
        }
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if url.path == home {
            return "~"
        }
        if url.path.hasPrefix(home + "/") {
            return "~" + url.path.dropFirst(home.count)
        }
        return url.path
    }
}

enum DeletionMode: String, CaseIterable, Identifiable, Sendable {
    case moveToTrash = "Move to Trash"
    case permanentDelete = "Delete Permanently"

    var id: String { rawValue }
}

struct ScanResult: Sendable {
    let items: [ResidualItem]
    /// Folders macOS would not let us open, so nothing can be said about their contents.
    let unreadableFolders: [URL]
}

/// Where an item went, so it can be put back.
struct TrashedItem: Sendable {
    let originalURL: URL
    let trashURL: URL
    let reloadLaunchAgent: Bool
}

struct UninstallReport: Sendable {
    let deletedItems: [ResidualItem]
    let failedItems: [(item: ResidualItem, errorMessage: String)]
    let deletionMode: DeletionMode
    let unloadedLaunchAgents: [String]
    let trashedItems: [TrashedItem]

    var totalBytesRemoved: Int64 {
        deletedItems.reduce(0) { $0 + $1.sizeBytes }
    }

    var formattedSizeRemoved: String {
        ByteCountFormatter.string(fromByteCount: totalBytesRemoved, countStyle: .file)
    }
}
