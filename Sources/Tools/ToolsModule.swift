import ForcequitterKit
import Foundation
import ModuleKit
import SwiftUI
import ToolsCore

/// Small things macOS makes hard to reach: keep awake, presenting, clean mode, eject all, quiet
/// sleep, appearance.
public enum ToolsModule {
    public static let manifest = ModuleManifest(
        id: "tools", title: "Tools", symbol: "wrench.and.screwdriver",
        summary: "Keep awake, present, wipe the keys, eject",
        reset: {
            // Quiet sleep is a setting of the Mac: it goes back to what it was.
            let store = Store<ToolSettings>(file: Files.home.appending(path: "tools.json"))
            guard var settings = store.load(), let before = settings.powerBefore else { return }
            for (source, switches) in before { _ = RootAccess.send(ToolsCall.power(source: source, switches: switches)) }
            settings.powerBefore = nil
            try? store.save(settings)
        }
    ) { ToolsModel(context: $0) }
}

extension ToolsModel: ForcequitterModule {
    public var headline: Headline {
        Headline(title: greeting, detail: "Small things macOS hides or does not have.")
    }

    public var isSearchable: Bool { false }

    /// Everything the tools are doing to the Mac right now.
    public var states: [ActiveState] {
        var states: [ActiveState] = []
        if let span {
            let title = switch span {
            case .forever: "Awake"
            case .minutes(_, let until): "Awake until \(Self.clock(until))"
            case .companion(let companion): "Awake for \(companion.name)"
            }
            states.append(ActiveState(id: "tools.awake", symbol: "cup.and.saucer.fill", title: title) { [weak self] in self?.letSleep() })
        }
        if isPresenting { states.append(ActiveState(id: "tools.present", symbol: Self.presentSymbol, title: "Presenting") { [weak self] in self?.present(false) }) }
        if isQuiet { states.append(ActiveState(id: "tools.quiet", symbol: "moon.zzz.fill", title: "Quiet sleep", isLasting: true) { [weak self] in self?.setQuiet(false) }) }
        return states
    }

    static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    public func view() -> AnyView {
        AnyView(ToolsView(model: self))
    }

    public var example: String? { "awake 45" }

    public func commands(matching query: String) -> [Command] {
        let cup = Command.Icon.symbol("cup.and.saucer")
        var commands: [Command] = []
        // "awake 45", "awake 2h" or "awake 17:30": a time read straight out of what was typed.
        if let minutes = Self.minutes(in: query, now: world.now()) {
            let until = Self.clock(world.now().addingTimeInterval(Double(minutes) * 60))
            commands.append(Command(id: "tools.awake.for", title: "Keep awake for \(Companion.span(Double(minutes) * 60))", detail: "Until \(until)", icon: cup, isAnswer: true) { [weak self] in
                self?.stayAwake(minutes: minutes)
            })
        } else if let word = Self.companion(in: query) {
            // "awake xcode": for as long as it is open, or as the command runs.
            for companion in world.companions().filter({ $0.name.lowercased().contains(word) }).prefix(3) {
                commands.append(Command(id: "tools.awake.\(companion.id)", title: "Keep awake until \(companion.end)", detail: companion.isApp ? "" : companion.note(at: world.now()),
                                        icon: companion.path.isEmpty ? cup : .file(companion.path), isAnswer: true) { [weak self] in self?.stayAwake(with: companion) })
            }
        }
        if isAwake {
            commands.append(Command(id: "tools.awake.off", title: "Let the Mac sleep again", icon: cup) { [weak self] in self?.letSleep() })
        } else {
            commands.append(Command(id: "tools.awake.on", title: "Keep awake", icon: cup) { [weak self] in self?.stayAwake() })
            for (title, minutes) in [("Keep awake for 30 minutes", 30), ("Keep awake for 1 hour", 60), ("Keep awake for 2 hours", 120)] {
                commands.append(Command(id: "tools.awake.for.\(minutes)", title: title, icon: cup) { [weak self] in self?.stayAwake(minutes: minutes) })
            }
        }
        commands.append(Command(id: "tools.present", title: isPresenting ? "Stop presenting" : "Start presenting", detail: "Covers the desktop, keeps the display on",
                                icon: .symbol(Self.presentSymbol)) { [weak self] in self.map { $0.present(!$0.isPresenting) } })
        commands.append(Command(id: "tools.clean", title: "Start clean mode", detail: "Locks keyboard and trackpad", icon: .symbol("keyboard")) { [weak self] in self?.startCleaning() })
        let volumes = world.volumes()
        if !volumes.isEmpty { commands.append(Command(id: "tools.eject", title: "Eject all volumes", detail: volumes.map(\.name).spoken, icon: .symbol("eject")) { [weak self] in self?.ejectAll() }) }
        if volumes.count > 1 {
            commands += volumes.map { volume in Command(id: "tools.eject.\(volume.url.path)", title: "Eject \(volume.name)", icon: .symbol("eject")) { [weak self] in self?.eject([volume]) } }
        }
        commands.append(Command(id: "tools.dark", title: world.isDark() ? "Switch to light appearance" : "Switch to dark appearance", icon: .symbol("circle.lefthalf.filled")) { [weak self] in
            self.map { $0.setDark(!$0.world.isDark()) }
        })
        commands.append(Command(id: "tools.quiet", title: isQuiet ? "End quiet sleep" : "Quiet sleep", detail: "No background wakes, no Find My", icon: .symbol("moon.zzz")) { [weak self] in
            self.map { $0.setQuiet(!$0.isQuiet) }
        })
        return commands
    }

