// DouyinDanmaku.swift
// HAo Live — Douyin danmaku channel, re-implemented from the public
// webcast protobuf framing (PushFrame over WebSocket, gzip payloads).
// Protocol per the reference web client:
//
// PushFrame (protobuf):
//   field 1 varint  seq_id, field 2 varint  log_id,
//   field 3 bytes   service, field 4 bytes  method,
//   field 5 repeated headers, field 6 bytes payload_encoding,
//   field 7 bytes   payload_type ("hb" = heartbeat, "msg" = message,
//                    "ack" = acknowledgement),
//   field 8 bytes   payload (gzip when the encoding says so or the
//                    payload starts with 1f 8b).
// Response (protobuf, inside the decompressed payload):
//   field 1 repeated Message { field 1 bytes method,
//                              field 2 bytes payload },
//   field 5 bytes   internal_ext (echoed back in the ACK),
//   field 9 varint  need_ack (1 = reply with an ACK frame).
// ChatMessage (protobuf, method "WebcastChatMessage"):
//   field 2 User { field 3 bytes nickname },
//   field 3 bytes content.
// Only chat messages yield items; joins/gifts/likes are ignored.
//
// The WS URL carries a `signature` query value: the X-Bogus of the MD5
// hex of a fixed parameter stub (danmakuSignature / xBogus below).
// Two hosts are tried in order; the socket sends its own heartbeat
// frame every 10 s, and a socket silent for 45 s is replaced.

import Foundation

enum DouyinDanmaku {
    static let hosts = ["webcast100-ws-web-lq.douyin.com", "webcast100-ws-web-hl.douyin.com"]
    static let path = "/webcast/im/push/v2/"
    static let heartbeatInterval: TimeInterval = 10
    static let inactivityTimeout: TimeInterval = 45

    // MARK: - visitor id

    /// A visitor id like the web client's (`user_unique_id`): `7`, a
    /// digit 3–9 and 17 more digits.
    static func visitorId() -> String {
        var digits = "7"
        digits.append(String(3 + Int.random(in: 0..<7)))
        for _ in 0..<17 { digits.append(String(Int.random(in: 0..<10))) }
        return digits
    }

    // MARK: - signature (X-Bogus of the MD5 of the stub)

    /// The danmaku connection's `signature` for this broadcast's
    /// [roomId] and the visitor's [userUniqueId]: the X-Bogus of the
    /// MD5 of the fixed parameter string. Its alphabet has `+` and
    /// `/`, so it must be sent percent-encoded (URLComponents does
    /// that for query items).
    static func danmakuSignature(roomID: String, userUniqueId: String) -> String {
        let stub = [
            "live_id=1",
            "aid=6383",
            "version_code=180800",
            "webcast_sdk_version=1.0.15",
            "room_id=\(roomID)",
            "sub_room_id=",
            "sub_channel_id=",
            "did_rule=3",
            "user_unique_id=\(userUniqueId)",
            "device_platform=web",
            "device_type=",
            "ac=",
            "identity=audience",
        ].joined(separator: ",")
        return xBogus(MD5.hex(stub))
    }

    /// X-Bogus of a 32-hex-digit MD5 string: two random bytes, the last
    /// two bytes of the MD5 of the 16 bytes the hex spells, a 10-byte
    /// payload with an XOR check byte RC4-encrypted under the second
    /// random byte, all 12 bytes in the X-Bogus base64 alphabet
    /// (16 characters, no padding).
    static func xBogus(_ msStub: String, counter: Int = 1) -> String {
        guard msStub.count == 32 else { return "" }
        let random1 = Int.random(in: 0..<256)
        let random2 = Int.random(in: 0..<255)
        var stubBytes: [UInt8] = []
        stubBytes.reserveCapacity(16)
        var i = msStub.startIndex
        for _ in 0..<16 {
            let j = msStub.index(i, offsetBy: 2)
            stubBytes.append(UInt8(String(msStub[i..<j]), radix: 16) ?? 0)
            i = j
        }
        let digest = MD5.digest(stubBytes)
        var payload: [UInt8] = [
            UInt8(counter & 0x3f), 0, 1, 0x0e, 0x45, 0x3f,
            digest[14], digest[15], UInt8(random2), 0,
        ]
        for k in 0..<9 { payload[9] ^= payload[k] }
        let encrypted = rc4(key: [UInt8(random2)], data: payload)
        var bytes: [UInt8] = [UInt8(0x40 | (random1 & 0x1f)), UInt8(random2)]
        bytes.append(contentsOf: encrypted)
        let alphabet = Array("Dkdpgh4ZKsQB80/Mfvw36XI1R25+WUAlEi7NLboqYTOPuzmFjJnryx9HVGcaStCe")
        var out = ""
        out.reserveCapacity(16)
        for offset in stride(from: 0, to: bytes.count, by: 3) {
            let n = (Int(bytes[offset]) << 16) | (Int(bytes[offset + 1]) << 8) | Int(bytes[offset + 2])
            for j in 0..<4 {
                out.append(alphabet[(n >> (18 - 6 * j)) & 0x3f])
            }
        }
        return out
    }

