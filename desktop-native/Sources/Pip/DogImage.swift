import AppKit
import SwiftUI

/// The dog as plain images: the menu-bar glyph and the app icon. Same paths as the glass dog.
enum DogImage {
    private static func eyesAndNose(in box: CGRect) -> CGMutablePath {
        let s = box.width / DogPart.box
        let path = CGMutablePath()
        for x in [30.0, 54.0] {
            path.addEllipse(in: CGRect(x: box.minX + (x - 3.4) * s, y: box.minY + 35.5 * s, width: 6.8 * s, height: 8 * s))
        }
        path.addPath(DogPart(kind: .nose).path(in: box).cgPath)
        return path
    }

    /// The dog's outline with eyes and nose cut out. A template image, so macOS tints it for
    /// light and dark menu bars.
    /// `dimmed`: Eti is paused and sees nothing.
    static func menuBarGlyph(dimmed: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let box = CGRect(x: -1, y: 0.5, width: 20, height: 20)   // the chin is cut off, as on screen
            context.addPath(DogPart(kind: .outline).path(in: box).cgPath)
            context.addPath(eyesAndNose(in: box))
            context.setFillColor(NSColor.black.withAlphaComponent(dimmed ? 0.4 : 1).cgColor)
            context.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = dimmed ? "Etc., paused" : "Etc."
        return image
    }

    /// The app icon as an image, for the window's sidebar and banner.
    @MainActor static let icon = appIcon(pixels: 512).flatMap(NSImage.init(data:)) ?? NSImage()

    /// The app icon: Eti's head on a honey rounded square. Drawn by code from the same paths as the
    /// dog on screen, written by `Pip --write-icon <folder>` during build.sh.
    static func appIcon(pixels: Int) -> Data? {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphics
        let context = graphics.cgContext
        let side = CGFloat(pixels)
        context.translateBy(x: 0, y: side)
        context.scaleBy(x: 1, y: -1)   // top-left origin, like the drawing
        let space = CGColorSpaceCreateDeviceRGB()
        func cg(_ color: Color, _ alpha: CGFloat = 1) -> CGColor { NSColor(color).withAlphaComponent(alpha).cgColor }

        // The tile: plain honey, with macOS's usual margin and corner.
        let tile = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * 0.1, dy: side * 0.1)
        context.addPath(CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil))
        context.setFillColor(cg(Theme.honey))
        context.fillPath()

        // The whole head, centred (its drawing box is 84 wide; the head itself sits a little low in it).
        let width = tile.width * 0.86
        let box = CGRect(x: tile.midX - width / 2, y: tile.midY - width * 0.545, width: width, height: width)
        func path(_ kind: DogPart.Kind) -> CGPath { DogPart(kind: kind).path(in: box).cgPath }

        // Cream head on the honey tile, so it reads at 16 px too. A soft shadow instead of an outline.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: side * 0.012), blur: side * 0.03, color: cg(Theme.ink, 0.28))
        context.addPath(path(.outline))
        context.setFillColor(cg(Theme.cream))
        context.fillPath()
        context.restoreGState()

        // Bronze ears, fading into the head, and darker inside.
        context.saveGState()
        context.addPath(path(.ears))
        context.clip()
        if let fade = CGGradient(colorsSpace: space, colors: [cg(Theme.bronze, 0.95), cg(Theme.bronze, 0.15)] as CFArray,
                                 locations: [0, 1]) {
            context.drawLinearGradient(fade, start: CGPoint(x: box.midX, y: box.minY),
                                       end: CGPoint(x: box.midX, y: box.minY + box.height * 0.52), options: [])
        }
        context.restoreGState()
        context.addPath(path(.innerEars))
        context.setFillColor(cg(Theme.bronze, 0.9))
        context.fillPath()

        // A little honey toward the chin gives the head its volume; the muzzle stays bright.
        context.saveGState()
        context.addPath(path(.outline))
        context.clip()
        if let volume = CGGradient(colorsSpace: space, colors: [cg(Theme.honey, 0), cg(Theme.honey, 0.55)] as CFArray,
                                   locations: [0.45, 1]) {
            context.drawLinearGradient(volume, start: CGPoint(x: box.midX, y: box.minY),
                                       end: CGPoint(x: box.midX, y: box.maxY), options: [])
        }
        context.restoreGState()
        context.addPath(path(.muzzle))
        context.setFillColor(cg(Theme.cream))
        context.fillPath()

        context.addPath(eyesAndNose(in: box))
        context.setFillColor(cg(Theme.ink))
        context.fillPath()
        return bitmap.representation(using: .png, properties: [:])
    }

    /// Writes the PNGs of a .iconset into `folder`. Returns false if anything failed.
    static func writeIconSet(to folder: URL) -> Bool {
        let sizes = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
        for (points, scale) in sizes {
            guard let data = appIcon(pixels: points * scale) else { return false }
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            guard (try? data.write(to: folder.appendingPathComponent(name))) != nil else { return false }
        }
        return true
    }
}
