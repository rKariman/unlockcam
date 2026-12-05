// UnlockCam — snaps a webcam photo whenever this Mac is unlocked / logged in,
// and (best effort) when a wrong password is typed on the lock screen.
// Photos are stamped with date, time, event, user and computer name and saved
// to ~/Pictures/UnlockCam, with a running index in captures.csv.

import AppKit
import AVFoundation
import CoreGraphics
import Foundation

// MARK: - Config

let outputDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Pictures/UnlockCam", isDirectory: true)
let warmUpSeconds: Double = 1.2   // let exposure/white balance settle
let cooldown: Double = 1.5        // same event type within this window = one photo

func log(_ s: String) {
    let f = ISO8601DateFormatter()
    FileHandle.standardError.write("[\(f.string(from: Date()))] \(s)\n".data(using: .utf8)!)
}

// MARK: - Camera

final class Camera: NSObject, AVCapturePhotoCaptureDelegate {
    private let queue = DispatchQueue(label: "unlockcam.camera")
    private var busy = false
    private var generation = 0                       // invalidates stale timers/callbacks
    private var lastShot: [String: Date] = [:]       // per event type
    private var pending: [(String, Date)] = []       // events that arrived while busy
    private var session: AVCaptureSession?
    private var currentOutput: AVCapturePhotoOutput?
    private var currentEvent: (String, Date)?

    func requestAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: log("camera access: authorized")
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in log("camera access granted: \(ok)") }
        default:
            log("camera access DENIED — enable UnlockCam in System Settings › Privacy & Security › Camera")
        }
    }

    func snap(event: String) {
        let when = Date()
        queue.async {
            if let last = self.lastShot[event], when.timeIntervalSince(last) < cooldown { return }
            self.lastShot[event] = when
            if self.busy {
                // Don't drop it — shoot right after the current photo.
                if !self.pending.contains(where: { $0.0 == event }) { self.pending.append((event, when)) }
                return
            }
            self.start(event: event, at: when)
        }
    }

    /// Every camera worth trying, best first:
    ///   1. the one named in config.json "camera" (if set)
    ///   2. built-in cameras   3. real external webcams   4. iPhone Continuity Camera
    /// Virtual cameras (OBS, Snap Camera, …) and infrared cameras are skipped —
    /// they don't show the person's face.
    /// Every video camera macOS knows about (the newer device types need macOS 14).
    static func allDevices() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType]
        if #available(macOS 14.0, *) {
            types = [.builtInWideAngleCamera, .external, .continuityCamera]
        } else {
            types = [.builtInWideAngleCamera, .externalUnknown]
        }
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video,
                                                position: .unspecified).devices
    }

    static func rankedDevices() -> [AVCaptureDevice] {
        let all = allDevices()
        let skip = try! NSRegularExpression(
            pattern: "virtual|obs|snap camera|manycam|xsplit|ndi|camtwist|mmhmm|\\bir\\b|infrared",
            options: .caseInsensitive)
        func isSkipped(_ d: AVCaptureDevice) -> Bool {
            skip.firstMatch(in: d.localizedName, range: NSRange(d.localizedName.startIndex..., in: d.localizedName)) != nil
        }
        let preferredCamera = NotifyConfig.load().camera
        func rank(_ d: AVCaptureDevice) -> Int {
            if let want = preferredCamera, !want.isEmpty,
               d.localizedName.range(of: want, options: .caseInsensitive) != nil { return 0 }
            if isSkipped(d) { return 9 }
            if d.deviceType == .builtInWideAngleCamera { return 1 }
            if #available(macOS 14.0, *), d.deviceType == .continuityCamera { return 3 }
            return 2
        }
        // Keep virtual cameras only if explicitly chosen in config.
        return all.filter { rank($0) < 9 }.sorted { rank($0) < rank($1) }
    }

    private var candidates: [AVCaptureDevice] = []
    private var attempt = 0

    private func start(event: String, at when: Date) {
        busy = true
        candidates = Camera.rankedDevices()
        attempt = 0
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            generation += 1; log("skip \(event): no camera permission"); finish(generation); return
        }
        guard !candidates.isEmpty else {
            generation += 1; log("skip \(event): no usable camera found"); finish(generation); return
        }
        currentEvent = (event, when)
        tryCamera()
    }

    /// Tries candidates[attempt]; on any failure moves on to the next camera.
    private func tryCamera() {
        generation += 1
        let gen = generation
        guard attempt < candidates.count, let (event, _) = currentEvent else {
            log("all cameras failed"); finish(gen); return
        }
        let device = candidates[attempt]
        let s = AVCaptureSession()
        s.sessionPreset = .photo
        let out = AVCapturePhotoOutput()
        guard let input = try? AVCaptureDeviceInput(device: device), s.canAddInput(input), s.canAddOutput(out) else {
            log("camera '\(device.localizedName)' unavailable — trying next"); nextCamera(gen); return
        }
        s.addInput(input); s.addOutput(out)
        session = s; currentOutput = out
        s.startRunning()
        queue.asyncAfter(deadline: .now() + warmUpSeconds) {
            guard gen == self.generation else { return }
            out.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
        // Safety net: never leave a camera on (only affects THIS attempt).
        queue.asyncAfter(deadline: .now() + 8) {
            if gen == self.generation && self.busy {
                log("timeout on '\(device.localizedName)' (\(event)) — trying next"); self.nextCamera(gen)
            }
        }
    }

    private func nextCamera(_ gen: Int) {
        guard gen == generation else { return }
        session?.stopRunning(); session = nil; currentOutput = nil
        attempt += 1
        tryCamera()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        queue.async {
            guard output === self.currentOutput else { return }   // stale callback
            let gen = self.generation
            guard error == nil, let (event, when) = self.currentEvent,
                  let cg = photo.cgImageRepresentation() else {
                log("capture error: \(error.map { "\($0)" } ?? "no image") — trying next camera")
                self.nextCamera(gen); return
            }
            save(stamp(cg, event: event, when: when), event: event, when: when)
            self.finish(gen)
        }
    }

    private func finish(_ gen: Int) {
        guard gen == generation, busy else { return }
        session?.stopRunning()
        session = nil; currentOutput = nil; currentEvent = nil; busy = false
        if !pending.isEmpty {
            let (event, when) = pending.removeFirst()
            start(event: event, at: when)   // stamped with the time the event happened
        }
    }
}

