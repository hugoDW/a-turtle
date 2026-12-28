import Foundation

enum Scope: String, CaseIterable {
    case all = "All Results", apps = "Apps", files = "Files", folders = "Folders"

    func next(backward: Bool, finder: Bool = false) -> Scope {
        let options = finder ? [.all, .files, .folders] : Self.allCases
        let index = options.firstIndex(of: self) ?? 0
        return options[(index + (backward ? -1 : 1) + options.count) % options.count]
    }
}

struct SearchQuery {
    let text: String
    let finder: Bool

    init(_ input: String) {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let quotes: Set<Character> = ["\"", "“", "”"]
        finder = value.first.map(quotes.contains) ?? false
        if finder {
            value.removeFirst()
            if let last = value.last, quotes.contains(last) { value.removeLast() }
        }
        text = value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func shouldSearchFiles(in scope: Scope) -> Bool {
        scope != .apps && text.count >= (finder ? 1 : 2)
    }
}

enum Destination: Equatable {
    case application(URL), file(URL), folder(URL)

    var url: URL {
        switch self {
        case .application(let url), .file(let url), .folder(let url): return url
        }
    }

    var category: String {
        switch self {
        case .application: return "Application"
        case .file: return "File"
        case .folder: return "Folder"
        }
    }

    var action: String {
        switch self {
        case .application: return "Open Application"
        case .folder: return "Open Folder"
        case .file: return "Show in Finder"
        }
    }
}

struct Entry: Equatable {
    let name: String
    let detail: String
    let destination: Destination

    init(_ name: String, _ destination: Destination, detail: String = "") {
        self.name = name
        self.destination = destination
        self.detail = detail
    }
}

struct Section {
    let title: String
    let entries: [Entry]
}

enum Search {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func score(_ entry: Entry, _ term: String) -> Int? {
        let name = normalized(entry.name)
        if name == term { return 0 }
        if name.hasPrefix(term) { return 1 }
        let words = name.split { !$0.isLetter && !$0.isNumber }
        if words.contains(where: { $0.hasPrefix(term) }) { return 2 }
        if name.contains(term) { return 3 }
        if words.count >= 2 && String(words.compactMap(\.first)).hasPrefix(term) { return 4 }
        return nil
    }

    static func sections(query: SearchQuery, scope: Scope, catalog: AppCatalog, matches: [Entry],
                         pins: Pins) -> [Section] {
        let term = normalized(query.text)
        if query.finder && term.isEmpty { return [] }
        var output: [Section] = []
        func section(_ title: String, _ items: [Entry]) {
            if !items.isEmpty { output.append(Section(title: title, entries: items)) }
        }
        func ranked(_ items: [Entry]) -> [Entry] {
            guard !term.isEmpty else { return items }
            let scored: [(Entry, Int)] = items.compactMap { item in
                guard let rank = score(item, term) else { return nil }
                return (item, rank)
            }
            return scored.sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                if a.0.name.count != b.0.name.count { return a.0.name.count < b.0.name.count }
                if case .folder(let left) = a.0.destination, case .folder(let right) = b.0.destination {
                    let order = normalized(a.0.name).localizedStandardCompare(normalized(b.0.name))
                    if order != .orderedSame { return order == .orderedAscending }
                    return left.pathComponents.count < right.pathComponents.count
                }
                return a.0.name.localizedStandardCompare(b.0.name) == .orderedAscending
            }.map(\.0)
        }

        if term.isEmpty && scope == .all {
            section("Applications", pins.applications(in: catalog))
            section("Folders", pins.folders)
        } else if scope == .apps {
            section("Applications", ranked(catalog.all))
        } else {
            if scope == .all && !query.finder { section("Results", ranked(catalog.all)) }
            if scope != .files {
                let local = query.shouldSearchFiles(in: scope) ? catalog.homeFolders : []
                var paths = Set<String>()
                let folders = (pins.folders + local + matches).filter {
                    guard case .folder(let url) = $0.destination else { return false }
                    return paths.insert(url.path).inserted
                }
                section("Folders", ranked(folders))
            }
            if scope != .folders {
                section("Files", ranked(matches.filter {
                    if case .file = $0.destination { return true }
                    return false
                }))
            }
        }
        return output
    }
}

// One short-lived query per search. A superseded search cannot publish stale results.
final class FileSearch: NSObject {
    private var query: NSMetadataQuery?
    private var pending: DispatchWorkItem?
    private var scope = Scope.all
    private var completion: (([Entry], Bool) -> Void)?

    func cancel() {
        pending?.cancel()
        pending = nil
        if let query {
            NotificationCenter.default.removeObserver(self, name: nil, object: query)
            query.stop()
        }
        query = nil
        completion = nil
    }

    func find(_ text: String, scope: Scope, completion: @escaping ([Entry], Bool) -> Void) {
        cancel()
        self.scope = scope
        self.completion = completion
        let task = DispatchWorkItem { [weak self] in self?.start(text) }
        pending = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: task)
    }

    private func start(_ text: String) {
        let search = NSMetadataQuery()
        query = search
        search.searchScopes = [Search.home]
        var predicates = [NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, text)]
        if scope == .folders {
            predicates.append(NSPredicate(format: "%K == %@", NSMetadataItemContentTypeKey, "public.folder"))
        } else if scope == .files {
            predicates.append(NSPredicate(format: "%K != %@", NSMetadataItemContentTypeKey, "public.folder"))
        }
        // Spotlight rejects AND with just one operand. Pass the filename predicate directly.
        search.predicate = predicates.count == 1 ? predicates[0] : NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        search.notificationBatchingInterval = 0.12
        NotificationCenter.default.addObserver(self, selector: #selector(finished),
            name: .NSMetadataQueryDidFinishGathering, object: search)
        if !search.start() {
            let done = completion
            cancel()
            done?([], false)
        }
    }

    static let folderKeys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]

    static func isPlainFolder(_ url: URL) -> Bool {
        guard let info = try? url.resourceValues(forKeys: folderKeys) else { return false }
        return info.isDirectory == true && info.isPackage == false && info.isSymbolicLink == false
    }

    static func entry(path: String, isFolder: Bool, scope: Scope) -> Entry? {
        let prefix = Search.home.path + "/"
        guard path.hasPrefix(prefix), scope != .apps,
              !(isFolder && scope == .files), !(!isFolder && scope == .folders) else { return nil }
        let pieces = path.dropFirst(prefix.count).split(separator: "/")
        guard let last = pieces.last, pieces.first != "Library",
              !pieces.contains(where: { $0.hasPrefix(".") || $0.lowercased().hasSuffix(".app") }) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: isFolder)
        let parent = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        return Entry(String(last), isFolder ? .folder(url) : .file(url), detail: parent)
    }

    @objc private func finished(_ note: Notification) {
        guard let query, note.object as? NSMetadataQuery === query else { return }
        query.disableUpdates()
        var entries: [Entry] = []
        for i in 0..<min(query.resultCount, 2000) {
            guard let metadata = query.result(at: i) as? NSMetadataItem,
                  let path = metadata.value(forAttribute: NSMetadataItemPathKey) as? String,
                  let type = metadata.value(forAttribute: NSMetadataItemContentTypeKey) as? String,
                  let item = Self.entry(path: path, isFolder: type == "public.folder", scope: scope) else { continue }
            entries.append(item)
            if entries.count == 100 { break }
        }
        query.enableUpdates()
        let done = completion
        cancel()
        done?(entries, true)
    }
}
