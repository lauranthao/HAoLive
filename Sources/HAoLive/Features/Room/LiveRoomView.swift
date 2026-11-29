// LiveRoomView.swift
// HAo Live — live room page, Pure Live's LivePlayPage layout,
// translated to SwiftUI (rewrite in Swift, same as the routes).
//
// Normal room (portrait entry): header (avatar + anchor + platform
// / area | favorite, menu) -> 16:9 video with overlay controls ->
// resolutions row (audience | quality | line) -> danmaku panel
// with four tabs (弹幕列表 / Super Chat / 弹幕设置 / 屏蔽列表).
// Fullscreen keeps the same overlay controls on a black canvas,
// with a local danmaku composer in the middle of the bottom bar.
// Entering a room records history.
//
// Controls (Pure Live's VideoControllerPanel): bars are 56 pt,
// gradient black45, slide in/out over 300 ms, auto-hide after 5 s
// while playing (never hidden while paused / loading / failed).
// Tap toggles the bars (a tap on a paused surface also resumes);
// double-tap toggles fullscreen (unless locked); vertical drag on
// the left half changes brightness, on the right half volume, both
// showing the same centre card. The lock button hides the bars and
// all gestures except tap-to-unlock.
//
// Brightness/volume live only in the player: the brightness at entry
// is restored when the room closes, so the app never overrides the
// user's system brightness. Volume goes through the system volume
// (MPVolumeView), never an in-engine gain.

import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

struct LiveRoomView: View {
    /// The room the page opened with. The room actually shown lives
    /// in `currentRoom` — switching rooms replaces it in place, on
    /// the same page and player session (Pure Live's `_switchRoom`).
    let room: LiveRoom

    /// The room shown now, and the list it came from (nil for the
    /// toolbox link, which has no list to swipe through).
    @State private var currentRoom: LiveRoom
    @State private var playlist: RoomPlaylist?

    init(room: LiveRoom, playlist rooms: [LiveRoom]? = nil) {
        self.room = room
        self._currentRoom = State(initialValue: room)
        self._playlist = State(initialValue: rooms.map { RoomPlaylist($0, current: room) })
    }

    /// Room switching (Pure Live's switch-room flow): the panel
    /// pick or a swipe replaces the room; the old site's session
    /// ends, the player tears down inside `enterRoom`'s open, and
    /// the sleep timer keeps running (page-level in the ref too).
    @State private var isSwitching = false
    @State private var pendingSwitch: LiveRoom?
    @State private var switchTask: Task<Void, Never>?
    @State private var showSwitchPanel = false

    /// The swipe in progress: how far the picture followed the
    /// finger, and the room that would open if it let go now.
    @State private var swipeOffset: CGFloat = 0
    @State private var swipeTarget: LiveRoom?
    @State private var swipeDragActive = false
    /// The delayed commit of a swipe that passed the threshold:
    /// the picture slides out first, the switch follows 180 ms
    /// later. Cancelled when the room closes or a panel pick wins.
    @State private var swipeCommitTask: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var favoritesStore: FavoritesStore
    @EnvironmentObject private var historyStore: HistoryStore
    @EnvironmentObject private var settingsStore: SettingsStore

    @StateObject private var playerService = LivePlayerService()
    @State private var streams: [PlayStream] = []
    @State private var showingQualityPicker = false
    @State private var showingDanmakuSettings = false
    @State private var isFullscreen = false
    @State private var danmakuEngine = DanmakuEngine()
    @State private var visibleDanmaku: [DanmakuItem] = []
    @State private var loadError: String?
    @State private var danmakuTask: Task<Void, Never>?

    /// The site that opened this room's streams, so the room's
    /// held playback session (niconico seat / FC2 control) can
    /// be closed when the room closes.
    @State private var playbackSite: (any LiveSite)?

    /// Room as re-fetched from the platform (title / host / viewers /
    /// live status); the list copy is the fallback when it fails.
    @State private var detailRoom: LiveRoom?

    /// The room as shown: detail when available, else the list copy.
    private var displayRoom: LiveRoom { detailRoom ?? currentRoom }

    // Sleep timer (Pure Live's room timer: pauses on fire, never
    // closes the page).
    @State private var showingSleepTimer = false
    @State private var sleepMinutes: Int?
    @State private var sleepTask: Task<Void, Never>?
    @State private var showSleepDone = false
    @State private var composerText = ""

    // Player chrome state (Pure Live's VideoController).
    @State private var showControls = true
    @State private var locked = false
    @State private var volumeCard: (icon: String, percent: Int)?
    @State private var hideTask: Task<Void, Never>?
    @State private var volumeHideTask: Task<Void, Never>?
    @State private var videoFill = false
    @State private var brightnessAtEntry: CGFloat = 0.5
    @State private var dragStart: (x: CGFloat, brightness: CGFloat, volume: Float)?
    @State private var dragActive = false
    @State private var videoSize = CGSize.zero

    @State private var selectedDanmakuTab = 0
    @State private var newKeyword = ""

    /// Replay (build 25): the room's recorded broadcasts, loaded
    /// lazily the first time the tab opens. `replayStreams` are the
    /// current recording's renditions, for the quality picker.
    @State private var replayAuthorID: String?
    @State private var replayRecordings: [ReplayRecording] = []
    @State private var replayPage = 1
    @State private var replayHasMore = false
    @State private var replayLoading = false
    @State private var replayError: String?
    @State private var replayResolvingID: String?
    @State private var replayStreams: [PlayStream] = []
    @State private var replayPartPicker: ReplayPartChoice?
    /// The seek slider's knob while dragging (build 25): the engine
    /// seeks only on release, not on every drag tick.
    @State private var seekKnob: Double?

