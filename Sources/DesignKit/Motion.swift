import SwiftUI

public extension View {
    /// Reduce Motion, answered in one place: nothing below moves then, whichever view asks for an
    /// animation. Set at the root of the panel, so that no module has to think of it.
    func still(_ isStill: Bool) -> some View {
        transaction { change in
            guard isStill else { return }
            change.animation = nil
            // Otherwise a view further down would put its own animation back in.
            change.disablesAnimations = true
        }
    }
}
