// capscreen menu-bar app: status item + popover (controls, sources) + window picker + global hotkeys.
//
// It never records by itself: every action runs bin/capscreen (the same CLI Claude and the terminal use),
// and status is read from .capscreen/current. So a recording started anywhere shows up here, and vice versa.
// Styled with the FK Prompts style guide: Cream, Ink text and 1.5px Ink lines, solid colour blocks,
// Hanken Grotesk + JetBrains Mono, no gradients or shadows.

import AppKit
import AVFoundation
import Carbon.HIToolbox
import CoreText
import ScreenCaptureKit
import ServiceManagement
import SwiftUI

// MARK: - Brand

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255, opacity: 1)
    }
}

enum Brand {
    static let cream = Color(rgb: 0xF9F5EC)
    static let ink = Color(rgb: 0x141414)
    static let white = Color.white
    static let teal = Color(rgb: 0x3AAFA9)
    static let pink = Color(rgb: 0xF2A2C4)
    static let orange = Color(rgb: 0xF39A34)
    static let coral = Color(rgb: 0xEF7766)
    static let butter = Color(rgb: 0xF9DC9E)
    static let mint = Color(rgb: 0x8FD3BE)
    static let line: CGFloat = 1.5
    static let nsCream = NSColor(srgbRed: 0xF9 / 255, green: 0xF5 / 255, blue: 0xEC / 255, alpha: 1)
    static let nsCoral = NSColor(srgbRed: 0xEF / 255, green: 0x77 / 255, blue: 0x66 / 255, alpha: 1)
}

extension Font {
    static func hanken(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Hanken Grotesk", size: size).weight(weight)
    }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .custom("JetBrains Mono", size: size).weight(weight)
    }
}

func registerBrandFonts() {
    for name in ["HankenGrotesk", "JetBrainsMono"] {
        if let url = Bundle.main.url(forResource: name, withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

/// Solid colour block with an Ink outline: the guide's basic building block.
struct Block<Content: View>: View {
    var fill: Color
    var content: () -> Content
    init(_ fill: Color, @ViewBuilder content: @escaping () -> Content) { self.fill = fill; self.content = content }
    var body: some View {
        content().background(fill).overlay(Rectangle().stroke(Brand.ink, lineWidth: Brand.line))
    }
}

/// An SF Symbol sitting centred on a small colour block (icons never float).
struct IconBlock: View {
    var symbol: String
    var fill: Color
    var size: CGFloat = 30
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundColor(Brand.ink)
            .frame(width: size, height: size)
            .background(fill)
            .overlay(Rectangle().stroke(Brand.ink, lineWidth: Brand.line))
    }
}

struct InkDivider: View {
    var body: some View { Rectangle().fill(Brand.ink).frame(height: Brand.line) }
}

struct SectionLabel: View {
    var text: String
    var body: some View { Text(text.uppercased()).font(.mono(10, .semibold)).foregroundColor(Brand.ink.opacity(0.65)) }
}

struct BlockButtonStyle: ButtonStyle {
    var fill: Color
    var big = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.hanken(big ? 16 : 14, .bold))
            .foregroundColor(Brand.ink)
            .padding(.vertical, big ? 12 : 8)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .background(fill.opacity(configuration.isPressed ? 0.75 : 1))
            .overlay(Rectangle().stroke(Brand.ink, lineWidth: Brand.line))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}

struct LinkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.hanken(12, .semibold))
            .foregroundColor(Brand.ink.opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4))
            .underline(enabled)
            .contentShape(Rectangle())
    }
}

/// Square ON/OFF switch: Mint when on, White when off.
struct BlockToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                configuration.label
                Spacer(minLength: 8)
                Text(configuration.isOn ? "ON" : "OFF")
                    .font(.mono(10, .bold))
                    .foregroundColor(Brand.ink)
                    .frame(width: 42, height: 22)
                    .background(configuration.isOn ? Brand.mint : Brand.white)
                    .overlay(Rectangle().stroke(Brand.ink, lineWidth: Brand.line))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Paths and CLI

enum Paths {
    static let binDir = Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent()
    static let root = binDir.deletingLastPathComponent()
    static let cli = binDir.appendingPathComponent("capscreen")
    static let state = root.appendingPathComponent(".capscreen/current")
    static let recordings = root.appendingPathComponent("recordings")
}

struct CLIResult { let status: Int32; let out: String; let err: String }

