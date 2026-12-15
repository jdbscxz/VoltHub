import Foundation

enum IOSConnectionTransport: String, Codable, Hashable, Sendable {
    case usb = "USB 有线"
    case wifi = "Wi-Fi 无线"
    case companion = "无线桥接"
    case unknown = "已连接"

    var symbol: String {
        switch self {
        case .usb: return "cable.connector"
        case .wifi: return "wifi"
        case .companion: return "applewatch.radiowaves.left.and.right"
        case .unknown: return "iphone"
        }
    }
}

enum IOSPairingState: Equatable, Hashable, Sendable {
    case ready
    case unpaired
    case passwordProtected
    case sessionFailed(String)

    var statusText: String {
        switch self {
        case .ready: return "已信任并连接"
        case .unpaired: return "未配对：请用数据线连接并在手机上点击「信任此电脑」"
        case .passwordProtected: return "请先解锁 iPhone 屏幕以完成配对校验"
        case .sessionFailed(let msg): return "连接受限：\(msg)"
        }
    }
}

struct IOSLiveSample: Identifiable, Hashable, Sendable {
    let date: Date
    let batteryWatts: Double?   // + charging, - discharging
    let inputWatts: Double?     // USB-C port input watts
    let systemLoadWatts: Double?
    let temperatureCelsius: Double?
    let percent: Int?

    var id: Date { date }
}

struct IOSDeviceSnapshot: Identifiable, Equatable, Hashable, Sendable {
    let udid: String
    let date: Date
    let name: String
    let deviceClass: String      // "iPhone" / "iPad"
    let productType: String      // e.g. "iPhone18,2"
    let modelDisplayName: String // e.g. "iPhone 17 Pro Max"
    let iosVersion: String
    let transport: IOSConnectionTransport
    let pairingState: IOSPairingState

    // Battery state
    let percent: Int?
    let isCharging: Bool
    let externalConnected: Bool
    let fullyCharged: Bool
    let isWirelessCharging: Bool

    // Deep diagnostics_relay IORegistry (`IOPMPowerSource` / `AppleSmartBattery`)
    let diagnosticsAvailable: Bool
    let voltageVolts: Double?
    let currentAmps: Double?        // + into battery, - drawn from battery
    let batteryWatts: Double?       // + into battery, - drawn from battery
    let systemInputWatts: Double?   // USB-C port input watts (`SystemPowerIn`)
    let systemInputVolts: Double?   // `SystemVoltageIn`
    let systemInputAmps: Double?    // `SystemCurrentIn`
    let systemLoadWatts: Double?    // `SystemLoad`
    let temperatureCelsius: Double?        // `AppleSmartBatteryPack.BatteryData.Temperature` (centi-°C)
    let virtualTemperatureCelsius: Double? // `VirtualTemperature` (centi-°C, skin/virtual estimate)
    let lifetimeMinTempCelsius: Double?    // `LifetimeData.MinimumTemperature` (deci-°C)
    let lifetimeMaxTempCelsius: Double?    // `LifetimeData.MaximumTemperature` (deci-°C)
    let lifetimeAvgTempCelsius: Double?    // `LifetimeData.AverageTemperature` (°C)
    let internalResistanceMilliohms: Int?  // `RSSFiltered` (mΩ)
    let cycleCount: Int?
    let designCapacityMAh: Int?
    let nominalMaxCapacityMAh: Int?
    let rawMaxCapacityMAh: Int?
    let rawCurrentCapacityMAh: Int?

    // Connected charger / USB-PD adapter on the iPhone
    let adapterName: String?
    let adapterManufacturer: String?
    let adapterSerial: String?
    let adapterDescription: String?
    let adapterRatedWatts: Double?
    let adapterNegotiatedVolts: Double?
    let adapterNegotiatedAmps: Double?
    let activePDProfileIndex: Int?
    let adapterProfiles: [PDProfile]

