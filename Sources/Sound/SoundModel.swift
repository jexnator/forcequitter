import AppKit
import ForcequitterKit
import ModuleKit
import Observation
import SoundCore

/// What the module remembers between launches.
struct SoundSettings: Codable, Equatable, Sendable {
    /// The microphones are kept muted.
    var keepsMuted = false
    /// How loud each microphone was before it was muted here.
    var before: [String: Double] = [:]
}

/// State and behaviour behind Sound: where the sound goes, where it comes from, how loud, who
/// plays and who listens, and whether a camera is on.
@MainActor
@Observable
public final class SoundModel {
    enum Area: String, CaseIterable {
        case output, input, camera

        var title: String {
            switch self {
            case .output: "Output"
            case .input: "Microphone"
            case .camera: "Camera"
            }
        }
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        var system: any SoundSystem = SystemSound()
        var display = DisplaySound.system
        /// The app behind a process that plays or listens.
        var app: @MainActor @Sendable (Int32) -> SoundApp? = { SoundApp.behind($0) }
        var show: @MainActor @Sendable (SoundApp) -> Void = { SoundApp.show($0) }
        /// Opens the page of System Settings where the user says which apps may use something.
        var openPrivacy: @MainActor @Sendable (String) -> Void = { page in
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)") { NSWorkspace.shared.open(url) }
        }
    }

    private(set) var outputs: [SoundDevice] = []
    private(set) var inputs: [SoundDevice] = []
    private(set) var cameras: [Camera] = []
    /// Who plays and who listens right now.
    private(set) var playing: [SoundApp] = []
    private(set) var listening: [SoundApp] = []
    /// False on a macOS that does not say which programs those are.
    private(set) var namesApps = true
    /// Whatever unmutes a microphone is undone.
    private(set) var keepsMuted = false
    /// The display the sound goes to has been asked for its volume and has not answered yet.
    private(set) var isAsking = false
    var area = Area.output
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored private let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<SoundSettings>
    @ObservationIgnored private var settings: SoundSettings
    @ObservationIgnored private lazy var microphones = MicMute(world.system, before: settings.before) { [weak self] in self?.remember($0) }
    @ObservationIgnored private var watching: Hold?
    /// A look is under way, or due in a moment.
    @ObservationIgnored private var isLooking = false
    /// Something has changed since that look began.
    @ObservationIgnored private var isOutdated = false
    /// Counts what is changed here, to tell a look that is older than that.
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private var keeping: Hold?
    @ObservationIgnored private var noticeEnd: Hold?
    /// The volume of the display the sound goes to, and the sound device that display is.
    @ObservationIgnored private var speaker: (device: UInt32, volume: DisplaySound.Volume)?
    /// The device whose display has been asked since the page was opened.
    @ObservationIgnored private var asked: UInt32?
    /// The level an output without a mute had before it was turned all the way down.
    @ObservationIgnored private var levels: [UInt32: Double] = [:]

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World())
    }

    init(context: ModuleContext, world: World) {
        self.context = context
        self.world = world
        store = Store(file: context.directory.appending(path: "sound.json"))
        settings = store.load() ?? SoundSettings()
    }

    // MARK: Lifecycle

    /// Offers the two shortcuts. They cost nothing until one is pressed, and need no listening:
    /// a press asks the device how it stands and changes that.
    public func start() {
        context.shortcut("sound.mute", "Sound on or off", icon: .symbol("speaker.wave.2")) { [weak self] in self?.toggleSound() }
        context.shortcut("sound.microphone", "Microphone on or off", icon: .symbol("mic")) { [weak self] in self?.toggleMicrophone() }
        // A switch that was left on has to hold again.
        if settings.keepsMuted { keep() }
    }

    /// Follows the devices only while they can be seen. Core Audio says when something changes;
    /// nothing is polled.
    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            watching?.release()
            watching = nil
            noticeEnd?.release()
            return notice = nil
        }
        guard watching == nil else { return }
        // A display could have been turned up on the display itself since: it is asked again.
        asked = nil
        readDevices()
        // The first word comes as soon as the listeners are in place, and with it the first look.
        let stop = world.system.watch(.everything) { [weak self] in
            Task { @MainActor in self?.look() }
        }
        watching = context.hold("Follows the sound devices and cameras") { stop() }
    }

    /// A microphone that is only kept muted is given back with the hold that keeps it.
    public func stop() {}

    /// Everything there is to see. Core Audio takes its time for each answer, some twenty
    /// milliseconds in all, so this is asked away from the main actor.
    private struct Sight: Sendable {
        let outputs, inputs: [SoundDevice]
        let cameras: [Camera]
        let programs: [Program]?

        init(_ system: any SoundSystem) {
            outputs = system.devices(.output)
            inputs = system.devices(.input)
            cameras = system.cameras()
            programs = system.programs()
        }
    }

    /// Something has changed. One look at a time, with a pause in between: a slider that is dragged
    /// says so with every step.
    private func look() {
        guard watching != nil else { return }
        guard !isLooking else { return isOutdated = true }
        (isLooking, isOutdated) = (true, false)
        let start = changes
        Task { [weak self, system = world.system] in
            let sight = await Task.detached(priority: .userInitiated) { Sight(system) }.value
            guard let self else { return }
            // Something was changed here meanwhile: that is newer.
            if changes == start { take(sight) } else { isOutdated = true }
            context.after(0.1) { [weak self] in
                guard let self else { return }
                isLooking = false
                if isOutdated { look() }
            }
        }
    }

    private func take(_ sight: Sight) {
        let playing = apps(sight.programs ?? [], \.playing), listening = apps(sight.programs ?? [], \.listening)
        if namesApps != (sight.programs != nil) { namesApps = sight.programs != nil }
        if playing != self.playing { self.playing = playing }
        if listening != self.listening { self.listening = listening }
        if cameras != sight.cameras { cameras = sight.cameras }
        take(outputs: sight.outputs, inputs: sight.inputs)
    }

    /// The devices alone, right away: before anything is shown, and after something was changed.
    private func readDevices() {
        take(outputs: world.system.devices(.output), inputs: world.system.devices(.input))
    }

    private func take(outputs: [SoundDevice], inputs: [SoundDevice]) {
        take(outputs)
        if inputs != self.inputs { self.inputs = inputs }
        // macOS does not know how loud a display is: it is asked itself, once every time somebody looks.
        guard let device = chosen(.output), isOutOfReach(device), asked != device.id else { return }
        asked = device.id
        Task { [weak self] in await self?.ask(device) }
    }

    private func take(_ outputs: [SoundDevice]) {
        let outputs = outputs.map { device in
            guard let speaker, speaker.device == device.id else { return device }
            var device = device
            device.volume = speaker.volume.reading.fraction
            return device
        }
        if outputs != self.outputs { self.outputs = outputs }
    }

    /// The apps behind some programs, each once, with every device its programs use.
    private func apps(_ programs: [Program], _ devices: KeyPath<Program, [UInt32]?>) -> [SoundApp] {
        var apps: [SoundApp] = []
        for program in programs {
            guard let used = program[keyPath: devices], let app = world.app(program.pid) else { continue }
            let index = apps.firstIndex { $0.id == app.id } ?? apps.endIndex
            if index == apps.endIndex { apps.append(app) }
            apps[index].devices += used.filter { !apps[index].devices.contains($0) }
        }
        return apps
    }

    // MARK: The volume of a display

    /// A display macOS cannot turn up or down. Its control channel may.
    private func isOutOfReach(_ device: SoundDevice) -> Bool {
        device.kind == .display && (!device.canBeSilenced || speaker?.device == device.id)
    }

    private func ask(_ device: SoundDevice) async {
        let known = speaker?.volume
        isAsking = true
        let volume = await world.display.ask(device.name)
        isAsking = false
        // Turned here while the display was still answering: what was set is newer.
        guard speaker?.volume == known else { return }
        speaker = volume.map { (device.id, $0) }
        take(world.system.devices(.output))
    }

    /// The device the sound goes to, as it stands now: for a press from anywhere, while nothing is
    /// being followed.
    private func currentOutput() async -> SoundDevice? {
        take(world.system.devices(.output))
        if let device = chosen(.output), isOutOfReach(device) { await ask(device) }
        return chosen(.output)
    }

    // MARK: What the views read

    func devices(_ direction: Direction) -> [SoundDevice] {
        direction == .output ? outputs : inputs
    }

    /// The device sound goes to, or comes from.
    func chosen(_ direction: Direction) -> SoundDevice? {
        devices(direction).first(where: \.isDefault)
    }

    /// No microphone that can be muted is open.
    var isMuted: Bool {
        let own = inputs.filter(\.canBeSilenced)
        return !own.isEmpty && own.allSatisfy(\.isSilent)
    }

    /// The microphones macOS has no way to mute.
    var unmutable: [SoundDevice] { inputs.filter { !$0.canBeSilenced } }

    /// The devices an app plays or listens through. One that made a device of its own out of
    /// others does not name them: then it is whatever runs.
    func devices(of app: SoundApp, _ direction: Direction) -> [SoundDevice] {
        let named = devices(direction).filter { app.devices.contains($0.id) }
        return named.isEmpty ? devices(direction).filter(\.isInUse) : named
    }

    /// The apps that really hear something: a microphone that is muted gives them silence.
    var hearing: [SoundApp] {
        listening.filter { app in devices(of: app, .input).contains { !$0.isSilent } }
    }

    /// Whether something goes through a device right now.
    func isBusy(_ device: SoundDevice, _ direction: Direction) -> Bool {
        guard namesApps else { return device.isInUse }
        return (direction == .output ? playing : listening).contains { devices(of: $0, direction).contains { $0.id == device.id } }
    }

    // MARK: Changes

    func choose(_ device: SoundDevice, for direction: Direction) {
        guard world.system.choose(device.id, for: direction) else {
            return show(Headline(title: "\(device.name) did not take over.", detail: "macOS refused to switch to it.", isAlert: true))
        }
        changes += 1
        readDevices()
        context.host.acknowledge()
    }

    /// Sets a volume between 0 and 1. Shown at once; the device follows.
    func setVolume(_ volume: Double, of device: SoundDevice, _ direction: Direction) {
        let volume = min(max(volume, 0), 1)
        if direction == .output, let own = speaker, own.device == device.id {
            speaker?.volume.reading = own.volume.reading.at(volume)
            if let speaker { world.display.set(speaker.volume) }
        } else {
            guard world.system.setVolume(volume, of: device.id, direction) else { return }
        }
        update(device.id, direction) { $0.volume = volume }
    }

    /// Mutes an output or brings it back. One without a mute is turned all the way down, and comes
    /// back to where it was.
    func setSilent(_ isSilent: Bool, _ device: SoundDevice) {
        if device.isMuted != nil {
            guard world.system.setMuted(isSilent, of: device.id, .output) else { return }
            update(device.id, .output) { $0.isMuted = isSilent }
        } else if let volume = device.volume {
            if isSilent, volume > 0 { levels[device.id] = volume }
            setVolume(isSilent ? 0 : levels[device.id] ?? 0.5, of: device, .output)
        }
    }

    /// Mutes every microphone, or gives them back the way they were.
    func setMuted(_ isMuted: Bool) {
        if isMuted {
            microphones.mute()
        } else {
            keeping?.release()
            keeping = nil
            keepsMuted = false
            microphones.unmute()
            save()
        }
        readInputs()
    }

    /// Mutes them for good: whatever unmutes one is undone, until this is switched off.
    func setKeepsMuted(_ isOn: Bool) {
        guard isOn != keepsMuted else { return }
        guard isOn else { return setMuted(false) }
        keep()
        save()
        readInputs()
    }

    private func readInputs() {
        changes += 1
        inputs = world.system.devices(.input)
    }

    private func keep() {
        microphones.keepMuted()
        keeping = context.hold("Keeps the microphones muted") { [microphones] in microphones.release() }
        keepsMuted = true
    }

    /// Mutes or unmutes the device the sound goes to, from anywhere.
    func toggleSound() {
        Task { [weak self] in
            guard let self, let device = await currentOutput() else { return }
            guard device.canBeSilenced else {
                return context.host.announce("\(device.name) cannot be muted.", detail: "It has neither a mute nor a volume a Mac can set.", isAlert: true)
            }
            setSilent(!device.isSilent, device)
            context.host.announce(device.isSilent ? "Sound is on again." : "Sound is muted.", detail: device.name)
        }
    }

    /// Mutes or unmutes the microphones, from anywhere.
    func toggleMicrophone() {
        inputs = world.system.devices(.input)
        guard inputs.contains(where: \.canBeSilenced) else {
            guard let device = chosen(.input) ?? inputs.first else { return }
            return context.host.announce("\(device.name) cannot be muted.", detail: "It has neither a mute nor a level macOS can set.", isAlert: true)
        }
        let wasMuted = isMuted
        setMuted(!wasMuted)
        context.host.announce(wasMuted ? "The microphone is on again." : "The microphone is muted.", detail: wasMuted ? chosen(.input)?.name : reach)
    }

    /// Sets the volume of the device the sound goes to, from anywhere.
    func setVolume(toPercent percent: Int) {
        Task { [weak self] in
            guard let self, let device = await currentOutput() else { return }
            guard device.volume != nil else {
                return context.host.announce("The volume is set on the device itself.", detail: device.name, isAlert: true)
            }
            if device.isMuted == true { setSilent(false, device) }
            setVolume(Double(percent) / 100, of: device, .output)
            context.host.announce("The volume is at \(percent) %.", detail: device.name)
        }
    }

    /// For whom the microphone is muted, and which one stays open because macOS cannot mute it.
    var reach: String {
        unmutable.isEmpty ? "For every app, whichever microphone it uses." : "All but \(unmutable.map(\.name).joined(separator: ", ")), which macOS cannot mute."
    }

    func show(_ app: SoundApp) {
        world.show(app)
        context.host.dismiss()
    }

    func openPrivacy(for area: Area) {
        world.openPrivacy(area == .camera ? "Privacy_Camera" : "Privacy_Microphone")
    }

    // MARK: Internals

    private func update(_ id: UInt32, _ direction: Direction, _ change: (inout SoundDevice) -> Void) {
        changes += 1
        if direction == .output, let index = outputs.firstIndex(where: { $0.id == id }) { change(&outputs[index]) }
        if direction == .input, let index = inputs.firstIndex(where: { $0.id == id }) { change(&inputs[index]) }
    }

    private func remember(_ before: [String: Double]) {
        settings.before = before
        save()
    }

    private func save() {
        settings.keepsMuted = keepsMuted
        try? store.save(settings)
    }

    private func show(_ headline: Headline) {
        notice = headline
        noticeEnd?.release()
        noticeEnd = context.after(headline.isAlert ? 8 : 5) { [weak self] in self?.notice = nil }
    }
}
