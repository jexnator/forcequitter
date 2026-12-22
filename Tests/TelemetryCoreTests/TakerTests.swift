import Darwin
import Foundation
import Testing
@testable import ProcessesCore
@testable import TelemetryCore

@Suite struct SocketTests {
    @Test func theReportIsReadByTheNamesOfItsColumns() {
        let ports = Socket.parse("""
        ,state,
        launchd.1,,
        tcp6 ::1.8021<->*.*,Listen,
        python3.5302,,
        tcp4 *:8080<->*:*,Listen,
        tcp4 192.0.2.20:50211<->198.51.100.7:443,Established,
        Tail, Inc. Sync.812,,
        tcp6 2001:db8::20.49312<->*.*,Listen,
        """)
        #expect(ports.map(\.pid) == [1, 5302, 5302, 812], "also of a program with a comma in its name")
        #expect(ports.map(\.port) == [8021, 8080, 50211, 49_312] && ports.map(\.isListening) == [true, true, false, true] && ports.map(\.isLocal) == [true, false, false, false])

        let traffic = Socket.parse("""
        ,bytes_in,bytes_out,
        Nimbus Sync.812,5120,1024,
        tcp4 192.0.2.20:50211<->198.51.100.7:443,4096,1024,
        udp4 *:5353<->*:*,1024,,
        """)
        #expect(traffic.map(\.bytes) == [5120, 1024] && traffic.map(\.pid) == [812, 812] && traffic[0].name == "tcp4 192.0.2.20:50211<->198.51.100.7:443")
        // Another report, or none, is nobody's.
        for text in ["", "usage: nettop", ",state,", ",state,\ntcp4 *:22<->*:*,Listen,", ",state,\nnode.12,,\ntcp4 nothing<->*:*,Listen,"] { #expect(Socket.parse(text).isEmpty, "\(text)") }
    }

    @Test func thisMacIsReadWithTheSocketsOfEveryUser() {
        // launchd belongs to root and always holds a port of its own for whoever calls first.
        let ports = Socket.listening()
        #expect(ports.contains { $0.pid == 1 } && ports.allSatisfy { $0.port > 0 && $0.isListening })
        #expect(!Socket.connections().isEmpty)
    }
}

@Suite struct TakerTests {
    @Test func aCounterBecomesARatePerProcess() {
        var meter = RateMeter()
        let first = Counter(pid: 10, name: "a"), second = Counter(pid: 10, name: "b"), other = Counter(pid: 11, name: "a")
        #expect(meter.rates(of: [first: 5000], at: 100).isEmpty, "one look measures nothing")
        // Two connections of one process count together, and one that is new counts from nothing.
        #expect(meter.rates(of: [first: 7000, second: 1000, other: 400], at: 102) == [10: 1500, 11: 200])
        // A count that went down, one that stood still, a clock that did not move.
        #expect(meter.rates(of: [first: 10, other: 400], at: 104).isEmpty)
        #expect(meter.rates(of: [first: 99], at: 104).isEmpty)
    }

    private func program(_ name: String, _ pids: pid_t...) -> Program {
        Program.group(pids.map { ProcessEntry(pid: $0, parent: 1, uid: getuid(), path: "/Applications/\(name).app/Contents/MacOS/\(name)") })[0]
    }

    @Test func thoseWhoTakeMostAreNamedAndNobodyWhoTakesLittle() {
        let programs = [program("Paperboat", 10, 11), program("Lanternfish", 20), program("Keymap", 30), program("PixelShot", 40)], ids = programs.map(\.id)
        let takers = TakerMeter.takers(of: programs, loads: [ids[0]: Load(cores: 0.3, memory: 3 << 30), ids[1]: Load(cores: 1.5, memory: 90 << 20), ids[2]: Load(cores: 0.2, memory: nil), ids[3]: Load(cores: nil, memory: 1 << 30)],
                                       traffic: [10: 8_000, 11: 8_000, 20: 900, 77: 1_000_000], graphics: [20: 250_000_000, 30: 5_000_000])
        // The first two of each kind, by what all their processes take together.
        #expect(takers.processor.map(\.name) == ["Lanternfish", "Paperboat"] && takers.processor.map(\.amount) == [1.5, 0.3])
        #expect(takers.memory.map(\.name) == ["Paperboat", "PixelShot"] && takers.network == [Taker(path: ids[0], name: "Paperboat", amount: 16_000)])
        #expect(takers.graphics == [Taker(path: ids[1], name: "Lanternfish", amount: 0.25)])
        // At the first look only the memory can be told.
        let first = TakerMeter.takers(of: programs, loads: [ids[0]: Load(cores: nil, memory: 3 << 30)], traffic: [:], graphics: [:])
        #expect(first.processor.isEmpty && first.network.isEmpty && first.graphics.isEmpty && first.memory.count == 1)
    }

    @Test func thisMacNamesWhoIsBusy() async throws {
        // Something of our own that is certain to be busy.
        let burner = Process()
        burner.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        burner.standardOutput = FileHandle.nullDevice
        try burner.run()
        defer { burner.terminate() }
        let meter = TakerMeter()
        let first = await meter.takers()
        #expect(first.processor.isEmpty && first.network.isEmpty && !first.memory.isEmpty)
        try await Task.sleep(for: .milliseconds(400))
        let takers = await meter.takers()
        // Under the load of other tests it may not be among the first two, but it takes most of a core.
        #expect(!takers.processor.isEmpty && takers.processor[0].amount > 0.1)
        for kind in [takers.processor, takers.graphics, takers.memory, takers.network] { #expect(kind.count <= 2 && kind.allSatisfy { !$0.name.isEmpty && $0.path.hasPrefix("/") }) }
    }

    @Test func aServiceOfMacOSIsKnownByWhoHoldsItsPort() {
        func service(_ path: String, _ port: UInt16) -> SystemService? { ListeningPort(port: port, pid: 1, path: path, isLocal: false).service }
        #expect(service("/sbin/launchd", 22) == .remoteLogin && service("/sbin/launchd", 445) == .fileSharing && service("/sbin/launchd", 5900) == .screenSharing)
        #expect(service("/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter", 7000) == .airPlay && service("/usr/libexec/rapportd", 49_312) == .handoff)
        // The same port in somebody else's hands is not that service.
        #expect(service("/opt/homebrew/bin/node", 5000) == nil && service("/opt/homebrew/bin/sshd", 22) == nil && service("/sbin/launchd", 8021) == nil)
        for service in SystemService.allCases { #expect(service.page.hasPrefix("com.apple.") && service.page.hasSuffix("-Settings.extension")) }
    }
}
