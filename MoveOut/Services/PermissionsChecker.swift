import AppKit
import Foundation

enum PermissionsChecker {
    /// Heuristic check for Full Disk Access by probing a TCC-protected directory
    /// that macOS blocks without Full Disk Access (e.g., ~/Library/Safari or ~/Library/Mail).
    static func hasFullDiskAccess() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let probePaths = [
            home.appendingPathComponent("Library/Safari/Bookmarks.plist"),
            home.appendingPathComponent("Library/Safari"),
            home.appendingPathComponent("Library/Mail"),
            home.appendingPathComponent("Library/Application Support/com.apple.TCC")
        ]

        let fm = FileManager.default
        for url in probePaths {
            if fm.fileExists(atPath: url.path) {
                var isDir: ObjCBool = false
                fm.fileExists(atPath: url.path, isDirectory: &isDir)
                if isDir.boolValue {
                    if (try? fm.contentsOfDirectory(atPath: url.path)) != nil {
                        return true
                    }
                } else {
                    if fm.isReadableFile(atPath: url.path),
                       (try? Data(contentsOf: url, options: .mappedIfSafe)) != nil {
                        return true
                    }
                }
                return false
            }
        }

        // Fallback: check ~/Library/Containers readability
        let containers = home.appendingPathComponent("Library/Containers")
        return (try? fm.contentsOfDirectory(atPath: containers.path)) != nil
    }

    /// Opens macOS System Settings directly to Privacy & Security -> Full Disk Access.
    @MainActor
    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
