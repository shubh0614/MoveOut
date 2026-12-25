import AppKit
import Darwin
import Foundation

/// Handles running-app detection, graceful termination, user LaunchAgent unloading,
/// and user-level deletion (Trash or Permanent Delete). Never runs anything as root.
enum AppUninstaller {
    struct RunningAppInfo: Identifiable, Sendable {
        let id: pid_t
        let name: String
        let bundleIdentifier: String?
    }

    /// Running processes that belong to the app: same bundle ID, or launched from inside the bundle.
    @MainActor
    private static func matchingApps(for fingerprint: AppFingerprint) -> [NSRunningApplication] {
        let targetIDs = Set(fingerprint.allBundleIDs.map { $0.lowercased() })
        let targetPath = SafetyGuard.canonicalPath(for: fingerprint.appURL).lowercased()
        return NSWorkspace.shared.runningApplications.filter { app in
            if let id = app.bundleIdentifier?.lowercased(), targetIDs.contains(id) { return true }
            guard let path = app.bundleURL.map({ SafetyGuard.canonicalPath(for: $0).lowercased() }) else { return false }
            return path == targetPath || path.hasPrefix(targetPath + "/")
        }
    }

    @MainActor
    static func runningProcesses(for fingerprint: AppFingerprint) -> [RunningAppInfo] {
        matchingApps(for: fingerprint).map {
            RunningAppInfo(
                id: $0.processIdentifier,
                name: $0.localizedName ?? fingerprint.displayName,
                bundleIdentifier: $0.bundleIdentifier
            )
        }
    }

    /// Asks the app to quit (or force-quits it) and waits up to 5 seconds. Returns true once nothing is running.
    @MainActor
    static func quitRunningApps(for fingerprint: AppFingerprint, force: Bool) async -> Bool {
        for app in matchingApps(for: fingerprint) {
            if force {
                app.forceTerminate()
            } else {
                app.terminate()
            }
        }
        for _ in 0..<20 {
            if matchingApps(for: fingerprint).isEmpty { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return matchingApps(for: fingerprint).isEmpty
    }

    /// Deletes only user-deletable items that are selected and pass SafetyGuard allowlist + denylist checks.
    static func uninstall(items: [ResidualItem], mode: DeletionMode, allowedAppURL: URL) async -> UninstallReport {
        await Task.detached(priority: .userInitiated) {
            performUninstall(items: items, mode: mode, allowedAppURL: allowedAppURL)
        }.value
    }

    private static func performUninstall(
        items: [ResidualItem],
        mode: DeletionMode,
        allowedAppURL: URL
    ) -> UninstallReport {
        let fm = FileManager.default
        let userLaunchAgentsDir = (SafetyGuard.canonicalPath(for: fm.homeDirectoryForCurrentUser) + "/Library/LaunchAgents/").lowercased()
        var deleted: [ResidualItem] = []
        var failed: [(item: ResidualItem, errorMessage: String)] = []
        var trashed: [TrashedItem] = []
        var unloadedAgents: [String] = []

        for item in items where item.isSelected && item.scope == .userDeletable {
            let url = item.url.standardizedFileURL

            // 1. Validate with SafetyGuard BEFORE unloading any LaunchAgent or touching disk
            guard SafetyGuard.isSafeToDelete(url, allowedAppURL: allowedAppURL) else {
                failed.append((item, "Blocked by safety guardrails."))
                continue
            }

            // 2. Skip already-missing files without inflating deleted count or space reclaimed
            guard fm.fileExists(atPath: url.path) else {
                continue
            }

            // 3. Unload validated user LaunchAgent right before deleting it
            let canonicalPath = SafetyGuard.canonicalPath(for: url)
            let isUserLaunchAgent = canonicalPath.lowercased().hasPrefix(userLaunchAgentsDir) &&
                canonicalPath.lowercased().hasSuffix(".plist")

            let unloaded = isUserLaunchAgent &&
                CommandRunner.run("/bin/launchctl", ["bootout", "gui/\(getuid())", canonicalPath]) != nil
            if unloaded {
                unloadedAgents.append(url.lastPathComponent)
            }

            // 4. Delete (Trash by default, or Permanent Delete)
            do {
                switch mode {
                case .moveToTrash:
                    var trashURL: NSURL?
                    try fm.trashItem(at: url, resultingItemURL: &trashURL)
                    if let trashURL {
                        trashed.append(TrashedItem(originalURL: url, trashURL: trashURL as URL, reloadLaunchAgent: unloaded))
                    }
                case .permanentDelete:
                    try fm.removeItem(at: url)
                }
                deleted.append(item)
            } catch {
                failed.append((item, error.localizedDescription))
            }
        }

        return UninstallReport(
            deletedItems: deleted,
            failedItems: failed,
            deletionMode: mode,
            unloadedLaunchAgents: unloadedAgents,
            trashedItems: trashed
        )
    }

    /// Moves trashed items back where they came from. Returns the ones that could not be restored, with the reason.
    static func putBack(_ items: [TrashedItem]) async -> [(item: TrashedItem, errorMessage: String)] {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var failed: [(item: TrashedItem, errorMessage: String)] = []
            for item in items {
                do {
                    // moveItem never overwrites, so a newer file at the original path is kept.
                    try fm.createDirectory(at: item.originalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: item.trashURL, to: item.originalURL)
                    if item.reloadLaunchAgent {
                        CommandRunner.run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", item.originalURL.path])
                    }
                } catch {
                    failed.append((item, error.localizedDescription))
                }
            }
            return failed
        }.value
    }

    /// Builds a copyable Terminal command for stopping a system LaunchDaemon/LaunchAgent if needed.
    static func launchctlStopCommand(for item: ResidualItem) -> String? {
        let path = SafetyGuard.canonicalPath(for: item.url)
        let lower = path.lowercased()
        let escaped = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        if lower.hasPrefix("/library/launchdaemons/") {
            return "sudo launchctl bootout system \(escaped)"
        }
        if lower.hasPrefix("/library/launchagents/") {
            let uid = getuid()
            return "launchctl bootout gui/\(uid) \(escaped)"
        }
        return nil
    }
}
