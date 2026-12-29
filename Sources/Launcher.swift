import AppKit
import ServiceManagement

enum Theme: String, CaseIterable {
    case system = "System", dark = "Dark", light = "Light"
}

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    var intercept: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .flagsChanged, .leftMouseDown, .leftMouseDragged, .leftMouseUp:
            if intercept?(event) == true { return }
        default: break
        }
        super.sendEvent(event)
    }
}

final class Launcher: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let surface = Surface(frame: NSRect(x: 0, y: 0, width: 750, height: 438))
    private let input = NSTextField(frame: NSRect(x: 52, y: 20, width: 675, height: 28))
    let panel: Panel
    private let scroll = NSScrollView(frame: NSRect(x: 8, y: 60, width: 734, height: 368))
    private let list = ResultList()
    private let fade = Fade(frame: NSRect(x: 8, y: 422, width: 734, height: 6))
    private var query = SearchQuery("")
    private var normalScope = Scope.all
    private var finderScope = Scope.all
    private var scope: Scope { query.finder ? finderScope : normalScope }
    private var theme = Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .dark
    private var rows: [(entry: Entry, frame: NSRect)] = []
    private let columns = 4
    private let gridGap: CGFloat = 6
    private var gridCount = 0
    private var pinPress: (source: Int, start: NSPoint, origin: NSPoint, image: NSImageView)?
    private var previewGap: Int?
    private var pendingNumber = 0
    private var buttons: [Int: Row] = [:]
    private var displayed = 0..<0
    private var layingOut = false
    private var index = 0
    private var current: Entry? { rows.indices.contains(index) ? rows[index].entry : nil }
    private var catalog = AppCatalog()
    private let pins: Pins
    private var files: [Entry] = []
    private var folder: FolderListing?
    private let search = FileSearch()
    private var busy = false
    private var failed = false
    private var trackingMenu = false
    var shortcut = ""
    var onShortcutChange: ((Int) -> Void)?
    var shortcutOptions: [String] = []
    var openApplication: (URL) -> Void = { url in
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            if let error { DispatchQueue.main.async { NSApp.presentError(error) } }
        }
    }

    init(pins: Pins = Pins()) {
        self.pins = pins
        panel = Panel(contentRect: surface.bounds, styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
        super.init()
        panel.title = "Turtle"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.contentView = surface
        panel.delegate = self
        panel.intercept = { [weak self] in self?.handle($0) ?? false }
        panel.isMovableByWindowBackground = true
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = .systemFont(ofSize: 20)
        input.cell?.usesSingleLineMode = true
        input.cell?.isScrollable = true
        input.isAutomaticTextCompletionEnabled = false
        input.setAccessibilityLabel("Search Turtle")
        input.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
            name: NSTextView.didChangeSelectionNotification, object: nil)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = list
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        list.showAll = { [weak self] in self?.updateButtons() }
        [input, scroll, fade].forEach { surface.addSubview($0) }
        configureTheme()
    }

    func setCatalog(_ results: AppCatalog) {
        let previous = catalog
        let appsChanged = previous.all != results.all
        guard appsChanged || previous.homeFolders != results.homeFolders else { return }
        catalog = results
        if appsChanged { Row.images.removeAllObjects() }
        guard panel.isVisible, query.directory == nil, scope != .files else { return }
        // A background rescan must not interrupt a drag or a pending multi-digit shortcut.
        if query.text.isEmpty && scope == .all,
           pins.applications(in: previous) == pins.applications(in: results) { return }
        render(preserving: !previous.all.isEmpty)
    }

    func toggle() {
        if panel.isVisible { hide() } else { show() }
    }

    func show() {
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            let x = frame.midX - panel.frame.width / 2
            let y = frame.maxY - panel.frame.height - max(0, frame.height - 438) * 0.32
            panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        }
        configureTheme()
        refresh()
        panel.makeKeyAndOrderFront(nil)
        focus()
    }

    private func focus() {
        panel.makeFirstResponder(input)
        updateCursor()
        if let editor = input.currentEditor() as? NSTextView {
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isContinuousSpellCheckingEnabled = false
            editor.isAutomaticTextCompletionEnabled = false
        }
    }

    func hide() {
        (input.currentEditor() as? NSTextView)?.undoManager?.removeAllActions()
        panel.orderOut(nil)
        search.cancel()
        files = []
        folder = nil
        input.stringValue = ""
        updateCursor()
        query = SearchQuery("")
        normalScope = .all
        finderScope = .all
        rows = []
        gridCount = 0
        endPinDrag()
        pendingNumber = 0
        displayed = 0..<0
        buttons = [:]
        list.subviews = []
        list.exposesAllRows = false
    }

    func windowDidResignKey(_ notification: Notification) {
        if !trackingMenu && panel.isVisible { hide() }
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    @objc private func selectionChanged(_ note: Notification) {
        guard let editor = note.object as? NSTextView, editor === input.currentEditor() else { return }
        // AppKit scrolls long queries into view after changing the selection.
        DispatchQueue.main.async { [weak self] in self?.updateCursor() }
    }

    private func updateCursor() {
        let start = input.frame.minX + 2
        guard let editor = input.currentEditor() as? NSTextView else {
            surface.cursorX = input.stringValue.isEmpty ? start : nil
            surface.cursorOverText = false
            return
        }
        let selection = editor.selectedRange()
        editor.insertionPointColor = editor.hasMarkedText() ? surface.palette.primary : .clear
        guard selection.length == 0, selection.location <= editor.string.utf16.count, !editor.hasMarkedText() else {
            surface.cursorX = nil
            return
        }
        surface.cursorOverText = selection.location < editor.string.utf16.count
        let rect = editor.firstRect(forCharacterRange: selection, actualRange: nil)
        let x = surface.convert(panel.convertFromScreen(rect), from: nil).minX
        surface.cursorX = editor.string.isEmpty ? start : min(input.frame.maxX, max(start, x.rounded()))
    }

    private func configureTheme() {
        panel.appearance = theme == .system ? nil : NSAppearance(named: theme == .dark ? .darkAqua : .aqua)
        let palette = Palette(dark: panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        [surface, fade].forEach { $0.palette = palette }
        input.textColor = palette.primary
        updateCursor()
    }

    func chooseTheme(_ choice: Theme, save: Bool = true) {
        theme = choice
        if save { UserDefaults.standard.set(theme.rawValue, forKey: "theme") }
        configureTheme()
        render(preserving: true)
    }

    private func toggleTheme() { chooseTheme(surface.palette.dark ? .light : .dark) }

    private func changeScope(_ choice: Scope) {
        if query.finder { finderScope = choice } else { normalScope = choice }
        refresh()
        focus()
    }

    private func refresh() {
        updateCursor()
        let next = SearchQuery(input.stringValue)
        // A pending directory read is independent of the term and filter. Its completion
        // uses the latest query, even if several keystrokes arrive before the first result.
        let reading = next.directory != nil && next.directory == query.directory && folder == nil && busy
        if next.directory != query.directory { folder = nil }
        query = next
        if !query.finder { finderScope = .all }
        let target = query.finder ? "Finder" : "Turtle"
        input.setAccessibilityLabel("Search " + target + ", " + scope.rawValue)
        if reading { return }
        search.cancel()
        files = []
        busy = query.shouldSearchFiles(in: scope)
        failed = false
        if let parts = query.directory {
            if let folder {
                showContents(folder)
            } else {
                render()
                search.browse(parts, candidates: pins.folders) { [weak self] listing in
                    guard let self else { return }
                    guard let listing else {
                        self.busy = false
                        self.failed = true
                        self.render()
                        return
                    }
                    self.folder = listing
                    self.showContents(listing)
                }
            }
            return
        }
        render()
        guard busy else { return }
        search.find(query.text, scope: scope) { [weak self] matches, ok in
            guard let self else { return }
            self.files = matches
            self.busy = false
            self.failed = !ok
            self.render(preserving: true)
        }
    }

    private func showContents(_ folder: FolderListing) {
        files = folder.entries
        busy = !query.term.isEmpty
        render()
        guard busy else { return }
        search.find(query.term, scope: scope, in: folder.url) { [weak self] hits, _ in
            guard let self else { return }
            // Direct children are already present, including items Spotlight hasn't indexed.
            let path = folder.url.path
            let nested = hits.filter { $0.destination.url.deletingLastPathComponent().path != path }
            self.busy = false
            if nested.isEmpty && !self.rows.isEmpty { return }
            self.files += nested
            self.render(preserving: true)
        }
    }

    private func render(preserving: Bool = false) {
        let old = preserving ? current : nil
        let offset = preserving ? scroll.contentView.bounds.origin.y : 0
        let groups = Search.sections(query: query, scope: scope, catalog: catalog, matches: files,
                                     pins: pins)
        layingOut = true
        rows.removeAll(keepingCapacity: true)
        gridCount = 0
        endPinDrag()
        for view in list.subviews where !(view is Row) { view.removeFromSuperview() }
        var y: CGFloat = 0
        let w = scroll.bounds.width
        let home = query.text.isEmpty && scope == .all
        for group in groups {
            if home, let first = group.entries.first, case .application = first.destination {
                gridCount = group.entries.count
                let gap = gridGap, height: CGFloat = 70
                let width = floor((w - CGFloat(columns + 1) * gap) / CGFloat(columns))
                let inset = (w - CGFloat(columns) * (width + gap) + gap) / 2
                for (i, entry) in group.entries.enumerated() {
                    let x = inset + CGFloat(i % columns) * (width + gap)
                    let top = CGFloat(i / columns) * (height + gap)
                    rows.append((entry, NSRect(x: x, y: top, width: width, height: height)))
                    y = top + height
                }
                continue
            }
            let height: CGFloat = rows.isEmpty ? 28 : 32
            let header = Header(frame: NSRect(x: 0, y: y, width: w, height: height))
            header.text = group.title
            header.palette = surface.palette
            header.setAccessibilityElement(true)
            header.setAccessibilityRole(.staticText)
            header.setAccessibilityLabel(group.title)
            list.addSubview(header)
            y += height
            for entry in group.entries {
                rows.append((entry, NSRect(x: 0, y: y, width: w, height: 38)))
                y += 38
            }
        }
        let searchOnly = home && !query.finder && rows.isEmpty
        // Grow down from the search field so typing never moves the caret on screen.
        let height: CGFloat = searchOnly ? 0 : (home ? min(368, max(44, y + 6)) : 368)
        if height != scroll.frame.height {
            var frame = panel.frame
            frame.origin.y += frame.height - (height + 70)
            frame.size.height = height + 70
            panel.setFrame(frame, display: false)
            scroll.frame.size.height = height
            fade.frame.origin.y = scroll.frame.maxY - fade.frame.height
        }
        fade.isHidden = y <= height
        if rows.isEmpty && !searchOnly {
            let empty = EmptyState(frame: NSRect(x: 0, y: 0, width: w, height: home ? 38 : 336))
            empty.palette = surface.palette
            if query.finder && query.text.isEmpty {
                empty.message = "Type a file or folder name to search Finder."
            } else if busy { empty.message = "Searching…" }
            else if failed { empty.message = query.directory == nil ? "Spotlight search is unavailable" : "Folder not found or unavailable" }
            else if query.directory != nil && query.term.isEmpty && scope == .all {
                empty.message = "No visible items in this folder"
            }
            else if (scope == .files || scope == .folders) && !query.shouldSearchFiles(in: scope) {
                empty.message = "Type at least two characters to find " + scope.rawValue.lowercased()
            } else { empty.message = scope == .all ? "No matching results" : "No matching " + scope.rawValue.lowercased() }
            empty.setAccessibilityElement(true)
            empty.setAccessibilityRole(.staticText)
            empty.setAccessibilityValue(empty.message)
            list.addSubview(empty)
        }
        list.frame = NSRect(x: 0, y: 0, width: w, height: max(scroll.bounds.height, y + 6))
        list.scroll(NSPoint(x: 0, y: min(offset, list.bounds.height - scroll.bounds.height)))
        let previous = old.flatMap { entry in rows.firstIndex { $0.entry == entry } }
        let fallback = preserving ? max(0, min(index, rows.count - 1)) : 0
        select(previous ?? fallback, reveal: previous == nil)
        layingOut = false
        updateButtons()
    }

    @objc private func scrolled() {
        if !layingOut { updateButtons(scrolling: true) }
    }

    private func endPinDrag() {
        pinPress?.image.removeFromSuperview()
        pinPress = nil
        previewGap = nil
    }

    // Track on the panel so the gesture survives scrolling and button reuse.
    private func trackPin(_ event: NSEvent) -> Bool {
        guard gridCount > 0 else { return false }
        let point = surface.convert(event.locationInWindow, from: nil)
        if event.type == .leftMouseDown {
            guard !event.modifierFlags.contains(.control), scroll.frame.contains(point) else { return false }
            let location = list.convert(point, from: surface)
            guard let row = buttons.values.first(where: { $0.number != nil && $0.frame.contains(location) }) else { return false }
            pendingNumber = 0
            let image = row.dragImage(in: surface)
            pinPress = (row.tag, point, image.frame.origin, image)
            return true
        }
        guard let press = pinPress else { return false }
        let dx = point.x - press.start.x, dy = point.y - press.start.y
        let drop = event.type == .leftMouseUp
        if press.image.superview == nil && hypot(dx, dy) < 4 {
            if drop {
                endPinDrag()
                guard rows[press.source].frame.contains(list.convert(point, from: surface)) else { return true }
                select(press.source)
                performDefault()
            }
            return true
        }
        if !drop {
            if press.image.superview == nil { surface.addSubview(press.image) }
            press.image.setFrameOrigin(NSPoint(x: press.origin.x + dx, y: press.origin.y + dy))
            list.autoscroll(with: event)
        }
        let location = list.convert(point, from: surface)
        guard scroll.frame.contains(point), location.y >= 0, location.y <= rows[gridCount - 1].frame.maxY else {
            previewPin(at: nil)
            if drop { endPinDrag() }
            return true
        }
        // Positions stay fixed while the preview moves. Only a drop updates the store.
        let first = rows[0].frame
        let column = max(0, min(columns - 1, Int((location.x - first.minX + gridGap / 2) / (first.width + gridGap))))
        let line = Int((location.y + gridGap / 2) / (first.height + gridGap))
        let target = min(gridCount - 1, line * columns + column)
        if drop {
            pins.moveApplication(rows[press.source].entry, to: rows[target].entry)
            select(press.source, reveal: false)
            render(preserving: true)
        } else {
            previewPin(at: target)
        }
        return true
    }

    private func previewPin(at target: Int?) {
        guard let source = pinPress?.source, previewGap != target else { return }
        let old = previewGap ?? source, next = target ?? source
        previewGap = target
        // Only slots crossed since the last pointer event change.
        let changed = min(old, next)..<(max(old, next) + 1)
        for position in changed.clamped(to: displayed) {
            if let row = buttons[position] { configure(row, at: position) }
        }
    }

    private func configure(_ row: Row, at position: Int) {
        var item = position
        if let source = pinPress?.source, let gap = previewGap {
            if position == gap { item = source }
            else if source <= position && position < gap { item += 1 }
            else if gap < position && position <= source { item -= 1 }
        }
        row.isHidden = previewGap == position
        let entry = rows[item].entry
        let inGrid = position < gridCount
        row.configure(entry, palette: surface.palette, pinned: inGrid || pins.contains(entry),
                      selected: position == index, number: inGrid ? position + 1 : nil)
    }

    private func makeButton() -> Row {
        let row = Row { [weak self] position in
            self?.select(position)
            self?.performDefault()
        }
        row.onContextMenu = { [weak self] position, event in
            self?.select(position)
            self?.showActions(event)
        }
        list.addSubview(row)
        return row
    }

    private func visibleRange() -> Range<Int> {
        if list.exposesAllRows { return rows.indices }
        let bounds = scroll.contentView.bounds
        var first = 0, end = rows.count
        while first < end {
            let mid = (first + end) / 2
            if rows[mid].frame.maxY <= bounds.minY { first = mid + 1 }
            else { end = mid }
        }
        while end < rows.count && rows[end].frame.minY < bounds.maxY { end += 1 }
        return first..<end
    }

    // Keep overlapping rows in place and recycle only the buttons leaving the viewport.
    private func updateButtons(scrolling: Bool = false) {
        let range = visibleRange()
        if scrolling && range == displayed { return }
        var spare: [Row] = []
        for i in displayed.reversed() where !range.contains(i) {
            if let row = buttons.removeValue(forKey: i) { spare.append(row) }
        }
        for i in range {
            if scrolling && displayed.contains(i) { continue }
            let row = buttons[i] ?? spare.popLast() ?? makeButton()
            if row.tag != i { row.hover = false }
            row.tag = i
            row.frame = rows[i].frame
            buttons[i] = row
            configure(row, at: i)
        }
        for row in spare { row.removeFromSuperview() }
        displayed = range
    }

    private func select(_ position: Int, reveal: Bool = true) {
        pendingNumber = 0
        if !layingOut && index != position { buttons[index]?.selected = false }
        index = position
        if reveal, rows.indices.contains(index) {
            var target = rows[index].frame
            if index == 0 { target.origin.y = 0; target.size.height += rows[index].frame.minY }
            target.size.height += 6
            list.scrollToVisible(target)
        }
        if !layingOut, let row = buttons[index], !row.selected { row.selected = true }
    }

    private func completeFolder(_ url: URL) {
        // Use the selected path so equally named folders stay distinct.
        let path = url.pathComponents.dropFirst(Search.home.pathComponents.count).joined(separator: "/")
        let prefix = query.directory?.first == "~" ? "\"~/" : "\""
        let value = prefix + path + "/"
        finderScope = .all
        if let editor = input.currentEditor() as? NSTextView {
            editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        } else {
            input.stringValue = value
            refresh()
            focus()
        }
        input.currentEditor()?.selectedRange = NSRange(location: value.utf16.count, length: 0)
    }

    private func handle(_ event: NSEvent) -> Bool {
        if event.type != .keyDown && event.type != .flagsChanged { return trackPin(event) }
        if pinPress != nil && event.type == .keyDown {
            if event.keyCode == 53 {
                previewPin(at: nil)
                endPinDrag()
            }
            return true
        }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.type == .flagsChanged {
            if pendingNumber > 0 && flags.isEmpty { performDefault() }
            if flags != .command { pendingNumber = 0 }
            return false
        }
        if (input.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
        if gridCount > 0, flags == .command, let key = event.charactersIgnoringModifiers,
           key.count == 1, let digit = Int(key) {
            guard !event.isARepeat else { return true }
            let number = pendingNumber * 10 + digit
            pendingNumber = 0
            guard (1...gridCount).contains(number) else { return true }
            select(number - 1)
            // Wait for another digit only when this number is also a prefix, e.g. 1 and 12.
            if number <= gridCount / 10 { pendingNumber = number }
            else { performDefault() }
            return true
        }
        pendingNumber = 0
        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "k": showActions()
            case "p":
                if !event.isARepeat, let current { togglePin(current) }
            case ",": showSettings()
            case "t": toggleTheme()
            case "r": reveal()
            case "q": NSApp.terminate(nil)
            case "a": input.currentEditor()?.selectAll(nil)
            case "c": input.currentEditor()?.copy(nil)
            case "v": input.currentEditor()?.paste(nil)
            case "x": input.currentEditor()?.cut(nil)
            case "z": input.currentEditor()?.undoManager?.undo()
            default: return false
            }
            return true
        }
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "c" {
            copyPath()
            return true
        }
        if event.keyCode == 48, flags == [] || flags == .shift {
            if flags.isEmpty, case .folder(let url) = current?.destination {
                completeFolder(url)
            } else {
                changeScope(scope.next(backward: flags == .shift, finder: query.finder))
            }
            return true
        }
        if query.finder, event.characters == "/", !query.term.isEmpty,
           let current, case .folder(let url) = current.destination,
           let editor = input.currentEditor() as? NSTextView,
           editor.selectedRange() == NSRange(location: editor.string.utf16.count, length: 0) {
            completeFolder(url)
            return true
        }
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 53: hide()
        case 36, 76: performDefault()
        case 123, 124:
            guard index < gridCount else { return false }
            select((index + (event.keyCode == 124 ? 1 : -1) + gridCount) % gridCount)
        case 125, 126:
            moveVertically(down: event.keyCode == 125)
        default: return false
        }
        return true
    }

    private func moveVertically(down: Bool) {
        guard !rows.isEmpty else { return }
        if index >= gridCount {
            select((index + (down ? 1 : -1) + rows.count) % rows.count)
            return
        }
        let column = index % columns
        let lastRow = (gridCount - 1) / columns
        let nextRow = index / columns + (down ? 1 : -1)
        if rows.count > gridCount && (nextRow < 0 || nextRow > lastRow) {
            select(down ? gridCount : rows.count - 1)
        } else {
            let row = (nextRow + lastRow + 1) % (lastRow + 1)
            select(min(row * columns + column, gridCount - 1))
        }
    }

    private func performDefault() {
        guard let entry = current else { return }
        switch entry.destination {
        case .application(let url):
            hide()
            openApplication(url)
        case .folder(let url):
            guard FileSearch.isPlainFolder(url) else { reveal(); return }
            hide()
            if !NSWorkspace.shared.open(url) { NSSound.beep() }
        case .file: reveal()
        }
    }

    private func reveal() {
        guard let url = current?.destination.url else { return }
        hide()
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func copyPath() {
        guard let url = current?.destination.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
        hide()
    }

    private func pop(_ menu: NSMenu, event: NSEvent? = nil) {
        trackingMenu = true
        if let event { NSMenu.popUpContextMenu(menu, with: event, for: surface) }
        else { menu.popUp(positioning: nil, at: NSPoint(x: input.frame.minX, y: input.frame.maxY + 6), in: surface) }
        trackingMenu = false
        if panel.isVisible { panel.makeKey(); focus() }
    }

    private func togglePin(_ entry: Entry) {
        pins.toggle(entry)
        render(preserving: true)
    }

    private func showActions(_ event: NSEvent? = nil) {
        pop(actionsMenu(), event: event)
    }

    func actionsMenu() -> NSMenu {
        let menu = NSMenu()
        if let entry = current {
            menu.add(entry.destination.action, key: "\r", flags: []) { [weak self] in self?.performDefault() }
            switch entry.destination {
            case .application, .folder:
                let pinAction = pins.contains(entry) ? "Unpin" : "Pin"
                menu.add(pinAction + " " + entry.destination.category, key: "p") { [weak self] in
                    self?.togglePin(entry)
                }
                menu.add("Show in Finder", key: "r") { [weak self] in self?.reveal() }
            case .file: break
            }
            menu.add("Copy Path", key: "c", flags: [.command, .shift]) { [weak self] in self?.copyPath() }
            menu.addItem(.separator())
        }
        menu.add("Toggle Appearance", key: "t") { [weak self] in self?.toggleTheme() }
        menu.add("Settings…", key: ",") { [weak self] in self?.showSettings() }
        return menu
    }

    func showSettings() {
        pop(settingsMenu())
    }

    func settingsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: "Appearance"))
        for option in Theme.allCases {
            menu.add(option.rawValue, checked: option == theme) { [weak self] in self?.chooseTheme(option) }
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Global Shortcut"))
        for (i, title) in shortcutOptions.enumerated() {
            menu.add(title, checked: title == shortcut) { [weak self] in self?.onShortcutChange?(i) }
        }
        menu.addItem(.separator())
        let service = SMAppService.mainApp
        let title = service.status == .requiresApproval ? "Approve Start at Login…" : "Start at Login"
        menu.add(title, checked: service.status == .enabled) {
            do {
                switch service.status {
                case .enabled: try service.unregister()
                case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
                default:
                    try service.register()
                    if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                }
            } catch {
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                else { NSApp.presentError(error) }
            }
        }
        menu.add("Quit Turtle", key: "q") { NSApp.terminate(nil) }
        return menu
    }
}

private final class MenuAction: NSMenuItem {
    var handler: (() -> Void)?
    @objc func run() { handler?() }
}

extension NSMenu {
    func add(_ title: String, checked: Bool = false, key: String = "",
             flags: NSEvent.ModifierFlags = .command, handler: @escaping () -> Void) {
        let item = MenuAction(title: title, action: #selector(MenuAction.run), keyEquivalent: key)
        item.target = item
        item.handler = handler
        item.keyEquivalentModifierMask = flags
        item.state = checked ? .on : .off
        addItem(item)
    }
}
