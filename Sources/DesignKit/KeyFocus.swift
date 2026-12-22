import Observation
import SwiftUI

/// Lets the arrow keys and Tab walk through the controls that are on screen, and Return press the
/// one they are on.
///
/// Every button, switch and slider of the shared kit puts itself on the list with the place it
/// has in the window, so a module gets this without a line of its own. Where the keys go next is
/// read off those places: down is what lies below, right is what stands next in the same row.
@MainActor
@Observable
public final class KeyFocus {
    public enum Direction: Sendable {
        case up, down, left, right
    }

    /// One control that can be reached with the keys.
    struct Target {
        /// Where it is, in the coordinates of the window, counted from the top left.
        var frame: CGRect
        var activate: @MainActor () -> Void
        /// Moves a control that has more than on and off by one step, down (-1) or up (1).
        var adjust: (@MainActor (Int) -> Void)?
        /// Stands above the page, like what a message offers: the arrows lead there, but they do
        /// not start there.
        var isAside = false

        /// In the order a page is read: row by row, each from the left.
        static func isBefore(_ lhs: Self, _ rhs: Self) -> Bool {
            (lhs.frame.midY, lhs.frame.minX) < (rhs.frame.midY, rhs.frame.minX)
        }
    }

    /// The control the keys are on. Nil while they are on none.
    public private(set) var current: UUID?
    @ObservationIgnored private var targets: [UUID: Target] = [:]
    /// Brings a control into view that lies outside of what is shown. Set by whoever owns the window.
    @ObservationIgnored public var onReveal: @MainActor (CGRect) -> Void = { _ in }

    public init() {}

    public var hasFocus: Bool { current != nil }

    /// Whether the control the keys are on has more than on and off.
    public var isAdjustable: Bool {
        current.flatMap { targets[$0]?.adjust } != nil
    }

    func place(_ id: UUID, frame: CGRect, isAside: Bool = false, activate: @escaping @MainActor () -> Void, adjust: (@MainActor (Int) -> Void)?) {
        targets[id] = Target(frame: frame, activate: activate, adjust: adjust, isAside: isAside)
    }

    func remove(_ id: UUID) {
        targets[id] = nil
        if current == id { current = nil }
    }

    /// Takes the keys off whatever they are on.
    public func clear() {
        current = nil
    }

    /// Moves the keys to the next control in a direction. False if there is none to go to.
    @discardableResult
    public func move(_ direction: Direction) -> Bool {
        let ordered = targets.sorted { Target.isBefore($0.value, $1.value) }
        guard !ordered.isEmpty else { return false }
        guard let current, let from = targets[current]?.frame else {
            // The first key lands on the first control of the page, or on the last when it goes backwards.
            let first = ordered.first { !$0.value.isAside } ?? ordered[0]
            return go(to: direction == .up || direction == .left ? ordered[ordered.count - 1].key : first.key)
        }
        let others = ordered.filter { $0.key != current }
        let next: UUID?
        switch direction {
        case .down, .up:
            let sign: CGFloat = direction == .down ? 1 : -1
            // The nearest row that way, and in it the control nearest to straight above or below.
            next = others.filter { ($0.value.frame.midY - from.midY) * sign > 6 }
                .min { lhs, rhs in
                    let left = (abs(lhs.value.frame.midY - from.midY), abs(lhs.value.frame.midX - from.midX))
                    let right = (abs(rhs.value.frame.midY - from.midY), abs(rhs.value.frame.midX - from.midX))
                    // Rows that are a hair apart count as one row.
                    return abs(left.0 - right.0) > 6 ? left.0 < right.0 : left.1 < right.1
                }?.key
        case .left, .right:
            let sign: CGFloat = direction == .right ? 1 : -1
            let inRow = others.filter { abs($0.value.frame.midY - from.midY) <= 6 && ($0.value.frame.midX - from.midX) * sign > 0 }
                .min { abs($0.value.frame.midX - from.midX) < abs($1.value.frame.midX - from.midX) }?.key
            // At the end of a row the keys go on in reading order, like a caret at the end of a line.
            let index = ordered.firstIndex { $0.key == current } ?? 0, step = direction == .right ? 1 : -1
            next = inRow ?? (ordered.indices.contains(index + step) ? ordered[index + step].key : nil)
        }
        guard let next else { return false }
        return go(to: next)
    }

