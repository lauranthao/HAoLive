// ReplayService.swift
// HAo Live — live replay (直播回放) service.
// Port of the ref's live_vod archive APIs, re-implemented for HAo Live's
// types (HTTPClient / JSONValue / the app's pure-Swift MD5).
// Only huya, douyu, bilibili, soop, chzzk have replays — exactly the
// ref's replay catalog. Every other platform shows no replay section.
//
// Verified live from the VM (2026-11-28): Douyu identity + author list
// + detail markers + signer (harness, 3 playable tiers); Bilibili
// identity + collections; SOOP list + detail; CHZZK list + detail +
// manifest. Huya identity verified; its archive list answers code 5
// "unknown error" from this datacenter egress (two anchors, incl. a
// famous one) — implemented exactly per the ref; needs a real phone
// to confirm.

import Foundation

enum ReplayError: Error, LocalizedError {
    case unsupportedPlatform
    case notFound(String)
    case unavailable(String)
    case apiChanged(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedPlatform: return "该平台暂无直播回放"
        case .notFound(let what): return "\(what)不存在或已被删除"
        case .unavailable(let what): return what
        case .apiChanged: return "回放接口变了，暂时看不了"
        case .network(let what): return what
        }
    }
}

enum ReplayService {
    static let supportedPlatforms: Set<LivePlatform> = [.huya, .douyu, .bilibili, .soop, .chzzk]

    static func supportsReplay(_ platform: LivePlatform) -> Bool {
        supportedPlatforms.contains(platform)
    }

    // MARK: - Author identity

    /// The author id a platform's replay list needs. Huya/Douyu/Bilibili
    /// resolve it from the room; SOOP's roomID is the bj id and CHZZK's
    /// roomID is the channel id already.
    static func authorID(platform: LivePlatform, roomID: String) async throws -> String {
        switch platform {
        case .huya:
            let json = try await HTTPClient.shared.getJSON(
                "https://mp.huya.com/cache.php?m=Live&do=profileRoom&roomid=\(roomID)&showSecret=1",
                headers: huyaPageHeaders
            )
            guard let uid = json["data"]["profileInfo"]["uid"].stringValue, !uid.isEmpty else {
                throw ReplayError.notFound("主播")
            }
            return uid
        case .douyu:
            let json = try await HTTPClient.shared.getJSON(
                "https://www.douyu.com/betard/\(roomID)",
                headers: douyuHeaders
            )
            guard let upID = json["room"]["up_id"].stringValue, !upID.isEmpty else {
                throw ReplayError.notFound("主播")
            }
            return upID
        case .bilibili:
            let json = try await HTTPClient.shared.getJSON(
                "https://api.live.bilibili.com/room/v1/Room/room_init?id=\(roomID)",
                headers: bilibiliHeaders
            )
            guard json["code"].intValue == 0,
                  let uid = json["data"]["uid"].stringValue, !uid.isEmpty else {
                throw ReplayError.notFound("主播")
            }
            return uid
        case .soop, .chzzk:
            return roomID
        default:
            throw ReplayError.unsupportedPlatform
        }
    }

    // MARK: - List

    static func list(platform: LivePlatform, authorID: String, page: Int) async throws -> ReplayListPage {
        switch platform {
        case .huya: return try await huyaList(uid: authorID, page: page)
        case .douyu: return try await douyuList(upID: authorID, page: page)
        case .bilibili: return try await bilibiliList(mid: authorID, page: page)
        case .soop: return try await soopList(author: authorID, page: page)
        case .chzzk: return try await chzzkList(channel: authorID, page: page)
        default: throw ReplayError.unsupportedPlatform
        }
    }

    // MARK: - Parts & qualities

    /// Parts of a recording, for the part picker. Empty = single part:
    /// call qualities(for:part:) with nil and play it directly.
    static func parts(for recording: ReplayRecording) async throws -> [ReplayPart] {
        switch recording.platform {
        case .bilibili:
            let pages = try await bilibiliParts(bvid: recording.videoID)
            return pages.count > 1 ? pages : []
        case .soop:
            let parts = try await soopParts(titleNo: recording.videoID)
            return parts.count > 1 ? parts : []
        default:
            return []
        }
    }

    /// Playable renditions of a recording (best first). `part` selects
    /// one part for multi-part recordings; nil plays the first part.
    static func qualities(for recording: ReplayRecording, part: ReplayPart?) async throws -> [ReplayQuality] {
        switch recording.platform {
        case .huya: return try await huyaQualities(videoID: recording.videoID)
        case .douyu: return try await douyuQualities(recording: recording)
        case .bilibili: return try await bilibiliQualities(bvid: recording.videoID, part: part)
        case .soop: return try await soopQualities(titleNo: recording.videoID, part: part)
        case .chzzk: return try await chzzkQualities(videoNo: recording.videoID)
        default: throw ReplayError.unsupportedPlatform
        }
    }

    // MARK: - Shared headers

    private static var huyaPageHeaders: [String: String] {
        ["Referer": "https://www.huya.com/", "User-Agent": PlaybackHeaders.desktopUA]
    }

