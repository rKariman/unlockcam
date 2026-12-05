// Phone alerts for wrong-password photos, via ntfy (https://ntfy.sh).
//
// - Every alert is first written to an on-disk outbox, so nothing is lost when
//   the Mac is offline (or rebooted). The outbox is flushed as soon as a network
//   path appears, every minute as a fallback, and right after a new alert.
// - Alerts that went out late say so, and carry the Mac's location *at send
//   time* — i.e. where the laptop is now, which is what you want after a theft.
//
// Config lives in ~/Library/Application Support/UnlockCam/config.json:
//   { "server": "https://ntfy.sh", "topic": "unlockcam-<random>" }
// Point "server" at your own ntfy instance to keep photos off the public server.

import AppKit
import CoreLocation
import Foundation
import Network

let supportDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/UnlockCam", isDirectory: true)

struct NotifyConfig: Codable {
    var server: String
    var topic: String
    /// Optional: part of a camera's name to always use first (see --list-cameras).
    var camera: String? = nil

    static func load() -> NotifyConfig {
        let url = supportDir.appendingPathComponent("config.json")
        if let d = try? Data(contentsOf: url), let c = try? JSONDecoder().decode(NotifyConfig.self, from: d) {
            return c
        }
        // First run: make an unguessable topic name (128 random bits).
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let c = NotifyConfig(server: "https://ntfy.sh",
                             topic: "unlockcam-" + bytes.map { String(format: "%02x", $0) }.joined())
        c.save()
        return c
    }

    func save() {
        let url = supportDir.appendingPathComponent("config.json")
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(self).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

struct OutboxJob: Codable {
    var event: String
    var time: Date
    var photo: String?
    var note: String?
}

final class Notifier: NSObject, CLLocationManagerDelegate {
    let config = NotifyConfig.load()
    private let outbox = supportDir.appendingPathComponent("outbox", isDirectory: true)
    private let queue = DispatchQueue(label: "unlockcam.notifier")
    private let monitor = NWPathMonitor()
    private var flushing = false
    private var online = false
    private let location = CLLocationManager()
    private var fixes: [CLLocation] = []          // recent readings (main thread only)
    private let geocoder = CLGeocoder()

    override init() {
        super.init()
        try? FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
    }

    /// Sets up location and asks for permission. Location is NOT left running:
    /// keeping Wi-Fi scanning on all the time drains the battery, so obtainFix()
    /// turns it on only while an alert is being prepared.
    func prepareLocation() {
        DispatchQueue.main.async {
            self.location.delegate = self
            self.location.desiredAccuracy = kCLLocationAccuracyBest
            self.location.distanceFilter = kCLDistanceFilterNone
            self.location.requestAlwaysAuthorization()
        }
    }
    private var activeFixes = 0   // obtainFix calls in progress (main thread only)

    func start() {
        prepareLocation()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let nowOnline = path.status == .satisfied
            if nowOnline && !self.online { log("network up — flushing outbox") }
            self.online = nowOnline
            if nowOnline { self.queue.asyncAfter(deadline: .now() + 3) { self.flush() } }
        }
        monitor.start(queue: queue)
        // Backup only: alerts are also sent on enqueue and when the network comes up.
        let t = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            self?.queue.async { self?.flush() }
        }
        t.tolerance = 60
        log("phone alerts → \(config.server)/\(config.topic)")
    }

