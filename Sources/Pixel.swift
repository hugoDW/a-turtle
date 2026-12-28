import AppKit

enum Pixel {
    private static let grid = [
        "00001111000000",
        "00011111100000",
        "00110110100000",
        "01110110101110",
        "01001001111010",
        "11111111111110",
        "00111111111000",
        "00110001100000"
    ]

    static func draw(center: CGPoint, scale: CGFloat, color: NSColor) {
        let x = center.x - CGFloat(grid[0].count) * scale / 2
        let y = center.y - CGFloat(grid.count) * scale / 2
        color.setFill()
        for (row, line) in grid.enumerated() {
            for (col, value) in line.enumerated() where value == "1" {
                NSRect(x: x + CGFloat(col) * scale, y: y + CGFloat(row) * scale,
                       width: scale, height: scale).fill()
            }
        }
    }

    static var menuIcon: NSImage {
        let image = NSImage(size: .init(width: 23, height: 20), flipped: true) { _ in
            draw(center: .init(x: 11.5, y: 10), scale: 1.5, color: .black)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "a turtle"
        return image
    }
}
