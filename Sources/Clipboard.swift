import AppKit
import ImageIO

enum ClipKind: String, CaseIterable {
    case text = "Text", image = "Image", files = "File", link = "Link", email = "Email", color = "Color"

    var filter: String { self == .text ? rawValue : rawValue + "s" }

    var symbol: String {
        switch self {
        case .text: return "doc.text"
        case .image: return "photo"
        case .files: return "doc.on.doc"
        case .link: return "link"
        case .email: return "at"
        case .color: return "paintpalette"
        }
    }

    static func color(_ string: String) -> NSColor? {
        guard [4, 5, 7, 9].contains(string.utf8.count), string.first == "#",
              string.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        var hex = String(string.dropFirst())
        if hex.count <= 4 { hex = hex.map { String(repeating: $0, count: 2) }.joined() }
        if hex.count == 6 { hex += "ff" }
        guard let value = UInt32(hex, radix: 16) else { return nil }
        func channel(_ shift: Int) -> CGFloat { CGFloat((value >> shift) & 255) / 255 }
        return NSColor(srgbRed: channel(24), green: channel(16), blue: channel(8), alpha: channel(0))
    }

    static func classify(_ text: String) -> ClipKind {
        if color(text) != nil { return .color }
        guard text.utf8.count < 8192, !text.contains(where: { $0.isWhitespace }) else { return .text }
        if let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil {
            return .link
        }
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        if parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
           !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") { return .email }
        return .text
    }
}

final class Clip {
    enum Content: Equatable {
        case text(String), files([URL]), image(Data, NSPasteboard.PasteboardType)
    }

    let content: Content
    let kind: ClipKind
    let title: String
    let source: String
    let sourceIcon: NSImage?
    fileprivate(set) var date: Date
    let size: Int
    private var searchable: String
    private let ascii: Bool
    let color: NSColor?
    let formatted: [NSPasteboard.PasteboardType: Data]
    var thumbnail: NSImage?

    init?(_ items: [NSPasteboardItem], source: String, icon: NSImage? = nil, date: Date = Date()) {
        guard let first = items.first, items.count <= 100 else { return nil }
        self.source = source
        sourceIcon = icon
        self.date = date
        var extras: [NSPasteboard.PasteboardType: Data] = [:]
        let searchText: String
        if first.types.contains(.fileURL) {
            let urls = items.compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) }
            guard urls.count == items.count, urls.allSatisfy(\.isFileURL) else { return nil }
            kind = .files
            content = .files(urls)
            title = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files"
            searchText = urls.map(\.path).joined(separator: "\n")
            size = searchText.utf8.count
        } else if items.count == 1, let type = first.availableType(from: [.png, .tiff]),
                  let data = first.data(forType: type), data.count <= 8 * 1024 * 1024,
                  let image = CGImageSourceCreateWithData(data as CFData, nil),
                  let info = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                  let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0, w <= 40_000_000 / h {
            kind = .image
            content = .image(data, type)
            title = "Image (\(w)×\(h))"
            searchText = title
            size = data.count
        } else if items.count == 1, let text = first.string(forType: .string) ?? first.string(forType: .URL),
                  text.utf8.count <= 128 * 1024 {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            kind = ClipKind.classify(trimmed)
            content = .text(text)
            title = String(trimmed.prefix(160).prefix(while: { !$0.isNewline }))
            searchText = trimmed
            for type in [NSPasteboard.PasteboardType.rtf, .html, .URL] where first.types.contains(type) {
                if let data = first.data(forType: type), data.count <= 512 * 1024 { extras[type] = data }
            }
            size = text.utf8.count + extras.values.reduce(0) { $0 + $1.count }
        } else { return nil }
        color = kind == .color ? ClipKind.color(title) : nil
        formatted = extras
        searchable = Search.normalized(searchText + "\n" + source)
        ascii = searchable.utf8.allSatisfy { $0 < 128 }
    }

    func matches(_ term: String) -> Bool {
        if term.isEmpty { return true }
        // Byte search is exact on ASCII. Preserve canonical matching for Unicode snippets.
        guard ascii else { return searchable.contains(term) }
        var term = term
        return searchable.withUTF8 { text in
            term.withUTF8 { key in memmem(text.baseAddress!, text.count, key.baseAddress!, key.count) != nil }
        }
    }

    func write(to board: NSPasteboard) -> Bool {
        let item = NSPasteboardItem()
        switch content {
        case .files(let urls):
            board.clearContents()
            return board.writeObjects(urls as [NSURL])
        case .text(let string):
            guard item.setString(string, forType: .string) else { return false }
            for (type, data) in formatted { item.setData(data, forType: type) }
        case .image(let data, let type):
            guard item.setData(data, forType: type) else { return false }
        }
        board.clearContents()
        return board.writeObjects([item])
    }

    static func preview(_ data: Data, pixels: Int) -> CGImage? {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels]
        return CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary)
    }
}