/// Runs bin/capscreen synchronously (call off the main thread).
func runCLI(_ args: [String]) -> CLIResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/bash")
    p.arguments = [Paths.cli.path] + args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    p.environment = env
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return CLIResult(status: -1, out: "", err: error.localizedDescription) }
    let o = out.fileHandleForReading.readDataToEndOfFile()
    let e = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return CLIResult(status: p.terminationStatus, out: String(decoding: o, as: UTF8.self), err: String(decoding: e, as: UTF8.self))
}

// MARK: - Recording state (shared with the CLI via .capscreen/current)

struct RecState: Equatable {
    var pid: Int32 = 0
    var file = ""
    var windowID = ""
    var app = ""
    var started: Double = 0
    var mic = ""
    var systemAudio = ""
    var camera = ""
    var pausedSince: Double?
    var pausedTotal: Double = 0
    var windowTitle = ""
    var paused: Bool { pausedSince != nil }

    func elapsed(now: Double = Date().timeIntervalSince1970) -> Double {
        var e = now - started - pausedTotal
        if let p = pausedSince { e -= now - p }
        return max(0, e)
    }

    static func read() -> RecState? {
        guard let text = try? String(contentsOf: Paths.state, encoding: .utf8) else { return nil }
        let l = text.components(separatedBy: "\n")
        func line(_ i: Int) -> String { i < l.count ? l[i] : "" }
        guard let pid = Int32(line(0)), pid > 0, kill(pid, 0) == 0 else { return nil }
        var s = RecState()
        s.pid = pid
        s.file = line(1); s.windowID = line(2); s.app = line(3)
        s.started = Double(line(4)) ?? Date().timeIntervalSince1970
        s.mic = line(5); s.systemAudio = line(6); s.camera = line(7)
        s.pausedSince = Double(line(8))
        s.pausedTotal = Double(line(9)) ?? 0
        s.windowTitle = line(10)
        return s
    }
}

func formatDuration(_ s: Double) -> String {
    let t = Int(s.rounded(.down))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60)
                     : String(format: "%d:%02d", t / 60, t % 60)
}

struct Device: Identifiable, Hashable { let id: String; let name: String }

struct SavedRecording { let path: String; let length: String; let size: String }

// MARK: - App model

final class AppModel: ObservableObject {
    @Published var state: RecState?
    @Published var now = Date().timeIntervalSince1970
    @Published var busy: String?           // "Starting…", "Finalizing…"
    @Published var error: String?
    @Published var lastSaved: SavedRecording?
    @Published var mics: [Device] = []
    @Published var cams: [Device] = []
    @Published var openAtLogin = SMAppService.mainApp.status == .enabled

    // Preferences (persisted)
    @Published var micOn: Bool { didSet { save() } }
    @Published var micID: String { didSet { save() } }        // "" = system default
    @Published var systemAudio: Bool { didSet { save() } }
    @Published var camOn: Bool { didSet { save() } }
    @Published var camID: String { didSet { save() } }        // "" = system default
    @Published var camPreview: Bool { didSet { save() } }

    var onChange: (() -> Void)?
    var openPicker: (() -> Void)?
    private var timer: Timer?
    private let d = UserDefaults.standard

