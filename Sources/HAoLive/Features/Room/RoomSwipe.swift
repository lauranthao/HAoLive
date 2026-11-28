import SwiftUI

/// Shared room-switch swipe pieces, used by the inline player and
/// the fullscreen cover (both keep their own drag plumbing — the
/// two views already duplicate the brightness/volume handlers).
///
/// (Ported from Pure Live, wzgrx/PureLive, AGPL-3.0,
/// apps/pure_live/lib/features/live_play/player/room_swipe.dart
/// and logic/room_layout.dart:271 `swipeSwitchStep`.)
enum RoomSwipe {
    /// A fling still needs a real drag behind it.
    static let flingDistance: CGFloat = 48

    /// Switch when the finger dragged a third of the picture, or
    /// flung it: the predicted end overshoots the picture, in the
    /// same direction as the drag, after a 48 pt drag. DragGesture
    /// has no velocity; the predicted end translation is the
    /// equivalent.
    static func shouldCommit(offset: CGFloat, height: CGFloat, predictedEnd: CGFloat) -> Bool {
        guard height > 0, offset != 0 else { return false }
        if abs(offset) >= height / 3 { return true }
        let fling = abs(predictedEnd) >= height
            && abs(offset) >= flingDistance
            && (predictedEnd < 0) == (offset < 0)
        return fling
    }

    /// The neighbour in the swipe direction: up (offset < 0) is the
    /// next room, down is the previous one.
    static func target(playlist: RoomPlaylist?, offset: CGFloat) -> LiveRoom? {
        guard let playlist, offset != 0 else { return nil }
        return playlist.neighbour(offset < 0 ? 1 : -1)
    }

    /// Where the incoming room's preview sits: it slides in from
    /// the side the finger is dragging toward.
    static func previewTop(offset: CGFloat, height: CGFloat) -> CGFloat {
        offset < 0 ? height + offset : offset - height
    }
}

/// The incoming room sliding in behind the current picture: its
/// cover (contained over a black backdrop) and a card with its
/// avatar, anchor and platform — plus "松手换到这个直播间" once
/// letting go would switch (Pure Live's `RoomSwipePreview`).
struct RoomSwipePreview: View {
    let room: LiveRoom
    let showsReleaseHint: Bool

    var body: some View {
        ZStack {
            Color.black
            CoverImage(url: room.coverURL)
            VStack {
                Spacer()
                HStack(spacing: 8) {
                    AvatarImage(url: room.anchorAvatarURL, size: 32, fallbackText: String(room.anchorName.prefix(1)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(room.anchorName)
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("\(room.platform.displayName)\(room.categoryName.map { " · \($0)" } ?? "")\(showsReleaseHint ? " · 松手换到这个直播间" : "")")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(12)
                .background(
                    LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                )
            }
        }
    }
}
