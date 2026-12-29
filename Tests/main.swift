import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let installed = AppCatalog.load()
precondition(!installed.all.isEmpty)
precondition(Set(installed.all.map { $0.destination.url }).count == installed.all.count)
let root = Search.home.path
let sample = FileSearch.entry(path: root + "/Documents/My Report.pdf", isFolder: false, scope: .all)!
precondition(sample.detail == "~/Documents")
precondition(sample.destination.action == "Show in Finder")
for path in ["/tmp/test", root + "/.hidden/test", root + "/Library/Mail/name", root + "/Test.app/Contents/foo",
             root + "/Some/.\u{301}hidden/name.txt", root + "/Some/Tool.APP/\u{301}name.txt",
             root + "/Documents/../hidden", root + "2/test"] {
    precondition(FileSearch.entry(path: path, isFolder: false, scope: .all) == nil)
}
precondition(FileSearch.entry(path: root + "/Documents/Test", isFolder: true, scope: .files) == nil)
precondition(FileSearch.entry(path: root + "/Documents/Test.txt", isFolder: false, scope: .folders) == nil)
// Synthetic app fixtures keep tests independent of the developer's installed apps.
let fixtures = (1...7).map { number in
    let name = "Fixture \(number)"
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".app")
    return Entry(name, .application(url))
}
let sampleCatalog = AppCatalog(fixtures.reversed())
let suite = "tests." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
defaults.set(["test.legacy"], forKey: "recentAppBundleIDs")
let pins = Pins(defaults: defaults)
precondition(defaults.object(forKey: "recentAppBundleIDs") == nil)
func home(_ store: Pins) -> [Section] {
    Search.sections(query: SearchQuery(""), scope: .all, catalog: sampleCatalog, matches: [], pins: store)
}
precondition(home(pins).isEmpty)
let folder = FileSearch.entry(path: root + "/Fixture Folder", isFolder: true, scope: .all)!
precondition(folder.detail == "~")
let other = FileSearch.entry(path: root + "/Other/Fixture Folder", isFolder: true, scope: .all)!
// A nested namesake can be the only Spotlight hit, even for an exact match.
let nested = FileSearch.entry(path: root + "/Other/fixture folder", isFolder: true, scope: .all)!
let folderCatalog = AppCatalog(homeFolders: [folder])
func folderSearch(_ matches: [Entry], scope: Scope = .all, text: String = "\"fixture folder") -> [Entry] {
    Search.sections(query: SearchQuery(text), scope: scope, catalog: folderCatalog,
                    matches: matches, pins: pins).flatMap(\.entries)
}
precondition(folderSearch([], text: "").isEmpty)
precondition(folderSearch([], scope: .folders, text: "").isEmpty)
precondition(folderSearch([], scope: .files).isEmpty)
precondition(folderSearch([]) == [folder])
precondition(folderSearch([nested]) == [folder, nested])
pins.toggle(nested)
precondition(folderSearch([nested, folder], scope: .folders) == [folder, nested])
pins.toggle(nested)
pins.toggle(sample)
precondition(home(pins).isEmpty)
pins.toggle(folder)
pins.toggle(other)
for entry in fixtures.reversed() { pins.toggle(entry) }
let restored = Pins(defaults: defaults)
let groups = home(restored)
precondition(groups.map(\.title) == ["Applications", "Folders"])
precondition(groups[0].entries == Array(fixtures.reversed()))
precondition(groups[1].entries == [folder, other])
precondition(restored.applications(in: AppCatalog()).isEmpty)
let folderResults = Search.sections(query: SearchQuery("Fixture"), scope: .folders, catalog: sampleCatalog,
                                    matches: [folder, sample], pins: restored)
precondition(folderResults.first?.entries == [folder, other])
pins.toggle(other)
pins.toggle(folder)
for entry in fixtures { pins.toggle(entry) }
precondition(home(Pins(defaults: defaults)).isEmpty)
let filtered = Search.sections(query: SearchQuery("  fÍxture 1 "), scope: .apps, catalog: sampleCatalog, matches: [sample], pins: pins)
precondition(filtered.first?.entries == [fixtures[0]])
// Keep exact, prefix, word, substring and acronym scores in that order.
let rankedNames = ["VS", "VS Code", "Code VS", "devs", "Visual Studio"]
let rankingCatalog = AppCatalog(rankedNames.reversed().map { name in
    Entry(name, .application(URL(fileURLWithPath: "/Applications/" + name + ".app")))
})
let rankedApps = Search.sections(query: SearchQuery("vs"), scope: .apps, catalog: rankingCatalog,
                                 matches: [], pins: pins)
