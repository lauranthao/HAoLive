// RoomPresentation.swift
// HAo Live — how a room opens: a full-screen cover, not a push.
// HAo Music's NowPlaying does the same (fullScreenCover +
// navigationTransition(.zoom) from its surface, swipe down to
// close); the room zooms back to the card it came from. iOS 17
// gets the plain cover (no zoom API); the close button and the
// swipe-down dismiss work on both.
//
// The namespace and the present action live in the environment
// so every card, list row and the toolbox can open a room without
// threading parameters through the tab views. RootTabView owns
// both: the namespace and the presented room.

import SwiftUI

private struct RoomTransitionNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

private struct PresentRoomKey: EnvironmentKey {
    // Swift 6: a static stored closure is shared mutable state
    // unless it is @Sendable or nonisolated(unsafe). The default
    // is nil and never written; the real closure is set from
    // RootTabView on the main thread. (Same fix as the top-level
    // `var` trap: nonisolated(unsafe), not a @Sendable annotation —
    // the closure captures a Binding, which must stay plain.)
    nonisolated(unsafe) static let defaultValue: ((LiveRoom, [LiveRoom]?) -> Void)? = nil
}

extension EnvironmentValues {
    /// The namespace for the room zoom transition. Nil outside
    /// RootTabView (previews); cards then open without a zoom
    /// source and the cover falls back to the standard animation.
    var roomTransitionNamespace: Namespace.ID? {
        get { self[RoomTransitionNamespaceKey.self] }
        set { self[RoomTransitionNamespaceKey.self] = newValue }
    }

    /// Opens a room as a full-screen cover. The second argument is
    /// the list the room was opened from, in that page's order (nil
    /// when there is no list — the toolbox link): it becomes the
    /// room's swipe playlist. Nil outside RootTabView.
    var presentRoom: ((LiveRoom, [LiveRoom]?) -> Void)? {
        get { self[PresentRoomKey.self] }
        set { self[PresentRoomKey.self] = newValue }
    }
}
