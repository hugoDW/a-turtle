import AppKit
import Carbon.HIToolbox

private let shortcuts: [(title: String, modifiers: Int)] = [
    ("⌘Space", cmdKey),
    ("⌃⇧Space", controlKey | shiftKey),
    ("⌥⇧Space", optionKey | shiftKey),
    ("⌃⌥⌘Space", controlKey | optionKey | cmdKey),
    ("⌃⌥Space", controlKey | optionKey)
]

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let launcher = Launcher()
    private var status: NSStatusItem!
    private var hotKey: EventHotKeyRef?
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
            guard result == noErr, key.signature == 0x4154524C else { return OSStatus(eventNotHandledErr) }
            Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue().toggle()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        launcher.shortcutOptions = shortcuts.map(\.title)
        launcher.onShortcutChange = { [weak self] index in
            if self?.register(index) == false { self?.shortcutWarning() }
        }
        let preferred = UserDefaults.standard.integer(forKey: "shortcut")
        if installed != noErr || !register(preferred) { shortcutWarning() }
        reload()
        if !atLogin { launcher.show() }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(appsChanged), name: name, object: nil)
        }
    }

    private func register(_ index: Int) -> Bool {
        guard shortcuts.indices.contains(index) else { return false }
        let choice = shortcuts[index]
        if choice.title == launcher.shortcut { return true }
        var ref: EventHotKeyRef?
        let code = RegisterEventHotKey(UInt32(kVK_Space), UInt32(choice.modifiers),
                                      EventHotKeyID(signature: 0x4154524C, id: UInt32(index)),
                                      GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref)
        guard code == noErr else { return false }
        if let old = hotKey { UnregisterEventHotKey(old) }
        hotKey = ref
        launcher.shortcut = choice.title
        status.button?.toolTip = "a turtle  " + choice.title + "  ·  Right-click for settings"
        UserDefaults.standard.set(index, forKey: "shortcut")
        return true
    }

    private func shortcutWarning() {
        let alert = NSAlert()
        alert.messageText = "Shortcut unavailable"
        alert.informativeText = "Release the shortcut in Spotlight or the other app using it, then right-click the turtle in the menu bar to retry or choose another shortcut."
        alert.runModal()
    }

    @objc private func appsChanged() {
        if launcher.panel.isVisible { reload() }
    }

    private func reload() {
        guard !scanning else { return }
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let catalog = AppCatalog.load()
            DispatchQueue.main.async {
                self.scanning = false
                self.launcher.setCatalog(catalog)
            }
        }
    }

    private func toggle() {
        if !launcher.panel.isVisible { reload() }
        launcher.toggle()
    }

    @objc private func menuClick() {
        if NSApp.currentEvent?.type == .rightMouseUp, let button = status.button {
            let menu = launcher.settingsMenu()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
        } else { toggle() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        launcher.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
