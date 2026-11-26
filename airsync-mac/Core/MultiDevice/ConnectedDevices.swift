// MULTI-DEVICE: observable list of connected phones (primary + secondaries) and per-device clipboard toggle.
import Foundation
import Combine
import AppKit

final class ConnectedDevices: ObservableObject {
    static let shared = ConnectedDevices()

    struct Entry: Identifiable, Equatable {
        let id: String            // handshake device id
        var name: String
        var model: String?
        var isPrimary: Bool
        let since: Date
        var clipboardEnabled: Bool
        var adbConnected = false
        var adbAddress: String? = nil
    }

    @Published private(set) var list: [Entry] = [] { didSet { MultiDeviceADB.updatePolling(count: list.count) } }

    private static func key(_ id: String) -> String { "multiDeviceClipboard.\(id)" }

    /// Default on when never set.
    static func clipboardEnabled(_ id: String?) -> Bool {
        guard let id, !id.isEmpty, UserDefaults.standard.object(forKey: key(id)) != nil else { return true }
        return UserDefaults.standard.bool(forKey: key(id))
    }

    func setClipboard(_ id: String, enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.key(id))
        if let i = list.firstIndex(where: { $0.id == id }) { list[i].clipboardEnabled = enabled }
    }

    func upsert(id: String, name: String, model: String?, isPrimary: Bool) {
        guard !id.isEmpty else { return }
        DispatchQueue.main.async {
            if let i = self.list.firstIndex(where: { $0.id == id }) {
                self.list[i].name = name; self.list[i].model = model; self.list[i].isPrimary = isPrimary
            } else {
                self.list.append(Entry(id: id, name: name, model: model, isPrimary: isPrimary,
                                       since: Date(), clipboardEnabled: Self.clipboardEnabled(id)))
            }
        }
    }

    func remove(_ id: String?) {
        guard let id else { return }
        DispatchQueue.main.async { self.list.removeAll { $0.id == id } }
    }

    func setADB(_ id: String, address: String?, connected: Bool) {
        DispatchQueue.main.async {
            if let i = self.list.firstIndex(where: { $0.id == id }) { self.list[i].adbConnected = connected; self.list[i].adbAddress = address }
        }
    }

    func setPrimary(_ id: String) {
        DispatchQueue.main.async {
            for i in self.list.indices { self.list[i].isPrimary = (self.list[i].id == id) }
        }
    }
}

/// MULTI-DEVICE: per-phone wireless ADB (own IP + configured port). Never kills the adb server.
enum MultiDeviceADB {
    // shortcut: fixed tcpip port, because AppState.adbPort gets overwritten by legacy Wireless Debugging ports; make it a setting if needed.
    static let port = 5555
    private static var alerted = Set<String>() // once per phone per app session

    static func connect(id: String, name: String, ip: String, isPrimary: Bool, onFail: (() -> Void)? = nil) {
        guard !id.isEmpty, !ip.isEmpty else { return }
        DispatchQueue.main.async {
            DispatchQueue.global(qos: .userInitiated).async {
                guard let adb = ADBConnector.findExecutable(named: "adb", fallbackPaths: ADBConnector.possibleADBPaths) else { return }
                // altdb phones use a random port advertised via mDNS; fall back to the fixed tcpip port.
                let address = mdnsServices(adb).first { $0.ip == ip }.map { "\($0.ip):\($0.port)" } ?? "\(ip):\(port)"
                let out = run(adb, ["connect", address])
                let ok = out.lowercased().contains("connected to")
                print("[MultiDevice] adb connect \(address) (\(name)) -> \(ok ? "ok" : "FAILED: \(out)")")
                ConnectedDevices.shared.setADB(id, address: ok ? address : nil, connected: ok)
                DispatchQueue.main.async {
                    let s = AppState.shared
                    if ok {
                        if isPrimary || s.device?.deviceId == id { retarget(address: address, ip: ip) }
                    } else if let onFail { onFail() }
                    else if !alerted.contains(id), !s.suppressAdbFailureAlerts {
                        alerted.insert(id)
                        let a = NSAlert(); a.alertStyle = .warning
                        a.messageText = "Failed to connect to ADB on \(name)."
                        a.informativeText = "Could not reach \(address). Enable wireless ADB on the phone (adb tcpip \(port))."
                        a.runModal()
                    }
                }
            }
        }
    }

    /// Point the app's global ADB/mirroring state at one phone's address.
    static func retarget(address: String, ip: String) {
        let s = AppState.shared
        s.adbConnectedIP = ip
        if address.contains("._adb-tls-") { s.adbSerial = address }
        else { s.adbSerial = nil; if let p = UInt16(address.split(separator: ":").last ?? "") { s.adbPort = p } }
        s.adbConnected = true
        s.adbConnectionMode = .wireless
        s.adbConnectionResult = "Connected to \(address)"
    }

    /// `adb mdns services` -> (name, ip, port); read-only query.
    private static func mdnsServices(_ adb: String) -> [(name: String, ip: String, port: String)] {
        run(adb, ["mdns", "services"]).split(separator: "\n").compactMap { l in
            let p = l.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard p.count >= 3, let hp = p.last?.split(separator: ":"), hp.count == 2 else { return nil }
            return (p[0], String(hp[0]), String(hp[1]))
        }
    }

    private static var lastHeal: [String: Date] = [:]
    private static var healFails: [String: Int] = [:] // keyed id@endpoint: a new random port starts fresh