precondition(rankedApps.first?.entries.map(\.name) == rankedNames)
let decomposed = Entry("Notes 각", .file(sample.destination.url))
let hangul = Search.sections(query: SearchQuery("각"), scope: .files, catalog: sampleCatalog,
                             matches: [sample, decomposed], pins: pins)
precondition(hangul.first?.entries == [decomposed])
let samePath = ["Café", "Cafe\u{301}"].map {
    Entry($0, .folder(URL(fileURLWithPath: root + "/" + $0, isDirectory: true)))
}
precondition(folderSearch(samePath, text: "\"cafe") == [samePath[0]])
let accented = Entry("Ångström 🐢", .file(sample.destination.url))
for term in ["angstrom", "A\u{30A}ng", "🐢"] {
    let result = Search.sections(query: SearchQuery(term), scope: .files, catalog: sampleCatalog,
                                 matches: [accented], pins: pins)
    precondition(result.first?.entries == [accented])
}
precondition(Search.sections(query: SearchQuery("report"), scope: .all, catalog: AppCatalog(), matches: [sample], pins: pins).first?.entries == [sample])
precondition(Scope.all.next(backward: true) == .folders)
precondition(Scope.all.next(backward: false) == .apps)
// A leading quote limits results to Finder items, even when an app matches.
let quoted = SearchQuery("\"Fixture")
precondition(quoted.finder && quoted.text == "Fixture")
precondition(SearchQuery("  “Fixture Folder” ").text == "Fixture Folder")
precondition(SearchQuery("\"Fixture Folder\"").text == "Fixture Folder")
precondition(!SearchQuery("X\"Y").finder)
precondition(!SearchQuery("\"").shouldSearchFiles(in: .all))
precondition(SearchQuery("\"x").shouldSearchFiles(in: .all))
precondition(!SearchQuery("x").shouldSearchFiles(in: .all))
let matchingFile = FileSearch.entry(path: root + "/Fixture.txt", isFolder: false, scope: .all)!
let finderResults = Search.sections(query: quoted, scope: .all, catalog: sampleCatalog,
                                    matches: [matchingFile, folder], pins: pins)
precondition(finderResults.flatMap(\.entries) == [folder, matchingFile])
precondition(Scope.all.next(backward: false, finder: true) == .files)
// Folder search is isolated from pins and handles spaces, subfolders and an empty final term.
let browse = SearchQuery("\"My Projects/")
precondition(browse.directory == ["My Projects"] && browse.term.isEmpty)
// Fill each section beyond its limit, with the strongest matches arriving last.
let documents = (1...140).map { i in
    Entry("Report \(i)", .file(URL(fileURLWithPath: root + "/My Projects/Report \(i)")))
}
let directories = documents.map { Entry($0.name, .folder($0.destination.url)) }
let many = Array((directories + documents).reversed()) + [directories[0]]
for request in [browse, SearchQuery("\"My Projects/report")] {
    let result = Search.sections(query: request, scope: .all, catalog: sampleCatalog, matches: many, pins: pins)
    precondition(result.map(\.entries) == [Array(directories.prefix(100)), Array(documents.prefix(100))])
}
let tied = documents.map { Entry("Same name", $0.destination) }
let same = Search.sections(query: SearchQuery("\"My Projects/same"), scope: .files, catalog: sampleCatalog,
                           matches: tied, pins: pins)
precondition(same.first?.entries == Array(tied.prefix(100)))
let inside = SearchQuery("“my projects/Design Files/summary”")
precondition(inside.directory == ["my projects", "Design Files"] && inside.term == "summary")
precondition(SearchQuery("My Projects/").directory == nil)
precondition(FolderListing.resolve("Fixtre Folder", candidates: [folder]) == folder.destination.url)
precondition(FolderListing.resolve("Fixtre Folder", candidates: [folder, folder]) == folder.destination.url)
precondition(FolderListing.resolve("Fixtre Folder", candidates: [folder, other]) == nil)
precondition(FolderListing.resolve("fixture folder", candidates: [other, folder]) == folder.destination.url)

