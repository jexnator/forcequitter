import Foundation

/// What a scan sorts its finds into, in the order they are shown.
public enum Shelf: String, CaseIterable, Identifiable, Sendable {
    case junk, developer, apps, installers, files, duplicates, trash

    public var id: String { rawValue }

    /// Most of what lies on it comes back by itself. The rest is for its owner to decide.
    public var isRemade: Bool { self == .junk || self == .developer }
    /// What lies on it is chosen one by one, never all at once.
    public var isPicked: Bool { self == .apps || self == .files || self == .duplicates }

    public var title: String {
        switch self {
        case .junk: "System junk"
        case .developer: "Developer junk"
        case .apps: "Apps"
        case .installers: "Installers"
        case .files: "Large and old files"
        case .duplicates: "Duplicates"
        case .trash: "Trash"
        }
    }

    /// What is looked for.
    public var detail: String {
        switch self {
        case .junk: "Caches, old logs, iPhone software"
        case .developer: "Build data, packages, idle projects"
        case .apps: "Not opened for half a year, or left behind"
        case .installers: "Disk images and packages"
        case .files: "Over 50 MB, old downloads, device backups"
        case .duplicates: "The same file more than once"
        case .trash: "What you threw away already"
        }
    }

    public var symbol: String {
        switch self {
        case .junk: "sparkles"
        case .developer: "hammer"
        case .apps: "square.grid.2x2"
        case .installers: "opticaldisc"
        case .files: "doc"
        case .duplicates: "doc.on.doc"
        case .trash: "trash"
        }
    }
}

/// What becomes of something that is cleaned away.
public enum Fate: Equatable, Sendable {
    /// It is gone at once, because an app or a build makes it again when it is needed.
    case remade
    /// It goes to the Trash, from where it can be put back.
    case trashed
    /// It lies in the Trash already, and is gone for good.
    case emptied
    /// It stays, and is only shown with its size.
    case kept
}

/// One kind of thing that fills a disk.
public struct Kind: Identifiable, Equatable, Sendable {
    public let id: String
    public let shelf: Shelf
    public let title: String
    /// In a word or two, for the middle of a sentence.
    public let short: String
    /// What it is, or why it is not missed.
    public let detail: String
    public let symbol: String
    public let fate: Fate

    init(_ id: String, _ shelf: Shelf, _ title: String, short: String, _ detail: String, _ symbol: String, _ fate: Fate) {
        self.id = id
        self.shelf = shelf
        self.title = title
        self.short = short
        self.detail = detail
        self.symbol = symbol
        self.fate = fate
    }
}

public extension Kind {
    static let caches = Kind("caches", .junk, "App caches", short: "caches", "Apps fill them again", "square.stack.3d.up", .remade)
    static let logs = Kind("logs", .junk, "Old logs and crash reports", short: "old logs", "Nothing was written to them for two weeks", "doc.text", .remade)
    static let updates = Kind("updates", .junk, "iPhone and iPad software", short: "iPhone software", "Fetched again when a device needs it", "arrow.down.circle", .remade)
    static let mail = Kind("mail", .junk, "Opened mail attachments", short: "mail attachments", "The mails keep the originals", "paperclip", .trashed)
    static let inUse = Kind("in-use", .junk, "Caches of apps that are open", short: "open apps' caches", "Quit an app, and its caches can go", "lock", .kept)

    static let xcode = Kind("xcode", .developer, "Xcode build data", short: "Xcode builds", "Each project builds it again", "hammer", .remade)
    static let packages = Kind("packages", .developer, "Package downloads", short: "package downloads", "Fetched again when they are needed", "shippingbox", .remade)
    static let browsers = Kind("browsers", .developer, "Browsers for tests", short: "test browsers", "One command of the test tool fetches them again", "globe", .trashed)
    static let projects = Kind("projects", .developer, "Idle projects", short: "idle projects", "Dependencies and build data of projects untouched for two months. One command brings them back.", "moon.zzz", .trashed)
    static let simulators = Kind("simulators", .developer, "Simulator and device data", short: "device data", "Xcode fetches it again", "iphone", .trashed)
    static let builds = Kind("builds", .developer, "Gradle and Maven", short: "Gradle and Maven", "The next build fetches them again", "cube", .trashed)
    static let emulators = Kind("emulators", .developer, "Android emulators", short: "Android emulators", "Each with the apps and data in it", "candybarphone", .trashed)
    static let archives = Kind("archives", .developer, "Xcode archives", short: "Xcode archives", "What you shipped, and the key to its crash reports", "archivebox", .trashed)
    static let models = Kind("models", .developer, "AI models", short: "AI models", "Large, and fetched again when asked for", "brain", .trashed)
    static let devices = Kind("devices", .developer, "Simulators", short: "simulators", "Xcode removes them: Window, Devices and Simulators", "ipad.and.iphone", .kept)
    static let docker = Kind("docker", .developer, "Docker's disk", short: "Docker's disk", "Only Docker itself can shrink it", "externaldrive", .kept)