// MARK: - Stamping & saving

let hostName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
let userName = NSFullUserName()

func stamp(_ img: CGImage, event: String, when: Date) -> CGImage {
    let w = img.width, h = img.height
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))

    let df = DateFormatter()
    df.dateFormat = "EEEE d MMMM yyyy  HH:mm:ss zzz"
    let line1 = df.string(from: when)
    let line2 = "\(eventLabel(event))  ·  \(userName)  ·  \(hostName)"

    let fontSize = CGFloat(h) / 26
    let barH = fontSize * 3.2
    ctx.setFillColor(CGColor(gray: 0, alpha: 0.6))
    ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(w), height: barH))

    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    let big: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
        .foregroundColor: NSColor.white]
    let small: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: fontSize * 0.75, weight: .regular),
        .foregroundColor: event == "failed" ? NSColor.systemRed : NSColor(white: 0.85, alpha: 1)]
    let pad = fontSize * 0.6
    (line1 as NSString).draw(at: NSPoint(x: pad, y: barH - pad - fontSize * 1.1), withAttributes: big)
    (line2 as NSString).draw(at: NSPoint(x: pad, y: pad * 0.8), withAttributes: small)
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage() ?? img
}

func eventLabel(_ e: String) -> String {
    switch e {
    case "unlock": return "Screen unlocked"
    case "login": return "Logged in"
    case "failed": return "⚠ WRONG PASSWORD ATTEMPT"
    case "test": return "Test capture"
    default: return e
    }
}

// Photos are written first to the app's own folder (Application Support), which
// macOS never blocks — even while the screen is locked. The phone alert is sent
// from there. A copy then goes to ~/Pictures/UnlockCam; if macOS refuses that
// (it can while locked), the copy is retried after unlock and every minute.
let captureStore = supportDir.appendingPathComponent("captures", isDirectory: true)
var pendingMirror: [(name: String, event: String, when: Date)] = []
let mirrorQueue = DispatchQueue(label: "unlockcam.mirror")

func save(_ img: CGImage, event: String, when: Date) {
    try? FileManager.default.createDirectory(at: captureStore, withIntermediateDirectories: true)
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd_HH-mm-ss"
    let name = "\(df.string(from: when))_\(event).jpg"
    let rep = NSBitmapImageRep(cgImage: img)
    guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return }
    let stored = captureStore.appendingPathComponent(name)
    do {
        try data.write(to: stored)
        if event == "failed" { notifier.enqueue(event: event, time: when, photo: stored) }
    } catch {
        log("store write failed: \(error) — sending alert from memory")
        if event == "failed" { notifier.sendNow(event: event, time: when, photo: data, name: name) }
        return
    }
    mirrorQueue.async { pendingMirror.append((name, event, when)); mirrorPending() }
}

