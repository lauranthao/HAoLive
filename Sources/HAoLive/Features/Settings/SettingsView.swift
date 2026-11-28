// SettingsView.swift
// HAo Live — settings: theme, player, danmaku, toolbox, cache,
// history retention, about. Local only; no account anywhere.

import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var historyStore: HistoryStore
    @EnvironmentObject private var favoritesStore: FavoritesStore
    @Environment(\.presentRoom) private var presentRoom

    @State private var newKeyword = ""
    @State private var toolboxLink = ""
    @State private var toolboxMessage: String?
    @State private var isFetchingStreamLink = false
    @StateObject private var updater = LiveUpdater.shared

    // MARK: - Backup (export / import)
    // The presenter owns the share sheet and document picker and
    // presents them from the key window's root view controller
    // (build 24: SwiftUI's .fileExporter/.fileImporter from inside
    // the settings sheet froze the app). One action at a time.
    @StateObject private var backupPresenter = BackupPresenter()
    @State private var pendingRestore: LiveBackupDocument?
    @State private var showingRestoreConfirm = false
    @State private var backupAlertMessage: String?
    @State private var showingBackupAlert = false

    private var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private var aboutInfo: HAoLiveAboutInfo {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return HAoLiveAboutInfo(version: version, build: build)
    }

    private let historyLimits = [20, 50, 100, 200, 500]

    var body: some View {
        List {
            Section("外观") {
                Picker("主题", selection: $settingsStore.theme) {
                    ForEach(HaoLiveTheme.allCases, id: \.self) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }
                NavigationLink {
                    WallpaperSettingsView()
                } label: {
                    Text("壁纸")
                }
            }

            Section("播放器") {
                Picker("优先画质", selection: $settingsStore.preferredQuality) {
                    Text("自动").tag("")
                    ForEach(["原画", "蓝光8M", "蓝光4M", "超清", "高清", "流畅"], id: \.self) { quality in
                        Text(quality).tag(quality)
                    }
                }
                Picker("蜂窝网络优先画质", selection: $settingsStore.preferredQualityCellular) {
                    Text("自动").tag("")
                    ForEach(["原画", "蓝光8M", "蓝光4M", "超清", "高清", "流畅"], id: \.self) { quality in
                        Text(quality).tag(quality)
                    }
                }
                Picker("优先线路", selection: $settingsStore.preferredLine) {
                    Text("自动").tag("")
                    ForEach(["线路1", "线路2", "线路3"], id: \.self) { line in
                        Text(line).tag(line)
                    }
                }
                Picker("硬件解码", selection: $settingsStore.hwdecMode) {
                    Text("自动").tag("auto")
                    Text("自动（安全）").tag("auto-safe")
                    Text("关闭").tag("no")
                }
                Toggle("显示数据", isOn: $settingsStore.showDiagnostics)
                    .tint(HaoLiveDesign.liveRed)
            }

            Section("弹幕") {
                Toggle("显示弹幕", isOn: $settingsStore.danmakuEnabled)
                    .tint(HaoLiveDesign.liveRed)
                NavigationLink("弹幕详细设置") {
                    DanmakuSettingsForm(settingsStore: settingsStore)
                        .navigationTitle("弹幕设置")
                        .navigationBarTitleDisplayMode(.inline)
                }
                HStack {
                    TextField("屏蔽关键词", text: $newKeyword)
                    Button("添加") {
                        let word = newKeyword.trimmingCharacters(in: .whitespaces)
                        guard !word.isEmpty else { return }
                        settingsStore.blockedKeywords.append(word)
                        newKeyword = ""
                    }
                    .disabled(newKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ForEach(settingsStore.blockedKeywords, id: \.self) { word in
                    Text(word)
                }
                .onDelete { offsets in
                    settingsStore.blockedKeywords.remove(atOffsets: offsets)
                }
                if !settingsStore.blockedUsers.isEmpty {
                    ForEach(settingsStore.blockedUsers, id: \.self) { user in
                        HStack {
                            Text(user)
                            Spacer()
                            Text("已屏蔽用户")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        settingsStore.blockedUsers.remove(atOffsets: offsets)
                    }
                }
            }

            Section("工具箱") {
                TextField("粘贴直播间链接", text: $toolboxLink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack {
                    Button("打开直播间") { openToolboxRoom() }
                        .disabled(toolboxLink.trimmingCharacters(in: .whitespaces).isEmpty)
                    Spacer()
                    Button("复制直链") {
                        Task { await copyToolboxStreamLink() }
                    }
                    .disabled(toolboxLink.trimmingCharacters(in: .whitespaces).isEmpty || isFetchingStreamLink)
                    if isFetchingStreamLink {
                        ProgressView()
                    }
                }
                Button("从剪贴板粘贴") {
                    toolboxLink = UIPasteboard.general.string ?? ""
                }
                if let message = toolboxMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("支持哔哩哔哩、斗鱼、虎牙、抖音、快手的直播间链接。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("历史") {
                Picker("保留条数", selection: $historyStore.limit) {
                    ForEach(historyLimits, id: \.self) { limit in
                        Text("\(limit) 条").tag(limit)
                    }
                    Text("不限").tag(0)
                }
                Text("超出条数的旧记录自动删除；0 表示不限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("缓存") {
                LabeledContent("图片缓存", value: settingsStore.imageCacheSizeText)
                Button("清理图片缓存", role: .destructive) {
                    CoverImageCache.shared.clear()
                    ToastCenter.shared.show("已清理图片缓存")
                }
                Text("只清理图片缓存；收藏和历史不受影响。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("数据备份") {
                Button("导出备份") {
                    backupPresenter.export(
                        settings: settingsStore,
                        favorites: favoritesStore,
                        history: historyStore,
                        searchHistory: SearchHistoryStore.shared,
                        onShared: { name in
                            ToastCenter.shared.show("备份已保存：\(name)")
                        },
                        onError: { message in
                            backupAlertMessage = message
                            showingBackupAlert = true
                        }
                    )
                }
                .disabled(backupPresenter.isBusy)
                Button("导入备份") {
                    backupPresenter.pickBackupFile()
                }
                .disabled(backupPresenter.isBusy)
                Text("备份包含收藏、历史、搜索记录和设置，存成一个 JSON 文件，保存在 app 的“备份”文件夹里（文件 app 中可以找到），也可以直接分享出去；导入前会先确认，导入后覆盖当前数据。壁纸照片本身不在备份里。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            AboutSections(info: aboutInfo) {
                updateRow
            }
        }
        .navigationTitle("设置")
        .task {
            backupPresenter.onImportResult = { result in
                switch result {
                case .success(let document):
                    pendingRestore = document
                    showingRestoreConfirm = true
                case .failure(let error):
                    backupAlertMessage = error.localizedDescription
                    showingBackupAlert = true
                    backupPresenter.finishImport()
                }
            }
        }
        .alert("导入备份", isPresented: $showingRestoreConfirm) {
            Button("取消", role: .cancel) {
                pendingRestore = nil
                backupPresenter.finishImport()
            }
            Button("导入并覆盖", role: .destructive) {
                if let document = pendingRestore {
                    LiveBackup.restore(
                        document,
                        settings: settingsStore,
                        favorites: favoritesStore,
                        history: historyStore,
                        searchHistory: SearchHistoryStore.shared
                    )
                    pendingRestore = nil
                    ToastCenter.shared.show("已恢复备份")
                }
                backupPresenter.finishImport()
            }
        } message: {
            Text("导入会覆盖当前所有收藏、历史、搜索记录和设置，确定吗？")
        }
        .alert("备份", isPresented: $showingBackupAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text(backupAlertMessage ?? "")
        }
    }

    // MARK: - Update check (HAo Music's in-app updater, ported)

    /// The row only shows the state; the sheet (TrollStore install /
    /// IPA download) is attached at the root in RootTabView, so a
    /// launch-time check can surface it from any tab.
    private var updateRow: some View {
        HStack {
            Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
            Spacer()
            switch updater.phase {
            case .idle:
                Button("检查") { updater.check(interactive: true) }
            case .checking, .downloading:
                ProgressView()
            case .upToDate:
                Text("已是最新版本")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case .available(let release):
                Button("有新版本 \(release.displayVersion)") {
                    updater.showSheet = true
                }
            case .readyToInstall:
                Button("IPA 已下载") {
                    updater.showSheet = true
                }
            case .handedOff:
                Text("已移交 TrollStore 安装")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case .failed:
                Button("检查失败，点此重试") { updater.check(interactive: true) }
            }
        }
    }

    // MARK: - Toolbox

    /// A minimal room from a pasted link or share text; LiveRoomView
    /// fetches the real detail (title / host / live status) on entry.
    /// The parse follows short links (v.douyin.com …), so it is async.
    private func roomFromLink(_ link: String) async -> LiveRoom? {
        guard let parsed = await LiveURLParser.parseLink(link) else { return nil }
        return LiveRoom(
            id: "\(parsed.platform.rawValue)-\(parsed.roomID)",
            platform: parsed.platform,
            roomID: parsed.roomID,
            title: "直播间 \(parsed.roomID)",
            anchorName: parsed.roomID,
            anchorAvatarURL: nil,
            coverURL: nil,
            categoryName: nil,
            viewerCount: 0,
            isLive: true
        )
    }

    private func openToolboxRoom() {
        Task {
            toolboxMessage = "正在解析链接…"
            guard let room = await roomFromLink(toolboxLink) else {
                toolboxMessage = "链接无法识别：请粘贴哔哩哔哩、斗鱼、虎牙、抖音或快手的直播间链接"
                return
            }
            toolboxMessage = nil
            presentRoom?(room, nil)
        }
    }

    private func copyToolboxStreamLink() async {
        guard let room = await roomFromLink(toolboxLink),
              let site = SiteRegistry.site(for: room.platform) else {
            toolboxMessage = "链接无法识别：请粘贴哔哩哔哩、斗鱼、虎牙、抖音或快手的直播间链接"
            return
        }
        isFetchingStreamLink = true
        defer { isFetchingStreamLink = false }
        do {
            let streams = try await site.playURLs(room: room)
            guard let first = streams.first else {
                toolboxMessage = "该直播间暂无可播放的地址"
                return
            }
            UIPasteboard.general.string = first.url.absoluteString
            toolboxMessage = "已复制直链（\(first.quality) · \(first.line)）"
        } catch {
            toolboxMessage = "获取直链失败：\(error.localizedDescription)"
        }
    }
}
