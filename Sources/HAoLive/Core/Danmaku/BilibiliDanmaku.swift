// BilibiliDanmaku.swift
// HAo Live — Bilibili danmaku channel, re-implemented from the public
// binary protocol (16-byte header, op codes, protover 2 = zlib).
// Auth needs the token from getDanmuInfo; when that endpoint is
// risk-controlled (-352 from this VM) the well-known default host is
// used with an empty token — the server still accepts it for receiving.
//
// Packet: [total length u32 BE][header length u16 BE = 16]
//         [version u16 BE][op u32 BE][seq u32 BE][body]
//   version 0 = plain JSON, 1 = heartbeat reply (popularity int),
//           2 = zlib-compressed packets, 3 = brotli (not used:
//           protover 2 keeps the server on zlib).
//   op 2 = heartbeat, 3 = heartbeat reply, 5 = command, 7 = auth,
//      8 = auth reply.
// Command body (op 5) is JSON; DANMU_MSG info is:
//   info[0] = [0, 1, 25, color, ...], info[1] = text,
//   info[2] = [uid, uname, ...].

import Foundation

enum BilibiliDanmaku {
    static let defaultHost = "broadcastlv.chat.bilibili.com"
    static let defaultWSSPort = 2245
    static let heartbeatIntervalSeconds: UInt64 = 30

    static func frame(op: Int32, body: Data, version: Int32 = 1) -> Data {
        var data = Data()
        data.appendUInt32BE(UInt32(16 + body.count))
        data.appendUInt16BE(16)
        data.appendUInt16BE(UInt16(version))
        data.appendInt32BE(op)
        data.appendUInt32BE(1)
        data.append(body)
        return data
    }

    static func authPacket(roomID: Int, token: String, protover: Int = 2) -> Data {
        let body = "{\"uid\":0,\"roomid\":\(roomID),\"protover\":\(protover),\"platform\":\"web\",\"type\":2,\"key\":\"\(token)\"}"
        return frame(op: 7, body: Data(body.utf8))
    }

    static func heartbeatPacket() -> Data {
        frame(op: 2, body: Data())
    }

    /// Decode one WebSocket message (it may pack several packets, and a
    /// zlib packet unpacks into more packets) into danmaku items.
    static func decodeMessage(_ data: Data, roomID: String) -> [DanmakuItem] {
        var items: [DanmakuItem] = []
        decodePackets(data, roomID: roomID, into: &items)
        return items
    }

    private static func decodePackets(_ data: Data, roomID: String, into items: inout [DanmakuItem]) {
        var offset = 0
        while offset + 16 <= data.count {
            let total = Int(data.uint32BE(at: offset))
            guard total >= 16, offset + total <= data.count else { break }
            let version = Int(data.uint16BE(at: offset + 6))
            let op = Int(data.uint32BE(at: offset + 8))
            let body = data.subdata(in: (offset + 16)..<(offset + total))
            if op == 5 {
                if version == 2 {
                    if let decompressed = ZlibInflate.decompress(body, windowBits: 15) {
                        decodePackets(decompressed, roomID: roomID, into: &items)
                    }
                } else if version == 0 || version == 1 {
                    if let item = parseCommand(body, roomID: roomID) {
                        items.append(item)
                    }
                }
                // version 3 (brotli) is never requested: protover 2.
            }
            offset += total
        }
    }

    /// Parse one op-5 command body. Only DANMU_MSG yields an item.
    /// Colour is info[0][3] (0 is white); the fan medal comes
    /// from the rich user in info[0][15] (`user.medal`) or the
    /// legacy info[3] (`[level, name, …]`), with its native
    /// gradient colours.
    static func parseCommand(_ body: Data, roomID: String) -> DanmakuItem? {
        guard let json = JSONValue.parse(body),
              json["cmd"].stringValue == "DANMU_MSG" else { return nil }
        let info = json["info"]
        guard let text = info[1].stringValue, !text.isEmpty else { return nil }
        let user = info[2][1].stringValue ?? ""
        let color = info[0][3].intValue ?? 0
        let medal = medal(from: info)
        return DanmakuItem(
            roomID: roomID,
            user: user,
            text: text,
            colorHex: String(format: "#%06X", color == 0 ? 0xFFFFFF : color),
            fansName: medal.name,
            fansLevel: medal.level,
            fansStartHex: medal.startHex,
            fansEndHex: medal.endHex,
            fansBorderHex: medal.borderHex
        )
    }

