import AppKit

struct AppCatalog {
    let all: [Entry]
    let homeFolders: [Entry]

    init(_ apps: [Entry] = [], homeFolders: [Entry] = []) {
        all = apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        self.homeFolders = homeFolders
    }

    static func load() -> AppCatalog {
        let manager = FileManager.default
        let workspace = NSWorkspace.shared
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
        // Spotlight can omit top-level folders. Check just the home directory on this background scan.
        let children = (try? manager.contentsOfDirectory(at: Search.home,
            includingPropertiesForKeys: Array(FileSearch.folderKeys), options: [.skipsHiddenFiles])) ?? []
        let folders = children.compactMap { url -> Entry? in
            guard FileSearch.isPlainFolder(url) else { return nil }
            return FileSearch.entry(path: url.path, isFolder: true, scope: .folders)
        }
        return AppCatalog(results, homeFolders: folders)
    }
}
