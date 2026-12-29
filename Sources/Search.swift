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
        let quotes = "\"“”"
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
        if case .file = self { return "Show in Finder" }
        return "Open " + category
    }
}

struct Entry: Equatable {
    let name: String
    let detail: String
    let destination: Destination

    // These keys are shared across keystrokes and computed during catalog/listing construction.
    let normalizedName: String
    fileprivate let isASCII: Bool
    fileprivate let nameLength: Int
    fileprivate let nameMask: UInt64
    let folderPath: String?
    let depth: Int

    init(_ name: String, _ destination: Destination, detail: String = "") {
        self.name = name
        self.destination = destination
        self.detail = detail
        normalizedName = Search.normalized(name)
        if case .folder(let url) = destination { folderPath = url.path }
        else { folderPath = nil }
        // Folder URLs are absolute. Count separators once instead of splitting paths at every tie.
        depth = folderPath?.utf8.reduce(0) { $1 == UInt8(ascii: "/") ? $0 + 1 : $0 } ?? 0
        isASCII = normalizedName.utf8.allSatisfy { $0 < 128 }
        nameMask = Search.characterMask(normalizedName, ascii: isASCII)
        nameLength = name.count
    }

    static func == (lhs: Entry, rhs: Entry) -> Bool {
        lhs.name == rhs.name && lhs.detail == rhs.detail && lhs.destination == rhs.destination
    }
}

struct Section {
    let title: String
    let entries: [Entry]
}

