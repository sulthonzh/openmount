// SPDX-License-Identifier: MIT
// SPDX-FileCopyrightText: Copyright (c) 2026 OpenMount contributors
import FinderSync
import Foundation
import Testing
#if canImport(OpenMountFinderSync)
@testable import OpenMountFinderSync
#endif
#if canImport(OpenMount)
@testable import OpenMount
#endif

/// Locks the FinderSync extension's runtime wiring contract.
///
/// The appex Info.plist names the principal class as
/// "FinderSyncExtension"; at load time the FinderSync framework
/// resolves that exact string through the Objective-C runtime
/// before instantiating the class. A Swift class without an
/// @objc(...) attribute is only visible under its mangled name,
/// the lookup fails, and -[FIFinderSyncExtension begin] aborts
/// the freshly launched extension. That was one of the three
/// stacked v0.6.0 defects (the extension never loaded at all),
/// and it shipped invisible precisely because this source sat
/// outside the test harness. This suite pins the lookup, the
/// menu, and the notification hop so none of it can regress
/// silently again.
struct FinderSyncExtensionTests {

    // MARK: Principal class

    @Test func principalClassIsVisibleToObjCRuntimeUnderItsPlistName() {
        #expect(NSClassFromString("FinderSyncExtension") != nil)
    }

    @Test func principalClassSubclassesFinderSync() {
        guard let cls = NSClassFromString("FinderSyncExtension") else {
            Issue.record("principal class missing; the plist lookup aborts the extension")
            return
        }
        #expect(cls is FIFinderSync.Type)
    }

    // MARK: Menu

    @Test func menuCarriesExactlyTheRefreshItem() {
        let finderSync = FinderSyncExtension()
        let menu = finderSync.menu(for: .contextualMenuForItems)
        #expect(menu.items.count == 1)
        #expect(menu.items.first?.title == "Refresh with OpenMount")
    }

    // MARK: The notification hop

    @Test func refreshNotificationMatchesTheNameTheAppObserves() {
        // MountManager's observer registers the literal below (see the
        // DistributedNotificationCenter.addObserver call in
        // MountManager.swift); the extension must post exactly that
        // name or the refresh never reaches the app.
        #expect(FinderSyncExtension.refreshNotification == "org.openmount.app.refreshFolder")
    }

    /// The click's hop, through the real notification center. The path
    /// is the notification's `object` and the payload is nil: a sandboxed
    /// sender may not put a `userInfo` on a distributed notification. The
    /// system discards the whole notification and logs "thwarted by
    /// sandboxing", and the installed extension is that sender. This
    /// harness is not sandboxed, so a payload is delivered here; that is
    /// how the earlier carriage passed this test and never reached the
    /// app from a real install (measured 2026-12-16 on macOS 26.3). So
    /// the nil is asserted, not assumed.
    @Test func postedNotificationCarriesTheFolderPath() async {
        let box = NotificationBox()
        let token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(rawValue: FinderSyncExtension.refreshNotification),
            object: nil,
            queue: nil
        ) { note in
            box.record(note.object as? String)
            box.record(note.userInfo == nil ? "no payload" : "has a payload")
        }
        defer { DistributedNotificationCenter.default().removeObserver(token) }

        FinderSyncExtension.postRefreshNotification(path: "/Volumes/Example Drive")

