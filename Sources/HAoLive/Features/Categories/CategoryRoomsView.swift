// CategoryRoomsView.swift
// HAo Live — one category's rooms on their own page: its own title,
// room list, pagination and pull-to-refresh. Tapping a category in
// 分区 pushes here instead of loading rooms inline below the grid
// (chen 2026-11-27: 分区点开分类要做单独页面).

import SwiftUI

struct CategoryRoomsView: View {
    let category: LiveCategory

    @Environment(\.presentRoom) private var presentRoom

    @State private var rooms: [LiveRoom] = []
    @State private var page = 1
    @State private var canLoadMore = false
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var loadMoreFailed = false
    @State private var roomsError: String?

    var body: some View {
        ScrollView {
            if isLoading {
                ProgressView().padding(.top, HaoLiveDesign.emptyStateTopPadding)
            } else if let error = roomsError, rooms.isEmpty {
                VStack(spacing: 12) {
                    ContentUnavailableView("加载失败", systemImage: "wifi.exclamationmark", description: Text(error))
                    Button("重试") { Task { await loadRooms(reset: true) } }
                        .buttonStyle(.bordered)
                }
                .padding(.top, HaoLiveDesign.emptyStateTopPadding)
            } else if rooms.isEmpty {
                ContentUnavailableView("这个分区暂无房间", systemImage: "square.grid.2x2")
                    .padding(.top, HaoLiveDesign.emptyStateTopPadding)
            } else {
                RoomGrid(rooms: rooms) { room in presentRoom?(room, rooms) }
                    .padding(HaoLiveDesign.pagePadding)
                if isLoadingMore {
                    ProgressView().padding(.vertical, 16)
                } else if loadMoreFailed {
                    Button("加载失败，点此重试") { Task { await loadRooms(reset: false) } }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                } else if canLoadMore {
                    Button("加载更多") { Task { await loadRooms(reset: false) } }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
            }
        }
        .refreshable { await loadRooms(reset: true) }
        .navigationTitle(category.name)
        .task { await loadRooms(reset: true) }
    }

    private func loadRooms(reset: Bool) async {
        guard let site = SiteRegistry.site(for: category.platform) else { return }
        if reset {
            isLoading = true
            roomsError = nil
            loadMoreFailed = false
            page = 1
        } else {
            isLoadingMore = true
        }
        defer {
            isLoading = false
            isLoadingMore = false
        }
        let targetPage = reset ? 1 : page + 1
        do {
            let newRooms = try await site.categoryRooms(category, page: targetPage)
            if reset {
                // A refresh that comes back empty keeps the rooms
                // already shown — same rule as the category grid:
                // an empty reply (verification page, rate limit)
                // must not wipe good data. Only the first load
                // may show empty.
                if !newRooms.isEmpty || rooms.isEmpty {
                    rooms = newRooms
                    page = 1
                    canLoadMore = !newRooms.isEmpty
                }
            } else {
                let seen = Set(rooms.map(\.id))
                rooms.append(contentsOf: newRooms.filter { !seen.contains($0.id) })
                page = targetPage
                canLoadMore = !newRooms.isEmpty
                loadMoreFailed = false
            }
        } catch {
            if reset {
                roomsError = error.localizedDescription
            } else {
                loadMoreFailed = true
                canLoadMore = true
            }
        }
    }
}
