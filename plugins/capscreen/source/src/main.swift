// Entry point. No arguments → menu-bar app (MenuBar.swift). Arguments → recorder/CLI helper modes.

import AppKit
import AVFoundation
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

let nsApp = NSApplication.shared
let cliArgs = CommandLine.arguments.filter { !$0.hasPrefix("-psn_") }

if cliArgs.count < 2 || cliArgs[1] == "ui" {
    runMenuBarApp()   // never returns
}

nsApp.setActivationPolicy(.prohibited)   // no Dock icon; switched to .accessory only to show the camera preview

let args = cliArgs
let usage = "usage: capscreen-recorder list | mics | cams | setup | trash <path>… | record <windowID> <out.mp4> "
    + "[--mic <uniqueID> | --no-mic] [--system-audio] [--cam <uniqueID|default>] [--no-preview]"
guard args.count >= 2 else { fail(usage) }

var recorder: Recorder?
var signalSources: [DispatchSourceSignal] = []

switch args[1] {
case "list":
    Task { await listWindows() }
case "mics":
    listDevices(microphones(), defaultID: AVCaptureDevice.default(for: .audio)?.uniqueID)
case "cams":
    listDevices(cameras(), defaultID: AVCaptureDevice.default(for: .video)?.uniqueID)
case "setup":
    Task { await setup() }
case "trash":   // move files to the Trash (restorable with Put Back); used by the web library's Delete
    var failed = false
    for path in args.dropFirst(2) {
        do {
            var out: NSURL?
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &out)
            print("TRASHED \(path)")
        } catch {
            warn("cannot move \(path) to the Trash: \(error.localizedDescription)")
            failed = true
        }
    }
    exit(failed ? 1 : 0)
case "record":
    guard args.count >= 4, let wid = UInt32(args[2]) else { fail(usage) }
    print("PID=\(ProcessInfo.processInfo.processIdentifier)")
    var opt = Options()
    var i = 4
    func value() -> String {
        guard i + 1 < args.count else { fail(usage) }
        i += 1
        return args[i]
    }
    while i < args.count {
        switch args[i] {
        case "--no-mic": opt.mic = nil
        case "--mic": opt.mic = value()
        case "--system-audio": opt.systemAudio = true
        case "--cam": opt.cam = value()
        case "--no-preview": opt.preview = false
        default: fail(usage)
        }
        i += 1
    }
    let url = URL(fileURLWithPath: args[3])
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let r = Recorder(outURL: url, options: opt)
    recorder = r
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler { r.stop() }
        src.resume()
        signalSources.append(src)
    }
    for (sig, action) in [(SIGUSR1, { r.q.async { r.pause() } }), (SIGUSR2, { r.q.async { r.resume() } })] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler(handler: action)
        src.resume()
        signalSources.append(src)
    }
    Task { await r.start(windowID: wid) }
default:
    fail(usage)
}

nsApp.run()
