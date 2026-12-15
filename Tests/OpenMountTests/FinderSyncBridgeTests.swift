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