    private static var huyaMediaHeaders: [String: String] {
        ["Referer": "https://www.huya.com/", "User-Agent": PlaybackHeaders.desktopUA]
    }

    private static var douyuHeaders: [String: String] {
        ["Referer": "https://www.douyu.com/", "User-Agent": PlaybackHeaders.desktopUA]
    }

    private static var douyuVodHeaders: [String: String] {
        ["Referer": "https://v.douyu.com/", "User-Agent": PlaybackHeaders.desktopUA]
    }

    private static var bilibiliHeaders: [String: String] {
        ["Referer": "https://www.bilibili.com/", "User-Agent": PlaybackHeaders.desktopUA]
    }

    private static var soopAPIHeaders: [String: String] {
        [
            "Accept": "*/*",
            "Origin": "https://www.sooplive.com",
            "Referer": "https://www.sooplive.com/",
            "Sec-Fetch-Dest": "empty",
            "Sec-Fetch-Mode": "cors",
            "Sec-Fetch-Site": "same-site",
            "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36",
        ]
    }

    private static var chzzkHeaders: [String: String] {
        ["User-Agent": PlaybackHeaders.desktopUA, "Origin": "https://chzzk.naver.com", "Referer": "https://chzzk.naver.com/"]
    }

    // MARK: - Helpers

    /// "HH:MM:SS" -> seconds; anything else -> 0.
    /// "HH:MM:SS" or "MM:SS" (or plain seconds) -> seconds.
    /// Same fold as the ref's douyuVodDuration: every part is
    /// seconds = seconds * 60 + part, so "120:04" is 7204s.
    /// Parts > 3 or non-numeric -> 0; capped at one year.
    static func hmsDuration(_ raw: String?) -> TimeInterval {
        guard let raw else { return 0 }
        let parts = raw.split(separator: ":").compactMap { Double($0) }
        guard parts.count >= 1, parts.count <= 3, parts.allSatisfy({ $0 >= 0 && $0.isFinite }) else { return 0 }
        let seconds = parts.reduce(0.0) { $0 * 60 + $1 }
        guard seconds <= 31_536_000 else { return 0 }
        return seconds
    }

