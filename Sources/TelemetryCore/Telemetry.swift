import Foundation
import Hardware

/// Takes snapshots of the machine. Everything it reads is a counter or a sensor that exists
/// anyway; a snapshot costs well under a millisecond, and nothing is read between snapshots.
public final class Telemetry: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ch.jexnator.forcequitter.telemetry", qos: .utility)
    private var processor = ProcessorMeter()
    private var network = NetworkMeter()
    private var thermometer: Thermometer?
    private var hasLookedForSensors = false
    private let sensors: @Sendable () -> (any SensorBus)?

    /// - Parameter sensors: Opens the sensor controller. Nil on a Mac without one.
    public init(sensors: @escaping @Sendable () -> (any SensorBus)? = { SystemSensors() }) {
        self.sensors = sensors
    }

    /// One look at the machine. Rates and loads cover the time since the look before.
    public func snapshot() async -> Snapshot {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.look()) }
        }
    }

    private func look() -> Snapshot {
        // Finding the sensors means reading thousands of keys once. It happens on the first look,
        // off the main thread, and not before anybody wants to see a temperature.
        if !hasLookedForSensors {
            hasLookedForSensors = true
            thermometer = sensors().map(Thermometer.init(bus:))
        }
        var snapshot = Snapshot()
        snapshot.at = ProcessInfo.processInfo.systemUptime
        snapshot.cores = processor.load()
        snapshot.isEfficiency = processor.isEfficiency
        let memory = MemoryMeter.read()
        snapshot.memoryUsed = memory.used
        snapshot.memoryTotal = MemoryMeter.total
        snapshot.pressure = memory.pressure
        snapshot.swapUsed = memory.swap
        snapshot.graphics = GraphicsMeter.load()
        snapshot.thermalState = ProcessInfo.processInfo.thermalState
        if let thermometer {
            snapshot.temperatures = thermometer.temperatures()
            snapshot.fans = thermometer.fans()
        }
        (snapshot.received, snapshot.sent) = network.rates()
        return snapshot
    }
}

/// The last values of one reading, for a sparkline.
public struct History: Equatable, Sendable {
    public private(set) var values: [Double] = []
    public let capacity: Int

    public init(capacity: Int = 40) {
        self.capacity = capacity
    }

    public mutating func add(_ value: Double) {
        values.append(value)
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }

    /// The values scaled to 0...1 against a fixed ceiling, or against their own peak if there is none.
    public func scaled(to ceiling: Double? = nil) -> [Double] {
        let top = ceiling ?? max(values.max() ?? 0, .leastNonzeroMagnitude)
        return values.map { min(max($0 / top, 0), 1) }
    }
}
