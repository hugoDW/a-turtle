import Foundation

// Local, explicit choices only. Never launch an app directly from a saved path.
final class Pins {
    private let defaults: UserDefaults
    private let appKey = "pinnedApplicationPaths"
    private let folderKey = "pinnedFolderPaths"
    private var appPaths: [String]
    private var folderPaths: [String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Discard the previous version's automatic history without converting it to pins.
        defaults.removeObject(forKey: "recentAppBundleIDs")
        appPaths = defaults.stringArray(forKey: appKey) ?? []
        folderPaths = defaults.stringArray(forKey: folderKey) ?? []
    }

    func contains(_ entry: Entry) -> Bool {
        switch entry.destination {
        case .application(let url): return appPaths.contains(url.path)
        case .folder(let url): return folderPaths.contains(url.path)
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
            defaults.set(folderPaths, forKey: folderKey)
        default: break
        }
    }

    private static func toggle(_ path: String, in paths: inout [String]) {
        if let index = paths.firstIndex(of: path) { paths.remove(at: index) }
        else { paths.append(path) }
    }

    func applications(in catalog: AppCatalog) -> [Entry] {
        appPaths.compactMap { path in catalog.all.first { $0.destination.url.path == path } }
    }

    var folders: [Entry] {
        folderPaths.compactMap { FileSearch.entry(path: $0, isFolder: true, scope: .folders) }
    }
}
