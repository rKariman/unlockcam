// The settings window shown when you open UnlockCam (double-click / Launchpad).
// Deliberately a normal window, not a menu-bar icon: a thief shouldn't see
// that UnlockCam is running. The background agent does the actual work.

import AppKit
import AVFoundation
import CoreImage
import CoreLocation
import SwiftUI

// MARK: - Model

final class SettingsModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var agentOn = false
    @Published var cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @Published var locationStatus: CLAuthorizationStatus = .notDetermined
    @Published var config = NotifyConfig.load()
    @Published var cameraNames: [String] = []
    @Published var testMessage: String?
    @Published var testing = false
    @Published var recent: [URL] = []

    private let location = CLLocationManager()
    private lazy var notifier = Notifier()

    override init() {
        super.init()
        location.delegate = self
        refresh()
    }

    var subscribeURL: String { "\(config.server.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/\(config.topic)" }

    func refresh() {
        agentOn = isAgentLoaded()
        cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
        locationStatus = location.authorizationStatus
        config = NotifyConfig.load()
        cameraNames = Camera.allDevices().map(\.localizedName)
        let files = (try? FileManager.default.contentsOfDirectory(at: captureStore, includingPropertiesForKeys: nil)) ?? []
        recent = files.filter { $0.pathExtension == "jpg" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .prefix(6).map { $0 }
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        DispatchQueue.main.async { self.locationStatus = m.authorizationStatus }
    }

    // MARK: actions

    func turnOn() { _ = installAgent(); refresh() }

    func askCamera() {
        if cameraStatus == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { _ in DispatchQueue.main.async { self.refresh() } }
        } else {
            openPrivacy("Privacy_Camera")
        }
    }

    func askLocation() {
        if locationStatus == .notDetermined { location.requestAlwaysAuthorization() }
        else { openPrivacy("Privacy_LocationServices") }
    }

    private func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    func setCamera(_ name: String) {
        config.camera = name.isEmpty ? nil : name
        config.save()
    }

    func sendTest() {
        testing = true
        testMessage = "Sending… (waiting a few seconds for the best location)"
        notifier.prepareLocation()
        notifier.sendTest { ok in
            DispatchQueue.main.async {
                self.testing = false
                self.testMessage = ok ? "✅ Sent — check your phone." : "❌ Couldn't send. Are you online?"
            }
        }
    }

    func copyTopic() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(config.topic, forType: .string)
    }

    func openPhotos() {
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(outputDir)
    }

    func open(_ photo: URL) {
        let copy = outputDir.appendingPathComponent(photo.lastPathComponent)
        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: copy.path) ? copy : photo)
    }

    func uninstall() {
        let alert = NSAlert()
        alert.messageText = "Uninstall UnlockCam?"
        alert.informativeText = "It stops taking photos and sending alerts. Your photos in ~/Pictures/UnlockCam are kept."
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        launchctl(["bootout", "gui/\(getuid())/\(agentLabel)"])
        try? FileManager.default.removeItem(at: agentPlistURL)
        // Moving the app to the Trash may ask for an admin password (installed by the .pkg).
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in NSApp.terminate(nil) }
    }

    private func isAgentLoaded() -> Bool {
        launchctl(["print", "gui/\(getuid())/\(agentLabel)"]) == 0
    }
}

// MARK: - QR code

