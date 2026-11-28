// HistoryView.swift
// HAo Live — watch history: rooms watched, tap to reopen.
// Swipe to delete one entry; retention is by count (set in
// Settings → 历史保留). Was the 录制 tab's lower half; recording
// was removed, history stays.

import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var historyStore: HistoryStore
    @Environment(\.presentRoom) private var presentRoom

    @State private var visibleCount = 30
    @State private var showingClearConfirm = false

    private let pageSize = 30

    private var visibleEntries: [HistoryEntry] {
        Array(historyStore.entries.prefix(visibleCount))
    }

    var body: some View {
        List {
            if !historyStore.entries.isEmpty {
                Section("观看历史") {
                    ForEach(visibleEntries) { entry in
                        Button { presentRoom?(entry.room, visibleEntries.map(\.room)) } label: {
                            HStack(spacing: 12) {
                                CoverImage(url: entry.room.coverURL)
                                    .frame(width: 96)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.room.title)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text("\(entry.room.anchorName) · \(entry.room.platform.displayName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(entry.watchedAt, style: .relative)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: HaoLiveDesign.pagePadding, bottom: 8, trailing: HaoLiveDesign.pagePadding))
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            historyStore.remove(visibleEntries[index])
                        }
                    }
                    if historyStore.entries.count > visibleCount {
                        Button("加载更多") { visibleCount += pageSize }
                            .font(.subheadline)
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 8, leading: HaoLiveDesign.pagePadding, bottom: 8, trailing: HaoLiveDesign.pagePadding))
                    }
                }
                Section {
                    Button("清空历史", role: .destructive) { showingClearConfirm = true }
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: HaoLiveDesign.pagePadding, bottom: 8, trailing: HaoLiveDesign.pagePadding))
                }
            } else {
                Section {
                    ContentUnavailableView(
                        "还没有观看历史",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("看过的直播间会出现在这里")
                    )
                    .listRowBackground(Color.clear)
                }
            }
        }
        // The wallpaper shows through the tab pages: hide the
        // List's own background (the ScrollView pages are already
        // transparent). Plain style keeps the media rows flush.
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .navigationTitle("历史")
        .wallpaperBackground()
        // Destructive actions confirm first (HAoMusic: delete
        // actions always ask), then toast the result.
        .alert("清空历史？", isPresented: $showingClearConfirm) {
            Button("清空", role: .destructive) {
                historyStore.clear()
                ToastCenter.shared.show("已清空历史")
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除全部观看历史记录")
        }
    }
}
