// BackupPresenter.swift
// HAo Live — backup export / import, presented from the key
// window's root view controller.
//
// Build 24 shipped SwiftUI's `.fileExporter` / `.fileImporter`
// modifiers attached to the Settings List inside a sheet. Tapping
// 导出 or 导入 froze the app: the document picker presented from
// a sheet-hosted view controller never appears and the UI locks.
// Presenting the same UIKit controllers from the root view
// controller does not freeze — that is also how Pure Live's
// file picker reaches the screen (from the app root, not from a
// nested settings page).
//
// The flow itself follows Pure Live's backup page:
//  - export: build the JSON, write it into the app's backup
//    folder, then open the share sheet so the user saves or sends
//    it; one action at a time (the other button greys out while
//    one runs).
//  - import: pick a `.json` file, read it OFF the main thread
//    (a file that still needs downloading must never block the
//    UI), validate the whole file first, then ask before anything
//    is overwritten — a bad file never half-restores.
//
// Concurrency shape: only `Data` / `URL` (both Sendable) cross
// into detached tasks; the document itself is built and decoded
// on the main actor, so no backup type needs a Sendable audit.

import SwiftUI
import UniformTypeIdentifiers
import UIKit

#if os(iOS)

/// Owns the backup share sheet and document picker. Held as a
/// @StateObject by SettingsView so it (and the picker delegate)
/// lives until the picker answers.
@MainActor
final class BackupPresenter: NSObject, ObservableObject, UIDocumentPickerDelegate {
    /// One backup action at a time (Pure Live's `_busy`): while
    /// true the export / import buttons are disabled.
    @Published private(set) var isBusy = false

    /// Called with the validated document (or the validation
    /// error) after a file is picked and read. The failure type
    /// is the backup error itself: `Result` requires an `Error`,
    /// and a plain `String` does not conform (primary #73).
    var onImportResult: ((Result<LiveBackupDocument, LiveBackup.BackupError>) -> Void)?

    private var isPicking = false

    // MARK: - Export

    /// Encode, write into Documents/备份/, and share the file.
    /// The write runs off the main thread; the share sheet opens
    /// on it.
    func export(
        settings: SettingsStore,
        favorites: FavoritesStore,
        history: HistoryStore,
        searchHistory: SearchHistoryStore,
        onShared: @escaping (String) -> Void,
        onError: @escaping (String) -> Void
    ) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            let document = LiveBackup.exportDocument(
                settings: settings,
                favorites: favorites,
                history: history,
                searchHistory: searchHistory
            )
            do {
                let data = try LiveBackup.encode(document)
                let url = try await Task.detached {
                    try LiveBackup.writeToBackupFolder(data)
                }.value
                isBusy = false
                presentShareSheet(for: url)
                onShared(url.lastPathComponent)
            } catch {
                isBusy = false
                onError("导出失败，请重试。")
            }
        }
    }

    private func presentShareSheet(for url: URL) {
        guard let top = Self.topViewController else { return }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(
                x: top.view.bounds.midX, y: top.view.bounds.midY,
                width: 0, height: 0
            )
            popover.permittedArrowDirections = []
        }
        top.present(activity, animated: true)
    }

    // MARK: - Import

    /// Open the document picker for a `.json` backup file.
    func pickBackupFile() {
        guard !isBusy, !isPicking else { return }
        guard let top = Self.topViewController else { return }
        isPicking = true
        isBusy = true
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        top.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        isPicking = false
        guard let url = urls.first else {
            isBusy = false
            return
        }
        // Read off the main thread: a file that still needs to
        // download (iCloud, another provider) must not freeze
        // the UI while it arrives. Only Data crosses back.
        Task {
            let data = await Task.detached {
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                return try? Data(contentsOf: url)
            }.value
            guard let data else {
                onImportResult?(.failure(.unreadable))
                return
            }
            do {
                onImportResult?(.success(try LiveBackup.decode(data)))
            } catch let error as LiveBackup.BackupError {
                onImportResult?(.failure(error))
            } catch {
                onImportResult?(.failure(.unreadable))
            }
        }
        // The busy flag clears when the caller finishes handling
        // the result (confirm alert or error alert dismisses).
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        isPicking = false
        isBusy = false
    }

    /// Call when the import flow is done (restored, or the user
    /// cancelled the confirm) so the buttons re-enable.
    func finishImport() {
        isBusy = false
    }

    // MARK: - Root presentation

    /// The topmost view controller: the key window's root, walked
    /// down through whatever it is already presenting. Settings
    /// itself is a sheet, so the root is already presenting when
    /// the backup buttons are tapped — presenting the picker or
    /// the share sheet from the root fails silently ("while a
    /// presentation is in progress") and nothing appears; the
    /// import buttons then stay greyed out, because no delegate
    /// callback ever comes. Presenting from the topmost controller
    /// (the settings sheet itself) is the fix.
    static var topViewController: UIViewController? {
        var top = rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }

    /// The key window's root view controller.
    static var rootViewController: UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }?
            .rootViewController
    }
}

#endif
