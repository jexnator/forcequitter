import Darwin
import Testing
@testable import ProcessesCore

@Suite struct ProgramTests {
    private func entry(_ pid: pid_t, _ path: String, uid: uid_t = getuid(), parent: pid_t = 1) -> ProcessEntry {
        ProcessEntry(pid: pid, parent: parent, uid: uid, path: path)
    }

    @Test func groupsByBundleAndClassifies() {
        let programs = Program.group([
            entry(10, "/Applications/Browser.app/Contents/MacOS/Browser"),
            entry(11, "/Applications/Browser.app/Contents/Frameworks/B.framework/Helpers/Browser Helper.app/Contents/MacOS/Browser Helper"),
            entry(20, "/Applications/Sync.app/Contents/MacOS/Sync"),
            entry(21, "/Applications/Sync.app/Contents/MacOS/SyncDaemon", uid: 0),
            entry(30, "/Library/Vendor/bin/updaterd", uid: 0),
            entry(40, "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"),
            entry(50, "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"),
            entry(60, "/Applications/Forcequitter.app/Contents/MacOS/Forcequitter"),
        ], frontends: [
            10: Frontend(role: .regular, name: "Browser"),
            11: Frontend(role: .accessory, name: "Browser Helper"),
            20: Frontend(role: .accessory, name: "Sync"),
            40: Frontend(role: .regular, name: "Finder"),
            50: Frontend(role: .accessory, name: "Dock"),
        ], excluding: "/Applications/Forcequitter.app")

        #expect(programs.map(\.name) == ["Browser", "Dock", "Finder", "Sync", "updaterd"])
        #expect(programs.map(\.kind) == [.app, .system, .app, .agent, .process])
        #expect(programs[0].processes.map(\.pid) == [10, 11])
        #expect(programs[3].runsAsRoot)
        #expect(!programs[0].runsAsRoot)
        #expect(programs[2].isSystem && !programs[0].isSystem)
    }

    @Test func mainExecutableNamesTheProgram() {
        let programs = Program.group([
            entry(1_001, "/Applications/Chat.app/Contents/Helpers/Chat Helper.app/Contents/MacOS/Chat Helper"),
            entry(1_002, "/Applications/Chat.app/Contents/MacOS/Chat"),
        ], frontends: [
            1_001: Frontend(role: .accessory, name: "Chat Helper"),
            1_002: Frontend(role: .accessory, name: "Chat (localised)"),
        ])
        #expect(programs.map(\.name) == ["Chat (localised)"])
    }

    @Test func whatMacOSStartsForAnAppCountsAsPartOfIt() {
        let web = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc"
        let programs = Program.group([
            entry(10, "/Applications/Reader.app/Contents/MacOS/Reader"), entry(11, web + "/Contents/MacOS/com.apple.WebKit.WebContent"),
            // Works for a daemon, and for an app that is gone: both stand for themselves.
            entry(20, "/usr/libexec/newsd"), entry(21, web + "/Contents/MacOS/com.apple.WebKit.WebContent"), entry(31, web + "/Contents/MacOS/com.apple.WebKit.WebContent"),
            // Not a helper of macOS: a tool that was started from a terminal is a program of its own.
            entry(40, "/Applications/Shell.app/Contents/MacOS/Shell"), entry(41, "/opt/homebrew/bin/node"),
        ], frontends: [10: Frontend(role: .accessory, name: "Reader"), 11: Frontend(role: .accessory, name: "Web Content")],
            patron: { [11: 10, 21: 20, 31: 30, 41: 40][$0] })
        #expect(programs.map(\.name) == ["com.apple.WebKit.WebContent", "newsd", "node", "Reader", "Shell"])
        #expect(programs[3].processes.map(\.pid) == [10, 11] && programs[3].kind == .agent && programs[0].processes.map(\.pid) == [21, 31])
        // Whoever is ended, blocked or recognised is still found by its own files alone.
        #expect(!programs[3].target.contains(web + "/Contents/MacOS/com.apple.WebKit.WebContent") && programs[3].own.map(\.pid) == [10])
    }

    @Test func criticalProgramsAreProtected() {
        let programs = Program.group([entry(1, "/sbin/launchd", uid: 0, parent: 0), entry(2, "/usr/libexec/logd", uid: 0)])
        #expect(programs.first { $0.name == "launchd" }?.isProtected == true)
        #expect(programs.first { $0.name == "logd" }?.isProtected == false)
    }

    @Test func ordersLikeFinderAndStaysStable() {
        let programs = Program.group([
            entry(1, "/opt/b/tool"), entry(2, "/opt/a/tool"), entry(3, "/Applications/app 10.app/Contents/MacOS/x"),
            entry(4, "/Applications/App 9.app/Contents/MacOS/x"),
        ])
        #expect(programs.map(\.id) == ["/Applications/App 9.app", "/Applications/app 10.app", "/opt/a/tool", "/opt/b/tool"])
    }
}
