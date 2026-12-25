import Darwin
import Foundation

/// Hardcoded safety guardrails to ensure MoveOut can never delete macOS system apps,
/// SIP-protected paths, critical parent directories, symlink targets outside allowed roots, or itself.
enum SafetyGuard {
    enum ValidationError: LocalizedError {
        case notAnApplication
        case systemProtectedApp(String)
        case cannotDeleteSelf
        case unsafePath(String)

        var errorDescription: String? {
            switch self {
            case .notAnApplication:
                return "Please drop a valid macOS application (.app bundle)."
            case .systemProtectedApp(let name):
                return "\(name) is protected by macOS and cannot be uninstalled."
            case .cannotDeleteSelf:
                return "MoveOut cannot uninstall itself."
            case .unsafePath(let path):
                return "Blocked unsafe path: \(path)"
            }
        }
    }

    /// Generic names that should never trigger name-based fuzzy matching.
    static let genericStopwords: Set<String> = [
        "app", "apps", "application", "applications", "main", "test", "tests",
        "data", "docs", "document", "documents", "file", "files", "folder",
        "helper", "agent", "daemon", "service", "services", "launcher", "updater",
        "system", "library", "preferences", "caches", "logs", "temp", "tmp",
        "apple", "macos", "finder", "safari", "mail", "notes", "music", "photos",
        "videos", "books", "calendar", "contacts", "messages", "reminders",
        "google", "microsoft", "adobe", "meta", "amazon", "oracle", "intel",
        "python", "java", "node", "ruby", "swift", "xcode", "developer", "shared",
        "electron", "cloud", "drive", "sync", "backup", "security", "network", "audio", "video"
    ]

    /// Shared third-party framework helper IDs that multiple unrelated apps embed.
    static let sharedFrameworkHelperIDs: Set<String> = [
        "com.github.electron.helper",
        "com.github.electron.helper.renderer",
        "com.github.electron.helper.gpu",
        "com.github.electron.helper.plugin",
        "org.chromium.chromium.helper",
        "com.electron.helper",
        "org.sparkle-project.sparkle",
        "org.sparkle-project.sparkle.updater",
        "org.sparkle-project.sparkle.downloader",
        "org.sparkle-project.sparkle.installer"
    ]

    private static let protectedPrefixesLower: [String] = [
        "/system",
        "/usr/bin",
        "/usr/sbin",
        "/usr/lib",
        "/usr/libexec",
        "/bin",
        "/sbin",
        "/library/apple"
    ]

    private static func isProtected(_ lowercasedPath: String) -> Bool {
        protectedPrefixesLower.contains { lowercasedPath == $0 || lowercasedPath.hasPrefix($0 + "/") }
    }

    /// Resolves symlinks and standardizes the path so symlinks (e.g. /Applications/Safari.app -> /System/Cryptexes/...)
    /// cannot bypass path-based guardrails.
    static func canonicalPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Broad 2-segment vendor roots that must never be used as bundle IDs.
    static let broadVendorRoots: Set<String> = [
        "com.apple", "com.google", "com.microsoft", "com.adobe", "com.meta",
        "com.facebook", "com.amazon", "com.oracle", "com.github", "com.electron",
        "com.jetbrains", "com.mozilla", "com.dropbox", "com.atlassian",
        "org.mozilla", "org.apache", "org.chromium", "org.python", "org.gnu",
        "org.freedesktop", "io.github", "net.sourceforge", "dev.apple"
    ]

    /// Validates that a bundle identifier is well-formed reverse-DNS and not overly broad.
    /// Allows 2-part IDs (e.g. `md.obsidian`, `notion.id`) while blocking 1-part IDs and broad vendor roots.
    /// `allowAppleNamespace` is only true when the dropped app itself is a user-installed Apple app (e.g. Xcode, Pages).
    static func isValidBundleIdentifier(_ id: String, allowAppleNamespace: Bool = false) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, trimmed.count <= 255 else { return false }

        let lower = trimmed.lowercased()
        if lower == "com.apple" { return false }
        if lower.hasPrefix("com.apple.") && !allowAppleNamespace { return false }
        if sharedFrameworkHelperIDs.contains(lower) { return false }
        if broadVendorRoots.contains(lower) { return false }

