import Foundation
import Hardware

/// How hard macOS is pressed for memory, as the kernel itself rates it.
public enum Pressure: Int, Sendable {
    case normal = 1, warning = 2, critical = 4
}

/// One look at the machine.
public struct Snapshot: Equatable, Sendable {
    /// Load per logical core between 0 and 1, in the kernel's order.
    public var cores: [Double] = []
    /// True for the cores that are efficiency cores, in the same order. All false on a Mac that has one kind.
    public var isEfficiency: [Bool] = []
    public var memoryUsed: UInt64 = 0
    public var memoryTotal: UInt64 = 0
    public var pressure = Pressure.normal
    public var swapUsed: UInt64 = 0
    /// Load of the graphics processor between 0 and 1. Nil if the Mac does not say.
    public var graphics: Double?
    public var temperatures = Temperatures()
    /// The kernel's own verdict on heat, which every Mac has.
    public var thermalState = ProcessInfo.ThermalState.nominal
    public var fans: [Fan] = []
    /// Bytes per second.
    public var received: Double = 0
    public var sent: Double = 0

    public init() {}

    /// Load across all cores between 0 and 1.
    public var load: Double {
        cores.isEmpty ? 0 : cores.reduce(0, +) / Double(cores.count)
    }
}
