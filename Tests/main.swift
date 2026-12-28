import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let installed = AppCatalog.load()
precondition(!installed.all.isEmpty)
precondition(Set(installed.all.compactMap { $0.destination.url }).count == installed.all.count)
let root = Search.home.path
let sample = FileSearch.entry(path: root + "/Documents/My Report.pdf", isFolder: false, scope: .all)!
precondition(sample.destination.action == "Show in Finder")
for path in ["/tmp/test", root + "/.hidden/test", root + "/Library/Mail/name", root + "/Test.app/Contents/foo",
             root + "/Documents/../hidden", root + "2/test"] {
    precondition(FileSearch.entry(path: path, isFolder: false, scope: .all) == nil)
}
precondition(FileSearch.entry(path: root + "/Documents/Test", isFolder: true, scope: .files) == nil)
precondition(FileSearch.entry(path: root + "/Documents/Test.txt", isFolder: false, scope: .folders) == nil)
// Synthetic app fixtures keep tests independent of the developer's installed apps.
let fixtures = (1...7).map { number in
    let name = "Fixture \(number)"
    return Entry(name, .application(FileManager.default.temporaryDirectory.appendingPathComponent(name + ".app")))
}
let dates = [nil, nil, Date(timeIntervalSince1970: 2), Date(timeIntervalSince1970: 1), nil, nil, nil]
let counts = [0, 0, 12, 12, 0, 15, 2]
let sampleCatalog = AppCatalog(fixtures.reversed()) { url in
    let i = fixtures.firstIndex { $0.destination.url == url }!
    return AppCatalog.Usage(count: counts[i], lastUsed: dates[i], running: i == 4)
}
let expected = [5, 2, 3, 6, 4].map { fixtures[$0] }
precondition(sampleCatalog.suggestions == expected)
precondition(AppCatalog(fixtures.reversed()).suggestions == Array(fixtures.prefix(5)))
precondition(AppCatalog([fixtures[0]]).suggestions == [fixtures[0]])
precondition(AppCatalog().suggestions.isEmpty)
let sections = Search.sections(text: "", scope: .all, catalog: sampleCatalog, matches: [])
precondition(sections.first?.entries == expected)
let filtered = Search.sections(text: "  fÍxture 1 ", scope: .apps, catalog: sampleCatalog, matches: [sample])
precondition(filtered.first?.entries == [fixtures[0]])
precondition(Search.sections(text: "report", scope: .all, catalog: AppCatalog(), matches: [sample]).first?.entries == [sample])
precondition(Scope.all.next(backward: true) == .actions)
precondition(Scope.all.next(backward: false) == .apps)
let launcher = Launcher()
launcher.setCatalog(installed)
let panel = launcher.panel
let view = panel.contentView!
let input = view.subviews.compactMap { $0 as? NSTextField }.first!
let scroll = view.subviews.compactMap { $0 as? NSScrollView }.first!
func rows() -> [Row] { scroll.documentView!.subviews.compactMap { $0 as? Row } }
func press(_ key: UInt16, _ flags: NSEvent.ModifierFlags = []) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: key)!
    panel.sendEvent(event)
}
func snapshot(_ name: String) throws {
    guard CommandLine.arguments.contains("--previews") else { return }
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/\(name).png"))
}
launcher.chooseTheme(.dark, save: false)
precondition(rows().first?.selected == true)
precondition(rows().prefix(installed.suggestions.count).map { $0.entry! } == installed.suggestions)
precondition(!view.subviews.contains { $0 is NSButton })
precondition(input.frame.maxX > view.bounds.maxX - 30)
precondition(launcher.settingsMenu().items.contains { $0.title.contains("Start at Login") })
try snapshot("dark")
press(125)
precondition(rows()[1].selected)
press(126)
precondition(rows()[0].selected)
press(126)
precondition(rows().last?.selected == true)
press(125)
precondition(rows().first?.selected == true)
launcher.chooseTheme(.light, save: false)
try snapshot("light")
press(48)
precondition(rows().count == installed.all.count)
press(48, .shift)
input.stringValue = "spot"
launcher.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
launcher.chooseTheme(.dark, save: false)
try snapshot("query")
precondition(rows().contains { $0.entry.name == "Spotlight" })
press(53)
precondition(input.stringValue.isEmpty && rows().isEmpty)
print("Passed app discovery, frequency ranking, search, safety, navigation and appearance checks.")
