// SPDX-License-Identifier: MIT
// SPDX-FileCopyrightText: Copyright (c) 2026 OpenMount contributors
//
// Evidence probe: which observer registrations receive a distributed
// notification on this system. Standalone, Foundation only, no package:
//
//   swiftc -swift-version 5 dnc-probe.swift -o dnc-probe && ./dnc-probe
//
// Each cell registers one observer, posts one notification with
// deliverImmediately true, and waits a few seconds. The main thread runs
// its run loop the whole time, as it does under a test host. Poster mode
// (`--post <cell> [payload]`) posts from a fresh process and exits, which
// is the cross-process hop the app and the extension use.

import Foundation

let center = DistributedNotificationCenter.default()
let waitSeconds = 5.0

func report(_ text: String) {
    print("PROBE " + text)
    fflush(stdout)
}

func shell(_ command: String) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    do {
        try process.run()
    } catch {
        return "could not run"
    }
    process.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}

// Poster mode: one post from this process's main thread, then exit.
let arguments = CommandLine.arguments
if arguments.count >= 3, arguments[1] == "--post" {
    let name = Notification.Name("org.openmount.probe." + arguments[2])
    let payload: [AnyHashable: Any]? = arguments.count > 3 ? ["folders": ["/Volumes/Probe"]] : nil
    center.postNotificationName(name, object: nil, userInfo: payload, deliverImmediately: true)
    Thread.sleep(forTimeInterval: 1.0)
    exit(0)
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var hits = 0
    private var withFolders = 0

    func note(hasFolders: Bool) {
        lock.lock()
        hits += 1
        if hasFolders {
            withFolders += 1
        }
        lock.unlock()
    }

    var snapshot: (hits: Int, withFolders: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (hits, withFolders)
    }
}

final class TokenHolder: @unchecked Sendable {
    var token: NSObjectProtocol?
}

enum PostSource: String {
    case mainThread = "post-main-thread"
    case backgroundThread = "post-background-thread"
    case childProcess = "post-child-process"
}

struct Cell {
    let registerOnMain: Bool
    let useMainQueue: Bool
    let postSource: PostSource
    let withPayload: Bool

    var name: String {
        (registerOnMain ? "register-main" : "register-background")
            + (useMainQueue ? "|queue-main" : "|queue-nil")
            + "|" + postSource.rawValue
            + (withPayload ? "|payload" : "|no-payload")
    }
}

var finished = false

func finish() {
    DispatchQueue.main.async {
        finished = true
        CFRunLoopStop(CFRunLoopGetMain())
    }
}

func run(_ cells: [Cell]) {
    guard let cell = cells.first else {
        report("DONE")
        finish()
        return
    }
    let counter = Counter()
    let holder = TokenHolder()
    let name = Notification.Name("org.openmount.probe." + cell.name)
    let payload: [AnyHashable: Any]? = cell.withPayload ? ["folders": ["/Volumes/Probe"]] : nil
    // Written the way the app and its tests write it: `.main` or `nil`, never a typed variable
    // (on these SDKs the parameter is an OperationQueue, so `.main` is OperationQueue.main).
    let register: @Sendable () -> Void = {
        let receive: @Sendable (Notification) -> Void = { note in
            counter.note(hasFolders: note.userInfo?["folders"] != nil)
        }
        if cell.useMainQueue {
            holder.token = center.addObserver(forName: name, object: nil, queue: .main, using: receive)
        } else {
            holder.token = center.addObserver(forName: name, object: nil, queue: nil, using: receive)
        }
    }
    (cell.registerOnMain ? DispatchQueue.main : DispatchQueue.global()).async(execute: register)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
        switch cell.postSource {
        case .mainThread:
            DispatchQueue.main.async {
                center.postNotificationName(name, object: nil, userInfo: payload, deliverImmediately: true)
            }
        case .backgroundThread:
            DispatchQueue.global().async {
                center.postNotificationName(name, object: nil, userInfo: payload, deliverImmediately: true)
            }
        case .childProcess:
            let process = Process()
            process.executableURL = URL(fileURLWithPath: arguments[0])
            process.arguments = ["--post", cell.name, cell.withPayload ? "payload" : "none"]
            try? process.run()
        }
        let started = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + waitSeconds) {
            let state = counter.snapshot
            let line = cell.name + (state.hits > 0 ? "|delivered" : "|NOT-delivered")
                + "|hits " + String(state.hits)
                + "|with-folders " + String(state.withFolders)
                + "|waited " + String(format: "%.1f", Date().timeIntervalSince(started)) + "s"
            report("CELL " + line)
            if let token = holder.token {
                center.removeObserver(token)
            }
            run(Array(cells.dropFirst()))
        }
    }
}

var cells: [Cell] = []
for registerOnMain in [true, false] {
    for useMainQueue in [true, false] {
        for postSource in [PostSource.mainThread, .backgroundThread, .childProcess] {
            for withPayload in [true, false] {
                cells.append(Cell(registerOnMain: registerOnMain, useMainQueue: useMainQueue, postSource: postSource, withPayload: withPayload))
            }
        }
    }
}
report("system " + ProcessInfo.processInfo.operatingSystemVersionString)
report("launchd session (launchctl managername): " + shell("launchctl managername"))
report("user " + NSUserName() + " uid " + String(getuid()))
report("distnoted: " + shell("pgrep -lx distnoted || echo not-running"))
report("cells " + String(cells.count))
DispatchQueue.global().async {
    run(cells)
}
while !finished {
    CFRunLoopRunInMode(CFRunLoopMode.defaultMode, 5, false)
}
