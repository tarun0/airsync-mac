//
//  ScrcpyServerManager.swift
//  AirSync
//
//  Created by Sameera Wijerathna on 2026-04-01.
//

import Foundation

class ScrcpyServerManager: NSObject {
    static let shared = ScrcpyServerManager()
    // MULTI-DEVICE: one manager per NativeMirrorSession; each owns its local port, scid and clients.
    var stream: ScrcpyStreamClient = .shared
    var control: ScrcpyControlClient = .shared
    var decoder: ScrcpyVideoDecoder = .shared
    var onServerExit: (() -> Void)?
    private var intentionalStop = false
    private var activeSerial: String?
    
    private let serverLocalPath = Bundle.main.path(forResource: "scrcpy-server", ofType: nil) ?? "/Users/sameerasandakelum/GIT/airsync-mac/scrcpy-server"
    private let serverRemotePath = "/data/local/tmp/scrcpy-server"
    var serverPort: Int = 1234
    var scid: String = ""  // 8 hex digits; empty = scrcpy default socket "scrcpy"
    private var socketName: String { scid.isEmpty ? "scrcpy" : "scrcpy_\(scid)" }
    
    private var adbProcess: Process?
    
    func startServer(serial: String, desktopMode: Bool = false, completion: @escaping (Bool) -> Void) {
        let adbPath = ADBConnector.findExecutable(named: "adb", fallbackPaths: ADBConnector.possibleADBPaths) ?? "/opt/homebrew/bin/adb"
        
        activeSerial = serial
        intentionalStop = false
        // Step 0: Cleanup previous instances and port forwards
        print("[ScrcpyServerManager] Cleaning up previous sessions...")
        
        // Remove port forward on Mac
        let cleanupPort = Process()
        cleanupPort.executableURL = URL(fileURLWithPath: adbPath)
        cleanupPort.arguments = ["-s", serial, "forward", "--remove", "tcp:\(serverPort)"]
        try? cleanupPort.run()
        cleanupPort.waitUntilExit()
        
        // MULTI-DEVICE: no blanket pkill of scrcpy servers; each session has its own scid and dies with its adb shell.
        
        // Step 1: Push the server
        pushServer(serial: serial) { success in
            guard success else {
                completion(false)
                return
            }
            
            // Step 2: Forward port
            self.forwardPort(serial: serial) { success in
                guard success else {
                    completion(false)
                    return
                }
                
                // Step 3: Launch server
                self.launchServer(serial: serial, desktopMode: desktopMode, completion: completion)
            }
        }
    }
    
    private func pushServer(serial: String, completion: @escaping (Bool) -> Void) {
        let adbPath = ADBConnector.findExecutable(named: "adb", fallbackPaths: ADBConnector.possibleADBPaths) ?? "/opt/homebrew/bin/adb"
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = ["-s", serial, "push", serverLocalPath, serverRemotePath]
        
        do {
            try process.run()
            process.waitUntilExit()
            completion(process.terminationStatus == 0)
        } catch {
            print("[ScrcpyServerManager] Push failed: \(error)")
            completion(false)
        }
    }
    
    private func forwardPort(serial: String, completion: @escaping (Bool) -> Void) {
        let adbPath = ADBConnector.findExecutable(named: "adb", fallbackPaths: ADBConnector.possibleADBPaths) ?? "/opt/homebrew/bin/adb"
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = ["-s", serial, "forward", "tcp:\(serverPort)", "localabstract:\(socketName)"]
        
        do {
            try process.run()
            process.waitUntilExit()
            completion(process.terminationStatus == 0)
        } catch {
            print("[ScrcpyServerManager] Port forward failed: \(error)")
            completion(false)
        }
    }
    
    private var launchCompletion: ((Bool) -> Void)?
    private var launchTimer: Timer?
    
