import Darwin
import Foundation
import Testing
import TestSupport
@testable import ForcequitterCore

@Suite struct ObstacleTests {
    private let me: uid_t = 501

    private func process(_ pid: pid_t, _ path: String, uid: uid_t) -> ProcessEntry {
        ProcessEntry(pid: pid, parent: 1, uid: uid, path: path)
    }

    @Test func nothingLeftMeansNoObstacle() {
        #expect(Obstacle.of([], refused: [], sender: me) == nil)
        #expect(Obstacle.of([], refused: [7], sender: 0) == nil)
    }

    @Test func aRefusalFromAnotherUsersProcessIsAMatterOfPrivilege() {
        let daemon = process(10, "/Library/Vendor/daemon", uid: 0)
        #expect(Obstacle.of([daemon], refused: [10], sender: me) == .privilege)
    }

    @Test func aRefusalThatUnixWouldAllowIsAShield() {
        let agent = process(20, "/Library/Vendor/Agent.app/Contents/MacOS/Agent", uid: me)
        let daemon = process(10, "/Library/Vendor/daemon", uid: 0)
        // My own process refuses my signal.
        #expect(Obstacle.of([agent], refused: [20], sender: me) == .shielded)
        // Anything refuses root.
        #expect(Obstacle.of([daemon], refused: [10], sender: 0) == .shielded)
        #expect(Obstacle.of([agent], refused: [20], sender: 0) == .shielded)
        // One shielded process decides the verdict for the program, even next to plain root daemons.
        #expect(Obstacle.of([agent, daemon], refused: [10, 20], sender: me) == .shielded)
    }

    @Test func whatDiedAndCameBackWasRevived() {
        let fresh = process(30, "/Applications/Phoenix.app/Contents/MacOS/Phoenix", uid: me)
        #expect(Obstacle.of([fresh], refused: [], sender: me) == .revived)
        #expect(Obstacle.of([fresh], refused: [29], sender: 0) == .revived)
    }

    @Test func systemExtensionsAreTheirOwnCase() {
        let filter = process(40, "/Library/SystemExtensions/0B3F/com.vendor.filter.systemextension/Contents/MacOS/com.vendor.filter", uid: 0)
        let driver = process(41, "/Library/SystemExtensions/1C2D/com.vendor.hid.dext/com.vendor.hid", uid: 0)
        #expect(Location.isSystemExtension(filter.path) && Location.isSystemExtension(driver.path))
        #expect(!Location.isSystemExtension("/Applications/Vendor.app/Contents/MacOS/Vendor"))
        // Whether they refuse or come back, the way to stop them is the same.
        #expect(Obstacle.of([filter], refused: [40], sender: me) == .systemExtension)
        #expect(Obstacle.of([filter, driver], refused: [], sender: 0) == .systemExtension)
        // Next to an ordinary process the ordinary rules apply.
        #expect(Obstacle.of([filter, process(42, "/Library/Vendor/daemon", uid: 0)], refused: [42], sender: 0) == .shielded)
    }

    @Test func aPrivilegedRunReplacesTheVerdictOfTheFirst() {
        var first = Outcome()
        first.killed = 1
        first.denied = [10]
        first.remaining = 1
        first.obstacle = .privilege

        var asRoot = Outcome()
        asRoot.killed = 1
        var merged = first
        merged.merge(asRoot)
        #expect(merged.killed == 2 && merged.remaining == 0 && merged.obstacle == nil)

        // A helper built before obstacles existed reports only numbers. What refused root is shielded.
        var legacy = Outcome()
        legacy.denied = [10]
        legacy.remaining = 1
        merged = first
        merged.merge(legacy)
        #expect(merged.obstacle == .shielded)
        legacy.denied = []
        merged = first
        merged.merge(legacy)
        #expect(merged.obstacle == .revived)
    }

    @Test func aRealRunReportsNoObstacleWhenEverythingDied() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.launch()
        #expect(eventually { !fixture.running.isEmpty })
        let outcome = Terminator.run(fixture.target, .quit)
        #expect(outcome.remaining == 0 && outcome.obstacle == nil && outcome.guardian == nil)
    }
}

@Suite struct SignatureTests {
    @Test func readsVendorNamesOffCertificates() {
        #expect(Signature.vendor(fromCertificate: "Developer ID Application: Example Corp (A1B2C3D4E5)") == "Example Corp")
        #expect(Signature.vendor(fromCertificate: "Developer ID Application: Acme (Europe) GmbH (ABCDE12345)") == "Acme (Europe) GmbH")
        #expect(Signature.vendor(fromCertificate: "macOS Software Signing") == "macOS Software Signing")
    }

    @Test func softwareThatShipsWithMacOSHasNoTeam() throws {
        let signature = try #require(Signature(path: "/bin/ls"))
        #expect(signature.team == nil)
        #expect(!signature.isEndpointSecurityClient)
        #expect(Signature(path: "/nonexistent/program") == nil)
    }

    @Test func findsTheEndpointSecurityEntitlementInASignature() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(Signature(path: fixture.executable)?.isEndpointSecurityClient == false)

        // The entitlement only has to be in the signature to be read; the binary is never started.
        let entitlements = fixture.bundle + ".entitlements"
        let plist: [String: Any] = [Signature.endpointSecurity: true]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: URL(fileURLWithPath: entitlements))
        defer { try? FileManager.default.removeItem(atPath: entitlements) }
        let codesign = try run("/usr/bin/codesign", ["--force", "--sign", "-", "--entitlements", entitlements, fixture.executable])
        codesign.waitUntilExit()
        #expect(codesign.terminationStatus == 0)

        let signature = try #require(Signature(path: fixture.executable))
        #expect(signature.isEndpointSecurityClient)
        #expect(signature.team == nil)
    }

    @Test func aProgramThatIsNotRunningHasNoGuardian() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(Guardian.name(shielding: fixture.target) == nil)
    }
}