    /// Standard RC4 (KSA + PRGA), fresh state per call.
    static func rc4(key: [UInt8], data: [UInt8]) -> [UInt8] {
        var s = [UInt8](0...255)
        var j = 0
        for i in 0..<256 {
            j = (j + Int(s[i]) + Int(key[i % key.count])) % 256
            s.swapAt(i, j)
        }
        var i = 0
        j = 0
        return data.map { byte in
            i = (i + 1) % 256
            j = (j + Int(s[i])) % 256
            s.swapAt(i, j)
            return byte ^ s[(Int(s[i]) + Int(s[j])) % 256]
        }
    }

    // MARK: - WS URLs

    /// The endpoints for this broadcast: every host with the same
    /// query. The cursor carries `now`; the signature is a query
    /// value, so its `+` and `/` are percent-encoded.
    static func webSocketURLs(roomID: String, userUniqueId: String, now: Date = Date()) -> [URL] {
        let signature = danmakuSignature(roomID: roomID, userUniqueId: userUniqueId)
        let cursor = "h-1_t-\(Int(now.timeIntervalSince1970 * 1000))_r-1_d-1_u-1"
        let browserVersion = String(ABogus.defaultUserAgent.dropFirst("Mozilla/".count))
        return hosts.compactMap { host in
            var components = URLComponents()
            components.scheme = "wss"
            components.host = host
            components.path = path
            components.queryItems = [
                URLQueryItem(name: "app_name", value: "douyin_web"),
                URLQueryItem(name: "version_code", value: "180800"),
                URLQueryItem(name: "webcast_sdk_version", value: "1.0.15"),
                URLQueryItem(name: "update_version_code", value: "1.0.15"),
                URLQueryItem(name: "compress", value: "gzip"),
                URLQueryItem(name: "cursor", value: cursor),
                URLQueryItem(name: "host", value: "https://live.douyin.com"),
                URLQueryItem(name: "aid", value: "6383"),
                URLQueryItem(name: "live_id", value: "1"),
                URLQueryItem(name: "did_rule", value: "3"),
                URLQueryItem(name: "debug", value: "false"),
                URLQueryItem(name: "maxCacheMessageNumber", value: "20"),
                URLQueryItem(name: "endpoint", value: "live_pc"),
                URLQueryItem(name: "support_wrds", value: "1"),
                URLQueryItem(name: "im_path", value: "/webcast/im/fetch/"),
                URLQueryItem(name: "user_unique_id", value: userUniqueId),
                URLQueryItem(name: "device_platform", value: "web"),
                URLQueryItem(name: "cookie_enabled", value: "true"),
                URLQueryItem(name: "screen_width", value: "1920"),
                URLQueryItem(name: "screen_height", value: "1080"),
                URLQueryItem(name: "browser_language", value: "zh-CN"),
                URLQueryItem(name: "browser_platform", value: "Win32"),
                URLQueryItem(name: "browser_name", value: "Mozilla"),
                URLQueryItem(name: "browser_version", value: browserVersion),
                URLQueryItem(name: "browser_online", value: "true"),
                URLQueryItem(name: "tz_name", value: "Asia/Shanghai"),
                URLQueryItem(name: "identity", value: "audience"),
                URLQueryItem(name: "room_id", value: roomID),
                URLQueryItem(name: "need_persist_msg_count", value: "15"),
                URLQueryItem(name: "heartbeatDuration", value: "0"),
                URLQueryItem(name: "signature", value: signature),
            ]
            return components.url
        }
    }

    // MARK: - frames

    /// The heartbeat frame, also sent once the socket opens:
    /// `PushFrame{payloadType: "hb"}`.
    static func heartbeatFrame() -> Data {
        var writer = ProtoWriter()
        writer.appendStringField(number: 7, value: "hb")
        return writer.data
    }

    /// The acknowledgement of the frame [logId]:
    /// `PushFrame{logId, payloadType: "ack", payload: internalExt}`,
    /// every field written even when empty.
    static func ackFrame(logId: UInt64, internalExt: String) -> Data {
        var writer = ProtoWriter()
        writer.appendVarintField(number: 2, value: logId)
        writer.appendStringField(number: 7, value: "ack")
        writer.appendStringField(number: 8, value: internalExt)
        return writer.data
    }

