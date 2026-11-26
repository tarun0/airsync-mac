// MULTI-DEVICE: one native scrcpy session per phone (own local port, scid, server manager, stream/control clients, decoder).
import Foundation
import Darwin

final class NativeMirrorSession {
    let key: String
    let stream = ScrcpyStreamClient()
    let control = ScrcpyControlClient()
    let decoder = ScrcpyVideoDecoder()
    private let server = ScrcpyServerManager()
    private(set) var running = false
    private(set) var port: Int = 0

    init(key: String) { self.key = key }

    func start(desktopMode: Bool = false, serial: String?, completion: @escaping (Bool, String?) -> Void) {
        stop()
        running = true
        port = NativeMirrorSessions.shared.allocatePort()
        server.serverPort = port
        server.scid = String(format: "%08x", UInt32.random(in: 1...0x7FFF_FFFF))
        server.stream = stream; server.control = control; server.decoder = decoder
        server.onServerExit = { [weak self] in // adb/server dropped: end only this device's session
            guard let self, self.running else { return }
            self.stop()
            AppState.shared.endNativeMirror(self.key)
        }
        server.startMirroringSession(appState: AppState.shared, desktopMode: desktopMode, serial: serial) { [weak self] ok, err in
            if !ok { self?.running = false; self?.server.stopMirroringSession() }
            completion(ok, err)
        }
    }

    func stop() {
        guard running else { return }
        running = false
        server.stopMirroringSession()
    }
}

final class NativeMirrorSessions {
    static let shared = NativeMirrorSessions()
    private var sessions: [String: NativeMirrorSession] = [:]

    subscript(key: String) -> NativeMirrorSession {
        if let s = sessions[key] { return s }
        let s = NativeMirrorSession(key: key); sessions[key] = s; return s
    }
    func stop(_ key: String) { sessions[key]?.stop() }
    func stopAll() { sessions.values.forEach { $0.stop() } }

    /// First free local port from 1234 (not held by a running session, and bindable on loopback).
    func allocatePort() -> Int {
        let taken = Set(sessions.values.filter { $0.running && $0.port > 0 }.map { $0.port })
        var p = 1234
        while taken.contains(p) || !Self.canBind(p) { p += 1 }
        return p
    }

    private static func canBind(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(port).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }
}
