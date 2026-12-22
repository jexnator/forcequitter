import Foundation
import Testing
@testable import Hardware

/// What the window server says about its desktops, taken apart.
struct DesktopsTests {
    private func space(_ number: Int, _ name: String?, type: Int = 0) -> [String: Any] {
        var space: [String: Any] = ["ManagedSpaceID": NSNumber(value: number), "type": NSNumber(value: type)]
        space["uuid"] = name
        return space
    }

    @Test func onlyOrdinaryDesktopsThatHaveANameCount() {
        let rows: [[String: Any]] = [
            ["Display Identifier": "A", "Current Space": space(4, "b"), "Spaces": [space(3, "a"), space(4, "b"), space(9, "film", type: 4), space(5, ""), space(6, nil)]],
            ["Display Identifier": "B", "Current Space": space(12, "wide", type: 4), "Spaces": [space(11, "c")]],
        ]
        let desktops = Desktops.read(rows)
        // The one of a full-screen window is left out, and so are two without a name to find them by.
        #expect(desktops.map(\.name) == ["a", "b", "c"] && desktops.map(\.number) == [3, 4, 11] && desktops.map(\.display) == ["A", "A", "B"])
        #expect(desktops.map(\.isInFront) == [false, true, false], "with a full-screen window in front, no desktop of that display is")
        #expect(Desktops.read([]).isEmpty && Desktops.read([["Spaces": "not a list"]]).isEmpty)
    }
}

/// Reads the desktops of the Mac the tests run on and moves nothing. Opt-in: `make test-hardware`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FORCEQUITTER_HARDWARE_TESTS"] != nil))
struct RealDesktopTests {
    @Test func thisMacSaysWhichDesktopsItHas() {
        let desktops = Desktops.all(), displays = Set(desktops.map(\.display))
        print("desktops: \(desktops.count) on \(displays.count) displays")
        #expect(Desktops.isAvailable && !desktops.isEmpty && Set(desktops.map(\.name)).count == desktops.count)
        #expect(displays.allSatisfy { display in desktops.count { $0.display == display && $0.isInFront } <= 1 })
    }
}
