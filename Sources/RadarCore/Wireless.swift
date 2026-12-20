import CoreWLAN
import Darwin
import Foundation

/// Reads what the Mac knows about its own link. None of it needs a permission: the name of the
/// network, which does, is not asked for.
public enum Wireless {
    /// The facts for the interface the internet is reached through. Nil if there is no such interface.
    public static func facts(for interface: String) -> LinkFacts? {
        if let wifi = CWWiFiClient.shared().interface(withName: interface), wifi.powerOn(), wifi.transmitRate() > 0 {
            let channel = wifi.wlanChannel()
            return LinkFacts(isWireless: true, rate: wifi.transmitRate() * 1_000_000, signal: wifi.rssiValue() == 0 ? nil : wifi.rssiValue(),
                             noise: wifi.noiseMeasurement() == 0 ? nil : wifi.noiseMeasurement(), channel: channel?.channelNumber,
                             band: channel.flatMap { band($0.channelBand.rawValue) }, width: channel.flatMap { width($0.channelWidth.rawValue) },
                             standard: standard(wifi.activePHYMode().rawValue))
        }
        return wired(interface)
    }

    /// The bands and widths by the numbers the system uses for them. An unknown number, from a
    /// Mac newer than this code, is simply left unsaid.
    static func band(_ number: Int) -> String? { [1: "2.4 GHz", 2: "5 GHz", 3: "6 GHz"][number] }
    static func width(_ number: Int) -> Int? { [1: 20, 2: 40, 3: 80, 4: 160, 5: 320][number] }
    static func standard(_ number: Int) -> String? { [1: "Wi-Fi 2", 2: "Wi-Fi 1", 3: "Wi-Fi 3", 4: "Wi-Fi 4", 5: "Wi-Fi 5", 6: "Wi-Fi 6", 7: "Wi-Fi 7"][number] }

    /// What a cable link runs at, as the kernel reports it for the interface.
    private static func wired(_ interface: String) -> LinkFacts? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var entry = list
        while let current = entry {
            defer { entry = current.pointee.ifa_next }
            guard String(cString: current.pointee.ifa_name) == interface, let address = current.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  let data = current.pointee.ifa_data else { continue }
            let rate = Double(data.assumingMemoryBound(to: if_data.self).pointee.ifi_baudrate)
            return LinkFacts(isWireless: false, rate: rate > 0 ? rate : nil)
        }
        return nil
    }
}
