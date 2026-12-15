import Foundation
import IOKit
import IOKit.ps

/// Reads battery, power telemetry, and external adapter details from IOKit on macOS.
final class IOKitBattery: @unchecked Sendable {
    private typealias CopyChargeStatusFn =
        @convention(c) (UnsafeMutablePointer<Unmanaged<CFTypeRef>?>) -> Int32

    private let copyChargeStatus: CopyChargeStatusFn?

    init() {
        if let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
           let sym = dlsym(handle, "IOPSCopyChargeStatus") {
            copyChargeStatus = unsafeBitCast(sym, to: CopyChargeStatusFn.self)
        } else {
            copyChargeStatus = nil
        }
    }

    /// Full property dictionary of `AppleSmartBattery` (falls back to `IOPMPowerSource`).
    func readRegistryProperties() -> [String: Any] {
        for className in ["AppleSmartBattery", "IOPMPowerSource"] {
            guard let matching = IOServiceMatching(className) else { continue }
            let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
            guard service != 0 else { continue }
            defer { IOObjectRelease(service) }

            var properties: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = properties?.takeRetainedValue() as? [String: Any] {
                return dict
            }
        }
        return [:]
    }

    /// Power sources reported by powerd (`IOPSCopyPowerSourcesInfo`).
    func readPowerSources() -> [[String: Any]] {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return [] }
        return list.compactMap {
            IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any]
        }
    }

    /// Connected adapter description, including USB-PD profile menu (`UsbHvcMenu`).
    func readAdapterDetails() -> [String: Any]? {
        IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any]
    }

    /// Charge status from powerd (e.g. "Charging On Hold").
    func readChargeStatus() -> [String: Any]? {
        guard let copyChargeStatus else { return nil }
        var out: Unmanaged<CFTypeRef>?
        guard copyChargeStatus(&out) == 0,
              let value = out?.takeRetainedValue() as? [String: Any]
        else { return nil }
        return value
    }
}
