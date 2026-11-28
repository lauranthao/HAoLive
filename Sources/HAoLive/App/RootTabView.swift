// RootTabView.swift
// HAo Live — main navigation. Five tabs (HAoMusic's shape: search
// is a tab, not a toolbar button). Every tab keeps its own
// navigation path, and tapping the already-selected tab pops it to
// its root (HAoMusic's popToRoot). Settings stays a sheet, with a
// Done button like HAoMusic's SettingsSheet.

import SwiftUI

private enum LiveTab: Hashable {
    case favorites, hot, categories, search, history
}

struct RootTabView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @StateObject private var toasts = ToastCenter.shared
    @StateObject private var updater = LiveUpdater.shared
    @StateObject private var wallpaperLoader = WallpaperImageLoader.shared

    @State private var selectedTab: LiveTab = .favorites
    @State private var favoritesPath = NavigationPath()
    @State private var hotPath = NavigationPath()
    @State private var categoriesPath = NavigationPath()
    @State private var searchPath = NavigationPath()
    @State private var historyPath = NavigationPath()
    @State private var showingSettings = false

    /// The room open as a full-screen cover (HAo Music's player
    /// shape: swipe down to close, zoom back to the card it came
    /// from). The namespace is the zoom's source anchor; the cards
    /// read it from the environment.
    @Namespace private var roomTransition
    @State private var presentedRoom: LiveRoom?

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack(path: $favoritesPath) {
                FavoritesView()
            }
            .tabItem { Label("收藏", systemImage: "heart.fill") }
            .tag(LiveTab.favorites)

            NavigationStack(path: $hotPath) {
                HotView()
            }
            .tabItem { Label("热门", systemImage: "flame.fill") }
            .tag(LiveTab.hot)

            NavigationStack(path: $categoriesPath) {
                CategoriesView()
            }
            .tabItem { Label("分区", systemImage: "square.grid.2x2.fill") }
            .tag(LiveTab.categories)

            NavigationStack(path: $searchPath) {
                SearchView()
            }
            .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            .tag(LiveTab.search)

            NavigationStack(path: $historyPath) {
                HistoryView()
                    .toolbar { settingsButton }
            }
            .tabItem { Label("历史", systemImage: "clock.arrow.circlepath") }
            .tag(LiveTab.history)
        }
        .accentColor(HaoLiveDesign.liveRed)
        .background(TabReselectMonitor { index in popToRoot(index: index) })
        // Wallpaper (HAo Music parity): a background layer behind
        // the five tab pages only — never in the room player or the
        // settings sheet. The pages are transparent (ScrollViews) or
        // have their List background hidden, so the photo shows
        // through with Music's readability veil.
        .background { WallpaperBackgroundView(image: wallpaperLoader.image) }
        .task { wallpaperLoader.refresh(using: settingsStore) }
        .onChange(of: settingsStore.wallpaperEnabled) { _ in
            wallpaperLoader.refresh(using: settingsStore)
        }
        .onChange(of: settingsStore.wallpaperCurrent) { _ in
            wallpaperLoader.refresh(using: settingsStore)
        }
        // In-app updater sheet (HAo Music parity): attached at the root
        // so a launch-time check can surface it from any tab. It MUST
        // come before the settings sheet: with two sheets on the same
        // view, the first one wins, and the updater has to be able to
        // pop while Settings is open (build 23: it was after Settings
        // and never appeared — tapping 检查更新 did nothing).
        .sheet(isPresented: $updater.showSheet) {
            LiveUpdaterSheet()
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                SettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showingSettings = false }
                        }
                    }
            }
        }
        // The room cover: swipe down (or the header's chevron) to
        // close; on iOS 18+ it zooms back to the card it came from.
        // The room already closes itself with dismiss() and cleans
        // up in onDisappear, so no close plumbing is needed here.
        .fullScreenCover(item: $presentedRoom) { room in
            roomCover(room)
        }
        .environment(\.roomTransitionNamespace, roomTransition)
        .environment(\.presentRoom, { [binding = $presentedRoom] room in
            binding.wrappedValue = room
        })
        // HAoMusic's top toast overlay (same spot, same animation).
        .overlay(alignment: .top) {
            if let toast = toasts.current {
                ToastView(toast: toast)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: toasts.current)
        .environmentObject(toasts)
    }

    /// The room as a full-screen cover. iOS 18+ zooms it in from
    /// (and back to) the card; iOS 17 gets the plain cover, whose
    /// system swipe-down still closes it.
    @ViewBuilder
    private func roomCover(_ room: LiveRoom) -> some View {
        if #available(iOS 18.0, *) {
            LiveRoomView(room: room)
                .navigationTransition(.zoom(sourceID: room.id, in: roomTransition))
        } else {
            LiveRoomView(room: room)
        }
    }

    /// HAoMusic's popToRoot: tapping the selected tab clears that
    /// tab's navigation path.
    private func popToRoot(index: Int) {
        switch index {
        case 0: favoritesPath = NavigationPath()
        case 1: hotPath = NavigationPath()
        case 2: categoriesPath = NavigationPath()
        case 3: searchPath = NavigationPath()
        case 4: historyPath = NavigationPath()
        default: break
        }
    }

    private var settingsButton: some ToolbarContent {
        ToolbarItem(placement: .navigationBarTrailing) {
            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
            }
        }
    }
}
