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

func type(_ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSFont {
    .systemFont(ofSize: size, weight: weight)
}

private func width(_ string: String, _ font: NSFont) -> CGFloat {
    ceil((string as NSString).size(withAttributes: [.font: font]).width)
}

@discardableResult
func label(_ string: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor,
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

func rounded(_ frame: NSRect, _ radius: CGFloat, _ color: NSColor, stroke: NSColor? = nil) {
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
        didSet {
            guard oldValue != cursorX else { return }
            if let oldValue { setNeedsDisplay(cursorRect(oldValue)) }
            if let cursorX { setNeedsDisplay(cursorRect(cursorX)) }
        }
    }
    var cursorOverText = false {
        didSet { if oldValue != cursorOverText, let cursorX { setNeedsDisplay(cursorRect(cursorX)) } }
    }

    private func cursorRect(_ x: CGFloat) -> NSRect {
        NSRect(x: x, y: 23, width: 10, height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Caret movements only touch the flat interior of the panel.
        if bounds.insetBy(dx: 27, dy: 2).contains(dirtyRect) {
            palette.background.setFill()
            dirtyRect.fill()
        } else {
            rounded(bounds.insetBy(dx: 0.5, dy: 0.5), 26, palette.background, stroke: palette.border)
        }
        if dirtyRect.intersects(NSRect(x: 14, y: 24, width: 28, height: 16)) {
            Pixel.draw(center: .init(x: 28, y: 32), scale: 2, color: palette.muted)
        }
        if let cursorX, dirtyRect.intersects(cursorRect(cursorX)) {
            palette.muted.withAlphaComponent(cursorOverText ? 0.65 : 1).setFill()
            cursorRect(cursorX).fill()
        }
    }
}

final class ResultList: Canvas {
    var exposesAllRows = false
    private var updateRows: (() -> Void)?

    func addHeader(_ title: String, y: CGFloat, width: CGFloat, height: CGFloat, palette: Palette) {
        let header = Header(frame: NSRect(x: 0, y: y, width: width, height: height))
        header.text = title
        header.palette = palette
        header.setAccessibilityElement(true)
        header.setAccessibilityRole(.staticText)
        header.setAccessibilityLabel(title)
        addSubview(header)
    }

    func observe(_ scroll: NSScrollView, update: @escaping () -> Void) {
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = self
        updateRows = update
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @objc private func scrolled() { updateRows?() }

    // Assistive clients need to navigate and activate offscreen results too.
    override func accessibilityChildren() -> [Any]? {
        if !exposesAllRows {
            exposesAllRows = true
            updateRows?()
        }
        return subviews.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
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
    var highlight: (radius: CGFloat, opacity: CGFloat)? { (9, 0.06) }
    var selected = false {
        didSet {
            if highlight != nil { needsDisplay = true }
            setAccessibilitySelected(selected)
        }
    }
    var hover = false {
        didSet { if highlight != nil && oldValue != hover { needsDisplay = true } }
    }
    private var onClick: ((Int) -> Void)?

    convenience init(_ handler: @escaping (Int) -> Void) {
        self.init(frame: .zero)
        isBordered = false
        focusRingType = .none
        target = self
        action = #selector(fire)
        onClick = handler
        // AppKit maintains an inVisibleRect area as the reused button moves or resizes.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override var acceptsFirstResponder: Bool { false }
    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func draw(_ dirtyRect: NSRect) {
        guard let highlight, selected || isHighlighted || hover else { return }
        let color = selected || isHighlighted ? palette.selection : palette.primary.withAlphaComponent(highlight.opacity)
        rounded(bounds, highlight.radius, color)
    }
    // A pending click or accessibility action can outlive a removed result.
    @objc private func fire() { if superview != nil { onClick?(tag) } }
}

extension NSImage {
    convenience init(rendering size: NSSize, draw: @escaping (NSRect) -> Void) {
        self.init(size: size, flipped: true) { rect in
            draw(rect)
            return true
        }
        cacheMode = .always
    }
}

final class Row: Control {
    private(set) var entry: Entry!
    override var highlight: (radius: CGFloat, opacity: CGFloat)? { number == nil ? (10, 0.055) : nil }

    // Creating a configured symbol for each marked result dominates redraw time.
    private static let darkPin = pin(Palette(dark: true))
    private static let lightPin = pin(Palette(dark: false))
    private static func pin(_ palette: Palette) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
            .applying(.init(paletteColors: [palette.muted]))
        return NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    private(set) var pinned = false
    private(set) var number: Int?
    var onContextMenu: ((Int, NSEvent) -> Void)?
    // Cache the small rendered icons and repeated category labels at the display scale.
    static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        return cache
    }()

    func configure(_ item: Entry, palette: Palette, pinned: Bool, selected: Bool, number: Int?) {
        if entry != item || self.pinned != pinned || self.number != number {
            entry = item
            title = item.name
            self.pinned = pinned
            self.number = number
            if let number {
                toolTip = item.name + "  ⌘\(number)"
                setAccessibilityLabel("\(item.name), pinned application, Command \(number)")
            } else {
                toolTip = nil
                let label = [item.name, item.detail, item.destination.category].joined(separator: " ")
                setAccessibilityLabel(pinned ? label + ", pinned" : label)
            }
            needsDisplay = true
        }
        if self.palette.dark != palette.dark { self.palette = palette }
        if self.selected != selected { self.selected = selected }
    }

    override func rightMouseDown(with event: NSEvent) { onContextMenu?(tag, event) }

    private func cachedImage(_ key: String, size: @autoclosure () -> NSSize,
                             draw: @escaping (NSRect) -> Void) -> NSImage {
        if let image = Self.images.object(forKey: key as NSString) { return image }
        let image = NSImage(rendering: size(), draw: draw)
        Self.images.setObject(image, forKey: key as NSString)
        return image
    }

    private func icon(size: CGFloat) -> NSImage {
        func scaled(_ key: String, _ load: @escaping @autoclosure () -> NSImage) -> NSImage {
            cachedImage(key, size: NSSize(width: size, height: size)) { rect in
                load().draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                            hints: [.interpolation: NSImageInterpolation.high.rawValue])
            }
        }
        switch entry.destination {
        case .application(let url):
            return scaled("\(size):" + url.path, NSWorkspace.shared.icon(forFile: url.path))
        case .folder:
            return scaled("folder", NSWorkspace.shared.icon(for: .folder))
        case .file(let url):
            // Do not retain file paths in the shared icon cache.
            let ext = url.pathExtension
            return scaled("file:" + ext, NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data))
        }
    }

    private var pinFrame: NSRect {
        NSRect(x: bounds.midX - 34, y: bounds.midY - 28, width: 56, height: 56)
    }

    func dragImage(in view: NSView) -> NSImageView {
        let image = NSImageView(frame: convert(pinFrame, to: view))
        image.image = icon(size: pinFrame.width)
        image.alphaValue = 0.9
        return image
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let y = bounds.midY
        let frame = number == nil ? NSRect(x: 6, y: y - 13, width: 26, height: 26) : pinFrame
        icon(size: frame.width).draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1,
                                     respectFlipped: true, hints: nil)
        if let number {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            label(String(number), frame.maxX + 3, frame.maxY - 11, font, palette.muted)
            return
        }
        let font = type(14)
        var right = bounds.maxX - 9
        switch entry.destination {
        case .file: break
        case .folder, .application:
            let category = entry.destination.category
            let key = category + (palette.dark ? ".dark" : ".light")
            let image = cachedImage(key, size: NSSize(width: width(category, font) + 1, height: bounds.height)) {
                [palette] rect in
                label(category, 0, rect.midY, font, palette.secondary)
            }
            right -= image.size.width - 1
            image.draw(in: NSRect(origin: NSPoint(x: right, y: 0), size: image.size), from: .zero,
                       operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            right -= 16
        }
        if pinned, let pin = palette.dark ? Self.darkPin : Self.lightPin {
            right -= pin.size.width
            pin.draw(in: NSRect(x: right, y: y - pin.size.height / 2, width: pin.size.width, height: pin.size.height))
            right -= 10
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

extension NSTextField {
    func setupSearch(size: CGFloat, delegate: NSTextFieldDelegate) {
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: size)
        cell?.usesSingleLineMode = true
        cell?.isScrollable = true
        isAutomaticTextCompletionEnabled = false
        self.delegate = delegate
    }

    func focusSearch(cursor: NSColor) {
        window?.makeFirstResponder(self)
        guard let editor = currentEditor() as? NSTextView else { return }
        editor.insertionPointColor = cursor
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
    }

    // Accessory panels have no Edit menu to dispatch these Command shortcuts.
    func edit(_ event: NSEvent) -> Bool {
        guard let editor = currentEditor() as? NSTextView else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a": editor.selectAll(nil)
        case "c": editor.copy(nil)
        case "v": editor.paste(nil)
        case "x": editor.cut(nil)
        case "z": editor.undoManager?.undo()
        default: return false
        }
        return true
    }
}

// Keep overlapping rows in place and reuse controls leaving either results viewport.
final class RowPool<Button: Control> {
    private(set) var buttons: [Int: Button] = [:]
    private(set) var displayed = 0..<0

    func update(in list: ResultList, count: Int, scrolling: Bool = false, frame: (Int) -> NSRect,
                make: () -> Button, configure: (Button, Int) -> Void) {
        var first = 0, end = count
        if !list.exposesAllRows, let bounds = list.superview?.bounds {
            while first < end {
                let mid = (first + end) / 2
                if frame(mid).maxY <= bounds.minY { first = mid + 1 }
                else { end = mid }
            }
            while end < count && frame(end).minY < bounds.maxY { end += 1 }
        }
        let range = first..<end
        if scrolling && range == displayed { return }
        var spare: [Button] = []
        for i in displayed.reversed() where !range.contains(i) {
            if let row = buttons.removeValue(forKey: i) { spare.append(row) }
        }
        for i in range {
            if scrolling && displayed.contains(i) { continue }
            let row = buttons[i] ?? spare.popLast() ?? make()
            if row.superview == nil { list.addSubview(row) }
            if row.tag != i { row.hover = false; row.tag = i }
            row.frame = frame(i)
            buttons[i] = row
            configure(row, i)
        }
        for row in spare { row.removeFromSuperview() }
        displayed = range
    }
}
