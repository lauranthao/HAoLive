import SwiftUI

/// The room-switch panel (Pure Live's `room_switch_panel` shape,
/// HAo Live's three groups: the ref's replays and saved groups are
/// left out — HAo Live has no followed-replay tracking and no saved
/// queue yet. The current room is excluded from every group; picking
/// a room makes its group the new swipe playlist).
struct RoomSwitchPanel: View {
    let currentRoom: LiveRoom
    let sourceRooms: [LiveRoom]
    let onPick: (LiveRoom, [LiveRoom]) -> Void

    @EnvironmentObject private var favoritesStore: FavoritesStore
    @EnvironmentObject private var historyStore: HistoryStore
    @Environment(\.dismiss) private var dismiss

    private enum Group: String, CaseIterable, Identifiable {
        case source, onAir, history
        var id: String { rawValue }

        var title: String {
            switch self {
            case .source: return "当前列表"
            case .onAir: return "已开播关注"
            case .history: return "历史"
            }
        }
    }

    @State private var selected: Group?
    @State private var isRefreshing = false

    /// The groups that have anything to show, in the ref's order.
    private var offeredGroups: [Group] {
        Group.allCases.filter { !rooms(for: $0).isEmpty }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if offeredGroups.count > 1 {
                    Picker("切换分组", selection: $selected) {
                        ForEach(offeredGroups) { group in
                            Text(group.title).tag(Optional(group))
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, HaoLiveDesign.pagePadding)
                    .padding(.vertical, 8)
                }

                if let group = selected ?? offeredGroups.first {
                    let rooms = rooms(for: group)
                    if rooms.isEmpty {
                        ContentUnavailableView("没有可切换的直播间", systemImage: "tv.slash")
                    } else {
                        ScrollView {
                            RoomGrid(rooms: rooms) { room in
                                onPick(room, rooms)
                                dismiss()
                            }
                            .padding(HaoLiveDesign.pagePadding)
                        }
                    }
                } else {
                    ContentUnavailableView("没有可切换的直播间", systemImage: "tv.slash")
                }
            }
            .navigationTitle("切换直播间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        refreshFollows()
                    } label: {
                        if isRefreshing {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(isRefreshing)
                    .accessibilityLabel("刷新关注状态")
                }
            }
        }
        .task {
            if selected == nil {
                selected = offeredGroups.first
            }
            await favoritesStore.refreshStatuses()
        }
    }

    /// The rooms of one group, current room excluded.
    private func rooms(for group: Group) -> [LiveRoom] {
        switch group {
        case .source:
            return sourceRooms.filter { $0.id != currentRoom.id }
        case .onAir:
            return favoritesStore.entries.map(\.room)
                .filter { $0.isLive && $0.id != currentRoom.id }
                .sorted { $0.viewerCount > $1.viewerCount }
        case .history:
            var seen: Set<String> = []
            return historyStore.entries.map(\.room)
                .filter { $0.id != currentRoom.id && seen.insert($0.id).inserted }
        }
    }

    private func refreshFollows() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            await favoritesStore.refreshStatuses()
            isRefreshing = false
        }
    }
}
