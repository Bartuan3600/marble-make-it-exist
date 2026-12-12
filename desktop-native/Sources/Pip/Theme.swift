import SwiftUI

/// Pip's colours and motion in one place, shared by the pill, the dog and the window.
/// Palette and timing: Sparsh's desktop/pip.css.
enum Theme {
    static let honey = rgb(0xF4D36B)
    static let bronze = rgb(0xB08734)
    static let ink = rgb(0x3B2D03)
    static let cream = rgb(0xFFFDF6)

    /// The glass under everything Pip shows: the system's Liquid Glass, which bends and blurs
    /// what is behind the panel.
    static let glass = Glass.regular

    /// The honey that lies on that glass. A drawn layer, not a glass tint: the panel is never the
    /// active window, and macOS greys out tinted glass in inactive windows. It lets a little of
    /// the background through and keeps the ink text readable over black and over white.
    static let honeyWash = LinearGradient(colors: [honey.opacity(0.9), honey.opacity(0.8)], startPoint: .top, endPoint: .bottom)
    /// A thin light edge on honey glass: bright at the upper left, bronze at the lower right.
    static let rim = LinearGradient(colors: [cream.opacity(0.95), cream.opacity(0.3), bronze.opacity(0.7)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)
    static let shadow = ink.opacity(0.3)

    // MARK: Motion

    /// --pip-spring in pip.css: the 0.55 s peek with a small overshoot.
    static let peek = Animation.timingCurve(0.34, 1.56, 0.64, 1, duration: 0.55)
    static let grow = Animation.spring(response: 0.5, dampingFraction: 0.78)
    static let sink = Animation.easeIn(duration: 0.45)
    /// Watching turned off: the dog goes down slowly (1.6 s in pip.css).
    static let slowSink = Animation.easeInOut(duration: 1.6)
    static let fade = Animation.easeInOut(duration: 0.2)
    /// The jump when Watching turns on (pip-ui.mjs: salto spin 0.68 s).
    static let saltoSeconds = 0.68

    private static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
