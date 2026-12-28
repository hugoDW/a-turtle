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
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".app")
    return Entry(name, .application(url), bundleID: "test.fixture.\(number)")
}
let sampleCatalog = AppCatalog(fixtures.reversed())
let suite = "tests." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let history = RecentApps(defaults: defaults)
func homeApps(_ catalog: AppCatalog) -> [Entry] {
    Search.sections(text: "", scope: .all, catalog: catalog, matches: [], recentIDs: history.ids)
        .first { $0.title == "Applications" }?.entries ?? []
}
precondition(homeApps(sampleCatalog).isEmpty)
history.record(fixtures[0], fromSearch: false)
history.record(sample, fromSearch: true)
precondition(history.ids.isEmpty)
for entry in fixtures { history.record(entry, fromSearch: true) }
history.record(fixtures[3], fromSearch: true)
history.record(fixtures[5], fromSearch: false)
let expected = [3, 6, 5, 4, 2].map { fixtures[$0] }
precondition(homeApps(sampleCatalog) == expected)
precondition(RecentApps(defaults: defaults).ids == expected.compactMap(\.bundleID))
precondition(homeApps(AppCatalog([fixtures[5]])) == [fixtures[5]])
precondition(homeApps(AppCatalog()).isEmpty)
history.clear()
precondition(homeApps(sampleCatalog).isEmpty)
let filtered = Search.sections(text: "  fÍxture 1 ", scope: .apps, catalog: sampleCatalog, matches: [sample])
precondition(filtered.first?.entries == [fixtures[0]])
precondition(Search.sections(text: "report", scope: .all, catalog: AppCatalog(), matches: [sample]).first?.entries == [sample])
precondition(Scope.all.next(backward: true) == .actions)
precondition(Scope.all.next(backward: false) == .apps)
let launcher = Launcher(recent: history)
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
precondition(!rows().contains { $0.entry.destination.category == "Application" })
history.record(fixtures[1], fromSearch: true)
launcher.setCatalog(sampleCatalog)
launcher.chooseTheme(.dark, save: false)
precondition(rows().first?.entry == fixtures[1])
let clear = launcher.settingsMenu().item(withTitle: "Clear Recent Applications")!
precondition(NSApp.sendAction(clear.action!, to: clear.target, from: clear))
precondition(history.ids.isEmpty)
launcher.setCatalog(installed)
launcher.chooseTheme(.dark, save: false)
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
// Wait past the debounce so the actual Spotlight query starts. A sandbox can
// deny the query, but even then macOS validates its predicate before returning.
let fileSearch = FileSearch()
let cases: [(String, Scope)] = [
    ("sp", .all), ("a turtle", .all), ("a'\"b", .all), ("hi\\", .all),
    ("a*?", .all), ("åäö", .all), ("🐢🚀", .all), ("fi", .files), ("do", .folders)
]
var completed = 0
for (text, scope) in cases {
    var finished = false
    fileSearch.find("superseded", scope: .all) { _, _ in preconditionFailure("Stale search completed") }
    fileSearch.find(text, scope: scope) { entries, ok in
        if ok { completed += 1 }
        precondition(entries.allSatisfy { entry in
            if scope == .files { return entry.destination.category == "File" }
            if scope == .folders { return entry.destination.category == "Folder" }
            return true
        })
        finished = true
    }
    let deadline = Date().addingTimeInterval(10)
    while !finished && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(finished, "Spotlight timed out")
}
if CommandLine.arguments.contains("--require-spotlight") { precondition(completed == cases.count) }
print("Passed recent applications, search, navigation and appearance checks. Spotlight available for \(completed)/\(cases.count) searches.")
