// capscreen-recorder — records a single macOS window to an MP4 using ScreenCaptureKit + AVAssetWriter.
//
//   capscreen-recorder list        print recordable windows: id<TAB>app<TAB>title<TAB>WxH
//   capscreen-recorder mics        print microphones:  uniqueID<TAB>name<TAB>default|""
//   capscreen-recorder cams        print cameras:      uniqueID<TAB>name<TAB>default|""
//   capscreen-recorder setup       ask macOS for Screen Recording, Microphone and Camera access; print status
//   capscreen-recorder record <windowID> <out.mp4> [--mic <uniqueID> | --no-mic] [--system-audio]
//                                  [--cam <uniqueID|default>] [--no-preview]
//       Records until SIGINT/SIGTERM, then finalizes the file. SIGUSR1 pauses, SIGUSR2 resumes
//       (paused time is cut out of the file: every later sample is shifted back by the paused duration).
//       Mic is ON by default (system default input). System audio and camera are OFF unless asked for.
//
// Pipeline: window frames (SCStream, window filter) [+ camera frames composited as a round bubble,
// bottom-left] → H.264 track. Mic (same SCStream) → AAC track. System audio (second SCStream on the
// whole display, so it hears every app, not just the window's) → AAC track. If both mic and system
// audio were recorded, ffmpeg mixes them into one track on stop.
//
// Built by build.sh into bin/Capscreen.app. bin/capscreen launches it with `open` so the app (not the
// terminal/Claude) owns the permissions. You normally never call this directly.

import AppKit
import AVFoundation
import CoreImage
import Foundation
import ScreenCaptureKit

func fail(_ msg: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(code)
}

func warn(_ msg: String) { FileHandle.standardError.write(("WARN: " + msg + "\n").data(using: .utf8)!) }

func clean(_ s: String?) -> String {
    (s ?? "").replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
}

func shareableContent() async -> SCShareableContent {
    do {
        return try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    } catch {
        fail("ERROR: cannot read windows (\(error.localizedDescription)). "
            + "Grant Screen Recording permission in System Settings > Privacy & Security > Screen & System Audio Recording "
            + "to the app that runs this command (Terminal, Claude, etc.), then quit and reopen that app.", code: 3)
    }
}

func recordableWindows(_ content: SCShareableContent) -> [SCWindow] {
    // Never offer capscreen's own windows (menu-bar popover, picker, camera preview).
    return content.windows.filter { w in
        w.windowLayer == 0 && w.frame.width >= 120 && w.frame.height >= 80
            && w.owningApplication != nil
            && w.owningApplication?.bundleIdentifier != "local.capscreen.recorder"
    }
}

// MARK: - listing

func listWindows() async {
    for w in recordableWindows(await shareableContent()) {
        print("\(w.windowID)\t\(clean(w.owningApplication?.applicationName))\t\(clean(w.title))\t\(Int(w.frame.width))x\(Int(w.frame.height))")
    }
    exit(0)
}

func microphones() -> [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
}

func cameras() -> [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                     mediaType: .video, position: .unspecified).devices
}

func listDevices(_ devices: [AVCaptureDevice], defaultID: String?) {
    for d in devices { print("\(d.uniqueID)\t\(clean(d.localizedName))\t\(d.uniqueID == defaultID ? "default" : "")") }
    exit(0)
}

func ensurePermission(_ type: AVMediaType, what: String, pane: String, flag: String, code: Int32) async {
    switch AVCaptureDevice.authorizationStatus(for: type) {
    case .authorized: return
    case .notDetermined:
        if await AVCaptureDevice.requestAccess(for: type) { return }
    default: break
    }
    fail("ERROR: \(what) access denied. Allow it in System Settings > Privacy & Security > \(pane) for the app that runs "
        + "this command (Claude, Terminal…), then quit and reopen that app. Or record without it: \(flag).", code: code)
}

func setup() async {
    func name(_ s: AVAuthorizationStatus) -> String {
        switch s { case .authorized: return "granted"; case .denied: return "DENIED"; case .restricted: return "restricted"
                   default: return "not decided" }
    }
    var screen = CGPreflightScreenCaptureAccess()
    if !screen { screen = CGRequestScreenCaptureAccess() }
    if !screen { _ = try? await SCShareableContent.current }   // also registers capscreen in the Settings list
    _ = await AVCaptureDevice.requestAccess(for: .audio)
    _ = await AVCaptureDevice.requestAccess(for: .video)
    print("screen_recording=\(screen ? "granted" : "NOT granted (enable capscreen in System Settings > Privacy & Security > Screen & System Audio Recording)")")
    print("microphone=\(name(AVCaptureDevice.authorizationStatus(for: .audio)))")
    print("camera=\(name(AVCaptureDevice.authorizationStatus(for: .video)))")
    exit(0)
}