// History is process-local. Only the user's recording preference is persisted.
final class ClipboardHistory {
    private static let ignoredTypes: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
        "com.apple.is-remote-clipboard", "com.agilebits.onepassword", "de.petermaurer.TransientPasteboardType",
        "com.typeit4me.clipping", "Pasteboard generator type"
    ]
    private static let ignoredApps = ["com.apple.passwords", "com.apple.keychainaccess",
        "com.agilebits.onepassword", "com.1password.", "com.bitwarden.", "org.keepassxc."]
    private let board: NSPasteboard
    private let defaults: UserDefaults?
    private var lastChange = 0
    private var timer: Timer?
    private(set) var items: [Clip] = []
    var enabled: Bool { timer != nil }
    var accessDenied: Bool {
        if #available(macOS 15.4, *) { return board.accessBehavior == .alwaysDeny }
        return false
    }
    var onChange: (() -> Void)?

    init(board: NSPasteboard = .general, defaults: UserDefaults? = nil) {
        self.board = board
        self.defaults = defaults
        if defaults?.bool(forKey: "clipboardEnabled") == true { setEnabled(true) }
    }

    deinit { timer?.invalidate() }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        defaults?.set(value, forKey: "clipboardEnabled")
        if value {
            // Start at the next copy. Never import the clipboard from before consent.
            lastChange = board.changeCount
            let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in self?.checkForChanges() }
            timer.tolerance = 0.08
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            timer?.invalidate()
            timer = nil
            items.removeAll()
        }
        onChange?()
    }

    func checkForChanges() {
        guard enabled else { return }
        let change = board.changeCount
        guard change != lastChange else { return }
        lastChange = change
        guard !accessDenied else { onChange?(); return }
        let app = board.name == .general ? NSWorkspace.shared.frontmostApplication : nil
        func excluded(_ id: String?) -> Bool {
            guard let id = id?.lowercased() else { return false }
            return Self.ignoredApps.contains(where: id.hasPrefix)
        }
        guard !excluded(app?.bundleIdentifier), let contents = board.pasteboardItems,
              let first = contents.first, contents.allSatisfy({ item in
                  !item.types.contains { Self.ignoredTypes.contains($0.rawValue) }
              }) else { return }
        var sourceApp = app
        let sourceID = first.string(forType: .init("org.nspasteboard.source"))
        if let sourceID {
            guard sourceID.utf8.count <= 512, !excluded(sourceID) else { return }
            sourceApp = sourceID.isEmpty ? nil : NSRunningApplication.runningApplications(withBundleIdentifier: sourceID).first
        }
        let source = sourceApp?.localizedName ?? sourceID ?? ""
        guard let clip = Clip(contents, source: source.isEmpty ? "Unknown" : source, icon: sourceApp?.icon),
              board.changeCount == change, enabled else { return }
        items.removeAll { $0.content == clip.content }
        items.insert(clip, at: 0)
        var bytes = 0
        for i in items.indices {
            bytes += items[i].size
            if i == 100 || bytes > 24 * 1024 * 1024 {
                items.removeSubrange(i...)
                break
            }
        }
        onChange?()
    }

    func copy(_ clip: Clip) -> Bool {
        guard let index = items.firstIndex(where: { $0 === clip }), clip.write(to: board) else { return false }
        lastChange = board.changeCount
        items.remove(at: index)
        clip.date = Date()
        items.insert(clip, at: 0)
        onChange?()
        return true
    }

    func remove(_ clip: Clip) {
        items.removeAll { $0 === clip }
        onChange?()
    }

    func clear() {
        items.removeAll()
        if enabled { lastChange = board.changeCount }
        onChange?()
    }
}
