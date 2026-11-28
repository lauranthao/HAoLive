// DanmakuColors.swift
// HAo Live — danmaku colours and titles, after Pure Live.
//
// The three platform tables are the reference's palettes
// (douyu_colors.dart, huya_colors.dart): Douyu's fan-medal colour
// by level, Douyu's user-level colour by level, Huya's fan-medal
// colour by level (a fallback when BadgeInfo carries no native
// RGB). The palettes are made for a dark surface; on a light
// theme they are darkened to a fixed lightness.
//
// Everything here works on "#RRGGBB" strings and plain doubles,
// so it is Foundation-only and testable on Linux; the views turn
// the strings into Color with `Color(hex:)`.
//
// Name colours follow the reference's `chatNameColor`: white and
// black mean "no colour" (the caller falls back to the default
// name colour); anything else is lightness-adjusted until its
// contrast against the background reaches 4.5:1.

import Foundation

enum DanmakuColors {
    // MARK: - Platform tables

    /// Douyu's fan-medal colour by level.
    static func douyuFanBadgeHex(level: Int, dark: Bool) -> String {
        let rgb: Int
        switch level {
        case ...5: rgb = 0x7DD0FD
        case ...10: rgb = 0x4CD5E1
        case ...15: rgb = 0xFB9D23
        case ...20: rgb = 0xFA791F
        case ...25: rgb = 0xFA4C1C
        case ...30: rgb = 0xAC38D3
        default: rgb = 0x7C00E3
        }
        return dark ? hex(rgb) : darkenedToLightness(hex(rgb), 0.4)
    }

    /// Douyu's user-level colour by level ("Lv.N").
    static func douyuUserLevelHex(level: Int, dark: Bool) -> String {
        let rgb: Int
        switch level {
        case ...19: rgb = 0xDED9C6
        case ...29: rgb = 0x94D256
        case ...39: rgb = 0x97B3D5
        case ...69: rgb = 0x3980F9
        case ...79: rgb = 0xB42CF4
        case ...89: rgb = 0xFA7B83
        case ...99: rgb = 0xF94D55
        default: rgb = 0xF5F241
        }
        return dark ? hex(rgb) : darkenedToLightness(hex(rgb), 0.4)
    }

    /// Huya's fan-medal colour by level (fallback when BadgeInfo
    /// has a name/level but no native RGB).
    static func huyaFanBadgeHex(level: Int, dark: Bool) -> String {
        let rgb: Int
        switch level {
        case ...5: rgb = 0x45B977
        case ...10: rgb = 0x369EDB
        case ...15: rgb = 0x8C6BDF
        case ...20: rgb = 0xD661A0
        case ...25: rgb = 0xE67648
        case ...30: rgb = 0xCDA13E
        case ...35: rgb = 0xC259DF
        case ...40: rgb = 0xDF5360
        default: rgb = 0xA58137
        }
        return dark ? hex(rgb) : darkenedToLightness(hex(rgb), 0.38)
    }

    /// Douyu's chat colour for a `col` value (1-6); anything else
    /// is white.
    static func douyuChatHex(col: Int) -> String {
        switch col {
        case 1: return "#FF0000"
        case 2: return "#1E87F0"
        case 3: return "#7AC84B"
        case 4: return "#FF7F00"
        case 5: return "#9B39F4"
        case 6: return "#FF69B4"
        default: return "#FFFFFF"
        }
    }

    // MARK: - Readability (WCAG contrast, HSL lightness)

    /// The name colour for a message colour on a background:
    /// white and black mean "no colour" (nil); anything else is
    /// adjusted until it reads at 4.5:1.
    static func chatNameHex(_ hex: String, on backgroundHex: String) -> String? {
        let (r, g, b) = rgb(hex)
        let isWhite = r > 0.98 && g > 0.98 && b > 0.98
        let isBlack = r < 0.02 && g < 0.02 && b < 0.02
        guard !isWhite && !isBlack else { return nil }
        return readable(hex, on: backgroundHex)
    }

    /// Black or white ink on a solid colour: whichever reads
    /// better (same rule as the medal native-gradient ink).
    static func ink(on hex: String) -> String {
        let l = luminance(hex)
        let onBlack = (l + 0.05) / 0.05
        let onWhite = 1.05 / (l + 0.05)
        return onBlack >= onWhite ? "#000000" : "#FFFFFF"
    }

