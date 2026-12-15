import Foundation

/// Serializes all hardware probes off the main actor so the single
/// `IOHIDEventSystemClient` and `AppleSMC` connection are never accessed concurrently.
actor SensorProbe {
    struct Result: @unchecked Sendable {
        let snapshot: PowerSnapshot
        let serviceCount: Int
        let smcAvailable: Bool
    }

    private let battery = IOKitBattery()
    private let hid = HIDSensors()
    private let smc = SMCReader()

    var hidAvailable: Bool { hid != nil }
    var smcAvailable: Bool { smc != nil }
    var initialServiceCount: Int { hid?.serviceCount ?? 0 }

    func read(rescanHID: Bool) -> Result {
        if rescanHID {
            hid?.rescan()
        }
        let registry = battery.readRegistryProperties()
        let sources = battery.readPowerSources()
        let adapter = battery.readAdapterDetails()
        let chargeStatus = battery.readChargeStatus()
        let hidReadings = hid?.read() ?? []
        let smcSnapshot = smc?.readSnapshot()

        let snapshot = PowerSnapshot(
            date: .now,
            registry: registry,
            powerSource: sources.first,
            adapterDetails: adapter,
            chargeStatus: chargeStatus,
            sensors: hidReadings,
            smc: smcSnapshot
        )
        return Result(
            snapshot: snapshot,
            serviceCount: hid?.serviceCount ?? 0,
            smcAvailable: smc != nil
        )
    }
}
