import Foundation
import ForcequitterKit
import Testing
@testable import ProcessesCore

@Suite struct StorageTests {
    @Test func blocklistRoundTrips() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)/nested/blocklist.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent()) }
        let blocklist = Blocklist(file: file)
        #expect(blocklist.load().isEmpty)

        let rules = [
            BlockRule(target: Target(path: "/Applications/Foo.app"), name: "Foo", bundleID: "com.vendor.foo",
                      since: Date(timeIntervalSince1970: 1_800_000_000),
                      services: [LaunchdService(domain: "gui/501", label: "com.vendor.foo.agent")], strikes: 3),
            BlockRule(target: Target(path: "/Library/Vendor/daemon"), name: "daemon", bundleID: nil,
                      since: Date(timeIntervalSince1970: 1_800_000_100)),
        ]
        try blocklist.save(rules)
        #expect(blocklist.load() == rules)
    }

    @Test func aDamagedBlocklistLoadsAsEmpty() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("{ not json".utf8).write(to: file)
        #expect(Blocklist(file: file).load().isEmpty)
    }

    @Test func aCallKeepsTheShapeOlderHelpersRead() throws {
        // A helper from before the envelope decodes exactly this JSON. As long as the shape holds,
        // an app update never meets a helper it cannot talk to.
        let call = ProcessesCall.terminate(Target(path: "/Applications/Foo.app"), .block)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        #expect(String(decoding: try encoder.encode(call), as: UTF8.self)
            == #"{"terminate":{"_0":{"path":"/Applications/Foo.app"},"_1":"block"}}"#)
        #expect(ProcessesCall.namespace == "processes")

        // Restoring only ever touches the system domain, whatever the app sends.
        let foreign = LaunchdService(domain: "gui/501", label: "com.vendor.agent")
        #expect(ProcessesCall.restore([foreign]).perform().services.isEmpty)
        // An invalid target is refused before anything is signalled.
        #expect(ProcessesCall.terminate(Target(path: "/sbin/launchd"), .kill).perform().killed == 0)
    }

    @Test func aJobIsLoadedAgainOnlyFromTheFileItHadWhereLaunchdReadsJobs() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appending(path: "home").path, agents = home + "/Library/LaunchAgents", bundle = root.appending(path: "Tool.app").path
        try FileManager.default.createDirectory(atPath: agents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: bundle + "/Contents/Library/LaunchAgents", withIntermediateDirectories: true)
        func write(_ label: String, to file: String) throws {
            try PropertyListSerialization.data(fromPropertyList: ["Label": label, "Program": "/usr/bin/true"], format: .xml, options: 0).write(to: URL(fileURLWithPath: file))
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
        }
        let service = LaunchdService(domain: "gui/501", label: "com.vendor.agent"), file = agents + "/com.vendor.agent.plist"
        try write(service.label, to: file)
        let job = Unloaded(service: service, file: file, digest: Launchd.digest(of: file), program: "/usr/bin/true")
        func objection(_ job: Unloaded, bundle: String? = nil) -> Refusal.Reason? { Launchd.objection(to: job, home: home, bundle: bundle) }
        #expect(objection(job) == nil && job.digest?.count == 64)

        // Changed since, even by a byte, or describing another job: not the file that was unloaded.
        try (String(contentsOfFile: file, encoding: .utf8) + " ").write(toFile: file, atomically: true, encoding: .utf8)
        #expect(objection(job) == .changed)
        try write("com.vendor.other", to: file)
        #expect(objection(Unloaded(service: service, file: file, digest: Launchd.digest(of: file), program: nil)) == .changed)
        // Gone, or never noted with a file: nothing to hand to launchd.
        try FileManager.default.removeItem(atPath: file)
        #expect(objection(job) == .gone && objection(Unloaded(service: service, file: nil, digest: nil, program: nil)) == .gone)

        // Outside the folders launchd reads jobs from, whatever the path is made to look like.
        let stray = root.appending(path: "stray.plist").path
        try write(service.label, to: stray)
        func noted(_ file: String, in domain: String = "gui/501") -> Unloaded {
            Unloaded(service: LaunchdService(domain: domain, label: service.label), file: file, digest: Launchd.digest(of: stray), program: nil)
        }
        #expect(objection(noted(stray)) == .unsafe && objection(noted(agents + "/../../../stray.plist")) == .unsafe)
        #expect(objection(noted(agents + "/job.txt")) == .unsafe)
        // A job of the whole Mac comes from the Mac's own folder and from nowhere in a home folder.
        try write(service.label, to: file)
        #expect(objection(noted(file, in: "system")) == .unsafe && objection(noted(file)) == nil)
        // The program's own bundle counts as a place, when that program is the one that was ended.
        let inside = bundle + "/Contents/Library/LaunchAgents/com.vendor.agent.plist"
        try write(service.label, to: inside)
        #expect(objection(noted(inside)) == .unsafe && objection(noted(inside), bundle: bundle) == nil)
        // A link is not followed, and a file others may write is not trusted.
        let link = agents + "/link.plist"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: stray)
        #expect(objection(noted(link)) == .unsafe)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: file)
        #expect(objection(noted(file)) == .unsafe)
        // In the Mac's own folders the file has to be root's, which nothing a test writes is.
        #expect(objection(noted("/Library/LaunchAgents/com.vendor.agent.plist")) == .gone)
        // A label that would address a whole domain never reaches launchctl.
        #expect(Launchd.load(Unloaded(service: LaunchdService(domain: "gui/501", label: "a/b"), file: file, digest: "", program: nil), home: home) == .gone)
        #expect(!Launchd.isLoaded(LaunchdService(domain: "gui/501", label: "")))
    }

    @Test func theHelperLoadsAgainOnlyWhatItUnloadedItself() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString).unloaded")
        defer { try? FileManager.default.removeItem(at: file) }
        let notes = Unloadings(file: file)
        #expect(notes.load().isEmpty)
        let daemon = Unloaded(service: LaunchdService(domain: "system", label: "com.vendor.daemon"), file: "/Library/LaunchDaemons/com.vendor.daemon.plist", digest: "aa", program: nil)
        let other = Unloaded(service: LaunchdService(domain: "system", label: "com.vendor.other"), file: nil, digest: nil, program: nil)
        notes.add([daemon, other])
        notes.add([])
        #expect(notes.load() == [daemon, other])
        // A later note of the same job takes the place of the earlier one; nobody but its owner may write the notes.
        let later = Unloaded(service: daemon.service, file: daemon.file, digest: "bb", program: nil)
        notes.add([later])
        #expect(notes.load() == [other, later])
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) == 0o644)

        // Asked for a job it has no note of, the helper refuses by name and touches nothing.
        let unknown = ProcessesCall.reload(["com.vendor.never", "a/b"]).perform(notes: notes)
        #expect(unknown.loaded == [] && unknown.refused == [Refusal(label: "com.vendor.never", reason: .unknown), Refusal(label: "a/b", reason: .unknown)])
        // One it has a note of is checked like any other: this one's file is not there.
        let gone = ProcessesCall.reload(["com.vendor.daemon", "com.vendor.other"]).perform(notes: notes)
        #expect(gone.loaded == [] && gone.refused?.map(\.reason) == [.gone, .gone] && notes.load().count == 2)
        notes.remove([other.service])
        #expect(notes.load() == [later])
        // The call keeps a shape of its own, and every reason has words.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(String(decoding: try encoder.encode(ProcessesCall.reload(["com.vendor.daemon"])), as: UTF8.self) == #"{"reload":{"_0":["com.vendor.daemon"]}}"#)
        for reason in [Refusal.Reason.unknown, .gone, .changed, .unsafe, .refused, .privilege, .unreachable] {
            #expect(!Refusal(label: "x", reason: reason).explanation.isEmpty)
        }
    }

    @Test func whatWasEndedIsNotedUntilTheMacStartsAgain() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let app = Target(path: "/Applications/Tunnel.app")
        func job(_ label: String, _ domain: String, runs program: String?) -> Unloaded {
            Unloaded(service: LaunchdService(domain: domain, label: label), file: nil, digest: nil, program: program)
        }
        let interface = job("com.tunnel.ui", "gui/501", runs: "/Applications/Tunnel.app/Contents/MacOS/Tunnel")
        let service = job("com.tunnel.service", "gui/501", runs: "/Applications/Tunnel.app/Contents/Resources/tunneld")
        let daemon = job("com.tunnel.daemon", "system", runs: "/Applications/Tunnel.app/Contents/Resources/tunneld")
        // A whole second, as the list is written to disk.
        var ended = Ended(target: app, name: "Tunnel", isApp: true, at: Date(timeIntervalSince1970: 1_797_775_260), boot: 100, processes: 3, jobs: [interface, service, daemon])
        // Services before the interface, and those of the whole Mac before those of the session.
        #expect(ended.order.map(\.service.label) == ["com.tunnel.daemon", "com.tunnel.service", "com.tunnel.ui"] && ended.id == app.path)
        // Quit once more after it was opened by hand: what went the first time is still out.
        let again = Ended(target: app, name: "Tunnel VPN", isApp: false, at: Date(timeIntervalSince1970: 1_797_775_300), boot: 100, processes: 1,
                          jobs: [job("com.tunnel.updater", "gui/501", runs: nil), interface])
        ended.merge(again)
        #expect(ended.jobs.map(\.service.label) == ["com.tunnel.ui", "com.tunnel.service", "com.tunnel.daemon", "com.tunnel.updater"])
        #expect(ended.name == "Tunnel VPN" && ended.isApp && ended.processes == 3)

        // Kept across launches of the app, and void once the Mac has started again.
        try Endings(file: file, boot: 100).save([ended])
        #expect(Endings(file: file, boot: 100).load() == [ended] && Endings(file: file, boot: 200).load().isEmpty)
        #expect(Endings(file: file.appendingPathExtension("none")).load().isEmpty && Boot.time > 1_500_000_000 && Boot.time < Int(Date().timeIntervalSince1970))
        // What a quit notes travels with its result, and a result of a helper that takes no notes still reads.
        var outcome = Outcome()
        outcome.unloaded = [service]
        var privileged = Outcome()
        privileged.unloaded = [daemon, service]
        outcome.merge(privileged)
        #expect(outcome.unloaded == [service, daemon])
        let old = try JSONDecoder().decode(Outcome.self, from: Data(#"{"killed":1,"denied":[],"remaining":0,"services":[]}"#.utf8))
        #expect(old.unloaded == nil && old.loaded == nil && old.refused == nil && old.killed == 1)
    }

    @Test(arguments: [("com.vendor.agent", true), ("homebrew.mxcl.postgresql@14", true), ("", false),
                      ("application.com.vendor.app.123.456", false), ("a/b", false), ("with space", false), ("new\nline", false)])
    func onlyWellFormedJobLabelsReachLaunchctl(label: String, expected: Bool) {
        #expect(Launchd.isManageable(label) == expected)
    }
}
