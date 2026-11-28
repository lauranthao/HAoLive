// LiveBackup.swift
// HAo Live — data backup: export everything local to one JSON
// file, import it back. Follows Pure Live's BackupService shape
// (backupVersion + sections; the whole file is read and checked
// first, then each section the file has replaces the stored one;
// sections the file does not have stay as they are).
//
// What travels: settings (incl. danmaku, blocked lists, starred
// categories, wallpaper choice), favorites (rooms + tags),
// history, search keywords. What does NOT travel: the wallpaper
// photo itself (it is a file under Documents/wallpapers/, not
// data — restoring on a phone without the photo just shows no
// wallpaper until one is picked again), the image cache, and any
// account: there is no login anywhere in the app.
//
// The file is local only — it never leaves the device except
// through the share/save sheet the user drives themself.

import Foundation

/// One backup file. Every section is optional: an older or partial
/// file still restores the sections it has.
struct LiveBackupDocument: Codable {
    /// Which app this file belongs to. Restoring a file from
    /// another app is refused.
    var app: String
    /// Format version written by this build. 1 for now.
    var backupVersion: Int
    /// When the backup was made.
    var exportedAt: Date
    /// The build it came from (for debugging, not for decisions).
    var exportedFromBuild: Int

    var settings: SettingsStore.Saved?
    var favorites: [FavoriteEntry]?
    var history: [HistoryEntry]?
    var searchKeywords: [String]?
}

enum LiveBackup {
    static let appID = "HAoLive"
    static let currentVersion = 1

    enum BackupError: LocalizedError {
        case notABackupFile
        case unsupportedVersion(Int)
        case wrongApp(String)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .notABackupFile: return "不是有效的备份文件。"
            case .unsupportedVersion(let v): return "备份版本 \(v) 太新，请先更新 app 再导入。"
            case .wrongApp(let app): return "这是 \(app) 的备份文件，不能导入 HAo Live。"
            case .unreadable: return "无法读取这个文件。"
            }
        }
    }

    /// Build the document from the live stores. Never fails: every
    /// section encodes from in-memory state. Main-actor: it reads
    /// the stores' published state.
    @MainActor
    static func exportDocument(
        settings: SettingsStore,
        favorites: FavoritesStore,
        history: HistoryStore,
        searchHistory: SearchHistoryStore
    ) -> LiveBackupDocument {
        let build = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        return LiveBackupDocument(
            app: appID,
            backupVersion: currentVersion,
            exportedAt: Date(),
            exportedFromBuild: build,
            settings: settings.snapshot(),
            favorites: favorites.entries,
            history: history.entries,
            searchKeywords: searchHistory.keywords
        )
    }

    /// Encode a document as indented JSON (human-readable, like
    /// the reference's backup files).
    static func encode(_ document: LiveBackupDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(document)
    }

    /// Decode and validate. Throws before anything is written, so
    /// a bad file can never half-restore.
    static func decode(_ data: Data) throws -> LiveBackupDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let document = try? decoder.decode(LiveBackupDocument.self, from: data) else {
            throw BackupError.notABackupFile
        }
        guard document.app == appID else {
            throw BackupError.wrongApp(document.app)
        }
        guard document.backupVersion >= 1, document.backupVersion <= currentVersion else {
            throw BackupError.unsupportedVersion(document.backupVersion)
        }
        return document
    }

    /// Apply a validated document. Sections the file does not have
    /// stay as they are.
    @MainActor
    static func restore(
        _ document: LiveBackupDocument,
        settings: SettingsStore,
        favorites: FavoritesStore,
        history: HistoryStore,
        searchHistory: SearchHistoryStore
    ) {
        if let saved = document.settings {
            settings.applyBackup(saved)
        }
        if let entries = document.favorites {
            favorites.replaceAll(entries)
        }
        if let entries = document.history {
            history.replaceAll(entries)
        }
        if let keywords = document.searchKeywords {
            searchHistory.replaceAll(keywords)
        }
    }

    /// Default file name: HAoLive-备份-20261128.json.
    static func defaultFileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        return "HAoLive-备份-\(formatter.string(from: date)).json"
    }

    /// The folder backups are written to (Pure Live writes its
    /// backups into a folder and lists them there, instead of
    /// opening a save sheet at export time). Visible in Files
    /// under "On My iPhone → HAo Live → 备份" (the app opts into
    /// file sharing), and the share sheet offers it right away.
    static var backupDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("备份")
    }

    /// Write the encoded document into the backup folder.
    /// Returns the file URL for the share sheet.
    static func writeToBackupFolder(_ data: Data) throws -> URL {
        let dir = backupDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(defaultFileName())
        try data.write(to: url, options: [.atomic])
        return url
    }
}
