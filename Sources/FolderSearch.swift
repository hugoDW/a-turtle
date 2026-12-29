import Foundation

struct FolderListing {
    let url: URL
    let entries: [Entry]

    enum Failure: Error { case unknownRoot([Entry]), unavailable }

    // Validate each component before descending. Never follow links, hidden folders or packages.
    static func read(_ components: [String], home: URL = Search.home) throws -> FolderListing {
        var folder = home
        let rooted = components.first == "~"
        let parts = components.dropFirst(rooted ? 1 : 0)
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            let name = Search.normalized(part)
            guard !name.isEmpty, name.unicodeScalars.first != ".", !name.hasSuffix(".app"),
                  !part.utf8.contains(UInt8(ascii: "/")), !part.utf8.contains(0),
                  !(index == 0 && name == "library") else { throw Failure.unavailable }

            // An exact component needs one metadata lookup, even in a very large parent.
            let child = folder.appendingPathComponent(part, isDirectory: true)
            if let info = try? child.resourceValues(forKeys: [.nameKey, .isHiddenKey]),
               let actual = info.name, Search.normalized(actual) == name {
                guard info.isHidden == false, FileSearch.isPlainFolder(child) else { throw Failure.unavailable }
                folder.appendPathComponent(actual, isDirectory: true)
                continue
            }
            // Fall back to the same case- and accent-insensitive matching as search.
            let children = try FileManager.default.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: [.nameKey], options: [.skipsHiddenFiles])
            let match = try children.first { url in
                try Task.checkCancellation()
                guard let candidate = (url as NSURL).resourceValue(.nameKey) as? String else { return false }
                return Search.normalized(candidate) == name
            }
            if let match, FileSearch.isPlainFolder(match) { folder = match }
            else if match == nil && index == 0 && !rooted {
                throw Failure.unknownRoot(FileSearch.homeFolders(in: children, home: home))
            } else { throw Failure.unavailable }
        }
        try Task.checkCancellation()
        var keys: [URLResourceKey] = [.nameKey, .fileResourceTypeKey]
        if prefetchPackages(in: folder) { keys.append(.isPackageKey) }
        let children = try FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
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
                  name.unicodeScalars.first != ".", !name.lowercased().hasSuffix(".app"),
                  !(parts.isEmpty && name == "Library") else { continue }

            // Packages are revealed like regular files.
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

    // Prefetching package metadata pays off above roughly 10% directories. Sample
    // file types only to choose the cheaper scan. The listing still validates every item.
    private static func prefetchPackages(in folder: URL) -> Bool {
        guard let stream = opendir(folder.path) else { return true }
        defer { closedir(stream) }
        var directories = 0
        for _ in 0..<128 {
            guard let item = readdir(stream) else { return directories > 2 }
            if item.pointee.d_type == DT_DIR { directories += 1 }
            if directories >= 10 { return true }
        }
        return false
    }

    // Prefer exact names, even deep in the index. Only correct an unambiguous single edit.
    static func resolve(_ name: String, candidates: [Entry]) -> URL? {
        let term = Search.normalized(name)
        let folders = candidates.lazy.filter { $0.folderPath != nil }
        let exact = folders.filter { $0.normalizedName == term }
        if let match = exact.min(by: { $0.depth < $1.depth }) { return match.destination.url }
        let length = term.count
        guard length >= 4 else { return nil }
        var nearby: URL?
        for item in folders {
            let other = item.normalizedName
            guard abs(other.count - length) <= 1 else { continue }
            let prefix = zip(term, other).prefix { $0 == $1 }.count
            let left = term.dropFirst(prefix), right = other.dropFirst(prefix)
            guard left.dropFirst(left.count >= right.count ? 1 : 0) ==
                  right.dropFirst(right.count >= left.count ? 1 : 0) else { continue }
            if let nearby, nearby != item.destination.url { return nil }
            nearby = item.destination.url
        }
        return nearby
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
