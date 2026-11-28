// WallpaperBackground.swift
// HAo Live — the wallpaper photo behind the tab pages. Ported
// from HAo Music's WallpaperBackground (same veil, same rule:
// a background layer only, never part of the layout, and never
// in the room player).
//
// The image is read from disk once — on appear and whenever the
// switch or the picked file changes — never during body evaluation.
// Views read the cached image; a missing file (deleted in Files,
// say) simply yields no wallpaper instead of a broken state.
//
// Unlike Music, Live has no SettingsManager singleton: the loader
// takes the store on every refresh, so there is exactly one source
// of truth (the @StateObject in HAoLiveApp).

import SwiftUI

#if os(iOS)
import UIKit

@MainActor
final class WallpaperImageLoader: ObservableObject {
    static let shared = WallpaperImageLoader()

    @Published private(set) var image: UIImage?

    private init() {}

    func refresh(using settings: SettingsStore) {
        guard settings.wallpaperEnabled,
              let url = WallpaperStore.fileURL(for: settings.wallpaperCurrent) else {
            image = nil
            return
        }
        image = UIImage(contentsOfFile: url.path)
    }
}

/// The wallpaper photo plus a readability veil, drawn as a background layer
/// behind the app's content.
///
/// A background layer only: it is never part of the layout flow, so enabling
/// or disabling it cannot move the tab bar or any safe-area inset. With no
/// image it renders nothing and the system background shows through,
/// exactly as before.
struct WallpaperBackgroundView: View {
    let image: UIImage?

    @Environment(\.colorScheme) private var colorScheme

    /// The veil washes the photo out just enough for text to stay readable
    /// in both schemes; the photo is still visible through it.
    private var veil: Color {
        colorScheme == .dark ? .black : .white
    }

    private var veilOpacity: Double {
        colorScheme == .dark ? 0.5 : 0.55
    }

    /// The veil is a gradient, dense at the top (title zone) and
    /// thinning toward the bottom: the photo shows through the
    /// middle of the page while the text zones stay washed enough
    /// to read. The stops are fractions of the old flat opacity,
    /// so the top keeps the proven readability value.
    private var veilGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: veil.opacity(veilOpacity), location: 0),
                .init(color: veil.opacity(veilOpacity * 0.6), location: 0.4),
                .init(color: veil.opacity(veilOpacity * 0.35), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
                veilGradient
                    .ignoresSafeArea()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Put the wallpaper behind a tab page. Applied to the page's own
/// root view — NEVER to the TabView: a TabView-level background
/// sits behind the NavigationStacks' opaque backgrounds and never
/// shows (build 24: picking a photo did nothing on any page).
/// Each page observes the shared loader, so a newly picked photo
/// appears on all five pages at once.
struct WallpaperBackgroundModifier: ViewModifier {
    @ObservedObject private var loader = WallpaperImageLoader.shared

    func body(content: Content) -> some View {
        content.background { WallpaperBackgroundView(image: loader.image) }
    }
}

extension View {
    func wallpaperBackground() -> some View {
        modifier(WallpaperBackgroundModifier())
    }
}
#endif
