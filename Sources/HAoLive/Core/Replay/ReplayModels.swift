// ReplayModels.swift
// HAo Live — live replay (直播回放) models.
// Port of the ref's live_vod archive model shape (ArchiveVideo /
// ArchiveQuality), re-implemented for HAo Live's types. Only the five
// platforms the ref's replay catalog supports have replays:
// huya, douyu, bilibili, soop, chzzk. Every other platform shows no
// replay section at all — no orphaned or dead UI.

import Foundation

/// One recorded broadcast in a room's replay list. No media URL is
/// kept here: stream URLs are resolved fresh at play time (they expire).
struct ReplayRecording: Identifiable, Hashable, Sendable {
    /// "<platform>:<videoID>" — unique across platforms.
    var id: String { "\(platform.rawValue):\(videoID)" }
    var platform: LivePlatform
    /// Platform video id: huya vid / douyu hash_id / bili bvid /
    /// soop title_no / chzzk videoNo.
    var videoID: String
    /// Author id the list was fetched with (uid / up_id / mid /
    /// bj id / channelId).
    var authorID: String
    var title: String
    var authorName: String
    var coverURL: String
    var publishedAt: Date?
    /// Seconds; 0 when the platform reports none.
    var duration: TimeInterval
    /// Huya's own date label ("2026-11-28"), when supplied.
    var dateLabel: String?
    /// Douyu point_id (needed to sign the stream request).
    var pointID: String?
    /// Bilibili collection id (season_id or series_id).
    var seasonID: String?
    /// Bilibili: true when seasonID is a season (not a series).
    var isSeason: Bool = false
}

/// One part of a recording (Bilibili multi-page video, SOOP
/// multi-file recording). Single-part recordings have no parts.
struct ReplayPart: Identifiable, Hashable, Sendable {
    /// Bilibili cid / SOOP file_order.
    var id: String
    var title: String
    var duration: TimeInterval
}

/// One playable rendition, freshly resolved. The URL is ephemeral —
/// never persisted.
struct ReplayQuality: Identifiable, Hashable, Sendable {
    var id: String
    var label: String
    var url: URL
    var headers: [String: String] = [:]
    /// "hls" or "mp4" — the container hint for the player.
    var format: String
}

/// What a replay list page returns.
struct ReplayListPage: Sendable {
    var recordings: [ReplayRecording]
    var hasMore: Bool
}
