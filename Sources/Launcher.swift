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
    private var scope = Scope.all
    private var theme = Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .dark
    private var rows: [Row] = []
    private var index = 0
    private var current: Entry? { rows.indices.contains(index) ? rows[index].entry : nil }
    private var catalog = AppCatalog()
    private let recent: RecentApps
    private var files: [Entry] = []
    private let search = FileSearch()
    private var busy = false
    private var failed = false
    private var trackingMenu = false
    var shortcut = ""
    var onShortcutChange: ((Int) -> Void)?
    var shortcutOptions: [String] = []

    init(recent: RecentApps = RecentApps()) {
        self.recent = recent
        panel = Panel(contentRect: surface.bounds, styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
        super.init()
        panel.title = "a turtle"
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
        input.setAccessibilityLabel("Search a turtle")
        input.delegate = self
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
            let y = frame.maxY - panel.frame.height - max(0, frame.height - panel.frame.height) * 0.32
            panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        }
        configureTheme()
        refresh()
        panel.makeKeyAndOrderFront(nil)
        focus()
    }

    private func focus() {
        panel.makeFirstResponder(input)
        if let editor = input.currentEditor() as? NSTextView {
            editor.insertionPointColor = surface.palette.primary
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
        input.stringValue = ""
        scope = .all
        list.subviews = []
        rows = []
    }

    func windowDidResignKey(_ notification: Notification) {
        if !trackingMenu && panel.isVisible { hide() }
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    private func configureTheme() {
        panel.appearance = theme == .system ? nil : NSAppearance(named: theme == .dark ? .darkAqua : .aqua)
        let palette = Palette(dark: panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        [surface, fade].forEach { $0.palette = palette }
        input.textColor = palette.primary
        input.placeholderAttributedString = NSAttributedString(string: "Search apps, files, and folders…",
            attributes: [.font: input.font!, .foregroundColor: palette.muted])
        (input.currentEditor() as? NSTextView)?.insertionPointColor = palette.primary
    }

    func chooseTheme(_ choice: Theme, save: Bool = true) {
        theme = choice
        if save { UserDefaults.standard.set(theme.rawValue, forKey: "theme") }
        configureTheme()
        render(preserving: true)
    }

    private func toggleTheme() { chooseTheme(surface.palette.dark ? .light : .dark) }

    private func changeScope(_ choice: Scope) {
        scope = choice
        refresh()
        focus()
    }

    private func refresh() {
        input.setAccessibilityLabel("Search a turtle, " + scope.rawValue)
        search.cancel()
        files = []
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = ![.apps, .actions].contains(scope) && text.count >= 2
        failed = false
        render()
        guard busy else { return }
        search.find(text, scope: scope) { [weak self] matches, ok in
            guard let self else { return }
            self.files = matches
            self.busy = false
            self.failed = !ok
            self.render(preserving: true)
        }
    }

    private func render(preserving: Bool = false) {
        let old = preserving ? current : nil
        let offset = preserving ? scroll.contentView.bounds.origin.y : 0
        let groups = Search.sections(text: input.stringValue, scope: scope, catalog: catalog, matches: files,
                                     recentIDs: recent.ids)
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
                if case .application(let url) = entry.destination { row.active = running.contains(url.path) }
                row.setAccessibilityLabel([entry.name, entry.detail, entry.destination.category].joined(separator: " "))
                row.onContextMenu = { [weak self] event in
                    self?.select(position)
                    self?.showActions(event)
                }
                list.addSubview(row)
                rows.append(row)
                y += 38
            }
        }
        if rows.isEmpty {
            let empty = EmptyState(frame: NSRect(x: 0, y: 0, width: w, height: 336))
            empty.palette = surface.palette
            if busy { empty.message = "Searching…" }
            else if failed { empty.message = "Spotlight search is unavailable" }
            else if scope == .files && input.stringValue.count < 2 { empty.message = "Type at least two characters to find files" }
            else { empty.message = scope == .all ? "No matching results" : "No matching " + scope.rawValue.lowercased() }
            empty.setAccessibilityElement(true)
            empty.setAccessibilityRole(.staticText)
            empty.setAccessibilityValue(empty.message)
            list.addSubview(empty)
        }
        list.frame = NSRect(x: 0, y: 0, width: w, height: max(scroll.bounds.height, y + 6))
        list.scroll(NSPoint(x: 0, y: min(offset, list.bounds.height - scroll.bounds.height)))
        select(rows.firstIndex(where: { $0.entry == old }) ?? 0, reveal: !preserving)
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

    private func handle(_ event: NSEvent) -> Bool {
        if (input.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "k": showActions()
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
            changeScope(scope.next(backward: flags == .shift))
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
            let fromSearch = !Search.normalized(input.stringValue).isEmpty
            hide()
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] app, error in
                DispatchQueue.main.async {
                    if let error { NSApp.presentError(error); return }
                    guard let self, app != nil else { return }
                    self.recent.record(entry, fromSearch: fromSearch)
                    if self.panel.isVisible { self.render(preserving: true) }
                }
            }
        case .folder(let url):
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
            guard let info = try? url.resourceValues(forKeys: keys), info.isDirectory == true,
                  info.isPackage == false, info.isSymbolicLink == false else { reveal(); return }
            hide()
            if !NSWorkspace.shared.open(url) { NSSound.beep() }
        case .file: reveal()
        case .command(.spotlight):
            hide()
            if !NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Spotlight-Settings.extension")!) {
                NSSound.beep()
            }
        case .command(.theme): toggleTheme()
        case .command(.settings): showSettings()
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

    private func showActions(_ event: NSEvent? = nil) {
        let menu = NSMenu()
        if let entry = current {
            menu.add(entry.destination.action, key: "\r", flags: []) { [weak self] in self?.performDefault() }
            if entry.destination.url != nil {
                switch entry.destination {
                case .application, .folder:
                    menu.add("Show in Finder", key: "r") { [weak self] in self?.reveal() }
                default: break
                }
                menu.add("Copy Path", key: "c", flags: [.command, .shift]) { [weak self] in self?.copyPath() }
            }
            menu.addItem(.separator())
        }
        menu.add("Toggle Appearance", key: "t") { [weak self] in self?.toggleTheme() }
        menu.add("Settings…", key: ",") { [weak self] in self?.showSettings() }
        pop(menu, event: event)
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
        if !recent.ids.isEmpty {
            menu.add("Clear Recent Applications") { [weak self] in
                self?.recent.clear()
                self?.render()
            }
        }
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
        menu.add("Quit a turtle", key: "q") { NSApp.terminate(nil) }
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