func qrImage(for text: String, size: CGFloat) -> NSImage? {
    guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    filter.setValue(Data(text.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let output = filter.outputImage else { return nil }
    let scale = size / output.extent.width
    let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
}

// MARK: - Views

struct StatusRow: View {
    let title: String
    let ok: Bool
    let detail: String
    var action: (String, () -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Color.green : Color.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !ok, let (label, run) = action { Button(label, action: run) }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var revealTopic = false

    private var allGood: Bool {
        model.agentOn && model.cameraStatus == .authorized
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: allGood ? "lock.shield.fill" : "lock.trianglebadge.exclamationmark.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(allGood ? Color.accentColor : Color.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(allGood ? "UnlockCam is protecting this Mac" : "UnlockCam needs your attention")
                            .font(.headline)
                        Text(allGood
                             ? "A photo is taken whenever someone types a wrong password. It keeps running after restarts and sleep."
                             : "Fix the items below so photos can be taken.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Status") {
                StatusRow(title: "Background protection", ok: model.agentOn,
                          detail: model.agentOn ? "Running, starts at every login" : "Not running",
                          action: ("Turn On", model.turnOn))
                StatusRow(title: "Camera access", ok: model.cameraStatus == .authorized,
                          detail: model.cameraStatus == .authorized ? "Allowed"
                                : model.cameraStatus == .notDetermined ? "Not asked yet" : "Blocked in System Settings",
                          action: (model.cameraStatus == .notDetermined ? "Allow…" : "Open Settings", model.askCamera))
                StatusRow(title: "Location (for alerts)", ok: model.locationStatus == .authorizedAlways,
                          detail: model.locationStatus == .authorizedAlways ? "Allowed — alerts include where the Mac is"
                                : model.locationStatus == .notDetermined ? "Optional — not asked yet" : "Optional — blocked",
                          action: (model.locationStatus == .notDetermined ? "Allow…" : "Open Settings", model.askLocation))
            }

            Section {
                HStack(alignment: .top, spacing: 16) {
                    if let qr = qrImage(for: model.subscribeURL, size: 132) {
                        Image(nsImage: qr).interpolation(.none)
                            .frame(width: 132, height: 132)
                            .padding(6).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Install the **ntfy** app on your phone.")
                        Text("2. Scan this code with your phone's camera, or in ntfy tap **+** and paste the topic.")
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            Text(revealTopic ? model.config.topic : String(model.config.topic.prefix(14)) + "••••••••")
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(1)
                            Button(revealTopic ? "Hide" : "Show") { revealTopic.toggle() }.controlSize(.small)
                            Button("Copy") { model.copyTopic() }.controlSize(.small)
                        }
                        HStack {
                            Button(model.testing ? "Sending…" : "Send Test Alert") { model.sendTest() }
                                .disabled(model.testing)
                        }
                        if let msg = model.testMessage {
                            Text(msg).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Phone alerts")
            } footer: {
                Text("Keep the topic secret: anyone who has it can see your alerts.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Camera") {
                Picker("Use", selection: Binding(
                    get: { model.config.camera ?? "" },
                    set: { model.setCamera($0) })) {
                    Text("Automatic (best camera)").tag("")
                    ForEach(model.cameraNames, id: \.self) { Text($0).tag($0) }
                }
                Text("Automatic tries the built-in camera first and skips virtual (OBS…) cameras.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Recent photos") {
                if model.recent.isEmpty {
                    Text("No photos yet. Try it: lock the Mac (⌃⌘Q) and type a wrong password.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(model.recent, id: \.self) { url in
                            Button { model.open(url) } label: {
                                VStack(spacing: 3) {
                                    if let img = NSImage(contentsOf: url) {
                                        Image(nsImage: img).resizable().aspectRatio(4/3, contentMode: .fill)
                                            .frame(height: 78).clipped()
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                    }
                                    Text(photoLabel(url)).font(.caption2)
                                        .foregroundStyle(url.lastPathComponent.contains("failed") ? Color.red : Color.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Button("Open Photos Folder") { model.openPhotos() }
            }

            Section {
                HStack {
                    Link("About UnlockCam", destination: URL(string: "https://github.com/rKariman/unlockcam")!)
                    Spacer()
                    Button("Uninstall…", role: .destructive) { model.uninstall() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .frame(minHeight: 640)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    private func photoLabel(_ url: URL) -> String {
        // 2026-11-28_19-22-20_failed.jpg -> "28 Nov 19:22 · wrong password"
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "_")
        guard parts.count == 3 else { return url.lastPathComponent }
        let inF = DateFormatter(); inF.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let outF = DateFormatter(); outF.dateFormat = "d MMM HH:mm"
        let when = inF.date(from: "\(parts[0]) \(parts[1])").map(outF.string(from:)) ?? ""
        let what = ["failed": "wrong password", "unlock": "unlock", "login": "login"][String(parts[2])] ?? String(parts[2])
        return "\(when) · \(what)"
    }
}

// MARK: - Window

final class SettingsAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

private var settingsWindow: NSWindow?
private let settingsDelegate = SettingsAppDelegate()

func makeSettingsWindow(model: SettingsModel) -> NSWindow {
    let host = NSHostingController(rootView: SettingsView(model: model))
    let window = NSWindow(contentViewController: host)
    window.title = "UnlockCam"
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
    window.setContentSize(NSSize(width: 520, height: 760))
    window.center()
    return window
}

/// Opened by the user: make sure protection is on, then show the window.
func runSettingsUI() -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.delegate = settingsDelegate
    _ = installAgent()                     // opening the app always (re)enables protection
    let model = SettingsModel()
    // First run: ask for camera access right away, while the user is here.
    if model.cameraStatus == .notDetermined { model.askCamera() }
    let window = makeSettingsWindow(model: model)
    settingsWindow = window
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    app.run()
    exit(0)
}

/// For CI and docs: draws the settings window into a PNG without showing it.
func renderSettingsUI(to path: String) -> Never {
    _ = NSApplication.shared
    let model = SettingsModel()
    let host = NSHostingView(rootView: SettingsView(model: model).frame(height: 1000))
    host.frame = NSRect(x: 0, y: 0, width: 520, height: 1000)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))   // let SwiftUI lay out
    host.layoutSubtreeIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
    host.cacheDisplay(in: host.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]),
          (try? png.write(to: URL(fileURLWithPath: path))) != nil else { exit(1) }
    print("Rendered \(path)")
    exit(0)
}