    /// The fan medal the sender wears: `user.medal{name, level}`
    /// of the rich user in info[0][15], else the legacy info[3]
    /// (`[level, name, streamer, room, …]`); empty without a name.
    /// Colours are the medal's own: rich `color_start`/`color`/
    /// `color_end`/`color_border`, else legacy indices 8 (or 4) /
    /// 9 / 7. Only colours belonging to the selected medal are
    /// used, never another badge's.
    private static func medal(from info: JSONValue) -> (name: String, level: String, startHex: String, endHex: String, borderHex: String) {
        func levelText(_ value: JSONValue) -> String {
            guard let n = value.intValue, n > 0 else { return "" }
            return "\(n)"
        }
        func colorHex(_ value: JSONValue) -> String? {
            guard let n = value.intValue, n >= 0, n <= 0xFFFFFF else { return nil }
            return String(format: "#%06X", n)
        }
        // Rich path: info[0][15] is a JSON string with the user.
        if let richString = info[0][15].stringValue,
           let richData = richString.data(using: .utf8),
           let rich = JSONValue.parse(richData) {
            let medalValue = rich["user"]["medal"]
            if let name = medalValue["name"].stringValue?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                let level = levelText(medalValue["level"])
                if let start = colorHex(medalValue["color_start"]) ?? colorHex(medalValue["color"]) {
                    return (name, level, start, colorHex(medalValue["color_end"]) ?? "", colorHex(medalValue["color_border"]) ?? "")
                }
                // Same medal as the legacy one but no native colour:
                // fall back to the legacy colours.
                let legacy = medal(fromLegacy: info[3])
                if legacy.name == name && legacy.level == level {
                    return (name, level, legacy.startHex, legacy.endHex, legacy.borderHex)
                }
                return (name, level, "", "", "")
            }
        }
        return medal(fromLegacy: info[3])
    }

    private static func medal(fromLegacy legacy: JSONValue) -> (name: String, level: String, startHex: String, endHex: String, borderHex: String) {
        let name = legacy[1].stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !name.isEmpty else { return ("", "", "", "", "") }
        let level: String = {
            guard let n = legacy[0].intValue, n > 0 else { return "" }
            return "\(n)"
        }()
        func colorHex(_ value: JSONValue) -> String? {
            guard let n = value.intValue, n >= 0, n <= 0xFFFFFF else { return nil }
            return String(format: "#%06X", n)
        }
        return (
            name,
            level,
            colorHex(legacy[8]) ?? colorHex(legacy[4]) ?? "",
            colorHex(legacy[9]) ?? "",
            colorHex(legacy[7]) ?? ""
        )
    }

#if !os(Linux)
    /// Live stream of danmaku for a room. Connects to the given host
    /// (from getDanmuInfo) or the default host, authenticates, sends a
    /// heartbeat every 30s, and yields items until cancelled.
    static func stream(roomID: String, token: String, host: String) -> AsyncStream<DanmakuItem> {
        AsyncStream { continuation in
            let task = Task {
                let socket: any DanmakuSocket = WebSocketTransport()
                let url = URL(string: "wss://\(host):\(defaultWSSPort)/sub")!
                do {
                    try await socket.connect(url: url, headers: ["Origin": "https://live.bilibili.com"])
                    try await socket.send(authPacket(roomID: Int(roomID) ?? 0, token: token))
                    let heartbeat = Task {
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .seconds(Int(heartbeatIntervalSeconds)))
                            try? await socket.send(heartbeatPacket())
                        }
                    }
                    defer { heartbeat.cancel() }
                    while !Task.isCancelled {
                        let data = try await socket.receive()
                        for item in decodeMessage(data, roomID: roomID) {
                            continuation.yield(item)
                        }
                    }
                } catch {
                    // Connection dropped: the stream simply ends; the
                    // room view falls back to its sample loop.
                }
                socket.close()
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
#endif
}
