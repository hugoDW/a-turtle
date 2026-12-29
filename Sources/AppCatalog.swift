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

    static func load() -> AppCatalog {
        let manager = FileManager.default
        let workspace = NSWorkspace.shared
        var seen = Set<String>()
        var candidates: [URL] = []

        func add(_ candidate: URL) {
            let url = candidate.resolvingSymlinksInPath()
            if seen.insert(url.path).inserted { candidates.append(url) }
        }

        func collect(_ folder: URL, depth: Int) {
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
            // Only non-app candidates need directory metadata for recursion.
            guard let urls = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [],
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

        // Inspect bundles concurrently, retaining discovery order for equally named apps.
        let ownID = Bundle.main.bundleIdentifier
        let urls = candidates
        let indexed = OSAllocatedUnfairLock(initialState: [Entry?](repeating: nil, count: urls.count))
        DispatchQueue.concurrentPerform(iterations: urls.count) { i in
            let url = urls[i]
            guard (try? url.resourceValues(forKeys: [.isApplicationKey]))?.isApplication == true,
                  let bundle = Bundle(url: url), bundle.executableURL != nil,
                  bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true else { return }
            if let ownID, bundle.bundleIdentifier == ownID { return }
            let app = Entry(url.deletingPathExtension().lastPathComponent, .application(url))
            indexed.withLock { $0[i] = app }
        }
        let results = indexed.withLock { $0.compactMap { $0 } }

        // Spotlight can omit top-level folders. Check just the home directory on this background scan.
        let children = (try? manager.contentsOfDirectory(at: Search.home,
            includingPropertiesForKeys: Array(FileSearch.folderKeys), options: [.skipsHiddenFiles])) ?? []
        return AppCatalog(results, homeFolders: FileSearch.homeFolders(in: children))
    }
}