    init() {
        d.register(defaults: ["micOn": true, "systemAudio": false, "camOn": false, "camPreview": true])
        micOn = d.bool(forKey: "micOn")
        micID = d.string(forKey: "micID") ?? ""
        systemAudio = d.bool(forKey: "systemAudio")
        camOn = d.bool(forKey: "camOn")
        camID = d.string(forKey: "camID") ?? ""
        camPreview = d.bool(forKey: "camPreview")
        reloadDevices()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    private func save() {
        d.set(micOn, forKey: "micOn"); d.set(micID, forKey: "micID")
        d.set(systemAudio, forKey: "systemAudio")
        d.set(camOn, forKey: "camOn"); d.set(camID, forKey: "camID"); d.set(camPreview, forKey: "camPreview")
    }

    func reloadDevices() {
        mics = microphones().map { Device(id: $0.uniqueID, name: $0.localizedName) }
        cams = cameras().map { Device(id: $0.uniqueID, name: $0.localizedName) }
        if !micID.isEmpty && !mics.contains(where: { $0.id == micID }) { micID = "" }
        if !camID.isEmpty && !cams.contains(where: { $0.id == camID }) { camID = "" }
    }

    func refresh() {
        let s = RecState.read()
        now = Date().timeIntervalSince1970
        if s != state { state = s }
        onChange?()
    }

    var sourceFlags: [String] {
        var f: [String] = []
        f += micOn ? (micID.isEmpty ? [] : ["--mic", micID]) : ["--no-mic"]
        f += systemAudio ? ["--system-audio"] : ["--no-system-audio"]
        f += camOn ? (camID.isEmpty ? ["--cam"] : ["--cam=\(camID)"]) : ["--no-cam"]
        if camOn && !camPreview { f.append("--no-preview") }
        return f
    }

    private func run(_ label: String, _ args: [String], done: @escaping (CLIResult) -> Void) {
        busy = label
        error = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let r = runCLI(args)
            DispatchQueue.main.async {
                self.busy = nil
                if r.status != 0 {
                    let msg = (r.err + r.out).split(separator: "\n").map(String.init)
                        .filter { !$0.isEmpty && !$0.hasPrefix("PID=") }.suffix(3).joined(separator: "\n")
                    self.error = msg.isEmpty ? "capscreen \(args.first ?? "") failed" : msg
                }
                done(r)
                self.refresh()
            }
        }
    }

    func start(windowID: CGWindowID) {
        guard state == nil, busy == nil else { return }
        run("Starting…", ["start", "\(windowID)"] + sourceFlags) { _ in }
    }

    func togglePause() {
        guard let s = state, busy == nil else { return }
        run(s.paused ? "Resuming…" : "Pausing…", [s.paused ? "resume" : "pause"]) { _ in }
    }

    func stop() {
        guard state != nil, busy == nil else { return }
        run("Finalizing…", ["stop"]) { r in
            guard r.status == 0 else { return }
            func field(_ prefix: String) -> String {
                r.out.split(separator: "\n").first(where: { $0.contains(prefix) })
                    .map { String($0[$0.range(of: prefix)!.upperBound...]).trimmingCharacters(in: .whitespaces) } ?? ""
            }
            self.lastSaved = SavedRecording(path: field("Saved:"), length: field("Length:"), size: field("Size:"))
            self.flashSaved = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.flashSaved = false; self.onChange?() }
        }
    }

    @Published var flashSaved = false

    /// Starts the web library if needed and opens it in the browser (`capscreen library`).
    func openLibrary() {
        closePopover?()
        DispatchQueue.global(qos: .userInitiated).async {
            let r = runCLI(["library"])
            if r.status != 0 { DispatchQueue.main.async { self.error = "Library: " + (r.err + r.out).trimmingCharacters(in: .whitespacesAndNewlines) } }
        }
    }

    /// ⌥⇧R: stop if recording, otherwise choose a window.
    func primaryHotkey() {
        if state != nil { stop() } else { openPicker?() }
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { self.error = "Open at login: \(error.localizedDescription)" }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    func openRecordingsFolder() {
        try? FileManager.default.createDirectory(at: Paths.recordings, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Paths.recordings)
    }
}

// MARK: - Popover UI

struct PopoverView: View {
    @EnvironmentObject var m: AppModel

    var statusLine: String {
        if let b = m.busy { return b }
        guard let s = m.state else { return "Ready" }
        return s.paused ? "Paused" : "Recording"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconBlock(symbol: "record.circle", fill: Brand.coral, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text("capscreen").font(.hanken(20, .heavy)).foregroundColor(Brand.ink)
                    Text(statusLine).font(.mono(11)).foregroundColor(Brand.ink.opacity(0.7))
                }
                Spacer()
            }
            InkDivider()

            if let s = m.state { RecordingCard(s: s) } else { IdleControls() }

            if let err = m.error {
                Block(Brand.coral) {
                    Text(err).font(.hanken(12, .medium)).foregroundColor(Brand.ink)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let saved = m.lastSaved, m.state == nil { SavedCard(saved: saved) }

            InkDivider()
            HStack(spacing: 14) {
                Button("Recordings folder") { m.openRecordingsFolder() }.buttonStyle(LinkButtonStyle())
                Button("Library") { m.openLibrary() }.buttonStyle(LinkButtonStyle())
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(LinkButtonStyle())
            }
            Toggle(isOn: Binding(get: { m.openAtLogin }, set: { m.setOpenAtLogin($0) })) {
                Text("Open at login").font(.hanken(12, .medium)).foregroundColor(Brand.ink)
            }.toggleStyle(BlockToggleStyle())
        }
        .padding(18)
        .frame(width: 340)
        .background(Brand.cream)
    }
}

