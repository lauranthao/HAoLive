// SettingsStore.swift
// HAo Live — settings: theme, player, danmaku, cache. Local only.
//
// Danmaku fields follow Pure Live's DanmakuSettingsController
// (practical subset for the SwiftUI lanes: speed in px/s, display
// area fraction, font weight / letter spacing, stroke, max visible
// count, collapse-repeated). New fields carry defaults, so older
// saved settings (v1) still decode — the synthesized Codable init
// uses decodeIfPresent for defaulted properties.

import Combine
import Foundation

enum HaoLiveTheme: String, CaseIterable, Codable {
    case system
    case light
    case dark

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    @Published var theme: HaoLiveTheme = .system {
        didSet { save() }
    }
    /// Preferred quality on Wi-Fi (Pure Live's preferResolution;
    /// wzgrx default 原画, same as cellular).
    @Published var preferredQuality: String = "原画" {
        didSet { save() }
    }
    /// Preferred quality on cellular (Pure Live's
    /// preferResolutionCellular; wzgrx default 原画).
    @Published var preferredQualityCellular: String = "原画" {
        didSet { save() }
    }
    @Published var preferredLine: String = "" {
        didSet { save() }
    }
    /// mpv hardware decoding (Pure Live's hwdec setting):
    /// auto / auto-safe / no. wzgrx default is auto-safe
    /// (hardwareDecoding on -> preferredHardwareDecoder).
    /// Applied when the engine is created.
    @Published var hwdecMode: String = "auto-safe" {
        didSet { save() }
    }
    /// Show the on-screen diagnostics tag (render path + decoder +
    /// hwdec mode + buffer + speed + drops) on the video. Build 19:
    /// chen asked for a switch for it. Default on — the tag is the
    /// only way to see the render path on the device.
    @Published var showDiagnostics: Bool = true {
        didSet { save() }
    }

    // MARK: - Danmaku (Pure Live's DanmakuSettingsController, subset)
    @Published var danmakuEnabled: Bool = true {
        didSet { save() }
    }
    @Published var danmakuFontSize: Double = 14 {
        didSet { save() }
    }
    @Published var danmakuOpacity: Double = 0.9 {
        didSet { save() }
    }
    /// Scroll speed in points per second (Pure Live: 120 px/s).
    @Published var danmakuSpeed: Double = 120 {
        didSet { save() }
    }
    /// Fraction of the overlay height danmaku may use (0.25...1.0).
    @Published var danmakuArea: Double = 1.0 {
        didSet { save() }
    }
    /// Font weight 100...900 (Pure Live default 500).
    @Published var danmakuFontWeight: Int = 500 {
        didSet { save() }
    }
    @Published var danmakuLetterSpacing: Double = 0 {
        didSet { save() }
    }
    @Published var danmakuStrokeEnabled: Bool = true {
        didSet { save() }
    }
    /// Stroke width 0...4 (Pure Live default 1.5).
    @Published var danmakuStrokeWidth: Double = 1.5 {
        didSet { save() }
    }
    /// Max messages on screen at once (Pure Live default 48).
    @Published var danmakuMaxVisibleCount: Int = 48 {
        didSet { save() }
    }
    /// Collapse identical messages posted within a few seconds.
    @Published var danmakuCollapseRepeated: Bool = false {
        didSet { save() }
    }
    @Published var blockedKeywords: [String] = [] {
        didSet { save() }
    }
    @Published var blockedUsers: [String] = [] {
        didSet { save() }
    }

    /// Starred category ids ("{platform}-{id}"), shown first.
    @Published var favoriteCategoryIDs: [String] = [] {
        didSet { save() }
    }

    /// Wallpaper (HAo Music's wallpaper, ported): whether the picked
    /// photo shows behind the tab pages, and which file it is
    /// (relative name under Documents/wallpapers/). Default off.
    @Published var wallpaperEnabled: Bool = false {
        didSet { save() }
    }
    @Published var wallpaperCurrent: String = "" {
        didSet { save() }
    }

