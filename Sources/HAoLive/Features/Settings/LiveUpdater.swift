// LiveUpdater.swift
// HAo Live — iOS in-app updater, ported from HAo Music's IOSUpdater.
// Detects a newer published build, then either hands the IPA straight to
// TrollStore for installation via `apple-magnifier://install?url=` or
// downloads it into Documents with a progress ring and offers it to a
// signing app through the share sheet.
//
// Auto-install requires **TrollStore** (which registers the
// `apple-magnifier` scheme and installs unsigned IPAs system-wide). On a
// plain sideload there is no such install primitive, so the updater falls
// back to downloading the IPA for a manual reinstall.

#if os(iOS)
import SwiftUI
import UIKit

/// Looks up the latest published build. Same two-step check as HAo Music:
/// docs/version.json first (version + build), GitHub releases API as the
/// fallback (version only — the tag alone cannot tell build 7 from build 8).
enum LiveReleaseChecker {
    enum UpdateError: LocalizedError {
        case noRelease
        var errorDescription: String? { "HAo Live 暂无已发布版本，请稍后再检查更新。" }
    }

    struct Release {
        let version: String
        /// The release page (fallback download link).
        let url: URL
        /// Direct download URL of the iOS IPA asset, when present.
        let ipaURL: URL?
        /// Build number when known (from version.json); nil for the GitHub
        /// API fallback, which only carries the tag. `var`, not `let`: a
        /// defaulted `let` is not a memberwise-init parameter. The `= nil`
        /// default matters: parseLatest builds a Release without a build,
        /// and without it the memberwise init would demand `build:` there.
        var build: Int? = nil

        /// "0.1.0（build 22）" when the build is known, else just the version.
        var displayVersion: String {
            build.map { "\(version)（build \($0)）" } ?? version
        }
    }

    static let releasesPage = URL(string: "https://github.com/lauranthao/HAoLive/releases/latest")!

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static var currentBuild: Int {
        Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    }

    /// The version file served by GitHub Pages. RULE: every build bump must
    /// bump `build` here in the same commit, or the in-app updater cannot
    /// see a same-version rebuild (Music's build 15 was invisible for
    /// exactly this reason — the check only compared the version string).
    static let versionInfoURL = URL(string: "https://lauranthao.github.io/HAoLive/version.json")!

    struct VersionInfo {
        let version: String
        let build: Int
        /// Direct download URL of the iOS IPA asset, when present.
        let ipaURL: URL?
        /// The release page (fallback download link).
        let url: URL
    }

    /// Update decision: BOTH version and build are compared.
    /// Remote version greater → update; versions equal and remote build
    /// greater → update; anything else → up to date.
    static func isUpdateAvailable(remoteVersion: String, remoteBuild: Int,
                                  localVersion: String = currentVersion,
                                  localBuild: Int = currentBuild) -> Bool {
        if isNewer(remoteVersion, than: localVersion) { return true }
        if isNewer(localVersion, than: remoteVersion) { return false }
        return remoteBuild > localBuild
    }

    /// Preferred check: version.json first (version + build), falling back
    /// to the GitHub releases API (version only) when version.json cannot
    /// be reached, so a network hiccup never breaks the whole check.
    /// Returns the release to offer, or nil when up to date.
    static func checkForUpdate() async throws -> Release? {
        if let info = try? await latestVersionInfo() {
            guard isUpdateAvailable(remoteVersion: info.version, remoteBuild: info.build) else { return nil }
            return Release(version: info.version, url: info.url, ipaURL: info.ipaURL, build: info.build)
        }
        let latest = try await latest()
        guard isNewer(latest.version, than: currentVersion) else { return nil }
        return latest
    }

    static func latestVersionInfo() async throws -> VersionInfo {
        var request = URLRequest(url: versionInfoURL)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = obj["version"] as? String,
              let build = obj["build"] as? Int
        else { throw UpdateError.noRelease }
        let ipaURL = (obj["ipa"] as? String).flatMap(URL.init)
        return VersionInfo(version: version, build: build, ipaURL: ipaURL, url: releasesPage)
    }