        // 30 s, not 5: distnoted delivery is asynchronous OS work, and
        // on a loaded CI runner the hop can outlive a short budget
        // (observed once in CI on 2026-12-13 with identical content
        // passing locally and on rerun). The same bounded-patience
        // shape every other real-process wait in this suite uses.
        let delivered = await waitFor(30) {
            box.paths.contains("/Volumes/Example Drive") && box.paths.contains("no payload")
        }
        #expect(delivered)
        #expect(!box.paths.contains("has a payload"))
    }

    @Test func refreshWithoutAHostTargetReturnsQuietly() {
        // No FinderSync host is attached in the harness, so
        // targetedURL() is nil: the action must return without
        // posting rather than crash or fire a pathless refresh.
        let finderSync = FinderSyncExtension()
        finderSync.refreshFolder(nil)
    }

    // MARK: Build

    /// scripts/build-findersync.sh compiles this one source file into
    /// the appex, whose entry point is `_NSExtensionMain` (a linker
    /// symbol), so the file's top-level code never runs. Without
    /// `-parse-as-library` the compiler takes the file as that
    /// top-level code: a file-level constant, the log handle is one,
    /// is then initialized by code that is never reached, and the
    /// extension logs nothing. The extension's log lines are new for
    /// issue #110 and were first written that way: on 2026-12-16 an
    /// installed build left no line in the log store, and a file with
    /// a file-level constant beside one inside a type lost exactly the
    /// first one's line. This suite cannot see the defect, because here
    /// the file is compiled as part of a library, so the build flag is
    /// pinned instead. The flag is matched as a line of the compiler
    /// call, not as any mention, so a comment cannot satisfy it.
    @Test func extensionBuildParsesItsSourceAsALibrary() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // FinderSyncExtensionTests.swift -> OpenMountTests
            .deletingLastPathComponent()   // -> Tests
            .deletingLastPathComponent()   // -> repo root
        let script = try String(
            contentsOf: repoRoot.appendingPathComponent("scripts/build-findersync.sh"),
            encoding: .utf8
        )
        let lines = script.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(lines.contains("-parse-as-library \\"))
    }

    // MARK: Watched folders

    @Test func principalClassCanBeCreatedThroughTheObjCRuntime() {
        // The FinderSync framework creates the principal class with
        // -init. Replacing the zero-argument initializer with one that
        // carries a default argument makes this call stop the process
        // with "Use of unimplemented initializer" (probe, 2026-12-14).
        let cls = NSClassFromString("FinderSyncExtension") as? NSObject.Type
        #expect(cls != nil)
        #expect(cls?.init() is FinderSyncExtension)
    }

    @Test func watchedFoldersNamesAndKeyEqualTheAppsConstants() {
        // The appex is built from the extension file alone, so both
        // sides hardcode the contract; a literal renamed on one side
        // would silence the menu or the answer.
        #expect(FinderSyncExtension.watchedFoldersNotification == FinderSyncBridge.watchedFoldersNotification)
        #expect(FinderSyncExtension.requestWatchedFoldersNotification == FinderSyncBridge.requestWatchedFoldersNotification)
        #expect(FinderSyncExtension.foldersKey == FinderSyncBridge.foldersKey)
    }

    @Test func payloadFoldersKeepStringsAndReadAnythingElseAsNoFolders() {
        #expect(FinderSyncExtension.folders(fromUserInfo: ["folders": ["/Volumes/A", "/Volumes/B"]]) == ["/Volumes/A", "/Volumes/B"])
        #expect(FinderSyncExtension.folders(fromUserInfo: ["folders": ["/Volumes/A", 7, "/Volumes/B"]]) == ["/Volumes/A", "/Volumes/B"])
        #expect(FinderSyncExtension.folders(fromUserInfo: ["folders": "not a list"]) == [])
        #expect(FinderSyncExtension.folders(fromUserInfo: ["other": ["/Volumes/A"]]) == [])
        #expect(FinderSyncExtension.folders(fromUserInfo: nil) == [])
    }

    @Test func watchedDirectoryURLsAlwaysIncludeVolumesAndSkipUnusablePaths() {
        let volumes = URL(fileURLWithPath: "/Volumes")
        let drive = URL(fileURLWithPath: "/Volumes/Drive")
        let otherDrive = URL(fileURLWithPath: "/Volumes/Other Drive")
        #expect(FinderSyncExtension.watchedDirectoryURLs(forFolders: []) == [volumes])
        #expect(FinderSyncExtension.watchedDirectoryURLs(forFolders: ["/Volumes/Drive"]) == [volumes, drive])
        #expect(FinderSyncExtension.watchedDirectoryURLs(forFolders: ["/Volumes/Drive", "/Volumes/Drive"]) == [volumes, drive])
        #expect(FinderSyncExtension.watchedDirectoryURLs(forFolders: ["", "relative/path", "/Volumes/Drive"]) == [volumes, drive])
        #expect(FinderSyncExtension.watchedDirectoryURLs(forFolders: ["/Volumes/Drive", "/Volumes/Other Drive"]) == [volumes, drive, otherDrive])
    }

    @Test func startRegistersTheVolumesFolder() {
        let registrations = LockedArray<Set<URL>>()
        let finderSync = FinderSyncExtension(register: { registrations.append($0) })
        finderSync.start()
        #expect(registrations.snapshot().first == [URL(fileURLWithPath: "/Volumes")])
    }

    @Test func applyRegistersOnlyWhenTheFolderListChanges() {
        let registrations = LockedArray<Set<URL>>()
        let finderSync = FinderSyncExtension(register: { registrations.append($0) })
        let volumes = URL(fileURLWithPath: "/Volumes")
        let drive = URL(fileURLWithPath: "/Volumes/Watched Drive")

        finderSync.apply(folders: ["/Volumes/Watched Drive"])
        #expect(registrations.snapshot().last == [volumes, drive])

        // The same list again is not a change: nothing new is registered.
        finderSync.apply(folders: ["/Volumes/Watched Drive"])
        #expect(registrations.snapshot().count == 1)

        // The last drive unmounts: /Volumes is the only folder left.
        finderSync.apply(folders: [])
        #expect(registrations.snapshot().last == [volumes])
    }

    @Test func startAsksTheAppForItsWatchedFoldersWithoutAPayload() async {
        let box = NotificationBox()
        let token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(rawValue: FinderSyncExtension.requestWatchedFoldersNotification),
            object: nil,
            queue: nil
        ) { note in
            box.record(note.userInfo == nil ? "no payload" : "has a payload")
        }
        defer { DistributedNotificationCenter.default().removeObserver(token) }

        let finderSync = FinderSyncExtension(register: { _ in })
        finderSync.start()

        // Real delivery through distnoted; same bounded patience as the
        // click hop above.
        let asked = await waitFor(30) { box.paths.contains("no payload") }
        #expect(asked)
    }

    @Test func watchedFoldersPostedByTheAppAreRegistered() async {
        let registrations = LockedArray<Set<URL>>()
        let volumes = URL(fileURLWithPath: "/Volumes")
        let drive = URL(fileURLWithPath: "/Volumes/Arriving Drive")
        let finderSync = FinderSyncExtension(register: { registrations.append($0) })
        finderSync.start()

        // The app's real post, through distnoted, to this extension.
        FinderSyncBridge.post(folders: ["/Volumes/Arriving Drive"])

        let registered = await waitFor(30) { registrations.snapshot().contains([volumes, drive]) }
        #expect(registered)
        withExtendedLifetime(finderSync) {}
    }
}

/// Thread-safe receipt for the distributed-observer closure (the
/// delivery thread is not guaranteed to be the posting thread).
private final class NotificationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [String] = []

    func record(_ path: String?) {
        lock.lock()
        defer { lock.unlock() }
        if let path { received.append(path) }
    }

    var paths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return received
    }
}

private func waitFor(
    _ timeout: TimeInterval,
    _ condition: () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return condition()
}
