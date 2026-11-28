import Foundation

/// The rooms a live room was opened from, in that page's order, and
/// where the room is among them: the portrait player swipes up to the
/// next and down to the previous, wrapping around at either end.
///
/// (Ported from Pure Live, wzgrx/PureLive, AGPL-3.0,
/// apps/pure_live/lib/features/live_play/logic/room_playlist.dart:
/// `RoomPlaylist`.)
struct RoomPlaylist {
    /// The list `rooms` with `current` in it; a room missing from
    /// the list goes first (as the TV room does in the ref).
    init(_ rooms: [LiveRoom], current: LiveRoom) {
        if rooms.contains(where: { $0.id == current.id }) {
            self.rooms = rooms
            self.index = max(0, rooms.firstIndex(where: { $0.id == current.id }) ?? 0)
        } else {
            self.rooms = [current] + rooms
            self.index = 0
        }
    }

    /// The rooms, in their page's order.
    let rooms: [LiveRoom]

    private(set) var index: Int

    /// The room shown now.
    var current: LiveRoom { rooms[index] }

    /// Whether there is another room to swipe to (a lone room has none).
    var swipeable: Bool { rooms.count > 1 }

    /// The room `step` places away (1 the next, -1 the previous),
    /// wrapping around; nil when there is nothing to swipe to.
    func neighbour(_ step: Int) -> LiveRoom? {
        guard swipeable else { return nil }
        let count = rooms.count
        return rooms[((index + step) % count + count) % count]
    }

    /// Moves `step` places and returns the room there.
    mutating func move(_ step: Int) -> LiveRoom {
        if swipeable {
            let count = rooms.count
            index = ((index + step) % count + count) % count
        }
        return rooms[index]
    }
}
