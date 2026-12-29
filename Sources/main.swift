import AppKit
import Carbon.HIToolbox

private let shortcuts: [(title: String, modifiers: Int)] = [
    ("⌘Space", cmdKey),
    ("⌃⇧Space", controlKey | shiftKey),
    ("⌥⇧Space", optionKey | shiftKey),
    ("⌃⌥⌘Space", controlKey | optionKey | cmdKey),
    ("⌃⌥Space", controlKey | optionKey)
]

private enum HotKey: UInt32 {
    case launcher = 1, clipboard

    var eventID: EventHotKeyID { EventHotKeyID(signature: 0x4154524C, id: rawValue) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let launcher = Launcher(clipboard: ClipboardHistory(defaults: .standard))
    private var status: NSStatusItem!
    private var hotKeys: [HotKey: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private var scanning = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = status.button {
            button.image = Pixel.menuIcon
            button.target = self
            button.action = #selector(menuClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard result == noErr, let shortcut = HotKey(rawValue: key.id),
                  key.signature == shortcut.eventID.signature else { return OSStatus(eventNotHandledErr) }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            switch shortcut {
            case .launcher: delegate.toggle(fromShortcut: true)
            case .clipboard: delegate.launcher.toggleClipboard()
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        launcher.shortcutOptions = shortcuts.map(\.title)
        launcher.onShortcutChange = { [weak self] index in self?.setShortcut(index) }
        if installed == noErr {
            setShortcut(UserDefaults.standard.integer(forKey: "shortcut"))
            if !register(.clipboard, key: kVK_ANSI_V, modifiers: cmdKey | shiftKey) {
                warn("⌘⇧V is unavailable. You can still open Clipboard History from Turtle’s menu bar icon.")
            }
        } else { warn("Use the menu bar icon to open Turtle.") }
        reload()
        if !atLogin { launcher.show() }
    }

    private func register(_ action: HotKey, key: Int, modifiers: Int) -> Bool {
        var ref: EventHotKeyRef?
        let code = RegisterEventHotKey(UInt32(key), UInt32(modifiers), action.eventID,
                                       GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref)
        guard code == noErr, let ref else { return false }
        if let old = hotKeys.updateValue(ref, forKey: action) { UnregisterEventHotKey(old) }
        return true
    }

    private func setShortcut(_ index: Int) {
        let index = shortcuts.indices.contains(index) ? index : 0
        let choice = shortcuts[index]
        guard choice.title != launcher.shortcut else { return }
        guard register(.launcher, key: kVK_Space, modifiers: choice.modifiers) else {
            return warn("Release the shortcut in Spotlight or the other app using it, then right-click Turtle to retry or choose another shortcut.")
        }
        launcher.shortcut = choice.title
        status.button?.toolTip = "Turtle  " + choice.title + "  ·  Right-click for settings"
        UserDefaults.standard.set(index, forKey: "shortcut")
    }

    private func warn(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Shortcut unavailable"
        alert.informativeText = message
        alert.runModal()
    }

    private func reload() {
        guard !scanning else { return }
        scanning = true
        let previous = launcher.catalog
        DispatchQueue.global(qos: .userInitiated).async {
            let catalog = previous.refreshed()
            DispatchQueue.main.async {
                self.scanning = false
                self.launcher.setCatalog(catalog)
            }
        }
    }

    private func toggle(fromShortcut: Bool = false) {
        if launcher.panel.isVisible { return launcher.hide() }
        reload()
        launcher.show(fromCommandSpace: fromShortcut && launcher.shortcut == shortcuts[0].title)
    }

    @objc private func menuClick() {
        if NSApp.currentEvent?.type == .rightMouseUp, let button = status.button {
            let menu = launcher.settingsMenu()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
        } else { toggle() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reload()
        launcher.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        for key in hotKeys.values { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
