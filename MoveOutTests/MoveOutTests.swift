import XCTest
@testable import MoveOut

/// Deletes nothing. File fixtures go in a throwaway home folder: the shared scheme sets CFFIXED_USER_HOME.
@MainActor
final class MoveOutTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL { fm.homeDirectoryForCurrentUser }

    override func setUp() async throws {
        try XCTSkipUnless(home.path.hasSuffix("/MoveOutTestHome"), "Run with the shared MoveOut scheme")
    }

    @discardableResult
    private func makeFile(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("test".utf8).write(to: url)
        return url
    }

    private func fingerprint(
        id: String? = "com.moveout-test.Sample", name: String = "MoveOut Sample", flagged: Bool = false
    ) -> AppFingerprint {
        AppFingerprint(
            appURL: home.appendingPathComponent("Applications/Sample.app"),
            bundleIdentifier: id, bundleName: name, displayName: name, executableName: nil, version: "1.0",
            signedIdentifierMismatch: flagged
        )
    }

    private func waitUntilIdle(_ viewModel: EraserViewModel) async throws {
        for _ in 0..<200 where viewModel.isBusy { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(viewModel.isBusy)
    }

    // MARK: Safety rules

    func testBundleIDRules() {
        for id in ["com.tapsill.app", "com.acme.notes", "md.obsidian", "notion.id"] {
            XCTAssertTrue(SafetyGuard.isValidBundleIdentifier(id), id)
        }
        for id in ["com.app", "com.google", "com.apple.Safari", "sample", "com..x", "com.acme/../x", ""] {
            XCTAssertFalse(SafetyGuard.isValidBundleIdentifier(id), id)
        }
    }

    func testOnlyItemsInsideKnownFoldersMayBeDeleted() throws {
        XCTAssertTrue(SafetyGuard.isSafeToDelete(home.appendingPathComponent("Library/Caches/com.acme.x")))
        for path in ["Library", "Library/Caches", "Library/Application Support", "Documents/a.txt", "Library/Caches/../../Documents"] {
            XCTAssertFalse(SafetyGuard.isSafeToDelete(home.appendingPathComponent(path)), path)
        }
        for path in ["/", "/System/Library/x", "/Library/Caches/x", "/usr/bin/true", "/Applications", "/Applications/Other.app"] {
            XCTAssertFalse(SafetyGuard.isSafeToDelete(URL(fileURLWithPath: path)), path)
        }
        // A link inside an allowed folder must not lead outside it
        let secret = try makeFile("Documents/secret.txt")
        try makeFile("Library/Caches/placeholder")
        let link = home.appendingPathComponent("Library/Caches/com.acme.link")
        try? fm.createSymbolicLink(at: link, withDestinationURL: secret) // may exist from an earlier run
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), secret.path)
        XCTAssertFalse(SafetyGuard.isSafeToDelete(link))
    }

    // MARK: Matching

    private func confidence(_ file: String, nested: Bool = false) -> MatchConfidence? {
        ResidualScanner.matchFilename(
            file, bundleIDs: ["com.acme.sample"], appGroups: [], safeNames: ["sampleapp"],
            isGroupContainer: false, isByHostPreferences: false, ignoreVersionSuffix: nested
        )?.confidence
    }

    func testMatching() {
        XCTAssertEqual(confidence("com.acme.sample.plist"), .high)
        XCTAssertEqual(confidence("com.acme.sample.beta"), .prefixMatch)
        XCTAssertEqual(confidence("Sample-App"), .nameMatch)
        XCTAssertNil(confidence("com.acme.samples"))
        XCTAssertNil(confidence("Other"))
        XCTAssertEqual(confidence("SampleApp2024.1", nested: true), .nameMatch)
        XCTAssertNil(confidence("SampleApp2024.1"))
    }

    func testVendorFolders() {
        XCTAssertTrue(ResidualScanner.isVendorFolder("BraveSoftware", vendor: ResidualScanner.vendorName(for: "com.brave.Browser")))
        XCTAssertTrue(ResidualScanner.isVendorFolder("Google", vendor: ResidualScanner.vendorName(for: "com.google.Chrome")))
        XCTAssertFalse(ResidualScanner.isVendorFolder("Mozilla", vendor: ResidualScanner.vendorName(for: "com.google.Chrome")))
        XCTAssertFalse(ResidualScanner.isVendorFolder("Anything", vendor: nil))
    }

    func testNestedPathsAreFound() {
        let listed: Set<String> = ["/a/b", "/a/b-c", "/a/b/d"]
        XCTAssertTrue(ResidualScanner.hasListedAncestor("/a/b/d", in: listed)) // "/a/b-c" sorts between them
        XCTAssertFalse(ResidualScanner.hasListedAncestor("/a/b-c", in: listed))
    }

    // MARK: Scanning real files in the throwaway home

    func testScanFindsVendorDataButLeavesItUnticked() async throws {
        try makeFile("Library/Caches/com.vendortest.Browser/a")
        try makeFile("Library/Application Support/VendorTestSoftware/Vendor-Test-Browser/profile")
        try makeFile("Library/Application Support/VendorTestSoftware/Other/keep")
        let items = await ResidualScanner.scan(fingerprint: fingerprint(id: "com.vendortest.Browser", name: "Vendor Test Browser")).items
        XCTAssertEqual(Set(items.map(\.url.lastPathComponent)), ["com.vendortest.Browser", "Vendor-Test-Browser"])
        XCTAssertEqual(items.first { $0.confidence == .nameMatch }?.isSelected, false)
        XCTAssertEqual(items.first { $0.confidence == .high }?.isSelected, true)
    }

    func testUnreadableFolderIsReported() async throws {
        let folder = home.appendingPathComponent("Library/Cookies")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let result = await ResidualScanner.scan(fingerprint: fingerprint())
        XCTAssertTrue(result.unreadableFolders.contains { $0.path == folder.path })
    }

    func testRescanKeepsTheUsersChoices() async throws {
        try makeFile("Library/Preferences/com.moveout-test.Sample.plist")
        let viewModel = EraserViewModel()
        viewModel.fingerprint = fingerprint()
        viewModel.phase = .review
        viewModel.rescan()
        try await waitUntilIdle(viewModel)
        let first = try XCTUnwrap(viewModel.userDeletableItems.first)
        XCTAssertTrue(first.isSelected)
        viewModel.toggleSelection(for: first.id)
        viewModel.rescan()
        try await waitUntilIdle(viewModel)
        XCTAssertEqual(viewModel.userDeletableItems.map(\.isSelected), [false])
    }

    // MARK: Screen logic

    func testBulkSelectOnFlaggedAppPicksOnlyTheApp() {
        let viewModel = EraserViewModel()
        viewModel.fingerprint = fingerprint(flagged: true)
        viewModel.phase = .review
        viewModel.items = [("Applications/Sample.app", ResidualCategory.application), ("Library/Caches/x", .caches)].map {
            ResidualItem(url: home.appendingPathComponent($0.0), category: $0.1, sizeBytes: 1, confidence: .high, scope: .userDeletable, matchReason: "")
        }
        viewModel.deselectAll()
        XCTAssertTrue(viewModel.selectedUserItems.isEmpty)
        viewModel.selectBulkItems()
        XCTAssertEqual(viewModel.selectedUserItems.map(\.category), [.application])
    }

    func testQuitWaitsWhileFilesAreChanging() {
        let viewModel = EraserViewModel()
        let delegate = MoveOutAppDelegate()
        delegate.viewModel = viewModel
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateNow)
        viewModel.phase = .deleting
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateLater)
        XCTAssertNotNil(viewModel.onFilesSettled)
    }

    func testMoveOutRefusesToRemoveItself() async {
        let viewModel = EraserViewModel()
        viewModel.loadApplication(at: Bundle.main.bundleURL)
        XCTAssertEqual(viewModel.phase, .idle)
        XCTAssertEqual(viewModel.errorMessage, "MoveOut cannot uninstall itself.")
        let listed = await AppInspector.installedApps().map(\.name)
        XCTAssertFalse(listed.contains("MoveOut"))
    }

    func testWrongDropKeepsTheReview() throws {
        let viewModel = EraserViewModel()
        viewModel.fingerprint = fingerprint()
        viewModel.phase = .review
        viewModel.loadApplication(at: try makeFile("Documents/photo.png"))
        XCTAssertEqual(viewModel.phase, .review)
        XCTAssertNotNil(viewModel.prompt)
        XCTAssertNotNil(viewModel.fingerprint)
    }
}
