// SPDX-License-Identifier: MIT
// SPDX-FileCopyrightText: Copyright (c) 2026 OpenMount contributors
import Foundation

#if canImport(OpenMount)
@testable import OpenMount
#endif

/// Hermetic test fixtures: per-test temp directory trees and fake-binary
/// scripts. Everything lives under the system temp dir; tests never touch
/// the real /Volumes or system binaries (the injected SystemBinaries
/// table points here).
struct Fixtures {
    let root: URL
    /// Set by tests that intentionally leave fake daemons running at
    /// teardown (stale-mount and exit-watcher scenarios): cleanup then
    /// runs the detached leak-kill shell. Default false - running it for
    /// every test spawned 400+ shells per suite and stalled the 2-core
    /// CI runner.
    var killsLeakedProcessesOnCleanup = false

    init() {
        ExitProbe.arm()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("om-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    var configStore: URL { root }

    /// Emulates rclone's RC configuration path: the request payload is
    /// recorded as one JSON line in config-requests.log (what the real
    /// writer POSTs to the authenticated rcd endpoint), and the ONLY
    /// rclone invocation is the realistic rcd spawn. Parameters never
    /// touch argv - the property the production RC write guarantees.
    @MainActor
    func writeFakeConfiguration(_ binary: URL, _ config: URL, _ request: RcloneConfigRequest) async throws {
        let log = root.appendingPathComponent("config-requests.log")
        let line = (try? JSONEncoder().encode(request)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let existing = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        try? (existing + line + "\n").write(to: log, atomically: true, encoding: .utf8)
        let result = try await Shell.run(binary, ["--config", config.path, "rcd", "--rc-addr", "127.0.0.1:0"], timeout: 30)
        guard result.succeeded else {
            throw RcloneError.configWriteFailed(remote: request.name, output: result.stderr)
        }
    }

    /// Decoded view of one recorded RC configuration request: the test
    /// mirror of RcloneConfigRequest's JSON wire shape.
    struct RecordedConfigRequest: Decodable {
        struct Options: Decodable {
            let obscure: Bool
            let nonInteractive: Bool
            let noOutput: Bool
        }
        let name: String
        let type: String?
        let parameters: [String: String]
        let opt: Options
    }

    /// Recorded RC configuration requests (one JSON line per write).
    func configRequests() -> [RecordedConfigRequest] {
        let log = root.appendingPathComponent("config-requests.log")
        guard let data = try? Data(contentsOf: log),
              let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            try? JSONDecoder().decode(RecordedConfigRequest.self, from: Data(line.utf8))
        }
    }

    /// Directory of fake executables for SystemBinaries injection. Each
    /// script is written under root/fake-bin/ with mode 755.
    @discardableResult
    func fakeBinaries(_ scripts: [String: String]) -> SystemBinaries {
        let bin = root.appendingPathComponent("fake-bin")
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for (name, body) in scripts {
            let url = bin.appendingPathComponent(name)
            try? body.data(using: .utf8)?.write(to: url)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return SystemBinaries(
            diskutil: bin.appendingPathComponent("diskutil").path,
            umount: bin.appendingPathComponent("umount").path,
            mount: bin.appendingPathComponent("mount").path,
            mountNfs: bin.appendingPathComponent("mount_nfs").path,
            pgrep: bin.appendingPathComponent("pgrep").path,
            ps: bin.appendingPathComponent("ps").path,
            xattr: bin.appendingPathComponent("xattr").path,
            unzip: bin.appendingPathComponent("unzip").path,
            osascript: bin.appendingPathComponent("osascript").path,
            brewSearchPaths: [bin.appendingPathComponent("brew").path],
            rcloneSearchPaths: [bin.appendingPathComponent("rclone").path],
            environmentPath: "",
            fuseTSearchPaths: [bin.appendingPathComponent("fuse-t-present").path],
            macFUSEPaths: [bin.appendingPathComponent("macfuse-present").path]
        )
    }

    /// Fake rclone: logs each invocation (arguments, one line per run) and
    /// prints the given stdout lines, exiting with the given code. Used as
    /// RcloneService.updateBinary() input so service-level tests exercise
    /// REAL process spawning end to end.
    func fakeRclone(stdout: [String] = [], exitCode: Int32 = 0, slowSeconds: Double = 0) -> URL {
        let url = root.appendingPathComponent("fake-rclone")
        var body = """
        #!/bin/bash
        echo "$@" >> "\(root.path)/rclone-calls.log"

        """
        if slowSeconds > 0 {
            body += "sleep \(slowSeconds)\n"
        }
        for line in stdout {
            body += "echo '\(line)'\n"
        }
        body += "exit \(exitCode)\n"
        try? body.data(using: .utf8)?.write(to: url)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// Recorded rclone invocation argument lines (one per run).
    func rcloneCalls() -> [String] {
        let log = root.appendingPathComponent("rclone-calls.log")
        guard let data = try? Data(contentsOf: log),
              let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    /// Tears the fixture down: kills any process this fixture leaked, clears
    /// the uchg flags the fake rclone uses to emulate VFS locking, then
    /// deletes the tree. System binaries are called by absolute path so the
    /// SystemBinaries injection cannot redirect these cleanup calls.
    func cleanup() {
        // Evidence probe (branch test/evidence-dnc-macos-27 only): the removal is a
        // synchronous walk of the fixture tree; record when it starts and how long it takes.
        let probeStarted = Date()
        let probeOnMain = Thread.isMainThread
        print("FX-PROBE cleanup start | root \(root.lastPathComponent) | epoch \(probeStarted.timeIntervalSince1970) | main thread \(probeOnMain)")
        defer {
            let probeTook = Date().timeIntervalSince(probeStarted)
            print("FX-PROBE cleanup end | root \(root.lastPathComponent) | after \(probeTook) s | main thread \(probeOnMain)")
        }
        // Fast path: remove the tree now (the common unlocked case).
        try? FileManager.default.removeItem(at: root)
        guard killsLeakedProcessesOnCleanup else { return }
        // Fire-and-forget shell: clear uchg flags, TERM any process whose
        // command line references this root (the UUID makes matches
        // exact), 0.3 s grace, KILL survivors, remove what is left. The
        // heavy work runs in ONE detached system process so the main
        // actor is never blocked (a synchronous waitUntilExit per
        // cleanup once stalled parallel suites on the CI runner).
        // Stale-mount tests intentionally leak fake rclone daemons;
        // without this they reparent to launchd and accumulate (376
        // leaked daemons once drove the host load average to 108).
        let script = "chflags -R nouchg '\''\(root.path)\''\' 2>/dev/null; pids=$(pgrep -f \"\(root.path)\"); [ -n \"$pids\" ] && kill -TERM $pids; sleep 0.3; pids=$(pgrep -f \"\(root.path)\"); [ -n \"$pids\" ] && kill -KILL $pids; rm -rf '\''\(root.path)\''\'; exit 0"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

}


/// Evidence probe (branch test/evidence-dnc-macos-27 only). Some samples of the suite
/// end with no result line and no error from anyone. When the process leaves through
/// exit(), this writes the stack of the exiting thread, innermost frame first, to
/// standard error and to the file named by OM_EXIT_PROBE_LOG. A process killed by a
/// signal never reaches it. The first fixture of the process arms it, once: a static
/// constant of Swift runs its initializer the first time it is read, on one thread.
enum ExitProbe {
    private static let armed: Void = {
        let registered = atexit { () -> Void in
            let when = Date().timeIntervalSince1970
            let stack = Thread.callStackSymbols.joined(separator: "\n")
            let text = "EXIT-PROBE the process is leaving through exit() at epoch \(when); pid \(ProcessInfo.processInfo.processIdentifier); stack of the exiting thread, innermost frame first:\n"
                + stack + "\nEXIT-PROBE end\n"
            let data = Data(text.utf8)
            try? FileHandle.standardError.write(contentsOf: data)
            if let path = ProcessInfo.processInfo.environment["OM_EXIT_PROBE_LOG"] {
                let url = URL(fileURLWithPath: path)
                if let handle = try? FileHandle(forWritingTo: url) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                    try? handle.close()
                } else {
                    try? data.write(to: url)
                }
            }
        }
        _ = registered
    }()

    static func arm() {
        _ = armed
    }
}
