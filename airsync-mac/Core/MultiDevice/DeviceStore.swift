// MULTI-DEVICE: per-device data (notifications, apps, status, wallpaper) so the UI can show one section per phone.
// The primary's slice is a live mirror of AppState (AppState stays the source of truth for the primary, so every
// existing view/feature keeps working). Secondary phones' frames are routed into their own DeviceData instead of
// being dropped.
import Foundation
import Combine
import SwiftUI
import Swifter

final class DeviceData: ObservableObject {
    @Published var notifications: [Notification] = []
    @Published var apps: [String: AndroidApp] = [:]
    @Published var status: DeviceStatus? = nil
    @Published var wallpaper: String? = nil
}

final class DeviceStore {
    static let shared = DeviceStore()

    /// Live mirror of AppState's primary slice.
    let primary = DeviceData()
    private var secondary: [String: DeviceData] = [:] // main thread only
    private var bag = Set<AnyCancellable>()

    private init() {
        let s = AppState.shared
        s.$notifications.sink { [primary] in primary.notifications = $0 }.store(in: &bag)
        s.$androidApps.sink { [primary] in primary.apps = $0 }.store(in: &bag)
        s.$status.sink { [primary] in primary.status = $0 }.store(in: &bag)
        s.$currentDeviceWallpaperBase64.sink { [primary] in primary.wallpaper = $0 }.store(in: &bag)
        // Persistence: debounced save of every phone's list; the primary's list is restored when its device id appears.
        saveSubject.debounce(for: .seconds(1), scheduler: DispatchQueue.main).sink { [weak self] in self?.persistAll() }.store(in: &bag)
        primary.$notifications.dropFirst().sink { [weak self] _ in self?.saveSubject.send() }.store(in: &bag)
        s.$device.map { $0?.deviceId }.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] id in
            guard let self else { return }
            if let old = self.lastPrimaryId { self.loaded.remove(old) }
            self.lastPrimaryId = id
            if let id, !id.isEmpty { self.restore(id) }
        }.store(in: &bag)
    }

    // MARK: notification persistence (per device id, Application Support/airsync-mac/Notifications)
    private struct Stored: Codable { var n: Notification; var ts: Date }
    private let saveSubject = PassthroughSubject<Void, Never>()
    private var stamps: [String: [String: Date]] = [:]   // device -> nid -> first seen
    private var loaded = Set<String>()                   // ids whose file was merged (never save before, or [] would wipe it)
    private var restored: [String: Set<String>] = [:]    // nids that came from disk, until reconciled with the phone
    private var replaySeen: [String: Set<String>] = [:]
    private var lastPrimaryId: String?
    private static let maxAge: TimeInterval = 24 * 3600

    private func file(_ id: String) -> URL {
        appCacheDirectory(sub: "Notifications").appendingPathComponent(id.replacingOccurrences(of: "/", with: "_") + ".json")
    }

    private func restore(_ id: String) {
        let cutoff = Date().addingTimeInterval(-Self.maxAge)
        let stored = ((try? JSONDecoder().decode([Stored].self, from: Data(contentsOf: file(id)))) ?? []).filter { $0.ts > cutoff }
        let d = data(for: id)
        let have = Set(d.notifications.map(\.nid))
        let add = stored.filter { !have.contains($0.n.nid) }
        stamps[id] = Dictionary(stored.map { ($0.n.nid, $0.ts) }, uniquingKeysWith: { a, _ in a })
        restored[id] = Set(add.map { $0.n.nid })
        loaded.insert(id)
        if !add.isEmpty { d.notifications = Array((d.notifications + add.map(\.n)).prefix(50)) }
    }

    private func persistAll() {
        var items: [(String, [Notification])] = secondary.map { ($0.key, $0.value.notifications) }
        if let pid = Self.primaryId, !pid.isEmpty { items.append((pid, primary.notifications)) }
        let now = Date(), cutoff = now.addingTimeInterval(-Self.maxAge)
        for (id, list) in items where loaded.contains(id) {
            let st = stamps[id] ?? [:]
            let out = list.filter { $0.ongoing != true }.prefix(50).map { Stored(n: $0, ts: st[$0.nid] ?? now) }.filter { $0.ts > cutoff }
            stamps[id] = Dictionary(out.map { ($0.n.nid, $0.ts) }, uniquingKeysWith: { a, _ in a })
            if let data = try? JSONEncoder().encode(out) { try? data.write(to: file(id), options: .atomic) }
        }
    }

    /// A replayed (phone's currently active) notification arrived: after a short window, drop restored entries the phone no longer has.
    func noteReplay(nid: String, id: String) {
        if replaySeen[id] == nil {
            replaySeen[id] = []
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [self] in
                let seen = replaySeen.removeValue(forKey: id) ?? []
                let stale = (restored.removeValue(forKey: id) ?? []).subtracting(seen)
                guard !stale.isEmpty else { return }
                withAnimation { data(for: id).notifications.removeAll { stale.contains($0.nid) } }
            }
        }
        replaySeen[id]?.insert(nid)
    }

    private func track(_ d: DeviceData) {
        d.$notifications.dropFirst().sink { [weak self] _ in self?.saveSubject.send() }.store(in: &bag)
    }

    static var primaryId: String? { AppState.shared.device?.deviceId }

    func isPrimary(_ id: String) -> Bool { id == Self.primaryId }

    func data(for id: String) -> DeviceData {
        if isPrimary(id) { return primary }
        if let d = secondary[id] { return d }
        let d = DeviceData(); secondary[id] = d
        track(d); restore(id)
        return d
    }

    /// Package ids this phone already has, sent in macInfo so the phone only syncs what is missing.
    func savedPackages(for id: String) -> [String] { Array(data(for: id).apps.keys) }

    func remove(_ id: String) { secondary.removeValue(forKey: id); loaded.remove(id) }

    // MARK: routed frames (secondary only)

    func add(_ n: Notification, to id: String) {
        let d = data(for: id)
        withAnimation {
            if let i = d.notifications.firstIndex(where: { $0.nid == n.nid }) { d.notifications[i] = n }
            else { d.notifications.insert(n, at: 0) }
            if d.notifications.count > 50 { d.notifications.removeLast(d.notifications.count - 50) }
        }
    }

    func removeNotification(nid: String, from id: String) {
        let d = data(for: id)
        withAnimation { d.notifications.removeAll { $0.nid == nid } }
    }

    /// Per-phone variant of AppState.handleAppIcons (icons go to a per-device folder so phones don't clash).
    func applyAppIcons(_ dict: [String: [String: Any]], to id: String) {
        let dir = appIconsDirectory().appendingPathComponent("dev-\(id)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var apps: [String: AndroidApp] = [:]
        for (pkg, det) in dict {
            guard let name = det["name"] as? String, let sys = det["systemApp"] as? Bool else { continue }
            var cleaned = det["icon"] as? String ?? ""
            if let r = cleaned.range(of: "base64,") { cleaned = String(cleaned[r.upperBound...]) }
            var path: String? = nil
            if !cleaned.isEmpty, let data = Data(base64Encoded: cleaned) {
                let url = dir.appendingPathComponent("\(pkg).png")
                if (try? data.write(to: url, options: .atomic)) != nil { path = url.path }
            }
            apps[pkg] = AndroidApp(packageName: pkg, name: name, iconUrl: path,
                                   listening: det["listening"] as? Bool ?? true, systemApp: sys)
        }
        DispatchQueue.main.async { [self] in
            let d = data(for: id)
            // full list, like the primary path (packages not listed are removed); keep a known icon when none arrived
            d.apps = apps.mapValues { n in var n = n; if n.iconUrl == nil { n.iconUrl = d.apps[n.packageName]?.iconUrl }; return n }
        }
    }

    func setListening(_ pkg: String, _ on: Bool, for id: String) {
        let d = data(for: id)
        d.apps[pkg]?.listening = on
    }

    /// Swap a secondary's slice with the primary's (AppState) when roles change.
    func swapPrimary(old: String, new: String) {
        let s = AppState.shared
        let incoming = secondary.removeValue(forKey: new) ?? DeviceData()
        let outgoing = DeviceData()
        outgoing.notifications = s.notifications; outgoing.apps = s.androidApps
        outgoing.status = s.status; outgoing.wallpaper = s.currentDeviceWallpaperBase64
        secondary[old] = outgoing
        track(outgoing)
        s.notifications = incoming.notifications; s.androidApps = incoming.apps
        s.status = incoming.status; s.currentDeviceWallpaperBase64 = incoming.wallpaper
    }
}

extension WebSocketServer {
    /// MULTI-DEVICE: encrypted send to one specific phone's session (primary or secondary).
    @discardableResult
    func sendMessage(to id: String, type: String, data: [String: Any]) -> Bool {
        guard let json = try? JSONSerialization.data(withJSONObject: ["type": type, "data": data]) else { return false }
        lock.lock(); defer { lock.unlock() }
        guard let s = activeSessions.first(where: { deviceId(for: $0) == id }) else { return false }
        if let key = symmetricKey, let enc = encryptData(json, using: key) { s.writeText(enc) }
        else if let m = String(data: json, encoding: .utf8) { s.writeText(m) }
        return true
    }
}

extension WebSocketServer {
    /// Close a secondary phone's session (the phone may reconnect on its own).
    func disconnectSecondary(deviceId id: String) {
        lock.lock()
        let s = activeSessions.first { secondaryDeviceIds[ObjectIdentifier($0)] == id }
        lock.unlock()
        s?.socket.close()
    }

    /// IP the phone connected from (primary or secondary).
    func ipAddress(forDevice id: String) -> String? {
        if let d = AppState.shared.device, d.deviceId == id { return d.ipAddress }
        return secondaryDevices.values.first { $0.deviceId == id }?.ipAddress
    }
}
