# OpenMount FinderSync Watched Folders Design

- Date: 2026-12-14
- Status: APPROVED (brainstorming session 2026-12-14; owner approved the six
  design sections)
- Scope: how the FinderSync extension decides which folders it watches, and
  what it logs
- Tracking issue: #110

## Context

OpenMount's FinderSync extension adds "Refresh with OpenMount" to Finder's
right-click menu. Since v0.7.0 it registers a single folder, `/Volumes`, once
in `init()` (`Sources/OpenMountFinderSync/FinderSyncExtension.swift:28`). That
relies on Finder treating every mounted volume as a subfolder of `/Volumes`.
The assumption holds on macOS 26.3 and fails for at least one user on macOS
27.2.1 (issue #110): the extension is enabled, macOS starts the process, and
the menu never appears inside mounted drives.

Apple does not promise the behaviour we rely on. Its documentation says only
that a registered directory covers "all of their subdirectories". An Apple DTS
engineer writes that a broad registration "never worked everywhere", that the
list of folders where Finder Sync does not apply "has only grown over time",
and that the extension point was "specifically designed for cloud storage
data providers which work by designating one (occasionally more) folders as
their folder" (developer.apple.com/forums/thread/766680).

## Verified baseline (2026-12-14)

| Machine | macOS | Build | Menu inside a mounted drive | Menu in the `/Volumes` folder | `dirMap` for our extension |
|---|---|---|---|---|---|
| Maintainer Mac | 26.3 | v0.8.0 | present | present | `file:///Volumes/` |
| Reporter (issue #110) | 27.2.1 | v0.8.0 | absent | not yet reported | empty, then `file:///Volumes/` |

`dirMap` is the folder list Finder caches for each extension under the global
preference key `com.apple.finder.SyncExtensions`.

Update of 2026-12-15 (issue comment 7720524971, posted after the four
diagnostic steps were requested; it does not say which of them were run): the
extension is still enabled under `pluginkit`, Finder itself hosts the process
(`osservice<com.apple.Finder(501)>`, as on the working machine), and `dirMap`
now lists `file:///Volumes/` for our extension, where the first report showed
it empty. The menu is still absent inside mounted drives.

Other verified facts:

- v0.8.0 ships the extension code of v0.7.0 unchanged apart from version
  strings and a test-only refactor of the click handler (diff of the tags).
- `amfid` logging `AppleMobileFileIntegrityError Code=-423` for the ad-hoc
  signed app and appex appears on the working machine too.
- The extension writes no log lines, nothing re-registers folders after
  launch, and no test asserts the registered set.
- Without a Finder host, `FIFinderSyncController.default().directoryURLs`
  reads back `nil` after being set (standalone probe, 2026-12-14). The
  controller forwards to the host and keeps nothing, so the test harness
  cannot observe registrations through it.
- The principal class is created through the Objective-C runtime with its
  zero-argument `init`. A probe (2026-12-14) shows that an initializer with a
  default argument does not provide that `init`: the runtime call then stops
  with "Use of unimplemented initializer 'init()'". A second initializer must
  be additional, and the zero-argument one has to stay.
- `URL.standardizedFileURL` consults the file system for some paths (probe,
  2026-12-14), and `realpath` can block on a dead mount. Neither belongs on
  the main actor of an app that manages network mounts.
- `FIFinderSyncController.directoryURLs` is read-write (SDK header), and
  Apple's only timing rule is "Always set `directoryURLs` when the extension
  starts".
- Several copies of the extension can run at once, each in its own process:
  one for Finder and one more for every Open and Save panel.

## Diagnosis

Three explanations fit the evidence on the reporter's machine. None is
proven:

1. macOS 27 stops a `/Volumes` registration at the volume boundary (the
   reporter's own analysis of Finder's folder tree).
2. Another enabled Finder Sync extension claims `/Volumes` as well;
   ExpanDrive and OneDrive are enabled on that machine. Apple: "If two
   extensions claim the same folder, the Finder makes no attempt to resolve
   that collision and simply picks one".
3. Finder on that machine never received, or no longer keeps, our
   registration; its cached folder list for us is empty.

The evidence of 2026-12-15 rules out the third: Finder has our `/Volumes`
registration, Finder hosts the process, the extension is enabled, and the menu
is still absent inside the drives. The first and the second remain. The
reporter describes the mechanism of the first: in Finder's folder tree a
mounted volume's parent is the Computer node, not `/Volumes`, and Finder
decides containment by walking parents, so a registration of `/Volumes` never
matches a path inside a volume. He did not say whether he read that from a
running Finder or from the binaries. The test that would separate the second
from the first, the other two extensions switched off, has not been reported.

All three call for the same change: register the folders the app actually
mounts, explicitly, and keep them current. Under 1 and 3 that is the fix.
Under 2 it gives Finder an uncontested claim on our own drives. Either way the
extension stops depending on behaviour Apple never promised.

Principles applied:

- Register what the app owns, the way the extension point was designed.
- Depend on the documented contract, not on one macOS version's tolerance.
- Make the boundary observable, so the next report starts with evidence.

Open questions, to be settled by evidence from macOS 27:

- Are explicit drive roots matched on macOS 27? Expected; unverified.
- Should `/Volumes` stay registered once explicit roots exist? It stays in
  this change. If explanation 2 is confirmed, a follow-up drops it.
- Does a click still carry its folder path on macOS 27? See risk R3. On macOS
  26.3 it did not (measured 2026-12-16). The addendum of that day changes the
  click's carriage; the new carriage is unverified on macOS 27.
- Which of the two remaining explanations holds on the reporter's machine?
  The log lines this change adds answer that from his next report.

## Goals

1. "Refresh with OpenMount" appears for folders inside mounted OpenMount
   drives on every supported macOS, including 27.2.1.
2. No behaviour change on macOS 26.3.
3. A user on any macOS can produce evidence with one `log show` command.
4. No new entitlement, signing unchanged, the appex still built from one
   source file.

## Non-goals

- Dropping `/Volumes` from the registered set.
- A toolbar item, or a Finder Service as a second entry point.
- Changing how a click reaches the app.
- Enumerating volumes from inside the sandboxed extension.

## Definition of done

- `./scripts/test.sh` is green and `./scripts/check-coverage.sh` passes
  without a new exclusion that lacks a documented challenge.
- macOS 26.3: the menu is present inside a mounted drive and in the
  `/Volumes` folder, as before, and the log lists the mounted drive's root
  among the watched folders.
- macOS 27: the menu is present inside a mounted drive, and the log shows
  Finder requesting a menu.
- The reporter confirms the menu on macOS 27.2.1 with the other two
  extensions still enabled, or names the condition under which it appears.
- README, FORKING.md and ARCHITECTURE.md describe the new behaviour.

## Design

### Contract

Two distributed notifications, on the channel the click already uses:

| Direction | Name | Payload |
|---|---|---|
| app to extension | `org.openmount.app.watchedFolders` | `userInfo["folders"]`: array of absolute path strings |
| extension to app | `org.openmount.app.requestWatchedFolders` | none |
| extension to app | `org.openmount.app.refreshFolder` (the click) | none; the clicked folder's path is the notification's `object` (see the addendum of 2026-12-16) |

The request carries no payload on purpose. Apple documents that a sandboxed
sender must post `userInfo` as `nil`, and the extension is the sandboxed
side. The app, which is not sandboxed, is free to send the list.

### App side

A new file, `Sources/OpenMountCore/Services/FinderSyncBridge.swift`, owns the
app's half of the contract:

- `watchedFolders(in:phases:)`: a pure function returning the stored
  `mountPath` of every drive whose phase is `.mounted`, in store order. It
  forwards absolute paths only and does nothing else to them: no
  `realpath`, no standardization, no trimming, no file system access,
  because this runs on the main actor.
- `post(folders:)`: posts the notification with `deliverImmediately: true`.
- The two names and the payload key, as constants.

`MountManager` publishes at every change of the mounted set:

- in `updateRuntime`, the single funnel for runtime state, when a drive's
  phase crosses into or out of `.mounted`;
- after a drive is deleted, which removes its runtime with a direct
  dictionary write;
- when the extension's request arrives, through an observer beside the
  existing one for `refreshFolder`.

There is no publish at launch. A real launch adopts or mounts drives, which
crosses `.mounted` and publishes; a launch that finds nothing mounted has
nothing to send, and the extension then keeps `/Volumes`.

The send is a closure seam with a production default (ARCHITECTURE.md,
Rule 4). Tests replace it with a recorder and never depend on timing.

### Extension side

`FinderSyncExtension` keeps its zero-argument `init`, which the FinderSync
framework needs. It gains:

- literals for the two names and the key. The appex is built from this one
  file and cannot import app code, so pin tests keep both sides equal, as the
  existing `refreshNotification` test does.
- `folders(fromUserInfo:)`: a pure function that returns the string array
  stored under the key, dropping every element that is not a string.
- `watchedDirectoryURLs(forFolders:)`: a pure function that turns those
  strings into file URLs with `URL(fileURLWithPath:)` and nothing more. Only
  absolute, non-empty strings count, duplicates are removed, and `/Volumes`
  is always included.
- a second initializer, `init(register:)`, whose closure receives every set
  of URLs the extension registers. The production default assigns
  `FIFinderSyncController.default().directoryURLs`. The harness needs this
  seam because the controller cannot be read back without a host. It does
  not start the extension: `start()` runs the start-up sequence, so tests
  of the registration logic run without a live observer.
- `start()`: the start-up sequence below. The zero-argument initializer
  calls it.
- at start: register `/Volumes`, log it, observe `watchedFolders`, then post
  the request.
- on `watchedFolders`: register the new set only when the folder list
  differs from the last one applied. A payload without a usable folder list
  counts as no folders, which leaves `/Volumes` as the only registered
  folder.

Every copy of the extension asks and registers on its own. The app's answer
is a broadcast, so all copies converge.

### Logging

Default level only. Apple keeps `default`, `error` and `fault` on disk; `info`
and `debug` are not stored without a configuration change.

Extension, subsystem = `Bundle.main.bundleIdentifier` (the appex identifier,
stamped at build time), category `extension`:

- at start, the folders first registered;
- each change of the watched set, with every folder;
- each menu request from Finder, with the menu kind;
- each click, with the path.

App, category `finder` in `Utilities.swift`:

- each request answered, and each send, with the number of folders;
- each click received, stating whether a path arrived.

One command then shows the whole story on a user's machine:

```bash
log show --last 30m --predicate 'subsystem BEGINSWITH "org.openmount"'
```

The extension's lines need one build flag. The appex is entered through
`_NSExtensionMain`, never through the top-level code of its single source
file, and in a main-file build that code is what initializes a file-level
constant. The log handle is one. `scripts/build-findersync.sh` therefore
passes `-parse-as-library`, and a test pins the flag, because the test
harness compiles the same file as part of a library and cannot tell the
two builds apart. Without the flag the first build installed on a real Mac
(2026-12-16) logged nothing from the extension.

### Tests

Written first, failing, then made to pass. Data-driven cases carry the
logic; the tests themselves contain none.

Extension, in `FinderSyncExtensionTests`:

1. The two names and the key equal the app's constants.
2. The principal class still exposes a zero-argument `init` and can be
   instantiated through the Objective-C runtime.
3. Payload to folders: missing key, wrong type, non-string elements.
4. Folders to URLs: none, one, several, duplicates, empty strings, relative
   paths; `/Volumes` is always present.
5. At start the extension registers `/Volumes`.
6. Folders arrive: it registers `/Volumes` plus the folders. The same
   folders again: no further registration. A later empty list returns it to
   `/Volumes` only.
7. At start the extension posts the request.
8. The app's notification arrives: the folders are registered.

Test 8 uses real delivery through the notification center with a bounded
wait, the same shape as the existing click test.

App, in `FinderSyncBridgeTests` and `MountManagerTests`:

9. Only mounted drives are listed, in store order; mounting, unmounting and
   failed drives are left out.
10. Mounting a drive publishes its folder; unmounting publishes without it.
11. Deleting a mounted drive publishes without it.
12. The extension's request is answered with the current folders.
13. The post reaches a real observer with the folder list
    (`FinderSyncBridgeTests`).
14. With no publisher injected, mounting reaches a real observer: the
    production wiring end to end (`MountManagerTests`).
15. A click with a path dispatches the refresh; without one it only logs
    (`MountManagerTests`).
16. The build script compiles the extension's source with
    `-parse-as-library` (`FinderSyncExtensionTests`; added 2026-12-16, see
    Logging).

Tests 8, 12, 13 and 14 use real delivery through the notification center
with a bounded wait, the same shape as the existing click test. Tests that
listen assert that an entry arrived, never an exact count, because other
tests publish real notifications on the same channel at the same time.

### Documentation

- README, "Finder integration": what the extension watches, and the `log
  show` command under troubleshooting.
- FORKING.md: the extension's literals now include the two names and the
  key.
- ARCHITECTURE.md: `FinderSyncBridge.swift` in the file organization, and
  the extension's description updated.
- `scripts/coverage-exclusions.txt`: re-derive the `MountManager.swift`
  trampoline range if its lines move.
- `scripts/build.sh`, `scripts/test.sh`, `scripts/e2e.sh`: register the new
  source file and the new test file.

### Alternatives considered

- A toolbar item, or a Finder Service. Both would work wherever folder
  matching fails, and both add a second entry point to the interface. Kept
  as the fallback if explicit roots do not match on macOS 27 (risk R2).
- The extension lists mounted volumes itself. It would claim volumes that
  belong to other apps, which is the collision Apple warns about, and it
  cannot know a custom mount path. Kept as a fallback for risk R1.
- The app writes the list to a file. Needs a new entitlement. Kept as a
  fallback for risk R1.
- Drop `/Volumes` now. Would remove the collision in explanation 2, at the
  cost of removing the only registration that works today on macOS 26.3
  before the app answers. Deferred until the evidence names the cause.

### Rollout

Branch from `main`, pull request, CI (`build-and-test`, `attribution-audit`),
merge. The version bump and the release notes are a separate release commit,
as for every earlier release.

`docs/release-runbook.md` does not require a release candidate for a bug fix.
This fix cannot be verified on macOS 27 before someone there runs it, so the
recommendation is to tag `v0.8.1-rc1` first, let the reporter and a macOS 27
machine confirm, and then tag `v0.8.1`.

## Risks and mitigations

| # | Risk | How it shows up | Fallback |
|---|---|---|---|
| R1 | The sandboxed extension does not receive the app's notification. Apple documents no restriction on a sandboxed observer; it is unverified. | The log shows the start line and no later change. | Hand the list over through a file under a read-only home-relative exception, or let the extension list mounted volumes itself. |
| R2 | macOS 27 does not match explicit drive roots either. | The log shows no menu request. | A Finder Service that does not depend on folder matching. |
| R3 | The click loses its path. Apple documents that a sandboxed sender must post no `userInfo`; the click relied on it arriving. Measured on macOS 26.3 on 2026-12-16: the system discards that notification, so the risk is not specific to macOS 27. | The extension logs the click and the app logs none. | Applied by the addendum of 2026-12-16: the path is the notification's `object`, with no payload. A file is the fallback behind that. |
| R4 | A regression on macOS 26.3. | The two-right-click check fails on the pre-release. | Revert. `/Volumes` stays registered, so the old path is unchanged. |
| R5 | The two real-delivery tests are slow or flaky on CI. | A red CI run. | A bounded wait, then a ledger entry with challenge evidence if a line stays uncovered. |

## Honest limits

- Nothing in this change is verified on macOS 27 until a build runs there.
  It is the best candidate under every explanation that fits the evidence,
  not a proven fix.
- A custom mount root reached through a symbolic link is registered by its
  configured path, not its resolved one. Such drives had no menu before
  either, because `/Volumes` never covered them.
- The registered set follows the app's phase state. A drive unmounted behind
  the app's back stays registered until the next health check notices.
- The extension still registers `/Volumes`. If another extension claims the
  same folder, one of the two loses there; this change only makes sure our
  own drives are not lost with it.
- The notification channel is open to every process in the login session;
  `DistributedNotificationCenter` has no sender check. A local process can
  post a folder list of its own, so the extension may watch folders that are
  not ours, or fall back to `/Volumes` alone until the app's next publish.
  It cannot make the app act on a drive it does not own: a click is matched
  against the configured drives before anything runs. The refresh
  notification had the same exposure before this change.
- The test suite posts through the real distributed notification center. On a
  machine where a build with this change is installed, the running extension
  applies the fixture paths the suite sends, so the menu inside drives may be
  missing until the app sends the real list again. Mount or unmount a drive
  in the app, or relaunch it, to restore it.
- A click does not reach the app on macOS 26.3, with or without this change.
  The click posts its folder path as `userInfo`, and the system discards a
  distributed notification that a sandboxed process sends with a payload: at
  the click of 2026-12-16 the extension's own record reads `attempt to post
  distributed notification ... thwarted`, and the same notification, posted
  by hand from outside the sandbox two minutes later, reached the app. The
  defect is older than this change; v0.8.0 posts the same way. The addendum
  of 2026-12-16 changes the carriage; this limit describes the state before
  it.
- How fast Finder shows the menu inside a drive after a fresh registration
  rests on two observations of 2026-12-16, each made at the first probe
  after a Finder restart: three minutes (the first fix build) and about
  six minutes (the build with the click change). Finder's own record of
  the registered folders follows the extension late, from seconds to
  minutes.
- A refresh is rclone's work, and while rclone re-reads a folder that
  folder gives no listing in Finder. The time grows with the folder:
  measured on 2026-12-17, about 18 s for a drive root with 594 entries,
  and no visible pause for one with 22. Twice that day a refresh of a
  folder inside that drive ran past the app's limit of 30 s per call; the
  log does not say which of the two calls ran out. The app logged `Folder
  refresh failed`, and the drive answered again about five minutes later;
  the cause of those minutes is not established.
  Finder shows no outcome either way. Neither change alters this.

## Addendum of 2026-12-16: the click's carriage (a change of its own)

The test on the owner's Mac found that a click does not reach the app (see
Honest limits). That defect predates this change, and its remedy is not part
of it. The remedy is a change of its own, stacked on this change, and it
ships as a pull request of its own only on the owner's decision. This
section is its design. The non-goal "Changing how a click reaches the app"
describes this change, not the follow-up.

### Measurement, macOS 26.3, 2026-12-16

- A sandboxed sender may not put a `userInfo` payload on a distributed
  notification. When it tries, the system discards the whole notification
  and logs `attempt to post distributed notification ... thwarted by
  sandboxing` for the sender. So every real click ended at the extension:
  it logged `Refresh clicked for <path>`, and the app logged nothing.
- A sandboxed sender's post without a payload arrives, and so does a post
  whose `object` is a string. Measured with a sandboxed probe bundle, six
  posts of six arrived with a string in `object`: paths with accents,
  CJK characters, an emoji, 1,009 characters, an embedded line break, a
  quote and a backslash. The same sender's post with a
  `userInfo` was discarded.
- The test suite could not catch this: its harness is not sandboxed, and a
  payload is delivered there. The click test passed while the click did not
  work from a real install.

### Change

The contract table above already shows it: the clicked folder's path is the
notification's `object`, and `userInfo` is nil.

- `FinderSyncExtension.postRefreshNotification` posts `object: path,
  userInfo: nil`. Nothing else in the extension moves.
- `MountManager.observeFinderSyncRefresh` passes
  `notification.object as? String` to `handleFinderSyncClick(_:)`, whose
  argument is now `String?`. A path that is not a string is the no-path
  case: it logs a warning and refreshes nothing.
- What follows is unchanged: the path is matched against the configured
  drives before anything runs, and the app logs
  `Refresh click for <path>` at the default level.

### Tests

Two existing tests carry the change. The click test was changed first and
failed while the extension still sent the payload.

- `postedNotificationCarriesTheFolderPath` (`FinderSyncExtensionTests`)
  listens at the real notification center and now records the
  notification's `object` and whether it has a payload. It requires the
  path and "no payload", and fails on "has a payload".
- `handleFinderSyncClickDispatchesAPathAndOnlyLogsWithoutOne`
  (`MountManagerTests`, spec test 15) calls the handler with `nil` (it only
  logs) and with the path (it dispatches). The `nil` is what a release
  that strips the `object` of a sandboxed sender would deliver.

The real-delivery test cannot show the sandbox's behaviour, because the
harness is not sandboxed. It pins the carriage, so that the payload does
not return unnoticed.

### Checked on the owner's Mac, macOS 26.3, 2026-12-16

With the built app installed, one click on "Refresh with OpenMount" in the
menu of a file inside a mounted drive: the extension logged
`Refresh clicked for /Volumes/<drive>` and the app logged
`Refresh click for /Volumes/<drive>` five milliseconds later. The log held
no `thwarted` line for the extension, and no
`Folder refresh failed`, which the app logs for every failed refresh.

### Limits of the follow-up

- The new carriage is measured on macOS 26.3 only.
- rclone writes nothing to its log for a refresh call, so the refresh
  itself was not observed directly. Observed are the handover into the
  app's refresh routine and the absence of a failure line.
- If a release strips the `object` of a sandboxed sender as well, the
  symptom is explicit: the extension logs `Refresh clicked for <path>` and
  the app logs `Refresh click arrived without a folder path`. A file in a
  place both processes can reach is the fallback behind that.
- On macOS 26.3, with the menu fix alone a sandboxed process could not
  make the app refresh a folder, because its post could not carry the
  path. It can now, and the effect is the same as for an unsandboxed
  process: a refresh of a folder inside a mounted drive or of its root,
  which can stall that drive while it runs.
- A click can block the app's main thread while a mount gives no
  answer: `handleFinderSyncRefresh` matches the clicked path against the
  drives on the main actor, and the match resolves the clicked path and
  the mount path of every configured drive, which `FinderSyncBridge`
  avoids for this reason. Not observed: no click during a block is on
  record. The match belongs in the detached task; that is left to a
  follow-up.