func checkListing() throws {
    let manager = FileManager.default
    let base = URL(fileURLWithPath: manager.currentDirectoryPath).appendingPathComponent(".build/" + UUID().uuidString)
    let project = base.appendingPathComponent("My Projects")
    let design = project.appendingPathComponent("Design Files")
    try manager.createDirectory(at: design, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: base) }
    for name in [".hidden", "Library", "Test.app", "Empty", "Downloads"] {
        try manager.createDirectory(at: base.appendingPathComponent(name), withIntermediateDirectories: false)
    }
    // A pasted query can arrive before AppCatalog.load() finishes.
    let typo = SearchQuery("\"dowloads/")
    do {
        _ = try FolderListing.read(typo.directory!, home: base)
        preconditionFailure("Expected a missing folder name")
    } catch FolderListing.Failure.unknownRoot(let local) {
        let resolved = FolderListing.resolve(typo.directory![0], candidates: local)
        precondition(resolved?.lastPathComponent == "Downloads")
    }
    try manager.createSymbolicLink(at: project.appendingPathComponent("Link"), withDestinationURL: base)
    try Data().write(to: design.appendingPathComponent("Summary.pdf"))
    try Data().write(to: design.appendingPathComponent("Other.pdf"))
    try Data().write(to: project.appendingPathComponent("Read me.txt"))
    try Data().write(to: project.appendingPathComponent(".private"))
    let listing = try FolderListing.read(browse.directory!, home: base)
    let nested = try FolderListing.read(inside.directory!, home: base)
    let empty = try FolderListing.read(["~", "empty"], home: base)
    precondition(empty.entries.isEmpty)
    let topLevel = try FolderListing.read(["~"], home: base)
    precondition(Set(topLevel.entries.map(\.name)) == ["My Projects", "Empty", "Downloads"])
    precondition(listing.entries.allSatisfy { $0.detail == (project.path as NSString).abbreviatingWithTildeInPath })
    for path in [[".."], [".hidden"], ["library"], ["test.app"], ["missing"], ["my projects", "Link"]] {
        precondition((try? FolderListing.read(path, home: base)) == nil)
    }
    pins.toggle(folder)
    defer { pins.toggle(folder) }
    func results(_ request: SearchQuery, _ listing: FolderListing, scope: Scope = .all) -> [String] {
        Search.sections(query: request, scope: scope, catalog: folderCatalog, matches: listing.entries,
                        pins: pins).flatMap(\.entries).map(\.name)
    }
    precondition(results(browse, listing) == ["Design Files", "Read me.txt"])
    precondition(results(browse, listing, scope: .files) == ["Read me.txt"])
    precondition(results(browse, listing, scope: .folders) == ["Design Files"])
    precondition(results(inside, nested) == ["Summary.pdf"])
    precondition(results(browse, empty).isEmpty)

    // Revalidate the destination if a folder is replaced between listing and opening.
    let replaced = topLevel.entries.first { $0.name == "Empty" }!.destination.url
    try manager.removeItem(at: replaced)
    try manager.createSymbolicLink(at: replaced, withDestinationURL: design)
    precondition(!FileSearch.isPlainFolder(replaced))
    try manager.createDirectory(at: project.appendingPathComponent("Plugin.bundle"), withIntermediateDirectories: false)
    let packages = try FolderListing.read(browse.directory!, home: base)
    precondition(results(browse, packages, scope: .files) == ["Plugin.bundle", "Read me.txt"])
    // A file-heavy listing skips bulk package metadata but must classify the same folders.
    for i in 0..<150 { try Data().write(to: project.appendingPathComponent("Document \(i).txt")) }
    let mostlyFiles = try FolderListing.read(browse.directory!, home: base)
    precondition(mostlyFiles.entries.count == 153)
    precondition(results(browse, mostlyFiles, scope: .folders) == ["Design Files"])
    precondition(mostlyFiles.entries.contains { $0.name == "Plugin.bundle" && $0.destination.category == "File" })
}
try checkListing()
let launcher = Launcher(pins: pins)
launcher.setCatalog(installed)
let panel = launcher.panel
let view = panel.contentView!
let input = view.subviews.compactMap { $0 as? NSTextField }.first!
let scroll = view.subviews.compactMap { $0 as? NSScrollView }.first!
func rows() -> [Row] { scroll.documentView!.subviews.compactMap { $0 as? Row }.sorted { $0.tag < $1.tag } }
func press(_ key: UInt16, _ flags: NSEvent.ModifierFlags = [], characters: String = "") {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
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
precondition(rows().isEmpty && panel.title == "Turtle")
precondition(input.placeholderString == nil && input.placeholderAttributedString == nil)
let surface = view as! Surface
let cursorStart = surface.cursorX!
precondition(scroll.documentView!.subviews.isEmpty && scroll.frame.height == 0)
precondition(Scope.allCases == [.all, .apps, .files, .folders])
let compactHeight = panel.frame.height
let top = panel.frame.maxY
func chooseAction(_ name: String) {
    let menu = launcher.actionsMenu()
    let item = menu.item(withTitle: name)!
    precondition(NSApp.sendAction(item.action!, to: item.target, from: item))
}
launcher.setCatalog(sampleCatalog)
func typeQuery(_ value: String) {
    input.stringValue = value
    launcher.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
}
press(48)
precondition(rows().count == fixtures.count)
typeQuery("\"")
func moveCaret(_ position: Int, length: Int = 0) {
    let editor = input.currentEditor() as! NSTextView
    editor.selectedRange = NSRange(location: position, length: length)
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
}
moveCaret(1)
precondition(surface.cursorX! > cursorStart && !surface.cursorOverText)
moveCaret(0)
precondition(surface.cursorOverText)
moveCaret(0, length: 1)
precondition(surface.cursorX == nil)
precondition(rows().isEmpty)
precondition(scroll.documentView!.subviews.first is EmptyState && scroll.frame.height > 0)
pins.toggle(folder)
typeQuery("\"Fixture")
precondition(rows().map { $0.entry! } == [folder])
press(48, .shift)
precondition(rows().first?.entry == folder && input.stringValue == "\"Fixture")
press(48)
precondition(input.stringValue == "\"Fixture Folder/")
precondition(rows().isEmpty)
typeQuery("\"Fixture")
pins.toggle(other)
typeQuery("\"Fixt")
press(125)
precondition(rows().last?.selected == true && rows().last?.entry == other)
press(48)
precondition(input.stringValue == "\"Other/Fixture Folder/")
pins.toggle(other)
typeQuery("\"Fixture")
press(48, .shift)
press(48, .shift)
precondition(rows().isEmpty)
press(48)
precondition(rows().first?.entry == folder && input.stringValue == "\"Fixture")
typeQuery("Fixture")
precondition(rows().count == fixtures.count)
pins.toggle(folder)
press(48, .shift)
input.stringValue = fixtures[1].name
launcher.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
precondition(panel.frame.height > compactHeight && panel.frame.maxY == top)
chooseAction("Pin Application")
precondition(rows().first?.pinned == true)
input.stringValue = ""
launcher.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
precondition(rows().first?.entry == fixtures[1])
press(35, .command, characters: "p")
precondition(!pins.contains(fixtures[1]))
pins.toggle(folder)
launcher.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
precondition(rows().first?.entry == folder)
press(48)
precondition(input.stringValue == "\"Fixture Folder/")
typeQuery("")
chooseAction("Unpin Folder")
precondition(pins.folders.isEmpty)
precondition(rows().isEmpty && panel.frame.height == compactHeight)
precondition(surface.cursorX == cursorStart)
precondition(scroll.documentView!.subviews.isEmpty && scroll.frame.height == 0)

func checkGrid() throws {
    let order = Array(fixtures.reversed())
    for item in order { pins.toggle(item) }
    pins.toggle(folder)
    typeQuery("")
    precondition(rows().compactMap(\.number) == Array(1...7))
    precondition(rows().map { $0.entry! } == order + [folder])
    precondition(rows()[3].frame.minY == rows()[0].frame.minY)
    precondition(rows()[4].frame.minX == rows()[0].frame.minX)
    precondition(rows()[4].frame.minY > rows()[0].frame.maxY)
    precondition(rows()[7].frame.minY > rows()[6].frame.maxY && rows()[7].number == nil)
    precondition(rows()[4].accessibilityLabel()?.contains("Command 5") == true)

    let grid = scroll.documentView as! ResultList
    func mouse(_ type: NSEvent.EventType, at i: Int) {
        let frame = rows()[i].frame
        let point = grid.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        panel.sendEvent(event)
    }
    mouse(.leftMouseDown, at: 0)
    mouse(.leftMouseDragged, at: 5)
    precondition(rows()[5].isHidden && rows()[0].entry == order[1])
    precondition(pins.applications(in: sampleCatalog) == order)
    press(53)
    mouse(.leftMouseUp, at: 5)
    precondition(!rows()[5].isHidden && rows()[0].entry == order[0])
    mouse(.leftMouseDown, at: 0)
    mouse(.leftMouseDragged, at: 5)
    mouse(.leftMouseUp, at: 7)
    precondition(pins.applications(in: sampleCatalog) == order)
    mouse(.leftMouseDown, at: 0)
    mouse(.leftMouseDragged, at: 4)
    // A rescan changing unrelated folders must not cancel an in-progress reorder.
    func rescan(_ apps: [Entry]) {
        panel.alphaValue = 0
        panel.orderFront(nil)
        launcher.setCatalog(AppCatalog(apps, homeFolders: [other]))
        panel.orderOut(nil)
        panel.alphaValue = 1
    }
    rescan(fixtures)
    mouse(.leftMouseUp, at: 5)
    var rearranged = order
    rearranged.insert(rearranged.removeFirst(), at: 5)
    precondition(rows().prefix(7).map { $0.entry! } == rearranged)
    precondition(rows().compactMap(\.number) == Array(1...7))
    precondition(Pins(defaults: defaults).applications(in: sampleCatalog) == rearranged)
    precondition(pins.folders == [folder])
    var opened: [URL] = []
    let original = launcher.openApplication
    launcher.openApplication = { opened.append($0) }
    defer { launcher.openApplication = original }
    press(22, .command, characters: "6")
    precondition(opened == [order[0].destination.url])
    opened = []
    typeQuery("")
    mouse(.leftMouseDown, at: 5)
    mouse(.leftMouseDragged, at: 2)
    mouse(.leftMouseDragged, at: 4)
    precondition(rows()[2].entry == rearranged[2] && rows()[4].isHidden)
    mouse(.leftMouseDragged, at: 0)
    mouse(.leftMouseUp, at: 0)
    precondition(pins.applications(in: sampleCatalog) == order)
    mouse(.leftMouseDown, at: 2)
    mouse(.leftMouseUp, at: 2)
    precondition(opened == [order[2].destination.url])
    opened = []
    typeQuery("")
    press(124)
    press(125)
    precondition(rows()[5].selected)
    press(125)
    precondition(rows().last!.selected)
    press(126)
    precondition(rows()[6].selected)
    press(123)
    press(35, .command, characters: "p")
    precondition(rows()[5].entry == order[6] && rows()[5].number == 6)
    precondition(!pins.contains(order[5]))

    press(26, .command, characters: "7") // A folder cannot take an app shortcut.
    precondition(opened.isEmpty)
    typeQuery(order[0].name)
    precondition(rows().first?.number == nil && rows().first?.toolTip == nil)
    press(18, .command, characters: "1")
    precondition(opened.isEmpty)
    typeQuery("")
    press(22, .command, characters: "6")
    precondition(opened == [order[6].destination.url] && rows().isEmpty)
    for item in order where pins.contains(item) { pins.toggle(item) }
    pins.toggle(folder)

    let many = (1...20).map { i in
        Entry("Pin \(i)", .application(URL(fileURLWithPath: "/Applications/Pin \(i).app")))
    }
    for item in many { pins.toggle(item) }
    launcher.setCatalog(AppCatalog(many))
    typeQuery("")
    press(18, .command, characters: "1")
    precondition(opened.count == 1)
    rescan(many)
    press(19, .command, characters: "2")
    precondition(opened.count == 2 && opened.last == many[11].destination.url)
    typeQuery("")
    press(19, .command, characters: "2")
    let release = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: 55)!
    panel.sendEvent(release)
    precondition(opened.count == 3 && opened.last == many[1].destination.url)
    typeQuery("")
    press(19, .command, characters: "2")
    press(29, .command, characters: "0")
    precondition(opened.count == 4 && opened.last == many.last!.destination.url)
    for item in many { pins.toggle(item) }
    if CommandLine.arguments.contains("--previews") {
        let apps = ["Safari", "Messages", "Mail", "Calendar", "Music", "Notes", "Maps", "Photos"].compactMap { name in
            installed.all.first { $0.name == name }
        }
        for item in apps { pins.toggle(item) }
        launcher.setCatalog(installed)
        typeQuery("")
        try snapshot("grid")
        launcher.chooseTheme(.light, save: false)
        try snapshot("grid-light")
        for item in apps { pins.toggle(item) }
    }
    typeQuery("")
}
try checkGrid()
launcher.setCatalog(installed)
launcher.chooseTheme(.dark, save: false)
precondition(!view.subviews.contains { $0 is NSButton })
precondition(input.frame.maxX > view.bounds.maxX - 30)
precondition(launcher.settingsMenu().items.contains { $0.title.contains("Start at Login") })
try snapshot("dark")
press(48)
// Offscreen results must remain reachable without creating a button for every app.
precondition(rows().map { $0.entry! } == Array(installed.all.prefix(rows().count)))
precondition(rows().count >= min(9, installed.all.count))
precondition(scroll.documentView!.frame.height == max(scroll.bounds.height, CGFloat(installed.all.count * 38 + 34)))
press(125)
precondition(rows()[1].selected)
press(126)
precondition(rows()[0].selected)
press(126)
precondition(rows().last?.selected == true && rows().last?.entry == installed.all.last)
press(125)
precondition(rows().first?.selected == true && rows().first?.entry == installed.all.first)
let large = AppCatalog((1...250).map { i in
    Entry("Result \(i)", .application(URL(fileURLWithPath: "/Applications/Result \(i).app")))
})
launcher.setCatalog(large)
typeQuery("")
let list = scroll.documentView as! ResultList
if !list.exposesAllRows { precondition(rows().count == 9) }
let firstButton = rows().first!
list.scroll(NSPoint(x: 0, y: 28 + 100 * 38))
precondition(rows().first === firstButton)
func visibleRows() -> [Row] { rows().filter { $0.frame.intersects(scroll.contentView.bounds) } }
precondition(visibleRows().first?.entry == large.all[100])
precondition(visibleRows().last?.entry == large.all[109])
let retained = visibleRows()[1]
list.scroll(NSPoint(x: 0, y: 28 + 101 * 38))
precondition(visibleRows().first === retained && retained.entry == large.all[101])
precondition(visibleRows().last?.entry == large.all[110])
press(126)
precondition(visibleRows().last?.entry == large.all.last && visibleRows().last?.selected == true)
press(35, .command, characters: "p")
precondition(pins.contains(large.all.last!) && visibleRows().last?.pinned == true)
press(35, .command, characters: "p")
precondition(!pins.contains(large.all.last!))
typeQuery("Result 134")
precondition(rows().count == 1 && rows()[0].title == "Result 134")
precondition(rows()[0].accessibilityLabel()?.contains("Result 134") == true)
typeQuery("")
let accessible = list.accessibilityChildren()!.compactMap { $0 as? Row }
precondition(accessible.map { $0.entry! } == large.all)
launcher.setCatalog(installed)
typeQuery("")
launcher.chooseTheme(.light, save: false)
press(48, .shift)
try snapshot("light")
launcher.setCatalog(sampleCatalog)
input.stringValue = fixtures[0].name
launcher.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
launcher.chooseTheme(.dark, save: false)
moveCaret(input.stringValue.utf16.count)
try snapshot("query")
precondition(rows().first?.entry == fixtures[0])
press(53)
precondition(input.stringValue.isEmpty && rows().isEmpty)
// Exercise asynchronous navigation when this checkout is in the user's searchable home.
let checkout = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
if FileSearch.entry(path: checkout.path, isFolder: true, scope: .all) != nil {
    let path = checkout.path.dropFirst(root.count + 1)
    typeQuery("\"~/\(path)/Tests/")
    typeQuery("\"~/\(path)/")
    typeQuery("\"~/\(path)/Sour")
    let deadline = Date().addingTimeInterval(5)
    while rows().isEmpty && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(rows().first?.entry?.name == "Sources")
    press(48)
    precondition(input.stringValue == "\"~/\(path)/Sources/")
    while rows().isEmpty && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(rows().contains { $0.entry?.name == "Search.swift" })
    typeQuery("\"~/\(path)/Sources/launcher")
    precondition(rows().map { $0.entry!.name } == ["Launcher.swift"])
    typeQuery("")
    precondition(rows().isEmpty)
}
// Wait past the debounce so the actual Spotlight query starts. A sandbox can
// deny the query, but even then macOS validates its predicate before returning.
let fileSearch = FileSearch()
let cases: [(String, Scope)] = [
    ("sp", .all), ("turtle", .all), ("a'\"b", .all), ("hi\\", .all),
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
print("Passed application and folder pinning, search, navigation and appearance checks. Spotlight available for \(completed)/\(cases.count) searches.")
