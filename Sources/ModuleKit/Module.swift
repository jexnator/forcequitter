import SwiftUI

/// Stable name of a module, used for persistence.
public struct ModuleID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        rawValue = value
    }
}

/// Whether a module can do its job on this Mac. Always the result of probing the machine at hand
/// (is there a fan, does this display answer, does the symbol exist), never of a list of models:
/// hardware and macOS versions the code has never seen get the tier that works there.
public enum Availability: Equatable, Sendable {
    case ready
    /// Works, with less than everything. The text says what is missing and why.
    case limited(String)
    /// Cannot work here. The text says why.
    case unavailable(String)
}

/// Everything known about a module without creating it. A module that is switched off exists only
/// as this value: no object, no timer, no observer.
public struct ModuleManifest: Identifiable, Sendable {
    /// Where a module shows itself.
    public enum Placement: Sendable {
        /// It has a screen of its own and an entry in the dock.
        case dock
        /// It lives in the command palette only.
        case palette
    }

    public let id: ModuleID
    public let title: String
    /// SF Symbol for the dock.
    public let symbol: String
    /// One line that says what switching it on gets you.
    public let summary: String
    public let placement: Placement
    /// Cheap look at the machine, taken when the list of modules is shown.
    public let probe: @MainActor @Sendable () -> Availability
    public let make: @MainActor @Sendable (ModuleContext) -> any ForcequitterModule
    /// Undoes what the module changed on this Mac for good. Part of `Forcequitter --reset`.
    public let reset: @MainActor @Sendable () -> Void

    public init(id: ModuleID, title: String, symbol: String, summary: String, placement: Placement = .dock,
                probe: @escaping @MainActor @Sendable () -> Availability = { .ready },
                reset: @escaping @MainActor @Sendable () -> Void = {},
                make: @escaping @MainActor @Sendable (ModuleContext) -> any ForcequitterModule) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.summary = summary
        self.placement = placement
        self.probe = probe
        self.reset = reset
        self.make = make
    }
}

/// A sub-area of a module, shown as a chip above its content.
public struct Scope: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// The line under the mark: what there is to say right now.
public struct Headline: Equatable {
    /// One thing the user can do about it, as a text button after the detail.
    public struct Offer {
        public let title: String
        public let run: @MainActor () -> Void

        public init(_ title: String, run: @escaping @MainActor () -> Void) {
            self.title = title
            self.run = run
        }
    }

    public var title: String
    public var detail: String?
    /// Something did not go as asked.
    public var isAlert: Bool
    public var offer: Offer?
    /// How long it stands when it is announced. Long enough to read it, and longer if something
    /// went wrong or something is offered.
    public var time: TimeInterval

    public init(title: String, detail: String? = nil, isAlert: Bool = false, offer: Offer? = nil, time: TimeInterval? = nil) {
        self.title = title
        self.detail = detail
        self.isAlert = isAlert
        self.offer = offer
        self.time = time ?? (isAlert || offer != nil ? 8 : detail == nil ? 3 : 4)
    }

    public static func == (lhs: Headline, rhs: Headline) -> Bool {
        lhs.title == rhs.title && lhs.detail == rhs.detail && lhs.isAlert == rhs.isAlert && lhs.offer?.title == rhs.offer?.title
    }
}

/// A button in the composer. Return triggers the primary one, ⌘Return the secondary one.
public struct Action: Identifiable {
    public enum Role: Sendable {
        case leading, secondary, primary
    }

    public let id: String
    public let symbol: String
    /// What it does, said in the text field while the pointer is on it. Also its accessibility label.
    public let label: String
    public let role: Role
    public let isEnabled: Bool
    /// How many things the action is about to hit, shown from two upwards.
    public let count: Int
    public let run: @MainActor () -> Void

    public init(id: String, symbol: String, label: String, role: Role, isEnabled: Bool = true, count: Int = 0,
                run: @escaping @MainActor () -> Void) {
        self.id = id
        self.symbol = symbol
        self.label = label
        self.role = role
        self.isEnabled = isEnabled
        self.count = count
        self.run = run
    }
}

/// Keys the shell passes on to the module on screen.
public enum Key: Equatable, Sendable {
    case up(extending: Bool)
    case down(extending: Bool)
    case selectAll
    case escape
}

/// Something a module is changing on the system right now, such as keeping the Mac awake or
/// holding a fan speed. Shown as a chip that ends it, and ended by "Everything back to macOS".
public struct ActiveState: Identifiable {
    public let id: String
    public let symbol: String
    public let title: String
    /// A setting that was made once and stays, rather than something going on. It goes back with
    /// everything else, but a sign that is always there would soon say nothing.
    public let isLasting: Bool
    public let end: @MainActor () -> Void

