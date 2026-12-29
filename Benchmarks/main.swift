import AppKit

// Run on the main thread, including autorelease cleanup but excluding fixture creation.
func measure(_ name: String, samples: Int = 15, _ work: () throws -> Int) rethrows {
    let expected = try autoreleasepool(invoking: work)
    var times: [Double] = []
    for _ in 0..<samples {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = try autoreleasepool(invoking: work)
        times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        precondition(result == expected)
    }
    print(name, String(format: "%.3f ms median", times.sorted()[samples / 2]), "(\(expected) results)")
}

NSApplication.shared.setActivationPolicy(.accessory)
let suite = "benchmark." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let pins = Pins(defaults: defaults)
let checkout = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let base = checkout.appendingPathComponent(".build/" + suite, isDirectory: true)
let names = ["Calendar", "Calculator", "Mail", "Music", "Notes", "Visual Studio Code", "Safari",
             "Maps", "Camera", "Photo Editor", "Contacts", "Terminal", "Arc", "Keynote", "Weather"]
let apps = (0..<300).map { i in
    let name = names[i % names.count] + " \(i / names.count)"
    return Entry(name, .application(base.appendingPathComponent(name + ".app", isDirectory: true)))
}
let catalog = AppCatalog(apps)
let terms = ["c", "ca", "cal", "calc"]
measure("Rank 300 apps, four keystrokes") {
    terms.reduce(0) { count, term in
        count + Search.sections(query: SearchQuery(term), scope: .all, catalog: catalog, matches: [],
                                pins: pins).flatMap(\.entries).count
    }
}

// Exercise the panel's input handler. Painting is optional and Spotlight runs asynchronously.
let launcher = Launcher(pins: pins)
launcher.setCatalog(catalog)
let view = launcher.panel.contentView!
let field = view.subviews.compactMap { $0 as? NSTextField }.first!
let scroll = view.subviews.compactMap { $0 as? NSScrollView }.first!
func typeQuery(_ text: String) {
    field.stringValue = text
    launcher.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
}
func updatePanel(drawInto image: NSBitmapImageRep? = nil) -> Int {
    for term in terms {
        typeQuery(term)
        if let image {
            view.layoutSubtreeIfNeeded()
            view.cacheDisplay(in: view.bounds, to: image)
        }
    }
    return scroll.documentView!.subviews.compactMap { $0 as? Row }
        .filter { $0.frame.intersects(scroll.contentView.bounds) }.count
}
measure("Update panel, four keystrokes") { updatePanel() }
let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
measure("Update and draw panel offscreen, four keystrokes") { updatePanel(drawInto: bitmap) }
let installed = AppCatalog.load()
launcher.setCatalog(installed)
measure("Update and draw installed apps offscreen, four keystrokes") { updatePanel(drawInto: bitmap) }
for app in installed.all.prefix(8) { pins.toggle(app) }
typeQuery("")
let homeBitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
measure("Rebuild and draw pinned home after dismissal") {
    launcher.hide()
    typeQuery("")
    view.layoutSubtreeIfNeeded()
    view.cacheDisplay(in: view.bounds, to: homeBitmap)
    return scroll.documentView!.subviews.compactMap { $0 as? Row }.count
}
for app in installed.all.prefix(8) { pins.toggle(app) }
launcher.setCatalog(catalog)
typeQuery("c")
let list = scroll.documentView!
measure("Scroll 100 rows, one at a time") {
    list.scroll(.zero)
    for i in 1...100 { list.scroll(NSPoint(x: 0, y: 28 + CGFloat(i * 38))) }
    return list.subviews.compactMap { $0 as? Row }.filter { $0.frame.intersects(scroll.contentView.bounds) }.count
}
typeQuery("")
for app in apps.suffix(8) { pins.toggle(app) }
measure("Refresh home, eight pins") {
    typeQuery("")
    return scroll.documentView!.subviews.compactMap { $0 as? Row }.count
}
for app in apps.suffix(8) { pins.toggle(app) }

// Keep the pointer inside the viewport. Escape cancels the preview without saving a change.
for app in apps.prefix(100) { pins.toggle(app) }
typeQuery("")
let gridRows = list.subviews.compactMap { $0 as? Row }.sorted { $0.tag < $1.tag }
// Skip this workload when benchmarking a revision before the grid existed.
if gridRows.count >= 16, gridRows[0].frame.width < scroll.bounds.width / 2 {
    let slots = gridRows.map { row in
        row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
    }
    func mouse(_ type: NSEvent.EventType, _ slot: Int) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: slots[slot], modifierFlags: [], timestamp: 0,
            windowNumber: launcher.panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: launcher.panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: 53)!
    let drag = [mouse(.leftMouseDown, 0)] + (1...15).map { mouse(.leftMouseDragged, $0) } + [escape]
    measure("Drag across 15 slots with 100 pins") {
        for event in drag { launcher.panel.sendEvent(event) }
        return list.subviews.compactMap { $0 as? Row }.filter { !$0.isHidden }.count
    }
}
for app in apps.prefix(100) { pins.toggle(app) }

let folder = base.appendingPathComponent("Downloads", isDirectory: true)
let files = (0..<10_000).map { i in
    let name = (i % 3 == 0 ? "Report " : "Document ") + "\((i * 7919) % 10_000).pdf"
    return Entry(name, .file(folder.appendingPathComponent(name, isDirectory: false)), detail: "~/Downloads")
}
for term in ["", "rep", "report 123"] {
    let query = SearchQuery("\"Downloads/" + term)
    measure("Rank 10,000 files for \(query.text)", samples: 9) {
        Search.sections(query: query, scope: .all, catalog: catalog, matches: files, pins: pins)
            .flatMap(\.entries).count
    }
}

let multilingual = (0..<10_000).map { i in
    let name = (i % 100 == 0 ? "日本語" : i % 2 == 0 ? "文件" : "Document") + " \(i)"
    let url = folder.appendingPathComponent(name, isDirectory: i % 3 == 0)
    return Entry(name, i % 3 == 0 ? .folder(url) : .file(url))
}
let unicodeQuery = SearchQuery("\"Downloads/日本")
measure("Search 10,000 multilingual files and folders", samples: 9) {
    Search.sections(query: unicodeQuery, scope: .all, catalog: catalog, matches: multilingual, pins: pins)
        .flatMap(\.entries).count
}

try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: base) }
for file in files.prefix(1000) { try Data().write(to: file.destination.url) }
let listing = try FolderListing.read(["Downloads"], home: base)
precondition(listing.entries.count == 1000)
try measure("Read 1,000 files from disk", samples: 9) {
    try FolderListing.read(["Downloads"], home: base).entries.count
}

for i in 1...250 {
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("Folder \(i)"),
                                            withIntermediateDirectories: false)
}
try measure("Read 1,000 files and 250 folders from disk", samples: 9) {
    try FolderListing.read(["Downloads"], home: base).entries.count
}

measure("Reload installed apps", samples: 9) { AppCatalog.load().all.count }

// Folder browsing is restricted to visible directories under the user's home.
let sources = checkout.appendingPathComponent("Sources", isDirectory: true)
if FileSearch.entry(path: sources.path, isFolder: true, scope: .folders) != nil {
    let parts = ["~"] + sources.pathComponents.dropFirst(Search.home.pathComponents.count)
    let search = FileSearch()
    measure("Browse Sources asynchronously", samples: 9) {
        var count: Int?
        search.browse(parts, candidates: []) { listing in
            count = listing?.entries.count
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopRunInMode(.defaultMode, 5, false)
        return count!
    }
}