enum Search {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static func normalized(_ value: String) -> String {
        // ASCII folds to lowercase except for locale-sensitive I. Keep Foundation's
        // full folding and trimming for non-ASCII text and edge whitespace.
        let bytes = value.utf8
        if let first = bytes.first, first > UInt8(ascii: " "),
           let last = bytes.last, last > UInt8(ascii: " "),
           bytes.allSatisfy({ $0 < 128 && $0 != UInt8(ascii: "I") }) {
            return value.lowercased()
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    // Canonical decomposition keeps equivalent spellings together. Shared bits only
    // cause extra scoring, never a match on their own.
    fileprivate static func characterMask(_ value: String, ascii: Bool) -> UInt64 {
        // Keep letters and digits in separate slots for numbered filenames.
        func bit(_ n: UInt32) -> UInt64 {
            if (97...122).contains(n) { return 1 &<< (n - 97) }
            if (48...57).contains(n) { return 1 &<< (26 + n - 48) }
            return 1 &<< (36 + n % 28)
        }
        if ascii { return value.utf8.reduce(0) { $0 | bit(UInt32($1)) } }
        return value.decomposedStringWithCanonicalMapping.unicodeScalars.reduce(0) { $0 | bit($1.value) }
    }

    private static func isWordByte(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) ||
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ||
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    // Scan ASCII names once without allocating words or initials. Unicode names
    // and terms use Character boundaries, including combined graphemes.
    private static func score(_ entry: Entry, _ term: String, bytes: [UInt8], singleWord: Bool) -> Int? {
        var name = entry.normalizedName
        if entry.isASCII {
            guard let first = bytes.first else { return nil }
            return name.withUTF8 { text in
                var wordStart = true
                var substring = false
                var initials = 0
                for index in text.indices {
                    let byte = text[index]
                    if byte == first && text[index...].starts(with: bytes) {
                        if index == 0 { return text.count == bytes.count ? 0 : 1 }
                        if !singleWord { return 3 }
                        if wordStart { return 2 }
                        substring = true
                    }
                    let separator = !isWordByte(byte)
                    if wordStart && !separator && bytes.indices.contains(initials) {
                        initials = byte == bytes[initials] ? initials + 1 : -1
                    }
                    wordStart = separator
                }
                if substring { return 3 }
                return initials == bytes.count ? 4 : nil
            }
        }
        if name == term { return 0 }
        if name.hasPrefix(term) { return 1 }
        let words = name.split { !$0.isLetter && !$0.isNumber }
        if words.contains(where: { $0.hasPrefix(term) }) { return 2 }
        if name.contains(term) { return 3 }
        if words.count >= 2 && String(words.compactMap(\.first)).hasPrefix(term) { return 4 }
        return nil
    }

    static func sections(query: SearchQuery, scope: Scope, catalog: AppCatalog, matches: [Entry],
                         pins: Pins, showPinnedApps: Bool = true) -> [Section] {
        if query.finder && query.text.isEmpty { return [] }
        let term = normalized(query.term)
        let browsing = query.directory != nil
        let ascii = term.utf8.allSatisfy { $0 < 128 }
        let bytes = ascii ? Array(term.utf8) : []
        let mask = characterMask(term, ascii: ascii)
        let singleWord = bytes.allSatisfy(isWordByte)
        var output: [Section] = []
        func section(_ title: String, _ items: [Entry]) {
            guard !items.isEmpty else { return }
            output.append(Section(title: title, entries: items))
        }

        func ranked(_ items: [Entry], apps: Bool = false, include: (Entry) -> Bool = { _ in true }) -> [Entry] {
            if apps && term.isEmpty && !browsing { return items }
            var paths = Set<String>()
            typealias Match = (index: Int, rank: Int, length: Int)
            func before(_ a: Match, _ b: Match) -> Bool {
                if a.rank != b.rank { return a.rank < b.rank }
                if a.length != b.length { return a.length < b.length }
                // AppCatalog is already in localized name order.
                if apps { return a.index < b.index }
                let x = items[a.index], y = items[b.index]
                if !term.isEmpty && x.folderPath != nil {
                    if x.normalizedName.utf8.elementsEqual(y.normalizedName.utf8) { return x.depth < y.depth }
                    let order = x.normalizedName.localizedStandardCompare(y.normalizedName)
                    return order == .orderedSame ? x.depth < y.depth : order == .orderedAscending
                }
                return x.name.localizedStandardCompare(y.name) == .orderedAscending
            }

            let limit = 100
            var best = [Match]()
            for i in items.indices {
                guard items[i].nameMask & mask == mask, include(items[i]) else { continue }
                guard let rank = term.isEmpty ? 0 : score(items[i], term, bytes: bytes, singleWord: singleWord) else { continue }
                let candidate: Match = (i, rank, term.isEmpty ? 0 : items[i].nameLength)
                // Only hash folder paths for candidates that could make the visible top 100.
                let full = browsing && best.count == limit
                if full && !before(candidate, best[limit - 1]) { continue }
                if let path = items[i].folderPath, !paths.insert(path).inserted { continue }
                if !browsing {
                    best.append(candidate)
                    continue
                }
                if full { best.removeLast() }

                // Insert after equal keys to preserve the order of a stable sort.
                var low = 0, high = best.count
                if let first = best.first, before(candidate, first) { high = 0 }
                while low < high {
                    let mid = (low + high) / 2
                    if before(candidate, best[mid]) { high = mid }
                    else { low = mid + 1 }
                }
                best.insert(candidate, at: low)
            }
            if !browsing && !term.isEmpty { best.sort(by: before) }
            return best.map { items[$0.index] }
        }

        if !browsing && term.isEmpty && scope == .all {
            if showPinnedApps { section("Applications", pins.applications(in: catalog)) }
            section("Folders", pins.folders)
        } else if scope == .apps {
            section("Applications", ranked(catalog.all, apps: true))
        } else {
            if scope == .all && !query.finder { section("Results", ranked(catalog.all, apps: true)) }
            if scope != .files {
                // Scoped results must never include unrelated pins or home folders.
                let local = !browsing && query.shouldSearchFiles(in: scope) ? catalog.homeFolders : []
                let pinned = browsing ? [] : pins.folders
                let candidates = browsing ? matches : pinned + local + matches
                section("Folders", ranked(candidates) { $0.folderPath != nil })
            }
            if scope != .folders {
                section("Files", ranked(matches) {
                    if case .file = $0.destination { return true }
                    return false
                })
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
                try Task.checkCancellation()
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
        // Resolving a completed folder component is independent of subsequent typing.
        if exact { DispatchQueue.main.async(execute: task) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: task) }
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
        if !search.start() { finish([], success: false) }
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
        // Filesystem separators and leading dots are individual bytes, even next to combining marks.
        let relative = path.dropFirst(prefix.count).utf8
        let parts = relative.split(separator: UInt8(ascii: "/"))
        guard let name = parts.last, let first = parts.first, !first.elementsEqual("Library".utf8),
              !parts.contains(where: { $0.first == UInt8(ascii: ".") || isApp($0) }) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: isFolder)
        let parent: String
        if home == Search.home {
            parent = parts.count == 1 ? "~" : "~/" + String(decoding: relative[..<name.startIndex].dropLast(), as: UTF8.self)
        } else {
            parent = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        }
        return Entry(String(decoding: name, as: UTF8.self), isFolder ? .folder(url) : .file(url), detail: parent)
    }

    private static func isApp(_ name: Substring.UTF8View) -> Bool {
        guard name.last == UInt8(ascii: "p") || name.last == UInt8(ascii: "P") else { return false }
        return String(decoding: name.suffix(4), as: UTF8.self).lowercased() == ".app"
    }

    @objc private func finished(_ note: Notification) {
        guard let query, note.object as? NSMetadataQuery === query else { return }
        query.disableUpdates()
        var entries: [Entry] = []
        let prefix = root.path + "/"
        // Skip excluded Library hits before requesting additional Spotlight metadata.
        let library = Search.home.path + "/Library/"
        for i in 0..<min(query.resultCount, 2000) {
            guard let metadata = query.result(at: i) as? NSMetadataItem,
                  let path = metadata.value(forAttribute: NSMetadataItemPathKey) as? String,
                  path.hasPrefix(prefix), !path.hasPrefix(library),
                  let type = metadata.value(forAttribute: NSMetadataItemContentTypeKey) as? String,
                  let item = Self.entry(path: path, isFolder: type == "public.folder", scope: scope) else { continue }
            entries.append(item)
            if entries.count == 100 { break }
        }
        query.enableUpdates()
        finish(entries, success: true)
    }

    private func finish(_ entries: [Entry], success: Bool) {
        let done = completion
        cancel()
        done?(entries, success)
    }
}