    /// Decode one WebSocket binary frame into danmaku items.
    /// Returns the items and, when the Response asks for it, the ACK
    /// frame to send back.
    static func decodeFrame(_ data: Data, roomID: String) -> (items: [DanmakuItem], ackReply: Data?) {
        var reader = ProtoReader(data: data)
        let fields = reader.allFields()
        guard let payload = fields[8]?.dataValue else {
            return ([], nil)
        }
        let encoding = fields[6]?.stringValue?.lowercased() ?? ""
        let gzipped = encoding == "gzip" || (payload.count >= 2 && payload[0] == 0x1F && payload[1] == 0x8B)
        let responseData: Data
        if gzipped {
            guard let decompressed = ZlibInflate.decompress(payload, windowBits: 47) else {
                return ([], nil)
            }
            responseData = decompressed
        } else {
            responseData = payload
        }
        var responseReader = ProtoReader(data: responseData)
        let responseFields = responseReader.allFields()
        let items = decodeResponse(responseData, roomID: roomID)
        let ack: Data?
        if responseFields[9]?.uintValue == 1 {
            ack = ackFrame(logId: fields[2]?.uintValue ?? 0,
                           internalExt: responseFields[5]?.stringValue ?? "")
        } else {
            ack = nil
        }
        return (items, ack)
    }

    /// Decode a decompressed Response payload.
    static func decodeResponse(_ data: Data, roomID: String) -> [DanmakuItem] {
        var reader = ProtoReader(data: data)
        var items: [DanmakuItem] = []
        for value in reader.repeatedField(1) {
            guard let messageData = value.dataValue else { continue }
            var messageReader = ProtoReader(data: messageData)
            let messageFields = messageReader.allFields()
            guard messageFields[1]?.stringValue == "WebcastChatMessage",
                  let payload = messageFields[2]?.dataValue,
                  let item = parseChatMessage(payload, roomID: roomID) else { continue }
            items.append(item)
        }
        return items
    }

    /// Parse a WebcastChatMessage payload.
    static func parseChatMessage(_ data: Data, roomID: String) -> DanmakuItem? {
        var reader = ProtoReader(data: data)
        let fields = reader.allFields()
        guard let content = fields[3]?.stringValue, !content.isEmpty else { return nil }
        var user = ""
        if let userData = fields[2]?.dataValue {
            var userReader = ProtoReader(data: userData)
            user = userReader.allFields()[3]?.stringValue ?? ""
        }
        return DanmakuItem(roomID: roomID, user: user, text: content)
    }

#if !os(Linux)
    /// Live stream of danmaku for a room. Tries the two web IM hosts
    /// in order and replaces a socket silent for 45 s; sends its own
    /// heartbeat frame every 10 s. A quiet room does not end the
    /// stream — receive() just blocks — so this only restarts on real
    /// disconnects.
    static func stream(roomID: String, userUniqueId: String, cookie: String?) -> AsyncStream<DanmakuItem> {
        AsyncStream { continuation in
            let task = Task {
                let urls = webSocketURLs(roomID: roomID, userUniqueId: userUniqueId)
                var headers: [String: String] = [
                    "User-Agent": ABogus.defaultUserAgent,
                    "Origin": "https://live.douyin.com",
                    "Referer": "https://live.douyin.com",
                ]
                if let cookie, !cookie.isEmpty { headers["Cookie"] = cookie }
                var hostIndex = 0
                while !Task.isCancelled {
                    let url = urls[hostIndex % urls.count]
                    hostIndex += 1
                    let socket: any DanmakuSocket = WebSocketTransport()
                    do {
                        try await socket.connect(url: url, headers: headers)
                        // Join: a heartbeat as soon as the socket opens.
                        try await socket.send(heartbeatFrame())
                        let lastMessage = LastMessageBox(now: Date())
                        let heartbeatTask = Task {
                            while !Task.isCancelled {
                                try? await Task.sleep(nanoseconds: UInt64(heartbeatInterval * 1_000_000_000))
                                guard !Task.isCancelled else { return }
                                try? await socket.send(heartbeatFrame())
                            }
                        }
                        let watchdogTask = Task {
                            while !Task.isCancelled {
                                try? await Task.sleep(nanoseconds: 5_000_000_000)
                                guard !Task.isCancelled else { return }
                                if Date().timeIntervalSince(lastMessage.date) > inactivityTimeout {
                                    socket.close()
                                    return
                                }
                            }
                        }
                        defer {
                            heartbeatTask.cancel()
                            watchdogTask.cancel()
                        }
                        while !Task.isCancelled {
                            let data = try await socket.receive()
                            lastMessage.date = Date()
                            let decoded = decodeFrame(data, roomID: roomID)
                            if let ack = decoded.ackReply {
                                try? await socket.send(ack)
                            }
                            for item in decoded.items {
                                continuation.yield(item)
                            }
                        }
                    } catch {
                        // Connection dropped: try the next host after a
                        // short pause; the room view keeps the stream.
                    }
                    socket.close()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
#endif
}

/// Mutable last-message timestamp shared by the receive loop and the
/// watchdog task (a captured `var` in concurrently-executing code is a
/// Swift 6 error; the box is the repo's established shape for this).
private final class LastMessageBox: @unchecked Sendable {
    var date: Date
    init(now: Date) { date = now }
}
