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
    private var commandHeld = false
    private var pinDelay: DispatchWorkItem? {
        willSet { pinDelay?.cancel() }
    }
    private var onHome: Bool { query.text.isEmpty && !query.finder && scope == .all }
    private var pinPress: (source: Int, start: NSPoint, origin: NSPoint, image: NSImageView)?
    private var previewGap: Int?
    private var pendingNumber = 0
    private var pinnedApps: [Entry] { pins.applications(in: catalog) }
    private var pool = RowPool<Row>()
    private var layingOut = false
    private var index = 0
    private var current: Entry? { rows.indices.contains(index) ? rows[index].entry : nil }
    private(set) var catalog = AppCatalog()
    private let pins: Pins
    private let clipboard: ClipboardHistory
    private var clipboardView: ClipboardView?
    private var files: [Entry] = []
    private var folder: FolderListing?
    private let search = FileSearch()
    private var busy = false
    private var failed = false
    private var trackingMenu = false
    var shortcut = ""
    var onShortcutChange: ((Int) -> Void)?
    var shortcutOptions: [String] = []
    var showInFinder: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var openApplication: (URL) -> Void = { url in
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            if let error { DispatchQueue.main.async { NSApp.presentError(error) } }
        }
    }

    init(pins: Pins = Pins(), clipboard: ClipboardHistory = ClipboardHistory()) {
        self.clipboard = clipboard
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
        input.setupSearch(size: 20, delegate: self)
        input.setAccessibilityLabel("Search Turtle")
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
            name: NSTextView.didChangeSelectionNotification, object: nil)
        list.observe(scroll) { [weak self] in
            if let self, !self.layingOut { self.updateButtons(scrolling: true) }
        }
        [input, scroll, fade].forEach { surface.addSubview($0) }
        configureTheme()
    }

    func setCatalog(_ results: AppCatalog) {
        let previous = catalog
        let appsChanged = previous.all != results.all
        catalog = results
        guard appsChanged || previous.homeFolders != results.homeFolders else { return }
        if appsChanged { Row.images.removeAllObjects() }
        guard panel.isVisible, clipboardView == nil, query.directory == nil, scope != .files else { return }
        // A background rescan must not interrupt a drag or a pending multi-digit shortcut.
        if query.text.isEmpty && scope == .all,
           pins.applications(in: previous) == pins.applications(in: results) { return }
        render(preserving: !previous.all.isEmpty)
    }

    func show(fromCommandSpace: Bool = false) {
        if let clipboardView {
            panel.makeKeyAndOrderFront(nil)
            return clipboardView.focus()
        }
        pinDelay = nil
        commandHeld = NSEvent.modifierFlags.contains(.command)
        if fromCommandSpace {
            // Suppress the opening chord without delaying input or subsequent Command presses.
            let delay = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pinDelay = nil
                if self.commandHeld { self.refreshPins() }
            }
            pinDelay = delay
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: delay)
        }
        positionPanel()
        configureTheme()
        refresh()
        panel.makeKeyAndOrderFront(nil)
        focus()
        // Command may have been released while the panel was becoming key.
        setCommandHeld(NSEvent.modifierFlags.contains(.command))
    }

    private func positionPanel() {
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            let x = frame.midX - panel.frame.width / 2
            let y = frame.maxY - panel.frame.height - max(0, frame.height - 438) * 0.32
            panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        }
    }

    private func setCommandHeld(_ held: Bool) {
        guard commandHeld != held else { return }
        commandHeld = held
        if pinDelay == nil { refreshPins() }
    }

    private func refreshPins() {
        guard onHome, gridCount > 0 || !pinnedApps.isEmpty else { return }
        let number = pendingNumber
        render(preserving: true)
        pendingNumber = number
    }

    private func focus() {
        input.focusSearch(cursor: .clear)
        updateCursor()
    }

    func hide() {
        pinDelay = nil
        commandHeld = false
        (input.currentEditor() as? NSTextView)?.undoManager?.removeAllActions()
        panel.orderOut(nil)
        if clipboardView != nil { leaveClipboard() }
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
        pool = RowPool()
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
        input.setAccessibilityLabel("Search \(target), \(scope.rawValue)")
        if reading { return }
        search.cancel()
        busy = query.shouldSearchFiles(in: scope)
        failed = false
        if let parts = query.directory, folder == nil {
            files = []
            render()
            search.browse(parts, candidates: pins.folders) { [weak self] listing in
                guard let self else { return }
                self.folder = listing
                self.failed = listing == nil
                self.searchContents()
            }
        } else { searchContents() }
    }

    private func searchContents() {
        files = folder?.entries ?? []
        if query.directory != nil { busy = !failed && !query.term.isEmpty }
        render()
        guard busy else { return }
        search.find(query.term, scope: scope, in: folder?.url ?? Search.home) { [weak self] hits, ok in
            guard let self else { return }
            self.busy = false
            self.failed = !ok && self.folder == nil
            // Direct children are already present, including items Spotlight hasn't indexed.
            let path = self.folder?.url.path
            let extra = path == nil ? hits : hits.filter { $0.destination.url.deletingLastPathComponent().path != path }
            guard !extra.isEmpty || self.rows.isEmpty else { return }
            self.files += extra
            self.render(preserving: true)
        }
    }

    private func render(preserving: Bool = false) {
        guard clipboardView == nil else { return }
        let old = preserving ? current : nil
        let offset = preserving ? scroll.contentView.bounds.origin.y : 0
        let groups = Search.sections(query: query, scope: scope, catalog: catalog, matches: files,
                                     pins: pins, showPinnedApps: commandHeld && pinDelay == nil)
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
            list.addHeader(group.title, y: y, width: w, height: height, palette: surface.palette)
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
            resizePanel(to: height + 70)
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
            guard let row = pool.buttons.values.first(where: { $0.number != nil && $0.frame.contains(location) }) else { return false }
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
        for position in changed.clamped(to: pool.displayed) {
            if let row = pool.buttons[position] { configure(row, at: position) }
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
            guard let self else { return }
            self.select(position)
            self.pop(self.actionsMenu(), event: event)
        }
        return row
    }

    private func updateButtons(scrolling: Bool = false) {
        pool.update(in: list, count: rows.count, scrolling: scrolling,
                    frame: { rows[$0].frame }, make: makeButton, configure: configure)
    }

    private func select(_ position: Int, reveal: Bool = true) {
        pendingNumber = 0
        if !layingOut && index != position { pool.buttons[index]?.selected = false }
        index = position
        if reveal, rows.indices.contains(index) {
            var target = rows[index].frame
            if index == 0 { target.origin.y = 0; target.size.height += rows[index].frame.minY }
            target.size.height += 6
            list.scrollToVisible(target)
        }
        if !layingOut, let row = pool.buttons[index], !row.selected { row.selected = true }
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
        if let clipboardView { return clipboardView.handle(event) }
        if event.type != .keyDown && event.type != .flagsChanged { return trackPin(event) }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.type == .flagsChanged {
            if pendingNumber > 0 && flags.isEmpty { launchPin(pendingNumber) }
            if flags != .command { pendingNumber = 0 }
            setCommandHeld(flags.contains(.command))
            return false
        }
        if pinPress != nil {
            if event.keyCode == 53 { previewPin(at: nil); endPinDrag() }
            return true
        }
        let editor = input.currentEditor() as? NSTextView
        guard editor?.hasMarkedText() != true else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if onHome, flags == .command, let key, key.count == 1, let digit = Int(key) {
            guard !event.isARepeat else { return true }
            let number = pendingNumber * 10 + digit
            pendingNumber = 0
            // Number shortcuts also work during the opening delay, before any grid rows exist.
            let count = gridCount > 0 ? gridCount : pinnedApps.count
            guard count > 0 else { return false }
            guard number > 0 && number <= count else { return true }
            if gridCount > 0 { select(number - 1) }
            // Wait for another digit only when this number is also a prefix, e.g. 1 and 12.
            if number <= count / 10 { pendingNumber = number }
            else { launchPin(number) }
            return true
        }
        pendingNumber = 0
        switch (flags, key) {
        case (.command, "k"): pop(actionsMenu())
        case (.command, "p"): if !event.isARepeat, let current { togglePin(current) }
        case (.command, ","): pop(settingsMenu())
        case (.command, "t"): toggleTheme()
        case (.command, "r"): reveal()
        case (.command, "q"): NSApp.terminate(nil)
        case ([.command, .shift], "v"): if !event.isARepeat { showClipboard() }
        case ([.command, .shift], "c"): copyPath()
        case (.command, _):
            if event.keyCode == 36 || event.keyCode == 76, case .application = current?.destination {
                if !event.isARepeat { reveal() }
            } else { return input.edit(event) || (gridCount > 0 && navigate(event.keyCode)) }
        default:
            let tab = event.keyCode == 48 && (flags.isEmpty || flags == .shift)
            let slash = query.finder && event.characters == "/" && !query.term.isEmpty &&
                editor?.selectedRange() == NSRange(location: input.stringValue.utf16.count, length: 0)
            if slash || (tab && flags.isEmpty), case .folder(let url) = current?.destination {
                completeFolder(url)
            } else if tab { changeScope(scope.next(backward: flags == .shift, finder: query.finder)) }
            else { return flags.isEmpty && navigate(event.keyCode) }
        }
        return true
    }

    private func navigate(_ key: UInt16) -> Bool {
        switch key {
        case 53: hide()
        case 36, 76: performDefault()
        case 123, 124:
            guard index < gridCount else { return false }
            select((index + (key == 124 ? 1 : -1) + gridCount) % gridCount)
        case 125, 126:
            moveVertically(down: key == 125)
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

    private func launchPin(_ number: Int) {
        let apps = pinnedApps
        guard onHome, apps.indices.contains(number - 1) else { return }
        performDefault(apps[number - 1])
    }

    private func performDefault(_ entry: Entry? = nil) {
        guard let item = (entry ?? current)?.destination else { return }
        hide()
        switch item {
        case .application(let url): openApplication(url)
        case .folder(let url) where FileSearch.isPlainFolder(url):
            if !NSWorkspace.shared.open(url) { NSSound.beep() }
        default: showInFinder(item.url)
        }
    }

    private func reveal() {
        guard let url = current?.destination.url else { return }
        hide()
        showInFinder(url)
    }

    private func copyPath() {
        guard let url = current?.destination.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
        hide()
    }

    func toggleClipboard() {
        if clipboardView == nil { showClipboard() } else { hide() }
    }

    private func showClipboard() {
        guard clipboardView == nil else { return }
        let direct = !panel.isVisible
        if direct { configureTheme() }
        pinDelay = nil
        pendingNumber = 0
        search.cancel()
        busy = false
        clipboard.checkForChanges()
        let view = ClipboardView(history: clipboard, palette: surface.palette, direct: direct)
        clipboardView = view
        view.back = { [weak self] in
            if direct { self?.hide() } else { self?.leaveClipboard() }
        }
        view.copied = { [weak self] in self?.hide() }
        view.menuPopup = { [weak self] menu, point in self?.pop(menu, at: point) }
        display(view)
        if direct {
            positionPanel()
            panel.makeKeyAndOrderFront(nil)
        }
        view.focus()
    }

    private func resizePanel(to height: CGFloat) {
        var frame = panel.frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        panel.setFrame(frame, display: false)
    }

    private func display(_ view: NSView) {
        panel.contentView = nil
        resizePanel(to: view.frame.height)
        panel.contentView = view
    }

    private func leaveClipboard() {
        clipboardView?.close()
        clipboardView = nil
        display(surface)
        if panel.isVisible {
            commandHeld = NSEvent.modifierFlags.contains(.command)
            refresh()
            focus()
        }
    }

    private func pop(_ menu: NSMenu, at point: NSPoint? = nil, event: NSEvent? = nil) {
        trackingMenu = true
        if let event { NSMenu.popUpContextMenu(menu, with: event, for: surface) }
        else {
            let origin = point ?? NSPoint(x: input.frame.minX, y: input.frame.maxY + 6)
            menu.popUp(positioning: nil, at: origin, in: panel.contentView)
        }
        trackingMenu = false
        if panel.isVisible {
            panel.makeKey()
            if let clipboardView { clipboardView.focus(); return }
            focus()
            setCommandHeld(NSEvent.modifierFlags.contains(.command))
        }
    }

    private func togglePin(_ entry: Entry) {
        pins.toggle(entry)
        render(preserving: true)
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
                let revealKey = if case .application = entry.destination { "\r" } else { "r" }
                menu.add("Show in Finder", key: revealKey) { [weak self] in self?.reveal() }
            case .file: break
            }
            menu.add("Copy Path", key: "c", flags: [.command, .shift]) { [weak self] in self?.copyPath() }
            menu.addItem(.separator())
        }
        menu.add("Clipboard History", key: "v", flags: [.command, .shift]) { [weak self] in self?.showClipboard() }
        menu.add("Toggle Appearance", key: "t") { [weak self] in self?.toggleTheme() }
        menu.add("Settings…", key: ",") { [weak self] in
            if let self { self.pop(self.settingsMenu()) }
        }
        return menu
    }

    func settingsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.add("Clipboard History") { [weak self] in self?.showClipboard() }
        menu.addItem(.separator())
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
