# FinderSync Watched Folders Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make "Refresh with OpenMount" appear inside mounted drives on
every supported macOS by having the app tell the FinderSync extension which
folders to watch, and log both sides of that exchange.

**Architecture:** The app is the source of truth for the folders (mount
points are configurable per drive). A new `FinderSyncBridge` holds the app's
half of the contract: two distributed-notification names, a pure function
that derives the folder list from drive phases, and the post. `MountManager`
publishes whenever a drive enters or leaves `.mounted`, on drive deletion,
and when the extension asks at start-up. The extension registers `/Volumes`
plus the folders it receives, through a `start()` sequence and a second
initializer that gives the harness a registration seam.

**Tech Stack:** Swift 5 language mode, compiled directly with `swiftc` by
`scripts/*.sh` (one module) and by SwiftPM in CI (two modules). Foundation
`DistributedNotificationCenter`, `os.Logger`, Swift Testing.

**Source spec:** `docs/superpowers/specs/2026-12-14-findersync-watched-folders-design.md`
**Branch:** `fix/findersync-watched-folders`, based on `main` at `ca25e99`
**Tracking issue:** #110
**Validated:** every code block below was applied to a scratch copy of this
branch on 2026-12-14 and passed the full gate (see the last section).

---

## Requirements

- R1 The app posts `org.openmount.app.watchedFolders` with the mount path of
  every drive in phase `.mounted`, exactly as stored.
- R2 The extension registers `/Volumes` plus those paths, and only re-registers
  when the folder list changes.
- R3 `/Volumes` stays registered. Clicks, signing, entitlements and the
  one-file appex build are unchanged.
- R4 Both sides log at the default level, so one `log show` command shows the
  whole exchange.
- R5 The 100% line coverage gate holds with ZERO new exclusions. Only the two
  existing entries whose lines moved are re-derived, and the total goes down
  (47 to 45 range-lines).
- R6 No behaviour change on macOS 26.3.
- R7 No em-dash, no en-dash, no section sign, in any file or commit
  message (the repository's punctuation rule; `ARCHITECTURE.md` marks its
  file descriptions with a leftwards arrow by convention, and this plan
  quotes those lines as they are). No attribution trailers in commits.
- R8 Every commit is green on `./scripts/test.sh`.

---

## 0. Read this before Task 1

### Where

Worktree `~/Data/wt/openmount/issue-110`, already on branch
`fix/findersync-watched-folders`. Run every command from its root. Do not
create another checkout.

### The one command that counts

```bash
./scripts/test.sh
```

It compiles sources and tests into one module, runs three test groups, then
the coverage gate and the repo-invariant checks. It takes about 100 seconds
on the maintainer's Mac. There is no faster authoritative loop; do not
improvise one.

Shapes of its output:

- GREEN: three lines starting `Test run with` (each prefixed by the
  runner's check mark), then
  `Coverage: N/N lines (100.0%) [threshold 100%]`,
  `check-coverage: OK`, and `check-repo-invariants: OK (...)`.
- RED for a new test: sources and tests share one module, so a test that
  names something missing fails at compile time. `swiftc` prints the error
  and the script exits 1 before any `Test run with` line. Other error lines
  may accompany the one quoted in each step.

### The coverage ledger

`scripts/coverage-exclusions.txt` pins two existing entries by line number.
Tasks 2, 3 and 4 move those lines, so each of them re-derives the ledger as
its last code step, with the numbers given below. Never add an entry. If the
gate reports an UNCOVERED line that is not one of the lines named in the
task, stop and report.

### Hard limits

- Never launch the built app, and never run `make run`: the maintainer's
  OpenMount is live on this Mac with mounted drives. Building is fine.
- Never push until Task 6, and only after the owner approves the pull request
  text. The branch's upstream is `origin/main`, so a bare `git push` would
  target the wrong branch: use the exact command in Task 6.
- If a step's actual output differs from the expected output in a way this
  plan does not describe, stop and report. Do not fix it by weakening a test
  or editing an expectation.

### Spec test map

| Spec test | Test function | Task |
|---|---|---|
| 1 | `watchedFoldersNamesAndKeyEqualTheAppsConstants` | 2 |
| 2 | `principalClassCanBeCreatedThroughTheObjCRuntime` | 2 |
| 3 | `payloadFoldersKeepStringsAndReadAnythingElseAsNoFolders` | 2 |
| 4 | `watchedDirectoryURLsAlwaysIncludeVolumesAndSkipUnusablePaths` | 2 |
| 5 | `startRegistersTheVolumesFolder` | 2 |
| 6 | `applyRegistersOnlyWhenTheFolderListChanges` | 2 |
| 7 | `startAsksTheAppForItsWatchedFoldersWithoutAPayload` | 2 |
| 8 | `watchedFoldersPostedByTheAppAreRegistered` | 2 |
| 9 | `watchedFoldersAreTheMountedDrivesPathsInStoreOrder` | 1 |
| 10 | `mountingAndUnmountingPublishTheWatchedFolderList` | 3 |
| 11 | `deletingAMountedDrivePublishesTheListWithoutIt` | 3 |
| 12 | `theExtensionsStartUpRequestIsAnsweredWithTheMountedDrives` | 4 |
| 13 | `postCarriesTheFolderListThroughTheNotificationCenter` | 1 |
| 14 | `mountingPublishesThroughTheRealNotificationCenter` | 3 |
| 15 | `handleFinderSyncClickDispatchesAPathAndOnlyLogsWithoutOne` | 4 |
| 16 | `extensionBuildParsesItsSourceAsALibrary` | added 2026-12-16, see the end of this plan |

---

### Task 1: The app's half of the contract

`FinderSyncBridge` owns the two notification names, the payload key, the
pure function that derives the folder list, and the post.

**Files:**
- Create: `Sources/OpenMountCore/Services/FinderSyncBridge.swift`
- Create: `Tests/OpenMountTests/FinderSyncBridgeTests.swift`
- Modify: `scripts/test.sh` (`CORE_SOURCES`, `TEST_SOURCES`)
- Modify: `scripts/build.sh` (`SOURCES`), `scripts/e2e.sh` (`CORE_SOURCES`)

- [ ] **Step 1: Write the failing tests**

Create `Tests/OpenMountTests/FinderSyncBridgeTests.swift`:

```swift
// SPDX-License-Identifier: MIT
// SPDX-FileCopyrightText: Copyright (c) 2026 OpenMount contributors
import Foundation
import Testing

#if canImport(OpenMount)
@testable import OpenMount
#endif

/// Locks the app's half of the FinderSync contract: the notification
/// names (literals a fork has to edit, see FORKING.md), the folder
/// list the app derives for the extension, and the real post.
struct FinderSyncBridgeTests {

    @Test func notificationNamesAndPayloadKeyAreTheDocumentedOnes() {
        // FinderSyncExtensionTests pins these against the extension's
        // own literals; this pins the value itself.
        #expect(FinderSyncBridge.watchedFoldersNotification == "org.openmount.app.watchedFolders")
        #expect(FinderSyncBridge.requestWatchedFoldersNotification == "org.openmount.app.requestWatchedFolders")
        #expect(FinderSyncBridge.foldersKey == "folders")
    }

    @Test func watchedFoldersAreTheMountedDrivesPathsInStoreOrder() {
        let idle = drive("Idle", at: "/Volumes/Idle")
        let mounted = drive("Mounted", at: "/Volumes/Mounted")
        let second = drive("Second", at: "/Volumes/Second")
        let mounting = drive("Mounting", at: "/Volumes/Mounting")
        let unmounting = drive("Unmounting", at: "/Volumes/Unmounting")
        let failed = drive("Failed", at: "/Volumes/Failed")
        let relative = drive("Relative", at: "relative/path")
        let phases: [UUID: MountPhase] = [
            idle.id: .unmounted,
            mounted.id: .mounted,
            second.id: .mounted,
            mounting.id: .mounting,
            unmounting.id: .unmounting,
            failed.id: .failed("boom"),
            relative.id: .mounted,
        ]

        #expect(FinderSyncBridge.watchedFolders(in: [], phases: phases) == [])
        // Mounting, unmounting, failed and idle drives are left out.
        #expect(FinderSyncBridge.watchedFolders(in: [mounting, unmounting, failed, idle], phases: phases) == [])
        // Mounted drives in store order; a relative path is not forwarded.
        #expect(FinderSyncBridge.watchedFolders(in: [second, failed, mounted, relative], phases: phases) == ["/Volumes/Second", "/Volumes/Mounted"])
    }

    /// The real hop: what the extension observes is the list that was sent.
    @Test func postCarriesTheFolderListThroughTheNotificationCenter() async {
        let delivered = LockedArray<[String]>()
        let token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(rawValue: FinderSyncBridge.watchedFoldersNotification),
            object: nil,
            queue: nil
        ) { note in
            if let folders = note.userInfo?[FinderSyncBridge.foldersKey] as? [String] {
                delivered.append(folders)
            }
        }
        defer { DistributedNotificationCenter.default().removeObserver(token) }

        FinderSyncBridge.post(folders: ["/Volumes/Sent Drive"])

        // 30 s, not 5: distnoted delivery is asynchronous OS work and can
        // outlive a short budget on a loaded runner (see the click-hop test
        // in FinderSyncExtensionTests).
        let arrived = await waitFor(30) { delivered.snapshot().contains(["/Volumes/Sent Drive"]) }
        #expect(arrived)
    }
}

private func drive(_ name: String, at mountPath: String) -> CloudDrive {
    CloudDrive(name: name, remoteName: "remote-\(name)", provider: .googleDrive, mountPath: mountPath)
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
```

- [ ] **Step 2: Register the test file**

In `scripts/test.sh`, in the `TEST_SOURCES` array, add one line directly
after `    Tests/OpenMountTests/FinderSyncExtensionTests.swift`:

```
    Tests/OpenMountTests/FinderSyncBridgeTests.swift
```

- [ ] **Step 3: Run the tests, expect RED**

Run: `./scripts/test.sh`
Expected: exit 1. `swiftc` prints
`error: cannot find 'FinderSyncBridge' in scope` (once per use in
`FinderSyncBridgeTests.swift`). No `Test run with` line.

- [ ] **Step 4: Write the implementation**

Create `Sources/OpenMountCore/Services/FinderSyncBridge.swift`:

```swift
// SPDX-License-Identifier: MIT
// SPDX-FileCopyrightText: Copyright (c) 2026 OpenMount contributors
import Foundation

/// The app's half of the contract with the FinderSync extension. The
/// extension cannot work out which folders to watch on its own: mount
/// points are configurable per drive, and listing volumes would also
/// claim drives that belong to other apps. So the app decides and
/// tells the extension, through the distributed-notification channel
/// the click already uses. The extension's half lives in
/// FinderSyncExtension.swift, which cannot import this file (the appex
/// is built from that one file alone), so the names below are
/// duplicated there and held equal by pin tests.
enum FinderSyncBridge {
    /// Carries the folders to watch: `userInfo[foldersKey]` is an
    /// array of absolute paths, the mount path of every mounted drive.
    /// The app is not sandboxed, so the payload is allowed.
    static let watchedFoldersNotification = "org.openmount.app.watchedFolders"
    /// Posted by the extension whenever one of its processes starts.
    /// The app answers with one watchedFoldersNotification.
    static let requestWatchedFoldersNotification = "org.openmount.app.requestWatchedFolders"
    static let foldersKey = "folders"

    /// The folders the extension must watch: the stored mount path of
    /// every drive whose phase is `.mounted`, in store order. Only
    /// absolute paths are forwarded, exactly as stored: no realpath, no
    /// standardization, no file system access, because this runs on the
    /// main actor of an app that manages network mounts, and resolving
    /// a path on a dead mount can block.
    static func watchedFolders(in drives: [CloudDrive], phases: [UUID: MountPhase]) -> [String] {
        drives
            .filter { phases[$0.id] == .mounted }
            .map(\.mountPath)
            .filter { $0.hasPrefix("/") }
    }

    /// Sends the folder list to every running copy of the extension.
    static func post(folders: [String]) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(rawValue: watchedFoldersNotification),
            object: nil,
            userInfo: [foldersKey: folders],
            deliverImmediately: true
        )
    }
}
```

Register the source file in all three build scripts. In each of
`scripts/build.sh`, `scripts/test.sh` and `scripts/e2e.sh`, add one line
directly after `    Sources/OpenMountCore/Services/MountManager.swift`:

```
    Sources/OpenMountCore/Services/FinderSyncBridge.swift
```

`Package.swift` needs no edit: its targets list directories, not files.

- [ ] **Step 5: Run the tests, expect GREEN**

Run: `./scripts/test.sh`
Expected: exit 0. `Test run with 147 tests in 5 suites passed`,
`Test run with 15 tests in 2 suites passed`,
`Test run with 434 tests in 31 suites passed`, then
`Coverage: 6082/6082 lines (100.0%) [threshold 100%]`,
`Exclusions: 13 entries, 47/55 range-lines`, `check-coverage: OK`,
`check-repo-invariants: OK (29 core, 1 app, 40 test, 0 punctuation, 0 pure-oss)`.

- [ ] **Step 6: Commit**

```bash
git add Sources/OpenMountCore/Services/FinderSyncBridge.swift Tests/OpenMountTests/FinderSyncBridgeTests.swift scripts/build.sh scripts/test.sh scripts/e2e.sh
git commit -m "fix: add the FinderSync bridge contract on the app side" -m "The app owns the list of folders the FinderSync extension should watch (mount points are configurable per drive). FinderSyncBridge holds the two notification names, the payload key, the pure function that derives the list from drive phases, and the post. Nothing calls it yet. Refs #110."
```

---

### Task 2: The extension watches the folders the app sends, and logs

The extension file is replaced as a whole. The diff against the current file:
the three contract constants, the registration seam and `start()`, the
`apply` de-duplication, two pure functions, and the log lines.

**Files:**
- Modify: `Sources/OpenMountFinderSync/FinderSyncExtension.swift` (whole file)
- Modify: `Tests/OpenMountTests/FinderSyncExtensionTests.swift`
- Modify: `scripts/coverage-exclusions.txt`

- [ ] **Step 1: Write the failing tests**

In `Tests/OpenMountTests/FinderSyncExtensionTests.swift`, replace the import
guard at the top:

```swift
#if canImport(OpenMountFinderSync)
@testable import OpenMountFinderSync
#endif
```

with two guards:

```swift
#if canImport(OpenMountFinderSync)
@testable import OpenMountFinderSync
#endif
#if canImport(OpenMount)
@testable import OpenMount
#endif
```

Then insert the following block directly before the closing `}` of
`struct FinderSyncExtensionTests` (after `refreshWithoutAHostTargetReturnsQuietly`):

```swift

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
        #expect(FinderSyncExtension.watchedDirectoryURLs(forFolders: []) == [volumes])
        #expect(FinderSyncExtension.watchedDirectoryURLs(forFolders: ["/Volumes/Drive"]) == [volumes, drive])
        #expect(FinderSyncExtension.watchedDirectoryURLs(forFolders: ["/Volumes/Drive", "/Volumes/Drive"]) == [volumes, drive])
        #expect(FinderSyncExtension.watchedDirectoryURLs(forFolders: ["", "relative/path", "/Volumes/Drive"]) == [volumes, drive])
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
```

- [ ] **Step 2: Run the tests, expect RED**

Run: `./scripts/test.sh`
Expected: exit 1. `swiftc` prints errors naming the missing members, for
example `error: type 'FinderSyncExtension' has no member
'watchedFoldersNotification'` and `error: extra argument 'register' in call`.
No `Test run with` line.

- [ ] **Step 3: Write the implementation**

Replace the whole of `Sources/OpenMountFinderSync/FinderSyncExtension.swift`
with:

```swift
// SPDX-License-Identifier: MIT
// SPDX-FileCopyrightText: Copyright (c) 2026 OpenMount contributors

import FinderSync
import Foundation
import os

/// The extension's log handle. The appex is built from this one file
/// and cannot import the app's `Log` enum, so the subsystem is the
/// appex's own bundle identifier (the fallback is reached only by the
/// test harness, which runs without a bundle). Default level only:
/// `log show` keeps default, error and fault, never info or debug.
private let log = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "org.openmount.app.FinderSync",
    category: "extension"
)

/// The FinderSync extension: adds a "Refresh with OpenMount" item to
/// Finder's right-click menu for any folder inside a mounted drive.
/// It watches /Volumes plus the mount point of every drive the main
/// app reports as mounted, because mount points are configurable per
/// drive and only the app knows them. Communicates with the main app
/// via DistributedNotificationCenter (no XPC, no App Groups, no shared
/// files: the extension is sandboxed, the main app is not, and a
/// distributed notification crosses that boundary cleanly).
/// The FinderSync framework resolves NSExtensionPrincipalClass
/// ("FinderSyncExtension") through the ObjC runtime before
/// instantiating the class; the @objc name pins the lookup.
/// Without it the class registers only under its Swift-mangled
/// name, the lookup fails, and the extension aborts in begin().
@objc(FinderSyncExtension)
class FinderSyncExtension: FIFinderSync, @unchecked Sendable {
    /// The distributed notification the main app observes.
    static let refreshNotification = "org.openmount.app.refreshFolder"
    /// The distributed notification carrying the folders to watch,
    /// `userInfo[foldersKey]` as an array of absolute paths. The main
    /// app holds the same literals (FinderSyncBridge.swift); pin tests
    /// keep both sides equal, because the appex cannot import app code.
    static let watchedFoldersNotification = "org.openmount.app.watchedFolders"
    /// Posted when an extension process starts; the main app answers
    /// with one watchedFoldersNotification. It carries no payload on
    /// purpose: Apple documents that a sandboxed sender must post
    /// userInfo nil, and the extension is the sandboxed side.
    static let requestWatchedFoldersNotification = "org.openmount.app.requestWatchedFolders"
    static let foldersKey = "folders"

    /// Receives every set of URLs the extension registers.
    private let register: (Set<URL>) -> Void
    /// The folder list last registered; nil until the first one. It is
    /// touched on one thread only (start() runs there, and the app's
    /// notifications are delivered on the main queue), which is what
    /// the class's unchecked Sendable conformance relies on.
    private var appliedFolders: [String]?

    override init() {
        register = { FIFinderSyncController.default().directoryURLs = $0 }
        super.init()
        start()
    }

    /// The same extension with its registration step replaced. The
    /// harness needs this: without a Finder host the controller keeps
    /// nothing, so a test cannot read a registration back. This
    /// initializer does not start the extension; tests call start()
    /// when they want the start-up sequence. It is a second
    /// initializer beside the zero-argument one on purpose: the
    /// framework creates the class through -init, and an initializer
    /// with a default argument does not provide it (that call stops
    /// with "Use of unimplemented initializer").
    init(register: @escaping (Set<URL>) -> Void) {
        self.register = register
        super.init()
    }

    /// The start-up sequence of an extension process: register /Volumes
    /// first, so the menu works before the app answers, then observe
    /// the app and ask it for the folders it owns. Several copies can
    /// run at once (one for Finder, one per Open and Save panel), each
    /// in its own process; every copy asks on its own, and the app's
    /// answer reaches all of them.
    func start() {
        apply(folders: [])
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(rawValue: Self.watchedFoldersNotification),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.apply(folders: Self.folders(fromUserInfo: notification.userInfo))
        }
        log.log("Asking the app for its watched folders")
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(rawValue: Self.requestWatchedFoldersNotification),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    /// Registers /Volumes plus the given folders, and only when the
    /// folder list differs from the last one registered.
    func apply(folders: [String]) {
        guard folders != appliedFolders else { return }
        appliedFolders = folders
        let urls = Self.watchedDirectoryURLs(forFolders: folders)
        register(urls)
        log.log("Watching: \(urls.map(\.path).sorted().joined(separator: ", "), privacy: .public)")
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        log.log("Finder asked for a menu (kind \(menuKind.rawValue))")
        let menu = NSMenu(title: "OpenMount")
        menu.addItem(withTitle: "Refresh with OpenMount", action: #selector(refreshFolder(_:)), keyEquivalent: "")
        return menu
    }

    @objc func refreshFolder(_ sender: Any?) {
        guard let target = FIFinderSyncController.default().targetedURL() else { return }
        Self.postRefreshNotification(path: target.path)
    }

    /// The notification hop the main app observes. Static and internal
    /// so the test harness can drive the post directly: the wiring
    /// must be covered, not inferred from the private action alone.
    static func postRefreshNotification(path: String) {
        // Tell the main app which folder to refresh. The notification
        // carries the path; the main app's observer resolves it to a
        // drive and calls refreshFolder(_:on:).
        log.log("Refresh clicked for \(path, privacy: .public)")
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(rawValue: Self.refreshNotification),
            object: nil,
            userInfo: ["path": path],
            deliverImmediately: true
        )
    }

    /// The folder list carried by the app's notification, in order.
    /// Elements that are not strings are dropped; a payload without
    /// the key, or whose value is not an array, reads as no folders.
    static func folders(fromUserInfo userInfo: [AnyHashable: Any]?) -> [String] {
        (userInfo?[Self.foldersKey] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    /// The folders registered for a folder list from the app: /Volumes
    /// plus every absolute, non-empty path, each once. The URLs are
    /// built with URL(fileURLWithPath:) and nothing else: no
    /// standardization, no symlink resolution, no file system access.
    static func watchedDirectoryURLs(forFolders folders: [String]) -> Set<URL> {
        var urls: Set<URL> = [URL(fileURLWithPath: "/Volumes")]
        for folder in folders where !folder.isEmpty && folder.hasPrefix("/") {
            urls.insert(URL(fileURLWithPath: folder))
        }
        return urls
    }
}
```

- [ ] **Step 4: Run the tests, expect the tests green and the ledger stale**

Run: `./scripts/test.sh`
Expected: exit 1, with all tests passing:
`Test run with 147 tests in 5 suites passed`,
`Test run with 15 tests in 2 suites passed`,
`Test run with 442 tests in 31 suites passed`. Then the gate reports
the moved entry only:

```
UNCOVERED: Sources/OpenMountFinderSync/FinderSyncExtension.swift:118
UNCOVERED: Sources/OpenMountFinderSync/FinderSyncExtension.swift:119
STALE EXCLUSION: Sources/OpenMountFinderSync/FinderSyncExtension.swift:39-40 (masked 0 uncovered lines; remove or tag [flapping])
check-coverage: FAIL - below threshold (2 uncovered lines)
check-coverage: FAIL - 1 stale exclusion(s)
```

Lines 118 and 119 are the true branch of `refreshFolder`, which needs a
live Finder host. They are the same two lines as before, moved.

- [ ] **Step 5: Re-derive the ledger**

In `scripts/coverage-exclusions.txt`:

1. The entry that begins
   `Sources/OpenMountFinderSync/FinderSyncExtension.swift:39-40 The action's true branch requires a live FinderSync host:`
   becomes `Sources/OpenMountFinderSync/FinderSyncExtension.swift:118-119 The action's true branch requires a live FinderSync host:`
   (change only `:39-40` to `:118-119`), and this sentence is appended to
   the end of that same line:
   ` Range shifted +79 (39-40 -> 118-119) when the extension gained the watched-folder contract and its log lines (issue #110).`
2. Replace the four header lines

```
# Current: 13 entries, 47 range-lines (2026-12-14: the v0.8.0 gate
# fixes moved the FinderSync trampoline to MountManager 659-666 and
# the exit-watcher self-cancel fix added covered lines; the gate
# review flagged the stale 12/45 header).
```

with

```
# Current: 13 entries, 47 range-lines (2026-12-14: the FinderSync
# watched-folder change for issue #110 moved the extension's
# host-dependent lines to FinderSyncExtension 118-119; the click
# trampoline is still at MountManager 659-666).
```

- [ ] **Step 6: Run the tests, expect GREEN**

Run: `./scripts/test.sh`
Expected: exit 0. Same three `Test run with` lines (442 in the core group),
`Coverage: 6121/6121 lines (100.0%) [threshold 100%]`,
`Exclusions: 13 entries, 47/55 range-lines`, `check-coverage: OK`.

- [ ] **Step 7: Commit**

```bash
git add Sources/OpenMountFinderSync/FinderSyncExtension.swift Tests/OpenMountTests/FinderSyncExtensionTests.swift scripts/coverage-exclusions.txt
git commit -m "fix: register the app's watched folders in the FinderSync extension" -m "The extension now watches /Volumes plus the mount point of every drive the app reports as mounted, instead of relying on Finder treating every volume as a subfolder of /Volumes. It asks the app for that list when it starts, re-registers only when the list changes, and logs what it registers, each menu request and each click at the default level. The zero-argument initializer stays: the framework creates the class through it, and a test now pins that. Refs #110."
```

---

### Task 3: The app publishes the list on mount transitions and deletion

`MountManager` gains the publisher seam (ARCHITECTURE.md, Rule 4), publishes
when a drive's phase crosses into or out of `.mounted`, and publishes again
after a drive is deleted.

**Files:**
- Modify: `Sources/OpenMountCore/Utilities.swift` (one log category)
- Modify: `Sources/OpenMountCore/Services/MountManager.swift`
- Modify: `Tests/OpenMountTests/MountManagerTests.swift` (harness and tests)
- Modify: `scripts/coverage-exclusions.txt`

- [ ] **Step 1: Add the seam to the test harness**

In `Tests/OpenMountTests/MountManagerTests.swift`, in `makeHarness`, add the
parameter directly after the `rcClientFactory` parameter:

```swift
        watchedFoldersPublisher: (([String]) -> Void)? = nil,
```

so that those two lines read:

```swift
        rcClientFactory: ((Int?, RCCredentials) -> RcloneRCClient?)? = nil,
        watchedFoldersPublisher: (([String]) -> Void)? = nil,
```

Mind the double question mark in the first line: the parameter is an
optional closure.

Then replace the construction of the manager (the `if let rcClientFactory`
block through `return (manager, rclone, store)`) with:

```swift
        let manager: MountManager
        if let rcClientFactory {
            manager = MountManager(
                store: store,
                rclone: rclone,
                dependencies: deps,
                rcClientFactory: rcClientFactory,
                watchedFoldersPublisher: watchedFoldersPublisher ?? { FinderSyncBridge.post(folders: $0) }
            )
        } else if let watchedFoldersPublisher {
            manager = MountManager(
                store: store,
                rclone: rclone,
                dependencies: deps,
                watchedFoldersPublisher: watchedFoldersPublisher
            )
        } else {
            manager = MountManager(store: store, rclone: rclone, dependencies: deps)
        }
        return (manager, rclone, store)
```

- [ ] **Step 2: Write the failing tests**

In the same file, insert directly before `    // MARK: - Drive connectivity`:

```swift
    // MARK: - FinderSync watched folders

    @MainActor
    @Test func mountingAndUnmountingPublishTheWatchedFolderList() async throws {
        let fx = Fixtures()
        defer { fx.cleanup() }
        let drive = makeDrive(fx)
        let published = LockedArray<[String]>()
        let (manager, rclone, store) = makeHarness(
            fx,
            mountPath: drive.mountPath,
            watchedFoldersPublisher: { published.append($0) }
        )
        await rclone.updateBinary(fx.root.appendingPathComponent("fake-bin/rclone"))
        store.upsert(drive)

        await manager.mount(drive)
        #expect(manager.phase(for: drive.id) == .mounted)
        #expect(published.snapshot().last == [drive.mountPath])

        await manager.unmount(drive)
        #expect(published.snapshot().last == [])
    }

    @MainActor
    @Test func deletingAMountedDrivePublishesTheListWithoutIt() async throws {
        let fx = Fixtures()
        defer { fx.cleanup() }
        let drive = makeDrive(fx)
        let published = LockedArray<[String]>()
        let (manager, rclone, store) = makeHarness(
            fx,
            mountPath: drive.mountPath,
            watchedFoldersPublisher: { published.append($0) }
        )
        await rclone.updateBinary(fx.root.appendingPathComponent("fake-bin/rclone"))
        store.upsert(drive)
        await manager.mount(drive)
        #expect(published.snapshot().last == [drive.mountPath])

        try await manager.deleteDrive(drive)

        #expect(store.drives.isEmpty)
        #expect(published.snapshot().last == [])
    }

    @MainActor
    @Test func mountingPublishesThroughTheRealNotificationCenter() async throws {
        let fx = Fixtures()
        defer { fx.cleanup() }
        let drive = makeDrive(fx)
        let delivered = LockedArray<[String]>()
        let token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(rawValue: FinderSyncBridge.watchedFoldersNotification),
            object: nil,
            queue: nil
        ) { note in
            if let folders = note.userInfo?[FinderSyncBridge.foldersKey] as? [String] {
                delivered.append(folders)
            }
        }
        defer { DistributedNotificationCenter.default().removeObserver(token) }
        // No publisher injected: this is the production wiring.
        let (manager, rclone, store) = makeHarness(fx, mountPath: drive.mountPath)
        await rclone.updateBinary(fx.root.appendingPathComponent("fake-bin/rclone"))
        store.upsert(drive)

        await manager.mount(drive)

        let arrived = await waitFor(30) { delivered.snapshot().contains([drive.mountPath]) }
        #expect(arrived)
        await manager.unmount(drive)
    }

```

- [ ] **Step 3: Run the tests, expect RED**

Run: `./scripts/test.sh`
Expected: exit 1. `swiftc` prints
`error: extra argument 'watchedFoldersPublisher' in call` (twice, from the
harness). No `Test run with` line.

- [ ] **Step 4: Add the log category**

In `Sources/OpenMountCore/Utilities.swift`, directly after the line
`    static let config = Logger(subsystem: subsystem, category: "config")`
add:

```swift
    static let finder = Logger(subsystem: subsystem, category: "finder")
```

- [ ] **Step 5: Add the seam and the publish to `MountManager`**

Five edits in `Sources/OpenMountCore/Services/MountManager.swift`.

(a) Directly after the line
`    private let rcClientFactory: (Int?, RCCredentials) -> RcloneRCClient?`
add:

```swift
    /// Sends the watched-folder list to the FinderSync extension.
    /// Injectable so tests assert what was published without distnoted
    /// timing (ARCHITECTURE.md, Rule 4).
    private let watchedFoldersPublisher: ([String]) -> Void
```

(b) In `init`, give the `rcClientFactory` parameter a trailing comma and add
the new parameter after it, then store it. The signature and the first
assignments become:

```swift
    init(
        store: ConfigStore,
        rclone: RcloneService,
        dependencies: DependencyManager,
        rcClientFactory: @escaping (Int?, RCCredentials) -> RcloneRCClient? = { RcloneRCClient(port: $0, credentials: $1) },
        watchedFoldersPublisher: @escaping ([String]) -> Void = { FinderSyncBridge.post(folders: $0) }
    ) {
        self.store = store
        self.rclone = rclone
        self.dependencies = dependencies
        self.rcClientFactory = rcClientFactory
        self.watchedFoldersPublisher = watchedFoldersPublisher
```

(c) In `deleteDrive`, the end of the function becomes:

```swift
        runtimes[drive.id] = nil
        store.remove(driveID: drive.id)
        // A busy drive is force-unmounted above without a phase
        // change, so the crossing in updateRuntime did not see it.
        publishWatchedFolders()
    }
```

(d) In `updateRuntime`, the body becomes:

```swift
        var runtime = runtimes[id] ?? DriveRuntime(connectivity: lastConnectivity)
        let wasMounted = runtime.phase == .mounted
        mutate(&runtime)
        runtimes[id] = runtime
        // A drive entering or leaving .mounted changes the folder list
        // the FinderSync extension watches.
        if (runtime.phase == .mounted) != wasMounted { publishWatchedFolders() }
    }
```

(e) Directly before `    func handleFinderSyncRefresh(path: String) {` add:

```swift
    /// Tells the FinderSync extension which folders to watch.
    private func publishWatchedFolders() {
        let folders = FinderSyncBridge.watchedFolders(in: store.drives, phases: runtimes.mapValues(\.phase))
        let listed = folders.joined(separator: ", ")
        Log.finder.log("Sending \(folders.count) watched folder(s): \(listed, privacy: .public)")
        watchedFoldersPublisher(folders)
    }

```

- [ ] **Step 6: Run the tests, expect the tests green and the ledger stale**

Run: `./scripts/test.sh`
Expected: all tests pass:
`Test run with 147 tests in 5 suites passed`,
`Test run with 15 tests in 2 suites passed`,
`Test run with 445 tests in 31 suites passed`. The gate then does one of
two things, both expected at this step, because the click trampoline's
coverage flaps:

- exit 1 with eight lines `UNCOVERED: Sources/OpenMountCore/Services/MountManager.swift:668`
  through `:675` and `check-coverage: FAIL - below threshold (8 uncovered lines)`,
  or
- exit 0, when the click-hop test in `FinderSyncExtensionTests` happened to
  land on a live manager during this run (the old entry is tagged
  `[flapping]`, so it is never reported stale).

- [ ] **Step 7: Re-derive the ledger**

In `scripts/coverage-exclusions.txt`, the entry that begins
`Sources/OpenMountCore/Services/MountManager.swift:659-666 [flapping] FinderSync notification trampoline:`
gets `:668-675` in place of `:659-666`, and this sentence appended to the end
of that same line:
` Range moved +9 (659-666 -> 668-675) for the watched-folder publisher seam and init parameter (issue #110).`

Replace the four header lines that start
`# Current: 13 entries, 47 range-lines (2026-12-14: the FinderSync` with:

```
# Current: 13 entries, 47 range-lines (2026-12-14: the FinderSync
# watched-folder change for issue #110 moved the click trampoline to
# MountManager 668-675 and the extension's host-dependent lines to
# FinderSyncExtension 118-119).
```

- [ ] **Step 8: Run the tests, expect GREEN**

Run: `./scripts/test.sh`
Expected: exit 0. Same three `Test run with` lines (445 in the core group),
`Coverage: 6136/6136 lines (100.0%) [threshold 100%]`,
`Exclusions: 13 entries, 47/55 range-lines`, `check-coverage: OK`.

- [ ] **Step 9: Commit**

```bash
git add Sources/OpenMountCore/Utilities.swift Sources/OpenMountCore/Services/MountManager.swift Tests/OpenMountTests/MountManagerTests.swift scripts/coverage-exclusions.txt
git commit -m "fix: publish the watched folders from MountManager" -m "MountManager tells the FinderSync extension which folders to watch whenever a drive enters or leaves the mounted phase, and once more after a drive is deleted (a busy drive can be force-unmounted without a phase change). The send is a closure seam with the real post as its production default. Refs #110."
```

---

### Task 4: The app answers the extension's request and logs the click

Every copy of the extension asks for the folder list when it starts, which
can be before the app has posted anything. The click handler is extracted
so a click that arrives without a path is logged, not ignored.

**Files:**
- Modify: `Sources/OpenMountCore/Services/MountManager.swift`
- Modify: `Tests/OpenMountTests/MountManagerTests.swift`
- Modify: `scripts/coverage-exclusions.txt`

- [ ] **Step 1: Write the failing tests**

In `Tests/OpenMountTests/MountManagerTests.swift`, insert directly before
`    // MARK: - Drive connectivity` (that is, after the three tests from
Task 3):

```swift
    @MainActor
    @Test func theExtensionsStartUpRequestIsAnsweredWithTheMountedDrives() async throws {
        let fx = Fixtures()
        defer { fx.cleanup() }
        let drive = makeDrive(fx)
        let published = LockedArray<[String]>()
        let (manager, rclone, store) = makeHarness(
            fx,
            mountPath: drive.mountPath,
            watchedFoldersPublisher: { published.append($0) }
        )
        await rclone.updateBinary(fx.root.appendingPathComponent("fake-bin/rclone"))
        store.upsert(drive)
        await manager.mount(drive)
        published.removeAll()

        // What every copy of the extension posts when it launches.
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(rawValue: FinderSyncBridge.requestWatchedFoldersNotification),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )

        // Real delivery through distnoted, on the main queue.
        let answered = await waitFor(30) { published.snapshot().contains([drive.mountPath]) }
        #expect(answered)
        await manager.unmount(drive)
    }

    @MainActor
    @Test func handleFinderSyncClickDispatchesAPathAndOnlyLogsWithoutOne() async throws {
        let fx = Fixtures()
        defer { fx.cleanup() }
        let port = 49234
        let prefix = "http://127.0.0.1:\(port)"
        let refreshHits = LockedArray<String>()
        RecordingURLProtocol.setHandler(forPrefix: prefix) { request, data in
            if request.url?.path == "/vfs/stats" {
                return (200, #"{"diskCache":{"bytesUsed":0},"inUse":1}"#)
            }
            if request.url?.path == "/core/quit" {
                return (200, "{}")
            }
            let decoded = (data.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }) ?? [:]
            let dir = decoded["dir"] ?? ""
            refreshHits.append(dir)
            return (200, #"{"result":{"\#(dir)":"OK"}}"#)
        }
        defer { RecordingURLProtocol.removeHandler(forPrefix: prefix) }

        let session = RecordingURLProtocol.session()
        let clicksPath = fx.root.appendingPathComponent("Clicks").path
        let drive = CloudDrive(name: "Clicks", remoteName: "omremote", provider: .googleDrive, mountPath: clicksPath)
        let (manager, rclone, store) = makeHarness(
            fx,
            rcPort: port,
            mountPath: clicksPath,
            rcClientFactory: { port, creds in
                RcloneRCClient(port: port, credentials: creds, session: session)
            }
        )
        await rclone.updateBinary(fx.root.appendingPathComponent("fake-bin/rclone"))
        store.upsert(drive)
        await manager.mount(drive)
        #expect(manager.phase(for: drive.id) == .mounted)

        // No payload, and a payload whose path is not a string: both
        // only log, nothing is refreshed.
        manager.handleFinderSyncClick(nil)
        manager.handleFinderSyncClick(["path": 7])
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(refreshHits.snapshot().isEmpty)

        manager.handleFinderSyncClick(["path": clicksPath])
        let dispatched = await waitFor(30) { !refreshHits.snapshot().isEmpty }
        #expect(dispatched)

        await manager.unmount(drive)
    }

```

- [ ] **Step 2: Run the tests, expect RED**

Run: `./scripts/test.sh`
Expected: exit 1. `swiftc` prints
`error: value of type 'MountManager' has no member 'handleFinderSyncClick'`.
No `Test run with` line.

- [ ] **Step 3: Write the implementation**

Three edits in `Sources/OpenMountCore/Services/MountManager.swift`.

(a) In `init`, directly after the line `        observeFinderSyncRefresh()`
add:

```swift
        observeFinderSyncRequests()
```

(b) In `observeFinderSyncRefresh`, replace the three lines inside
`MainActor.assumeIsolated { ... }`:

```swift
                guard let self,
                      let path = notification.userInfo?["path"] as? String else { return }
                self.handleFinderSyncRefresh(path: path)
```

with the single line:

```swift
                self?.handleFinderSyncClick(notification.userInfo)
```

(c) Directly before the doc comment
`    /// Tells the FinderSync extension which folders to watch.` add:

```swift
    /// Observes the FinderSync extension's start-up request. Every
    /// copy of the extension asks when it launches, and it can launch
    /// before the app has posted anything.
    private func observeFinderSyncRequests() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(rawValue: FinderSyncBridge.requestWatchedFoldersNotification),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Delivers on queue: .main; assumeIsolated lets the Sendable
            // closure touch MainActor state.
            MainActor.assumeIsolated {
                self?.publishWatchedFolders()
            }
        }
    }

    /// The extension's click: a folder path when Finder supplied a
    /// target. A click that arrives without one is logged rather than
    /// ignored, because that is how a macOS release that strips the
    /// payload of a sandboxed sender would show up.
    func handleFinderSyncClick(_ userInfo: [AnyHashable: Any]?) {
        guard let path = userInfo?["path"] as? String else {
            Log.finder.warning("Refresh click arrived without a folder path")
            return
        }
        Log.finder.log("Refresh click for \(path, privacy: .public)")
        handleFinderSyncRefresh(path: path)
    }

```

- [ ] **Step 4: Run the tests, expect the tests green and the ledger stale**

Run: `./scripts/test.sh`
Expected: all tests pass:
`Test run with 147 tests in 5 suites passed`,
`Test run with 15 tests in 2 suites passed`,
`Test run with 447 tests in 31 suites passed`. The gate then either
reports six lines `UNCOVERED: Sources/OpenMountCore/Services/MountManager.swift:669`
through `:674` and exits 1, or exits 0 when the click trampoline was hit in
this run (same flapping as in Task 3, Step 6).

- [ ] **Step 5: Re-derive the ledger**

In `scripts/coverage-exclusions.txt`, the entry that begins
`Sources/OpenMountCore/Services/MountManager.swift:668-675 [flapping] FinderSync notification trampoline:`
gets `:669-674` in place of `:668-675`, and the sentence appended in Task 3
(` Range moved +9 (659-666 -> 668-675) for the watched-folder publisher seam and init parameter (issue #110).`)
is replaced by:
` Range moved and narrowed 8 -> 6 lines (659-666 -> 669-674) when the click's path handling moved into handleFinderSyncClick(_:) so a click without a path could be logged (issue #110); the request trampoline beside it is covered deterministically by theExtensionsStartUpRequestIsAnsweredWithTheMountedDrives.`

Replace the four header lines that start
`# Current: 13 entries, 47 range-lines (2026-12-14: the FinderSync` with:

```
# Current: 13 entries, 45 range-lines (2026-12-14: the FinderSync
# watched-folder change for issue #110 narrowed the click trampoline
# to MountManager 669-674 (6 lines, was 8) and moved the extension's
# host-dependent lines to FinderSyncExtension 118-119).
```

- [ ] **Step 6: Run the tests, expect GREEN**

Run: `./scripts/test.sh`
Expected: exit 0.
`Test run with 447 tests in 31 suites passed` (plus the 147 and 15 lines),
`Coverage: 6156/6156 lines (100.0%) [threshold 100%]`,
`Exclusions: 13 entries, 45/55 range-lines`, `check-coverage: OK`.

- [ ] **Step 7: Commit**

```bash
git add Sources/OpenMountCore/Services/MountManager.swift Tests/OpenMountTests/MountManagerTests.swift scripts/coverage-exclusions.txt
git commit -m "fix: answer the extension's request and log its clicks" -m "MountManager answers the FinderSync extension's start-up request with the current folder list, so an extension that launches before anything was mounted still learns the mount points. A click that arrives without a folder path is now logged instead of dropped: that is how a macOS release stripping the payload of a sandboxed sender would show up. Refs #110."
```

---

### Task 5: Documentation

**Files:**
- Modify: `README.md`
- Modify: `FORKING.md`
- Modify: `ARCHITECTURE.md`

- [ ] **Step 1: README, what the extension watches**

In `README.md`, section "Finder integration", directly after the paragraph
that ends `machine appear immediately without clearing the whole VFS cache.`
(and before `The menu item comes from a FinderSync extension embedded in the app.`)
insert:

```markdown
The extension watches `/Volumes` together with the mount point of every
mounted drive, including drives mounted at a custom location. The app
tells the extension which folders those are whenever a drive mounts or
ejects.
```

- [ ] **Step 2: README, the log query**

Directly after the line
`Until approved, the menu item stays hidden and everything else works.`
insert:

````markdown
If the menu is still missing after approval, look at what the app and
the extension told each other:

```bash
log show --last 30m --predicate 'subsystem BEGINSWITH "org.openmount"'
```

Right after `Watching: /Volumes` the log should list the mount point of
each mounted drive, and a right-click inside a drive should add a
`Finder asked for a menu` line. The output names your drives. If the
mount points are listed but the menu line never appears, Finder is not
matching the folder on your macOS version: please open an issue and
paste that output.
````

- [ ] **Step 3: FORKING.md, the literals a fork renames**

`FORKING.md` indents continuation lines of a bullet with two spaces; keep
that. Replace the five lines

```markdown
  stamped from `bundleIdentifier` by `scripts/build-findersync.sh`, but
  the distributed-notification name the extension posts and the matching
  observer constant in `MountManager` are literal strings; a fork that
  changes the bundle ID should update the notification name pair to
  stay self-consistent. The menu the extension adds to Finder is
  literal too: its title and its one item type the product name
```

with

```markdown
  stamped from `bundleIdentifier` by `scripts/build-findersync.sh`, and
  the extension's log subsystem follows that bundle ID, but the
  distributed-notification names are literal strings that a fork
  changing the bundle ID should rename together to stay
  self-consistent: the refresh pair (`refreshNotification` in
  `Sources/OpenMountFinderSync/FinderSyncExtension.swift` and the
  observer literal in `MountManager.observeFinderSyncRefresh`), and
  the watched-folder pair with its payload key
  (`Sources/OpenMountCore/Services/FinderSyncBridge.swift` on the app
  side; `watchedFoldersNotification`, `requestWatchedFoldersNotification`
  and `foldersKey` in `FinderSyncExtension.swift` on the extension
  side, held equal by pin tests). The menu the extension adds to Finder
  is literal too: its title and its one item type the product name
```

- [ ] **Step 4: FORKING.md, the fork regression tests**

Replace the three lines

```markdown
  the two-line rename does not exercise: `ConfigStoreMoreTests` (App
  Support dir name) and `MountManagerTests` (hosts alias / server name).
```

with

```markdown
  the two-line rename does not exercise: `ConfigStoreMoreTests` (App
  Support dir name), `MountManagerTests` (hosts alias / server name)
  and `FinderSyncBridgeTests` (the watched-folder notification names
  and payload key).
```

- [ ] **Step 5: ARCHITECTURE.md**

Replace the two lines

```markdown
seams: `rcClientFactory`, `onEditDrive`, `pickRefreshFolder`,
`pickKeyFile`, `pickMountDirectory`, `serverNameProvider`.
```

with

```markdown
seams: `rcClientFactory`, `onEditDrive`, `pickRefreshFolder`,
`pickKeyFile`, `pickMountDirectory`, `serverNameProvider`,
`watchedFoldersPublisher`.
```

In the "File organization" block, directly after the line
`    MountManager.swift      ← the orchestrator (engine-agnostic)` add:

```
    FinderSyncBridge.swift  ← the app's half of the FinderSync contract
```

In the same block, replace the line
`  FinderSyncExtension.swift  ← watches /Volumes, posts refresh requests`
with:

```
  FinderSyncExtension.swift  ← watches /Volumes and the mounted drives, posts refresh requests
```

- [ ] **Step 6: Run the gate (it checks punctuation in docs too)**

Run: `./scripts/test.sh`
Expected: exit 0, unchanged: `447 tests in 31 suites` in the core group,
`Coverage: 6156/6156 lines (100.0%)`,
`check-repo-invariants: OK (29 core, 1 app, 40 test, 0 punctuation, 0 pure-oss)`.

- [ ] **Step 7: Commit**

```bash
git add README.md FORKING.md ARCHITECTURE.md
git commit -m "docs: describe the watched-folder contract and its log query" -m "README says what the extension watches and gives the one log command that shows the exchange between the app and the extension. FORKING.md lists the notification names a fork renames and the test that pins them. ARCHITECTURE.md records the new seam, the new file and the extension's behaviour. Refs #110."
```

---

### Task 6: Full verification and hand-off

- [ ] **Step 1: The direct build, as CI runs it**

Run: `./scripts/build.sh release`
Expected: exit 0, last line `Built build/release/OpenMount (release, arm64)`.

- [ ] **Step 2: The app bundle and the extension bundle**

Run: `make app`
Expected: exit 0. The output ends with the built `OpenMount.app` in the
worktree root (gitignored), with the appex embedded. Do not open it.

Run: `./scripts/build-findersync.sh`
Expected: exit 0, last line
`==> Built build/findersync/OpenMountFinderSync.appex (universal)`.

- [ ] **Step 3: The gate, three times in a row**

Run: `./scripts/test.sh` three times.
Expected: exit 0 each time, `447 tests in 31 suites` in the core group,
`Coverage: 6156/6156 lines (100.0%)`,
`Exclusions: 13 entries, 45/55 range-lines`, `check-coverage: OK`. Three
clean runs show the real-delivery tests are stable.

- [ ] **Step 4: The log lines exist in the real unified log**

The test binary just ran both sides. Run:

```bash
/usr/bin/log show --last 20m --predicate 'subsystem BEGINSWITH "org.openmount"' --style compact | grep -E 'Asking the app|Watching:|Finder asked for a menu|watched folder|Refresh click' | head -12
```

Expected: lines from both subsystems, for example
`[org.openmount.app.FinderSync:extension] Asking the app for its watched folders`,
`[org.openmount.app.FinderSync:extension] Watching: /Volumes`,
`[org.openmount.app.FinderSync:extension] Finder asked for a menu (kind 0)`,
`[org.openmount.app:finder] Sending 1 watched folder(s): <a fixture path>`,
`[org.openmount.app:finder] Refresh click arrived without a folder path`.
No `<private>` on any of these lines. (In the harness the extension's
subsystem is the fallback identifier, because the test binary has no
bundle.)

- [ ] **Step 5: Commit hygiene**

Run:

```bash
git status --short
git log --format=%B origin/main..HEAD | grep -ci 'co-authored'
git log --format=%B origin/main..HEAD | LC_ALL=C grep -c -P '[^\x00-\x7F]'
git diff --stat origin/main..HEAD
```

Expected: `git status --short` prints nothing (build outputs are ignored);
the two counts print `0`; the stat lists the files named in Tasks 1 to 5
plus this plan and the spec.

- [ ] **Step 6: STOP. The owner approves the pull request text**

Pushing and opening a pull request are public acts on a public repository.
Show the owner the title and body below and wait for a one-click approval.

Title: `fix: register the app's watched folders in the FinderSync extension`

Body:

```markdown
Fixes the missing "Refresh with OpenMount" menu inside mounted drives for setups where Finder does not treat a mounted volume as a subfolder of `/Volumes` (#110).

## What changes

- The app tells the FinderSync extension which folders to watch: the mount point of every mounted drive, plus `/Volumes` as before. The extension asks for the list when it starts and re-registers only when it changes.
- Both sides log what they do at the default level, so one command shows the whole exchange: `log show --last 30m --predicate 'subsystem BEGINSWITH "org.openmount"'`.
- The extension's source is compiled with `-parse-as-library`, and a test pins the flag. Without it the appex's log handle is never initialized, because the entry point skips the code that does so, and none of the extension's lines reaches the log.

## What does not change

Signing, entitlements, and the one-file appex build. The click is not changed here either, and it has a defect of its own: on macOS 26.3 a click does not reach the app, with v0.8.0 as with this change, because the system discards the click's notification (its sender is sandboxed and sends a payload). The design doc's "Honest limits" has the measurement; the remedy is a separate change.

## Verification

- `./scripts/test.sh`: 610 tests, 100.0% line coverage, 13 exclusion entries (45 range-lines, down from 47), no new exclusion.
- Manual check on macOS 26.3, on a Mac where v0.8.0 shows no item inside one mounted drive, before and after a Finder restart: with this change the item is in the menu of files inside both drives and of a folder, it is still there after a Finder restart, and the log command shows the extension's lines and lists the mounted drives.

## Not yet verified

macOS 27. The reporter's machine is the test for that; the log output decides between the remaining explanations.
```

- [ ] **Step 7: Push and open the pull request (after approval)**

Save the approved body, byte for byte, to `$TMPDIR/om-issue110-pr-body.md`,
then:

```bash
git push -u origin fix/findersync-watched-folders
gh pr create --base main --title "fix: register the app's watched folders in the FinderSync extension" --body-file "$TMPDIR/om-issue110-pr-body.md"
```

Then wait for both CI jobs (`build-and-test`, `attribution-audit`) to be
green. `swift build` and `swift test` run there: they cannot run on the
maintainer's Mac, whose Command Line Tools cannot link the package
manifest (true before this change as well).

---

## After merge (not part of this plan)

The version bump and the release notes are a separate release commit, as
for every earlier release (see `docs/release-runbook.md`; the build fails
closed without `docs/releases/vX.md`). The spec recommends tagging
`v0.8.1-rc1` first, so the reporter's Mac and the owner's macOS 27 machine
can confirm before `v0.8.1`.

---

## Owner verification on macOS 26.3 (not an executor step)

The maintainer's OpenMount is live on the build machine, so only the owner
runs the bundle, when it suits them:

1. `make app` has produced `OpenMount.app` in the worktree root.
2. Quit the running OpenMount from the menu bar. Mounts survive the quit.
3. Launch the built bundle, then in Finder right-click inside a mounted
   drive: the menu item is present.
4. In the `/Volumes` window, right-click a drive: the menu item is present
   there too.
5. Run the README command. After `Asking the app for its watched folders`
   and `Watching: /Volumes` it lists `Watching: /Volumes, /Volumes/<drive>...`
   for every mounted drive, and a right-click adds `Finder asked for a menu`.
6. Click the item once: the log shows `Refresh clicked for <path>` from the
   extension. The app's `Refresh click for <path>` does not follow: macOS
   discards the click's notification, because the sandboxed extension sends
   it with a payload. That defect is older than this change (v0.8.0 sends
   the same way) and is not fixed here; see Honest limits in the spec.

If step 3 fails, stop: the design assumed Finder matches explicit drive
roots, and this Mac is where that assumption is checked.

---

## Spec coverage

| Spec section | Where |
|---|---|
| Contract: two notifications, payload, no payload on the request | Tasks 1 and 2 |
| App side: bridge, pure function, post, closure seam | Tasks 1 and 3 |
| App side: publish on crossing, on deletion, on request; none at launch or from the test-only reset | Tasks 3 and 4 (the reset is untouched) |
| Extension side: literals, pure functions, second initializer, `start()`, register only on change | Task 2 |
| Logging: extension and app lines, the `log show` command | Tasks 2, 3, 4; README in Task 5 |
| Tests 1 to 15 | the map in section 0 |
| Documentation: README, FORKING.md, ARCHITECTURE.md, ledger, script registration | Tasks 1 to 5 |
| Rollout: branch, PR, CI, merge; release commit separate | Task 6 and the owner |

---

## What was validated, and how

On 2026-12-14 the complete set of edits above was applied to a scratch copy
of this branch (`git archive HEAD`, no git metadata) and run:

- `./scripts/test.sh`: exit 0 in 100 seconds. `147 + 15 + 447` tests,
  `Coverage: 6156/6156 lines (100.0%)`, `13 entries, 45/55 range-lines`,
  all invariant checks OK. Run five times in total across the intermediate
  states; the real-delivery tests never failed.
- `./scripts/build.sh release`: `Built build/release/OpenMount (release, arm64)`.
- `./scripts/build-findersync.sh`: `Built .../OpenMountFinderSync.appex (universal)`.
- The `scripts/e2e.sh` source list typechecks with the new file.
- The two-module compile that `swift test` performs was rebuilt by hand
  (`OpenMount`, `OpenMountFinderSync`, then the test target against both,
  with testing enabled and the guarded imports live): no diagnostics.
- The state after Task 3 alone was gated as well: its ledger numbers
  (`668-675`) are the ones the gate reported.
- `/usr/bin/log show` with the README predicate returned every new message
  from both subsystems, paths included.
- Probes recorded in the spec: the controller reads back `nil` without a
  Finder host; an initializer with a default argument does not provide
  `-init`; a `.main`-queue distributed observer fires while an async test
  awaits (three runs of three, about 0.1 s per hop).

Not validated here: anything on macOS 27, and the SwiftPM build on this
machine (see Task 6).

---

## 2026-12-16: the owner's Mac (macOS 26.3)

The owner saw no item with the installed v0.8.0 and asked for a local test
before anything is published. That instruction covers what the hard limits
in section 0 forbid the executor: the fixed bundle was installed in place
of v0.8.0 (kept as a backup bundle) and launched. The app quit and
relaunched on request each time, with the mounts and the rclone processes
unchanged.

- v0.8.0, the control: no item inside `/Volumes/Google Drive 2`, on a file
  and on the empty area, in a 41-hour Finder session and again after a
  Finder restart.
- This change: the item is inside `/Volumes/Google Drive 2` and
  `/Volumes/Google Drive 3`, on files and on a folder.
- This change after a Finder restart, seen twice, each time at the
  first probe after the restart. First fix build, before the log fix:
  Finder restarted at 17:47, and the item was inside a drive at 17:50.
  Build with the click change: Finder restarted at 18:51:12, hosted the
  new extension within a second, the app answered its request and the
  extension applied the new list eleven milliseconds after its first
  line, and the item was inside a drive at 18:57.
- Found by the test and fixed in `d41ed8b`: the extension logged nothing.
  The appex build compiled its single source file as a program's main
  file, whose top-level code initializes file-level constants and never
  runs behind the `_NSExtensionMain` entry point. `-parse-as-library` and
  a pin test (spec test 16) close it. With the rebuilt bundle installed,
  the extension's lines are in the log: `Watching: /Volumes`, `Asking the
  app for its watched folders`, the app's answers, and `Finder asked for
  a menu` at each right-click.
- Found by the test, not changed here: the click's notification is
  discarded by the system, because the sandboxed extension sends it with
  a payload. See Honest limits in the spec. The follow-up at the end of
  this plan is the remedy.
- Gate with the fix: `448 + 15 + 147` tests, `Coverage: 6156/6156`,
  `13 entries, 45/55 range-lines`.

The pictures and logs of that day are not part of the repository; the
owner has them with the report.

---

## Follow-up of 2026-12-16: the click's carriage (a change of its own)

The test on the owner's Mac showed that a click does not reach the app,
with v0.8.0 as with this change (the spec's Honest limits). The remedy is
prepared as a change of its own on top of this branch
(`fix/findersync-click-path`): one commit for the code and its tests, and
commits for its part of the documents, so that it can ship or stay
behind on its own. This branch is complete without it.
Whether it ships is the owner's decision. The spec's addendum of
2026-12-16 is its design.

### What it changes

- `FinderSyncExtension.postRefreshNotification`: the clicked path is the
  notification's `object`, and `userInfo` is nil.
- `MountManager`: the observer passes `notification.object as? String`;
  `handleFinderSyncClick(_:)` takes a `String?`.
- Comments on both sides, and the exclusion ledger: the range of the
  extension's action moves from `121-122` to `122-123`, because the
  comment above it grew by one line. No new entry, and the count stays
  `13 entries, 45/55 range-lines`.

### How it was made

- 17:42, the measurement on an installed build of this branch: the
  extension logged the click, the app logged nothing, and the system's
  record for the extension read `thwarted`. A sandboxed probe bundle then
  showed which posts pass (the spec's addendum).
- 18:24:02, red: the click test required the path in `object` and no
  payload, and failed on both while the extension still sent the payload.
- 18:27:56, red again, a compile error: the app's half had changed the
  handler's argument, and the no-path test still passed a dictionary.
- 18:29:53, green, with both halves.
- 18:35:32, the gate on the stacked tip: `448 + 15 + 147` tests,
  `Coverage: 6156/6156`, `13 entries, 45/55 range-lines`. The first run
  was red for the ledger range above, one line off.

### Checked on the owner's Mac, macOS 26.3

- The built app with this change installed (appex `9fe366eecadd4e2f`);
  the app quit and relaunched on request, with the mounts and the rclone
  processes unchanged.
- Before a Finder restart: the item is in the menu of a file inside each
  of two drives, and the extension logs a menu request for each
  right-click. After the restart: Finder hosts a new extension copy, and
  eleven milliseconds pass from its first line to the app's answer and
  the extension's new list.
- 19:07:44, one real click on the item, in the menu of a file inside a
  drive: `Refresh clicked for /Volumes/<drive>` at 19:07:44.354 from the
  extension, `Refresh click for /Volumes/<drive>` at 19:07:44.359 from
  the app, no `thwarted` line, and no `Folder refresh failed` line.
- 2026-12-17: the owner's own click at 05:56:04, on a folder inside a
  drive: `Refresh clicked for` from the extension, `Refresh click for`
  from the app three milliseconds later, and at 05:56:42 `Folder refresh
  failed for <drive>: The request timed out.` Two refreshes sent by hand
  to the app that day (10:55:17 for the same folder, 11:06:23 for the
  drive's root) complete the picture. While rclone re-reads a folder that
  folder gives no listing: about 18 s for the 594-entry root at 11:06:23,
  and past the limit at 05:56 and 10:55, after which the drive answered
  again about five minutes later. A 22-entry root (11:09:38) showed no
  pause. The app gives each call 30 s, and for a folder inside an NFS drive
  it refreshes the folder's parent first (the drive's root for a folder
  directly inside it),
  then the folder.
- Not observed directly: the refresh itself. rclone writes nothing to its
  log for the call.

### Pull request text (nothing is pushed before the owner approves it)

Title: `fix: carry the FinderSync click's path as the notification's object`

Body:

```markdown
Makes a click on "Refresh with OpenMount" reach the app, on macOS versions that discard a distributed notification that a sandboxed process sends with a payload (macOS 26.3 measured). Found while testing #110 locally.

## What changes

- The FinderSync extension sends the clicked folder's path as the notification's `object`, with no payload. The app reads the path from there.

## Why

A sandboxed process may not put a `userInfo` payload on a distributed notification. macOS 26.3 discards the whole notification when it tries and logs `attempt to post distributed notification ... thwarted by sandboxing`. The extension is sandboxed and sent the path as `userInfo`, so on macOS 26.3 a click did not reach the app from a real install, with v0.7.0 and v0.8.0 as with the watched-folders fix. The test suite could not catch it: its harness is not sandboxed, so the payload was delivered there.

## Verification

- The click test listens at the real notification center and now asserts the path in `object` and an empty payload. The no-path test covers what a release that strips the `object` would deliver.
- `./scripts/test.sh`: 610 tests, 100.0% line coverage, 13 exclusion entries (45 range-lines), no new exclusion.
- A sandboxed probe bundle on macOS 26.3: six posts of six arrived with a string in `object` (paths with accents, CJK characters, an emoji, 1,009 characters, a line break, a quote and a backslash). The same sender's post with a payload was discarded.
- Manual check on macOS 26.3 from a real install: one click on the item, then the extension logged `Refresh clicked for <drive>` and the app logged `Refresh click for <drive>` five milliseconds later, with no discarded-post record and no failure line.

## Not yet verified, one measured limit, and one risk that is not observed

- macOS 27. If it strips the `object` of a sandboxed sender too, the app logs `Refresh click arrived without a folder path`. A file is the fallback behind that.
- The refresh itself leaves no trace in rclone's log, so it was not observed directly. The app logs a failure for every failed refresh, and none was logged for the click above.
- On 2026-12-17 three more refreshes of a drive whose root holds 594 entries reached the app: one by the owner's click on a folder inside the drive (the app logged the click three milliseconds after the extension), two sent by hand through the same notification. One blocked the drive for about 18 seconds and ended without a failure line; two ran past the app's 30 s limit, the app logged `Folder refresh failed for <drive>: The request timed out`, and the drive answered again about five minutes later. While rclone re-reads a folder, that folder gives no listing in Finder, and Finder shows no outcome either way.
- A risk that is not observed: a click can block the app's main thread while a mount gives no answer, because the click handler matches the clicked path against the drives there, and the match resolves the clicked path and the mount path of every configured drive. Matching inside the detached task is left to a follow-up.
```

### Push and open the pull request (after approval)

After the watched-folders pull request has merged, put these commits on
the new `main` (`git rebase --onto origin/main
fix/findersync-watched-folders`), run `./scripts/test.sh` again, then:

```bash
git push -u origin fix/findersync-click-path
gh pr create --base main --title "fix: carry the FinderSync click's path as the notification's object" --body-file "$TMPDIR/om-issue110-click-pr-body.md"
```

`$TMPDIR/om-issue110-click-pr-body.md` holds the approved body, byte for
byte.

### Open after this change (each is the owner's decision)

- A click can block the app's main thread while a mount gives no
  answer: `handleFinderSyncRefresh` matches the clicked path against the
  drives on the main actor, and the match resolves the clicked path and
  the mount path of every configured drive. `FinderSyncBridge` keeps
  path resolution off the main actor for this reason. Not observed: no
  click during a block is on record. On 2026-12-17, after each of the
  two failed refreshes of the 594-entry drive, a listing gave no answer:
  `ls` on its root and on one folder within 20 s after the first, the
  folder within 10 s after the second. The smallest correction matches
  inside the detached task and starts the refresh from there.
- A click on a folder inside an NFS drive waits for its parent first:
  `refreshFolder` refreshes the parent, then the folder. Refreshing the
  clicked folder first would finish most clicks sooner.
- The limit of 30 s per call: a refresh of a folder inside the 594-entry
  drive ran past it twice on 2026-12-17, and the log does not say which of
  the two calls ran out; the one root refresh that was timed took about
  18 s. The drive gives no listing until rclone is done.
- Finder shows no outcome, neither success nor failure. The app logs the
  failure and shows it on the drive's row.
