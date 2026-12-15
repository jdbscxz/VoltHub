import Foundation
import IOKit

/// Local Bluetooth & HID accessory telemetry probe for AirPods (Left / Right / Case %),
/// Beats, Magic Keyboard / Mouse / Trackpad, and nearby Continuity Apple Watch discovery.
///
/// Combines:
/// 1. `/usr/sbin/system_profiler SPBluetoothDataType -json` (throttled to 5s on background queue, ~65ms)
///    for system-entitled `CBController` AirPods Left/Right/Case battery, firmware, and serials;
/// 2. In-process IOKit `AppleDeviceManagementHIDEventService` for Magic Keyboard/Mouse/Trackpad `BatteryPercent`.
final class BluetoothAccessoryProbe: @unchecked Sendable {
    private let workerQueue = DispatchQueue(label: "local.volthub.mac.bluetoothprobe", qos: .utility)
    private let lock = NSLock()
    private var lastSPFetch: Date = .distantPast
    private var cachedSPItems: [String: RawBTItem] = [:]
    private let spRefreshInterval: TimeInterval = 5.0

    private struct RawBTItem {
        var key: String
        var name: String
        var address: String?
        var vendorID: UInt16?
        var productID: UInt16?
        var minorType: String?
        var isConnected: Bool
        var rssi: Int?
        var batteryLeft: Int?
        var batteryRight: Int?
        var batteryCase: Int?
        var batteryMain: Int?
        var isChargingMain: Bool?
        var firmwareVersion: String?
        var caseFirmwareVersion: String?
        var serialNumber: String?
        var serialNumberLeft: String?
        var serialNumberRight: String?
    }

    init() {}

