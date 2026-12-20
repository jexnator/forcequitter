import CoreFoundation
import Darwin
import Foundation
import IOKit

/// Finds the control channels of the displays that are connected right now.
///
/// How a Mac reaches a display's I²C lines depends on its architecture. Each way is a transport
/// behind `DisplayBus`; a Mac none of them works on simply has no buses, and its displays are
/// dimmed in software instead.
public enum DisplayBuses {
    /// One channel, with the display it leads to if that could be read from the display itself.
    public struct Found: Sendable {
        public let bus: any DisplayBus
        public let identity: DisplayIdentity?
        /// The name the display gives itself.
        public let name: String?

        public init(bus: any DisplayBus, identity: DisplayIdentity?, name: String? = nil) {
            self.bus = bus
            self.identity = identity
            self.name = name
        }
    }

    /// False on a Mac or a macOS on which no display can be reached over its control channel at all.
    public static var isAvailable: Bool {
        #if arch(arm64)
        return AVServiceBus.isAvailable
        #else
        return false
        #endif
    }

    public static func connected() -> [Found] {
        #if arch(arm64)
        return AVServiceBus.connected()
        #else
        // Intel Macs reach I²C through the framebuffer, with requests that can stall the graphics
        // driver when their timing is off. That transport is left out until it can be verified on
        // real hardware; those Macs dim in software.
        return []
        #endif
    }
}

#if arch(arm64)
/// Apple silicon: the display pipeline exposes each external display as an "AV service", and
/// IOKit carries three functions to talk I²C through it. They are not declared in any header,
/// so they are looked up at run time; without them there is no bus.
struct AVServiceBus: DisplayBus, @unchecked Sendable {
    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private static let image = "/System/Library/Frameworks/IOKit.framework/IOKit"
    private static let create = Dynamic.function("IOAVServiceCreateWithService", in: image, as: Create.self)
    private static let readI2C = Dynamic.function("IOAVServiceReadI2C", in: image, as: Transfer.self)
    private static let writeI2C = Dynamic.function("IOAVServiceWriteI2C", in: image, as: Transfer.self)

    /// Address of the control channel, and of the memory that holds the EDID.
    private static let control: UInt32 = 0x37, memory: UInt32 = 0x50

    // An opaque CoreFoundation object. The service is only used from one queue at a time.
    private let service: CFTypeRef

    static var isAvailable: Bool { create != nil && readI2C != nil && writeI2C != nil }

    static func connected() -> [DisplayBuses.Found] {
        guard let create, isAvailable else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [DisplayBuses.Found] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            // The built-in panel has a service of its own; it is not reached over DDC.
            let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            guard location == "External", let service = create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
            let bus = AVServiceBus(service: service)
            let edid = bus.edid
            found.append(.init(bus: bus, identity: edid.flatMap(DisplayIdentity.init(edid:)), name: edid.flatMap(EDID.name(in:))))
        }
        return found
    }

    func write(_ packet: [UInt8]) -> Bool {
        var packet = packet
        return Self.writeI2C?(service, Self.control, UInt32(DDC.source), &packet, UInt32(packet.count)) == KERN_SUCCESS
    }

    func read(_ count: Int) -> [UInt8]? {
        var reply = [UInt8](repeating: 0, count: count)
        return Self.readI2C?(service, Self.control, 0, &reply, UInt32(count)) == KERN_SUCCESS ? reply : nil
    }

    /// The display says who it is in its EDID, which sits on the same lines as the control channel.
    private var edid: [UInt8]? {
        var block = [UInt8](repeating: 0, count: 128)
        return Self.readI2C?(service, Self.memory, 0, &block, UInt32(block.count)) == KERN_SUCCESS ? block : nil
    }
}
#endif
