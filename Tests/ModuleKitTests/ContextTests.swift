import Foundation
import Observation
import Testing
@testable import ModuleKit

@MainActor
@Suite struct ContextTests {
    @Observable final class Dial {
        var value = 0
        var other = 0
    }

    private let pulse = Pulse()
    private func context() -> ModuleContext {
        ModuleContext(host: ModuleHost(root: .off), directory: FileManager.default.temporaryDirectory, pulse: pulse)
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(60))
    }

    @Test func thePulseBeatsAtTheShortestPeriodAndStopsWithItsLastSubscriber() {
        var fast = 0, slow = 0
        let stopFast = pulse.every(2) { fast += 1 }
        let stopSlow = pulse.every(4) { slow += 1 }
        #expect(pulse.period == 2)
        pulse.beat()
        pulse.beat()
        #expect(fast == 2 && slow == 1)

        stopFast()
        #expect(pulse.period == 4)
        pulse.beat()
        // Four more seconds have passed since the slow one was last due.
        #expect(fast == 2 && slow == 2)
        stopSlow()
        #expect(!pulse.isRunning)
        pulse.beat()
        #expect(slow == 2)
    }

    @Test func aClockForTheMenuBarRunsOutOfSightAndRestsWithTheDisplays() {
        let context = context()
        var seen = 0, always = 0
        context.sample(every: 2, "Reads while on screen") { seen += 1 }
        let constant = context.sample(every: 4, "Reads for the menu bar", always: true) { always += 1 }
        // Out of sight, only what the user asked to see elsewhere runs.
        #expect(pulse.period == 4 && context.notes == ["Reads for the menu bar"])
        pulse.beat()
        #expect(seen == 0 && always == 1)

        context.watch(true)
        #expect(pulse.period == 2 && context.notes == ["Reads while on screen", "Reads for the menu bar"])
        context.watch(false)
        #expect(pulse.period == 4)

        // No display is on: nothing is read. The subscriptions wait and pick up again.
        pulse.isResting = true
        #expect(!pulse.isRunning && pulse.hasSubscribers)
        pulse.beat()
        #expect(always == 1)
        pulse.isResting = false
        #expect(pulse.period == 4)

        // Given back early, or taken with everything else when the module is switched off.
        constant.release()
        #expect(!pulse.isRunning && context.notes.isEmpty)
        context.sample(every: 1, "Reads for the menu bar", always: true) {}
        #expect(pulse.isRunning)
        context.revoke()
        #expect(!pulse.isRunning && !pulse.hasSubscribers && context.isClear)
    }

    @Test func delayedWorkRunsOnceAndNeverAfterTheModuleIsGone() async {
        let context = context()
        var fired = 0
        context.after(0.01) { fired += 1 }
        #expect(!context.isClear)
        await settle()
        #expect(fired == 1 && context.isClear)

        let cancelled = context.after(0.01) { fired += 1 }
        cancelled.release()
        context.after(0.01) { fired += 1 }
        context.revoke()
        await settle()
        #expect(fired == 1 && context.isClear)
    }

    @Test func trackingReportsEveryRealChangeUntilTheModuleIsGone() async {
        let context = context(), dial = Dial()
        var seen: [Int] = []
        context.track({ dial.value }) { seen.append($0) }
        #expect(seen.isEmpty)

        dial.value = 1
        await settle()
        dial.other = 9
        dial.value = 1
        await settle()
        dial.value = 2
        await settle()
        #expect(seen == [1, 2])

        context.revoke()
        dial.value = 3
        await settle()
        #expect(seen == [1, 2] && context.isClear)
    }

    @Test func whatMustBeFinishedOutlivesItsModuleAndQuittingWaitsForIt() async {
        let context = context(), host = context.host
        var steps: [String] = []
        await host.finished()
        #expect(host.isFinished, "with nothing to do there is nothing to wait for")
        host.finish {
            try? await Task.sleep(for: .milliseconds(30))
            steps.append("file closed")
            // One thing leads to another, and that counts as well.
            host.finish { steps.append("setting put back") }
        }
        context.revoke()
        #expect(!host.isFinished && steps.isEmpty)
        await host.finished()
        #expect(host.isFinished && steps == ["file closed", "setting put back"])
    }

    @Test func aHoldCanBeGivenBackEarlyAndOnlyOnce() {
        let context = context()
        var released = 0
        let hold = context.hold("Watches something") { released += 1 }
        #expect(context.notes == ["Watches something"])
        hold.release()
        hold.release()
        context.revoke()
        #expect(released == 1 && context.notes.isEmpty)
    }

    @Test func aShareIsReadOutOfAQuery() {
        #expect(Command.percent(after: "brightness", in: "bri 40") == 40 && Command.percent(after: "brightness", in: "Brightness 100%") == 100)
        #expect(Command.percent(after: "volume", in: "vol 5 %") == 5 && Command.percent(after: "volume", in: "volume 0") == 0)
        // A bare number, one out of range or after another word is not meant for this.
        for query in ["40", "vol 140", "v 40", "bri 40", "vol", "vol forty", "vol 40 60", "vol -5", ""] {
            #expect(Command.percent(after: "volume", in: query) == nil, "\(query)")
        }
    }

    @Test func commandsAreRankedByWhereTheQueryHits() {
        func command(_ title: String) -> Command {
            Command(id: title, title: title, icon: .symbol("circle")) {}
        }
        let all = ["Wake the display", "Keep awake", "Take a screenshot", "Awake for one hour"].map(command)
        #expect(Command.ranked(all, for: "").map(\.title) == all.map(\.title))
        // Start of the title, then start of a word, then anywhere. Ties keep their order.
        #expect(Command.ranked(all, for: "awake").map(\.title) == ["Awake for one hour", "Keep awake"])
        #expect(Command.ranked(all, for: "wake").map(\.title) == ["Wake the display", "Keep awake", "Awake for one hour"])
        #expect(Command.ranked(all, for: "  SCREEN ").map(\.title) == ["Take a screenshot"])
        #expect(Command.ranked(all, for: "xyz").isEmpty)
        // Beginnings of several words and initials find it too, accents and case do not matter.
        #expect(Command.ranked(all, for: "ta scr").map(\.title) == ["Take a screenshot"])
        #expect(Command.ranked(all, for: "afo").map(\.title) == ["Awake for one hour"])
        #expect(Command.ranked(["The Café", "Café Müller"].map(command), for: "CAFE").map(\.title) == ["Café Müller", "The Café"])
        // A word counts wherever it stands, not only where the letters turn up first.
        #expect(Command.ranked(["Photo", "Photos to go"].map(command), for: "to").map(\.title) == ["Photos to go", "Photo"])

        // A command made for this very query leads, whatever its name.
        let answer = Command(id: "sum", title: "= 4", icon: .symbol("equal"), isAnswer: true) {}
        #expect(Command.ranked(all + [answer], for: "wake").first?.title == "= 4")
        // Among equally good matches, what is used more often comes first.
        #expect(Command.ranked(all, for: "", uses: ["Take a screenshot": 3, "Keep awake": 9]).map(\.title)
            == ["Keep awake", "Take a screenshot", "Wake the display", "Awake for one hour"])
        #expect(Command.ranked(all, for: "wake", uses: ["Awake for one hour": 50]).map(\.title)
            == ["Wake the display", "Awake for one hour", "Keep awake"])
    }

    @Test func nobodyWaitsForMacOSAndAnOldAnswerDoesNotUndoASwitch() async {
        // The question at the start is answered at once, every later one when the test allows it.
        let answers = DispatchSemaphore(value: 0)
        answers.signal()
        let host = ModuleHost(Enrolment(root: { _ = answers.wait(timeout: .now() + 5); return .needsApproval }, setRoot: { $0 ? .on : .off },
                                        atLogin: { true }, setAtLogin: { _ in }),
                              shortcuts: ShortcutBook(directory: nil) { _, _ in true })
        #expect(host.root == .needsApproval && host.launchesAtLogin)

        // Switched off after macOS was asked and before it answered: the answer is the older of the two.
        let start = ContinuousClock.now
        host.refresh()
        #expect(start.duration(to: .now) < .seconds(1))
        host.setRoot(false)
        answers.signal()
        await settle()
        #expect(host.root == .off)

        // The next look is newer than the switch, and counts.
        host.refresh()
        answers.signal()
        for _ in 0..<50 where host.root != .needsApproval { await settle() }
        #expect(host.root == .needsApproval)
    }

    @Test func aHostOfItsOwnNeverTouchesTheMachine() throws {
        let host = ModuleHost(root: .needsApproval, launchesAtLogin: true)
        // Reading the machine would turn this into whatever this Mac happens to be set to.
        host.refresh()
        #expect(host.root == .needsApproval && host.launchesAtLogin)
        // It does as it is told, and only in memory: nothing gets registered with macOS.
        host.setRoot(true)
        try host.setLaunchesAtLogin(false)
        #expect(host.root == .on && !host.launchesAtLogin)
        host.setRoot(false)
        #expect(host.root == .off)
        host.acknowledge()
        #expect(host.beat == 1)
    }
}