    /// The persisted shape. Internal (not private): the backup
    /// document carries it verbatim.
    struct Saved: Codable {
        var theme: HaoLiveTheme = .system
        var preferredQuality: String = "原画"
        var preferredQualityCellular: String = "原画"
        var preferredLine: String = ""
        var hwdecMode: String = "auto-safe"
        var showDiagnostics: Bool = true
        var danmakuEnabled: Bool = true
        var danmakuFontSize: Double = 14
        var danmakuOpacity: Double = 0.9
        var danmakuSpeed: Double = 120
        var danmakuArea: Double = 1.0
        var danmakuFontWeight: Int = 500
        var danmakuLetterSpacing: Double = 0
        var danmakuStrokeEnabled: Bool = true
        var danmakuStrokeWidth: Double = 1.5
        var danmakuMaxVisibleCount: Int = 48
        var danmakuCollapseRepeated: Bool = false
        var blockedKeywords: [String] = []
        var blockedUsers: [String] = []
        var favoriteCategoryIDs: [String] = []
        var wallpaperEnabled: Bool = false
        var wallpaperCurrent: String = ""
    }

    private let key = "hao.live.settings.v1"

    init() {
        load()
    }

    /// Image-cache size (URLCache disk + memory). The cover cache
    /// (NSCache) has no measurable size, so this is the number shown.
    var imageCacheSizeText: String {
        let bytes = URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        applyBackup(decoded)
    }

    /// The current settings as a persistable snapshot (also what
    /// save() writes; the backup document carries it verbatim).
    func snapshot() -> Saved {
        Saved(
            theme: theme,
            preferredQuality: preferredQuality,
            preferredQualityCellular: preferredQualityCellular,
            preferredLine: preferredLine,
            hwdecMode: hwdecMode,
            showDiagnostics: showDiagnostics,
            danmakuEnabled: danmakuEnabled,
            danmakuFontSize: danmakuFontSize,
            danmakuOpacity: danmakuOpacity,
            danmakuSpeed: danmakuSpeed,
            danmakuArea: danmakuArea,
            danmakuFontWeight: danmakuFontWeight,
            danmakuLetterSpacing: danmakuLetterSpacing,
            danmakuStrokeEnabled: danmakuStrokeEnabled,
            danmakuStrokeWidth: danmakuStrokeWidth,
            danmakuMaxVisibleCount: danmakuMaxVisibleCount,
            danmakuCollapseRepeated: danmakuCollapseRepeated,
            blockedKeywords: blockedKeywords,
            blockedUsers: blockedUsers,
            favoriteCategoryIDs: favoriteCategoryIDs,
            wallpaperEnabled: wallpaperEnabled,
            wallpaperCurrent: wallpaperCurrent
        )
    }

    /// Apply a snapshot (from disk or from a backup file). Every
    /// field assignment saves, so the result is persisted.
    func applyBackup(_ saved: Saved) {
        theme = saved.theme
        // Build 11: the old "" default ("automatic") is replaced by
        // wzgrx's 原画 default; an empty saved value means the user
        // never chose, so it migrates to 原画. An explicit "auto"
        // hwdec migrates to wzgrx's auto-safe default the same way.
        preferredQuality = saved.preferredQuality.isEmpty ? "原画" : saved.preferredQuality
        preferredQualityCellular = saved.preferredQualityCellular.isEmpty ? "原画" : saved.preferredQualityCellular
        preferredLine = saved.preferredLine
        hwdecMode = saved.hwdecMode == "auto" ? "auto-safe" : saved.hwdecMode
        showDiagnostics = saved.showDiagnostics
        danmakuEnabled = saved.danmakuEnabled
        danmakuFontSize = saved.danmakuFontSize
        danmakuOpacity = saved.danmakuOpacity
        danmakuSpeed = saved.danmakuSpeed
        danmakuArea = saved.danmakuArea
        danmakuFontWeight = saved.danmakuFontWeight
        danmakuLetterSpacing = saved.danmakuLetterSpacing
        danmakuStrokeEnabled = saved.danmakuStrokeEnabled
        danmakuStrokeWidth = saved.danmakuStrokeWidth
        danmakuMaxVisibleCount = saved.danmakuMaxVisibleCount
        danmakuCollapseRepeated = saved.danmakuCollapseRepeated
        blockedKeywords = saved.blockedKeywords
        blockedUsers = saved.blockedUsers
        favoriteCategoryIDs = saved.favoriteCategoryIDs
        wallpaperEnabled = saved.wallpaperEnabled
        wallpaperCurrent = saved.wallpaperCurrent
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(snapshot()) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
