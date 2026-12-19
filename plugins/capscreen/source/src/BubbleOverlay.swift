// On-screen camera bubble + recording controls, pinned to the window being recorded.
//
// The bubble shows exactly where the camera will be burned into the video: it sits on the recorded window,
// follows it when the window moves, and dragging it moves the bubble in the recording too (the recorder
// reads the same normalised position). Next to it: a timer and Pause/Resume + Stop buttons, which run
// bin/capscreen like every other control, so CLI, menu bar and overlay stay in sync.
// Not captured in the video itself: the recording is window-only, and this panel belongs to capscreen.

import AppKit
import AVFoundation
import SwiftUI

/// Hosts the camera preview layer and turns mouse drags into bubble moves.
final class BubbleView: NSView {
    var onDrag: ((CGPoint) -> Void)?
    var onDragEnd: (() -> Void)?
    private var last: NSPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { last = NSEvent.mouseLocation }
    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        if let l = last { onDrag?(CGPoint(x: p.x - l.x, y: p.y - l.y)) }
        last = p
    }
    override func mouseUp(with event: NSEvent) { last = nil; onDragEnd?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}

final class OverlayModel: ObservableObject {
    @Published var state: RecState?
    @Published var now = Date().timeIntervalSince1970
    @Published var busy = false
    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let s = RecState.read()
        now = Date().timeIntervalSince1970
        if s != state { state = s }
    }

    /// pause | resume through bin/capscreen. Off the main thread: the CLI signals this very
    /// process, and the signal handlers run on the main queue.
    func run(_ command: String) {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            _ = runCLI([command])
            DispatchQueue.main.async { self.busy = false; self.refresh() }
        }
    }

    /// Stop is handed to the menu-bar app (launched first if needed), which stops the recording and pops
    /// its Saved card up. Only if the menu-bar app can't be reached does the overlay stop it directly.
    func stopAndShow() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            if !menuBarIsRunning() {
                _ = runCLI(["ui"])
                for _ in 0..<30 where !menuBarIsRunning() { usleep(100_000) }
                usleep(300_000)       // let it register its observers
            }
            if menuBarIsRunning() {
                DistributedNotificationCenter.default().postNotificationName(
                    stopAndShowNotification, object: nil, userInfo: nil, deliverImmediately: true)
            } else {
                _ = runCLI(["stop"])
            }
        }
    }
}

struct ControlsPill: View {
    @ObservedObject var m: OverlayModel

    var body: some View {
        let paused = m.state?.paused ?? false
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                Rectangle().fill(paused ? Brand.butter : Brand.coral).frame(width: 9, height: 9)
                    .overlay(Rectangle().stroke(Brand.ink, lineWidth: 1))
                Text(formatDuration(m.state?.elapsed(now: m.now) ?? 0))
                    .font(.mono(13, .bold)).foregroundColor(Brand.ink)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(Brand.white)
            Rectangle().fill(Brand.ink).frame(width: Brand.line, height: 34)
            Button { m.run(paused ? "resume" : "pause") } label: {
                Image(systemName: paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 13, weight: .bold)).foregroundColor(Brand.ink)
                    .frame(width: 38, height: 34).background(Brand.butter).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(paused ? "Resume (⌥⇧P)" : "Pause (⌥⇧P)")
            Rectangle().fill(Brand.ink).frame(width: Brand.line, height: 34)
            Button { m.stopAndShow() } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 13, weight: .bold)).foregroundColor(Brand.ink)
                    .frame(width: 38, height: 34).background(Brand.coral).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Stop and save (⌥⇧R)")
        }
        .overlay(Rectangle().stroke(Brand.ink, lineWidth: Brand.line))
        .opacity(m.busy ? 0.6 : 1)
        .disabled(m.busy)
        .fixedSize()
    }
}

final class BubbleOverlay: NSObject {
    private weak var recorder: Recorder?
    private let windowID: CGWindowID
    private let panel: NSPanel
    private let bubble = BubbleView()
    private let preview: AVCaptureVideoPreviewLayer
    private let pill: NSHostingView<ControlsPill>
    private let model = OverlayModel()
    private var timer: Timer?
    private var dragging = false
    private let gap: CGFloat = 8

    init(recorder: Recorder, session: AVCaptureSession, windowID: CGWindowID) {
        self.recorder = recorder
        self.windowID = windowID
        registerBrandFonts()
        NSApplication.shared.setActivationPolicy(.accessory)

        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        if let c = preview.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
        pill = NSHostingView(rootView: ControlsPill(m: model))

        super.init()

        bubble.wantsLayer = true
        bubble.layer?.masksToBounds = true
        bubble.layer?.borderWidth = 3
        bubble.layer?.borderColor = NSColor.white.cgColor
        bubble.layer?.addSublayer(preview)
        bubble.onDrag = { [weak self] delta in self?.drag(by: delta) }
        bubble.onDragEnd = { [weak self] in self?.dragging = false }

        let content = NSView()
        content.addSubview(bubble)
        content.addSubview(pill)
        panel.contentView = content

        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)    // keep tracking during drags/menus
        tick()
    }

    /// The recorded window's frame in Cocoa screen coordinates, or nil when it isn't on screen.
    private func windowFrame() -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first,
              (info[kCGWindowIsOnscreen as String] as? Bool) == true,
              let b = info[kCGWindowBounds as String],
              let r = CGRect(dictionaryRepresentation: b as! CFDictionary) else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    private func layout(in win: CGRect) {
        guard let rec = recorder else { return }
        let d = rec.bubbleFraction * min(win.width, win.height)
        let c = rec.bubbleCenter
        let center = CGPoint(x: win.minX + c.x * win.width, y: win.minY + c.y * win.height)
        let ps = pill.fittingSize
        let pillOnLeft = c.x > 0.5                      // keep the controls on the window's inner side
        let w = d + gap + ps.width, h = max(d, ps.height)
        let origin = CGPoint(x: pillOnLeft ? center.x + d / 2 - w : center.x - d / 2, y: center.y - h / 2)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bubble.frame = NSRect(x: pillOnLeft ? w - d : 0, y: (h - d) / 2, width: d, height: d)
        bubble.layer?.cornerRadius = d / 2
        preview.frame = bubble.bounds
        pill.frame = NSRect(x: pillOnLeft ? 0 : d + gap, y: (h - ps.height) / 2, width: ps.width, height: ps.height)
        CATransaction.commit()
        let frame = NSRect(origin: origin, size: CGSize(width: w, height: h))
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func tick() {
        guard !dragging else { return }
        guard let win = windowFrame() else {
            if panel.isVisible { panel.orderOut(nil) }       // minimised / other Space: hide with it
            return
        }
        layout(in: win)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func drag(by delta: CGPoint) {
        dragging = true
        guard let rec = recorder, let win = windowFrame() else { return }
        let f = panel.frame.offsetBy(dx: delta.x, dy: delta.y)
        let bc = CGPoint(x: f.minX + bubble.frame.midX, y: f.minY + bubble.frame.midY)
        rec.bubbleCenter = CGPoint(x: (bc.x - win.minX) / win.width, y: (bc.y - win.minY) / win.height)  // clamped
        layout(in: win)
    }

    func close() {
        timer?.invalidate()
        panel.orderOut(nil)
    }
}
