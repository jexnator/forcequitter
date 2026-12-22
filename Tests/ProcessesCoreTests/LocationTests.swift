import Testing
@testable import ProcessesCore

@Suite struct LocationTests {
    @Test(arguments: [
        ("/Applications/Busy Browser.app/Contents/MacOS/Busy Browser", "/Applications/Busy Browser.app"),
        ("/Applications/A.app/Contents/Frameworks/B.framework/Helpers/C.app/Contents/MacOS/C", "/Applications/A.app"),
        ("/Applications/A.app/Contents/XPCServices/S.xpc/Contents/MacOS/S", "/Applications/A.app"),
        ("/Library/SystemExtensions/1F/com.vendor.ext.systemextension/Contents/MacOS/com.vendor.ext", "/Library/SystemExtensions/1F/com.vendor.ext.systemextension"),
        ("/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/W.xpc/Contents/MacOS/W", "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/W.xpc"),
        ("/System/Library/Frameworks/CoreServices.framework/Versions/A/Support/mds", "/System/Library/Frameworks/CoreServices.framework/Versions/A/Support/mds"),
        ("/opt/homebrew/bin/fish", "/opt/homebrew/bin/fish"),
        ("/Users/me/.app/tool", "/Users/me/.app/tool"),
        ("/Users/me/Bücher/Café.app/Contents/MacOS/Café", "/Users/me/Bücher/Café.app"),
        ("/Users/me/Bu\u{308}cher/本.app/Contents/MacOS/本", "/Users/me/Bu\u{308}cher/本.app"),
    ])
    func rootIsTheOutermostBundle(path: String, root: String) {
        #expect(Location.root(of: path) == root)
    }

    @Test func systemLocations() {
        #expect(Location.isSystem("/System/Library/CoreServices/Finder.app"))
        #expect(Location.isSystem("/usr/libexec/logd"))
        #expect(Location.isSystem("/sbin/launchd"))
        #expect(!Location.isSystem("/usr/local/bin/tool"))
        #expect(!Location.isSystem("/Applications/Safari.app"))
        #expect(!Location.isSystem("/Library/Application Support/Vendor/agent"))
        #expect(!Location.isSystem("/Systemic/tool"))
    }

    @Test func anInstalledAppLiesInAFolderForApps() {
        let home = "/Users/me/Applications", folders = ["/Applications", home]
        #expect(Location.isInstalledApp("/Applications/Huddle.app", in: folders) && Location.isInstalledApp(home + "/Huddle.app", in: folders))
        #expect(Location.isInstalledApp("/Applications/Suite/Draw.app", in: folders), "a maker may have a folder of its own")
        #expect(!Location.isInstalledApp("/Applications/Suite/Extras/Setup.app", in: folders))
        #expect(!Location.isInstalledApp("/System/Applications/Notes.app", in: folders) && !Location.isInstalledApp("/Applications2/Huddle.app", in: folders))
        #expect(!Location.isInstalledApp("/Applications/tool", in: folders) && !Location.isInstalledApp("/Library/Application Support/Huddle/Agent.app", in: folders))
        #expect(Location.appFolders.first == "/Applications" && Location.appFolders.count == 2)
    }

    @Test func criticalProcessesAreSystemOnly() {
        #expect(Location.isCritical("/sbin/launchd"))
        #expect(Location.isCritical("/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"))
        #expect(Location.isCritical("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer"))
        #expect(!Location.isCritical("/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"))
        // A third party cannot gain protection by borrowing a name.
        #expect(!Location.isCritical("/Applications/Evil.app/Contents/MacOS/loginwindow"))
    }

    @Test func names() {
        #expect(Location.name(of: "/Applications/Busy Browser.app") == "Busy Browser")
        #expect(Location.name(of: "/opt/homebrew/bin/fish") == "fish")
        #expect(Location.name(of: "/Library/X/com.vendor.ext.systemextension") == "com.vendor.ext")
        #expect(Location.name(of: "/usr/bin/some.tool") == "some.tool")
        #expect(Location.name(of: "/Applications/Café 2.0.app") == "Café 2.0" && Location.name(of: "/Applications/本.app") == "本")
        #expect(Location.name(of: "tool") == "tool" && Location.name(of: "/opt/tool/") == "tool" && Location.name(of: "/") == "/")
    }
}