    /// Shift a colour's lightness until its contrast against the
    /// background reaches 4.5:1 (or lightness runs out).
    static func readable(_ colorHex: String, on backgroundHex: String) -> String {
        if contrastRatio(colorHex, backgroundHex) >= 4.5 { return colorHex }
        var (h, s, l) = hsl(colorHex)
        let bgLightness = hsl(backgroundHex).l
        // Light background: darken; dark background: lighten.
        let step = bgLightness > 0.5 ? -0.05 : 0.05
        for _ in 0..<20 {
            l = min(max(l + step, 0), 1)
            let candidate = hex(h: h, s: s, l: l)
            if contrastRatio(candidate, backgroundHex) >= 4.5 { return candidate }
            if l == 0 || l == 1 { break }
        }
        return hex(h: h, s: s, l: l)
    }

    /// Blend a foreground colour at an alpha over a background
    /// (for the medal pill: tier colour at 16% over the list).
    static func blend(_ foregroundHex: String, alpha: Double, over backgroundHex: String) -> String {
        let (fr, fg, fb) = rgb(foregroundHex)
        let (br, bg, bb) = rgb(backgroundHex)
        let r = fr * alpha + br * (1 - alpha)
        let g = fg * alpha + bg * (1 - alpha)
        let b = fb * alpha + bb * (1 - alpha)
        return hex(r: r, g: g, b: b)
    }

    /// Relative luminance (WCAG) of a "#RRGGBB" colour.
    static func luminance(_ hex: String) -> Double {
        let (r, g, b) = rgb(hex)
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// WCAG contrast ratio between two "#RRGGBB" colours.
    static func contrastRatio(_ a: String, _ b: String) -> Double {
        let la = luminance(a), lb = luminance(b)
        let lighter = max(la, lb), darker = min(la, lb)
        return (lighter + 0.05) / (darker + 0.05)
    }

    // MARK: - Hex / RGB / HSL

    static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double) {
        var value = hex
        if value.hasPrefix("#") { value.removeFirst() }
        var rgb: UInt64 = 0
        Scanner(string: value).scanHexInt64(&rgb)
        return (
            Double((rgb >> 16) & 0xFF) / 255.0,
            Double((rgb >> 8) & 0xFF) / 255.0,
            Double(rgb & 0xFF) / 255.0
        )
    }

    static func hex(_ rgb: Int) -> String {
        String(format: "#%06X", rgb & 0xFFFFFF)
    }

    static func hex(r: Double, g: Double, b: Double) -> String {
        let ri = Int((r * 255).rounded())
        let gi = Int((g * 255).rounded())
        let bi = Int((b * 255).rounded())
        return String(format: "#%02X%02X%02X", min(max(ri, 0), 255), min(max(gi, 0), 255), min(max(bi, 0), 255))
    }

    static func hsl(_ hex: String) -> (h: Double, s: Double, l: Double) {
        let (r, g, b) = rgb(hex)
        let maxC = max(r, g, b), minC = min(r, g, b)
        let l = (maxC + minC) / 2
        guard maxC != minC else { return (0, 0, l) }
        let d = maxC - minC
        let s = l > 0.5 ? d / (2 - maxC - minC) : d / (maxC + minC)
        let h: Double
        if maxC == r {
            h = (g - b) / d + (g < b ? 6 : 0)
        } else if maxC == g {
            h = (b - r) / d + 2
        } else {
            h = (r - g) / d + 4
        }
        return (h / 6, s, l)
    }

    static func hex(h: Double, s: Double, l: Double) -> String {
        let c = (1 - abs(2 * l - 1)) * s
        let x = c * (1 - abs((h * 6).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        let (r, g, b): (Double, Double, Double)
        switch h * 6 {
        case 0..<1: (r, g, b) = (c, x, 0)
        case 1..<2: (r, g, b) = (x, c, 0)
        case 2..<3: (r, g, b) = (0, c, x)
        case 3..<4: (r, g, b) = (0, x, c)
        case 4..<5: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        return hex(r: r + m, g: g + m, b: b + m)
    }

    static func darkenedToLightness(_ hex: String, _ lightness: Double) -> String {
        let (h, s, _) = hsl(hex)
        return self.hex(h: h, s: s, l: lightness)
    }
}
