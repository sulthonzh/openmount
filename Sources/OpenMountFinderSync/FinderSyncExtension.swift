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
/// The appex is entered through `_NSExtensionMain`, not through this
/// file's top-level code, so the build needs `-parse-as-library` or
/// this constant is never initialized (pinned by FinderSyncExtensionTests).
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
/// files: the extension is sandboxed, the main app is not, and only the
/// app's notifications may carry a payload; see postRefreshNotification).
/// The FinderSync framework resolves NSExtensionPrincipalClass
/// ("FinderSyncExtension") through the ObjC runtime before
/// instantiating the class; the @objc name pins the lookup.
/// Without it the class registers only under its Swift-mangled
/// name, the lookup fails, and the extension aborts in begin().
@objc(FinderSyncExtension)
class FinderSyncExtension: FIFinderSync, @unchecked Sendable {
    /// The distributed notification the main app observes. The clicked
    /// path is its `object`; the payload is nil (see postRefreshNotification).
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
    /// The folder list last registered; nil until the first one. Its
    /// writes are ordered, which is what the class's unchecked Sendable
    /// conformance relies on: start() makes the first before it adds
    /// the observer, and every later one is a delivery on the main queue.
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
    /// The path is the notification's `object` and `userInfo` is nil.
    /// Apple documents that a sandboxed sender must post `userInfo` as
    /// nil, and macOS 26.3 discards the whole notification that carries
    /// one ("attempt to post distributed notification ... thwarted",
    /// measured 2026-12-16 with a sandboxed probe sender). That is why
    /// the click never reached the app while the path travelled as
    /// `userInfo`. A string in `object` passes: measured with the same
    /// sender for a plain path and for names with accents, CJK
    /// characters, an emoji, 1,000 characters, an embedded line break,
    /// a quote and a backslash.
    static func postRefreshNotification(path: String) {
        // Tell the main app which folder to refresh. The main app's
        // observer takes the path from the notification's `object`,
        // resolves it to a drive and calls refreshFolder(_:on:).
        log.log("Refresh clicked for \(path, privacy: .public)")
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(rawValue: Self.refreshNotification),
            object: path,
            userInfo: nil,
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
