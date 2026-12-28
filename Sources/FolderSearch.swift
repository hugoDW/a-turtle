import Foundation

struct FolderListing {
    let url: URL
    let entries: [Entry]

    enum Failure: Error { case unknownRoot([Entry]), unavailable }

    // Only descend into visible, ordinary folders. Never interpret user input as a filesystem path.
    static func read(_ components: [String], home: URL = Search.home) throws -> FolderListing {
        var folder = home
        var parts = components[...]
        let rooted = parts.first == "~"
        if rooted { parts.removeFirst() }
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            let name = Search.normalized(part)
            guard !name.isEmpty, !name.hasPrefix("."), !name.hasSuffix(".app"),
                  !(index == 0 && name == "library") else { throw Failure.unavailable }
            let children = try visibleChildren(of: folder)
            let exact = children.first { $0.lastPathComponent == part }
                ?? children.first { Search.normalized($0.lastPathComponent) == name }
            if let exact {
                guard FileSearch.isPlainFolder(exact) else { throw Failure.unavailable }
                folder = exact
            } else if index == 0 && !rooted {
                // The app catalog may still be loading. Use the home directory we just read.
                throw Failure.unknownRoot(FileSearch.homeFolders(in: children, home: home))
            } else {
                throw Failure.unavailable
            }
        }
        let children = try visibleChildren(of: folder)
        var entries: [Entry] = []
        for url in children {
            try Task.checkCancellation()
            guard let info = try? url.resourceValues(forKeys: FileSearch.folderKeys),
                  info.isSymbolicLink == false, let directory = info.isDirectory,
                  let item = FileSearch.entry(path: url.path, isFolder: directory && info.isPackage == false,
                                              scope: .all, home: home) else { continue }
            entries.append(item)
        }
        return FolderListing(url: folder, entries: entries)
    }

    private static func visibleChildren(of folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(FileSearch.folderKeys),
                                                    options: [.skipsHiddenFiles])
    }

    // Prefer exact names, even deep in the index. Only correct an unambiguous single edit.
    static func resolve(_ name: String, candidates: [Entry]) -> URL? {
        let term = Search.normalized(name)
        let folders = candidates.filter { if case .folder = $0.destination { return true }; return false }
        let exact = folders.filter { Search.normalized($0.name) == term }
        if let match = exact.min(by: { $0.destination.url.pathComponents.count < $1.destination.url.pathComponents.count }) {
            return match.destination.url
        }
        guard term.count >= 4 else { return nil }
        let nearby = Set(folders.compactMap { item -> URL? in
            let other = Search.normalized(item.name)
            guard abs(other.count - term.count) <= 1 else { return nil }
            let prefix = zip(term, other).prefix { $0 == $1 }.count
            let left = term.dropFirst(prefix), right = other.dropFirst(prefix)
            return left.dropFirst(left.count >= right.count ? 1 : 0) ==
                   right.dropFirst(right.count >= left.count ? 1 : 0) ? item.destination.url : nil
        })
        return nearby.count == 1 ? nearby.first : nil
    }
}
