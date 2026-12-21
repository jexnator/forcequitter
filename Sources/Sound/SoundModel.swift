import AppKit
import ForcequitterKit
import ModuleKit
import Observation
import SoundCore

/// State and behaviour behind Sound: where the sound goes, where it comes from, how loud, and
/// whether a microphone or a camera is on right now.
@MainActor
@Observable
public final class SoundModel {
    enum Area: String, CaseIterable {
        case output, input, camera

        var title: String {
            switch self {
            case .output: "Output"
            case .input: "Input"
            case .camera: "Camera"
            }
        }
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        var system: any SoundSystem = SystemSound()
        /// What a program that takes sound in is called. Nil for one without a name worth showing.
        var name: @MainActor @Sendable (Listener) -> String? = { NSRunningApplication(processIdentifier: $0.pid)?.localizedName }
        /// Opens the page of System Settings where the user says which apps may use something.
        var openPrivacy: @MainActor @Sendable (String) -> Void = { page in
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)") { NSWorkspace.shared.open(url) }
        }
    }

    private(set) var outputs: [SoundDevice] = []
    private(set) var inputs: [SoundDevice] = []
    private(set) var cameras: [Camera] = []
    /// The apps that take sound in right now, by name.
    private(set) var listening: [String] = []
    var area = Area.output
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored private let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private var watching: Hold?
    @ObservationIgnored private var noticeEnd: Hold?
    /// The level a device without a mute had before it was turned all the way down.
    @ObservationIgnored private var levels: [UInt32: Double] = [:]

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World())
    }

    init(context: ModuleContext, world: World) {
        self.context = context
        self.world = world
    }

    // MARK: Lifecycle

    /// Offers the two shortcuts. They cost nothing until one is pressed, and need no listening:
    /// a press asks the device how it stands and changes that.
    public func start() {
        context.shortcut("sound.mute", "Sound on or off", icon: .symbol("speaker.wave.2")) { [weak self] in self?.toggleMute(.output) }
        context.shortcut("sound.microphone", "Microphone on or off", icon: .symbol("mic")) { [weak self] in self?.toggleMute(.input) }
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
        load()
        guard watching == nil else { return }
        let stop = world.system.watch { [weak self] in
            Task { @MainActor in self?.load() }
        }
        watching = context.hold("Follows the sound devices and cameras") { stop() }
    }

    public func stop() {}

    private func load() {
        let outputs = world.system.devices(.output), cameras = world.system.cameras()
        var listening: [String] = []
        for name in world.system.listeners().compactMap(world.name) where !listening.contains(name) { listening.append(name) }
        // A device only says that it runs. One that plays as well as listens runs while it
        // plays, so it counts as listened through only while a program really takes sound in.
        let inputs = world.system.devices(.input).map { device in
            var device = device
            device.isInUse = device.isInUse && !listening.isEmpty
            return device
        }
        if listening != self.listening { self.listening = listening }
        if outputs != self.outputs { self.outputs = outputs }
        if inputs != self.inputs { self.inputs = inputs }
        if cameras != self.cameras { self.cameras = cameras }
    }

    // MARK: What the views read

    func devices(_ direction: Direction) -> [SoundDevice] {
        direction == .output ? outputs : inputs
    }

    /// The device sound goes to, or comes from.
    func chosen(_ direction: Direction) -> SoundDevice? {
        devices(direction).first(where: \.isDefault)
    }

    // MARK: Changes

    func choose(_ device: SoundDevice, for direction: Direction) {
        guard world.system.choose(device.id, for: direction) else {
            return show(Headline(title: "\(device.name) did not take over.", detail: "macOS refused to switch to it.", isAlert: true))
        }
        load()
        context.host.acknowledge()
    }

    /// Sets a volume between 0 and 1. Shown at once; the device follows.
    func setVolume(_ volume: Double, of device: SoundDevice, _ direction: Direction) {
        let volume = min(max(volume, 0), 1)
        guard world.system.setVolume(volume, of: device.id, direction) else { return }
        update(device.id, direction) { $0.volume = volume }
    }

    /// Mutes a device or brings it back. A device without a mute is turned all the way down,
    /// and comes back to where it was.
    func setSilent(_ isSilent: Bool, _ device: SoundDevice, _ direction: Direction) {
        if device.isMuted != nil {
            guard world.system.setMuted(isSilent, of: device.id, direction) else { return }
            update(device.id, direction) { $0.isMuted = isSilent }
        } else if let volume = device.volume {
            if isSilent, volume > 0 { levels[device.id] = volume }
            setVolume(isSilent ? 0 : levels[device.id] ?? 0.5, of: device, direction)
        }
    }

    /// Mutes or unmutes the device sound goes to or comes from, from anywhere.
    func toggleMute(_ direction: Direction) {
        // Asked afresh: a shortcut is pressed while nothing is being followed.
        guard let device = world.system.devices(direction).first(where: \.isDefault) else { return }
        guard device.isMuted != nil || device.volume != nil else {
            return context.host.announce("\(device.name) cannot be muted.", detail: "It has neither a mute nor a volume macOS can set.", isAlert: true)
        }
        setSilent(!device.isSilent, device, direction)
        load()
        let what = direction == .output ? "Sound" : "Microphone"
        context.host.announce(device.isSilent ? "\(what) is on again." : "\(what) is muted.", detail: device.name)
    }

    func openPrivacy(for area: Area) {
        world.openPrivacy(area == .camera ? "Privacy_Camera" : "Privacy_Microphone")
    }

    private func update(_ id: UInt32, _ direction: Direction, _ change: (inout SoundDevice) -> Void) {
        if direction == .output, let index = outputs.firstIndex(where: { $0.id == id }) { change(&outputs[index]) }
        if direction == .input, let index = inputs.firstIndex(where: { $0.id == id }) { change(&inputs[index]) }
    }

    private func show(_ headline: Headline) {
        notice = headline
        noticeEnd?.release()
        noticeEnd = context.after(headline.isAlert ? 8 : 5) { [weak self] in self?.notice = nil }
    }
}