struct IdleControls: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { m.openPicker?() } label: {
                HStack {
                    Image(systemName: "record.circle").font(.system(size: 15, weight: .bold))
                    Text("New recording")
                    Spacer()
                    Text("⌥⇧R").font(.mono(11, .semibold))
                }
            }
            .buttonStyle(BlockButtonStyle(fill: Brand.coral, big: true))
            .disabled(m.busy != nil)

            SectionLabel(text: "Sources")
            SourceToggles()
        }
    }
}

struct SourceToggles: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle(isOn: $m.micOn) { row("mic.fill", Brand.butter, "Microphone") }.toggleStyle(BlockToggleStyle())
            if m.micOn { devicePicker(selection: $m.micID, devices: m.mics) }
            Toggle(isOn: $m.systemAudio) { row("speaker.wave.2.fill", Brand.mint, "System audio") }.toggleStyle(BlockToggleStyle())
            Toggle(isOn: $m.camOn) { row("video.fill", Brand.pink, "Camera bubble") }.toggleStyle(BlockToggleStyle())
            if m.camOn {
                devicePicker(selection: $m.camID, devices: m.cams)
                Toggle(isOn: $m.camPreview) {
                    Text("Show preview while recording").font(.hanken(12)).foregroundColor(Brand.ink).padding(.leading, 34)
                }.toggleStyle(BlockToggleStyle())
            }
        }
    }

    func row(_ symbol: String, _ fill: Color, _ label: String) -> some View {
        HStack(spacing: 8) {
            IconBlock(symbol: symbol, fill: fill, size: 26)
            Text(label).font(.hanken(14, .semibold)).foregroundColor(Brand.ink)
        }
    }

    func devicePicker(selection: Binding<String>, devices: [Device]) -> some View {
        Picker("", selection: selection) {
            Text("System default").tag("")
            ForEach(devices) { Text($0.name).tag($0.id) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .font(.hanken(12))
        .padding(.leading, 34)
    }
}

struct RecordingCard: View {
    @EnvironmentObject var m: AppModel
    var s: RecState
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Block(Brand.white) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center) {
                        Text(s.paused ? "PAUSED" : "REC")
                            .font(.mono(11, .bold)).foregroundColor(Brand.ink)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(s.paused ? Brand.butter : Brand.coral)
                            .overlay(Rectangle().stroke(Brand.ink, lineWidth: Brand.line))
                        Spacer()
                        Text(formatDuration(s.elapsed(now: m.now))).font(.mono(30, .bold)).foregroundColor(Brand.ink)
                    }
                    Text(s.app).font(.hanken(17, .bold)).foregroundColor(Brand.ink)
                    if !s.windowTitle.isEmpty {
                        Text(s.windowTitle).font(.hanken(12)).foregroundColor(Brand.ink.opacity(0.7)).lineLimit(1)
                    }
                    Text(sources).font(.mono(10)).foregroundColor(Brand.ink.opacity(0.75)).lineLimit(2)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                Button { m.togglePause() } label: {
                    HStack { Image(systemName: s.paused ? "play.fill" : "pause.fill"); Text(s.paused ? "Resume" : "Pause") }
                }.buttonStyle(BlockButtonStyle(fill: Brand.butter))
                Button { m.stop() } label: {
                    HStack { Image(systemName: "stop.fill"); Text("Stop") }
                }.buttonStyle(BlockButtonStyle(fill: Brand.coral))
            }
            .disabled(m.busy != nil)
            Text("⌥⇧P pause / resume   ·   ⌥⇧R stop").font(.mono(10)).foregroundColor(Brand.ink.opacity(0.65))
        }
    }

    var sources: String {
        let mic = s.mic.isEmpty || s.mic == "off" ? "off" : s.mic
        let cam = s.camera.isEmpty || s.camera == "off" ? "off" : s.camera
        return "Mic: \(mic) · System audio: \(s.systemAudio.isEmpty ? "off" : s.systemAudio) · Camera: \(cam)"
    }
}