        // Only allow standard bundle ID characters
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }

        let parts = lower.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }) else { return false }

        // Apple App Store apps must still have at least 3 segments (e.g. com.apple.dt.Xcode, com.apple.iWork.Pages)
        if lower.hasPrefix("com.apple.") && parts.count < 3 {
            return false
        }

        // Reject overly generic 2-part IDs (e.g. com.app, com.data). Three parts name a real vendor (com.acme.notes).
        if let last = parts.last, genericStopwords.contains(String(last)) && parts.count == 2 {
            return false
        }
        return true
    }

    /// Returns true if a resolved app URL is outside macOS system/protected locations and can legitimately own a `com.apple.*` ID.
    static func isUserInstalledAppLocation(_ resolvedURL: URL) -> Bool {
        let resolvedLower = canonicalPath(for: resolvedURL).lowercased()
        if isProtected(resolvedLower) { return false }
        if resolvedLower.hasPrefix("/applications/utilities/") {
            return false
        }
        return true
    }

    /// Validates an App Group ID extracted from code-signed entitlements.
    static func isValidAppGroupID(_ groupID: String) -> Bool {
        let trimmed = groupID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6, trimmed.count <= 255 else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("group.com.apple") || lower.hasPrefix("com.apple.") || lower == "group.com" {
            return false
        }
        let parts = lower.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }) else { return false }
        // Require at least 3 segments for "group.*" identifiers (e.g. group.com.vendor.app)
        if parts.first == "group" && parts.count < 3 {
            return false
        }
        return true
    }

    /// Validates that a dropped URL resolves to a real, non-system `.app` bundle with `Contents/Info.plist`
    /// and is not MoveOut itself.
    static func validateApplicationURL(_ url: URL) throws {
        let resolvedPath = canonicalPath(for: url)
        let resolvedURL = URL(fileURLWithPath: resolvedPath)
        let resolvedLower = resolvedPath.lowercased()

        var isDir: ObjCBool = false
        let infoPlistPath = resolvedURL.appendingPathComponent("Contents/Info.plist").path
        var infoPlistIsDir: ObjCBool = false

        guard FileManager.default.fileExists(atPath: resolvedPath, isDirectory: &isDir),
              isDir.boolValue,
              resolvedURL.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: infoPlistPath, isDirectory: &infoPlistIsDir),
              !infoPlistIsDir.boolValue else {
            throw ValidationError.notAnApplication
        }

        // Prevent uninstalling MoveOut itself
        let selfPathLower = canonicalPath(for: Bundle.main.bundleURL).lowercased()
        if resolvedLower == selfPathLower {
            throw ValidationError.cannotDeleteSelf
        }

        // Block macOS system-protected paths (resolving symlinks + case-insensitive)
        if isProtected(resolvedLower) {
            throw ValidationError.systemProtectedApp(resolvedURL.deletingPathExtension().lastPathComponent)
        }

        if let bundle = Bundle(url: resolvedURL),
           let bundleID = bundle.bundleIdentifier?.lowercased() {
            if bundleID == Bundle.main.bundleIdentifier?.lowercased() {
                throw ValidationError.cannotDeleteSelf
            }
            if bundleID.hasPrefix("com.apple.") && !isUserInstalledAppLocation(resolvedURL) {
                throw ValidationError.systemProtectedApp(resolvedURL.deletingPathExtension().lastPathComponent)
            }
        }
    }

    /// User-level directories where MoveOut is permitted to delete child items (defense-in-depth allowlist).
    static func allowedUserDeletionRoots() -> [String] {
        let home = canonicalPath(for: FileManager.default.homeDirectoryForCurrentUser)
        var roots = [
            "\(home)/Library/Application Support",
            "\(home)/Library/Caches",
            "\(home)/Library/Caches/CloudKit",
            "\(home)/Library/Preferences",
            "\(home)/Library/Preferences/ByHost",
            "\(home)/Library/SyncedPreferences",
            "\(home)/Library/Containers",
            "\(home)/Library/Group Containers",
            "\(home)/Library/Application Scripts",
            "\(home)/Library/Saved Application State",
            "\(home)/Library/HTTPStorages",
            "\(home)/Library/WebKit",
            "\(home)/Library/Cookies",
            "\(home)/Library/Logs",
            "\(home)/Library/LaunchAgents",
            "\(home)/Library/Services",
            "\(home)/Library/PreferencePanes"
        ]
        if let cache = darwinDirectoryPath(_CS_DARWIN_USER_CACHE_DIR) {
            roots.append(cache)
        }
        if let temp = darwinDirectoryPath(_CS_DARWIN_USER_TEMP_DIR) {
            roots.append(temp)
        }
        return roots.map { $0.lowercased() }
    }

    /// System-level directories allowed for read-only scanning (manual Finder handoff).
    static func allowedSystemDisplayRoots() -> [String] {
        [
            "/library/application support",
            "/library/caches",
            "/library/preferences",
            "/library/launchagents",
            "/library/launchdaemons",
            "/library/privilegedhelpertools",
            "/library/logs",
            "/library/preferencepanes",
            "/library/extensions",
            "/usr/local"
        ]
    }

    /// Final check right before deleting any user-level file or folder.
    /// Uses both a denylist (system/SIP/forbidden roots) and an allowlist (known user scan roots or the target .app bundle).
    static func isSafeToDelete(_ url: URL, allowedAppURL: URL? = nil) -> Bool {
        let resolvedPath = canonicalPath(for: url)
        let resolvedLower = resolvedPath.lowercased()
        let rawLower = url.standardizedFileURL.path.lowercased()

        guard !resolvedPath.isEmpty, resolvedPath != "/" else { return false }

        // Block protected system prefixes (both raw and symlink-resolved, case-insensitive)
        if isProtected(resolvedLower) || isProtected(rawLower) { return false }

        // Block deleting MoveOut itself
        let selfPathLower = canonicalPath(for: Bundle.main.bundleURL).lowercased()
        if resolvedLower == selfPathLower || rawLower == selfPathLower {
            return false
        }

        // Never delete top-level roots or Library container directories themselves
        let homeLower = canonicalPath(for: FileManager.default.homeDirectoryForCurrentUser).lowercased()
        var exactForbidden: Set<String> = [
            "/",
            "/applications",
            "/users",
            "/library",
            "/usr/local",
            homeLower,
            "\(homeLower)/applications",
            "\(homeLower)/desktop",
            "\(homeLower)/documents",
            "\(homeLower)/downloads",
            "\(homeLower)/library"
        ]
        for root in allowedUserDeletionRoots() { exactForbidden.insert(root) }
        for root in allowedSystemDisplayRoots() { exactForbidden.insert(root) }

        if exactForbidden.contains(resolvedLower) || exactForbidden.contains(rawLower) {
            return false
        }

        // Defense-in-depth allowlist: must be the target .app bundle OR strictly inside an allowed user scan directory
        if let allowedAppURL {
            let appResolvedLower = canonicalPath(for: allowedAppURL).lowercased()
            if resolvedLower == appResolvedLower && rawLower == allowedAppURL.standardizedFileURL.path.lowercased() {
                return true
            }
        }

        let userRoots = allowedUserDeletionRoots()
        let isInsideAllowedUserRoot = userRoots.contains { root in
            resolvedLower.hasPrefix(root + "/") && rawLower.hasPrefix(root + "/")
        }
        return isInsideAllowedUserRoot
    }

    /// Validates that a system-level item is safe to display in the manual Finder section.
    static func isSafeToDisplaySystemItem(_ url: URL) -> Bool {
        let resolvedLower = canonicalPath(for: url).lowercased()
        guard !resolvedLower.isEmpty, resolvedLower != "/" else { return false }

        if isProtected(resolvedLower) { return false }

        let systemRoots = allowedSystemDisplayRoots()
        guard !systemRoots.contains(resolvedLower) else { return false }
        return systemRoots.contains { root in
            resolvedLower.hasPrefix(root + "/")
        }
    }

    /// Validates that a root-owned `.app` bundle (e.g. Mac App Store apps in `/Applications`)
    /// is safe to display in the manual Finder section (not under `/System`, protected roots, or MoveOut itself).
    static func isSafeToDisplayAppBundle(_ appURL: URL) -> Bool {
        let resolvedLower = canonicalPath(for: appURL).lowercased()
        guard !resolvedLower.isEmpty, resolvedLower != "/" else { return false }

        let selfPathLower = canonicalPath(for: Bundle.main.bundleURL).lowercased()
        if resolvedLower == selfPathLower { return false }

        if isProtected(resolvedLower) { return false }
        return true
    }

    /// Determines whether an item requires manual Finder deletion (Option B: zero privilege escalation).
    static func requiresManualSystemRemoval(_ url: URL) -> Bool {
        let resolvedLower = canonicalPath(for: url).lowercased()
        let homeLower = canonicalPath(for: FileManager.default.homeDirectoryForCurrentUser).lowercased()

        if resolvedLower.hasPrefix("/library/") || resolvedLower.hasPrefix("/usr/local/") {
            return true
        }

        if resolvedLower.hasPrefix(homeLower + "/") {
            return false
        }

        let parentPath = url.standardizedFileURL.deletingLastPathComponent().path
        let fm = FileManager.default
        if fm.isWritableFile(atPath: url.standardizedFileURL.path) && fm.isWritableFile(atPath: parentPath) {
            return false
        }

        return true
    }

    /// Lowercased letters and digits only, so "Brave-Browser" and "Brave Browser" compare equal.
    static func normalizedName(_ name: String) -> String {
        String(name.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Returns true if a human-readable app name is safe to use for medium-confidence matching.
    static func isSafeNameForMatching(_ name: String) -> Bool {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.count >= 4 else { return false }
        return !genericStopwords.contains(normalized)
    }

    static func darwinDirectoryPath(_ name: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let length = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: CChar.self) else {
                return 0
            }
            return confstr(name, base, rawBuffer.count)
        }
        guard length > 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }
        let rawPath = String(decoding: bytes, as: UTF8.self)
        return canonicalPath(for: URL(fileURLWithPath: rawPath, isDirectory: true))
    }
}