    // MARK: location

    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        fixes.append(contentsOf: locs.filter { $0.horizontalAccuracy > 0 })
        fixes = fixes.filter { Date().timeIntervalSince($0.timestamp) < 600 }.suffix(50)
    }

    /// Most accurate reading from the last `window` seconds.
    private func bestFix(window: TimeInterval) -> CLLocation? {
        fixes.filter { Date().timeIntervalSince($0.timestamp) < window }
             .min { $0.horizontalAccuracy < $1.horizontalAccuracy }
    }

    /// Gets the best location we can for an alert: turns location updates on,
    /// keeps the most accurate reading, stops early once it's within 20 m (or
    /// after 15 s), turns location off again, then looks up the street address.
    func obtainFix(_ done: @escaping (CLLocation?, String?) -> Void) {
        DispatchQueue.main.async {
            self.activeFixes += 1
            self.location.stopUpdatingLocation()
            self.location.startUpdatingLocation()
            let started = Date()
            func check() {
                let best = self.bestFix(window: 120)
                let waited = Date().timeIntervalSince(started)
                if let b = best, b.horizontalAccuracy <= 20, waited >= 3 || b.timestamp > started {
                    return finish(b)
                }
                if waited >= 15 { return finish(best ?? self.bestFix(window: 3600)) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: check)
            }
            func finish(_ fix: CLLocation?) {
                self.activeFixes -= 1
                if self.activeFixes == 0 { self.location.stopUpdatingLocation() }
                guard let fix else { return done(nil, nil) }
                var answered = false
                let reply: (String?) -> Void = { addr in
                    if answered { return }; answered = true; done(fix, addr)
                }
                self.geocoder.reverseGeocodeLocation(fix) { marks, _ in
                    DispatchQueue.main.async {
                        guard let p = marks?.first else { return reply(nil) }
                        let street = [p.thoroughfare, p.subThoroughfare].compactMap { $0 }.joined(separator: " ")
                        let parts = [street.isEmpty ? p.name : street, p.postalCode, p.locality, p.country]
                            .compactMap { $0 }.filter { !$0.isEmpty }
                        reply(parts.isEmpty ? nil : parts.joined(separator: ", "))
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { reply(nil) }   // geocoder timeout
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: check)
        }
    }
    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}
    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        log("location permission: \(m.authorizationStatus.rawValue)")
    }

    // MARK: outbox

    func enqueue(event: String, time: Date, photo: URL?, note: String? = nil) {
        queue.async {
            let job = OutboxJob(event: event, time: time, photo: photo?.path, note: note)
            let f = self.outbox.appendingPathComponent("\(Int(time.timeIntervalSince1970 * 1000))_\(event).json")
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            do { try enc.encode(job).write(to: f) } catch { log("outbox write failed: \(error)") }
            self.flush()
        }
    }

    // Fallback when even the outbox can't be written: send straight from memory,
    // retrying every 30 s until it goes through.
    func sendNow(event: String, time: Date, photo: Data, name: String, attempt: Int = 0) {
        let job = OutboxJob(event: event, time: time, photo: nil, note: nil)
        send(job, pendingCount: 1, photoData: (photo, name)) { ok in
            if !ok && attempt < 120 {
                self.queue.asyncAfter(deadline: .now() + 30) {
                    self.sendNow(event: event, time: time, photo: photo, name: name, attempt: attempt + 1)
                }
            }
        }
    }

    func sendTest(_ done: @escaping (Bool) -> Void) {
        let job = OutboxJob(event: "test", time: Date(), photo: nil,
                            note: "If you can read this, UnlockCam alerts work.")
        send(job, pendingCount: 1, done: done)
    }

    private func flush() {
        if flushing { return }
        let files = ((try? FileManager.default.contentsOfDirectory(at: outbox, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let file = files.first else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file), let job = try? dec.decode(OutboxJob.self, from: data) else {
            try? FileManager.default.removeItem(at: file); return
        }
        flushing = true
        send(job, pendingCount: files.count) { ok in
            self.queue.async {
                self.flushing = false
                if ok {
                    try? FileManager.default.removeItem(at: file)
                    self.flush()                       // next one
                }                                       // else: retried on network change / timer
            }
        }
    }

    private func send(_ job: OutboxJob, pendingCount: Int, photoData: (Data, String)? = nil,
                      done: @escaping (Bool) -> Void) {
        obtainFix { fix, address in
            self.queue.async {
                self.send(job, pendingCount: pendingCount, photoData: photoData, fix: fix, address: address, done: done)
            }
        }
    }

    private func send(_ job: OutboxJob, pendingCount: Int, photoData: (Data, String)?,
                      fix: CLLocation?, address: String?, done: @escaping (Bool) -> Void) {
        guard let url = URL(string: "\(config.server)/\(config.topic)") else { return done(false) }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "PUT"

        let df = DateFormatter(); df.dateFormat = "EEE d MMM, HH:mm:ss"
        let late = Date().timeIntervalSince(job.time) > 120
        var lines: [String] = []
        lines.append("\(eventLabelPlain(job.event)) at \(df.string(from: job.time))")
        if late { lines.append("Delivered late - the Mac was offline until \(df.string(from: Date()))") }
        if let note = job.note { lines.append(note) }
        var click: String?
        var actions: String?
        if let fix {
            let lat = String(format: "%.6f", fix.coordinate.latitude)
            let lon = String(format: "%.6f", fix.coordinate.longitude)
            let age = Int(Date().timeIntervalSince(fix.timestamp))
            let ageText = age > 120 ? ", \(age / 60) min old" : ""
            if let address { lines.append("Mac is at: \(address)") }
            lines.append("GPS: \(lat), \(lon) (accuracy +/- \(Int(fix.horizontalAccuracy.rounded())) m\(ageText))")
            let google = "https://www.google.com/maps/search/?api=1&query=\(lat)%2C\(lon)"
            let apple = "https://maps.apple.com/?ll=\(lat)%2C\(lon)&q=\(hostName.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "Mac")"
            click = google
            actions = "view, Google Maps, \(google); view, Apple Maps, \(apple)"
        } else {
            lines.append("Location unavailable (check Find My)")
        }
        if pendingCount > 1 { lines.append("\(pendingCount - 1) more queued alert(s) coming") }

        req.setValue(ascii("\(hostName): \(eventLabelPlain(job.event))"), forHTTPHeaderField: "X-Title")
        req.setValue(ascii(lines.joined(separator: "\\n")), forHTTPHeaderField: "X-Message")  // ntfy turns \\n into newlines
        req.setValue(job.event == "failed" ? "5" : "3", forHTTPHeaderField: "X-Priority")
        req.setValue(job.event == "failed" ? "rotating_light,camera" : "computer", forHTTPHeaderField: "X-Tags")
        if let click { req.setValue(click, forHTTPHeaderField: "X-Click") }
        if let actions { req.setValue(actions, forHTTPHeaderField: "X-Actions") }

        if let (img, name) = photoData {
            req.setValue(name, forHTTPHeaderField: "X-Filename")
            req.httpBody = img
        } else if let p = job.photo, let img = try? Data(contentsOf: URL(fileURLWithPath: p)) {
            req.setValue(URL(fileURLWithPath: p).lastPathComponent, forHTTPHeaderField: "X-Filename")
            req.httpBody = img
        } else {
            // No photo: the body is the message itself.
            req.setValue(nil, forHTTPHeaderField: "X-Message")
            req.httpBody = lines.joined(separator: "\n").data(using: .utf8)
        }

        URLSession.shared.dataTask(with: req) { _, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if let err { log("alert send failed (will retry): \(err.localizedDescription)") }
            else if code >= 300 { log("alert send failed (will retry): HTTP \(code)") }
            else { log("alert sent: \(job.event) \(job.time)") }
            done(err == nil && (200..<300).contains(code))
        }.resume()
    }

    private func ascii(_ s: String) -> String {
        let plain = s.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(plain.unicodeScalars.map { $0.isASCII ? Character($0) : "?" })
    }
}

func eventLabelPlain(_ e: String) -> String {
    switch e {
    case "failed": return "WRONG PASSWORD on the lock screen"
    case "unlock": return "Screen unlocked"
    case "login": return "Logged in"
    case "test": return "Test alert"
    default: return e
    }
}
