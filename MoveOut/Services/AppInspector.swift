import AppKit
import Foundation
import Security

/// Inspects a .app bundle using pure Apple frameworks (Foundation + Security + AppKit)
/// plus built-in macOS `pkgutil` to build a cryptographically checked `AppFingerprint`.
enum AppInspector {
    /// Apps in the usual folders that are allowed to be removed, sorted by name.
    static func installedApps() async -> [InstalledApp] {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            func contents(_ folder: URL) -> [URL] {
                (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
            }
            let folders = [
                URL(fileURLWithPath: "/Applications"),
                fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
            ]
            // Some vendors keep their apps one folder down, e.g. /Applications/Adobe Photoshop/
            let candidates = folders.flatMap(contents).flatMap { $0.pathExtension == "app" ? [$0] : contents($0) }
            return candidates
                .filter { $0.pathExtension == "app" && (try? SafetyGuard.validateApplicationURL($0)) != nil }
                .map { InstalledApp(url: $0) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }.value
    }

    static func inspect(appURL: URL) throws -> AppFingerprint {
        try SafetyGuard.validateApplicationURL(appURL)

        let resolvedURL = URL(fileURLWithPath: SafetyGuard.canonicalPath(for: appURL))
        let infoPlistURL = resolvedURL.appendingPathComponent("Contents/Info.plist")
        let plist = (NSDictionary(contentsOf: infoPlistURL) as? [String: Any]) ?? [:]

        let rawBundleID = (plist["CFBundleIdentifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Only allow `com.apple.*` when the app is outside /System AND cryptographically signed
        // with the Mac App Store certificate whose signed identifier matches `CFBundleIdentifier`.
        let isVerifiedAppleApp: Bool
        if let rawBundleID,
           rawBundleID.lowercased().hasPrefix("com.apple."),
           SafetyGuard.isUserInstalledAppLocation(resolvedURL),
           SafetyGuard.isValidBundleIdentifier(rawBundleID, allowAppleNamespace: true) {
            isVerifiedAppleApp = verifyAppleAppStoreSignature(at: resolvedURL, bundleID: rawBundleID)
        } else {
            isVerifiedAppleApp = false
        }

        let bundleIdentifier = rawBundleID.flatMap {
            SafetyGuard.isValidBundleIdentifier($0, allowAppleNamespace: isVerifiedAppleApp) ? $0 : nil
        }

        let fallbackName = resolvedURL.deletingPathExtension().lastPathComponent
        let bundleName = (plist["CFBundleName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? fallbackName
        let displayName = (plist["CFBundleDisplayName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? bundleName
        let executableName = (plist["CFBundleExecutable"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let version = (plist["CFBundleShortVersionString"] as? String)
            ?? (plist["CFBundleVersion"] as? String)

        let helperBundleIDs = extractNestedHelperBundleIDs(
            from: resolvedURL,
            mainBundleID: bundleIdentifier,
            allowAppleNamespace: isVerifiedAppleApp
        )

        let sigCheck = inspectCodeSignature(at: resolvedURL, expectedBundleID: bundleIdentifier)
        let duplicatePaths = findDuplicateInstalledApps(bundleID: bundleIdentifier, excluding: resolvedURL)

        var allIDs = helperBundleIDs
        if let bundleIdentifier {
            allIDs.insert(bundleIdentifier)
        }
        let pkgReceiptIDs = findMatchingPackageReceipts(for: allIDs, allowAppleNamespace: isVerifiedAppleApp)

        // Store the resolved target bundle URL so dropping a symlink uninstalls the real app, not just the symlink.
        return AppFingerprint(
            appURL: resolvedURL,
            bundleIdentifier: bundleIdentifier,
            bundleName: bundleName,
            displayName: displayName,
            executableName: executableName,
            version: version,
            helperBundleIDs: helperBundleIDs,
            appGroupIDs: sigCheck.appGroupIDs,
            pkgReceiptIDs: pkgReceiptIDs,
            isVerifiedAppleApp: isVerifiedAppleApp,
            duplicateBundleIDPaths: duplicatePaths,
            signedIdentifierMismatch: sigCheck.signedIdentifierMismatch
        )
    }

    /// Cryptographically verifies that a `com.apple.*` app is a genuine Mac App Store app
    /// whose signed identifier equals its declared `CFBundleIdentifier`.
    private static func verifyAppleAppStoreSignature(at appURL: URL, bundleID: String) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let code = staticCode else {
            return false
        }

        // `bundleID` is already restricted to [A-Za-z0-9.-_] by SafetyGuard.isValidBundleIdentifier
        let reqString = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] and identifier \"\(bundleID)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(reqString as CFString, SecCSFlags(), &requirement) == errSecSuccess,
              let req = requirement else {
            return false
        }

        let checkFlags = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        return SecStaticCodeCheckValidity(code, checkFlags, req) == errSecSuccess
    }

    private struct SignatureInspectionResult {
        let appGroupIDs: Set<String>
        let signedIdentifierMismatch: Bool
    }

    /// Inspects the app's code signature (without hashing bundle resources):
    /// - Requires `anchor apple generic`, non-ad-hoc signing, and `kSecCodeInfoIdentifier == CFBundleIdentifier`.
    /// - Treats unsigned, ad-hoc, self-signed, tampered, or identifier-mismatched apps as untrusted
    ///   (disables auto-select for leftovers and ignores App Group entitlements).
    private static func inspectCodeSignature(at appURL: URL, expectedBundleID: String?) -> SignatureInspectionResult {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let code = staticCode else {
            return SignatureInspectionResult(appGroupIDs: [], signedIdentifierMismatch: true)
        }

        var anchorReq: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, SecCSFlags(), &anchorReq) == errSecSuccess,
              let req = anchorReq else {
            return SignatureInspectionResult(appGroupIDs: [], signedIdentifierMismatch: true)
        }

        let checkFlags = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        guard SecStaticCodeCheckValidity(code, checkFlags, req) == errSecSuccess else {
            return SignatureInspectionResult(appGroupIDs: [], signedIdentifierMismatch: true)
        }

        var signingInfo: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, infoFlags, &signingInfo) == errSecSuccess,
              let infoDict = signingInfo as? [String: Any] else {
            return SignatureInspectionResult(appGroupIDs: [], signedIdentifierMismatch: true)
        }

        let isAdhoc = (infoDict[kSecCodeInfoFlags as String] as? UInt32)
            .map { ($0 & SecCodeSignatureFlags.adhoc.rawValue) != 0 } ?? true
        if isAdhoc {
            return SignatureInspectionResult(appGroupIDs: [], signedIdentifierMismatch: true)
        }

        let signedID = infoDict[kSecCodeInfoIdentifier as String] as? String
        let idMismatch: Bool
        if let expectedBundleID, let signedID, !signedID.isEmpty {
            idMismatch = (signedID != expectedBundleID)
        } else {
            idMismatch = (expectedBundleID != nil)
        }

        guard !idMismatch else {
            return SignatureInspectionResult(appGroupIDs: [], signedIdentifierMismatch: true)
        }

        var groups: Set<String> = []
        if let entitlements = infoDict[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
           let appGroups = entitlements["com.apple.security.application-groups"] as? [String] {
            for group in appGroups where SafetyGuard.isValidAppGroupID(group) {
                groups.insert(group)
            }
        }

        return SignatureInspectionResult(appGroupIDs: groups, signedIdentifierMismatch: false)
    }

    /// Checks LaunchServices for any OTHER installed application claiming the same bundle identifier.
    /// Catches both spoofed bundle IDs (e.g. a rogue app claiming `com.google.Chrome`) and duplicate installs.
    private static func findDuplicateInstalledApps(bundleID: String?, excluding resolvedAppURL: URL) -> [String] {
        guard let bundleID, !bundleID.isEmpty else { return [] }
        let targetCanonicalLower = SafetyGuard.canonicalPath(for: resolvedAppURL).lowercased()
        let homeLower = SafetyGuard.canonicalPath(for: FileManager.default.homeDirectoryForCurrentUser).lowercased()
        // Copies in the Trash or in a cache (e.g. an update downloaded by the app itself) are not second installs.
        let ignoredPrefixes = [homeLower + "/.trash/", homeLower + "/library/caches/"]

        let registeredURLs = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
        var others: [String] = []
        var seen: Set<String> = []

        for url in registeredURLs {
            let canonical = SafetyGuard.canonicalPath(for: url)
            let canonicalLower = canonical.lowercased()
            if canonicalLower != targetCanonicalLower,
               !ignoredPrefixes.contains(where: canonicalLower.hasPrefix),
               !seen.contains(canonicalLower),
               FileManager.default.fileExists(atPath: canonical) {
                seen.insert(canonicalLower)
                others.append(canonical)
            }
        }

        return others.sorted()
    }

    /// Scans nested LoginItems, XPCServices, PlugIns, and Helpers for embedded bundle IDs.
    /// Security: only accepts helper IDs that are well-formed AND strictly scoped under `mainBundleID.`
    /// so malicious plists or shared Electron/Sparkle helpers cannot widen the scan.
    private static func extractNestedHelperBundleIDs(
        from appURL: URL,
        mainBundleID: String?,
        allowAppleNamespace: Bool
    ) -> Set<String> {
        guard let mainBundleID else { return [] }
        let mainPrefix = mainBundleID.lowercased() + "."

        let nestedSubdirs = [
            "Contents/Library/LoginItems",
            "Contents/XPCServices",
            "Contents/PlugIns",
            "Contents/Helpers",
            "Contents/Library/SystemExtensions"
        ]

        let fm = FileManager.default
        var helperIDs: Set<String> = []

        for subdir in nestedSubdirs {
            let dirURL = appURL.appendingPathComponent(subdir)
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for child in children {
                let infoURL = child.appendingPathComponent("Contents/Info.plist")
                if let plist = NSDictionary(contentsOf: infoURL) as? [String: Any],
                   let rawID = plist["CFBundleIdentifier"] as? String {
                    let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
                    let lower = id.lowercased()
                    if SafetyGuard.isValidBundleIdentifier(id, allowAppleNamespace: allowAppleNamespace),
                       lower.hasPrefix(mainPrefix) {
                        helperIDs.insert(id)
                    }
                }
            }
        }

        return helperIDs
    }

    /// Queries macOS's built-in `/usr/sbin/pkgutil --pkgs` for receipts matching the app's bundle IDs.
    private static func findMatchingPackageReceipts(for bundleIDs: Set<String>, allowAppleNamespace: Bool) -> Set<String> {
        guard !bundleIDs.isEmpty else { return [] }

        let lowerBundleIDs = bundleIDs.map { $0.lowercased() }
        return Set(CommandRunner.lines("/usr/sbin/pkgutil", ["--pkgs"]).filter { pkgID in
            let lowerPkg = pkgID.lowercased()
            if lowerPkg.hasPrefix("com.apple.") && !allowAppleNamespace { return false }
            return lowerBundleIDs.contains { lowerPkg == $0 || lowerPkg.hasPrefix($0 + ".") }
        })
    }
}
