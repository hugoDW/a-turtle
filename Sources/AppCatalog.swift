import AppKit
import os

struct AppCatalog {
    let all: [Entry]
    let applicationsByPath: [String: Entry]
    let homeFolders: [Entry]

    init(_ apps: [Entry] = [], homeFolders: [Entry] = []) {
        all = apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        applicationsByPath = Dictionary(all.lazy.map { ($0.destination.url.path, $0) },
                                        uniquingKeysWith: { first, _ in first })
        self.homeFolders = homeFolders
    }

    // Recheck the directories actually scanned, including a missing ~/Applications.
    // Periodic full scans also pick up in-place changes inside existing bundles.
    private var folders: [String: (Int, Int)] = [:]
    private let created = DispatchTime.now()
    private static func stamp(_ path: String) -> (Int, Int) {
        var info = stat()
        guard stat(path, &info) == 0 else { return (0, 0) }
        return (info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec)
    }

    func refreshed() -> AppCatalog {
        if !folders.isEmpty, DispatchTime.now() < created + .seconds(60),
           folders.allSatisfy({ Self.stamp($0.key) == $0.value }) { return self }
        return Self.load()
    }

    static func load() -> AppCatalog {
        let manager = FileManager.default
        let workspace = NSWorkspace.shared
        let ownID = Bundle.main.bundleIdentifier

        func inspect(_ candidate: URL) -> Entry? {
            let url = candidate.resolvingSymlinksInPath()
            guard (try? url.resourceValues(forKeys: [.isApplicationKey]))?.isApplication == true,
                  let bundle = Bundle(url: url), bundle.executableURL != nil,
                  bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true else { return nil }
            if let ownID, bundle.bundleIdentifier == ownID { return nil }
            return Entry(url.deletingPathExtension().lastPathComponent, .application(url))
        }

        let scanned = OSAllocatedUnfairLock(initialState: [String: (Int, Int)]())
        func children(_ folder: URL) -> [URL] {
            let path = folder.path, before = stamp(path)
            scanned.withLock { $0[path] = before }
            let keys = folder == Search.home ? Array(FileSearch.folderKeys) : []
            return (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles])) ?? []
        }

        func collect(_ url: URL, depth: Int, into apps: inout [Entry]) {
            if url.pathExtension.lowercased() == "app" {
                if let app = inspect(url) { apps.append(app) }
            } else if depth > 0, FileSearch.isPlainFolder(url) {
                for child in children(url) { collect(child, depth: depth - 1, into: &apps) }
            }
        }

        // Scan independent top-level items in parallel, retaining discovery order for ties.
        let domains: FileManager.SearchPathDomainMask = [.userDomainMask, .localDomainMask, .systemDomainMask]
        let roots = manager.urls(for: .applicationDirectory, in: domains).flatMap(children)
        let indexed = OSAllocatedUnfairLock(initialState: [[Entry]](repeating: [], count: roots.count))
        DispatchQueue.concurrentPerform(iterations: roots.count) { i in
            var apps: [Entry] = []
            collect(roots[i], depth: 2, into: &apps)
            if !apps.isEmpty { indexed.withLock { [apps] in $0[i] = apps } }
        }

        var results = indexed.withLock { $0 }.flatMap { $0 }
        if let finder = workspace.urlForApplication(toOpen: Search.home).flatMap(inspect) {
            results.insert(finder, at: 0)
        }
        var seen = Set<String>()
        results.removeAll { !seen.insert($0.destination.url.path).inserted }
        var catalog = AppCatalog(results, homeFolders: FileSearch.homeFolders(in: children(Search.home)))
        catalog.folders = scanned.withLock { $0 }
        return catalog
    }
}