    /// Moves the keys on by one control in reading order, from the very first and round again.
    @discardableResult
    public func step(by step: Int) -> Bool {
        let ordered = targets.sorted { Target.isBefore($0.value, $1.value) }.map(\.key)
        guard !ordered.isEmpty else { return false }
        let from = current.flatMap(ordered.firstIndex) ?? (step > 0 ? -1 : 0)
        return go(to: ordered[(from + step + ordered.count) % ordered.count])
    }

    private func go(to id: UUID) -> Bool {
        current = id
        if let frame = targets[id]?.frame { onReveal(frame) }
        return true
    }

    /// Presses the control the keys are on. False if they are on none.
    @discardableResult
    public func activate() -> Bool {
        guard let current, let target = targets[current] else { return false }
        target.activate()
        return true
    }

    /// Moves the control the keys are on by one step. False if it has only on and off.
    @discardableResult
    public func adjust(by step: Int) -> Bool {
        guard let current, let adjust = targets[current]?.adjust else { return false }
        adjust(step)
        return true
    }
}

/// The outline that shows which control the keys are on.
public enum KeyRing: Sendable {
    case capsule
    case rounded(CGFloat)
}

public extension View {
    /// Puts a control on the list the arrow keys walk through.
    /// - Parameters:
    ///   - isAside: Stands above the page. The keys get there, but do not start there.
    ///   - activate: What Return does while the keys are on it.
    ///   - adjust: For a control with more than on and off: one step down (-1) or up (1).
    func keyTarget(_ ring: KeyRing = .capsule, isAside: Bool = false, activate: @escaping () -> Void, adjust: ((Int) -> Void)? = nil) -> some View {
        modifier(KeyTarget(ring: ring, isAside: isAside, activate: activate, adjust: adjust))
    }
}

private struct KeyTarget: ViewModifier {
    let ring: KeyRing
    let isAside: Bool
    let activate: () -> Void
    let adjust: ((Int) -> Void)?

    /// Nil in a picture or a test, where nobody walks through anything.
    @Environment(KeyFocus.self) private var focus: KeyFocus?
    @Environment(\.isEnabled) private var isEnabled
    @State private var id = UUID()
    @State private var box = Box()

    /// What the control does, as it is at this very moment. The list keeps the box, not the
    /// closures: those are made anew whenever the view is, and an old one would act on old values.
    @MainActor
    private final class Box {
        var activate: () -> Void = {}
        var adjust: ((Int) -> Void)?
    }

    func body(content: Content) -> some View {
        content
            .overlay { outline }
            .background { place }
            .onDisappear { focus?.remove(id) }
    }

    /// Drawn only while the keys are on this control.
    @ViewBuilder private var outline: some View {
        if focus?.current == id {
            switch ring {
            case .capsule:
                Capsule(style: .circular).strokeBorder(Theme.accent, lineWidth: 2).padding(-4)
            case .rounded(let radius):
                RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2).padding(-6)
            }
        }
    }

    /// Follows where the control is in the window and keeps the list up to date.
    private var place: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            // Every time the view is made anew, the box gets what the control does now.
            let _ = keep()
            Color.clear
                .onAppear { list(frame) }
                .onChange(of: frame) { _, frame in list(frame) }
                .onChange(of: isEnabled) { _, _ in list(frame) }
        }
    }

    private func keep() {
        box.activate = activate
        box.adjust = adjust
    }

    /// A control that cannot be pressed is not on the list.
    private func list(_ frame: CGRect) {
        guard let focus else { return }
        guard isEnabled else { return focus.remove(id) }
        let press: @MainActor () -> Void = { [box] in box.activate() }
        var step: (@MainActor (Int) -> Void)?
        if adjust != nil { step = { [box] amount in box.adjust?(amount) } }
        focus.place(id, frame: frame, isAside: isAside, activate: press, adjust: step)
    }
}
