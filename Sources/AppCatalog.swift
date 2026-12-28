import AppKit

// Remember successful app searches on this Mac without storing the query or any paths.
struct RecentApps {
    private let defaults: UserDefaults
    private let key = "recentAppBundleIDs"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var ids: [String] { defaults.stringArray(forKey: key) ?? [] }

    func record(_ entry: Entry, fromSearch: Bool) {
        guard fromSearch, case .application = entry.destination,
              let id = entry.bundleID, !id.isEmpty else { return }
        let updated = [id] + ids.filter { $0 != id }
        defaults.set(Array(updated.prefix(5)), forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}

struct AppCatalog {
    let all: [Entry]

    init(_ apps: [Entry] = []) {
        all = apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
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
            results.append(Entry(url.deletingPathExtension().lastPathComponent, .application(url),
                                 bundleID: bundle.bundleIdentifier))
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
        return AppCatalog(results)
    }
}