    /// Mark each phone ADB-connected when any `device`-state entry belongs to it (all candidates collected, highest
    /// transport_id wins unless the phone is mirroring over its current entry): serial `<ip>:<port>` (any port),
    /// else an mDNS serial resolved to the phone's IP, else a unique `model:` match. If none is live but mDNS
    /// advertises the phone's current ip:port, auto-heal with `adb connect` (max 1/60s, 3 failures per endpoint).
    static func refresh() {
        DispatchQueue.global(qos: .utility).async {
            guard let adb = ADBConnector.findExecutable(named: "adb", fallbackPaths: ADBConnector.possibleADBPaths) else { return }
            // (serial, normalized model, transport_id) for every device-state line of `adb devices -l`
            let devs: [(String, String, Int)] = run(adb, ["devices", "-l"]).split(separator: "\n").compactMap { l in
                let p = l.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
                guard p.count >= 2, p[1] == "device" else { return nil }
                let m = p.first { $0.hasPrefix("model:") }.map { norm(String($0.dropFirst(6))) } ?? ""
                let t = p.first { $0.hasPrefix("transport_id:") }.flatMap { Int($0.dropFirst(13)) } ?? 0
                return (p[0], m, t)
            }
            let mdns = mdnsServices(adb)
            var mdnsIP: [String: String] = [:]
            for x in mdns { mdnsIP[x.name] = x.ip }
            DispatchQueue.main.async {
                for e in ConnectedDevices.shared.list {
                    var m: String? = nil
                    var rule = ""
                    let phoneIP = ip(for: e.id)
                    if let phoneIP {
                        let c = devs.filter { $0.0.hasPrefix(phoneIP + ":") || mdnsIP[String($0.0.split(separator: ".").first ?? "")] == phoneIP }
                        if !c.isEmpty { rule = "ip/mdns"; m = pick(c, e) }
                    }
                    if m == nil {
                        let hay = norm((e.model ?? "") + (e.name))
                        // shortcut: model-only fallback assumes one phone per model; two identical models stay unmatched.
                        let c = devs.filter { !$0.1.isEmpty && hay.contains($0.1) }
                        let others = ConnectedDevices.shared.list.filter { $0.id != e.id && !c.isEmpty && norm(($0.model ?? "") + $0.name).contains(c[0].1) }
                        if others.isEmpty, !c.isEmpty { rule = "model"; m = pick(c, e) }
                    }
                    if m != nil { NSLog("[MultiDevice] adb match %@ via %@ -> %@", e.name, rule, m!) }
                    // Transient miss (altdb random-port restarts, busy adb during mirroring): keep the phone connected
                    // until 2 consecutive refreshes miss it, and never drop one that is being mirrored right now.
                    if m == nil, e.adbConnected {
                        let s = AppState.shared
                        let mirroring = s.inlineMirrorDevices.contains(e.id) || s.nativeMirrorDeviceId == e.id
                        misses[e.id, default: 0] += 1
                        if mirroring || misses[e.id]! < 2 { m = e.adbAddress }
                    } else { misses[e.id] = 0 }
                    if (m != nil) != e.adbConnected { print("[MultiDevice] adb status \(e.name) -> \(m ?? "off")") }
                    ConnectedDevices.shared.setADB(e.id, address: m, connected: m != nil)
                    if m == nil, let phoneIP, AppState.shared.adbEnabled, let x = mdns.first(where: { $0.ip == phoneIP }) {
                        heal(adb: adb, e: e, ip: phoneIP, endpoint: "\(x.ip):\(x.port)")
                    }
                }
            }
        }
    }

    /// Prefer the entry already in use while mirroring, else the newest transport.
    private static func pick(_ c: [(String, String, Int)], _ e: ConnectedDevices.Entry) -> String? {
        let s = AppState.shared
        if s.inlineMirrorDevices.contains(e.id) || s.nativeMirrorDeviceId == e.id, let a = e.adbAddress, c.contains(where: { $0.0 == a }) { return a }
        return c.max { $0.2 < $1.2 }?.0
    }

    private static func heal(adb: String, e: ConnectedDevices.Entry, ip: String, endpoint: String) {
        let k = e.id + "@" + endpoint
        guard healFails[k, default: 0] < 3, Date().timeIntervalSince(lastHeal[e.id] ?? .distantPast) >= 60 else { return }
        lastHeal[e.id] = Date()
        DispatchQueue.global(qos: .utility).async {
            let out = run(adb, ["connect", endpoint])
            let ok = out.lowercased().contains("connected to")
            NSLog("[MultiDevice] adb auto-heal %@ -> %@: %@", e.name, endpoint, out)
            DispatchQueue.main.async {
                if ok { healFails[k] = 0; ConnectedDevices.shared.setADB(e.id, address: endpoint, connected: true) }
                else { healFails[k, default: 0] += 1 }
            }
        }
    }

    private static var misses: [String: Int] = [:]
    private static func norm(_ s: String) -> String { s.uppercased().filter { $0.isLetter || $0.isNumber } }

    private static var timer: Timer?
    /// Light periodic refresh while any phone is connected; stops when none (called from list changes).
    static func updatePolling(count: Int) {
        DispatchQueue.main.async {
            if count > 0, timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in refresh() }
            } else if count == 0 { timer?.invalidate(); timer = nil }
        }
    }

    private static func ip(for id: String) -> String? {
        if let d = AppState.shared.device, d.deviceId == id { return d.ipAddress }
        return WebSocketServer.shared.secondaryDevices.values.first { $0.deviceId == id }?.ipAddress
    }

    static func anyConnected() -> Bool { ConnectedDevices.shared.list.contains { $0.adbConnected } }

    private static func run(_ path: String, _ args: [String]) -> String {
        let t = Process(); t.executableURL = URL(fileURLWithPath: path); t.arguments = args
        let pipe = Pipe(); t.standardOutput = pipe; t.standardError = pipe
        do { try t.run() } catch { return "\(error)" }
        let d = pipe.fileHandleForReading.readDataToEndOfFile(); t.waitUntilExit()
        return String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
