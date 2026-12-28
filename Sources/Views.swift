import AppKit
import UniformTypeIdentifiers

struct Palette {
    let dark: Bool
    var background: NSColor { dark ? .black : .white }
    var primary: NSColor { dark ? .white : .black }
    var secondary: NSColor { gray(dark ? 0.69 : 0.38) }
    var muted: NSColor { gray(dark ? 0.58 : 0.43) }
    var selection: NSColor { gray(dark ? 0.145 : 0.925) }
    var border: NSColor { gray(dark ? 0.28 : 0.75) }
    private func gray(_ value: CGFloat) -> NSColor {
        NSColor(srgbRed: value, green: value, blue: value, alpha: 1)
    }
}

private func type(_ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSFont {
    .systemFont(ofSize: size, weight: weight)
}

private func width(_ string: String, _ font: NSFont) -> CGFloat {
    ceil((string as NSString).size(withAttributes: [.font: font]).width)
}

@discardableResult
private func label(_ string: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor,
                   limit: CGFloat = .greatestFiniteMagnitude, middle: Bool = false) -> CGFloat {
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = middle ? .byTruncatingMiddle : .byTruncatingTail
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
    let size = (string as NSString).size(withAttributes: attrs)
    let w = min(ceil(size.width) + 1, max(0, limit))
    let box = NSRect(x: x, y: (2 * y - size.height).rounded() / 2, width: w, height: ceil(size.height) + 1)
    (string as NSString).draw(in: box, withAttributes: attrs)
    return w
}

private func rounded(_ frame: NSRect, _ radius: CGFloat, _ color: NSColor, stroke: NSColor? = nil) {
    let shape = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
    color.setFill()
    shape.fill()
    if let stroke {
        stroke.setStroke()
        shape.lineWidth = 0.75
        shape.stroke()
    }
}

class Canvas: NSView {
    override var isFlipped: Bool { true }
    var palette = Palette(dark: true) { didSet { needsDisplay = true } }
}

final class Surface: Canvas {
    var cursorX: CGFloat? {
        didSet { if oldValue != cursorX { needsDisplay = true } }
    }
    var cursorOverText = false {
        didSet { if oldValue != cursorOverText { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        rounded(bounds.insetBy(dx: 0.5, dy: 0.5), 26, palette.background, stroke: palette.border)
        Pixel.draw(center: .init(x: 28, y: 32), scale: 2, color: palette.muted)
        if let cursorX {
            palette.muted.withAlphaComponent(cursorOverText ? 0.65 : 1).setFill()
            NSRect(x: cursorX, y: 23, width: 10, height: 18).fill()
        }
    }
}

final class Header: Canvas {
    var text = ""
    override func draw(_ dirtyRect: NSRect) {
        label(text, 8, bounds.maxY - 13, type(11.5, .semibold), palette.secondary)
    }
}

final class EmptyState: Canvas {
    var message = ""
    override func draw(_ dirtyRect: NSRect) {
        let font = type(14)
        label(message, (bounds.width - width(message, font)) / 2, bounds.midY, font, palette.secondary)
    }
}

class Control: NSButton {
    var palette = Palette(dark: true) { didSet { needsDisplay = true } }
    var hover = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    private var tracking: NSTrackingArea?

    convenience init(_ title: String, _ handler: @escaping () -> Void) {
        self.init(frame: .zero)
        isBordered = false
        self.title = title
        setAccessibilityLabel(title)
        focusRingType = .none
        target = self
        action = #selector(fire)
        onClick = handler
    }

    override var acceptsFirstResponder: Bool { false }
    override var isFlipped: Bool { true }
    @objc private func fire() { onClick?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
}

final class Row: Control {
    var entry: Entry!
    var selected = false {
        didSet {
            needsDisplay = true
            setAccessibilitySelected(selected)
        }
    }
    var showCategory = true
    var pinned = false
    var active = false
    var onContextMenu: ((NSEvent) -> Void)?
    private var cachedIcon: NSImage?

    override func rightMouseDown(with event: NSEvent) { onContextMenu?(event) }

    private func icon(in frame: NSRect) {
        if cachedIcon == nil {
            switch entry.destination {
            case .application(let url):
                cachedIcon = NSWorkspace.shared.icon(forFile: url.path)
            case .folder:
                cachedIcon = NSWorkspace.shared.icon(for: .folder)
            case .file(let url):
                let kind = UTType(filenameExtension: url.pathExtension) ?? .data
                cachedIcon = NSWorkspace.shared.icon(for: kind)
            }
        }
        cachedIcon?.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1,
                         respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }

    override func draw(_ dirtyRect: NSRect) {
        if selected || isHighlighted || hover {
            rounded(bounds, 10, selected || isHighlighted ? palette.selection : palette.primary.withAlphaComponent(0.055))
        }
        let y = bounds.midY
        icon(in: NSRect(x: 6, y: y - 13, width: 26, height: 26))
        if active {
            palette.muted.setFill()
            NSBezierPath(ovalIn: NSRect(x: 17.5, y: y + 13.5, width: 3, height: 3)).fill()
        }
        let font = type(14)
        var right = bounds.maxX - 9
        if showCategory {
            let category = entry.destination.category
            right -= width(category, font)
            label(category, right, y, font, palette.secondary)
            right -= 16
        }
        if pinned {
            let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
                .applying(.init(paletteColors: [palette.muted]))
            if let pin = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                right -= pin.size.width
                pin.draw(in: NSRect(x: right, y: y - pin.size.height / 2, width: pin.size.width, height: pin.size.height))
                right -= 10
            }
        }
        let used = label(entry.name, 42, y, font, palette.primary, limit: right - 42, middle: true)
        let start = 42 + used + 11
        if !entry.detail.isEmpty, right - start > 32 {
            label(entry.detail, start, y, font, palette.secondary, limit: right - start, middle: true)
        }
    }
}

// Keep keyboard navigation and clicks available through the scroll fade.
final class Fade: Canvas {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let bg = palette.background
        NSGradient(colors: [bg.withAlphaComponent(0), bg.withAlphaComponent(0.85), bg])?.draw(in: bounds, angle: 90)
    }
}
