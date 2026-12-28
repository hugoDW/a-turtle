import AppKit

// Read the system's existing usage metadata once per refresh, off the UI thread.
// Keep only the ordered suggestions, never a copy of the user's usage history.
struct AppCatalog {
    struct Usage {
        let count: Int
        let lastUsed: Date?
        let running: Bool

        init(count: Int = 0, lastUsed: Date? = nil, running: Bool = false) {
            self.count = max(count, 0)
            self.lastUsed = lastUsed
            self.running = running
        }

        static func read(_ url: URL, running: Bool) -> Usage {
            let item = NSMetadataItem(url: url)
            // This optional Spotlight field has no Foundation constant.
            return Usage(count: item?.value(forAttribute: "kMDItemUseCount") as? Int ?? 0,
                         lastUsed: item?.value(forAttribute: NSMetadataItemLastUsedDateKey) as? Date,
                         running: running)
        }
    }

    let all: [Entry]
    let suggestions: [Entry]

    init(_ apps: [Entry] = [], usage: (URL) -> Usage = { _ in Usage() }) {
        all = apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let scored: [(Entry, Usage)] = all.compactMap { entry in
            guard case .application(let url) = entry.destination else { return nil }
            return (entry, usage(url))
        }
        // Swift's stable sort preserves alphabetical order for equal scores.
        suggestions = scored.sorted { a, b in
            if a.1.count != b.1.count { return a.1.count > b.1.count }
            let left = a.1.lastUsed ?? .distantPast
            let right = b.1.lastUsed ?? .distantPast
            if left != right { return left > right }
            return a.1.running && !b.1.running
        }.prefix(5).map(\.0)
    }

    static func load() -> AppCatalog {
        let manager = FileManager.default
        let workspace = NSWorkspace.shared
        let running = Set(workspace.runningApplications.compactMap { $0.bundleURL?.resolvingSymlinksInPath().path })
        var seen = Set<String>()
        var results: [Entry] = []

        func add(_ candidate: URL) {
            let url = candidate.resolvingSymlinksInPath()
            guard seen.insert(url.path).inserted,
                  (try? url.resourceValues(forKeys: [.isApplicationKey]))?.isApplication == true,
                  let bundle = Bundle(url: url),
                  bundle.executableURL != nil,
                  bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true else { return }
            if let ownID = Bundle.main.bundleIdentifier, bundle.bundleIdentifier == ownID { return }
            results.append(Entry(url.deletingPathExtension().lastPathComponent, .application(url)))
        }

        func collect(_ folder: URL, depth: Int) {
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
            guard let urls = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                            options: [.skipsHiddenFiles]) else { return }
            for url in urls {
                if url.pathExtension.lowercased() == "app" {
                    add(url)
                } else if depth > 0, let info = try? url.resourceValues(forKeys: keys),
                          info.isDirectory == true, info.isSymbolicLink != true, info.isPackage != true {
                    collect(url, depth: depth - 1)
                }
            }
        }

        if let fileManager = workspace.urlForApplication(toOpen: manager.homeDirectoryForCurrentUser) {
            add(fileManager)
        }
        let domains: FileManager.SearchPathDomainMask = [.userDomainMask, .localDomainMask, .systemDomainMask]
        for folder in manager.urls(for: .applicationDirectory, in: domains) {
            collect(folder, depth: 2)
        }
        return AppCatalog(results) { Usage.read($0, running: running.contains($0.path)) }
    }
}
