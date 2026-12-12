import SwiftUI

/// Eti's colours and motion in one place, shared by the pill, the dog and the window.
/// The dog is honey glass. The pill and the cards are white with ink text; what can be pressed is honey.
/// Palette and timing: Sparsh's desktop/pip.css.
enum Theme {
    static let honey = rgb(0xF4D36B)
    static let bronze = rgb(0xB08734)
    static let ink = rgb(0x3B2D03)
    static let cream = rgb(0xFFFDF6)

    /// The honey that lies on that glass. A drawn layer, not a glass tint: the panel is never the
    /// active window, and macOS greys out tinted glass in inactive windows. It lets a little of
    /// the background through and keeps the ink text readable over black and over white.
    static let honeyWash = LinearGradient(colors: [honey.opacity(0.9), honey.opacity(0.8)], startPoint: .top, endPoint: .bottom)
    /// A thin light edge on honey glass: bright at the upper left, bronze at the lower right.
    static let rim = LinearGradient(colors: [cream.opacity(0.95), cream.opacity(0.3), bronze.opacity(0.7)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)
    static let shadow = ink.opacity(0.3)

    // MARK: Pill and card: white, ink text, honey buttons

    /// The white that lies on the glass of the pill and the cards (a drawn layer, like `honeyWash`).
    /// Nearly opaque, so the surface reads as white over a dark window too and ink text keeps its contrast.
    static let paperWash = LinearGradient(colors: [cream.opacity(0.96), cream.opacity(0.92)], startPoint: .top, endPoint: .bottom)
    /// Shadow colour that keeps a white pill visible on a white window (no outline).
    static let paperShadow = ink.opacity(0.18)
    /// Small or waiting text. Still 5:1 on the white surface.
    static let quietInk = ink.opacity(0.72)

    // MARK: Window: cream surface, ink text, three text sizes

    /// A step Eti has not reached, an empty mark.
    static let line = rgb(0xE9E3D2)
    /// Quiet buttons, key chips, cards, the row under the pointer. No outline anywhere.
    static let tint = ink.opacity(0.06)
    /// Behind the sheet, under the sidebar.
    static let sidebar = rgb(0xF6F1E3)
    /// The card with today's numbers.
    static let wash = rgb(0xFDF5DA)

    /// The window's only three text sizes: 22, 13.5 and 11.5.
    static let title = Font.system(size: 22, weight: .bold)
    static func body(_ weight: Font.Weight = .regular) -> Font { .system(size: 13.5, weight: weight) }
    static func small(_ weight: Font.Weight = .regular) -> Font { .system(size: 11.5, weight: weight) }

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

extension View {
    @ViewBuilder
    func etiGlass<S: Shape>(in shape: S) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
        #else
        background(.regularMaterial, in: shape)
        #endif
    }
}