    func pollAccessories(forceRefresh: Bool = false) async -> [BluetoothAccessorySnapshot] {
        await withCheckedContinuation { continuation in
            workerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: [])
                    return
                }
                continuation.resume(returning: self.pollSync(forceRefresh: forceRefresh))
            }
        }
    }

    private func pollSync(forceRefresh: Bool) -> [BluetoothAccessorySnapshot] {
        let now = Date.now

        lock.lock()
        let needsSP = forceRefresh || now.timeIntervalSince(lastSPFetch) >= spRefreshInterval || cachedSPItems.isEmpty
        lock.unlock()

        if needsSP, let fresh = Self.fetchSystemProfilerBluetooth() {
            lock.lock()
            cachedSPItems = fresh
            lastSPFetch = now
            lock.unlock()
        }

        lock.lock()
        var merged = cachedSPItems
        lock.unlock()

        // Overlay IOKit HID battery devices (Magic Keyboard / Mouse / Trackpad)
        for hidItem in Self.readIOKitHIDAccessories() {
            if var existing = merged[hidItem.key] {
                existing.isConnected = true
                if let b = hidItem.batteryMain { existing.batteryMain = b }
                if let c = hidItem.isChargingMain { existing.isChargingMain = c }
                merged[hidItem.key] = existing
            } else {
                merged[hidItem.key] = hidItem
            }
        }

        var results: [BluetoothAccessorySnapshot] = []
        for item in merged.values {
            let cleanName = item.name
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty else { continue }
            guard !Self.shouldExcludeComputerOrPhone(name: cleanName) else { continue }

            let (modelName, category) = BluetoothAccessorySnapshot.resolveModel(
                name: cleanName,
                vendorID: item.vendorID,
                productID: item.productID,
                minorType: item.minorType
            )

            let snap = BluetoothAccessorySnapshot(
                id: item.key,
                date: now,
                name: cleanName,
                modelName: modelName,
                category: category,
                isConnectedToMac: item.isConnected,
                address: item.address,
                vendorID: item.vendorID,
                productID: item.productID,
                rssi: item.rssi,
                batteryLeft: item.batteryLeft,
                batteryRight: item.batteryRight,
                batteryCase: item.batteryCase,
                batteryMain: item.batteryMain,
                isChargingMain: item.isChargingMain,
                firmwareVersion: item.firmwareVersion,
                caseFirmwareVersion: item.caseFirmwareVersion,
                serialNumber: item.serialNumber,
                serialNumberLeft: item.serialNumberLeft,
                serialNumberRight: item.serialNumberRight
            )

            // Surface AirPods, Apple Watch, Apple audio, or any accessory reporting battery
            let shouldInclude: Bool = {
                switch category {
                case .airPods, .appleWatchBLE:
                    return true
                case .headphones:
                    return snap.hasAnyBattery || snap.isConnectedToMac || snap.vendorID == 0x004C
                case .keyboard, .mouse, .trackpad, .controller, .other:
                    return snap.hasAnyBattery
                }
            }()

            if shouldInclude {
                results.append(snap)
            }
        }

        // Sort order: connected first, then AirPods -> Apple Watch -> Magic accessories, then by name
        return results.sorted { a, b in
            if a.isConnectedToMac != b.isConnectedToMac {
                return a.isConnectedToMac && !b.isConnectedToMac
            }
            let rankA = Self.categoryRank(a.category)
            let rankB = Self.categoryRank(b.category)
            if rankA != rankB { return rankA < rankB }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private static func categoryRank(_ cat: AccessoryCategory) -> Int {
        switch cat {
        case .airPods: return 0
        case .appleWatchBLE: return 1
        case .headphones: return 2
        case .keyboard, .mouse, .trackpad: return 3
        case .controller: return 4
        case .other: return 5
        }
    }

    private static func shouldExcludeComputerOrPhone(name: String) -> Bool {
        let l = name.lowercased()
        let computerOrPhoneKeywords = [
            "macbook", "imac", "mac mini", "mac studio", "mac pro",
            "iphone", "ipad", "apple internal keyboard"
        ]
        return computerOrPhoneKeywords.contains { l.contains($0) }
    }

    // MARK: - 1. System Profiler SPBluetoothDataType JSON

    private static func fetchSystemProfilerBluetooth() -> [String: RawBTItem]? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        proc.arguments = ["SPBluetoothDataType", "-json", "-timeout", "3"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return nil
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, !data.isEmpty else { return nil }

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [[String: Any]] else {
            return nil
        }

        var items: [String: RawBTItem] = [:]
        for ctrl in controllers {
            parseSPDeviceList(ctrl["device_connected"], isConnected: true, into: &items)
            parseSPDeviceList(ctrl["device_not_connected"], isConnected: false, into: &items)
        }
        return items
    }

    private static func parseSPDeviceList(_ rawList: Any?, isConnected: Bool, into items: inout [String: RawBTItem]) {
        guard let list = rawList as? [[String: Any]] else { return }
        for entry in list {
            for (deviceName, val) in entry {
                guard let dict = val as? [String: Any] else { continue }
                let addr = normalizeAddress(dict["device_address"] as? String)
                let key = addr ?? "name:\(deviceName)"

                let item = RawBTItem(
                    key: key,
                    name: deviceName,
                    address: addr,
                    vendorID: parseHexUInt16(dict["device_vendorID"] as? String),
                    productID: parseHexUInt16(dict["device_productID"] as? String),
                    minorType: dict["device_minorType"] as? String,
                    isConnected: isConnected,
                    rssi: parseSignedInt(dict["device_rssi"]),
                    batteryLeft: parsePercent(dict["device_batteryLevelLeft"]),
                    batteryRight: parsePercent(dict["device_batteryLevelRight"]),
                    batteryCase: parsePercent(dict["device_batteryLevelCase"]),
                    batteryMain: parsePercent(dict["device_batteryLevelMain"]),
                    isChargingMain: nil,
                    firmwareVersion: nonEmpty(dict["device_firmwareVersion"] as? String),
                    caseFirmwareVersion: nonEmpty(dict["device_caseVersion"] as? String),
                    serialNumber: nonEmpty(dict["device_serialNumber"] as? String),
                    serialNumberLeft: nonEmpty(dict["device_serialNumberLeft"] as? String),
                    serialNumberRight: nonEmpty(dict["device_serialNumberRight"] as? String)
                )
                items[key] = item
            }
        }
    }

    // MARK: - 2. In-process IOKit HID Accessories (Magic Keyboard / Mouse / Trackpad)

    private static func readIOKitHIDAccessories() -> [RawBTItem] {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("AppleDeviceManagementHIDEventService"),
            &iter
        ) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iter) }

        var out: [RawBTItem] = []
        while case let entry = IOIteratorNext(iter), entry != 0 {
            defer { IOObjectRelease(entry) }
            var propsRef: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(entry, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = propsRef?.takeRetainedValue() as? [String: Any] else { continue }

            guard let pct = (dict["BatteryPercent"] as? NSNumber)?.intValue, pct >= 0, pct <= 100 else {
                continue
            }
            let product = (dict["Product"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "蓝牙输入设备"
            let addr = normalizeAddress(dict["DeviceAddress"] as? String)
            let serial = nonEmpty(dict["SerialNumber"] as? String)
            let key = addr ?? serial.map { "hid:\($0)" } ?? "name:\(product)"
            let vid = (dict["VendorID"] as? NSNumber).flatMap { $0.intValue > 0 ? UInt16(clamping: $0.intValue) : nil }
            let pid = (dict["ProductID"] as? NSNumber).flatMap { $0.intValue > 0 ? UInt16(clamping: $0.intValue) : nil }
            let charging = (dict["BatteryStatusFlags"] as? NSNumber).map { ($0.intValue & 0x01) != 0 }

            out.append(
                RawBTItem(
                    key: key,
                    name: product,
                    address: addr,
                    vendorID: vid,
                    productID: pid,
                    minorType: nil,
                    isConnected: true,
                    rssi: nil,
                    batteryLeft: nil,
                    batteryRight: nil,
                    batteryCase: nil,
                    batteryMain: pct,
                    isChargingMain: charging,
                    firmwareVersion: nil,
                    caseFirmwareVersion: nil,
                    serialNumber: serial,
                    serialNumberLeft: nil,
                    serialNumberRight: nil
                )
            )
        }
        return out
    }

    // MARK: - Helpers

    private static func normalizeAddress(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: ":")
            .uppercased()
        return cleaned.count >= 11 ? cleaned : nil
    }

    private static func parseHexUInt16(_ raw: String?) -> UInt16? {
        guard let raw else { return nil }
        let token = raw.split(separator: " ").first.map(String.init) ?? raw
        let stripped = token.lowercased().hasPrefix("0x") ? String(token.dropFirst(2)) : token
        return UInt16(stripped, radix: 16)
    }

    private static func parsePercent(_ any: Any?) -> Int? {
        if let n = any as? NSNumber {
            let v = n.intValue
            return (v >= 0 && v <= 100) ? v : nil
        }
        if let s = any as? String {
            let digits = s.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let v = Int(digits), v >= 0, v <= 100 {
                return v
            }
        }
        return nil
    }

    private static func parseSignedInt(_ any: Any?) -> Int? {
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
