//
//  WebSocketServer+Models.swift
//  airsync-mac
//

import Foundation
import Swifter

enum WebSocketStatus {
    case stopped
    case starting
    case started(port: UInt16, ip: String?)
    case failed(error: String)
}

extension WebSocketServer {
    struct IncomingFileIO {
        var id: String
        var name: String
        var size: Int
        var mime: String
        var tempUrl: URL
        var fileHandle: FileHandle?
        var chunkSize: Int
        var bytesReceived: Int = 0
    }
}

// MULTI-DEVICE: tiny TTL set for clipboard message-id dedupe. Not thread-safe; callers hold the server lock.
struct SeenRing {
    let ttl: TimeInterval
    private var seen: [String: Date] = [:]
    init(ttl: TimeInterval) { self.ttl = ttl }
    /// Returns true if `id` is new (and records it), false if seen within the TTL.
    mutating func insert(_ id: String, now: Date = Date()) -> Bool {
        seen = seen.filter { now.timeIntervalSince($0.value) < ttl }
        if seen[id] != nil { return false }
        seen[id] = now
        return true
    }
}
