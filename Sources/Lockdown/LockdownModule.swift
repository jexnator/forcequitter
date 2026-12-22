import DesignKit
import ForcequitterKit
import LockdownCore
import ModuleKit
import SoundCore
import SwiftUI

/// One move for the moment the Mac has to be shut tight: locked down, nobody gets in; sealed off,
/// nothing gets out either.
public enum LockdownModule {
    public static let manifest = ModuleManifest(
        id: "lockdown", title: "Lockdown", symbol: "lock.shield",
        summary: "Lock, mute and clear in one move",
        reset: {
            // The way back that needs no app: `Forcequitter --reset` lifts a network block.
            _ = try? RootAccess.send(LockdownCall.unblock).get()
            let store = Store<LockdownSettings>(file: Files.home.appending(path: "lockdown.json"))
            guard var settings = store.load(), settings.seal != nil || settings.hush != nil else { return }
            settings.hush?.giveBack(SystemSound())
            (settings.seal, settings.hush) = (nil, nil)
            try? store.save(settings)
        }
    ) { LockdownModel(context: $0) }
}

extension LockdownModel: ForcequitterModule {
    public var headline: Headline {
        if isSealed {
            // The way out is the lit tile right below. What else can be done about it stays.
            var state = state
            if state.offer?.title == Self.liftTitle { state.offer = nil }
            return state
        }
        // Said before it counts, and not afterwards.
        if settings.blocksNetwork, context.host.root != .on {
            return Headline(title: Self.promise, detail: "Blocking the network takes root access.", offer: context.host.unlock {})
        }
        let keys = context.host.shortcuts.label(Self.lockKeys)
        return Headline(title: Self.promise, detail: keys.map { "\($0) locks it down from any app." } ?? "Give it keys to do it from any app.")
    }

    private static let promise = "Nobody gets in, nothing gets out."
    static let liftTitle = "Lift"

    public var isSearchable: Bool { false }

    public var states: [ActiveState] {
        var states: [ActiveState] = []
        if isSealed { states.append(ActiveState(id: "lockdown", symbol: "lock.shield.fill", title: "Sealed off") { [weak self] in self?.lift() }) }
        if keepsMicrophonesSilent { states.append(ActiveState(id: "lockdown.hush", symbol: "mic.slash.fill", title: "Microphones muted") { [weak self] in self?.unmute() }) }
        return states
    }

    public func view() -> AnyView {
        AnyView(LockdownView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        var commands = [Command(id: "lockdown.lock", title: "Lock down now", detail: summary.softly, icon: .symbol("lock")) { [weak self] in self?.lock() }]
        commands.append(isSealed
            ? Command(id: "lockdown.lift", title: "Lift the lockdown", icon: .symbol("lock.open")) { [weak self] in self?.lift() }
            : Command(id: "lockdown.seal", title: "Seal this Mac off", detail: summary.hard, icon: .symbol("lock.shield")) { [weak self] in self?.seal() })
        return commands
    }

    /// What each of the two moves does as they are set up right now, in a few words.
    var summary: (softly: String, hard: String) {
        let soft = [does(.locksScreen) ? "lock" : nil, does(.mutes) ? "mute" : nil, does(.clearsClipboard) ? "clear" : nil,
                    settings.quits.isEmpty ? nil : "quit"].compactMap { $0 }
        let hard = does(.blocksNetwork) && context.host.root == .on ? "Cuts every network too" : does(.switchesWifiOff) ? "Cuts Wi-Fi too" : does(.ejects) ? "Ejects volumes too" : "The same, until you lift it"
        return (soft.isEmpty ? "Does nothing yet" : soft.spoken.prefix(1).uppercased() + soft.spoken.dropFirst(), hard)
    }
}