    var body: some View {
        VStack(spacing: 0) {
            headerRow
            playerArea
            if playerService.isArchiveMode {
                archiveTransportRow
            } else {
                resolutionsRow
            }
            Divider()
            danmakuPanel
            composerRow
        }
        .background(SystemVolumeView())
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showingQualityPicker) {
            QualityPickerView(streams: playerService.isArchiveMode ? replayStreams : streams, selectedStream: playerService.currentStream) { stream in
                playerService.switchStream(stream)
            }
        }
        .sheet(isPresented: $showingDanmakuSettings) {
            DanmakuSettingsSheet(settingsStore: settingsStore)
        }
        .sheet(isPresented: $showSwitchPanel) {
            RoomSwitchPanel(currentRoom: currentRoom, sourceRooms: playlist?.rooms ?? []) { room, groupRooms in
                playlist = RoomPlaylist(groupRooms, current: room)
                switchRoom(to: room)
            }
        }
        .sheet(isPresented: $showingSleepTimer) {
            SleepTimerSheet(
                activeMinutes: sleepMinutes,
                onSet: { startSleepTimer(minutes: $0) },
                onCancel: { cancelSleepTimer() }
            )
        }
        .alert("睡眠定时已到", isPresented: $showSleepDone) {
            Button("好", role: .cancel) {}
        } message: {
            Text("已暂停播放")
        }
        .fullScreenCover(isPresented: $isFullscreen) {
            FullscreenPlayerView(
                playerService: playerService,
                room: displayRoom,
                danmakuItems: visibleDanmaku,
                danmakuEnabled: settingsStore.danmakuEnabled,
                danmakuFontSize: settingsStore.danmakuFontSize,
                danmakuOpacity: settingsStore.danmakuOpacity,
                danmakuSpeed: settingsStore.danmakuSpeed,
                danmakuArea: settingsStore.danmakuArea,
                danmakuFontWeight: settingsStore.danmakuFontWeight,
                danmakuLetterSpacing: settingsStore.danmakuLetterSpacing,
                danmakuStrokeEnabled: settingsStore.danmakuStrokeEnabled,
                danmakuStrokeWidth: settingsStore.danmakuStrokeWidth,
                danmakuMaxVisibleCount: settingsStore.danmakuMaxVisibleCount,
                showDiagnostics: settingsStore.showDiagnostics,
                streams: playerService.isArchiveMode ? replayStreams : streams,
                isFavorite: favoritesStore.isFavorite(currentRoom),
                onToggleFavorite: { toggleFavorite() },
                onToggleDanmaku: { settingsStore.danmakuEnabled.toggle() },
                onOpenDanmakuSettings: { showingDanmakuSettings = true },
                onSelectQuality: { stream in playerService.switchStream(stream) },
                onSendLocalDanmaku: { text in appendDanmaku(localItem(text: text)) },
                onClose: { isFullscreen = false },
                playlist: playlist,
                isSwitching: isSwitching,
                onSwipeTo: { room in switchRoom(to: room) }
            )
        }
        .sheet(item: $replayPartPicker) { choice in
            NavigationStack {
                List(choice.parts) { part in
                    Button {
                        replayPartPicker = nil
                        Task { await playReplayPart(choice.recording, part: part) }
                    } label: {
                        HStack {
                            Text(part.title)
                                .lineLimit(2)
                            Spacer()
                            Text(formatTime(part.duration))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle("选择分集")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task { await enterRoom(currentRoom) }
        .onDisappear {
            hideTask?.cancel()
            volumeHideTask?.cancel()
            danmakuTask?.cancel()
            danmakuTask = nil
            switchTask?.cancel()
            switchTask = nil
            swipeCommitTask?.cancel()
            swipeCommitTask = nil
            sleepTask?.cancel()
            sleepTask = nil
            playerService.stop()
            // Close the room's held playback session (niconico
            // seat / FC2 control): the grant dies with it, so it
            // must not outlive the room.
            playbackSite?.endPlaybackSession()
            playbackSite = nil
            UIScreen.main.brightness = brightnessAtEntry
        }
    }

    /// Local danmaku composer (inline): typed messages show locally
    /// in the overlay and the list, like Pure Live's local interaction.
    private var composerRow: some View {
        HStack(spacing: 8) {
            TextField("发一条弹幕…", text: $composerText)
                .textFieldStyle(.filled)
                .font(.subheadline)
            Button("发送") {
                let text = composerText.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { return }
                appendDanmaku(localItem(text: text))
                composerText = ""
            }
            .font(.subheadline.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(HaoLiveDesign.liveRed, in: Capsule())
            .disabled(composerText.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, HaoLiveDesign.pagePadding)
        .padding(.vertical, 8)
    }

    // MARK: - Header (Pure Live's LivePlayHeader)

    private var headerRow: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
            // Avatar through the cover cache (Referer/UA + retries):
            // AsyncImage sends bare requests, which several image
            // CDNs refuse.
            AvatarImage(url: displayRoom.anchorAvatarURL, size: 32, fallbackText: String(displayRoom.anchorName.prefix(1)))
            VStack(alignment: .leading, spacing: 1) {
                Text(displayRoom.anchorName)
                    .font(.subheadline.bold())
                    .lineLimit(1)
                Text("\(displayRoom.platform.displayName)\(displayRoom.categoryName.map { " / \($0)" } ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                toggleFavorite()
            } label: {
                Image(systemName: favoritesStore.isFavorite(currentRoom) ? "heart.fill" : "heart")
                    .foregroundStyle(favoritesStore.isFavorite(currentRoom) ? HaoLiveDesign.liveRed : .primary)
            }
            .buttonStyle(.pressable)
            Menu {
                if isSwitchable {
                    Button {
                        showSwitchPanel = true
                    } label: {
                        Label("切换直播间", systemImage: "arrow.left.arrow.right")
                    }
                }
                if let url = roomWebURL {
                    Button {
                        UIApplication.shared.open(url)
                    } label: {
                        Label("打开直播间", systemImage: "arrow.up.right.square")
                    }
                    ShareLink(item: url, label: { Label("分享", systemImage: "square.and.arrow.up") })
                    Button {
                        UIPasteboard.general.string = url.absoluteString
                        ToastCenter.shared.show("已复制直播间链接")
                    } label: {
                        Label("复制直播间链接", systemImage: "link")
                    }
                }
                if let stream = playerService.currentStream {
                    Button {
                        UIPasteboard.general.string = stream.url.absoluteString
                        ToastCenter.shared.show("已复制播放地址")
                    } label: {
                        Label("复制播放地址", systemImage: "doc.on.doc")
                    }
                }
                // Full render-path text (the pill in the player chrome
                // truncates): GL vs SW, the GL failure reason, and the
                // decoder — the three facts the next "卡" report needs.
                if playerService.engineName != "—" {
                    Text("渲染：\(playerService.engineName)")
                }
                Button {
                    showingSleepTimer = true
                } label: {
                    Label(
                        sleepMinutes.map { "睡眠 \($0) 分钟" } ?? "睡眠定时",
                        systemImage: sleepMinutes == nil ? "moon.zzz" : "moon.zzz.fill"
                    )
                }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(Color(.secondarySystemBackground), in: Circle())
            }
            .buttonStyle(.pressable)
        }
        .padding(.horizontal, HaoLiveDesign.pagePadding)
        .frame(height: 56)
    }

    // MARK: - Player area (16:9 + overlay controls)

    private var playerArea: some View {
        ZStack {
            // The incoming room, sliding in behind the current
            // picture while a switch drag is in progress (Pure
            // Live's RoomSwipePreview: the preview sits at
            // offset < 0 ? height + offset : offset - height).
            if let target = swipeTarget, swipeOffset != 0 {
                RoomSwipePreview(room: target, showsReleaseHint: abs(swipeOffset) >= videoSize.height / 3)
                    .offset(y: RoomSwipe.previewTop(offset: swipeOffset, height: videoSize.height))
            }
            ZStack {
            PlayerContainerView(service: playerService, active: !isFullscreen)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .background(.black)
            if settingsStore.danmakuEnabled {
                DanmakuOverlayView(
                    items: visibleDanmaku,
                    fontSize: settingsStore.danmakuFontSize,
                    opacity: settingsStore.danmakuOpacity,
                    speed: settingsStore.danmakuSpeed,
                    area: settingsStore.danmakuArea,
                    fontWeight: settingsStore.danmakuFontWeight,
                    letterSpacing: settingsStore.danmakuLetterSpacing,
                    strokeEnabled: settingsStore.danmakuStrokeEnabled,
                    strokeWidth: settingsStore.danmakuStrokeWidth,
                    maxVisibleCount: settingsStore.danmakuMaxVisibleCount
                )
            }
            // Placeholders (Pure Live's livePlayPlaceholderFor):
            // loading spins, a failed load shows the error + retry.
            if playerService.state == .loading {
                VStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                    if let notice = playerService.notice {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
            // Mid-playback recovery notice (the 4 s stall notice):
            // the picture is frozen but the state is still playing,
            // so the loading spinner above does not show it.
            if playerService.state == .playing, let notice = playerService.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.45), in: Capsule())
            }
            if let error = loadError {
                RoomPlaceholder(icon: "exclamationmark.triangle", message: error) {
                    Task { await enterRoom(currentRoom) }
                }
            } else if case .failed(let message) = playerService.state {
                RoomPlaceholder(icon: "exclamationmark.triangle", message: message) {
                    playerService.refresh()
                }
            }
            // Centre volume / brightness card (300 ms fade, 1 s hide).
            if let card = volumeCard {
                HStack(spacing: 8) {
                    Image(systemName: card.icon)
                    ProgressView(value: Double(card.percent) / 100.0)
                        .tint(.white)
                        .frame(width: 100)
                    Text("\(card.percent)%")
                        .font(.caption.bold())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: HaoLiveDesign.hudCornerRadius))
            }
            // Top + bottom control bars (56 pt, gradient black45).
            if showControls && !locked {
                PlayerChromeView(
                    service: playerService,
                    title: displayRoom.title,
                    subtitle: "\(displayRoom.anchorName) · \(displayRoom.platform.displayName)",
                    isFullscreen: false,
                    isFavorite: favoritesStore.isFavorite(currentRoom),
                    danmakuEnabled: settingsStore.danmakuEnabled,
                    videoFill: videoFill,
                    qualityText: currentQualityText,
                    onBack: nil,
                    onToggleFullscreen: { isFullscreen = true },
                    onRefresh: { playerService.refresh() },
                    onToggleFavorite: { toggleFavorite() },
                    onToggleDanmaku: { settingsStore.danmakuEnabled.toggle() },
                    onOpenDanmakuSettings: { showingDanmakuSettings = true },
                    onOpenQuality: { showingQualityPicker = true },
                    onToggleFit: {
                        videoFill.toggle()
                        playerService.setVideoFit(fill: videoFill)
                    },
                    onToggleLock: { locked = true }
                )
            }
            // Lock button (right edge, vertically centred, while the
            // bars are up).
            if showControls && !locked {
                HStack {
                    Spacer()
                    Button { locked = true } label: {
                        Image(systemName: "lock.open")
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                }
                .padding(.trailing, 8)
            }
            // Locked: tap anywhere shows the unlock button.
            if locked {
                Button { locked = false } label: {
                    Image(systemName: "lock.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .padding(16)
                        .background(.black.opacity(0.6), in: Circle())
                }
            }
            // Persistent diagnostics pill (build 17): the tag used
            // to live in the chrome's bottom bar, so it vanished
            // with the auto-hiding chrome and was truncated to
            // 140 pt — chen's "没有tag". It now sits on the video
            // itself, always visible, full text, never intercepting
            // touches. Same pill inline and fullscreen. Build 19:
            // gated by the 显示数据 setting.
            if settingsStore.showDiagnostics {
                VStack {
                    DiagnosticTagPill(engineName: playerService.engineName)
                        .padding(.top, 64)
                        .padding(.leading, 12)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
            }
            }
            .offset(y: swipeOffset)
        }
        .clipped()
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { videoSize = $0 }
        .onTapGesture(count: 1) { handleVideoTap() }
        .onTapGesture(count: 2) {
            guard !locked else { return }
            isFullscreen = true
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in handleVideoDragChanged(value) }
                .onEnded { value in handleVideoDragEnded(value) }
        )
    }

    // MARK: - Resolutions row (Pure Live's ResolutionsRow, 56 pt)

    private var resolutionsRow: some View {
        HStack {
            Label(displayRoom.viewerCountText, systemImage: "eye.fill")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Button(playerService.currentStream?.quality ?? "画质") { showingQualityPicker = true }
                .font(.subheadline)
                .disabled(streams.isEmpty)
            Button(playerService.currentStream?.line ?? "线路") { showingQualityPicker = true }
                .font(.subheadline)
                .disabled(streams.isEmpty)
        }
        .padding(.horizontal, HaoLiveDesign.pagePadding)
        .frame(height: 56)
    }

    // MARK: - Archive transport row (build 25)

    /// VOD seek bar + back-to-live, in place of the resolutions row
    /// while a replay plays. The slider seeks on release (dragging
    /// only moves the local knob); the play button restarts from
    /// the beginning once the recording has ended.
    private var archiveTransportRow: some View {
        HStack(spacing: 8) {
            Button { toggleArchivePlayPause() } label: {
                Image(systemName: playerService.isPlaying ? "pause.fill" : "play.fill")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.pressable)
            Text(formatTime(playerService.archivePosition))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Slider(
                value: Binding(
                    get: { seekKnob ?? playerService.archivePosition },
                    set: { seekKnob = $0 }
                ),
                in: 0...max(playerService.archiveDuration, 1),
                onEditingChanged: { editing in
                    if !editing, let knob = seekKnob {
                        seekKnob = nil
                        playerService.seek(to: knob)
                    }
                }
            )
            Text(formatTime(playerService.archiveDuration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Button("回到直播") { leaveArchive() }
                .font(.subheadline.bold())
                .foregroundStyle(HaoLiveDesign.liveRed)
        }
        .padding(.horizontal, HaoLiveDesign.pagePadding)
        .frame(height: 56)
    }

    // MARK: - Danmaku panel (Pure Live's DanmakuTabView)

    /// The panel tabs. Only the five replay platforms get the
    /// 直播回放 tab — the other 29 show no replay UI at all.
    private var danmakuTabTitles: [String] {
        var titles = ["弹幕列表", "Super Chat", "弹幕设置", "屏蔽列表"]
        if ReplayService.supportsReplay(currentRoom.platform) { titles.append("直播回放") }
        return titles
    }

    private var danmakuPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(danmakuTabTitles.enumerated()), id: \.offset) { index, title in
                    Button(title) {
                        selectedDanmakuTab = index
                        if index == danmakuTabTitles.count - 1, title == "直播回放" {
                            loadReplayIfNeeded()
                        }
                    }
                        .font(.subheadline)
                        .foregroundStyle(selectedDanmakuTab == index ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .overlay(alignment: .bottom) {
                            if selectedDanmakuTab == index {
                                Rectangle()
                                    .fill(HaoLiveDesign.liveRed)
                                    .frame(height: 2)
                            }
                        }
                }
            }
            Divider()
            Group {
                switch selectedDanmakuTab {
                case 0:
                    danmakuListTab
                case 1:
                    ContentUnavailableView("暂无 Super Chat", systemImage: "gift", description: Text("本直播间暂无 Super Chat 消息"))
                case 2:
                    danmakuSettingsTab
                case 3:
                    blockListTab
                case 4:
                    replayListTab
                default:
                    danmakuListTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var danmakuListTab: some View {
        Group {
            if !settingsStore.danmakuEnabled {
                ContentUnavailableView("弹幕已关闭", systemImage: "text.bubble", description: Text("在播放器下方打开弹幕开关后，这里会显示实时弹幕"))
            } else if visibleDanmaku.isEmpty {
                ContentUnavailableView("暂无弹幕", systemImage: "text.bubble", description: Text("弹幕加载中或本直播间暂无弹幕"))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(visibleDanmaku) { item in
                                DanmakuListRow(item: item, platform: currentRoom.platform)
                                    .id(item.id)
                                    .contextMenu {
                                        if item.user != "我" && !settingsStore.blockedUsers.contains(item.user) {
                                            Button("屏蔽该用户", role: .destructive) {
                                                settingsStore.blockedUsers.append(item.user)
                                                danmakuEngine = makeDanmakuEngine()
                                                ToastCenter.shared.show("已屏蔽该用户")
                                            }
                                        }
                                    }
                            }
                        }
                        .padding(.horizontal, HaoLiveDesign.pagePadding)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: visibleDanmaku.count) {
                        if let last = visibleDanmaku.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }
            }
        }
    }

    private var danmakuSettingsTab: some View {
        DanmakuSettingsForm(settingsStore: settingsStore)
            .scrollContentBackground(.hidden)
    }

    // MARK: - Replay tab (build 25)

    /// The room's recorded broadcasts. Only the five replay
    /// platforms reach this tab; the others never show it.
    /// A recording with several parts opens the part picker;
    /// a single part plays at once. The list pages with a
    /// 加载更多 button at the bottom.
    private var replayListTab: some View {
        Group {
            if replayLoading, replayRecordings.isEmpty {
                ContentUnavailableView {
                    Label("加载回放中…", systemImage: "arrow.clockwise")
                }
            } else if let error = replayError, replayRecordings.isEmpty {
                ContentUnavailableView {
                    Label("回放加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { loadReplayIfNeeded() }
                }
            } else if replayRecordings.isEmpty {
                ContentUnavailableView("暂无回放", systemImage: "play.rectangle", description: Text("该主播暂无公开的直播回放"))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(replayRecordings) { recording in
                            Button { Task { await playReplay(recording) } } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    CoverImage(url: URL(string: recording.coverURL))
                                        .frame(width: 120)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(recording.title)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        Text(replayMetaLine(recording))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        if playerService.isArchiveMode, playerService.archiveTitle == recording.title {
                                            Label("正在播放", systemImage: "play.fill")
                                                .font(.caption.bold())
                                                .foregroundStyle(HaoLiveDesign.liveRed)
                                        }
                                    }
                                    Spacer()
                                    if replayResolvingID == recording.id {
                                        ProgressView()
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(replayResolvingID != nil)
                        }
                        if replayHasMore {
                            Button(replayLoading ? "加载中…" : "加载更多") { loadMoreReplay() }
                                .font(.subheadline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .disabled(replayLoading)
                        }
                    }
                    .padding(.horizontal, HaoLiveDesign.pagePadding)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private func replayMetaLine(_ recording: ReplayRecording) -> String {
        var parts: [String] = []
        if let date = recording.publishedAt {
            parts.append(replayDateFormatter.string(from: date))
        } else if let label = recording.dateLabel, !label.isEmpty {
            parts.append(label)
        }
        if recording.duration > 0 {
            parts.append(formatTime(recording.duration))
        }
        if !recording.authorName.isEmpty {
            parts.append(recording.authorName)
        }
        return parts.joined(separator: " · ")
    }

    private var replayDateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter
    }

    private func loadReplayIfNeeded() {
        guard ReplayService.supportsReplay(currentRoom.platform), replayAuthorID == nil, !replayLoading else { return }
        replayLoading = true
        replayError = nil
        Task {
            do {
                let authorID = try await ReplayService.authorID(platform: currentRoom.platform, roomID: currentRoom.roomID)
                let page = try await ReplayService.list(platform: currentRoom.platform, authorID: authorID, page: 1)
                replayAuthorID = authorID
                replayRecordings = page.recordings
                replayPage = 1
                replayHasMore = page.hasMore
            } catch {
                replayError = error.localizedDescription
            }
            replayLoading = false
        }
    }

    private func loadMoreReplay() {
        guard let authorID = replayAuthorID, replayHasMore, !replayLoading else { return }
        replayLoading = true
        Task {
            do {
                let page = try await ReplayService.list(platform: currentRoom.platform, authorID: authorID, page: replayPage + 1)
                replayRecordings += page.recordings
                replayPage += 1
                replayHasMore = page.hasMore
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
            replayLoading = false
        }
    }

    private func playReplay(_ recording: ReplayRecording) async {
        guard replayResolvingID == nil else { return }
        replayResolvingID = recording.id
        defer { replayResolvingID = nil }
        do {
            let parts = try await ReplayService.parts(for: recording)
            if parts.count > 1 {
                replayPartPicker = ReplayPartChoice(recording: recording, parts: parts)
                return
            }
            let qualities = try await ReplayService.qualities(for: recording, part: parts.first)
            enterArchive(recording: recording, qualities: qualities)
        } catch {
            ToastCenter.shared.show(error.localizedDescription)
        }
    }

    private func playReplayPart(_ recording: ReplayRecording, part: ReplayPart) async {
        guard replayResolvingID == nil else { return }
        replayResolvingID = recording.id
        defer { replayResolvingID = nil }
        do {
            let qualities = try await ReplayService.qualities(for: recording, part: part)
            enterArchive(recording: recording, qualities: qualities)
        } catch {
            ToastCenter.shared.show(error.localizedDescription)
        }
    }

    /// Open the recording in the room's player (archive mode) and
    /// stop the live danmaku feed — live chat does not belong on
    /// a recording. The quality picker switches between the
    /// recording's own renditions.
    private func enterArchive(recording: ReplayRecording, qualities: [ReplayQuality]) {
        replayStreams = qualities.map {
            PlayStream(url: $0.url, quality: $0.label, line: "回放", headers: $0.headers, formatOverride: $0.format)
        }
        playerService.openArchive(streams: replayStreams, title: recording.title)
        danmakuTask?.cancel()
        danmakuTask = nil
        visibleDanmaku = []
    }

    /// Back to the live stream and restart the live danmaku feed.
    private func leaveArchive() {
        playerService.leaveArchive()
        if let site = playbackSite {
            startDanmakuLoop(site: site, room: currentRoom)
        }
    }

    /// Play/pause in archive mode. At the end of the recording the
    /// play button restarts it from the beginning.
    private func toggleArchivePlayPause() {
        if playerService.archiveDuration > 0,
           playerService.archivePosition >= playerService.archiveDuration - 1 {
            playerService.seek(to: 0)
            playerService.resume()
        } else {
            playerService.togglePlayPause()
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    private var blockListTab: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("添加屏蔽关键词", text: $newKeyword)
                    .textFieldStyle(.filled)
                Button("添加") {
                    let keyword = newKeyword.trimmingCharacters(in: .whitespaces)
                    guard !keyword.isEmpty else { return }
                    settingsStore.blockedKeywords.append(keyword)
                    danmakuEngine = makeDanmakuEngine()
                    newKeyword = ""
                }
                .disabled(newKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, HaoLiveDesign.pagePadding)
            .padding(.vertical, 8)
            List {
                Section("屏蔽关键词") {
                    if settingsStore.blockedKeywords.isEmpty {
                        Text("无屏蔽关键词").foregroundStyle(.secondary)
                    } else {
                        ForEach(settingsStore.blockedKeywords, id: \.self) { keyword in
                            Text(keyword)
                        }
                        .onDelete { indexSet in
                            settingsStore.blockedKeywords.remove(atOffsets: indexSet)
                            danmakuEngine = makeDanmakuEngine()
                        }
                    }
                }
                Section("屏蔽用户") {
                    if settingsStore.blockedUsers.isEmpty {
                        Text("无屏蔽用户").foregroundStyle(.secondary)
                    } else {
                        ForEach(settingsStore.blockedUsers, id: \.self) { user in
                            Text(user)
                        }
                        .onDelete { indexSet in
                            settingsStore.blockedUsers.remove(atOffsets: indexSet)
                            danmakuEngine = makeDanmakuEngine()
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    // MARK: - Gestures (Pure Live's VideoControllerPanel)

    private func handleVideoTap() {
        if dragActive { return }
        if locked { return } // locked state has its own unlock button
        if showControls && playerService.isPlaying {
            // Touch: a second tap hides visible controls.
            hideControls()
            return
        }
        showControlsTemporarily()
        if playerService.state == .paused {
            playerService.resume()
        }
    }

    private func handleVideoDragChanged(_ value: DragGesture.Value) {
        guard !locked else { return }
        if dragStart == nil {
            dragStart = (
                x: value.startLocation.x,
                brightness: UIScreen.main.brightness,
                volume: AVAudioSession.sharedInstance().outputVolume
            )
            // A drag starting in the picture's middle third is a
            // room switch (Pure Live's RoomSwipeController), not
            // brightness/volume — but only when the playlist has
            // another room and no switch is running.
            if let playlist = playlist, playlist.swipeable, !isSwitching,
               value.startLocation.x >= videoSize.width / 3,
               value.startLocation.x <= videoSize.width * 2 / 3 {
                swipeDragActive = true
            }
        }
        guard let start = dragStart else { return }
        if abs(value.translation.height) > 8 || abs(value.translation.width) > 8 {
            dragActive = true
        }
        guard dragActive else { return }
        if swipeDragActive {
            // The picture follows the finger 1:1, clamped to its
            // own height; the target is the neighbour in the swipe
            // direction (up next, down previous).
            let height = videoSize.height > 0 ? videoSize.height : 1
            swipeOffset = min(max(value.translation.height, -height), height)
            swipeTarget = RoomSwipe.target(playlist: playlist, offset: swipeOffset)
            return
        }
        // Vertical drag: left half brightness, right half volume.
        let height = videoSize.height > 0 ? videoSize.height : 1
        let delta = -value.translation.height / height
        if start.x < videoSize.width / 2 {
            let brightness = min(max(start.brightness + delta, 0), 1)
            UIScreen.main.brightness = brightness
            showVolumeCard(icon: brightness <= 0 ? "sun.min.fill" : brightness < 0.5 ? "sun.min" : "sun.max.fill", percent: Int(brightness * 100))
        } else {
            let volume = min(max(start.volume + Float(delta), 0), 1)
            SystemVolume.shared.setVolume(volume)
            showVolumeCard(icon: volume <= 0 ? "speaker.slash.fill" : volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill", percent: Int(volume * 100))
        }
    }

    private func handleVideoDragEnded(_ value: DragGesture.Value) {
        dragStart = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { dragActive = false }
        guard swipeDragActive else { return }
        swipeDragActive = false
        let height = videoSize.height > 0 ? videoSize.height : 1
        if RoomSwipe.shouldCommit(offset: swipeOffset, height: height, predictedEnd: value.predictedEndTranslation.height),
           let target = swipeTarget {
            // Slide the picture the rest of the way out, then switch.
            let direction: CGFloat = swipeOffset < 0 ? -1 : 1
            withAnimation(.easeOut(duration: 0.18)) {
                swipeOffset = direction * height
            }
            let targetRoom = target
            swipeCommitTask?.cancel()
            swipeCommitTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                switchRoom(to: targetRoom)
            }
        } else {
            withAnimation(.spring()) {
                swipeOffset = 0
                swipeTarget = nil
            }
        }
    }

    private func showControlsTemporarily() {
        withAnimation(.easeInOut(duration: 0.3)) {
            showControls = true
        }
        scheduleHideControls()
    }

    private func hideControls() {
        hideTask?.cancel()
        hideTask = nil
        withAnimation(.easeInOut(duration: 0.3)) {
            showControls = false
        }
    }

    private func scheduleHideControls() {
        hideTask?.cancel()
        guard playerService.isPlaying else { return } // paused / loading / failed keep the bars
        hideTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            showControls = false
        }
    }

    private func showVolumeCard(icon: String, percent: Int) {
        volumeCard = (icon: icon, percent: percent)
        volumeHideTask?.cancel()
        volumeHideTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            volumeCard = nil
        }
    }

    // MARK: - Loading

    private var currentQualityText: String {
        if let stream = playerService.currentStream {
            return "\(stream.quality) · \(stream.line)"
        }
        return "画质"
    }

    private var roomWebURL: URL? {
        // Room page per platform, from Pure Live's *_link.dart
        // watchUrl / url helpers. Inke has no watch page keyed
        // by uid (its URL needs live_id, which the adapter does
        // not expose on the room), so it returns nil and the
        // "用浏览器打开" item stays hidden.
        switch currentRoom.platform {
        case .bilibili: URL(string: "https://live.bilibili.com/\(currentRoom.roomID)")
        case .douyu: URL(string: "https://www.douyu.com/\(currentRoom.roomID)")
        case .huya: URL(string: "https://www.huya.com/\(currentRoom.roomID)")
        case .douyin: URL(string: "https://live.douyin.com/\(currentRoom.roomID)")
        case .kuaishou: URL(string: "https://live.kuaishou.com/u/\(currentRoom.roomID)")
        case .cc: URL(string: "https://cc.163.com/\(currentRoom.roomID)/")
        case .twitch: URL(string: "https://www.twitch.tv/\(currentRoom.roomID)")
        case .soop: URL(string: "https://play.sooplive.co.kr/\(currentRoom.roomID)")
        case .yy: URL(string: "https://www.yy.com/\(currentRoom.roomID)")
        case .acfun: URL(string: "https://live.acfun.cn/live/\(currentRoom.roomID)")
        case .picarto: URL(string: "https://picarto.tv/\(currentRoom.roomID)")
        case .twitcasting: URL(string: "https://twitcasting.tv/\(currentRoom.roomID)")
        case .missevan: URL(string: "https://fm.missevan.com/live/\(currentRoom.roomID)")
        case .inke: nil
        case .kilakila: URL(string: "https://live.kilakila.cn/zhubo/\(currentRoom.roomID)")
        case .xiaohongshu: URL(string: "https://www.xiaohongshu.com/livestream/\(currentRoom.roomID)")
        case .niconico: URL(string: "https://live.nicovideo.jp/watch/\(currentRoom.roomID)")
        case .weibo: URL(string: "https://weibo.com/l/wblive/p/show/\(currentRoom.roomID)")
        case .showroom: URL(string: "https://www.showroom-live.com/room/profile?room_id=\(currentRoom.roomID)")
        case .chzzk: URL(string: "https://chzzk.naver.com/live/\(currentRoom.roomID)")
        case .liveme: URL(string: "https://www.liveme.com/livehot/streaming/\(currentRoom.roomID)")
        case .tiktok: URL(string: "https://www.tiktok.com/@\(currentRoom.roomID)/live")
        case .youtube: URL(string: "https://www.youtube.com/watch?v=\(currentRoom.roomID)")
        case .bigo: URL(string: "https://www.bigo.tv/\(currentRoom.roomID)")
        case .pandalive: URL(string: "https://www.pandalive.co.kr/live/play/\(currentRoom.roomID)")
        case .fc2live: URL(string: "https://live.fc2.com/\(currentRoom.roomID)/")
        case .steambroadcast: URL(string: "https://steamcommunity.com/broadcast/watch/\(currentRoom.roomID)")
        case .jdlive: URL(string: "https://lives.jd.com/#/\(currentRoom.roomID)")
        case .kugoulive: URL(string: "https://fanxing.kugou.com/\(currentRoom.roomID)")
        case .baidulive: URL(string: "https://live.baidu.com/m/room/\(currentRoom.roomID)")
        case .sixroom: URL(string: "https://v.6.cn/\(currentRoom.roomID)")
        case .looklive: URL(string: "https://look.163.com/live?id=\(currentRoom.roomID)")
        case .seventeenlive: URL(string: "https://17.live/en/live/\(currentRoom.roomID)")
        case .kick: URL(string: "https://kick.com/\(currentRoom.roomID)")
        }
    }

    /// Favorite toggle with feedback (HAoMusic: every toggle toasts).
    private func toggleFavorite() {
        let nowFavorite = !favoritesStore.isFavorite(currentRoom)
        favoritesStore.toggle(currentRoom)
        ToastCenter.shared.show(nowFavorite ? "已收藏" : "已取消收藏")
    }

    private func localItem(text: String) -> DanmakuItem {
        DanmakuItem(roomID: currentRoom.roomID, user: "我", text: text)
    }

    /// The engine for this room: blocklists and limits from Settings.
    private func makeDanmakuEngine() -> DanmakuEngine {
        DanmakuEngine(
            blockedKeywords: settingsStore.blockedKeywords,
            blockedUsers: Set(settingsStore.blockedUsers),
            maxOnScreen: settingsStore.danmakuMaxVisibleCount,
            collapseRepeated: settingsStore.danmakuCollapseRepeated
        )
    }

    /// Enters `newRoom`: records history, fetches its detail and
    /// streams, and opens the player — whose `open` tears the old
    /// engines down first, so a switch needs no explicit stop.
    private func enterRoom(_ newRoom: LiveRoom) async {
        historyStore.record(newRoom)
        brightnessAtEntry = UIScreen.main.brightness
        danmakuTask?.cancel()
        danmakuTask = nil
        danmakuEngine = makeDanmakuEngine()
        guard let site = SiteRegistry.site(for: newRoom.platform) else {
            loadError = "该平台暂未接入"
            return
        }
        playbackSite = site
        // Room detail in parallel with the stream fetch: title /
        // host / viewers / live status as the platform reports
        // them now. The list copy stays if the fetch fails.
        Task {
            if let detail = try? await site.roomDetail(roomID: newRoom.roomID) {
                detailRoom = detail
            }
        }
        // Fresh signed URLs per engine in the sweep (Pure Live's
        // onEngineFallbackSources).
        playerService.sourceRefresh = {
            (try? await site.playURLs(room: newRoom)) ?? []
        }
        do {
            streams = try await site.playURLs(room: newRoom)
            loadError = nil
            // Pure Live applies a separate cellular default quality;
            // the hwdec mode applies when the engine is created.
            #if canImport(Libmpv)
            MpvPlayerEngine.hwdecMode = settingsStore.hwdecMode
            #endif
            let preferredQuality = NetworkTypeMonitor.shared.isCellular
                ? settingsStore.preferredQualityCellular
                : settingsStore.preferredQuality
            // Pure Live's defaultQualityIndex: with preferH264 on,
            // a preferred 原画 that is HEVC is skipped for the
            // highest H.264 tier (HEVC 原画 is the heaviest decode
            // and the highest bitrate — the tier that stalls first).
            // A manual quality choice is never skipped.
            let defaultQuality = StreamPicker.defaultQuality(
                streams: streams,
                preferred: preferredQuality.isEmpty ? nil : preferredQuality
            )
            playerService.open(
                streams: streams,
                preferredQuality: defaultQuality,
                preferredLine: settingsStore.preferredLine.isEmpty ? nil : settingsStore.preferredLine
            )
        } catch {
            loadError = error.localizedDescription
            playerService.open(streams: [], preferredQuality: nil, preferredLine: nil)
        }
        startDanmakuLoop(site: site, room: newRoom)
    }

    /// Switches to `newRoom` on the same page (Pure Live's
    /// `_switchRoom`): ends the old room's held session, clears the
    /// old room's state, and enters the new room. A switch asked
    /// for while one is running waits its turn — only the last one
    /// starts (the ref queues swipes the same way). The sleep timer
    /// is page-level, so it keeps running across the switch.
    private func switchRoom(to newRoom: LiveRoom) {
        guard newRoom.id != currentRoom.id else { return }
        if isSwitching {
            pendingSwitch = newRoom
            return
        }
        isSwitching = true
        switchTask?.cancel()
        swipeCommitTask?.cancel()
        swipeCommitTask = nil
        // Close the old room's held playback session (niconico
        // seat / FC2 control): the grant dies with it.
        playbackSite?.endPlaybackSession()
        playbackSite = nil
        detailRoom = nil
        streams = []
        loadError = nil
        visibleDanmaku = []
        danmakuEngine = makeDanmakuEngine()
        // Replay state belongs to the old room; a replay never
        // carries across a switch.
        replayAuthorID = nil
        replayRecordings = []
        replayPage = 1
        replayHasMore = false
        replayLoading = false
        replayError = nil
        replayResolvingID = nil
        replayStreams = []
        replayPartPicker = nil
        swipeOffset = 0
        swipeTarget = nil
        swipeDragActive = false
        // The playlist's index follows the room, so the next swipe
        // starts from the room just opened (the panel already
        // rebuilt the playlist from its group; rebuilding here
        // from the same rooms is a no-op).
        if let rooms = playlist?.rooms {
            playlist = RoomPlaylist(rooms, current: newRoom)
        }
        currentRoom = newRoom
        switchTask = Task { @MainActor in
            await enterRoom(newRoom)
            isSwitching = false
            if let pending = pendingSwitch {
                pendingSwitch = nil
                switchRoom(to: pending)
            }
        }
    }

    /// Whether the header menu shows "切换直播间": the playlist has
    /// another room, or another history room, or a live follow.
    private var isSwitchable: Bool {
        if playlist?.swipeable == true { return true }
        if historyStore.entries.contains(where: { $0.room.id != currentRoom.id }) { return true }
        return favoritesStore.entries.contains { $0.room.isLive && $0.room.id != currentRoom.id }
    }

    /// Feeds live danmaku into the overlay and the list tab. When
    /// the platform's channel closes, danmaku simply stops — no
    /// canned lines are ever shown as if they were live chat.
    /// A dropped channel is restarted after a short backoff (2s →
    /// 5s → 10s → 30s, then 30s while the room stays open): a quiet
    /// room does not end the stream — the channel just blocks — so
    /// a restart only ever follows a real disconnect. Leaving the
    /// room cancels the task and stops the retries.
    private func startDanmakuLoop(site: any LiveSite, room: LiveRoom) {
        danmakuTask = Task { @MainActor in
            var delay: Double = 2
            while !Task.isCancelled {
                for await item in site.danmakuStream(roomID: room.roomID) {
                    guard settingsStore.danmakuEnabled else { continue }
                    delay = 2 // a live stream resets the backoff
                    if danmakuEngine.accept(item) {
                        appendDanmaku(item)
                    }
                }
                guard !Task.isCancelled else { break }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
    }

    private func appendDanmaku(_ item: DanmakuItem) {
        // No insert animation: in a busy room a new line arrives
        // every moment and the list would animate forever. Rows
        // appear directly; only the scroll-to-bottom animates.
        visibleDanmaku.append(item)
        if visibleDanmaku.count > 200 {
            visibleDanmaku.removeFirst(visibleDanmaku.count - 200)
        }
    }

    // MARK: - Sleep timer (Pure Live's room timer)

    /// Starts a countdown; on fire it pauses the player and shows a
    /// notice — it never closes the page.
    private func startSleepTimer(minutes: Int) {
        cancelSleepTimer()
        sleepMinutes = minutes
        sleepTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Double(minutes) * 60))
            guard !Task.isCancelled else { return }
            sleepMinutes = nil
            playerService.pause()
            showSleepDone = true
        }
    }

    private func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepMinutes = nil
    }
}

// MARK: - Player container (the service's one UIView, inline or fullscreen)

/// Embeds LivePlayerService.videoContainerView. Inline and fullscreen
/// never mount it at the same time, so the same UIView moves between
/// them — exactly how the old AVPlayer VideoPlayer was swapped.
///
/// Build 19 — fullscreen-exit black screen: the old code returned
/// the service's one videoContainerView directly from makeUIView,
/// so the inline and fullscreen mounts SHARED one UIView. When the
/// fullscreen cover was dismissed, SwiftUI dismantled its mount and
/// the shared view was left with no superview — the inline player
/// showed black (chrome and tag still live, video gone) and the
/// empty updateUIView never put it back. Each mount now owns a
/// fresh wrapper; updateUIView re-attaches the shared container to
/// the active mount's wrapper whenever it is not where it belongs.
/// `active` is false for the inline mount while the cover is up,
/// so it cannot steal the container back from fullscreen.
struct PlayerContainerView: UIViewRepresentable {
    let service: LivePlayerService
    let active: Bool

    func makeUIView(context: Context) -> UIView {
        let wrapper = UIView()
        wrapper.backgroundColor = .black
        return wrapper
    }

    func updateUIView(_ wrapper: UIView, context: Context) {
        guard active else { return }
        let container = service.videoContainerView
        guard container.superview !== wrapper else { return }
        container.removeFromSuperview()
        container.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(container)
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            container.topAnchor.constraint(equalTo: wrapper.topAnchor),
            container.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
        ])
    }
}

// MARK: - Loading / failure placeholder (Pure Live's RoomLoadFailedWidget)

struct RoomPlaceholder: View {
    let icon: String
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title2)
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
            Button("重试") { onRetry() }
                .buttonStyle(.bordered)
                .tint(.white)
        }
        .foregroundStyle(.white)
        .padding()
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: HaoLiveDesign.controlCornerRadius))
    }
}

// MARK: - Danmaku settings sheet

struct DanmakuSettingsSheet: View {
    @ObservedObject var settingsStore: SettingsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DanmakuSettingsForm(settingsStore: settingsStore)
                .navigationTitle("弹幕设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
    }
}

/// The full danmaku settings set (Pure Live's
/// DanmakuSettingsController, practical subset): speed, area,
/// max visible count, collapse-repeated, font size / weight /
/// letter spacing, opacity, stroke. Used by the room tab and the
/// fullscreen sheet alike.
struct DanmakuSettingsForm: View {
    @ObservedObject var settingsStore: SettingsStore

    var body: some View {
        Form {
            Section("显示") {
                Toggle("显示弹幕", isOn: $settingsStore.danmakuEnabled)
                    .tint(HaoLiveDesign.liveRed)
                HStack {
                    Text("滚动速度")
                    Slider(value: $settingsStore.danmakuSpeed, in: 20...400, step: 10)
                    Text("\(Int(settingsStore.danmakuSpeed))")
                        .font(.caption.monospacedDigit())
                        .frame(width: 34, alignment: .trailing)
                }
                HStack {
                    Text("显示区域")
                    Slider(value: $settingsStore.danmakuArea, in: 0.25...1.0, step: 0.05)
                    Text("\(Int(settingsStore.danmakuArea * 100))%")
                        .font(.caption.monospacedDigit())
                        .frame(width: 34, alignment: .trailing)
                }
                Stepper("同时显示：\(settingsStore.danmakuMaxVisibleCount) 条", value: $settingsStore.danmakuMaxVisibleCount, in: 10...120, step: 2)
                Toggle("合并重复弹幕", isOn: $settingsStore.danmakuCollapseRepeated)
                    .tint(HaoLiveDesign.liveRed)
            }
            Section("字体") {
                Stepper("字体大小：\(Int(settingsStore.danmakuFontSize))", value: $settingsStore.danmakuFontSize, in: 10...30, step: 1)
                Picker("字重", selection: $settingsStore.danmakuFontWeight) {
                    Text("细").tag(300)
                    Text("常规").tag(500)
                    Text("粗").tag(700)
                    Text("特粗").tag(900)
                }
                .pickerStyle(.segmented)
                HStack {
                    Text("字间距")
                    Slider(value: $settingsStore.danmakuLetterSpacing, in: -2...8, step: 0.5)
                    Text(String(format: "%.1f", settingsStore.danmakuLetterSpacing))
                        .font(.caption.monospacedDigit())
                        .frame(width: 34, alignment: .trailing)
                }
                HStack {
                    Text("不透明度")
                    Slider(value: $settingsStore.danmakuOpacity, in: 0.3...1.0)
                }
            }
            Section("描边") {
                Toggle("描边", isOn: $settingsStore.danmakuStrokeEnabled)
                    .tint(HaoLiveDesign.liveRed)
                if settingsStore.danmakuStrokeEnabled {
                    HStack {
                        Text("描边粗细")
                        Slider(value: $settingsStore.danmakuStrokeWidth, in: 0...4, step: 0.5)
                        Text(String(format: "%.1f", settingsStore.danmakuStrokeWidth))
                            .font(.caption.monospacedDigit())
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }
        }
    }
}

// MARK: - Sleep timer sheet

/// Room sleep timer (Pure Live's RoomTimerDialog): presets plus a
/// custom field; on fire the room pauses, the page stays open.
struct SleepTimerSheet: View {
    var activeMinutes: Int?
    var onSet: (Int) -> Void
    var onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var customMinutes = ""

    private let presets = [15, 30, 45, 60, 90, 120]

    var body: some View {
        NavigationStack {
            List {
                Section("定时暂停播放") {
                    ForEach(presets, id: \.self) { minutes in
                        Button {
                            onSet(minutes)
                            dismiss()
                        } label: {
                            HStack {
                                Text("\(minutes) 分钟")
                                Spacer()
                                if activeMinutes == minutes {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    HStack {
                        TextField("自定义分钟数", text: $customMinutes)
                            .keyboardType(.numberPad)
                        Button("设定") {
                            if let minutes = Int(customMinutes), minutes >= 1, minutes <= 525600 {
                                onSet(minutes)
                                dismiss()
                            }
                        }
                        .disabled(Int(customMinutes) == nil)
                    }
                    if activeMinutes != nil {
                        Button("取消定时", role: .destructive) {
                            onCancel()
                            dismiss()
                        }
                    }
                }
                Section {
                    Text("到时自动暂停播放，不关闭页面。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("睡眠定时")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - System volume (MPVolumeView slider trick)

/// The system volume, driven through a hidden MPVolumeView — the
/// standard iOS way to set it programmatically. The view must live
/// in a hierarchy; PlayerContainerView's parent hosts it via
/// SystemVolumeView below.
@MainActor final class SystemVolume {
    static let shared = SystemVolume()
    private let volumeView = MPVolumeView(frame: .zero)

    var view: MPVolumeView { volumeView }

    func setVolume(_ value: Float) {
        guard let slider = volumeView.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.setValue(value, animated: false)
        slider.sendActions(for: .valueChanged)
    }
}

/// Hosts the shared hidden MPVolumeView (1×1, invisible).
struct SystemVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = SystemVolume.shared.view
        view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        view.alpha = 0.01
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

// MARK: - Player chrome (Pure Live's VideoControllerPanel)

/// Top + bottom control bars over the video: 56 pt, gradient
/// black45, slide in/out over 300 ms. Top: title + subtitle
/// (fullscreen adds the clock + battery). Bottom left: play/pause,
/// refresh, favorite, danmaku toggle, danmaku settings. Bottom
/// right: video fit, expand (fullscreen toggle). Fullscreen adds a
/// Persistent on-screen diagnostics pill (build 17): render path +
/// decoder + hwdec mode + buffer + download speed + drops, always
/// on the video, never hidden with the chrome, never truncated.
private struct DiagnosticTagPill: View {
    let engineName: String

    var body: some View {
        if engineName != "—" {
            Text(engineName)
                .font(.caption2.monospaced())
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.black.opacity(0.5), in: Capsule())
                .allowsHitTesting(false)
        }
    }
}

/// local danmaku composer in the middle of the bottom bar.
struct PlayerChromeView: View {
    @ObservedObject var service: LivePlayerService
    let title: String
    let subtitle: String
    let isFullscreen: Bool
    let isFavorite: Bool
    let danmakuEnabled: Bool
    let videoFill: Bool
    let qualityText: String
    let onBack: (() -> Void)?
    let onToggleFullscreen: () -> Void
    let onRefresh: () -> Void
    let onToggleFavorite: () -> Void
    let onToggleDanmaku: () -> Void
    let onOpenDanmakuSettings: () -> Void
    let onOpenQuality: () -> Void
    let onToggleFit: () -> Void
    let onToggleLock: () -> Void
    var composer: AnyView?

    var body: some View {
        VStack(spacing: 0) {
            // Top bar.
            HStack(spacing: 8) {
                if let onBack {
                    Button { onBack() } label: {
                        Image(systemName: "chevron.left")
                            .font(.headline)
                            .foregroundStyle(.white)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
                Spacer()
                if isFullscreen {
                    FullscreenClockView()
                    BatteryView()
                }
            }
            .padding(.horizontal, HaoLiveDesign.pagePadding)
            .frame(height: 56)
            .background(
                LinearGradient(
                    colors: [.black.opacity(0.45), .clear],
                    startPoint: .top, endPoint: .bottom
                )
            )
            .transition(.move(edge: .top).combined(with: .opacity))
            Spacer()
            // Bottom bar.
            HStack(spacing: 4) {
                chromeButton(systemName: service.isPlaying ? "pause.fill" : "play.fill") {
                    service.togglePlayPause()
                }
                chromeButton(systemName: "arrow.clockwise") { onRefresh() }
                chromeButton(systemName: isFavorite ? "heart.fill" : "heart") { onToggleFavorite() }
                chromeButton(systemName: danmakuEnabled ? "text.bubble.fill" : "text.bubble") { onToggleDanmaku() }
                chromeButton(systemName: "ellipsis.bubble") { onOpenDanmakuSettings() }
                if let composer {
                    composer
                        .frame(maxWidth: 420)
                }
                Spacer()
                // (Build 17: the render-path tag moved out of the
                // chrome into the persistent DiagnosticTagPill on
                // the video — the chrome pill hid with the controls
                // and truncated the diagnostics to 140 pt.)
                if isFullscreen {
                    Button(qualityText) { onOpenQuality() }
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.5), in: Capsule())
                }
                chromeButton(systemName: videoFill ? "arrow.up.left.and.arrow.down.right" : "rectangle.expand.vertical") { onToggleFit() }
                chromeButton(systemName: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { onToggleFullscreen() }
            }
            .padding(.horizontal, HaoLiveDesign.pagePadding)
            .frame(height: 56)
            .background(
                LinearGradient(
                    colors: [.clear, .black.opacity(0.45)],
                    startPoint: .top, endPoint: .bottom
                )
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .animation(.easeInOut(duration: 0.3), value: service.state)
    }

    private func chromeButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.pressable)
    }
}

/// Clock (HH:mm) shown in the fullscreen top bar.
private struct FullscreenClockView: View {
    @State private var now = Date()
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        Text(Self.formatter.string(from: now))
            .font(.subheadline.bold())
            .foregroundStyle(.white)
            .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { now = $0 }
    }
}

/// Battery level shown in the fullscreen top bar.
private struct BatteryView: View {
    @State private var level: Float = UIDevice.current.batteryLevel

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: batteryIcon)
            Text("\(Int(level * 100))%")
                .font(.caption.bold())
        }
        .foregroundStyle(.white)
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            level = UIDevice.current.batteryLevel
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            level = UIDevice.current.batteryLevel
        }
    }

    private var batteryIcon: String {
        switch level {
        case ..<0.2: "battery.0"
        case ..<0.4: "battery.25"
        case ..<0.6: "battery.50"
        case ..<0.85: "battery.75"
        default: "battery.100"
        }
    }
}

// MARK: - Fullscreen player (Pure Live's fullscreen presentation)

/// Fullscreen landscape player. The same service container view as
/// the inline area (only one shows at a time), with the same overlay
/// controls on top plus a local danmaku composer. Entering locks
/// landscape and leaving restores portrait — rotating the phone
/// alone never changes orientation, and landscape works with the
/// system orientation lock ON because the AppDelegate overrides it.
struct FullscreenPlayerView: View {
    @ObservedObject var playerService: LivePlayerService
    let room: LiveRoom
    var danmakuItems: [DanmakuItem]
    var danmakuEnabled: Bool
    var danmakuFontSize: Double
    var danmakuOpacity: Double
    var danmakuSpeed: Double = 120
    var danmakuArea: Double = 1.0
    var danmakuFontWeight: Int = 500
    var danmakuLetterSpacing: Double = 0
    var danmakuStrokeEnabled: Bool = true
    var danmakuStrokeWidth: Double = 1.5
    var danmakuMaxVisibleCount: Int = 48
    var showDiagnostics: Bool = true
    var streams: [PlayStream]
    var isFavorite: Bool
    var onToggleFavorite: () -> Void
    var onToggleDanmaku: () -> Void
    var onOpenDanmakuSettings: () -> Void
    var onSelectQuality: (PlayStream) -> Void
    var onSendLocalDanmaku: (String) -> Void
    var onClose: () -> Void
    /// The room's swipe playlist (nil for the toolbox link) and
    /// whether a switch is already running; `onSwipeTo` switches
    /// rooms on the parent page (same handler as the panel pick).
    var playlist: RoomPlaylist? = nil
    var isSwitching = false
    var onSwipeTo: (LiveRoom) -> Void = { _ in }

    @State private var showingQualityPicker = false
    @State private var showControls = true
    @State private var locked = false
    @State private var volumeCard: (icon: String, percent: Int)?
    @State private var hideTask: Task<Void, Never>?
    @State private var volumeHideTask: Task<Void, Never>?
    @State private var videoFill = false
    @State private var dragStart: (x: CGFloat, brightness: CGFloat, volume: Float)?
    @State private var dragActive = false
    @State private var videoSize = CGSize.zero
    @State private var composerText = ""

    /// Room-switch swipe state: same shape as the inline player.
    @State private var swipeOffset: CGFloat = 0
    @State private var swipeTarget: LiveRoom?
    @State private var swipeDragActive = false
    @State private var swipeCommitTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            // The incoming room, sliding in behind the current
            // picture while a switch drag is in progress.
            if let target = swipeTarget, swipeOffset != 0 {
                RoomSwipePreview(room: target, showsReleaseHint: abs(swipeOffset) >= videoSize.height / 3)
                    .offset(y: RoomSwipe.previewTop(offset: swipeOffset, height: videoSize.height))
            }
            ZStack {
            Color.black.ignoresSafeArea()
            PlayerContainerView(service: playerService, active: true)
                .ignoresSafeArea()
            if danmakuEnabled {
                DanmakuOverlayView(
                    items: danmakuItems,
                    fontSize: danmakuFontSize,
                    opacity: danmakuOpacity,
                    speed: danmakuSpeed,
                    area: danmakuArea,
                    fontWeight: danmakuFontWeight,
                    letterSpacing: danmakuLetterSpacing,
                    strokeEnabled: danmakuStrokeEnabled,
                    strokeWidth: danmakuStrokeWidth,
                    maxVisibleCount: danmakuMaxVisibleCount
                )
            }
            if playerService.state == .loading {
                VStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                    if let notice = playerService.notice {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
            // Mid-playback recovery notice (the 4 s stall notice):
            // the picture is frozen but the state is still playing,
            // so the loading spinner above does not show it.
            if playerService.state == .playing, let notice = playerService.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.45), in: Capsule())
            }
            if case .failed(let message) = playerService.state {
                RoomPlaceholder(icon: "exclamationmark.triangle", message: message) {
                    playerService.refresh()
                }
            }
            if let card = volumeCard {
                HStack(spacing: 8) {
                    Image(systemName: card.icon)
                    ProgressView(value: Double(card.percent) / 100.0)
                        .tint(.white)
                        .frame(width: 100)
                    Text("\(card.percent)%")
                        .font(.caption.bold())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: HaoLiveDesign.hudCornerRadius))
            }
            if showControls && !locked {
                PlayerChromeView(
                    service: playerService,
                    title: room.title,
                    subtitle: "\(room.anchorName) · \(room.platform.displayName)",
                    isFullscreen: true,
                    isFavorite: isFavorite,
                    danmakuEnabled: danmakuEnabled,
                    videoFill: videoFill,
                    qualityText: currentQualityText,
                    onBack: { onClose() },
                    onToggleFullscreen: { onClose() },
                    onRefresh: { playerService.refresh() },
                    onToggleFavorite: onToggleFavorite,
                    onToggleDanmaku: onToggleDanmaku,
                    onOpenDanmakuSettings: onOpenDanmakuSettings,
                    onOpenQuality: { showingQualityPicker = true },
                    onToggleFit: {
                        videoFill.toggle()
                        playerService.setVideoFit(fill: videoFill)
                    },
                    onToggleLock: { locked = true },
                    composer: AnyView(
                        HStack(spacing: 6) {
                            TextField("发送弹幕…", text: $composerText)
                                .textFieldStyle(.filled)
                                .font(.subheadline)
                            Button("发送") {
                                let text = composerText.trimmingCharacters(in: .whitespaces)
                                guard !text.isEmpty else { return }
                                onSendLocalDanmaku(text)
                                composerText = ""
                            }
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(HaoLiveDesign.liveRed, in: Capsule())
                            .disabled(composerText.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    )
                )
            }
            if showControls && !locked {
                HStack {
                    Spacer()
                    Button { locked = true } label: {
                        Image(systemName: "lock.open")
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                }
                .padding(.trailing, 8)
            }
            if locked {
                Button { locked = false } label: {
                    Image(systemName: "lock.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .padding(16)
                        .background(.black.opacity(0.6), in: Circle())
                }
            }
            // Persistent diagnostics pill (build 17) — same as the
            // inline player: always on the video, full text.
            // Build 19: gated by the 显示数据 setting.
            if showDiagnostics {
                VStack {
                    DiagnosticTagPill(engineName: playerService.engineName)
                        .padding(.top, 64)
                        .padding(.leading, 12)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
            }
            }
            .offset(y: swipeOffset)
        }
        .clipped()
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { videoSize = $0 }
        .onTapGesture(count: 1) { handleVideoTap() }
        .onTapGesture(count: 2) {
            guard !locked else { return }
            onClose()
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in handleVideoDragChanged(value) }
                .onEnded { value in handleVideoDragEnded(value) }
        )
        .sheet(isPresented: $showingQualityPicker) {
            QualityPickerView(streams: streams, selectedStream: playerService.currentStream, onSelect: onSelectQuality)
        }
        .onAppear { OrientationLock.shared.lockLandscape() }
        .onDisappear {
            hideTask?.cancel()
            volumeHideTask?.cancel()
            OrientationLock.shared.lockPortrait()
        }
        .statusBarHidden()
        // Build 35 fix: the build-33 room-switch restructure wrapped
        // this view in an outer ZStack with .offset + .clipped(), and
        // the root stopped extending edge-to-edge (status bar and
        // Dynamic Island showed, picture inset to the safe area).
        // Ignore safe area at the ROOT and hide the system overlays
        // outright, so fullscreen is truly edge-to-edge again.
        .persistentSystemOverlays(.hidden)
        .ignoresSafeArea()
        .onAppear { scheduleHideControls() }
    }

    private var currentQualityText: String {
        if let stream = playerService.currentStream {
            return "\(stream.quality) · \(stream.line)"
        }
        return "画质"
    }

    private func handleVideoTap() {
        if dragActive { return }
        if locked { return }
        if showControls && playerService.isPlaying {
            hideControls()
            return
        }
        showControlsTemporarily()
        if playerService.state == .paused {
            playerService.resume()
        }
    }

    private func handleVideoDragChanged(_ value: DragGesture.Value) {
        guard !locked else { return }
        if dragStart == nil {
            dragStart = (
                x: value.startLocation.x,
                brightness: UIScreen.main.brightness,
                volume: AVAudioSession.sharedInstance().outputVolume
            )
            // Middle-third drag = room switch (same rule as inline).
            if let playlist = playlist, playlist.swipeable, !isSwitching,
               value.startLocation.x >= videoSize.width / 3,
               value.startLocation.x <= videoSize.width * 2 / 3 {
                swipeDragActive = true
            }
        }
        guard let start = dragStart else { return }
        if abs(value.translation.height) > 8 || abs(value.translation.width) > 8 {
            dragActive = true
        }
        guard dragActive else { return }
        if swipeDragActive {
            let height = videoSize.height > 0 ? videoSize.height : 1
            swipeOffset = min(max(value.translation.height, -height), height)
            swipeTarget = RoomSwipe.target(playlist: playlist, offset: swipeOffset)
            return
        }
        let height = videoSize.height > 0 ? videoSize.height : 1
        let delta = -value.translation.height / height
        if start.x < videoSize.width / 2 {
            let brightness = min(max(start.brightness + delta, 0), 1)
            UIScreen.main.brightness = brightness
            showVolumeCard(icon: brightness <= 0 ? "sun.min.fill" : brightness < 0.5 ? "sun.min" : "sun.max.fill", percent: Int(brightness * 100))
        } else {
            let volume = min(max(start.volume + Float(delta), 0), 1)
            SystemVolume.shared.setVolume(volume)
            showVolumeCard(icon: volume <= 0 ? "speaker.slash.fill" : volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill", percent: Int(volume * 100))
        }
    }

    private func handleVideoDragEnded(_ value: DragGesture.Value) {
        dragStart = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { dragActive = false }
        guard swipeDragActive else { return }
        swipeDragActive = false
        let height = videoSize.height > 0 ? videoSize.height : 1
        if RoomSwipe.shouldCommit(offset: swipeOffset, height: height, predictedEnd: value.predictedEndTranslation.height),
           let target = swipeTarget {
            let direction: CGFloat = swipeOffset < 0 ? -1 : 1
            withAnimation(.easeOut(duration: 0.18)) {
                swipeOffset = direction * height
            }
            let targetRoom = target
            swipeCommitTask?.cancel()
            swipeCommitTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                onSwipeTo(targetRoom)
            }
        } else {
            withAnimation(.spring()) {
                swipeOffset = 0
                swipeTarget = nil
            }
        }
    }

    private func showControlsTemporarily() {
        withAnimation(.easeInOut(duration: 0.3)) {
            showControls = true
        }
        scheduleHideControls()
    }

    private func hideControls() {
        hideTask?.cancel()
        hideTask = nil
        withAnimation(.easeInOut(duration: 0.3)) {
            showControls = false
        }
    }

    private func scheduleHideControls() {
        hideTask?.cancel()
        guard playerService.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            showControls = false
        }
    }

    private func showVolumeCard(icon: String, percent: Int) {
        volumeCard = (icon: icon, percent: percent)
        volumeHideTask?.cancel()
        volumeHideTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            volumeCard = nil
        }
    }
}

/// The multi-part picker for one recording (build 25): the sheet's
/// item, one per recording.
private struct ReplayPartChoice: Identifiable {
    var id: String { recording.id }
    var recording: ReplayRecording
    var parts: [ReplayPart]
}

/// One danmaku line in the 弹幕列表 tab, after Pure Live's chat
/// list (badges → fan medal → level → name → words, in that
/// order). The medal pill takes the medal's native gradient when
/// the platform provides it (Bilibili), else the platform's tier
/// colour at 16% (Douyu/Huya), else the platform colour. "Lv.N"
/// is Douyu only. The name takes the name colour, else the
/// message colour, adjusted until it reads at 4.5:1; white and
/// black mean "no colour" and fall back to secondary. The words
/// stay the default content colour.
private struct DanmakuListRow: View {
    let item: DanmakuItem
    let platform: LivePlatform

    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }
    /// The list background, for the contrast math.
    private var backgroundHex: String { isDark ? "#000000" : "#FFFFFF" }

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(item.badges, id: \.self) { url in
                AsyncImage(url: URL(string: url)) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Color.clear
                }
                .frame(width: 14, height: 14)
            }
            if !item.fansName.isEmpty {
                Text(medalText)
                    .font(.caption2.bold())
                    .foregroundStyle(medalInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(medalBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay {
                        if !item.fansBorderHex.isEmpty {
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color(hex: item.fansBorderHex), lineWidth: 1)
                        }
                    }
            }
            if platform == .douyu, !item.userLevel.isEmpty {
                Text("Lv.\(item.userLevel)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(hex: DanmakuColors.douyuUserLevelHex(level: Int(item.userLevel) ?? 0, dark: isDark)))
            }
            if !item.user.isEmpty {
                Text("\(item.user)：")
                    .font(.caption.bold())
                    .foregroundStyle(nameColor)
            }
            Text(item.text)
                .font(.subheadline)
        }
    }

    private var medalText: String {
        item.fansLevel.isEmpty ? item.fansName : "\(item.fansName) \(item.fansLevel)"
    }

    /// The medal's tier colour (Douyu/Huya tables), or nil when
    /// the medal carries native colours or the platform has no
    /// table.
    private var tierHex: String? {
        let level = Int(item.fansLevel) ?? 0
        switch platform {
        case .douyu: return DanmakuColors.douyuFanBadgeHex(level: level, dark: isDark)
        case .huya: return DanmakuColors.huyaFanBadgeHex(level: level, dark: isDark)
        default: return nil
        }
    }

    @ViewBuilder
    private var medalBackground: some View {
        if !item.fansStartHex.isEmpty {
            LinearGradient(
                colors: [
                    Color(hex: item.fansStartHex),
                    Color(hex: item.fansEndHex.isEmpty ? item.fansStartHex : item.fansEndHex),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        } else if let tierHex {
            Color(hex: tierHex).opacity(0.16)
        } else {
            Color(hex: platform.colorHex)
        }
    }

    private var medalInk: Color {
        if !item.fansStartHex.isEmpty {
            // Native gradient: black ink when the darkest end
            // reads better on black than the lightest end reads
            // on white, else white ink.
            let start = DanmakuColors.luminance(item.fansStartHex)
            let end = DanmakuColors.luminance(item.fansEndHex.isEmpty ? item.fansStartHex : item.fansEndHex)
            let darkest = min(start, end), lightest = max(start, end)
            let onBlack = (darkest + 0.05) / 0.05
            let onWhite = 1.05 / (lightest + 0.05)
            return onBlack >= onWhite ? .black : .white
        }
        if let tierHex {
            let blended = DanmakuColors.blend(tierHex, alpha: 0.16, over: backgroundHex)
            return Color(hex: DanmakuColors.readable(tierHex, on: blended))
        }
        return .white
    }

    private var nameColor: Color {
        let hex = item.nameColorHex.isEmpty ? item.colorHex : item.nameColorHex
        if let readable = DanmakuColors.chatNameHex(hex, on: backgroundHex) {
            return Color(hex: readable)
        }
        return .secondary
    }
}