func mirrorPending() {
    guard !pendingMirror.isEmpty else { return }
    try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    var left: [(name: String, event: String, when: Date)] = []
    for item in pendingMirror {
        let src = captureStore.appendingPathComponent(item.name)
        let dst = outputDir.appendingPathComponent(item.name)
        do {
            if !FileManager.default.fileExists(atPath: dst.path) {
                try FileManager.default.copyItem(at: src, to: dst)
            }
            let csv = outputDir.appendingPathComponent("captures.csv")
            let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime]
            if !FileManager.default.fileExists(atPath: csv.path) {
                try "timestamp,event,file\n".write(to: csv, atomically: true, encoding: .utf8)
            }
            let fh = try FileHandle(forWritingTo: csv)
            fh.seekToEndOfFile()
            fh.write("\(iso.string(from: item.when)),\(item.event),\(item.name)\n".data(using: .utf8)!)
            fh.closeFile()
            log("saved \(dst.path)")
        } catch {
            left.append(item)
        }
    }
    if !left.isEmpty { log("\(left.count) photo(s) waiting to be copied to Pictures (will retry)") }
    pendingMirror = left
}

func retryMirror() { mirrorQueue.async { mirrorPending() } }

// MARK: - Failed-password watcher (best effort, reads the unified log)

final class FailedAttemptWatcher {
    private var proc: Process?
    let onFail: () -> Void
    init(onFail: @escaping () -> Void) { self.onFail = onFail }

    // loginwindow logs this exactly when the lock screen rejects a password.
    // (opendirectoryd's "authentication failed" also fires on lock and during
    // normal unlocks, so it gives false positives and is deliberately ignored.)
    // Each rejection logs several lines; only the "enter." one is used.
    //
    // A finger Touch ID doesn't recognise is reported the same way, right after
    // an "APEventTouchIDNoMatch" event. Those are ignored: a light touch with
    // the wrong finger shouldn't take a photo. Only typed passwords count.
    private static let predicate =
        "process == \"loginwindow\" AND (eventMessage CONTAINS[c] \"authFailWithMessage\" OR eventMessage CONTAINS \"APEventTouchIDNoMatch\")"
    private var lastTouchIDMiss = Date.distantPast
    private var pendingFail: DispatchWorkItem?

    // Kill `log stream` watchers left behind by earlier UnlockCam runs.
    static func killOrphans() {
        let k = Process()
        k.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        k.arguments = ["-f", "log stream --style compact --predicate process == \"loginwindow\""]
        try? k.run(); k.waitUntilExit()
    }

    // Restart the stream (used after wake, in case it stalled during sleep).
    func restart() {
        if let p = proc, p.isRunning { p.terminate() }   // terminationHandler starts a fresh one
        else { start() }
    }

    func stop() { proc?.terminationHandler = nil; proc?.terminate() }

    func start() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        p.arguments = ["stream", "--style", "compact", "--predicate", Self.predicate]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        var buffer = Data()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            guard let self else { fh.readabilityHandler = nil; return }
            let chunk = fh.availableData
            // End of stream (the watcher exited, e.g. restarted after wake): stop
            // reading. Without this the handler fires nonstop with empty data and
            // pins a CPU core at 100%.
            if chunk.isEmpty { fh.readabilityHandler = nil; return }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[..<nl], as: UTF8.self).lowercased()
                buffer.removeSubrange(...nl)
                if ProcessInfo.processInfo.environment["UNLOCKCAM_DEBUG"] != nil { log("logline: \(line)") }
                if line.hasPrefix("filtering the log data") { continue }   // log stream's own header
                DispatchQueue.main.async { self.handle(line) }
            }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.start() } // restart if it dies
        }
        do { try p.run(); proc = p } catch { log("log stream failed: \(error)") }
    }

    // Called on the main queue with each lowercased log line.
    private func handle(_ line: String) {
        if line.contains("apeventtouchidnomatch") {
            lastTouchIDMiss = Date()
            if pendingFail != nil { log("ignored: Touch ID didn't recognise the finger") }
            pendingFail?.cancel(); pendingFail = nil
            return
        }
        guard line.contains("authfailwithmessage"), line.contains("| enter.") else { return }
        if Date().timeIntervalSince(lastTouchIDMiss) < 2 {
            log("ignored: Touch ID didn't recognise the finger"); return
        }
        // The Touch ID event normally arrives first, but give it a moment in
        // case the two lines are delivered out of order.
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingFail = nil
            log("failed attempt detected: \(line.prefix(160))")
            self.onFail()
        }
        pendingFail = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }
}

