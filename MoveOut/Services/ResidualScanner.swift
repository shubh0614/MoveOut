import Darwin
import Foundation

/// Scans macOS user and system locations for residual files matching an `AppFingerprint`.
/// Works both before deletion and on Rescan after the `.app` bundle has already been removed.
enum ResidualScanner {
    private struct ScanTarget {
        let directory: URL
        let category: ResidualCategory
        let isSystemScope: Bool
        let allowNameMatch: Bool
        let isGroupContainer: Bool
        let isByHostPreferences: Bool
        /// Also look one level down, inside this vendor's folder (e.g. Google/Chrome).
        let searchVendorFolders: Bool

        init(
            directory: URL,
            category: ResidualCategory,
            isSystemScope: Bool,
            allowNameMatch: Bool,
            isGroupContainer: Bool = false,
            isByHostPreferences: Bool = false,
            searchVendorFolders: Bool = false
        ) {
            self.directory = directory
            self.category = category
            self.isSystemScope = isSystemScope
            self.allowNameMatch = allowNameMatch
            self.isGroupContainer = isGroupContainer
            self.isByHostPreferences = isByHostPreferences
            self.searchVendorFolders = searchVendorFolders
        }
    }

    static func scan(fingerprint: AppFingerprint) async -> ScanResult {
        await Task.detached(priority: .userInitiated) {
            performScan(fingerprint: fingerprint)
        }.value
    }

