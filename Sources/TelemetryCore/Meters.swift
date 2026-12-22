import Darwin
import Foundation
import IOKit

/// Where the kernel is asked about the Mac as a whole. Asked for once: every call hands out a
/// right of its own that would have to be given back.
private let machine = mach_host_self()

/// Processor load, from the kernel's tick counters per core.
public struct ProcessorMeter: Sendable {
    private var before: [[UInt32]] = []
    public let isEfficiency: [Bool]

    public init() {
        isEfficiency = Self.kinds()
    }

    /// Load per core since the last call. The first call has nothing to compare with and reports zero.
    public mutating func load() -> [Double] {
        var count: natural_t = 0, info: processor_info_array_t?, size: mach_msg_type_number_t = 0
        guard host_processor_info(machine, PROCESSOR_CPU_LOAD_INFO, &count, &info, &size) == KERN_SUCCESS, let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(size) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        let states = Int(CPU_STATE_MAX)
        let now = (0..<Int(count)).map { core in (0..<states).map { UInt32(bitPattern: info[core * states + $0]) } }
        defer { before = now }
        guard before.count == now.count else { return [Double](repeating: 0, count: now.count) }
        return zip(now, before).map { now, before in
            // The counters wrap; subtracting with overflow gives the right difference all the same.
            let delta = zip(now, before).map { Double($0 &- $1) }
            let total = delta.reduce(0, +)
            return total > 0 ? (total - delta[Int(CPU_STATE_IDLE)]) / total : 0
        }
    }

    /// Which logical cores are efficiency cores. The device tree says so per core; where it does
    /// not, the kernel's count of each kind does, with the efficiency cores numbered first.
    private static func kinds() -> [Bool] {
        let count = Int(sysctl("hw.logicalcpu", as: Int32.self) ?? 0)
        var kinds = [Bool](repeating: false, count: count)
        var iterator: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPlatformDevice"), &iterator) == KERN_SUCCESS {
            defer { IOObjectRelease(iterator) }
            var found = false
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                defer { IOObjectRelease(entry) }
                guard let type = property(entry, "cluster-type") as? Data, let index = property(entry, "logical-cpu-id") as? Int,
                      kinds.indices.contains(index) else { continue }
                kinds[index] = type.first == UInt8(ascii: "E")
                found = true
            }
            if found { return kinds }
        }
        if sysctl("hw.nperflevels", as: Int32.self) == 2, let efficient = sysctl("hw.perflevel1.logicalcpu", as: Int32.self) {
            for index in 0..<min(Int(efficient), count) { kinds[index] = true }
        }
        return kinds
    }

    private static func property(_ entry: io_registry_entry_t, _ name: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}

/// Memory in use, the kernel's pressure rating, and swap.
enum MemoryMeter {
    static let total = sysctl("hw.memsize", as: UInt64.self) ?? 0

    static func read() -> (used: UInt64, pressure: Pressure, swap: UInt64) {
        var statistics = vm_statistics64(), count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(machine, HOST_VM_INFO64, $0, &count) }
        }
        var used: UInt64 = 0
        if status == KERN_SUCCESS {
            // What Activity Monitor calls memory used: app memory, wired and compressed.
            let pages = UInt64(statistics.internal_page_count) - min(UInt64(statistics.purgeable_count), UInt64(statistics.internal_page_count))
                + UInt64(statistics.wire_count) + UInt64(statistics.compressor_page_count)
            used = pages * UInt64(sysctl("hw.pagesize", as: Int32.self) ?? 16384)
        }
        let level = sysctl("kern.memorystatus_vm_pressure_level", as: Int32.self).flatMap { Pressure(rawValue: Int($0)) } ?? .normal
        let swap = sysctl("vm.swapusage", as: xsw_usage.self)?.xsu_used ?? 0
        return (used, level, swap)
    }
}

/// Load of the graphics processor. The driver publishes it in the registry; where it does not,
/// there is no reading.
enum GraphicsMeter {
    static func load() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var busiest: Double?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let statistics = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any], let percent = statistics["Device Utilization %"] as? Double else { continue }
            busiest = max(busiest ?? 0, min(max(percent / 100, 0), 1))
        }
        return busiest
    }

    /// How long the graphics processor has worked for each program that has a connection to it,
    /// in nanoseconds. None on a Mac whose driver does not keep count.
    static func clients() -> [Counter: UInt64] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var clients: [Counter: UInt64] = [:]
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(children) }
            while case let child = IOIteratorNext(children), child != 0 {
                defer { IOObjectRelease(child) }
                func property(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(child, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
                var id: UInt64 = 0
                // "pid 415, WindowServer", and a list with one entry for each queue of work.
                guard IORegistryEntryGetRegistryEntryID(child, &id) == KERN_SUCCESS,
                      let pid = (property("IOUserClientCreator") as? String)?.split(separator: ",").first?.split(separator: " ").last.flatMap({ pid_t($0) }),
                      let queues = property("AppUsage") as? [[String: Any]] else { continue }
                clients[Counter(pid: pid, name: String(id))] = queues.reduce(0) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) }
            }
        }
        return clients
    }
}

/// Bytes through the network interfaces, as rates.
public struct NetworkMeter: Sendable {
    private var before: (received: UInt64, sent: UInt64, at: TimeInterval)?

    public init() {}

    /// Bytes per second since the last call. The first call reports zero.
    public mutating func rates(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> (received: Double, sent: Double) {
        let totals = Self.totals()
        defer { before = (totals.received, totals.sent, now) }
        guard let before, now > before.at, totals.received >= before.received, totals.sent >= before.sent else { return (0, 0) }
        let seconds = now - before.at
        return (Double(totals.received - before.received) / seconds, Double(totals.sent - before.sent) / seconds)
    }

    /// Bytes since boot over the real interfaces: Ethernet, Wi-Fi and cellular. Tunnels are left
    /// out, because their traffic passes through one of those as well and would count twice.
    public static func totals() -> (received: UInt64, sent: UInt64) {
        var name: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], size = 0
        guard sysctl(&name, 6, nil, &size, nil, 0) == 0, size > 0 else { return (0, 0) }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 6, &buffer, &size, nil, 0) == 0 else { return (0, 0) }
        var received: UInt64 = 0, sent: UInt64 = 0, offset = 0
        buffer.withUnsafeBytes { bytes in
            while offset + MemoryLayout<if_msghdr>.stride <= size {
                let header = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.stride <= size {
                    let interface = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var label = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(interface.ifm_index), &label) != nil {
                        let name = String(decoding: label.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                        if name.hasPrefix("en") || name.hasPrefix("pdp_ip") {
                            received += interface.ifm_data.ifi_ibytes
                            sent += interface.ifm_data.ifi_obytes
                        }
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return (received, sent)
    }
}

/// Reads one value by name from the kernel. Nil if the Mac has no such value.
func sysctl<Value>(_ name: String, as type: Value.Type) -> Value? {
    var size = MemoryLayout<Value>.stride
    return withUnsafeTemporaryAllocation(of: Value.self, capacity: 1) { buffer in
        guard sysctlbyname(name, buffer.baseAddress, &size, nil, 0) == 0, size == MemoryLayout<Value>.stride else { return nil }
        return buffer[0]
    }
}