    static func latest() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/lauranthao/HAoLive/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        return try parseLatest(data: data, response: response)
    }

    static func parseLatest(data: Data, response: URLResponse) throws -> Release {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { throw UpdateError.noRelease }
        guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let html = obj["html_url"] as? String, let url = URL(string: html)
        else { throw UpdateError.noRelease }
        let assets = obj["assets"] as? [[String: Any]] ?? []
        let ipa = assets.first { ($0["name"] as? String)?.lowercased().hasSuffix(".ipa") == true }
        let ipaURL = (ipa?["browser_download_url"] as? String).flatMap(URL.init)
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag,
                       url: url, ipaURL: ipaURL)
    }

    /// True when `remote` is newer than `local` (numeric dotted compare).
    static func isNewer(_ remote: String, than local: String) -> Bool {
        let a = remote.split(separator: ".").map { Int($0) ?? 0 }
        let b = local.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

@MainActor
final class LiveUpdater: NSObject, ObservableObject {
    static let shared = LiveUpdater()

    enum Phase {
        case idle
        case checking
        case upToDate
        case available(LiveReleaseChecker.Release)
        case downloading(Double)        // 0…1
        case readyToInstall(URL)        // local .ipa (non-TrollStore)
        case handedOff                  // passed to TrollStore
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var showSheet = false

    private var downloadTask: URLSessionDownloadTask?
    private var progressContinuation: CheckedContinuation<URL, Error>?
    /// Destination filename for the current download. Set on the main actor in
    /// `download(_:)` before the task starts, then read once from the download
    /// delegate queue — the download is single-flight, so this hand-off is safe.
    nonisolated(unsafe) private var pendingDownloadFilename = "HAoLive.ipa"

    func check(interactive: Bool) {
        phase = .checking
        if interactive { showSheet = true }
        Task {
            do {
                if let release = try await LiveReleaseChecker.checkForUpdate() {
                    phase = .available(release)
                    showSheet = true
                } else {
                    phase = .upToDate
                    if !interactive { showSheet = false }
                }
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// TrollStore path (Dopamine-style): hand the remote IPA URL straight to
    /// TrollStore via its `apple-magnifier://install` scheme. We do **not**
    /// detect TrollStore first — detection via `canOpenURL` /
    /// `LSApplicationProxy` is unreliable and produced false negatives (present
    /// but reported "not detected"). `UIApplication.open` does not require the
    /// scheme to be whitelisted, so we always fire it: if TrollStore is
    /// installed it fetches and installs the IPA with its own privileges and
    /// relaunches; if it is not, `open` fails and we point the user at the
    /// manual download.
    func installViaTrollStore(_ release: LiveReleaseChecker.Release) {
        guard let ipaURL = release.ipaURL else {
            openReleasePage(release)
            return
        }
        // Percent-encode the whole URL as the `url` query value so TrollStore's
        // parser reconstructs it exactly (GitHub asset URLs are otherwise safe,
        // but this is robust against any reserved characters).
        let encoded = ipaURL.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ipaURL.absoluteString
        guard let url = URL(string: "apple-magnifier://install?url=\(encoded)") else {
            phase = .failed("无法构造安装链接")
            return
        }
        UIApplication.shared.open(url) { [weak self] success in
            Task { @MainActor in
                self?.phase = success
                    ? .handedOff
                    : .failed("无法唤起 TrollStore，请改用「下载 IPA」手动侧载")
            }
        }
    }

    /// Non-TrollStore path: download the IPA into Documents (findable in the
    /// Files app under On My iPhone ▸ HAo Live), then open the share sheet so the
    /// user can Save to Files or hand it straight to a signing app.
    func download(_ release: LiveReleaseChecker.Release) {
        guard let ipaURL = release.ipaURL else {
            openReleasePage(release)
            return
        }
        pendingDownloadFilename = release.build.map { "HAoLive-\(release.version)-build\($0).ipa" }
            ?? "HAoLive-\(release.version).ipa"
        phase = .downloading(0)
        Task {
            do {
                let localURL = try await downloadIPA(from: ipaURL)
                phase = .readyToInstall(localURL)
                share(localURL)
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func openReleasePage(_ release: LiveReleaseChecker.Release) {
        UIApplication.shared.open(release.url)
    }

    // MARK: - Download (non-TrollStore fallback)

    private func downloadIPA(from url: URL) async throws -> URL {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        return try await withCheckedThrowingContinuation { continuation in
            progressContinuation = continuation
            let task = session.downloadTask(with: url)
            downloadTask = task
            task.resume()
        }
    }

    /// Present the system share sheet for the downloaded IPA. This offers both
    /// "Save to Files" and "Copy to <app>" for any installed signing tool
    /// (LCSign / 全能签 / ESign …) that registers as an `.ipa`
    /// document handler — the direct import path. Re-invokable from the
    /// "导入到签名工具" button in the sheet.
    func share(_ url: URL) {
        guard let scene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              let root = scene.keyWindow?.rootViewController else { return }
        // Present on top of whatever is frontmost (the update sheet is itself a
        // presented controller).
        var presenter = root
        while let next = presenter.presentedViewController { presenter = next }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // iPad requires a popover anchor.
        if let pop = activity.popoverPresentationController {
            pop.sourceView = presenter.view
            pop.sourceRect = CGRect(x: presenter.view.bounds.midX,
                                    y: presenter.view.bounds.midY, width: 0, height: 0)
            pop.permittedArrowDirections = []
        }
        presenter.present(activity, animated: true)
    }
}

extension LiveUpdater: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in
            if case .downloading = self.phase { self.phase = .downloading(fraction) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // Move into Documents (findable in Files under On My iPhone ▸ HAo Live via
        // UIFileSharingEnabled) before the temp download is reaped.
        let dir = (try? FileManager.default.url(for: .documentDirectory,
                                                in: .userDomainMask,
                                                appropriateFor: nil,
                                                create: true))
            ?? FileManager.default.temporaryDirectory
        let dest = dir.appendingPathComponent(pendingDownloadFilename)
        try? FileManager.default.removeItem(at: dest)
        let moved = (try? { try FileManager.default.moveItem(at: location, to: dest); return true }()) ?? false
        let result = moved ? dest : location
        Task { @MainActor in
            self.progressContinuation?.resume(returning: result)
            self.progressContinuation = nil
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor in
            self.progressContinuation?.resume(throwing: error)
            self.progressContinuation = nil
        }
    }
}

// MARK: - UI

struct LiveUpdaterSheet: View {
    @StateObject private var updater = LiveUpdater.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 22) {
            switch updater.phase {
            case .checking:
                ProgressView()
                Text("正在检查更新…").foregroundStyle(.secondary)

            case .upToDate:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44)).foregroundStyle(.green)
                Text("已是最新版本").font(.headline)
                doneButton

            case .available(let release):
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 44)).foregroundStyle(HaoLiveDesign.liveRed)
                VStack(spacing: 4) {
                    Text("发现新版本 \(release.displayVersion)").font(.headline)
                    Text("当前版本 \(LiveReleaseChecker.currentVersion)（build \(LiveReleaseChecker.currentBuild)）")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("已装 TrollStore（巨魔）将自动安装；否则用「下载 IPA」手动侧载")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                primaryButton("自动安装（TrollStore）") { updater.installViaTrollStore(release) }
                Button("下载 IPA 手动侧载") { updater.download(release) }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HaoLiveDesign.liveRed)
                laterButton

            case .downloading(let progress):
                LiveProgressRing(progress: progress)
                Text("正在下载 \(Int(progress * 100))%")
                    .font(.headline).monospacedDigit()

            case .readyToInstall(let url):
                Image(systemName: "square.and.arrow.down.fill")
                    .font(.system(size: 40)).foregroundStyle(HaoLiveDesign.liveRed)
                Text("下载完成").font(.headline)
                Text("已保存到「文件」App ▸ 我的 iPhone ▸ HAo Live。用下方按钮直接导入签名工具（LCSign / 全能签 / ESign 等），或在「文件」里手动打开。")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                primaryButton("导入到签名工具") { updater.share(url) }
                doneButton

            case .handedOff:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44)).foregroundStyle(.green)
                Text("已移交 TrollStore 安装").font(.headline)
                Text("请在 TrollStore 中完成安装").font(.caption).foregroundStyle(.secondary)
                doneButton

            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 40)).foregroundStyle(.orange)
                Text(message).font(.subheadline)
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                doneButton

            case .idle:
                EmptyView()
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .presentationDetents([.height(360)])
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(HaoLiveDesign.liveRed, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var laterButton: some View {
        Button("稍后") {
            LiveUpdater.shared.showSheet = false
            dismiss()
        }
        .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(.secondary)
    }

    private var doneButton: some View {
        Button("完成") { dismiss() }.buttonStyle(.plain)
    }
}

/// Circular download-progress ring.
struct LiveProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(.primary.opacity(0.12), lineWidth: 8)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(HaoLiveDesign.liveRed,
                        style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.2), value: progress)
            Text("\(Int(progress * 100))")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .frame(width: 96, height: 96)
    }
}

#endif