    private static func performScan(fingerprint: AppFingerprint) -> ScanResult {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var discoveredByPath: [String: ResidualItem] = [:]
        var unreadableFolders: [URL] = []

        /// Lists a folder. A missing folder is normal; one we may not open is reported so the UI never claims it is clean.
        func list(_ directory: URL) -> [URL] {
            do {
                return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            } catch CocoaError.fileReadNoSuchFile {
                return []
            } catch {
                unreadableFolders.append(directory)
                return []
            }
        }

        // 1. Include the .app bundle itself if it still exists on disk
        if fm.fileExists(atPath: fingerprint.appURL.path) {
            let scope: RemovalScope = SafetyGuard.requiresManualSystemRemoval(fingerprint.appURL)
                ? .systemManual
                : .userDeletable
            let allowed = (scope == .userDeletable)
                ? SafetyGuard.isSafeToDelete(fingerprint.appURL, allowedAppURL: fingerprint.appURL)
                : SafetyGuard.isSafeToDisplayAppBundle(fingerprint.appURL)

            if allowed {
                let size = calculateSize(of: fingerprint.appURL)
                discoveredByPath[SafetyGuard.canonicalPath(for: fingerprint.appURL)] = ResidualItem(
                    url: fingerprint.appURL,
                    category: .application,
                    sizeBytes: size,
                    confidence: .high,
                    scope: scope,
                    matchReason: "Application bundle"
                )
            }
        }

        // 2. Build comprehensive macOS scan targets
        var targets: [ScanTarget] = [
            // User-level ~/Library locations
            ScanTarget(directory: home.appendingPathComponent("Library/Application Support"), category: .appSupport, isSystemScope: false, allowNameMatch: true, searchVendorFolders: true),
            ScanTarget(directory: home.appendingPathComponent("Library/Caches"), category: .caches, isSystemScope: false, allowNameMatch: true, searchVendorFolders: true),
            ScanTarget(directory: home.appendingPathComponent("Library/Caches/CloudKit"), category: .caches, isSystemScope: false, allowNameMatch: false),
            ScanTarget(directory: home.appendingPathComponent("Library/Preferences"), category: .preferences, isSystemScope: false, allowNameMatch: true),
            ScanTarget(directory: home.appendingPathComponent("Library/Preferences/ByHost"), category: .preferences, isSystemScope: false, allowNameMatch: false, isByHostPreferences: true),
            ScanTarget(directory: home.appendingPathComponent("Library/SyncedPreferences"), category: .preferences, isSystemScope: false, allowNameMatch: false),
            ScanTarget(directory: home.appendingPathComponent("Library/Containers"), category: .containers, isSystemScope: false, allowNameMatch: false),
            ScanTarget(directory: home.appendingPathComponent("Library/Group Containers"), category: .containers, isSystemScope: false, allowNameMatch: false, isGroupContainer: true),
            ScanTarget(directory: home.appendingPathComponent("Library/Application Scripts"), category: .containers, isSystemScope: false, allowNameMatch: false),
            ScanTarget(directory: home.appendingPathComponent("Library/Saved Application State"), category: .savedState, isSystemScope: false, allowNameMatch: false),
            ScanTarget(directory: home.appendingPathComponent("Library/HTTPStorages"), category: .savedState, isSystemScope: false, allowNameMatch: false),
            ScanTarget(directory: home.appendingPathComponent("Library/WebKit"), category: .savedState, isSystemScope: false, allowNameMatch: false),
            ScanTarget(directory: home.appendingPathComponent("Library/Cookies"), category: .savedState, isSystemScope: false, allowNameMatch: false),
            ScanTarget(directory: home.appendingPathComponent("Library/Logs"), category: .logs, isSystemScope: false, allowNameMatch: true, searchVendorFolders: true),
            ScanTarget(directory: home.appendingPathComponent("Library/LaunchAgents"), category: .launchItems, isSystemScope: false, allowNameMatch: false),
            ScanTarget(directory: home.appendingPathComponent("Library/Services"), category: .appSupport, isSystemScope: false, allowNameMatch: true),
            ScanTarget(directory: home.appendingPathComponent("Library/PreferencePanes"), category: .preferences, isSystemScope: false, allowNameMatch: true),

            // System-level /Library locations (read-only scan; manual Finder removal)
            ScanTarget(directory: URL(fileURLWithPath: "/Library/Application Support"), category: .appSupport, isSystemScope: true, allowNameMatch: true, searchVendorFolders: true),
            ScanTarget(directory: URL(fileURLWithPath: "/Library/Caches"), category: .caches, isSystemScope: true, allowNameMatch: true, searchVendorFolders: true),
            ScanTarget(directory: URL(fileURLWithPath: "/Library/Preferences"), category: .preferences, isSystemScope: true, allowNameMatch: false),
            ScanTarget(directory: URL(fileURLWithPath: "/Library/LaunchAgents"), category: .launchItems, isSystemScope: true, allowNameMatch: false),
            ScanTarget(directory: URL(fileURLWithPath: "/Library/LaunchDaemons"), category: .launchItems, isSystemScope: true, allowNameMatch: false),
            ScanTarget(directory: URL(fileURLWithPath: "/Library/PrivilegedHelperTools"), category: .systemHelpers, isSystemScope: true, allowNameMatch: false),
            ScanTarget(directory: URL(fileURLWithPath: "/Library/Logs"), category: .logs, isSystemScope: true, allowNameMatch: true, searchVendorFolders: true),
            ScanTarget(directory: URL(fileURLWithPath: "/Library/PreferencePanes"), category: .preferences, isSystemScope: true, allowNameMatch: true),
            ScanTarget(directory: URL(fileURLWithPath: "/Library/Extensions"), category: .systemHelpers, isSystemScope: true, allowNameMatch: false)
        ]

        // 3. Per-user Darwin Cache & Temp directories (/var/folders/...)
        if let darwinCache = SafetyGuard.darwinDirectoryPath(_CS_DARWIN_USER_CACHE_DIR) {
            targets.append(ScanTarget(directory: URL(fileURLWithPath: darwinCache, isDirectory: true), category: .tempFiles, isSystemScope: false, allowNameMatch: false))
        }
        if let darwinTemp = SafetyGuard.darwinDirectoryPath(_CS_DARWIN_USER_TEMP_DIR) {
            targets.append(ScanTarget(directory: URL(fileURLWithPath: darwinTemp, isDirectory: true), category: .tempFiles, isSystemScope: false, allowNameMatch: false))
        }

        // Precompute validated lowercased matching terms
        let allowAppleNamespace = fingerprint.isVerifiedAppleApp
        let disableAutoSelectForResiduals = fingerprint.hasBundleIDConflictOrMismatch
        let bundleIDs = fingerprint.allBundleIDs
            .filter { SafetyGuard.isValidBundleIdentifier($0, allowAppleNamespace: allowAppleNamespace) }
            .map { $0.lowercased() }
        let appGroups = fingerprint.appGroupIDs
            .filter { SafetyGuard.isValidAppGroupID($0) }
            .map { $0.lowercased() }
        let safeNames = fingerprint.candidateNames
            .map { SafetyGuard.normalizedName($0) }
            .filter { SafetyGuard.isSafeNameForMatching($0) }
        let vendor = vendorName(for: fingerprint.bundleIdentifier)

        // 4. Scan direct children of each target directory, plus the vendor's own subfolder where apps nest data
        for target in targets {
            func addIfMatching(_ entry: URL, insideVendorFolder: Bool) -> Bool {
                let standardized = entry.standardizedFileURL
                let canonical = SafetyGuard.canonicalPath(for: standardized)
                guard discoveredByPath[canonical] == nil else { return true }
                guard let match = matchFilename(
                    standardized.lastPathComponent,
                    bundleIDs: bundleIDs,
                    appGroups: appGroups,
                    safeNames: target.allowNameMatch ? safeNames : [],
                    isGroupContainer: target.isGroupContainer,
                    isByHostPreferences: target.isByHostPreferences,
                    ignoreVersionSuffix: insideVendorFolder
                ) else { return false }

                let scope: RemovalScope = target.isSystemScope || SafetyGuard.requiresManualSystemRemoval(standardized)
                    ? .systemManual
                    : .userDeletable
                let isAllowed = (scope == .userDeletable)
                    ? SafetyGuard.isSafeToDelete(standardized, allowedAppURL: fingerprint.appURL)
                    : SafetyGuard.isSafeToDisplaySystemItem(standardized)
                guard isAllowed else { return false }

                discoveredByPath[canonical] = ResidualItem(
                    url: standardized,
                    category: target.category,
                    sizeBytes: calculateSize(of: standardized),
                    confidence: match.confidence,
                    scope: scope,
                    matchReason: match.reason,
                    isSelected: disableAutoSelectForResiduals ? false : nil
                )
                return true
            }

            for entry in list(target.directory) where !addIfMatching(entry, insideVendorFolder: false) {
                guard target.searchVendorFolders,
                      isVendorFolder(entry.lastPathComponent, vendor: vendor),
                      let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                for child in list(entry) {
                    _ = addIfMatching(child, insideVendorFolder: true)
                }
            }
        }

        // 5. Inspect pkgutil receipt files (using actual volume + install-location from pkg-info-plist)
        if !fingerprint.pkgReceiptIDs.isEmpty {
            let pkgURLs = findExistingPackageFiles(receiptIDs: fingerprint.pkgReceiptIDs)
            for pkgURL in pkgURLs {
                let canonical = SafetyGuard.canonicalPath(for: pkgURL)
                guard discoveredByPath[canonical] == nil else { continue }
                guard SafetyGuard.isSafeToDisplaySystemItem(pkgURL) else { continue }

                let size = calculateSize(of: pkgURL)
                discoveredByPath[canonical] = ResidualItem(
                    url: pkgURL,
                    category: .pkgFiles,
                    sizeBytes: size,
                    confidence: .packageReceipt,
                    scope: .systemManual,
                    matchReason: "Installer package receipt"
                )
            }
        }

        // 6. Drop anything whose parent folder is already listed
        let listed = Set(discoveredByPath.keys.map { $0.lowercased() })
        let results = discoveredByPath.filter { !hasListedAncestor($0.key.lowercased(), in: listed) }.values
        let items = results.sorted { lhs, rhs in
            if (lhs.category == .application) != (rhs.category == .application) { return lhs.category == .application }
            if lhs.scope != rhs.scope { return lhs.scope == .userDeletable }
            if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
            return lhs.url.path < rhs.url.path
        }
        return ScanResult(items: items, unreadableFolders: unreadableFolders)
    }