var signalSources: [DispatchSourceSignal] = []

// MARK: - Main


let args = CommandLine.arguments
let app = NSApplication.shared

// Installs the classic per-user LaunchAgent: launchd starts the agent at every
// login and restarts it if it ever exits. Safe to call repeatedly.
let agentLabel = "io.github.rkariman.unlockcam"
let agentPlistURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")

@discardableResult
func launchctl(_ a: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = a
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit()
    return p.terminationStatus
}

func installAgent() -> Bool {
    let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let plist: [String: Any] = [
        "Label": agentLabel,
        "ProgramArguments": [exe, "--agent"],
        "RunAtLoad": true,
        "KeepAlive": true,
        "ProcessType": "Interactive",
    ]
    try? FileManager.default.createDirectory(at: agentPlistURL.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
          (try? data.write(to: agentPlistURL)) != nil else { return false }
    let domain = "gui/\(getuid())"
    if launchctl(["print", "\(domain)/\(agentLabel)"]) == 0 { return true }   // already running
    return launchctl(["bootstrap", domain, agentPlistURL.path]) == 0
}

if args.contains("--list-cameras") {
    let ranked = Camera.rankedDevices()
    let all = Camera.allDevices()
    print("Cameras UnlockCam will try, in order:")
    for (i, d) in ranked.enumerated() { print("  \(i + 1). \(d.localizedName)") }
    let skipped = all.filter { d in !ranked.contains { $0.uniqueID == d.uniqueID } }
    if !skipped.isEmpty {
        print("Skipped (virtual/infrared):")
        for d in skipped { print("  - \(d.localizedName)") }
    }
    print("\nTo force one, add  \"camera\": \"<part of its name>\"  to \(supportDir.path)/config.json")
    exit(0)
}

if args.contains("--topic") {
    let c = NotifyConfig.load()
    print("""
    ntfy server: \(c.server)
    ntfy topic:  \(c.topic)

    On your phone: install the ntfy app, tap +, enter the topic above
    (server \(c.server)). Or open this link on the phone:
      \(c.server)/\(c.topic)
    Keep the topic secret - anyone who knows it can read your alerts.
    Config file: \(supportDir.path)/config.json
    """)
    exit(0)
}

if args.contains("--register") {
    print(installAgent() ? "status: running" : "status: FAILED")
    exit(0)
}

if let i = args.firstIndex(of: "--render-ui"), i + 1 < args.count {
    renderSettingsUI(to: args[i + 1])
}

// Opened by the user (no flags): turn protection on and show the settings window.
if !args.contains("--agent") && !args.contains("--test") && !args.contains("--notify-test") && !args.contains("--topic") && !args.contains("--list-cameras") {
    runSettingsUI()
}

// ---- Background agent ----

if args.contains("--agent") {
    // launchd gives bundle agents no log file, so write our own.
    let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/UnlockCam.log")
    freopen(logURL.path, "a", stderr)
}
app.setActivationPolicy(.accessory)   // no Dock icon
let camera = Camera()
camera.requestAccess()

let notifier = Notifier()
notifier.start()

if args.contains("--notify-test") {
    // Sends one text-only alert straight to the phone (not via the outbox), then exits.
    notifier.sendTest { ok in
        print(ok ? "Test alert sent - check your phone." : "Sending failed - see ~/Library/Logs/UnlockCam.log")
        exit(ok ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("Timed out."); exit(1) }
    app.run()
}
if args.contains("--test") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { camera.snap(event: "test") }
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { exit(0) }
    app.run()
}

let dnc = DistributedNotificationCenter.default()
dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
    log("screen unlocked"); camera.snap(event: "unlock")
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { retryMirror() }
}
dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
    log("screen locked")
}

FailedAttemptWatcher.killOrphans()
let watcher = FailedAttemptWatcher { camera.snap(event: "failed") }
watcher.start()

// After waking from sleep, restart the log watcher so it can't be left stalled.
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                  object: nil, queue: .main) { _ in
    log("woke from sleep — refreshing watcher"); watcher.restart()
}

// Make sure our `log stream` child doesn't outlive us.
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler { watcher.stop(); exit(0) }
    src.resume()
    signalSources.append(src)
}

Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { _ in retryMirror() }.tolerance = 60

// launchd starts the agent right after a successful login.
DispatchQueue.main.asyncAfter(deadline: .now() + 3) { camera.snap(event: "login") }

log("UnlockCam running; saving to \(outputDir.path)")
app.run()
