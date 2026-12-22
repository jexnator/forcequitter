import Darwin

/// The start of this Mac that everything since belongs to. What only lasts until a restart, such
/// as a job launchd was told to forget or a rule of the packet filter, is over once it changes.
public enum Boot {
    /// The kernel draws it anew at every start. The time of the start would not do: it moves
    /// whenever the clock is set.
    public static var session: String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var text = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &text, &size, nil, 0) == 0 else { return "" }
        return String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
