import AppKit

@main
struct MakeIcon {
    static func main() throws {
        for size in [16, 32, 128, 256, 512] {
            for factor in 1...2 {
                let px = size * factor
                let side = CGFloat(px)
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                let ctx = NSGraphicsContext.current!.cgContext
                ctx.translateBy(x: 0, y: side)
                ctx.scaleBy(x: 1, y: -1)
                let rect = NSRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * 0.09, dy: side * 0.09)
                let shape = NSBezierPath(roundedRect: rect, xRadius: side * 0.19, yRadius: side * 0.19)
                NSGradient(starting: NSColor(white: 0.15, alpha: 1), ending: .black)!.draw(in: shape, angle: 90)
                shape.lineWidth = max(1, side / 160)
                NSColor(white: 0.35, alpha: 1).setStroke()
                shape.stroke()
                let step = max(1, (side / 23).rounded())
                Pixel.draw(center: .init(x: side / 2, y: side / 2), scale: step,
                           color: NSColor(srgbRed: 0.62, green: 0.62, blue: 0.62, alpha: 1))
                NSGraphicsContext.restoreGraphicsState()
                let suffix = factor == 1 ? "" : "@2x"
                let file = ".build/AppIcon.iconset/icon_\(size)x\(size)\(suffix).png"
                try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
            }
        }
    }
}
