import Foundation
import SoundCore

/// What Sound finds on this very Mac: `Forcequitter --check-sound`. Reads only, and listens to nothing.
@MainActor
public enum SoundCheck {
    public static func report() -> String {
        let system = SystemSound(), programs = system.programs()
        func apps(_ device: SoundDevice, _ devices: KeyPath<Program, [UInt32]?>) -> [String] {
            (programs ?? []).filter { $0[keyPath: devices]?.contains(device.id) == true }.compactMap { SoundApp.behind($0.pid)?.name }
        }
        func line(_ device: SoundDevice, _ devices: KeyPath<Program, [UInt32]?>) -> String {
            let level = device.volume.map { "at \(Int(($0 * 100).rounded())) %" } ?? "no volume macOS can set"
            let used = apps(device, devices)
            return "\(device.isDefault ? "*" : " ") \(device.name) (\(device.kindTitle)): \(level), \(device.isMuted.map { $0 ? "muted" : "not muted" } ?? "no mute")"
                + (device.isInUse ? ", runs" : "") + (used.isEmpty ? "" : ", used by \(used.joined(separator: ", "))")
        }
        let outputs = system.devices(.output), inputs = system.devices(.input)
        var lines = ["Output:"] + outputs.map { line($0, \.playing) } + ["Input:"] + inputs.map { line($0, \.listening) }
        lines.append("Cannot be muted: " + (inputs.filter { !$0.canBeSilenced }.map(\.name).joined(separator: ", ").nonEmpty ?? "none"))
        // Asked whether or not the sound goes there: whether it answers is what one wants to know.
        for device in outputs where device.kind == .display && !device.canBeSilenced {
            lines.append("\(device.name) \(ask(device.name).map { "answers over its own channel: volume \($0.reading.current) of \($0.reading.maximum)" } ?? "does not answer over its own channel").")
        }
        if let programs {
            let known = Set((outputs + inputs).map(\.id)), strangers = programs.filter { known.isDisjoint(with: ($0.playing ?? []) + ($0.listening ?? [])) }
            lines.append("\(programs.count) programs play or listen, \(strangers.count) of them through a device of their own making.")
        } else {
            lines.append("This macOS does not say which programs play or listen.")
        }
        return (lines + ["Cameras:"] + system.cameras().map { "  \($0.name): \($0.isInUse ? "on" : "off")" }).joined(separator: "\n")
    }

    /// A check has nothing else to do but wait for the answer.
    private static func ask(_ device: String) -> DisplaySound.Volume? {
        final class Answer: @unchecked Sendable { var volume: DisplaySound.Volume? }
        let done = DispatchSemaphore(value: 0), answer = Answer()
        Task.detached {
            answer.volume = await DisplaySound.system.ask(device)
            done.signal()
        }
        done.wait()
        return answer.volume
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