    static let unused = Kind("unused", .apps, "Not opened for half a year", short: "unused apps", "Each goes with what it left in the Library", "app.dashed", .trashed)
    static let others = Kind("others", .apps, "Unused, for the Finder to remove", short: "unused apps", "They belong to the whole Mac, so it takes your password", "app.dashed", .kept)
    static let orphans = Kind("orphans", .apps, "Left behind by apps that are gone", short: "leftovers", "No app on this Mac goes by these names", "questionmark.app.dashed", .trashed)

    static let installers = Kind("installers", .installers, "Disk images and packages", short: "installers", "Most of them can be downloaded again", "opticaldisc", .trashed)

    static let downloads = Kind("downloads", .files, "Old downloads", short: "old downloads", "Came more than half a year ago and were not opened since", "arrow.down.to.line", .trashed)
    static let old = Kind("old", .files, "Untouched for a year", short: "old files", "Files over 50 MB", "clock.arrow.circlepath", .trashed)
    static let large = Kind("large", .files, "Used within the year", short: "large files", "Files over 50 MB", "doc", .trashed)
    static let backups = Kind("backups", .files, "iPhone and iPad backups", short: "device backups", "Keep the latest one of each device", "iphone.gen3", .trashed)

    static let duplicates = Kind("duplicates", .duplicates, "The same file more than once", short: "duplicates", "One copy always stays", "doc.on.doc", .trashed)

    static let trash = Kind("trash", .trash, "In the Trash", short: "the Trash", "Gone for good once it is cleaned", "trash", .emptied)
}

/// When something was last of use, as far as this Mac knows, in seconds since 1970.
public enum LastUse: Equatable, Sendable {
    /// Somebody opened it.
    case opened(Int)
    /// Nobody opened it here: when it was last written to.
    case changed(Int)
    /// Nobody opened it here, and it came later than it was written.
    case added(Int)
    /// It was thrown away.
    case thrown(Int)

    public var time: Int {
        switch self {
        case .opened(let time), .changed(let time), .added(let time), .thrown(let time): time
        }
    }

    public func text(now: Int) -> String {
        let ago = Ago.text(time, now: now)
        return switch self {
        case .opened: "Opened \(ago)"
        case .changed: "Changed \(ago)"
        case .added: "Added \(ago)"
        case .thrown: "Thrown away \(ago)"
        }
    }
}

/// Something that can go: a file or a folder, with the room it takes and whatever goes with it.
public struct Junk: Identifiable, Equatable, Sendable {
    /// What stands for it: the app, the folder, the file.
    public let url: URL
    /// Exactly what leaves the disk with it.
    public let urls: [URL]
    public let title: String
    /// Where it lies, from the home folder on.
    public let place: String
    public let bytes: Int64
    public let last: LastUse?
    /// What to know before it goes: it may hold more than comes back.
    public let warning: String?
    /// While its owner is open, it stays.
    public let owner: Owner?
    /// Files with the same content carry the same mark.
    public let twin: Int?

    public var id: String { url.path }

    /// It is an app itself. Going by its name is not enough: the cache of one may be called "com.maker.app".
    public var isApp: Bool {
        if case .app(let app) = owner { app.url == url } else { false }
    }

    /// - Parameter urls: What goes, if that is not just the thing itself.
    public init(url: URL, urls: [URL]? = nil, title: String? = nil, place: String = "", bytes: Int64, last: LastUse? = nil, warning: String? = nil, owner: Owner? = nil,
                twin: Int? = nil) {
        self.url = url
        self.urls = urls ?? [url]
        self.title = title ?? url.lastPathComponent
        self.place = place
        self.bytes = bytes
        self.last = last
        self.warning = warning
        self.owner = owner
        self.twin = twin
    }

    /// The same thing after somebody measured it.
    func sized(_ size: (bytes: Int64, newest: Int?)) -> Junk {
        Junk(url: url, urls: urls, title: title, place: place, bytes: size.bytes, last: last ?? size.newest.map(LastUse.changed), warning: warning, owner: owner, twin: twin)
    }
}

/// What a scan found of one kind.
public struct Pile: Identifiable, Equatable, Sendable {
    public let kind: Kind
    /// In the order they are shown: the largest first, copies beside each other.
    public var items: [Junk]
    /// The only folders something of this pile is ever removed from.
    public let roots: [URL]

    public init(kind: Kind, items: [Junk], roots: [URL]) {
        self.kind = kind
        self.items = items
        self.roots = roots
    }

    public var id: String { kind.id }

    /// The room that can be freed. Of files with the same content one stays.
    public var bytes: Int64 {
        let all = items.reduce(0) { $0 + $1.bytes }
        return kind == .duplicates ? all - copies.reduce(0) { $0 + ($1.map(\.bytes).max() ?? 0) } : all
    }

    /// Files with the same content together, in the order they are shown. The first of each is the one to keep.
    public var copies: [[Junk]] {
        items.reduce(into: [[Junk]]()) { groups, item in
            if let twin = item.twin, groups.last?.first?.twin == twin { groups[groups.count - 1].append(item) } else { groups.append([item]) }
        }
    }

    /// What becomes of one of its things. Something with a warning is not certain to come back.
    public func fate(of item: Junk) -> Fate {
        kind.fate == .remade && item.warning != nil ? .trashed : kind.fate
    }
}
