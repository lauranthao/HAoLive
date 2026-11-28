// DanmakuItem.swift
// HAo Live — one danmaku (live comment) message.
//
// Colour and title fields follow Pure Live's LiveMessage: the
// message colour (Bilibili's coloured danmaku, Douyu's `col`,
// Huya's font colour), the sender's name colour, the sender level
// (Douyu "Lv.N", Bigo's grade) and the fan medal (name, level and
// its native gradient colours). Empty means "not provided".

import Foundation

struct DanmakuItem: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var roomID: String
    var user: String
    var text: String
    /// Hex colour string; empty means "platform default colour".
    var colorHex: String
    var timestamp: Date
    /// Sender name colour ("#RRGGBB"); empty falls back to the
    /// message colour (Pure Live's `nameColor ?? color`).
    var nameColorHex: String
    /// Sender level ("12" renders as "Lv.12"); Douyu and Bigo only.
    var userLevel: String
    /// Fan medal name and level ("粉丝牌", "12").
    var fansName: String
    var fansLevel: String
    /// Native medal gradient colours ("#RRGGBB"); Bilibili only.
    var fansStartHex: String
    var fansEndHex: String
    var fansBorderHex: String
    /// Badge image URLs (17LIVE only in the reference).
    var badges: [String]

    init(id: String = UUID().uuidString, roomID: String, user: String, text: String, colorHex: String = "", timestamp: Date = Date(), nameColorHex: String = "", userLevel: String = "", fansName: String = "", fansLevel: String = "", fansStartHex: String = "", fansEndHex: String = "", fansBorderHex: String = "", badges: [String] = []) {
        self.id = id
        self.roomID = roomID
        self.user = user
        self.text = text
        self.colorHex = colorHex
        self.timestamp = timestamp
        self.nameColorHex = nameColorHex
        self.userLevel = userLevel
        self.fansName = fansName
        self.fansLevel = fansLevel
        self.fansStartHex = fansStartHex
        self.fansEndHex = fansEndHex
        self.fansBorderHex = fansBorderHex
        self.badges = badges
    }
}