struct SavedCard: View {
    var saved: SavedRecording
    var body: some View {
        Block(Brand.butter) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Saved").font(.hanken(14, .bold)).foregroundColor(Brand.ink)
                    Spacer()
                    Text([saved.length, saved.size].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.mono(11)).foregroundColor(Brand.ink)
                }
                Text((saved.path as NSString).lastPathComponent).font(.mono(11)).foregroundColor(Brand.ink).lineLimit(1)
                if !FileManager.default.fileExists(atPath: saved.path) {
                    Text("This file was moved or deleted.").font(.hanken(12)).foregroundColor(Brand.ink)
                } else { HStack(spacing: 14) {
                    Button("Play") { playInDefaultApp(saved.path) }.buttonStyle(LinkButtonStyle())
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: saved.path)])
                    }.buttonStyle(LinkButtonStyle())
                    Button("Copy path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(saved.path, forType: .string)
                    }.buttonStyle(LinkButtonStyle())
                } }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Opens a recording in the default video app and brings that app to the front (a background menu-bar
/// app's plain `open` leaves QuickTime behind other windows).
/// macOS 14+ uses cooperative activation: another app only comes to the front if the active app (us, while
/// the popover is open) yields to it first; `activates = true` alone leaves it behind.
var closePopover: (() -> Void)?

func playInDefaultApp(_ path: String) {
    let url = URL(fileURLWithPath: path)
    guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { NSWorkspace.shared.open(url); return }
    if let id = Bundle(url: app)?.bundleIdentifier { NSApp.yieldActivation(toApplicationWithBundleIdentifier: id) }
    closePopover?()
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = true
    NSWorkspace.shared.open([url], withApplicationAt: app, configuration: cfg) { running, _ in
        DispatchQueue.main.async { running?.activate(from: NSRunningApplication.current, options: []) }
    }
}

// MARK: - Window picker

struct PickWindow: Identifiable {
    let id: CGWindowID
    let app: String
    let title: String
    let size: String
    var thumb: NSImage?
}

final class PickerModel: ObservableObject {
    @Published var windows: [PickWindow] = []
    @Published var query = ""
    @Published var loading = true
    @Published var error: String?

    var filtered: [PickWindow] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? windows : windows.filter { ($0.app + " " + $0.title).lowercased().contains(q) }
    }

    func load() {
        loading = true
        error = nil
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                // Front-to-back order, like the screen.
                let order = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                             as? [[String: Any]] ?? []).compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
                let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
                let wins = recordableWindows(content).sorted { (rank[$0.windowID] ?? .max) < (rank[$1.windowID] ?? .max) }
                await MainActor.run {
                    self.windows = wins.map {
                        PickWindow(id: $0.windowID, app: $0.owningApplication?.applicationName ?? "?",
                                   title: $0.title ?? "", size: "\(Int($0.frame.width))×\(Int($0.frame.height))")
                    }
                    self.loading = false
                }
                await withTaskGroup(of: (CGWindowID, NSImage?).self) { group in
                    for w in wins {
                        group.addTask {
                            let f = SCContentFilter(desktopIndependentWindow: w)
                            let c = SCStreamConfiguration()
                            let scale = min(1, 520 / max(w.frame.width, w.frame.height, 1))
                            c.width = max(2, Int(w.frame.width * scale))
                            c.height = max(2, Int(w.frame.height * scale))
                            c.showsCursor = false
                            let img = try? await SCScreenshotManager.captureImage(contentFilter: f, configuration: c)
                            return (w.windowID, img.map { NSImage(cgImage: $0, size: .zero) })
                        }
                    }
                    for await (id, img) in group {
                        await MainActor.run {
                            if let i = self.windows.firstIndex(where: { $0.id == id }) { self.windows[i].thumb = img }
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    self.loading = false
                    self.error = "Can't see your windows. Turn on capscreen in System Settings > Privacy & Security > "
                        + "Screen & System Audio Recording, then try again."
                }
            }
        }
    }
}