    func launchServer(serial: String, desktopMode: Bool = false, completion: @escaping (Bool) -> Void) {
        let adbPath = ADBConnector.findExecutable(named: "adb", fallbackPaths: ADBConnector.possibleADBPaths) ?? "/opt/homebrew/bin/adb"
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        
        var serverArgs = [
            "tunnel_forward=true", "audio=false", "video=true", "control=true",
            "video_codec=h265", "video_bit_rate=8000000"
        ]
        if !scid.isEmpty { serverArgs.append("scid=\(scid)") } // MULTI-DEVICE
        
        if desktopMode {
            // Virtual display — new_display requires "WxH" or "WxH/DPI" format
            let dpi = UserDefaults.standard.scrcpyDesktopDpi
            if !dpi.isEmpty {
                serverArgs.append("new_display=1920x1080/\(dpi)")
            } else {
                serverArgs.append("new_display=1920x1080")
            }
            serverArgs.append("flex_display=true")
        } else {
            serverArgs.append("max_size=1440")
        }
        
        process.arguments = [
            "-s", serial,
            "shell",
            "CLASSPATH=\(serverRemotePath)",
            "app_process", "/", "com.genymobile.scrcpy.Server", "4.1"
        ] + serverArgs
        
        process.terminationHandler = { [weak self] _ in // MULTI-DEVICE: adb/server dropped -> end only this session
            DispatchQueue.main.async { if let self, !self.intentionalStop { self.onServerExit?() } }
        }
        self.adbProcess = process
        self.launchCompletion = completion
        
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if let output = String(data: data, encoding: .utf8) {
                let lines = output.components(separatedBy: .newlines)
                for line in lines {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    print("[scrcpy-server] \(trimmed)")
                    
                    // Detect readiness: "[server] INFO: Video size: ..." or "[server] INFO: New display: ..."
                    if trimmed.contains("INFO: Video size:") || trimmed.contains("INFO: New display:") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            self?.launchTimer?.invalidate()
                            self?.launchTimer = nil
                            self?.launchCompletion?(true)
                            self?.launchCompletion = nil
                        }
                    }
                    
                    // Detect failure
                    if trimmed.contains("ERROR:") || trimmed.contains("Exception") {
                        print("[ScrcpyServerManager] Server reported error: \(trimmed)")
                        // Trigger failure if it's a critical error
                        if trimmed.contains("Permission denied") || trimmed.contains("could not start") {
                            DispatchQueue.main.async {
                                self?.launchCompletion?(false)
                                self?.launchCompletion = nil
                            }
                        }
                    }
                }
            }
        }
        
        do {
            try process.run()
            
            // Watchdog timer: if we don't see the log in 5s, proceed anyway
            DispatchQueue.main.async {
                self.launchTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { [weak self] _ in
                    if let completion = self?.launchCompletion {
                        print("[ScrcpyServerManager] Readiness log timeout - proceeding anyway")
                        completion(true)
                        self?.launchCompletion = nil
                    }
                }
            }
        } catch {
            print("[ScrcpyServerManager] Launch failed: \(error)")
            completion(false)
        }
    }
    
    func stopServer() {
        intentionalStop = true
        launchTimer?.invalidate(); launchTimer = nil; launchCompletion = nil
        if let process = adbProcess {
            if let pipe = process.standardOutput as? Pipe {
                pipe.fileHandleForReading.readabilityHandler = nil
            }
            if let pipe = process.standardError as? Pipe {
                pipe.fileHandleForReading.readabilityHandler = nil
            }
            process.terminate()
        }
        adbProcess = nil
        
        // Remove port forward
        let adbPath = ADBConnector.findExecutable(named: "adb", fallbackPaths: ADBConnector.possibleADBPaths) ?? "/opt/homebrew/bin/adb"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = (activeSerial.map { ["-s", $0] } ?? []) + ["forward", "--remove", "tcp:\(serverPort)"]
        
        do {
            try process.run()
            process.waitUntilExit()
            print("[ScrcpyServerManager] Port forward removed")
        } catch {
            print("[ScrcpyServerManager] Failed to remove port forward: \(error)")
        }
    }
    
    func startMirroringSession(appState: AppState, desktopMode: Bool = false, serial explicitSerial: String? = nil, completion: @escaping (Bool, String?) -> Void) {
        // Stop any current session first to prevent port/process clashes
        self.stopMirroringSession()
        
        let wiredAdbEnabled = appState.wiredAdbEnabled
        let wirelessAddress = "\(appState.adbConnectedIP):\(appState.adbPort)"
        let adbConnected = appState.adbConnected
        
        ADBConnector.getWiredDevices { devices in
            let mappedSerial = appState.selectedWiredSerial ?? (appState.device?.deviceId).flatMap { appState.deviceAdbSerials[$0] }
            let serialToUse: String?
            if let mapped = mappedSerial, devices.contains(where: { $0.serial == mapped }) {
                serialToUse = mapped
            } else {
                serialToUse = devices.first?.serial
            }
            
            let finalSerial: String?
            if let explicit = explicitSerial { // MULTI-DEVICE: chosen phone's own serial
                finalSerial = explicit
            } else if wiredAdbEnabled, let serial = serialToUse {
                finalSerial = serial
            } else if adbConnected && !appState.adbConnectedIP.isEmpty {
                finalSerial = wirelessAddress
            } else {
                finalSerial = nil
            }
            
            NSLog("[MultiDevice] mirror serial explicit=%@ final=%@ port=%d scid=%@", explicitSerial ?? "nil", finalSerial ?? "nil", self.serverPort, self.scid) // MULTI-DEVICE
            guard let serial = finalSerial else {
                DispatchQueue.main.async {
                    completion(false, "No ADB device detected. Please connect your device via USB or Wi-Fi.")
                }
                return
            }
            
            self.startServer(serial: serial, desktopMode: desktopMode) { success in
                guard success else {
                    DispatchQueue.main.async {
                        completion(false, "Failed to start scrcpy server on device.")
                    }
                    return
                }
                DispatchQueue.main.async {
                    let decoder = self.decoder
                    self.stream.onPacketReceived = { data, isConfig, isKeyframe, pts in
                        decoder.decodePacket(data: data, isConfig: isConfig, pts: pts)
                    }
                    self.stream.connect(port: UInt16(self.serverPort))
                    self.control.connect(port: UInt16(self.serverPort))
                    completion(true, nil)
                }
            }
        }
    }
    
    func stopMirroringSession() {
        stream.disconnect()
        control.disconnect()
        self.stopServer()
    }
}
