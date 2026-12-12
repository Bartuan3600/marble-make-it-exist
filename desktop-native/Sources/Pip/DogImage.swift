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
    static func menuBarGlyph() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let box = CGRect(x: -1, y: 0.5, width: 20, height: 20)   // the chin is cut off, as on screen
            context.addPath(DogPart(kind: .outline).path(in: box).cgPath)
            context.addPath(eyesAndNose(in: box))
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Etc."
        return image
    }

    /// The app icon: the dog peeking into a honey tile. Drawn by code, written by
    /// `Pip --write-icon <folder>` during build.sh.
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
        let tile = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * 0.1, dy: side * 0.1)
        context.addPath(CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil))
        context.clip()
        let colors = [NSColor(Theme.cream), NSColor(Theme.honey), NSColor(Theme.bronze)].map(\.cgColor)
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                     locations: [0, 0.45, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.minY),
                                       end: CGPoint(x: tile.maxX, y: tile.maxY), options: [])
        }
        // The dog peeks up from the bottom edge of the tile, as it does on screen.
        let box = CGRect(x: tile.midX - tile.width * 0.41, y: tile.maxY - tile.width * 0.6,
                         width: tile.width * 0.82, height: tile.width * 0.82)
        func fill(_ kind: DogPart.Kind, _ color: Color) {
            context.addPath(DogPart(kind: kind).path(in: box).cgPath)
            context.setFillColor(NSColor(color).cgColor)
            context.fillPath()
        }
        fill(.outline, Theme.honey)
        fill(.innerEars, Theme.bronze)
        fill(.muzzle, Theme.cream)
        context.addPath(DogPart(kind: .outline).path(in: box).cgPath)
        context.setStrokeColor(NSColor(Theme.ink).cgColor)
        context.setLineWidth(max(1, side * 0.012))
        context.strokePath()
        context.addPath(eyesAndNose(in: box))
        context.setFillColor(NSColor(Theme.ink).cgColor)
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