// MARK: - recorder

struct Options {
    var mic: String? = ""          // nil = off, "" = system default, else uniqueID
    var systemAudio = false
    var cam: String? = nil         // nil = off, "default" = default camera, else uniqueID
    var preview = true
}

final class Recorder: NSObject, SCStreamDelegate, SCStreamOutput, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let outURL: URL
    let partURL: URL
    let opt: Options
    /// Every sample callback (screen, mic, system audio, camera) runs on this one serial queue.
    let q = DispatchQueue(label: "capscreen.pipeline", qos: .userInitiated)

    var windowStream: SCStream?
    var audioStream: SCStream?
    var camSession: AVCaptureSession?
    var overlay: BubbleOverlay?            // on-screen bubble + controls, pinned to the recorded window
    var windowID: CGWindowID = 0

    /// Bubble geometry shared by the overlay (main thread) and the compositor (q).
    /// Centre is normalised to the recorded frame (0…1, origin bottom-left); diameter is a fraction of min(width, height).
    private let bubbleLock = NSLock()
    private var _bubbleCenter = CGPoint(x: 0.15, y: 0.2)
    private(set) var bubbleFraction: CGFloat = 0.25
    var bubbleCenter: CGPoint {
        get { bubbleLock.lock(); defer { bubbleLock.unlock() }; return _bubbleCenter }
        set {
            // Keep the whole bubble inside the frame.
            let d = bubbleFraction * CGFloat(min(width, height))
            let rx = d / 2 / CGFloat(max(width, 1)), ry = d / 2 / CGFloat(max(height, 1))
            let c = CGPoint(x: min(max(newValue.x, rx), 1 - rx), y: min(max(newValue.y, ry), 1 - ry))
            bubbleLock.lock(); _bubbleCenter = c; bubbleLock.unlock()
        }
    }

    var writer: AVAssetWriter!
    var videoInput: AVAssetWriterInput!
    var adaptor: AVAssetWriterInputPixelBufferAdaptor!
    var micInput: AVAssetWriterInput?
    var sysInput: AVAssetWriterInput?
    var micSamples = 0, sysSamples = 0, videoFrames = 0

    var width = 0, height = 0
    var started = false
    var paused = false
    var pauseStart = CMTime.invalid
    var resumeAt = CMTime.invalid
    var pausedTotal = CMTime.zero          // subtracted from every timestamp written after a resume
    var stopping = false
    var sessionStart = CMTime.invalid
    var lastVideoPTS = CMTime.invalid
    var lastScreen: CVPixelBuffer?
    var lastCam: CIImage?
    let ci = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])

    init(outURL: URL, options: Options) {
        self.outURL = outURL
        self.partURL = outURL.deletingPathExtension().appendingPathExtension("part.mp4")
        self.opt = options
    }

    // MARK: start

    func start(windowID: CGWindowID) async {
        let content = await shareableContent()
        guard let window = recordableWindows(content).first(where: { $0.windowID == windowID }) else {
            fail("ERROR: window \(windowID) not found or not on screen. Run `capscreen windows` to list windows.", code: 2)
        }

        // Window video (+ mic) stream.
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        width = (Int(filter.contentRect.width * scale) / 2) * 2     // even dimensions for H.264
        height = (Int(filter.contentRect.height * scale) / 2) * 2
        self.windowID = windowID
        // Default bubble: bottom-left, diameter ¼ of the shorter side (min 120 px), small margin.
        let shorter = CGFloat(min(width, height))
        let d0 = max(120, shorter / 4), m0 = max(16, shorter / 40)
        bubbleFraction = d0 / shorter
        bubbleCenter = CGPoint(x: (m0 + d0 / 2) / CGFloat(width), y: (m0 + d0 / 2) / CGFloat(height))
        config.width = width
        config.height = height
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = true
        config.queueDepth = 6
        config.sampleRate = 48000
        config.channelCount = 2

        var micLabel = "off"
        if let mic = opt.mic {
            await ensurePermission(.audio, what: "microphone", pane: "Microphone", flag: "--no-mic", code: 6)
            let dev = mic.isEmpty ? AVCaptureDevice.default(for: .audio) : microphones().first(where: { $0.uniqueID == mic })
            guard let dev else { fail("ERROR: microphone \(mic.isEmpty ? "(default)" : mic) not found. Run `capscreen mics` or use --no-mic.", code: 7) }
            config.captureMicrophone = true
            config.microphoneCaptureDeviceID = dev.uniqueID
            micLabel = dev.localizedName
        }

        var camLabel = "off"
        var camDevice: AVCaptureDevice?
        if let cam = opt.cam {
            await ensurePermission(.video, what: "camera", pane: "Camera", flag: "omit --cam", code: 8)
            camDevice = cam == "default" ? (AVCaptureDevice.default(for: .video) ?? cameras().first)
                                         : cameras().first(where: { $0.uniqueID == cam })
            guard let d = camDevice else { fail("ERROR: camera \(cam) not found. Run `capscreen cams`.", code: 9) }
            camLabel = d.localizedName
        }

        setUpWriter()

        let ws = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try ws.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
            if opt.mic != nil { try ws.addStreamOutput(self, type: .microphone, sampleHandlerQueue: q) }
        } catch { fail("ERROR: could not set up capture: \(error.localizedDescription)", code: 4) }

        // System audio: a second stream over the whole display so every app's sound is heard.
        var aStream: SCStream?
        if opt.systemAudio {
            guard let display = content.displays.first else { fail("ERROR: no display for system audio", code: 4) }
            let afilter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let aconfig = SCStreamConfiguration()
            aconfig.width = 2
            aconfig.height = 2
            aconfig.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            aconfig.capturesAudio = true
            aconfig.excludesCurrentProcessAudio = true
            aconfig.sampleRate = 48000
            aconfig.channelCount = 2
            let s = SCStream(filter: afilter, configuration: aconfig, delegate: self)
            do { try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: q) } catch {
                fail("ERROR: could not set up system audio: \(error.localizedDescription)", code: 4)
            }
            aStream = s
        }

        if let d = camDevice { startCamera(d) }

        do {
            try await ws.startCapture()
            if let s = aStream { try await s.startCapture() }
        } catch {
            fail("ERROR: could not start capture: \(error.localizedDescription)", code: 4)
        }
        windowStream = ws
        audioStream = aStream

        let app = window.owningApplication?.applicationName ?? "?"
        print("RECORDING window=\(windowID) app=\"\(app)\" size=\(width)x\(height) mic=\"\(micLabel)\" "
            + "system_audio=\(opt.systemAudio ? "on" : "off") cam=\"\(camLabel)\" file=\(outURL.path)")
    }

    func setUpWriter() {
        try? FileManager.default.removeItem(at: partURL)
        do { writer = try AVAssetWriter(outputURL: partURL, fileType: .mp4) } catch {
            fail("ERROR: cannot create \(partURL.path): \(error.localizedDescription)", code: 4)
        }
        // Off on purpose: the moov-relocation pass leaves a full-size `*.sb-*` temp copy behind when the
        // process exits right after finishWriting. (The ffmpeg mix step applies +faststart anyway.)
        writer.shouldOptimizeForNetworkUse = false

        let bitrate = max(4_000_000, width * height * 5)   // ~10 Mbps at 1920x1050
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        videoInput.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ])
        writer.add(videoInput)

        func audioInput() -> AVAssetWriterInput {
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 160_000,
            ])
            i.expectsMediaDataInRealTime = true
            writer.add(i)
            return i
        }
        if opt.mic != nil { micInput = audioInput() }      // track a:0
        if opt.systemAudio { sysInput = audioInput() }     // track a:1 (or a:0 if no mic)
    }

    func startCamera(_ device: AVCaptureDevice) {
        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            fail("ERROR: cannot open camera \(device.localizedName)", code: 9)
        }
        session.addInput(input)
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: q)
        guard session.canAddOutput(out) else { fail("ERROR: cannot read camera frames", code: 9) }
        session.addOutput(out)
        session.commitConfiguration()
        session.startRunning()
        camSession = session
        if opt.preview {
            DispatchQueue.main.async { self.overlay = BubbleOverlay(recorder: self, session: session, windowID: self.windowID) }
        }
    }

    // MARK: pipeline (all on q)

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sb.isValid, !stopping else { return }
        switch type {
        case .screen:
            guard let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = atts.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                  let pb = sb.imageBuffer else { return }
            lastScreen = pb                     // keep tracking while paused so resume shows the current window
            if !started { begin(at: sb.presentationTimeStamp) }
            if camSession == nil && !paused { emitVideo(at: sb.presentationTimeStamp) }   // with a camera, camera frames drive output
        case .microphone:
            if appendAudio(sb, to: micInput) { micSamples += 1 }
        case .audio:
            if appendAudio(sb, to: sysInput) { sysSamples += 1 }
        @unknown default: break
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopping, let pb = sb.imageBuffer else { return }
        lastCam = CIImage(cvPixelBuffer: pb)
        if started && !paused { emitVideo(at: CMClockGetTime(CMClockGetHostTimeClock())) }
    }

    func begin(at t: CMTime) {
        guard writer.startWriting() else { fail("ERROR: writer: \(writer.error?.localizedDescription ?? "?")", code: 5) }
        writer.startSession(atSourceTime: t)
        sessionStart = t
        started = true
        print("STARTED")
    }

    func appendAudio(_ sb: CMSampleBuffer, to input: AVAssetWriterInput?) -> Bool {
        guard started, !paused, let input, input.isReadyForMoreMediaData else { return false }
        if pauseStart.isValid && resumeAt.isValid && sb.presentationTimeStamp >= pauseStart && sb.presentationTimeStamp < resumeAt {
            return false                        // captured during the pause window (arrived late) — drop
        }
        guard let shifted = retimed(sb, by: pausedTotal), shifted.presentationTimeStamp >= sessionStart else { return false }
        return input.append(shifted)
    }

    /// Copy of an audio sample buffer with every timestamp moved back by `offset`.
    func retimed(_ sb: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        if offset == .zero { return sb }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var infos = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: max(count, 1))
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: count, arrayToFill: &infos, entriesNeededOut: &count)
        for i in 0..<count {
            infos[i].presentationTimeStamp = infos[i].presentationTimeStamp - offset
            if infos[i].decodeTimeStamp.isValid { infos[i].decodeTimeStamp = infos[i].decodeTimeStamp - offset }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: count,
                                              sampleTimingArray: &infos, sampleBufferOut: &out)
        return out
    }

    // MARK: pause / resume (called on q)

    func pause() {
        guard started, !paused, !stopping else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        emitVideo(at: now)                      // hold the last image right up to the pause point
        paused = true
        pauseStart = now
        print("PAUSED")
    }

    func resume() {
        guard paused, !stopping else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        pausedTotal = pausedTotal + (now - pauseStart)
        resumeAt = now
        paused = false
        print("RESUMED paused_total=\(String(format: "%.1f", pausedTotal.seconds))s")
        emitVideo(at: now + CMTime(value: 1, timescale: 600))  // show the current window straight away
    }

    /// `raw` is a host-clock time; paused time is subtracted before writing.
    func emitVideo(at raw: CMTime) {
        let t = raw - pausedTotal
        guard started, let screen = lastScreen, videoInput.isReadyForMoreMediaData else { return }
        if lastVideoPTS.isValid && t <= lastVideoPTS { return }
        var frame: CVPixelBuffer = screen
        if let cam = lastCam, let composed = composite(screen: screen, cam: cam) { frame = composed }
        if adaptor.append(frame, withPresentationTime: t) {
            lastVideoPTS = t
            videoFrames += 1
        } else if writer.status == .failed {
            warn("video append failed: \(writer.error?.localizedDescription ?? "?")")
        }
    }

    /// Round, mirrored camera bubble at `bubbleCenter` (bottom-left by default; the on-screen overlay can drag it).
    func composite(screen: CVPixelBuffer, cam: CIImage) -> CVPixelBuffer? {
        guard let pool = adaptor.pixelBufferPool else { return nil }
        var outPB: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPB)
        guard let out = outPB else { return nil }

        let base = CIImage(cvPixelBuffer: screen)
        let d = bubbleFraction * CGFloat(min(width, height))               // bubble diameter (px)
        let bc = bubbleCenter
        let cx = bc.x * CGFloat(width), cy = bc.y * CGFloat(height)
        let ox = cx - d / 2, oy = cy - d / 2                                // bubble's bottom-left corner
        let e = cam.extent
        let side = min(e.width, e.height)
        let s = d / side
        let bubble = cam
            .cropped(to: CGRect(x: e.midX - side / 2, y: e.midY - side / 2, width: side, height: side))
            .transformed(by: CGAffineTransform(translationX: -(e.midX - side / 2), y: -(e.midY - side / 2)))
            .transformed(by: CGAffineTransform(scaleX: -s, y: s))            // mirror, like a selfie view
            .transformed(by: CGAffineTransform(translationX: ox + d, y: oy))
        let center = CIVector(x: cx, y: cy)
        let mask = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": center, "inputRadius0": d / 2 - 1.5, "inputRadius1": d / 2,
            "inputColor0": CIColor.white, "inputColor1": CIColor.clear,
        ])!.outputImage!.cropped(to: base.extent)
        let ring = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": center, "inputRadius0": d / 2 + 2, "inputRadius1": d / 2 + 3.5,
            "inputColor0": CIColor.white, "inputColor1": CIColor.clear,
        ])!.outputImage!.cropped(to: CGRect(x: ox - 4, y: oy - 4, width: d + 8, height: d + 8))
        let withRing = ring.composited(over: base)
        let img = bubble.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: withRing, kCIInputMaskImageKey: mask,
        ])
        ci.render(img, to: out)
        return out
    }

    // MARK: stop

    func stop() {
        guard !stopping else { return }
        Task {
            // Repeat the last frame at "now" so the video lasts until the moment you stopped.
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                q.async {
                    if self.started && !self.paused { self.emitVideo(at: CMClockGetTime(CMClockGetHostTimeClock())) }
                    self.stopping = true
                    c.resume()
                }
            }
            try? await windowStream?.stopCapture()
            try? await audioStream?.stopCapture()
            camSession?.stopRunning()
            await MainActor.run { overlay?.close() }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in q.async { c.resume() } }  // drain
            finish()
        }
    }

    func finish() {
        guard started else {
            try? FileManager.default.removeItem(at: partURL)
            fail("ERROR: no frames were captured (is the window minimised or on another Space?)", code: 5)
        }
        videoInput.markAsFinished()
        micInput?.markAsFinished()
        sysInput?.markAsFinished()
        writer.finishWriting {
            guard self.writer.status == .completed else {
                fail("ERROR: could not finalize video: \(self.writer.error?.localizedDescription ?? "?")", code: 5)
            }
            self.finalizeFile()
        }
    }

    /// Mix mic + system audio into one track (players often only play the first track), else just rename.
    func finalizeFile() {
        let fm = FileManager.default
        try? fm.removeItem(at: outURL)
        if micInput != nil && sysInput != nil && micSamples > 0 && sysSamples > 0 {
            print("MIXING audio")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["ffmpeg", "-v", "error", "-y", "-i", partURL.path,
                           "-filter_complex", "[0:a:0][0:a:1]amix=inputs=2:duration=longest:normalize=0[a]",
                           "-map", "0:v", "-map", "[a]", "-c:v", "copy", "-c:a", "aac", "-b:a", "160k",
                           "-movflags", "+faststart", outURL.path]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
            p.environment = env
            do {
                try p.run()
                p.waitUntilExit()
            } catch { warn("ffmpeg not runnable: \(error.localizedDescription)") }
            if p.terminationStatus == 0 && fm.fileExists(atPath: outURL.path) {
                try? fm.removeItem(at: partURL)
            } else {
                warn("audio mix failed; keeping separate tracks (a:0 mic, a:1 system audio)")
                try? fm.removeItem(at: outURL)
                try? fm.moveItem(at: partURL, to: outURL)
            }
        } else {
            try? fm.moveItem(at: partURL, to: outURL)
        }
        // Safety net: remove any AVFoundation safe-save leftovers of the .part file.
        let dir = partURL.deletingLastPathComponent()
        let prefix = partURL.lastPathComponent + ".sb-"
        for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasPrefix(prefix) {
            try? fm.removeItem(at: dir.appendingPathComponent(f))
        }
        print("SAVED file=\(outURL.path) frames=\(videoFrames) mic_buffers=\(micSamples) system_audio_buffers=\(sysSamples)")
        exit(0)
    }

    // SCStreamDelegate
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        warn("stream stopped: \(error.localizedDescription)")
        stop()
    }
}
