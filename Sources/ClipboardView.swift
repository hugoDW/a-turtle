import AppKit

private extension OperationQueue {
    func decode(_ data: Data, pixels: Int, then: @escaping (NSImage) -> Void) {
        addOperation {
            guard let cg = Clip.preview(data, pixels: pixels) else { return }
            DispatchQueue.main.async { then(NSImage(cgImage: cg, size: .zero)) }
        }
    }
}

private final class ClipRow: Control {
    var clip: Clip!

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let icon = NSRect(x: 9, y: 7, width: 21, height: 21)
        if let color = clip.color {
            rounded(icon, 5, color, stroke: palette.primary.withAlphaComponent(0.45))
        } else if let image = clip.thumbnail ?? image {
            let size = clip.thumbnail == nil ? image.size : icon.size
            let origin = NSPoint(x: icon.midX - size.width / 2, y: icon.midY - size.height / 2)
            image.draw(in: NSRect(origin: origin, size: size), from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: nil)
        }
        label(clip.title, 41, bounds.midY, type(13, .regular), palette.primary, limit: bounds.width - 53)
    }
}

final class ClipboardView: Canvas, NSTextFieldDelegate {
    private let history: ClipboardHistory
    private let input = NSTextField(frame: NSRect(x: 48, y: 19, width: 534, height: 27))
    private let scroll = NSScrollView(frame: NSRect(x: 9, y: 61, width: 276, height: 330))
    private let list = ResultList()
    private let textScroll = NSTextView.scrollableTextView()
    private let rows = RowPool<ClipRow>()
    private var selected = 0
    private var clips: [Clip] = []
    private var frames: [NSRect] = []
    private var symbols: [ClipKind: NSImage] = [:]
    private var current: Clip?
    private var previewDate: Date?
    private var filter: ClipKind?
    private var preview: NSImage?
    private var details: [(String, String)] = []
    private let images = OperationQueue()
    private let thumbnails = OperationQueue()
    private let filterButton = NSButton(title: "All Types  ⌄", target: nil, action: #selector(filters))
    private let enableButton = NSButton(title: "Enable Clipboard History", target: nil, action: #selector(enable))
    var back: (() -> Void)?
    var copied: (() -> Void)?
    var menuPopup: ((NSMenu, NSPoint) -> Void)?

    init(history: ClipboardHistory, palette: Palette, direct: Bool) {
        self.history = history
        super.init(frame: NSRect(x: 0, y: 0, width: 750, height: 404))
        self.palette = palette
        images.maxConcurrentOperationCount = 1
        images.qualityOfService = .userInitiated
        thumbnails.maxConcurrentOperationCount = 1
        thumbnails.qualityOfService = .utility
        input.setupSearch(size: 18, delegate: self)
        input.textColor = palette.primary
        input.placeholderString = "Filter clipboard history…"
        input.setAccessibilityLabel("Filter clipboard history")
        addSubview(input)
        list.observe(scroll) { [weak self] in self?.updateRows(scrolling: true) }
        addSubview(scroll)
        textScroll.frame = NSRect(x: 313, y: 83, width: 412, height: 174)
        textScroll.drawsBackground = false
        textScroll.borderType = .noBorder
        let text = textScroll.documentView as! NSTextView
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = false
        text.font = type(14, .regular)
        text.textColor = palette.primary
        text.setAccessibilityLabel("Clipboard preview")
        addSubview(textScroll)
        let backButton = NSButton(title: "", target: self, action: #selector(goBack))
        backButton.image = NSImage(systemSymbolName: direct ? "xmark" : "chevron.left",
                                   accessibilityDescription: direct ? "Close Clipboard History" : "Back to Turtle")
        backButton.frame = NSRect(x: 10, y: 14, width: 34, height: 34)
        filterButton.frame = NSRect(x: 605, y: 15, width: 127, height: 31)
        enableButton.frame = NSRect(x: 276, y: 261, width: 198, height: 34)
        for button in [backButton, filterButton, enableButton] {
            button.isBordered = false
            button.font = type(12)
            button.target = self
            button.focusRingType = .none
            addSubview(button)
        }
        history.onChange = { [weak self] in self?.reload(preserve: true) }
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    func focus() {
        if history.enabled { input.focusSearch(cursor: palette.primary) }
        else { window?.makeFirstResponder(enableButton) }
    }

    func close() {
        history.onChange = nil
        thumbnails.cancelAllOperations()
        images.cancelAllOperations()
        (input.currentEditor() as? NSTextView)?.undoManager?.removeAllActions()
    }

    func controlTextDidChange(_ obj: Notification) { reload() }

    private func reload(preserve: Bool = false) {
        let old = preserve && selected > 0 ? current : nil
        let term = Search.normalized(input.stringValue)
        clips = history.items.filter { (filter == nil || $0.kind == filter) && $0.matches(term) }
        let calendar = Calendar.current
        var dayStart = Date.distantFuture
        var y: CGFloat = 0
        for header in list.subviews where header is Header { header.removeFromSuperview() }
        frames = clips.map { clip in
            // History is newest first. Calculate calendar boundaries once per group.
            if clip.date < dayStart {
                dayStart = calendar.startOfDay(for: clip.date)
                let title = calendar.isDateInToday(clip.date) ? "Today" :
                    calendar.isDateInYesterday(clip.date) ? "Yesterday" : clip.date.formatted(date: .abbreviated, time: .omitted)
                list.addHeader(title, y: y, width: 270, height: 27, palette: palette)
                y += 27
            }
            defer { y += 36 }
            return NSRect(x: 0, y: y, width: 272, height: 35)
        }
        list.frame.size = NSSize(width: scroll.bounds.width, height: max(scroll.bounds.height, y))
        input.isHidden = !history.enabled
        filterButton.isHidden = !history.enabled
        enableButton.isHidden = history.enabled
        scroll.isHidden = clips.isEmpty
        select(clips.firstIndex { $0 === old } ?? (preserve ? min(selected, max(0, clips.count - 1)) : 0))
    }

    private func updateRows(scrolling: Bool = false) {
        rows.update(in: list, count: clips.count, scrolling: scrolling, frame: { frames[$0] }, make: {
            let row = ClipRow { [weak self] index in
                self?.select(index)
                if NSApp.currentEvent?.clickCount == 2 { self?.copyEntry() }
                self?.focus()
            }
            row.palette = palette
            return row
        }, configure: { row, i in
            let clip = clips[i]
            if row.selected != (selected == i) { row.selected = selected == i }
            guard row.clip !== clip else { return }
            row.clip = clip
            row.setAccessibilityLabel("\(clip.kind.rawValue), \(clip.title)")
            if symbols[clip.kind] == nil, clip.color == nil {
                let style = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
                    .applying(.init(paletteColors: [palette.secondary]))
                if let symbol = NSImage(systemSymbolName: clip.kind.symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(style) {
                    // Reuse the rendered glyph at the current display scale across all matching rows.
                    symbols[clip.kind] = NSImage(rendering: symbol.size) { rect in
                        symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    }
                }
            }
            row.image = symbols[clip.kind]
            row.needsDisplay = true
            if case .image(let data, _) = clip.content, clip.thumbnail == nil {
                thumbnails.decode(data, pixels: 48) { [weak row, weak clip] image in
                    clip?.thumbnail = image
                    row?.needsDisplay = true
                }
            }
        })
    }

    private func select(_ i: Int) {
        selected = i
        if i == 0 { list.scroll(.zero) } else { list.scrollToVisible(frames[i]) }
        updateRows()
        let next = clips.indices.contains(i) ? clips[i] : nil
        if let next, next === current, previewDate == next.date { return }
        current = next
        previewDate = next?.date
        images.cancelAllOperations()
        preview = nil
        let text = textScroll.documentView as! NSTextView
        needsDisplay = true
        guard let clip = current else {
            text.string = ""
            textScroll.isHidden = true
            details = []
            setAccessibilityHelp(nil)
            return
        }
        let copied = clip.date.formatted(date: .abbreviated, time: .shortened)
        details = [("Source", clip.source), ("Type", clip.kind.rawValue), ("Copied", copied)]
        setAccessibilityHelp(details.map { "\($0.0) \($0.1)" }.joined(separator: ", "))
        switch clip.content {
        case .image(let data, _):
            text.string = ""
            images.decode(data, pixels: 820) { [weak self, weak clip] image in
                guard let self, let clip, self.current === clip else { return }
                self.preview = image
                self.needsDisplay = true
            }
        case .files(let urls):
            text.string = urls.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n")
        case .text(let value):
            text.string = clip.color == nil ? value : ""
        }
        textScroll.isHidden = text.string.isEmpty
        if !textScroll.isHidden { text.scrollToBeginningOfDocument(nil) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = palette
        rounded(bounds.insetBy(dx: 0.5, dy: 0.5), 26, p.background, stroke: p.border)
        let line = p.primary.withAlphaComponent(0.12)
        line.setFill()
        NSRect(x: 14, y: 59, width: 722, height: 1).fill()
        func centered(_ string: String, _ y: CGFloat, _ font: NSFont, _ color: NSColor) {
            let width = (string as NSString).size(withAttributes: [.font: font]).width
            label(string, (bounds.width - width) / 2, y, font, color)
        }
        if !history.enabled {
            label("Clipboard History", 49, 30, type(17, .medium), p.primary)
            centered("Find things you copied earlier", 163, type(19, .semibold), p.primary)
            centered("Keep up to 100 recent copies in memory until Turtle quits.", 199, type(14, .regular), p.secondary)
            centered("Private text can be saved if its app doesn’t mark it as sensitive.", 222, type(14, .regular), p.secondary)
            rounded(enableButton.frame, 10, p.selection, stroke: p.border)
            return
        }
        guard let clip = current else {
            let message = switch (history.accessDenied, history.items.isEmpty) {
            case (true, _): ("Clipboard access is off", "Allow Turtle to read the clipboard in System Settings.")
            case (_, true): ("Clipboard history is on", "Copy text, an image, or files to see them here.")
            default: ("No matching entries", "Try another search or change the type filter.")
            }
            centered(message.0, 203, type(18, .semibold), p.primary)
            centered(message.1, 235, type(14, .regular), p.secondary)
            return
        }
        line.setFill()
        NSRect(x: 289, y: 60, width: 1, height: 331).fill()
        if let color = clip.color {
            let card = NSRect(x: 426, y: 84, width: 186, height: 160)
            rounded(card, 13, .white, stroke: p.border)
            rounded(NSRect(x: 430, y: 88, width: 178, height: 118), 10, color)
            label(clip.title, 437, 225, type(13, .medium), .black)
        } else if let image = preview {
            let scale = min(405 / image.size.width, 175 / image.size.height)
            let w = image.size.width * scale, h = image.size.height * scale
            image.draw(in: NSRect(x: 519 - w / 2, y: 166 - h / 2, width: w, height: h),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        label("Information", 310, 276, type(11.5, .semibold), p.muted)
        for (i, pair) in details.enumerated() {
            let y = CGFloat(301 + i * 31)
            if i != 1 { rounded(NSRect(x: 301, y: y - 15, width: 436, height: 30), 7, p.primary.withAlphaComponent(0.055)) }
            label(pair.0, 310, y, type(12, .regular), p.secondary)
            let font = type(12, .regular)
            let width = min(294, ceil((pair.1 as NSString).size(withAttributes: [.font: font]).width))
            if i == 0, let icon = clip.sourceIcon {
                icon.draw(in: NSRect(x: 706 - width, y: y - 8, width: 16, height: 16), from: .zero,
                          operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            label(pair.1, 727 - width, y, font, p.primary, limit: width + 1)
        }
    }

    @objc private func goBack() { back?() }
    @objc private func enable() { history.setEnabled(true); focus() }
    private func copyEntry() {
        guard let current else { return }
        if history.copy(current) { copied?() } else { NSSound.beep() }
    }

    @objc private func filters() {
        let menu = NSMenu()
        for option in [nil] + ClipKind.allCases.map(Optional.some) {
            let name = option?.filter ?? "All Types"
            menu.add(name, checked: option == filter) { [weak self] in
                self?.filter = option
                self?.filterButton.title = name + "  ⌄"
                self?.reload()
            }
        }
        menuPopup?(menu, NSPoint(x: filterButton.frame.minX, y: filterButton.frame.maxY))
    }

    private func actions() {
        let menu = NSMenu()
        if let current {
            menu.add("Copy to Clipboard", key: "\r", flags: []) { [weak self] in self?.copyEntry() }
            menu.add("Delete Entry", key: "\u{8}") { [weak self] in self?.history.remove(current) }
            menu.addItem(.separator())
        }
        if !history.items.isEmpty {
            menu.add("Clear History…") { [weak self] in self?.confirmClear(disable: false) }
        }
        menu.add("Disable Clipboard History…") { [weak self] in self?.confirmClear(disable: true) }
        menuPopup?(menu, NSPoint(x: 514, y: bounds.maxY - 14))
    }

    private func confirmClear(disable: Bool) {
        let alert = NSAlert()
        alert.messageText = disable ? "Disable clipboard history and clear all entries?" : "Clear all clipboard history?"
        alert.informativeText = "Your current system clipboard will stay unchanged."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: disable ? "Disable and Clear" : "Clear History")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        filter = nil
        filterButton.title = "All Types  ⌄"
        input.stringValue = ""
        if disable { history.setEnabled(false) } else { history.clear() }
    }

    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, (input.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.keyCode
        switch (flags, key) {
        case ([], 53): goBack()
        case ([], 36), ([], 76): if history.enabled { copyEntry() } else { enable() }
        case ([], 125), ([], 126):
            if !clips.isEmpty { select((selected + (key == 125 ? 1 : -1) + clips.count) % clips.count) }
        case (.command, 51): if let current { history.remove(current) }
        case (.command, 36), (.command, 76): copyEntry()
        case (.command, _) where history.enabled:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "k": actions()
            case "p": filters()
            default: return input.edit(event)
            }
        default: return false
        }
        return true
    }
}