    static func hasListedAncestor(_ path: String, in listed: Set<String>) -> Bool {
        var parent = (path as NSString).deletingLastPathComponent
        while parent.count > 1 {
            if listed.contains(parent) { return true }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return false
    }

    /// The company part of a bundle ID: "brave" in com.brave.Browser, "notion" in notion.id.
    static func vendorName(for bundleID: String?) -> String? {
        guard let parts = bundleID?.lowercased().split(separator: "."), parts.count >= 2 else { return nil }
        let vendor = SafetyGuard.normalizedName(String(parts.count >= 3 ? parts[1] : parts[0]))
        return vendor.count >= 3 ? vendor : nil
    }

    /// "Google" for com.google.Chrome, "BraveSoftware" for com.brave.Browser.
    static func isVendorFolder(_ folderName: String, vendor: String?) -> Bool {
        guard let vendor else { return false }
        return SafetyGuard.normalizedName(folderName).hasPrefix(vendor)
    }

    struct MatchResult {
        let confidence: MatchConfidence
        let reason: String
    }

    static func matchFilename(
        _ fileName: String,
        bundleIDs: [String],
        appGroups: [String],
        safeNames: [String],
        isGroupContainer: Bool,
        isByHostPreferences: Bool,
        ignoreVersionSuffix: Bool = false
    ) -> MatchResult? {
        let lower = fileName.lowercased()
        let stripped = stripKnownExtensions(lower)

        // Group Containers: NEVER auto-select — always mark .sharedGroup ("May Be Shared")
        if isGroupContainer {
            for group in appGroups {
                if lower == group || stripped == group {
                    return MatchResult(confidence: .sharedGroup, reason: "Shared App Group: \(group)")
                }
            }
            for bid in bundleIDs {
                if lower == bid || lower.hasSuffix("." + bid) {
                    return MatchResult(confidence: .sharedGroup, reason: "Shared Group Container: \(bid)")
                }
            }
            return nil
        }

        // Exact Bundle ID match (auto-checked for user-deletable items)
        for bid in bundleIDs {
            if stripped == bid || lower == bid {
                return MatchResult(confidence: .high, reason: "Bundle ID: \(bid)")
            }

            // Preferences/ByHost uses "<bundleID>.<HOST-UUID>.plist"
            if isByHostPreferences && lower.hasPrefix(bid + ".") && lower.hasSuffix(".plist") {
                let remainder = String(stripped.dropFirst(bid.count + 1))
                if isHostUUID(remainder) {
                    return MatchResult(confidence: .high, reason: "ByHost preference: \(bid)")
                }
            }
        }

        // Prefix Bundle ID match: downgraded to .prefixMatch (unchecked by default) so sibling apps
        // like com.google.Chrome.canary or com.jetbrains.intellij.ce are never wiped accidentally.
        for bid in bundleIDs {
            if lower.hasPrefix(bid + ".") || lower.hasPrefix(bid + "-") || lower.hasPrefix(bid + "_") {
                return MatchResult(confidence: .prefixMatch, reason: "Starts with \(bid)")
            }
        }

        // Same name as the app (unchecked by default)
        var name = SafetyGuard.normalizedName(stripped)
        if safeNames.contains(name) || safeNames.contains(SafetyGuard.normalizedName(lower)) {
            return MatchResult(confidence: .nameMatch, reason: "App name: \(name)")
        }
        // Vendors keep one folder per version, e.g. JetBrains/IntelliJIdea2024.1
        if ignoreVersionSuffix {
            while name.last?.isNumber == true { name.removeLast() }
            if safeNames.contains(name) {
                return MatchResult(confidence: .nameMatch, reason: "App name: \(name)")
            }
        }

        return nil
    }

    /// Checks whether a ByHost suffix looks like a hardware UUID (hex + dashes, >= 12 chars).
    private static func isHostUUID(_ value: String) -> Bool {
        guard value.count >= 12 else { return false }
        let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF-")
        return value.unicodeScalars.allSatisfy { hexChars.contains($0) }
    }

    private static func stripKnownExtensions(_ lowerName: String) -> String {
        let suffixes = [
            ".lssharedfilelist.plist",
            ".plist",
            ".savedstate",
            ".binarycookies",
            ".sfl2",
            ".sfl3",
            ".log",
            ".cache",
            ".prefpane",
            ".service",
            ".kext"
        ]
        var result = lowerName
        for suffix in suffixes where result.hasSuffix(suffix) {
            result = String(result.dropLast(suffix.count))
        }
        return result
    }

    /// Resolves actual package file paths using `pkgutil --pkg-info-plist` (`volume` + `install-location`).
    private static func findExistingPackageFiles(receiptIDs: Set<String>) -> [URL] {
        var results: [URL] = []
        for pkgID in receiptIDs {
            guard let installBaseURL = packageInstallBaseURL(for: pkgID) else { continue }
            for line in CommandRunner.lines("/usr/sbin/pkgutil", ["--only-files", "--files", pkgID]) {
                let relative = line.hasPrefix("/") ? String(line.dropFirst()) : line
                let fileURL = installBaseURL.appendingPathComponent(relative).standardizedFileURL
                let canonical = SafetyGuard.canonicalPath(for: fileURL)
                let lower = canonical.lowercased()

                // Only surface meaningful leftover paths under /Library/ or /usr/local/
                guard lower.hasPrefix("/library/") || lower.hasPrefix("/usr/local/"),
                      FileManager.default.fileExists(atPath: canonical) else { continue }
                results.append(fileURL)
            }
        }
        return results
    }

    private static func packageInstallBaseURL(for pkgID: String) -> URL? {
        guard let data = CommandRunner.run("/usr/sbin/pkgutil", ["--pkg-info-plist", pkgID]),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        let volume = (plist["volume"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "/"
        let location = ((plist["install-location"] as? String) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let baseURL = URL(fileURLWithPath: volume, isDirectory: true)
        return (location.isEmpty ? baseURL : baseURL.appendingPathComponent(location, isDirectory: true)).standardizedFileURL
    }

    /// Recursively computes allocated disk size of a file or directory without following symlinks
    /// (prevents hanging on symlinked directories pointing to `/` or network volumes).
    static func calculateSize(of url: URL) -> Int64 {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [
            .isSymbolicLinkKey,
            .isRegularFileKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey
        ]

        if let values = try? url.resourceValues(forKeys: keys) {
            if values.isSymbolicLink == true {
                return Int64(values.fileSize ?? 0)
            }
            if values.isRegularFile == true {
                return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
            }
        }

        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: nil
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: keys) else { continue }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }
}