    /// Scheme-relative or bare-host image URL -> absolute https URL.
    static func imageURL(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return raw }
        if raw.hasPrefix("//") { return "https:" + raw }
        return raw
    }

    /// "2026-11-27 15:00:00" in KST -> Date.
    private static func kstDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.timeZone = TimeZone(secondsFromGMT: 9 * 3600)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.date(from: raw)
    }

    private static func epochDate(seconds: Int?) -> Date? {
        guard let seconds, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private static func epochDate(milliseconds: Int?) -> Date? {
        guard let ms = milliseconds, ms > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    }

    // MARK: - Huya

    private static func huyaList(uid: String, page: Int) async throws -> ReplayListPage {
        guard page >= 1, page <= 10000 else { throw ReplayError.apiChanged("页码") }
        let data = try await HTTPClient.shared.get(
            "https://www.huya.com/video/u/\(uid)?tabName=live&pageIndex=\(page)",
            headers: huyaPageHeaders
        )
        guard let html = String(data: data, encoding: .utf8) else { throw ReplayError.apiChanged("回放列表") }
        return try parseHuyaList(html: html, uid: uid, page: page)
    }

    /// Pure parser: the HNF_GLOBAL_INIT script's userPageLiveRecordVideoRsp.
    static func parseHuyaList(html: String, uid: String, page: Int) throws -> ReplayListPage {
        guard html.count <= 8 * 1024 * 1024 else { throw ReplayError.apiChanged("回放列表") }
        guard let assignRange = html.range(of: "window.HNF_GLOBAL_INIT"),
              let keyRange = html.range(of: "\"userPageLiveRecordVideoRsp\"", range: assignRange.upperBound..<html.endIndex),
              let colonRange = html.range(of: ":", range: keyRange.upperBound..<html.endIndex),
              let braceIndex = html[colonRange.upperBound...].firstIndex(of: "{"),
              let literal = HaoText.extractJSONObject(html, from: braceIndex) else {
            throw ReplayError.apiChanged("回放列表")
        }
        // Tars prototype functions are metadata, never evaluated.
        let cleaned = literal.replacingOccurrences(
            of: "\"_(?:proto|write|read)\"\\s*:\\s*function\\s*\\([^)]{0,128}\\)\\s*\\{[^{}]{0,1024}\\}",
            with: "\"_proto\":null",
            options: .regularExpression
        )
        guard let json = JSONValue.parse(Data(cleaned.utf8)),
              json["respHeader"]["code"].intValue == 0 else {
            throw ReplayError.apiChanged("回放列表")
        }
        let rows = json["videoDataList"]["value"].arrayValue
        guard rows.count <= 100 else { throw ReplayError.apiChanged("回放列表") }
        var seen = Set<String>()
        var recordings: [ReplayRecording] = []
        for row in rows {
            let data = row["videoData"]
            guard let id = data["vid"].stringValue, !id.isEmpty,
                  id.range(of: #"^[1-9][0-9]{0,18}$"#, options: .regularExpression) != nil,
                  seen.insert(id).inserted else { continue }
            let title = HaoText.stripTags(data["videoTitle"].stringValue ?? "")
            guard !title.isEmpty else { continue }
            // Never attribute another presenter's video to this uid.
            if let actual = data["userInfo"]["uid"].stringValue, actual != uid { continue }
            let covers = data["covers"]
            recordings.append(ReplayRecording(
                platform: .huya,
                videoID: id,
                authorID: uid,
                title: title,
                authorName: data["userInfo"]["userNick"].stringValue ?? "",
                coverURL: imageURL(covers["cover320"].stringValue ?? covers["cover"].stringValue),
                publishedAt: nil,
                duration: hmsDuration(data["duration"].stringValue),
                dateLabel: row["date"].stringValue
            ))
        }
        let total = json["total"].intValue
        return ReplayListPage(
            recordings: recordings,
            hasMore: !rows.isEmpty && total != nil && page * 10 < total!
        )
    }

    private static func huyaQualities(videoID: String) async throws -> [ReplayQuality] {
        let json = try await HTTPClient.shared.getJSON(
            "https://liveapi.huya.com/moment/getMomentContent?videoId=\(videoID)",
            headers: huyaMediaHeaders
        )
        let definitions = json["data"]["moment"]["videoInfo"]["definitions"].arrayValue
        var seen = Set<String>()
        var qualities: [(sort: Int, quality: ReplayQuality)] = []
        for item in definitions {
            guard let urlString = huyaReplayURL(item["m3u8"].stringValue ?? item["url"].stringValue),
                  let url = URL(string: urlString) else { continue }
            let definition = URLComponents(string: urlString)?.queryItems?.first(where: { $0.name == "definition" })?.value ?? ""
            guard seen.insert(definition).inserted else { continue }
            let isSource = definition == "yuanhua"
            let label: String
            if isSource {
                label = "原画"
            } else if let defName = item["defName"].stringValue, !defName.isEmpty {
                label = defName
            } else {
                label = ["1300": "720P", "350": "360P"][definition] ?? "默认"
            }
            let sort = isSource ? (1 << 30) : max(item["height"].intValue ?? 0, 0)
            qualities.append((sort: sort, quality: ReplayQuality(
                id: definition.isEmpty ? label : definition,
                label: label,
                url: url,
                headers: huyaMediaHeaders,
                format: "hls"
            )))
        }
        guard !qualities.isEmpty else { throw ReplayError.unavailable("该回放暂无可播画质") }
        return qualities.sorted { $0.sort > $1.sort }.map(\.quality)
    }

    /// An http(s) .m3u8 URL; http:// on huya.com is upgraded to https.
    private static func huyaReplayURL(_ raw: String?) -> String? {
        guard let raw, let url = URL(string: raw.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme, scheme == "http" || scheme == "https",
              url.path.lowercased().hasSuffix(".m3u8") else { return nil }
        if scheme == "http", (url.host ?? "").hasSuffix("huya.com") {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.scheme = "https"
            return components?.url?.absoluteString
        }
        return raw.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Douyu

    private static func douyuList(upID: String, page: Int) async throws -> ReplayListPage {
        let json = try await HTTPClient.shared.getJSON(
            "https://v.douyu.com/wgapi/vod/center/authorShowVideoList?up_id=\(upID)&page=\(page)&limit=10",
            headers: douyuVodHeaders
        )
        guard json["error"].intValue == 0 else { throw ReplayError.apiChanged("回放列表") }
        let count = json["data"]["count"].intValue ?? 0
        var recordings: [ReplayRecording] = []
        for session in json["data"]["list"].arrayValue {
            for video in session["video_list"].arrayValue {
                guard let id = video["hash_id"].stringValue ?? video["hashId"].stringValue ?? video["vid"].stringValue,
                      !id.isEmpty else { continue }
                let title = HaoText.stripTags(video["title"].stringValue ?? video["name"].stringValue ?? "")
                guard !title.isEmpty else { continue }
                let duration: TimeInterval
                if let seconds = video["video_duration"].intValue, seconds > 0 {
                    duration = TimeInterval(seconds)
                } else {
                    duration = hmsDuration(video["video_str_duration"].stringValue)
                }
                recordings.append(ReplayRecording(
                    platform: .douyu,
                    videoID: id,
                    authorID: upID,
                    title: title,
                    authorName: HaoText.stripTags(video["owner"].stringValue ?? video["nickname"].stringValue ?? video["author"].stringValue ?? video["author_name"].stringValue ?? ""),
                    coverURL: imageURL(video["video_pic"].stringValue ?? video["cover"].stringValue ?? video["pic"].stringValue),
                    publishedAt: epochDate(seconds: video["start_time"].intValue ?? video["create_time"].intValue ?? video["ctime"].intValue ?? video["publish_time"].intValue),
                    duration: duration,
                    pointID: video["point_id"].stringValue
                ))
            }
        }
        return ReplayListPage(recordings: recordings, hasMore: page * 10 < count)
    }

    private static func douyuQualities(recording: ReplayRecording) async throws -> [ReplayQuality] {
        let data = try await HTTPClient.shared.get(
            "https://v.douyu.com/show/\(recording.videoID)",
            headers: douyuVodHeaders
        )
        guard let html = String(data: data, encoding: .utf8) else { throw ReplayError.apiChanged("回放详情") }
        // ROOM: {"vid":"...","point_id":...} inside window.$DATA.
        guard let dataRange = html.range(of: "window.$DATA"),
              let roomRange = html.range(of: "ROOM:", range: dataRange.upperBound..<html.endIndex),
              let braceIndex = html[roomRange.upperBound...].firstIndex(of: "{"),
              let roomLiteral = HaoText.extractJSONObject(html, from: braceIndex),
              let room = JSONValue.parse(Data(roomLiteral.utf8)),
              room["vid"].stringValue == recording.videoID,
              let pointID = room["point_id"].stringValue, !pointID.isEmpty else {
            throw ReplayError.apiChanged("回放详情")
        }
        // The daily signing descriptor script.
        guard let fnRange = html.range(of: "function ub98484234"),
              let scriptOpen = html[..<fnRange.lowerBound].range(of: "<script", options: .backwards),
              let scriptStart = html.range(of: ">", range: scriptOpen.upperBound..<html.endIndex),
              let scriptClose = html.range(of: "</script>", range: fnRange.lowerBound..<html.endIndex) else {
            throw ReplayError.apiChanged("回放签名")
        }
        let script = String(html[scriptStart.upperBound..<scriptClose.lowerBound])
        let signer = try DouyuVodSigner.fromScript(script)
        let form = try signer.form(
            pointId: pointID,
            videoId: recording.videoID,
            did: douyuDeviceID,
            seconds: Int(Date().timeIntervalSince1970)
        )
        let json = try await HTTPClient.shared.postFormJSON(
            "https://v.douyu.com/wgapi/vodnc/front/stream/getStreamUrlWeb",
            fields: form,
            headers: douyuVodHeaders
        )
        guard json["error"].intValue == 0 else { throw ReplayError.apiChanged("回放取流") }
        var tiers: [(level: Int, quality: ReplayQuality)] = []
        for (key, value) in json["data"]["thumb_video"].objectValue {
            guard let urlString = value["url"].stringValue,
                  let url = URL(string: urlString),
                  value["has_pms"].intValue == 1 || value["now_free"].intValue == 1 else { continue }
            tiers.append((level: value["level"].intValue ?? 0, quality: ReplayQuality(
                id: key,
                label: value["name"].stringValue ?? key,
                url: url,
                headers: douyuVodHeaders,
                format: "hls"
            )))
        }
        guard !tiers.isEmpty else { throw ReplayError.unavailable("该回放暂无可播画质") }
        return tiers.sorted { $0.level > $1.level }.map(\.quality)
    }

    /// This client's anonymous 32-hex device id, stable across launches.
    private static var douyuDeviceID: String {
        let key = "hao.live.douyuReplayDid"
        if let saved = UserDefaults.standard.string(forKey: key), saved.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil {
            return saved
        }
        let did = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(did, forKey: key)
        return did
    }

    // MARK: - Bilibili

    /// Guest buvid pair from finger/spi — it is what makes
    /// x/player/playurl answer for a guest. Cached per process.
    /// nonisolated(unsafe) like the other per-process caches
    /// (DouyinSite.roomInfoCache): written only from the service's
    /// own async calls, read after await.
    private nonisolated(unsafe) static var bilibiliBuvid: (String, String)?
    private static var bilibiliBuvidHeaders: [String: String] {
        get async throws {
            if let pair = bilibiliBuvid {
                return bilibiliHeaders(withCookie: "buvid3=\(pair.0); buvid4=\(pair.1)")
            }
            let json = try await HTTPClient.shared.getJSON(
                "https://api.bilibili.com/x/frontend/finger/spi",
                headers: bilibiliHeaders
            )
            guard let b3 = json["data"]["b_3"].stringValue, !b3.isEmpty else {
                throw ReplayError.apiChanged("B站回放")
            }
            let b4 = json["data"]["b_4"].stringValue ?? ""
            bilibiliBuvid = (b3, b4)
            return bilibiliHeaders(withCookie: "buvid3=\(b3); buvid4=\(b4)")
        }
    }

    private static func bilibiliHeaders(withCookie cookie: String? = nil) -> [String: String] {
        var headers = bilibiliHeaders
        if let cookie { headers["Cookie"] = cookie }
        return headers
    }

    /// The replay collections of one UP: seasons/series whose name is a
    /// live-replay label. The catalog picks the newest collection.
    private static func bilibiliCollections(mid: String, page: Int) async throws -> (collections: [(id: String, isSeason: Bool)], hasMore: Bool) {
        let headers = try await bilibiliBuvidHeaders
        let json = try await HTTPClient.shared.getJSON(
            "https://api.bilibili.com/x/polymer/web-space/seasons_series_list?mid=\(mid)&page_num=\(page)&page_size=20",
            headers: headers.merging(["Referer": "https://space.bilibili.com/\(mid)/"]) { _, new in new }
        )
        guard json["code"].intValue == 0 else { throw ReplayError.apiChanged("回放合集") }
        let labelPattern = #"直播[\s·・_-]*(回放|回看|录像|录播)|live[\s_-]*(replay|archive|vod)"#
        var collections: [(id: String, isSeason: Bool, updated: Int)] = []
        let items = json["data"]["items_lists"]
        for series in items["series_list"].arrayValue {
            let meta = series["meta"]
            guard meta["mid"].stringValue == mid,
                  let name = meta["name"].stringValue,
                  name.range(of: labelPattern, options: [.regularExpression, .caseInsensitive]) != nil,
                  let id = meta["series_id"].stringValue, !id.isEmpty else { continue }
            collections.append((id: id, isSeason: false, updated: meta["last_update_ts"].intValue ?? meta["mtime"].intValue ?? meta["ptime"].intValue ?? 0))
        }
        for season in items["seasons_list"].arrayValue {
            let meta = season["meta"]
            guard meta["mid"].stringValue == mid,
                  let name = meta["name"].stringValue,
                  name.range(of: labelPattern, options: [.regularExpression, .caseInsensitive]) != nil,
                  let id = meta["season_id"].stringValue, !id.isEmpty else { continue }
            collections.append((id: id, isSeason: true, updated: meta["last_update_ts"].intValue ?? meta["mtime"].intValue ?? meta["ptime"].intValue ?? 0))
        }
        collections.sort { $0.updated > $1.updated }
        let total = items["page"]["total"].intValue ?? 0
        return (collections: collections.map { ($0.id, $0.isSeason) }, hasMore: page * 20 < total)
    }

    private static func bilibiliList(mid: String, page: Int) async throws -> ReplayListPage {
        // The replay list is the newest replay collection's archives.
        // Page 1 walks the collections until one has archives; later
        // pages walk that same collection (cached per mid).
        if page == 1 {
            bilibiliCollectionCache.removeValue(forKey: mid)
            let (collections, _) = try await bilibiliCollections(mid: mid, page: 1)
            for collection in collections {
                let pageResult = try await bilibiliArchives(mid: mid, collection: collection, page: 1)
                if !pageResult.recordings.isEmpty {
                    bilibiliCollectionCache[mid] = collection
                    return pageResult
                }
            }
            return ReplayListPage(recordings: [], hasMore: false)
        }
        guard let collection = bilibiliCollectionCache[mid] else {
            return ReplayListPage(recordings: [], hasMore: false)
        }
        return try await bilibiliArchives(mid: mid, collection: collection, page: page)
    }

    private nonisolated(unsafe) static var bilibiliCollectionCache: [String: (id: String, isSeason: Bool)] = [:]

    private static func bilibiliArchives(mid: String, collection: (id: String, isSeason: Bool), page: Int) async throws -> ReplayListPage {
        let headers = try await bilibiliBuvidHeaders
        let url: String
        if collection.isSeason {
            url = "https://api.bilibili.com/x/polymer/web-space/seasons_archives_list?mid=\(mid)&season_id=\(collection.id)&sort_reverse=false&page_num=\(page)&page_size=20"
        } else {
            url = "https://api.bilibili.com/x/series/archives?mid=\(mid)&series_id=\(collection.id)&only_normal=true&sort=desc&pn=\(page)&ps=20"
        }
        let json = try await HTTPClient.shared.getJSON(url, headers: headers)
        guard json["code"].intValue == 0 else { throw ReplayError.apiChanged("回放列表") }
        var recordings: [ReplayRecording] = []
        for archive in json["data"]["archives"].arrayValue {
            guard let bvid = archive["bvid"].stringValue,
                  bvid.range(of: #"^BV[0-9A-Za-z]{10}$"#, options: .regularExpression) != nil,
                  let title = archive["title"].stringValue, !title.isEmpty else { continue }
            recordings.append(ReplayRecording(
                platform: .bilibili,
                videoID: bvid,
                authorID: mid,
                title: title,
                authorName: archive["owner"]["name"].stringValue ?? "",
                coverURL: imageURL(archive["pic"].stringValue),
                publishedAt: epochDate(seconds: archive["pubdate"].intValue),
                duration: TimeInterval(archive["duration"].intValue ?? 0),
                seasonID: collection.id,
                isSeason: collection.isSeason
            ))
        }
        let total = json["data"]["page"]["total"].intValue ?? 0
        return ReplayListPage(recordings: recordings, hasMore: page * 20 < total)
    }

    private static func bilibiliParts(bvid: String) async throws -> [ReplayPart] {
        let view = try await bilibiliView(bvid: bvid)
        return view.pages.map { ReplayPart(id: "\($0.cid)", title: $0.part, duration: TimeInterval($0.duration)) }
    }

    private static func bilibiliView(bvid: String) async throws -> (pages: [(cid: Int, part: String, duration: Int)], title: String) {
        let headers = try await bilibiliBuvidHeaders
        let json = try await HTTPClient.shared.getJSON(
            "https://api.bilibili.com/x/web-interface/view?bvid=\(bvid)",
            headers: headers
        )
        guard json["code"].intValue == 0 else { throw ReplayError.apiChanged("回放详情") }
        let pages = json["data"]["pages"].arrayValue.compactMap { page -> (cid: Int, part: String, duration: Int)? in
            guard let cid = page["cid"].intValue else { return nil }
            return (cid: cid, part: page["part"].stringValue ?? "P\(page["page"].intValue ?? 1)", duration: page["duration"].intValue ?? 0)
        }
        guard !pages.isEmpty else { throw ReplayError.notFound("回放分集") }
        return (pages: pages, title: json["data"]["title"].stringValue ?? "")
    }

    private static func bilibiliQualities(bvid: String, part: ReplayPart?) async throws -> [ReplayQuality] {
        let cid: Int
        if let part, let parsed = Int(part.id) {
            cid = parsed
        } else {
            let view = try await bilibiliView(bvid: bvid)
            cid = view.pages.first?.cid ?? 0
        }
        guard cid > 0 else { throw ReplayError.notFound("回放分集") }
        let headers = try await bilibiliBuvidHeaders
        // Muxed MP4 route (fnval=0, platform=html5): one seekable file.
        let json = try await HTTPClient.shared.getJSON(
            "https://api.bilibili.com/x/player/playurl?bvid=\(bvid)&cid=\(cid)&qn=80&fnval=0&fnver=0&fourk=1&platform=html5&high_quality=1",
            headers: headers.merging(["Referer": "https://www.bilibili.com/video/\(bvid)/"]) { _, new in new }
        )
        guard json["code"].intValue == 0 else { throw ReplayError.apiChanged("回放取流") }
        let durl = json["data"]["durl"].arrayValue
        guard let first = durl.first, let urlString = first["url"].stringValue, let url = URL(string: urlString) else {
            throw ReplayError.unavailable("该回放暂无可播画质")
        }
        let qn = json["data"]["quality"].intValue ?? 80
        return [ReplayQuality(
            id: "\(qn)",
            label: bilibiliQualityLabel(qn),
            url: url,
            headers: headers,
            format: "mp4"
        )]
    }

    private static func bilibiliQualityLabel(_ qn: Int) -> String {
        switch qn {
        case 127: return "8K"
        case 126: return "杜比视界"
        case 125: return "HDR"
        case 120: return "4K"
        case 116: return "1080P60"
        case 112: return "1080P+"
        case 80: return "1080P"
        case 74: return "720P60"
        case 64: return "720P"
        case 32: return "480P"
        case 16: return "360P"
        default: return "默认"
        }
    }

    // MARK: - SOOP

    private static func soopList(author: String, page: Int) async throws -> ReplayListPage {
        guard page >= 1, page <= 100000 else { throw ReplayError.apiChanged("页码") }
        let json = try await HTTPClient.shared.getJSON(
            "https://chapi.sooplive.com/api/\(author)/vods/review?page=\(page)&per_page=20&orderby=reg_date",
            headers: soopAPIHeaders
        )
        let meta = json["meta"]
        guard meta["current_page"].intValue == page, meta["last_page"].intValue != nil else {
            throw ReplayError.apiChanged("回放列表")
        }
        var recordings: [ReplayRecording] = []
        var seen = Set<String>()
        for row in json["data"].arrayValue {
            guard row["user_id"].stringValue == author else { continue }
            let ucc = row["ucc"]
            let id = row["title_no"].stringValue ?? ""
            let title = HaoText.stripTags(row["title_name"].stringValue ?? "")
            guard id.range(of: #"^[1-9][0-9]{0,18}$"#, options: .regularExpression) != nil,
                  !title.isEmpty, seen.insert(id).inserted else { continue }
            recordings.append(ReplayRecording(
                platform: .soop,
                videoID: id,
                authorID: author,
                title: title,
                authorName: row["user_nick"].stringValue ?? "",
                coverURL: imageURL(ucc["thumb"].stringValue),
                publishedAt: kstDate(row["reg_date"].stringValue),
                duration: TimeInterval(ucc["total_file_duration"].intValue ?? 0) / 1000
            ))
        }
        return ReplayListPage(recordings: recordings, hasMore: page < (meta["last_page"].intValue ?? page))
    }

    private static func soopParts(titleNo: String) async throws -> [ReplayPart] {
        let detail = try await soopDetail(titleNo: titleNo)
        return detail.parts.map { ReplayPart(id: "\($0.order)", title: $0.title, duration: $0.duration) }
    }

    private static func soopQualities(titleNo: String, part: ReplayPart?) async throws -> [ReplayQuality] {
        let detail = try await soopDetail(titleNo: titleNo)
        let order = part.flatMap { Int($0.id) } ?? detail.parts.first?.order
        guard let selected = detail.parts.first(where: { $0.order == order }) ?? detail.parts.first else {
            throw ReplayError.unavailable("该回放暂无可播文件")
        }
        return selected.qualities.map { quality in
            ReplayQuality(
                id: quality.id,
                label: quality.label,
                url: quality.url,
                headers: ["Referer": "https://vod.sooplive.com/player/\(titleNo)", "User-Agent": PlaybackHeaders.desktopUA],
                format: quality.url.absoluteString.lowercased().hasSuffix(".m3u8") ? "hls" : "mp4"
            )
        }
    }

    private struct SoopPartDetail {
        let order: Int
        let title: String
        let duration: TimeInterval
        let qualities: [(id: String, label: String, url: URL)]
    }

    private static func soopDetail(titleNo: String) async throws -> (title: String, parts: [SoopPartDetail]) {
        let json = try await HTTPClient.shared.postFormJSON(
            "https://api.m.sooplive.com/station/video/a/view",
            fields: ["nTitleNo": titleNo, "nApiLevel": "10"],
            headers: soopAPIHeaders
        )
        let data = json["data"]
        if data["code"].intValue == -6221 { throw ReplayError.notFound("回放") }
        if data["code"].intValue == -6205 { throw ReplayError.unavailable("该回放不公开") }
        if data["adult_status"].stringValue == "notLogin" { throw ReplayError.unavailable("该回放需要登录验证") }
        if data["is_paid"].boolValue == true || data["is_ppv"].boolValue == true {
            throw ReplayError.unavailable("付费回放暂不支持")
        }
        guard json["result"].intValue == 1, data["title_no"].stringValue == titleNo else {
            throw ReplayError.apiChanged("回放详情")
        }
        let title = HaoText.stripTags(data["title"].stringValue ?? "")
        let rows = data["files"].arrayValue
        guard rows.count <= 500 else { throw ReplayError.apiChanged("回放详情") }
        var parts: [SoopPartDetail] = []
        var seenOrders = Set<Int>()
        for row in rows {
            guard row["hide"].stringValue != "Y",
                  let order = row["file_order"].intValue, order >= 1, order <= 100000,
                  seenOrders.insert(order).inserted else { continue }
            var qualities: [(id: String, label: String, url: URL)] = []
            var seenIDs = Set<String>()
            let qualityInfo = row["quality_info"].arrayValue
            if !qualityInfo.isEmpty {
                for q in qualityInfo {
                    guard let key = q["name"].stringValue, !key.isEmpty, key.count <= 64,
                          let label = q["label"].stringValue, !label.isEmpty, label.count <= 64,
                          let file = q["file"].stringValue, let url = soopMediaURL(file),
                          seenIDs.insert(key).inserted else { continue }
                    qualities.append((id: key, label: label, url: url))
                }
            }
            if qualities.isEmpty, let file = row["file"].stringValue, let url = soopMediaURL(file) {
                qualities.append((id: "source", label: "原画", url: url))
            }
            guard !qualities.isEmpty else { continue }
            parts.append(SoopPartDetail(
                order: order,
                title: "\(title) · \(order)",
                duration: TimeInterval(row["duration"].intValue ?? 0) / 1000,
                qualities: qualities
            ))
        }
        parts.sort { $0.order < $1.order }
        guard !parts.isEmpty else { throw ReplayError.unavailable("该回放暂无可播文件") }
        return (title: title, parts: parts)
    }

    /// https URL on a SOOP media host, else nil.
    private static func soopMediaURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              url.scheme == "https",
              url.user == nil, url.password == nil, url.port == nil,
              ["sooplive.com", "sooplive.co.kr", "afreecatv.com"].contains(where: { host in
                  url.host == host || (url.host ?? "").hasSuffix("." + host)
              }) else {
            return nil
        }
        return url
    }

    // MARK: - CHZZK

    private static func chzzkList(channel: String, page: Int) async throws -> ReplayListPage {
        guard page >= 1, page <= 10000 else { throw ReplayError.apiChanged("页码") }
        let json = try await HTTPClient.shared.getJSON(
            "https://api.chzzk.naver.com/service/v1/channels/\(channel)/videos?size=20&page=\(page - 1)&videoType=REPLAY&sortType=LATEST",
            headers: chzzkHeaders
        )
        guard json["code"].intValue == 200 else { throw ReplayError.apiChanged("回放列表") }
        let content = json["content"]
        guard content["page"].intValue == page - 1, let totalPages = content["totalPages"].intValue else {
            throw ReplayError.apiChanged("回放列表")
        }
        var recordings: [ReplayRecording] = []
        var seen = Set<String>()
        for row in content["data"].arrayValue {
            guard row["blindType"].stringValue == nil,
                  row["adult"].boolValue == false,
                  row["paidProductId"].stringValue == nil,
                  row["videoType"].stringValue == "REPLAY" else { continue }
            guard let id = row["videoNo"].intValue.map(String.init),
                  id.range(of: #"^[1-9][0-9]{0,18}$"#, options: .regularExpression) != nil,
                  let cid = row["channel"]["channelId"].stringValue, cid == channel,
                  let title = row["videoTitle"].stringValue, !title.isEmpty,
                  seen.insert(id).inserted else { continue }
            recordings.append(ReplayRecording(
                platform: .chzzk,
                videoID: id,
                authorID: channel,
                title: title,
                authorName: row["channel"]["channelName"].stringValue ?? "",
                coverURL: imageURL(row["thumbnailImageUrl"].stringValue),
                publishedAt: epochDate(milliseconds: row["publishDateAt"].intValue),
                duration: TimeInterval(row["duration"].intValue ?? 0)
            ))
        }
        return ReplayListPage(recordings: recordings, hasMore: page < totalPages)
    }

    private static func chzzkQualities(videoNo: String) async throws -> [ReplayQuality] {
        let json = try await HTTPClient.shared.getJSON(
            "https://api.chzzk.naver.com/service/v3/videos/\(videoNo)",
            headers: chzzkHeaders
        )
        guard json["code"].intValue == 200 else { throw ReplayError.apiChanged("回放详情") }
        let row = json["content"]
        // Public-only guards (same as the list filter, plus exposure).
        guard row["exposure"].boolValue == true || row["exposure"].stringValue == nil,
              row["blindType"].stringValue == nil,
              row["adult"].boolValue == false,
              row["paidProductId"].stringValue == nil,
              row["videoType"].stringValue == "REPLAY",
              row["videoNo"].intValue.map(String.init) == videoNo else {
            throw ReplayError.unavailable("该回放不公开")
        }
        // Path 1: the platform's public rewind HLS playlist.
        if let rewind = row["liveRewindPlaybackJson"].stringValue,
           let rewindData = rewind.data(using: .utf8),
           let rewindJSON = JSONValue.parse(rewindData),
           let media = rewindJSON["media"].arrayValue as [JSONValue]? {
            for item in media {
                guard item["mediaId"].stringValue == "HLS",
                      let path = item["path"].stringValue,
                      let url = URL(string: path),
                      url.scheme == "https", url.port == nil, url.user == nil, url.password == nil,
                      url.path.lowercased().hasSuffix(".m3u8"),
                      ["akamaized.net", "naver.com", "navercdn.com", "pstatic.net"].contains(where: { host in
                          url.host == host || (url.host ?? "").hasSuffix("." + host)
                      }) else {
                    continue
                }
                return [ReplayQuality(id: "auto", label: "Auto", url: url, headers: chzzkHeaders, format: "hls")]
            }
        }
        // Path 2: finished recording — neonplayer DASH manifest, take
        // the whole-file MP4 representations (avc1 + mp4a).
        guard row["vodStatus"].stringValue == "ABR_HLS",
              let vodID = row["videoId"].stringValue,
              vodID.range(of: #"^[A-Za-z0-9_-]{16,128}$"#, options: .regularExpression) != nil,
              let key = row["inKey"].stringValue, !key.isEmpty, key.count <= 2048 else {
            throw ReplayError.unavailable("该回放还在处理中")
        }
        let manifestURL = "https://apis.naver.com/neonplayer/vodplay/v1/playback/\(vodID)?key=\(key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key)&env=real&lc=en_US&cpl=en_US"
        let manifestData = try await HTTPClient.shared.get(
            manifestURL,
            headers: chzzkHeaders.merging(["Accept": "application/json"]) { _, new in new },
            timeout: 14
        )
        guard manifestData.count <= 2 * 1024 * 1024,
              let manifest = JSONValue.parse(manifestData) else {
            throw ReplayError.apiChanged("回放取流")
        }
        return try parseChzzkProgressive(manifest: manifest)
    }

    /// Whole-file H.264/AAC MP4 representations of one static period.
    private static func parseChzzkProgressive(manifest: JSONValue) throws -> [ReplayQuality] {
        guard manifest["type"].stringValue?.lowercased() == "static",
              let periods = manifest["period"].arrayValue as [JSONValue]?, periods.count == 1 else {
            throw ReplayError.apiChanged("回放取流")
        }
        let period = periods[0]
        func segmentedOrProtected(_ row: JSONValue) -> Bool {
            ["segmentTemplate", "segmentList", "segmentBase"].contains { row[$0].stringValue != nil || row[$0].arrayValue.isEmpty == false }
                || (row["contentProtection"].arrayValue.isEmpty == false)
        }
        guard !segmentedOrProtected(period) else { throw ReplayError.unavailable("该回放暂不支持播放") }
        var found: [Int: ReplayQuality] = [:]
        for track in period["adaptationSet"].arrayValue {
            guard !segmentedOrProtected(track) else { continue }
            for variant in track["representation"].arrayValue {
                guard !segmentedOrProtected(variant) else { continue }
                let mime = variant["mimeType"].stringValue ?? track["mimeType"].stringValue
                guard mime == "video/mp4" else { continue }
                let codecs = (variant["codecs"].stringValue ?? track["codecs"].stringValue ?? "")
                    .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                guard codecs.contains(where: { $0.hasPrefix("avc1.") }),
                      codecs.contains(where: { $0.hasPrefix("mp4a.") }) else { continue }
                guard let height = variant["height"].intValue ?? track["height"].intValue,
                      height >= 100, height <= 4320, found[height] == nil else { continue }
                for source in variant["baseURL"].arrayValue {
                    guard let raw = source["value"].stringValue,
                          let url = URL(string: raw),
                          url.scheme == "https", url.port == nil, url.user == nil, url.password == nil,
                          (url.host ?? "").hasSuffix(".akamaized.net"),
                          url.path.lowercased().hasSuffix(".mp4") else { continue }
                    found[height] = ReplayQuality(
                        id: "mp4-\(height)",
                        label: "\(height)p",
                        url: url,
                        headers: chzzkHeaders,
                        format: "mp4"
                    )
                    break
                }
            }
        }
        guard !found.isEmpty else { throw ReplayError.unavailable("该回放暂无可播画质") }
        return found.keys.sorted(by: >).compactMap { found[$0] }
    }
}
