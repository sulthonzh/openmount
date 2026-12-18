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
/// The click travels the other way, from the sandboxed extension: its
/// path is the notification's `object`, because a sandboxed sender may
/// not post a `userInfo` payload (MountManager.observeFinderSyncRefresh).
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
