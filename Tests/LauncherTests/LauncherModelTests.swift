import Foundation
import Testing
@testable import Launcher
@testable import LauncherCore
@testable import ModuleKit

/// Stands in for Spotlight: remembers what was asked and answers when the test says so.
@MainActor
private final class FakeSearch: FileSearching {
    var started: [String] = []
    var stops = 0
    var answer: (@MainActor ([Hit]) -> Void)?

    func start(_ text: String) {
        started.append(text)
    }

    func stop() {
        stops += 1
    }
}

@MainActor
@Suite struct LauncherModelTests {
    private let search = FakeSearch()
    private let host = ModuleHost(root: .off)
    private let apps = ["Calculator", "Calendar", "Safari"].map { Hit(path: "/Applications/\($0).app", name: $0, kind: .app) }

    private final class Log {
        var opened: [String] = []
        var copied: [String] = []
        var listed = 0
    }

    private func model(_ log: Log, apps names: [String]? = nil) -> LauncherModel {
        let search = search, apps = names?.map { Hit(path: "/Applications/\($0).app", name: $0, kind: .app) } ?? apps
        return LauncherModel(context: ModuleContext(host: host, directory: FileManager.default.temporaryDirectory, pulse: Pulse()),
                             world: .init(apps: { log.listed += 1; return apps },
                                          search: { answer in search.answer = answer; return search },
                                          open: { log.opened.append($0.path) }, copy: { log.copied.append($0) }))
    }

    private func pause() async {
        try? await Task.sleep(for: .milliseconds(260))
    }

    @Test func aSumIsAnsweredAtOnceAndReturnCopiesIt() throws {
        let log = Log(), model = model(log)
        var said: [String] = []
        host.onAnnounce = { said.append($0.title) }

        let answer = try #require(model.commands(matching: "1250 + 7.7%").first)
        #expect(answer.isAnswer && answer.title.hasPrefix("= ") && answer.title.filter(\.isNumber) == "134625")
        answer.run()
        // What is copied pastes into anything: no digit groups, a point as decimal mark.
        #expect(log.copied == ["1346.25"] && said == ["Copied 1346.25."])

        // No sum, no answer. And none of it needed the list of apps or a search.
        #expect(model.commands(matching: "40").isEmpty && model.commands(matching: "safari +").isEmpty)
        #expect(log.listed == 0 && search.started.isEmpty)
    }

    @Test func appsAreFoundByNameAndOpenedOnReturn() throws {
        let log = Log(), model = model(log)
        model.seek("ca")
        #expect(model.commands(matching: "ca").map(\.title) == ["Calculator", "Calendar"])
        #expect(model.commands(matching: "CALE").map(\.title) == ["Calendar"])
        try #require(model.commands(matching: "saf").first).run()
        #expect(log.opened == ["/Applications/Safari.app"])
        // One letter is too little to go on, and the folders are read once per visit to the palette.
        #expect(model.commands(matching: "c").isEmpty)
        model.seek("cal")
        model.seek("cale")
        #expect(log.listed == 1)
    }

    @Test func theBestMatchesAreShownAndNotTheFirstOfTheAlphabet() {
        // Eight names contain the letters; the one that begins with them has to be among the six shown.
        let names = ["Asteroid", "Bitesize", "Bytes", "Cute", "Duet Ten", "Notes", "System Settings", "TextEdit"]
        let model = model(Log(), apps: names)
        model.seek("te")
        #expect(model.commands(matching: "te").map(\.title).prefix(2) == ["TextEdit", "Duet Ten"] && model.commands(matching: "te").count == 6)
        #expect(model.commands(matching: "sys set").map(\.title) == ["System Settings"] && model.commands(matching: "ss").map(\.title) == ["System Settings"])
    }

    @Test func theSearchWaitsForAPauseAndItsFindingsFollowTheTyping() async throws {
        let log = Log(), model = model(log)
        // Three letters in quick succession: one search, for the last of them.
        model.seek("r")
        model.seek("re")
        model.seek("rep")
        #expect(search.started.isEmpty)
        await pause()
        #expect(search.started == ["rep"])

        let report = Hit(path: "/Users/ada/Documents/Report 2026.pdf", name: "Report 2026.pdf", kind: .file)
        let folder = Hit(path: "/Users/ada/Reports", name: "Reports", kind: .folder)
        search.answer?([report, folder, Hit(path: "/Applications/Safari.app", name: "Safari", kind: .app)])
        #expect(model.commands(matching: "rep").map(\.title) == ["Report 2026.pdf", "Reports"])
        #expect(model.commands(matching: "rep").map(\.detail) == ["Opens the file in /Users/ada/Documents", "Opens the folder in /Users/ada"])
        // The next letter narrows what is there before the new search has answered.
        #expect(model.commands(matching: "repor").map(\.title) == ["Report 2026.pdf", "Reports"])
        #expect(model.commands(matching: "report 2").map(\.title) == ["Report 2026.pdf"])

        // An app the folders already listed is not listed twice.
        search.answer?([Hit(path: "/Applications/Safari.app", name: "Safari", kind: .app), report])
        #expect(model.commands(matching: "sa").map(\.title) == ["Safari"])

        // The palette closes: the search ends and nothing is kept.
        let stops = search.stops
        model.seek(nil)
        #expect(search.stops > stops && model.commands(matching: "rep").isEmpty)
        model.seek("ca")
        #expect(log.listed == 2)
    }

    @Test func switchingTheModuleOffEndsARunningSearch() async {
        let log = Log(), model = model(log)
        model.seek("report")
        await pause()
        let stops = search.stops
        model.stop()
        #expect(search.stops > stops)
    }
}