    /// What follows the word "awake", or the beginning of it. Nil if the query is about something else.
    private static func wish(in query: String) -> (text: String, isUntil: Bool)? {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard words.count >= 2, words[0].count >= 2, "awake".hasPrefix(words[0]) else { return nil }
        let rest = words.dropFirst(["until", "while", "for"].contains(words[1]) ? 2 : 1)
        return rest.isEmpty ? nil : (rest.joined(separator: " "), words[1] == "until")
    }

    /// Minutes to stay awake, if the query asks for them: a number, counted in minutes or with an h
    /// in hours, or a time of day. At most a day.
    static func minutes(in query: String, now: Date = Date()) -> Int? {
        guard let wish = wish(in: query) else { return nil }
        if let end = clock(wish.text, after: now) { return max(Int((end.timeIntervalSince(now) / 60).rounded(.up)), 1) }
        // "until 5" leaves open which five o'clock, and five minutes are not meant.
        guard !wish.isUntil, let span = try? /(\d{1,4}) ?([a-z]*)/.wholeMatch(in: wish.text), let value = Int(span.1), value > 0 else { return nil }
        let minutes: Int
        switch span.2 {
        case "", "m", "min", "mins", "minute", "minutes": minutes = value
        case "h", "hr", "hrs", "hour", "hours": minutes = value * 60
        default: return nil
        }
        return minutes <= 1440 ? minutes : nil
    }

    /// The next time a clock shows what was typed: "17:30", "5pm", "5:30 pm".
    private static func clock(_ text: String, after now: Date) -> Date? {
        guard let time = try? /(\d{1,2})(?::(\d{2}))? ?(am|pm)?/.wholeMatch(in: text), time.2 != nil || time.3 != nil,
              var hour = Int(time.1), let minute = Int(time.2 ?? "0"), minute < 60 else { return nil }
        if let half = time.3 {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (half == "pm" ? 12 : 0)
        }
        guard hour < 24 else { return nil }
        return Calendar.current.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
    }

    /// The name of an app or a command keeping awake is to be tied to, or a part of it.
    static func companion(in query: String) -> String? {
        wish(in: query).map(\.text).flatMap { $0.count >= 2 && $0.first?.isLetter == true ? $0 : nil }
    }
}