    // Hardware & firmware metadata from lockdown root domain
    var buildVersion: String? = nil
    var serialNumber: String? = nil
    var modelNumber: String? = nil
    var hardwareModel: String? = nil
    var hardwarePlatform: String? = nil
    var firmwareVersion: String? = nil
    var bluetoothAddress: String? = nil
    var wifiAddress: String? = nil

    var id: String { udid }

    var chipDisplayName: String? {
        let pt = productType.lowercased()
        if pt.hasPrefix("watch7,12") || pt.hasPrefix("watch7,13") || pt.hasPrefix("watch7,14") || pt.hasPrefix("watch7,15") || pt.hasPrefix("watch7,16") {
            return "Apple S11 SiP"
        }
        if pt.hasPrefix("watch7,8") || pt.hasPrefix("watch7,9") || pt.hasPrefix("watch7,10") || pt.hasPrefix("watch7,11") {
            return "Apple S10 SiP"
        }
        if pt.hasPrefix("watch7,") {
            return "Apple S9 SiP"
        }
        if pt.hasPrefix("watch6,14") || pt.hasPrefix("watch6,15") || pt.hasPrefix("watch6,16") || pt.hasPrefix("watch6,17") || pt.hasPrefix("watch6,18") {
            return "Apple S8 SiP"
        }
        if pt.hasPrefix("watch6,6") || pt.hasPrefix("watch6,7") || pt.hasPrefix("watch6,8") || pt.hasPrefix("watch6,9") {
            return "Apple S7 SiP"
        }
        if pt.hasPrefix("watch6,") {
            return "Apple S6 SiP"
        }
        if let hp = hardwarePlatform, !hp.isEmpty {
            return hp
        }
        return nil
    }

    var isWatch: Bool {
        deviceClass.lowercased().contains("watch") || productType.lowercased().hasPrefix("watch")
    }

    var isIPad: Bool {
        deviceClass.lowercased().contains("ipad") || productType.lowercased().hasPrefix("ipad")
    }

    var osLabel: String {
        if isWatch { return "watchOS" }
        if isIPad { return "iPadOS" }
        return "iOS"
    }

    var deviceShortLabel: String {
        if isWatch { return "手表" }
        if isIPad { return "iPad" }
        return "手机"
    }

    var symbol: String {
        if isWatch { return "applewatch" }
        if isIPad { return "ipad" }
        return "iphone"
    }

    /// Nominal battery health % (matches iOS Settings methodology closely).
    var healthPercent: Double? {
        guard let design = designCapacityMAh, design > 0,
              let maxCap = nominalMaxCapacityMAh ?? rawMaxCapacityMAh, maxCap > 0 else { return nil }
        return Double(maxCap) / Double(design) * 100.0
    }

    var rawHealthPercent: Double? {
        guard let design = designCapacityMAh, design > 0,
              let rawMax = rawMaxCapacityMAh, rawMax > 0 else { return nil }
        return Double(rawMax) / Double(design) * 100.0
    }

    /// Headline watts & caption for the iOS / watchOS PowerRing dial.
    var headline: (watts: Double, caption: String)? {
        if externalConnected {
            if let sysIn = systemInputWatts, sysIn > 0.05 {
                let wiredLabel = isWatch ? "磁吸输入功率" : "\(deviceShortLabel)端口输入功率"
                return (sysIn, isWirelessCharging ? "无线输入功率" : wiredLabel)
            }
            if let bw = batteryWatts {
                if bw >= 0 {
                    return (bw, "充入电芯功率")
                } else {
                    return (abs(bw), "外接电源 · 电芯放电")
                }
            }
            if let sysLoad = systemLoadWatts, sysLoad > 0 {
                return (sysLoad, "\(deviceShortLabel)整机负载")
            }
        } else {
            if let bw = batteryWatts {
                return (abs(bw), "\(deviceShortLabel)实时放电")
            }
            if let sysLoad = systemLoadWatts, sysLoad > 0 {
                return (sysLoad, "\(deviceShortLabel)整机负载")
            }
        }
        return nil
    }