struct PickerView: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var p: PickerModel
    var choose: (CGWindowID) -> Void
    var cancel: () -> Void
    @State private var hovered: CGWindowID?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom, spacing: 14) {
                IconBlock(symbol: "macwindow", fill: Brand.teal, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pick a window").font(.hanken(30, .heavy)).foregroundColor(Brand.ink)
                    Text("Click the window you want to record.").font(.hanken(14)).foregroundColor(Brand.ink.opacity(0.75))
                }
                Spacer()
                Button("Cancel") { cancel() }.buttonStyle(LinkButtonStyle()).keyboardShortcut(.cancelAction)
            }
            InkDivider()
            HStack(spacing: 18) {
                Block(Brand.white) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundColor(Brand.ink)
                        TextField("Filter by app or title", text: $p.query)
                            .textFieldStyle(.plain).font(.hanken(14)).foregroundColor(Brand.ink)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                }
                .frame(width: 300)
                Spacer()
                compactToggle("Mic", "mic.fill", Brand.butter, $m.micOn)
                compactToggle("System audio", "speaker.wave.2.fill", Brand.mint, $m.systemAudio)
                compactToggle("Camera", "video.fill", Brand.pink, $m.camOn)
            }

            if let err = p.error {
                Block(Brand.coral) { Text(err).font(.hanken(14, .medium)).foregroundColor(Brand.ink).padding(12) }
            } else if p.loading {
                Text("Finding windows…").font(.mono(12)).foregroundColor(Brand.ink.opacity(0.7))
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 260), spacing: 16)], spacing: 16) {
                        ForEach(p.filtered) { w in card(w) }
                    }
                    .padding(2)
                }
            }
        }
        .padding(28)
        .frame(minWidth: 760, minHeight: 520)
        .background(Brand.cream)
    }

    func compactToggle(_ label: String, _ symbol: String, _ fill: Color, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            HStack(spacing: 6) {
                IconBlock(symbol: symbol, fill: on.wrappedValue ? fill : Brand.white, size: 24)
                Text(label).font(.hanken(13, .semibold)).foregroundColor(Brand.ink)
                    .strikethrough(!on.wrappedValue, color: Brand.ink)
            }
        }
        .buttonStyle(.plain)
        .help(on.wrappedValue ? "\(label) on — click to turn off" : "\(label) off — click to turn on")
    }

    func card(_ w: PickWindow) -> some View {
        let isHover = hovered == w.id
        return Button { choose(w.id) } label: {
            VStack(spacing: 0) {
                ZStack {
                    Brand.cream
                    if let t = w.thumb {
                        Image(nsImage: t).resizable().aspectRatio(contentMode: .fit).padding(8)
                    } else {
                        Image(systemName: "macwindow").font(.system(size: 30)).foregroundColor(Brand.ink.opacity(0.4))
                    }
                }
                .frame(height: 130)
                InkDivider()
                VStack(alignment: .leading, spacing: 3) {
                    Text(w.app).font(.hanken(14, .bold)).foregroundColor(Brand.ink).lineLimit(1)
                    Text(w.title.isEmpty ? "Untitled window" : w.title)
                        .font(.hanken(12)).foregroundColor(Brand.ink.opacity(0.75)).lineLimit(1)
                    Text(w.size).font(.mono(10)).foregroundColor(Brand.ink.opacity(0.6))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isHover ? Brand.butter : Brand.white)
            }
            .overlay(Rectangle().stroke(Brand.ink, lineWidth: isHover ? 3 : Brand.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? w.id : (hovered == w.id ? nil : hovered) }
    }
}

final class PickerWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model: AppModel

    init(model: AppModel) { self.model = model }

    func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        model.reloadDevices()
        let pm = PickerModel()
        let view = PickerView(p: pm, choose: { [weak self] id in
            self?.close()
            self?.model.start(windowID: id)
        }, cancel: { [weak self] in self?.close() }).environmentObject(model)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 640),
                         styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.title = "capscreen — pick a window"
        w.backgroundColor = Brand.nsCream
        w.appearance = NSAppearance(named: .aqua)
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.contentViewController = NSHostingController(rootView: view)
        w.setContentSize(NSSize(width: 940, height: 640))
        w.center()
        w.delegate = self
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        pm.load()
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) { window = nil }
}

// MARK: - Status item

