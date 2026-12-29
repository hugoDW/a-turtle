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
            let exact = try children.first {
                try Task.checkCancellation()
                return ($0 as NSURL).resourceValue(.nameKey) as? String == part
            } ?? children.first {
                try Task.checkCancellation()
                guard let candidate = ($0 as NSURL).resourceValue(.nameKey) as? String else { return false }
                return Search.normalized(candidate) == name
            }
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
        try Task.checkCancellation()
        let children = try visibleChildren(of: folder)
        // The parent was validated above. Only the child's name varies within this listing.
        let detail = (folder.path as NSString).abbreviatingWithTildeInPath
        var entries: [Entry] = []
        entries.reserveCapacity(children.count)
        for var url in children {
            try Task.checkCancellation()
            let resource = url as NSURL
            guard let kind = resource.resourceValue(.fileResourceTypeKey) as? URLFileResourceType,
                  kind != .symbolicLink, kind != .unknown,
                  let name = resource.resourceValue(.nameKey) as? String,
                  !name.hasPrefix("."), !name.lowercased().hasSuffix(".app"),
                  !(parts.isEmpty && name == "Library") else { continue }

            // Ask about packages only for directories. Packages are revealed like regular files.
            let isFolder = kind == .directory && resource.resourceValue(.isPackageKey) as? Bool == false
            if url.hasDirectoryPath != isFolder {
                url = URL(fileURLWithPath: url.path, isDirectory: isFolder)
            } else {
                // Opening a folder must recheck its metadata, even if it changed after this scan.
                url.removeAllCachedResourceValues()
            }
            entries.append(Entry(name, isFolder ? .folder(url) : .file(url), detail: detail))
        }
        return FolderListing(url: folder, entries: entries)
    }

    private static func visibleChildren(of folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.nameKey, .fileResourceTypeKey], options: [.skipsHiddenFiles])
    }

    // Prefer exact names, even deep in the index. Only correct an unambiguous single edit.
    static func resolve(_ name: String, candidates: [Entry]) -> URL? {
        let term = Search.normalized(name)
        let folders = candidates.filter { if case .folder = $0.destination { return true }; return false }
        let exact = folders.filter { $0.normalizedName == term }
        if let match = exact.min(by: { $0.destination.url.pathComponents.count < $1.destination.url.pathComponents.count }) {
            return match.destination.url
        }
        guard term.count >= 4 else { return nil }
        let nearby = Set(folders.compactMap { item -> URL? in
            let other = item.normalizedName
            guard abs(other.count - term.count) <= 1 else { return nil }
            let prefix = zip(term, other).prefix { $0 == $1 }.count
            let left = term.dropFirst(prefix), right = other.dropFirst(prefix)
            return left.dropFirst(left.count >= right.count ? 1 : 0) ==
                   right.dropFirst(right.count >= left.count ? 1 : 0) ? item.destination.url : nil
        })
        return nearby.count == 1 ? nearby.first : nil
    }
}

private extension NSURL {
    // Read prefetched names and types without building a resource dictionary for every child.
    func resourceValue(_ key: URLResourceKey) -> AnyObject? {
        var result: AnyObject?
        try? getResourceValue(&result, forKey: key)
        return result
    }
}
