import Foundation

// Local, explicit choices only. Never launch an app directly from a saved path.
final class Pins {
    private let defaults: UserDefaults
    private let appKey = "pinnedApplicationPaths"
    private let folderKey = "pinnedFolderPaths"
    private var appPaths: [String]
    private var folderPaths: [String]
    private(set) var folders: [Entry]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Discard the previous version's automatic history without converting it to pins.
        defaults.removeObject(forKey: "recentAppBundleIDs")
        appPaths = defaults.stringArray(forKey: appKey) ?? []
        folderPaths = defaults.stringArray(forKey: folderKey) ?? []
        folders = Self.folderEntries(folderPaths)
    }

    func contains(_ entry: Entry) -> Bool {
        switch entry.destination {
        case .application(let url): return !appPaths.isEmpty && appPaths.contains(url.path)
        case .folder(let url): return !folderPaths.isEmpty && folderPaths.contains(url.path)
        default: return false
        }
    }

    func toggle(_ entry: Entry) {
        switch entry.destination {
        case .application(let url):
            Self.toggle(url.path, in: &appPaths)
            defaults.set(appPaths, forKey: appKey)
        case .folder(let url):
            Self.toggle(url.path, in: &folderPaths)
            folders = Self.folderEntries(folderPaths)
            defaults.set(folderPaths, forKey: folderKey)
        default: break
        }
    }

    private static func toggle(_ path: String, in paths: inout [String]) {
        if let index = paths.firstIndex(of: path) { paths.remove(at: index) }
        else { paths.append(path) }
    }

    func applications(in catalog: AppCatalog) -> [Entry] {
        appPaths.compactMap { catalog.applicationsByPath[$0] }
    }

    // Resolve both positions by path. Unavailable apps may still occupy slots in storage.
    func moveApplication(_ item: Entry, to target: Entry) {
        guard case .application(let url) = item.destination,
              case .application(let other) = target.destination,
              let from = appPaths.firstIndex(of: url.path),
              let to = appPaths.firstIndex(of: other.path), from != to else { return }
        let path = appPaths.remove(at: from)
        appPaths.insert(path, at: to)
        defaults.set(appPaths, forKey: appKey)
    }

    private static func folderEntries(_ paths: [String]) -> [Entry] {
        paths.compactMap { FileSearch.entry(path: $0, isFolder: true, scope: .folders) }
    }
}
