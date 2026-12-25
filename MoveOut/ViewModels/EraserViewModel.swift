import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class EraserViewModel {
    enum Phase: Equatable {
        case idle
        case scanning(appName: String, isRescan: Bool)
        case review
        case deleting
        case restoring
        case completed
    }

    /// The one question or message shown as an alert.
    enum Prompt: Equatable {
        case permanentDelete
        case appRunning
        case forceQuit
        case message(title: String, detail: String)
    }

    var phase: Phase = .idle
    var fingerprint: AppFingerprint?
    var appIcon: NSImage?
    var items: [ResidualItem] = []
    var runningProcesses: [AppUninstaller.RunningAppInfo] = []
    var deletionMode: DeletionMode = .moveToTrash
    var lastReport: UninstallReport?
    var hasRescannedAfterDelete: Bool = false
    var errorMessage: String?
    var hasFullDiskAccess: Bool = PermissionsChecker.hasFullDiskAccess()
    var prompt: Prompt?
    var unreadableFolders: [URL] = []
    private(set) var isQuittingApp = false
    /// Called once when files stop being changed. Lets the app finish a deletion before it quits.
    var onFilesSettled: (() -> Void)?

    /// Ticks the user changed by hand, by path, so a rescan never overrides them.
    private var userChoices: [String: Bool] = [:]
    var copiedCommandItemID: UUID?

    private var activeScanTask: Task<Void, Never>?
    private var activeScanToken: UUID = UUID()

    var isBusy: Bool {
        switch phase {
        case .scanning, .deleting, .restoring:
            return true
        case .idle, .review, .completed:
            return isQuittingApp
        }
    }

    var isChangingFiles: Bool { phase == .deleting || phase == .restoring }

    var appName: String { fingerprint?.displayName ?? "This app" }

    /// Reasons the scan may have missed something. Never call the result clean while this is not empty.
    var scanLimits: [String] {
        var limits: [String] = []
        if !unreadableFolders.isEmpty {
            let names = unreadableFolders.map(\.lastPathComponent).joined(separator: ", ")
            let count = unreadableFolders.count
            limits.append("macOS blocked \(count) \(count == 1 ? "folder" : "folders"): \(names).")
        }
        if let fingerprint, fingerprint.bundleIdentifier == nil {
            limits.append("\(appName) has no usable app ID, so only files with the same name could be found.")
        }
        return limits
    }

    var userDeletableItems: [ResidualItem] {
        items.filter { $0.scope == .userDeletable }
    }

    var systemManualItems: [ResidualItem] {
        items.filter { $0.scope == .systemManual }
    }

    var selectedUserItems: [ResidualItem] {
        items.filter { $0.scope == .userDeletable && $0.isSelected }
    }

    var totalSelectedBytes: Int64 {
        selectedUserItems.reduce(0) { $0 + $1.sizeBytes }
    }

    var formattedSelectedSize: String {
        ByteCountFormatter.string(fromByteCount: totalSelectedBytes, countStyle: .file)
    }

    /// Files that might belong to another app.
    var uncertainItems: [ResidualItem] {
        let certain = Set(bulkSelectableItems.map(\.id))
        return userDeletableItems.filter { !certain.contains($0.id) }
    }

    /// What the bulk button may select. For an app that failed the safety checks that is only the app itself.
    var bulkSelectableItems: [ResidualItem] {
        let appOnly = fingerprint?.hasBundleIDConflictOrMismatch ?? false
        return userDeletableItems.filter { $0.confidence == .high && (!appOnly || $0.category == .application) }
    }

    func refreshPermissions() {
        hasFullDiskAccess = PermissionsChecker.hasFullDiskAccess()
    }

    func refreshRunningProcesses() {
        guard let fingerprint else { return }
        runningProcesses = AppUninstaller.runningProcesses(for: fingerprint)
    }

    private func apply(_ result: ScanResult, for fp: AppFingerprint) {
        items = result.items.map { item in
            var item = item
            if item.scope == .userDeletable, let choice = userChoices[item.url.path] { item.isSelected = choice }
            return item
        }
        unreadableFolders = result.unreadableFolders
        refreshRunningProcesses()
    }

    func loadApplication(at url: URL) {
        // Ignore new drops / opens while a scan or deletion is already in progress
        guard !isBusy else { return }

        // Check first, so a wrong drop never throws away the review on screen
        do {
            try SafetyGuard.validateApplicationURL(url)
        } catch {
            if phase == .idle {
                errorMessage = error.localizedDescription
            } else {
                prompt = .message(title: "Can't Uninstall This Item", detail: error.localizedDescription)
            }
            return
        }

        errorMessage = nil
        lastReport = nil
        hasRescannedAfterDelete = false
        userChoices = [:]
        unreadableFolders = []

        activeScanTask?.cancel()
        let token = UUID()
        activeScanToken = token

        let initialName = url.deletingPathExtension().lastPathComponent
        self.fingerprint = nil
        self.appIcon = nil
        self.items = []
        self.runningProcesses = []
        self.phase = .scanning(appName: initialName, isRescan: false)

        activeScanTask = Task {
            do {
                let fp = try await Task.detached(priority: .userInitiated) {
                    try AppInspector.inspect(appURL: url)
                }.value

                guard !Task.isCancelled, self.activeScanToken == token else { return }

                self.fingerprint = fp
                self.appIcon = NSWorkspace.shared.icon(forFile: fp.appURL.path)
                self.phase = .scanning(appName: fp.displayName, isRescan: false)

                let found = await ResidualScanner.scan(fingerprint: fp)
                guard !Task.isCancelled,
                      self.activeScanToken == token,
                      self.fingerprint?.id == fp.id else {
                    return
                }
                self.apply(found, for: fp)
                self.phase = .review
            } catch {
                guard !Task.isCancelled, self.activeScanToken == token else { return }
                self.errorMessage = error.localizedDescription
                self.phase = .idle
            }
        }
    }

    /// Re-scans using the cached `AppFingerprint` — works even after the `.app` bundle has been deleted.
    func rescan() {
        guard !isBusy, let fp = fingerprint else { return }
        let returningToCompleted = (phase == .completed)

        activeScanTask?.cancel()
        let token = UUID()
        activeScanToken = token

        errorMessage = nil
        phase = .scanning(appName: fp.displayName, isRescan: true)

        activeScanTask = Task {
            let found = await ResidualScanner.scan(fingerprint: fp)
            guard !Task.isCancelled,
                  self.activeScanToken == token,
                  self.fingerprint?.id == fp.id else {
                return
            }
            self.apply(found, for: fp)
            if returningToCompleted {
                self.hasRescannedAfterDelete = true
                self.phase = .completed
            } else {
                self.phase = .review
            }
        }
    }

    /// Quits the app; with `thenUninstall`, carries on with the uninstall once it has closed.
    func quitRunningApp(force: Bool = false, thenUninstall: Bool = false) {
        guard !isBusy, let fp = fingerprint else { return }
        isQuittingApp = true
        Task {
            let didQuit = await AppUninstaller.quitRunningApps(for: fp, force: force)
            isQuittingApp = false
            refreshRunningProcesses()
            if !didQuit {
                prompt = .message(
                    title: "\(appName) Is Still Open",
                    detail: "It may be asking you to save your work. Close it yourself, or use Force Quit."
                )
            } else if thenUninstall {
                requestUninstall(deletionMode)
            }
        }
    }

    func toggleSelection(for itemID: UUID) {
        guard !isBusy,
              let idx = items.firstIndex(where: { $0.id == itemID }),
              items[idx].scope == .userDeletable else { return }
        setSelected(!items[idx].isSelected, at: idx)
    }

    private func setSelected(_ selected: Bool, at index: Int) {
        items[index].isSelected = selected
        userChoices[items[index].url.path] = selected
    }

    /// Selects only certain matches. Files that might belong to another app are never selected in bulk.
    func selectBulkItems() {
        guard !isBusy else { return }
        let ids = Set(bulkSelectableItems.map(\.id))
        for index in items.indices where ids.contains(items[index].id) {
            setSelected(true, at: index)
        }
    }

    func deselectAll() {
        guard !isBusy else { return }
        for index in items.indices where items[index].scope == .userDeletable {
            setSelected(false, at: index)
        }
    }

    func requestUninstall(_ mode: DeletionMode) {
        guard !isBusy, phase == .review, !selectedUserItems.isEmpty else { return }
        deletionMode = mode
        refreshRunningProcesses()
        if !runningProcesses.isEmpty {
            prompt = .appRunning
        } else if deletionMode == .permanentDelete {
            prompt = .permanentDelete
        } else {
            executeUninstall()
        }
    }

    func executeUninstall() {
        guard !isBusy, let fp = fingerprint else { return }
        // The app may have been opened again while a question was on screen
        refreshRunningProcesses()
        guard runningProcesses.isEmpty else {
            prompt = .appRunning
            return
        }
        let itemsToProcess = items
        let mode = deletionMode
        activeScanTask?.cancel()
        activeScanToken = UUID()
        phase = .deleting

        activeScanTask = Task {
            lastReport = await AppUninstaller.uninstall(items: itemsToProcess, mode: mode, allowedAppURL: fp.appURL)
            apply(await ResidualScanner.scan(fingerprint: fp), for: fp)
            hasRescannedAfterDelete = false
            phase = .completed
            filesSettled()
        }
    }

    /// Undoes the last move to Trash.
    func putBack() {
        guard !isBusy, let fp = fingerprint, let trashed = lastReport?.trashedItems, !trashed.isEmpty else { return }
        phase = .restoring
        activeScanTask = Task {
            let failed = await AppUninstaller.putBack(trashed)
            apply(await ResidualScanner.scan(fingerprint: fp), for: fp)
            lastReport = nil
            phase = .review
            if !failed.isEmpty {
                let details = failed.map { "\($0.item.originalURL.lastPathComponent): \($0.errorMessage)" }
                prompt = .message(
                    title: "\(failed.count) of \(trashed.count) Items Could Not Be Put Back",
                    detail: (details.prefix(5) + ["You can still drag them out of the Trash in Finder."]).joined(separator: "\n")
                )
            }
            filesSettled()
        }
    }

    private func filesSettled() {
        onFilesSettled?()
        onFilesSettled = nil
    }

    /// Switches from Completed back to Review if the user wants to delete remaining user-level items found on Rescan.
    func reviewRemainingItems() {
        guard !isBusy, !items.isEmpty else { return }
        phase = .review
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func copyLaunchctlCommand(for item: ResidualItem) {
        guard let command = AppUninstaller.launchctlStopCommand(for: item) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copiedCommandItemID = item.id

        Task {
            try? await Task.sleep(for: .seconds(2))
            if self.copiedCommandItemID == item.id {
                self.copiedCommandItemID = nil
            }
        }
    }

    func reset() {
        guard !isChangingFiles, !isQuittingApp else { return }
        activeScanTask?.cancel()
        activeScanTask = nil
        activeScanToken = UUID()

        phase = .idle
        fingerprint = nil
        appIcon = nil
        items = []
        runningProcesses = []
        lastReport = nil
        hasRescannedAfterDelete = false
        errorMessage = nil
        prompt = nil
        userChoices = [:]
        unreadableFolders = []
        deletionMode = .moveToTrash
    }

    func pickAppFromPanel() {
        guard !isBusy else { return }

        let panel = NSOpenPanel()
        panel.title = "Choose an Application to Uninstall"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        if panel.runModal() == .OK, let url = panel.url {
            loadApplication(at: url)
        }
    }
}
