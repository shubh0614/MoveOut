import Foundation

struct InstalledApp: Identifiable, Sendable {
    let url: URL
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// Immutable snapshot of an application's identity extracted before deletion.
/// Retained in memory after uninstall so "Rescan" works even once the .app bundle is gone.
struct AppFingerprint: Identifiable, Sendable, Equatable {
    let id: UUID
    let appURL: URL
    let bundleIdentifier: String?
    let bundleName: String
    let displayName: String
    let executableName: String?
    let version: String?
    let helperBundleIDs: Set<String>
    let appGroupIDs: Set<String>
    let pkgReceiptIDs: Set<String>
    let isVerifiedAppleApp: Bool
    let duplicateBundleIDPaths: [String]
    let signedIdentifierMismatch: Bool

    var hasBundleIDConflictOrMismatch: Bool {
        !duplicateBundleIDPaths.isEmpty || signedIdentifierMismatch
    }

    init(
        id: UUID = UUID(),
        appURL: URL,
        bundleIdentifier: String?,
        bundleName: String,
        displayName: String,
        executableName: String?,
        version: String?,
        helperBundleIDs: Set<String> = [],
        appGroupIDs: Set<String> = [],
        pkgReceiptIDs: Set<String> = [],
        isVerifiedAppleApp: Bool = false,
        duplicateBundleIDPaths: [String] = [],
        signedIdentifierMismatch: Bool = false
    ) {
        self.id = id
        self.appURL = appURL
        self.bundleIdentifier = bundleIdentifier
        self.bundleName = bundleName
        self.displayName = displayName
        self.executableName = executableName
        self.version = version
        self.helperBundleIDs = helperBundleIDs
        self.appGroupIDs = appGroupIDs
        self.pkgReceiptIDs = pkgReceiptIDs
        self.isVerifiedAppleApp = isVerifiedAppleApp
        self.duplicateBundleIDPaths = duplicateBundleIDPaths
        self.signedIdentifierMismatch = signedIdentifierMismatch
    }

    /// All bundle identifiers associated with this app (main + nested helpers/XPC/login items).
    var allBundleIDs: Set<String> {
        var ids = helperBundleIDs
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            ids.insert(bundleIdentifier)
        }
        return ids
    }

    /// Candidate human-readable names for medium-confidence matching.
    var candidateNames: Set<String> {
        var names: Set<String> = []
        let raw = [bundleName, displayName, executableName].compactMap { $0 }
        for name in raw {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 4 {
                names.insert(trimmed)
            }
        }
        return names
    }
}