final class StatusController: NSObject {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let popover = NSPopover()
    let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init()
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .aqua)
        let host = NSHostingController(rootView: PopoverView().environmentObject(model))
        host.sizingOptions = [.preferredContentSize]      // popover follows the content height (idle ↔ recording)
        popover.contentViewController = host
        if let b = item.button {
            b.target = self
            b.action = #selector(togglePopover)
            b.imagePosition = .imageLeading
        }
        model.onChange = { [weak self] in self?.updateButton() }
        updateButton()
    }

    @objc func togglePopover() {
        if popover.isShown { popover.performClose(nil) } else { showPopover() }
    }

    func showPopover() {
        guard let b = item.button else { return }
        model.reloadDevices()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
    }

    func updateButton() {
        guard let b = item.button else { return }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        if let s = model.state {
            let dot = NSMutableAttributedString(string: s.paused ? "❚❚ " : "● ",
                                                attributes: [.foregroundColor: s.paused ? NSColor.labelColor : Brand.nsCoral, .font: font])
            dot.append(NSAttributedString(string: formatDuration(s.elapsed()), attributes: [.font: font]))
            b.image = nil
            b.attributedTitle = dot
        } else if model.busy == "Finalizing…" {
            b.image = nil
            b.attributedTitle = NSAttributedString(string: "Saving…", attributes: [.font: font])
        } else if model.flashSaved {
            b.image = nil
            b.attributedTitle = NSAttributedString(string: "Saved", attributes: [.font: font])
        } else {
            let img = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "capscreen")
            img?.isTemplate = true
            b.image = img
            b.title = ""
        }
    }
}

// MARK: - Global hotkeys (Carbon; needs no Accessibility permission)

enum HotKeys {
    static var handlers: [UInt32: () -> Void] = [:]
    static var refs: [EventHotKeyRef?] = []

    static func install() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            DispatchQueue.main.async { HotKeys.handlers[hk.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }

    static func register(id: UInt32, keyCode: Int, modifiers: Int, _ handler: @escaping () -> Void) {
        handlers[id] = handler
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x4350_5343), id: id)   // 'CPSC'
        RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hkID, GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
    }
}

// MARK: - Entry

private var retained: [AnyObject] = []
private var lockFD: Int32 = -1

/// One menu-bar instance at a time. A second launch just asks the first one to open its popover.
private func acquireSingleInstanceLock() -> Bool {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/capscreen")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    lockFD = open(dir.appendingPathComponent("menubar.lock").path, O_CREAT | O_RDWR, 0o644)
    return lockFD >= 0 && flock(lockFD, LOCK_EX | LOCK_NB) == 0
}

private let showNotification = Notification.Name("local.capscreen.menubar.show")
private let pickNotification = Notification.Name("local.capscreen.menubar.pick")
/// Posted by the bubble overlay's Stop: the menu-bar app stops the recording itself and opens its popover,
/// so the Saved card (Play, Show in Finder, Copy path) appears exactly as after a menu-bar stop.
let stopAndShowNotification = Notification.Name("local.capscreen.menubar.stopAndShow")

/// True while the menu-bar app holds its single-instance lock (safe to call from any capscreen process).
func menuBarIsRunning() -> Bool {
    let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/capscreen/menubar.lock").path
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    if flock(fd, LOCK_EX | LOCK_NB) == 0 { flock(fd, LOCK_UN); return false }
    return true
}

func runMenuBarApp() -> Never {
    let app = NSApplication.shared
    let wantsPicker = CommandLine.arguments.contains("pick")
    if !acquireSingleInstanceLock() {
        DistributedNotificationCenter.default().postNotificationName(wantsPicker ? pickNotification : showNotification,
                                                                     object: nil, userInfo: nil, deliverImmediately: true)
        exit(0)
    }
    registerBrandFonts()
    app.setActivationPolicy(.accessory)

    let model = AppModel()
    let status = StatusController(model: model)
    let picker = PickerWindowController(model: model)
    model.openPicker = { [weak status] in status?.popover.performClose(nil); picker.show() }
    closePopover = { [weak status] in status?.popover.performClose(nil) }
    retained = [model, status, picker]

    HotKeys.install()
    HotKeys.register(id: 1, keyCode: kVK_ANSI_R, modifiers: optionKey | shiftKey) { model.primaryHotkey() }
    HotKeys.register(id: 2, keyCode: kVK_ANSI_P, modifiers: optionKey | shiftKey) { model.togglePause() }

    DistributedNotificationCenter.default().addObserver(forName: showNotification, object: nil, queue: .main) { _ in
        status.showPopover()
    }
    DistributedNotificationCenter.default().addObserver(forName: pickNotification, object: nil, queue: .main) { _ in
        model.openPicker?()
    }
    DistributedNotificationCenter.default().addObserver(forName: stopAndShowNotification, object: nil, queue: .main) { _ in
        model.stop()
        status.showPopover()          // shows "Finalizing…", then the Saved card
    }
    if wantsPicker { DispatchQueue.main.async { model.openPicker?() } }
    print("MENUBAR ready")
    app.run()
    exit(0)
}
