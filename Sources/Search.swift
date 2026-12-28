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
    let directory: [String]?
    let term: String

    init(_ input: String) {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let quotes: Set<Character> = ["\"", "“", "”"]
        finder = value.first.map(quotes.contains) ?? false
        if finder {
            value.removeFirst()
            if let last = value.last, quotes.contains(last) { value.removeLast() }
        }
        text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if finder, let slash = text.lastIndex(of: "/") {
            directory = text[..<slash].split(separator: "/").map(String.init)
            term = String(text[text.index(after: slash)...])
        } else {
            directory = nil
            term = text
        }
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
        let term = normalized(query.term)
        if query.finder && query.text.isEmpty { return [] }
        var output: [Section] = []
        func section(_ title: String, _ items: [Entry]) {
            guard !items.isEmpty else { return }
            let visible = query.directory == nil ? items : Array(items.prefix(100))
            output.append(Section(title: title, entries: visible))
        }
        func ranked(_ items: [Entry]) -> [Entry] {
            if term.isEmpty {
                guard query.directory != nil else { return items }
                return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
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

        let browsing = query.directory != nil
        if !browsing && term.isEmpty && scope == .all {
            section("Applications", pins.applications(in: catalog))
            section("Folders", pins.folders)
        } else if scope == .apps {
            section("Applications", ranked(catalog.all))
        } else {
            if scope == .all && !query.finder { section("Results", ranked(catalog.all)) }
            if scope != .files {
                // Scoped results must never include unrelated pins or home folders.
                let local = !browsing && query.shouldSearchFiles(in: scope) ? catalog.homeFolders : []
                let pinned = browsing ? [] : pins.folders
                var paths = Set<String>()
                let folders = (pinned + local + matches).filter {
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
    private var listing: Task<Void, Never>?
    private var root = Search.home
    private var scope = Scope.all
    private var completion: (([Entry], Bool) -> Void)?

    func cancel() {
        listing?.cancel()
        listing = nil
        pending?.cancel()
        pending = nil
        if let query {
            NotificationCenter.default.removeObserver(self, name: nil, object: query)
            query.stop()
        }
        query = nil
        completion = nil
    }

    func browse(_ parts: [String], candidates: [Entry],
                completion: @escaping (FolderListing?) -> Void) {
        cancel()
        listing = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(65))
                let result = try FolderListing.read(parts)
                await MainActor.run {
                    if !Task.isCancelled { completion(result) }
                }
            } catch FolderListing.Failure.unknownRoot(let local) {
                await MainActor.run { [weak self] in
                    guard !Task.isCancelled, let first = parts.first else { return }
                    self?.find(first, scope: .folders, exact: true) { [weak self] hits, _ in
                        guard let url = FolderListing.resolve(first, candidates: local + candidates + hits) else {
                            completion(nil)
                            return
                        }
                        let relative = url.pathComponents.dropFirst(Search.home.pathComponents.count)
                        self?.browse(["~"] + relative + parts.dropFirst(), candidates: [], completion: completion)
                    }
                }
            } catch {
                await MainActor.run {
                    if !Task.isCancelled { completion(nil) }
                }
            }
        }
    }

    func find(_ text: String, scope: Scope, in folder: URL = Search.home, exact: Bool = false,
              completion: @escaping ([Entry], Bool) -> Void) {
        cancel()
        root = folder
        self.scope = scope
        self.completion = completion
        let task = DispatchWorkItem { [weak self] in self?.start(text, exact: exact) }
        pending = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: task)
    }

    private func start(_ text: String, exact: Bool) {
        let search = NSMetadataQuery()
        query = search
        search.searchScopes = [root]
        let format = exact ? "%K ==[cd] %@" : "%K CONTAINS[cd] %@"
        var predicates = [NSPredicate(format: format, NSMetadataItemFSNameKey, text)]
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

    static func homeFolders(in children: [URL], home: URL = Search.home) -> [Entry] {
        children.compactMap { url in
            guard isPlainFolder(url) else { return nil }
            return entry(path: url.path, isFolder: true, scope: .folders, home: home)
        }
    }

    static func entry(path: String, isFolder: Bool, scope: Scope, home: URL = Search.home) -> Entry? {
        let prefix = home.path + "/"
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
        let prefix = root.path + "/"
        for i in 0..<min(query.resultCount, 2000) {
            guard let metadata = query.result(at: i) as? NSMetadataItem,
                  let path = metadata.value(forAttribute: NSMetadataItemPathKey) as? String,
                  path.hasPrefix(prefix),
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