    var chargeBadgeText: String {
        if pairingState != .ready { return "等待信任" }
        if externalConnected {
            if isCharging {
                if isWatch { return "磁吸无线充电中" }
                return isWirelessCharging ? "MagSafe / 无线充电中" : "USB-PD 快充中"
            }
            if fullyCharged { return "已充满 · 外接电源" }
            return "暂停充电 · 外接电源"
        }
        return "电池供电"
    }

    static func friendlyModelName(productType: String, marketingName: String?, deviceClass: String) -> String {
        if let m = marketingName?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            return m
        }
        if let mapped = knownModels[productType] {
            return mapped
        }
        return productType.isEmpty ? deviceClass : productType
    }

    private static let knownModels: [String: String] = [
        "iPhone12,1": "iPhone 11",
        "iPhone12,3": "iPhone 11 Pro",
        "iPhone12,5": "iPhone 11 Pro Max",
        "iPhone13,1": "iPhone 12 mini",
        "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro",
        "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone14,2": "iPhone 13 Pro",
        "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,4": "iPhone 13 mini",
        "iPhone14,5": "iPhone 13",
        "iPhone14,7": "iPhone 14",
        "iPhone14,8": "iPhone 14 Plus",
        "iPhone15,2": "iPhone 14 Pro",
        "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 15",
        "iPhone15,5": "iPhone 15 Plus",
        "iPhone16,1": "iPhone 15 Pro",
        "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,1": "iPhone 16 Pro",
        "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,3": "iPhone 16",
        "iPhone17,4": "iPhone 16 Plus",
        "iPhone17,5": "iPhone 16e",
        "iPhone18,1": "iPhone 17 Pro",
        "iPhone18,2": "iPhone 17 Pro Max",
        "iPhone18,3": "iPhone 17",
        "iPhone18,4": "iPhone Air",
        "iPhone18,5": "iPhone 17e",
        "iPhone19,1": "iPhone 18 Pro",
        "iPhone19,2": "iPhone 18 Pro Max",
        "iPhone19,3": "iPhone 18 Pro Max",
        "Watch6,1": "Apple Watch Series 6",
        "Watch6,2": "Apple Watch Series 6",
        "Watch6,3": "Apple Watch Series 6",
        "Watch6,4": "Apple Watch Series 6",
        "Watch6,6": "Apple Watch Series 7",
        "Watch6,7": "Apple Watch Series 7",
        "Watch6,8": "Apple Watch Series 7",
        "Watch6,9": "Apple Watch Series 7",
        "Watch6,10": "Apple Watch SE (第 2 代)",
        "Watch6,11": "Apple Watch SE (第 2 代)",
        "Watch6,12": "Apple Watch SE (第 2 代)",
        "Watch6,13": "Apple Watch SE (第 2 代)",
        "Watch6,14": "Apple Watch Series 8",
        "Watch6,15": "Apple Watch Series 8",
        "Watch6,16": "Apple Watch Series 8",
        "Watch6,17": "Apple Watch Series 8",
        "Watch6,18": "Apple Watch Ultra",
        "Watch7,1": "Apple Watch Series 9",
        "Watch7,2": "Apple Watch Series 9",
        "Watch7,3": "Apple Watch Series 9",
        "Watch7,4": "Apple Watch Series 9",
        "Watch7,5": "Apple Watch Ultra 2",
        "Watch7,8": "Apple Watch Series 10",
        "Watch7,9": "Apple Watch Series 10",
        "Watch7,10": "Apple Watch Series 10",
        "Watch7,11": "Apple Watch Series 10",
        "Watch7,12": "Apple Watch Ultra 3",
        "Watch7,13": "Apple Watch Series 11",
        "Watch7,14": "Apple Watch Series 11",
        "Watch7,15": "Apple Watch Series 11",
        "Watch7,16": "Apple Watch Series 11"
    ]
}
