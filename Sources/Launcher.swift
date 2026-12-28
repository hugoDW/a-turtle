import AppKit
import ServiceManagement

enum Theme: String, CaseIterable {
    case system = "System", dark = "Dark", light = "Light"
}

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    var intercept: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, intercept?(event) == true { return }
        super.sendEvent(event)
    }
}

final class Launcher: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let surface = Surface(frame: NSRect(x: 0, y: 0, width: 750, height: 438))
    private let input = NSTextField(frame: NSRect(x: 52, y: 20, width: 675, height: 28))
    let panel: Panel
    private let scroll = NSScrollView(frame: NSRect(x: 8, y: 60, width: 734, height: 368))
    private let list = Canvas()
    private let fade = Fade(frame: NSRect(x: 8, y: 422, width: 734, height: 6))
    private var query = SearchQuery("")
    private var normalScope = Scope.all
    private var finderScope = Scope.all
    private var scope: Scope { query.finder ? finderScope : normalScope }
    private var theme = Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .dark
    private var rows: [Row] = []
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
        [input, scroll, fade].forEach { surface.addSubview($0) }
        configureTheme()
    }

    func setCatalog(_ results: AppCatalog) {
        let hadApps = !catalog.all.isEmpty
        catalog = results
        if panel.isVisible { render(preserving: hadApps) }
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
        list.subviews = []
        rows = []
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
        if next.directory != query.directory { folder = nil }
        query = next
        if !query.finder { finderScope = .all }
        let target = query.finder ? "Finder" : "Turtle"
        input.setAccessibilityLabel("Search " + target + ", " + scope.rawValue)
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
            self.files += hits.filter { $0.destination.url.deletingLastPathComponent().path != folder.url.path }
            self.busy = false
            self.render(preserving: true)
        }
    }

    private func render(preserving: Bool = false) {
        let old = preserving ? current : nil
        let offset = preserving ? scroll.contentView.bounds.origin.y : 0
        let groups = Search.sections(query: query, scope: scope, catalog: catalog, matches: files,
                                     pins: pins)
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
        rows = []
        list.subviews = []
        var y: CGFloat = 0
        let w = scroll.bounds.width
        for group in groups {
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
                let position = rows.count
                let row = Row(entry.name) { [weak self] in
                    self?.select(position)
                    self?.performDefault()
                }
                row.entry = entry
                row.frame = NSRect(x: 0, y: y, width: w, height: 38)
                row.palette = surface.palette
                row.showCategory = group.title != "Files"
                row.pinned = pins.contains(entry)
                if case .application(let url) = entry.destination { row.active = running.contains(url.path) }
                let label = [entry.name, entry.detail, entry.destination.category].joined(separator: " ")
                row.setAccessibilityLabel(row.pinned ? label + ", pinned" : label)
                row.onContextMenu = { [weak self] event in
                    self?.select(position)
                    self?.showActions(event)
                }
                list.addSubview(row)
                rows.append(row)
                y += 38
            }
        }
        let home = query.text.isEmpty && scope == .all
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
        let previous = rows.firstIndex { $0.entry == old }
        let fallback = preserving ? max(0, min(index, rows.count - 1)) : 0
        select(previous ?? fallback, reveal: previous == nil)
    }

    private func select(_ position: Int, reveal: Bool = true) {
        if rows.indices.contains(index) { rows[index].selected = false }
        index = position
        if rows.indices.contains(index) {
            let row = rows[index]
            row.selected = true
            if reveal {
                var target = row.frame
                if index == 0 { target.origin.y = 0; target.size.height += row.frame.minY }
                target.size.height += 6
                list.scrollToVisible(target)
            }
        }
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
        if (input.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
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
        case 125, 126:
            if !rows.isEmpty { select((index + (event.keyCode == 125 ? 1 : -1) + rows.count) % rows.count) }
        default: return false
        }
        return true
    }

    private func performDefault() {
        guard let entry = current else { return }
        switch entry.destination {
        case .application(let url):
            hide()
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
                if let error { DispatchQueue.main.async { NSApp.presentError(error) } }
            }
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