    public init(id: String, symbol: String, title: String, isLasting: Bool = false, end: @escaping @MainActor () -> Void) {
        self.id = id
        self.symbol = symbol
        self.title = title
        self.isLasting = isLasting
        self.end = end
    }
}

/// A reading for the menu bar, shown next to the mark: a small gauge and a few characters that
/// are worth a glance.
public struct Indicator: Identifiable, Equatable, Sendable {
    /// A small drawing that shows a reading at a glance, before its number is read.
    public enum Gauge: Equatable, Sendable {
        /// One bar per value between 0 and 1, e.g. one per processor core. `isMinor` marks the
        /// bars that count for less and are drawn fainter.
        case bars([Double], isMinor: [Bool])
        /// A ring filled to a share.
        case ring(Double)
        /// A column filled from the bottom to a share, like a thermometer.
        case column(Double)
        /// A line through recent values between 0 and 1, oldest first.
        case trace([Double])
    }

    public let id: String
    public let text: String
    public let gauge: Gauge?
    /// The reading is out of the ordinary and is drawn in the signal colour.
    public let isAlert: Bool

    public init(id: String, text: String, gauge: Gauge? = nil, isAlert: Bool = false) {
        self.id = id
        self.text = text
        self.gauge = gauge
        self.isAlert = isAlert
    }
}

/// The contract between a feature area and the shell.
///
/// A module is created when it is switched on and released when it is switched off. In between it
/// may react to events at any time, but it gets a clock only through its `ModuleContext`, and only
/// while it is on screen. That is what keeps an idle Forcequitter at zero: the rule is enforced by
/// the context, not left to each module.
@MainActor
public protocol ForcequitterModule: AnyObject {
    /// Wires up what reacts to events. Called once, right after creation.
    func start()
    /// The module came on screen or left it. Covered by the list of modules or the palette it
    /// stays on screen and keeps its state; only its clocks pause.
    func attention(_ isOnScreen: Bool)
    /// Hands back to macOS whatever the module took over. Everything registered with the context
    /// is released right afterwards.
    func stop()

    var headline: Headline { get }
    var scopes: [Scope] { get }
    var scope: Scope.ID { get set }
    /// False for a module with nothing to search. Typing then goes straight to the command palette.
    var isSearchable: Bool { get }
    /// What the user typed into the composer while this module is on screen.
    var query: String { get set }
    /// Placeholder of the composer.
    var prompt: String { get }
    var actions: [Action] { get }
    var states: [ActiveState] { get }
    /// What the module wants shown in the menu bar right now. Empty unless the user asked for it.
    var indicators: [Indicator] { get }

    /// Another module or a link leads here and names what it is about: one of the pages, or a
    /// place that only this module knows. See `ModuleHost.way(to:_:)`.
    func visit(_ place: String)
    /// The content between header and composer.
    func view() -> AnyView
    /// What the module offers to the command palette for a query. Asked while the palette is drawn,
    /// so it answers from what the module already knows.
    func commands(matching query: String) -> [Command]
    /// Something the palette understands thanks to this module, as one would type it. Shown while
    /// nothing is typed yet.
    var example: String? { get }
    /// The palette's text changed, or the palette closed (nil). A module whose answers take time
    /// starts looking here and lets `commands(matching:)` return what has arrived so far.
    func seek(_ query: String?)
    /// Returns false for a key it has no use for.
    func handle(_ key: Key) -> Bool
}

public extension ForcequitterModule {
    func attention(_ isOnScreen: Bool) {}
    func stop() {}

    var headline: Headline { Headline(title: "") }
    var scopes: [Scope] { [] }
    var scope: Scope.ID {
        get { "" }
        set {}
    }
    var query: String {
        get { "" }
        set {}
    }
    var isSearchable: Bool { true }
    var prompt: String { "Search" }
    var actions: [Action] { [] }
    var states: [ActiveState] { [] }
    var indicators: [Indicator] { [] }

    func visit(_ place: String) { turn(to: place) }
    func view() -> AnyView { AnyView(EmptyView()) }
    func commands(matching query: String) -> [Command] { [] }
    var example: String? { nil }
    func seek(_ query: String?) {}
    func handle(_ key: Key) -> Bool { false }

    /// Turns to a page by what its tab says. A name that no page has changes nothing.
    func turn(to page: String) {
        if let found = scopes.first(where: { $0.id == page || $0.title.lowercased() == page.lowercased() }) { scope = found.id }
    }
}
