import AppKit
import DesignKit
import SwiftUI
import Testing

@MainActor
@Suite struct MotionTests {
    /// Moves in both ways a view can ask for it, and writes down every value it is drawn with.
    @MainActor
    @Observable
    final class Mover {
        var isMoved = false
        var isSent = false
        @ObservationIgnored var drawn: [Double] = []
    }

    private struct Trace: ViewModifier, Animatable {
        let mover: Mover
        var animatableData: Double

        func body(content: Content) -> some View {
            let _ = mover.drawn.append(animatableData)
            content.opacity(animatableData)
        }
    }

    private struct Moving: View {
        let mover: Mover

        var body: some View {
            Text("On its own").modifier(Trace(mover: mover, animatableData: mover.isMoved ? 1 : 0)).animation(.linear(duration: 5), value: mover.isMoved)
            Text("Sent").modifier(Trace(mover: mover, animatableData: mover.isSent ? 1 : 0))
        }
    }

    @Test(arguments: [false, true]) func withReduceMotionNothingMovesHoweverItIsAskedFor(_ isStill: Bool) async {
        let mover = Mover(), view = NSHostingView(rootView: Moving(mover: mover).still(isStill))
        // Never brought to the screen: it is drawn all the same.
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 80, height: 40), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        mover.isMoved = true
        withAnimation(.linear(duration: 5)) { mover.isSent = true }
        let isUnderWay: (Double) -> Bool = { $0 > 0 && $0 < 1 }
        for _ in 0..<400 where !mover.drawn.contains(where: isUnderWay) && mover.drawn.suffix(2) != [1, 1] {
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(mover.drawn.contains(where: isUnderWay) == !isStill)
        if isStill { #expect(mover.drawn.suffix(2) == [1, 1]) }
    }
}
