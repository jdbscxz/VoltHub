import Foundation

enum AccessoryCategory: String, Codable, Hashable, Sendable {
    case airPods = "AirPods"
    case headphones = "无线耳机"
    case appleWatchBLE = "Apple Watch"
    case keyboard = "妙控键盘"
    case mouse = "妙控鼠标"
    case trackpad = "妙控板"
    case controller = "游戏手柄"
    case other = "蓝牙配件"
}

struct BluetoothAccessorySnapshot: Identifiable, Equatable, Hashable, Sendable {
    let id: String               // Normalized Bluetooth MAC or HID serial
    let date: Date
    let name: String             // Normalized display name (e.g. "My AirPods Pro")
    let modelName: String        // e.g. "AirPods Pro (第 2 代, USB-C)"
    let category: AccessoryCategory
    let isConnectedToMac: Bool   // Active audio/HID connection vs BLE iCloud proximity cache
    let address: String?
    let vendorID: UInt16?
    let productID: UInt16?
    let rssi: Int?               // dBm when nearby in BLE range

    // Multi-cell AirPods / Beats battery percentages (0...100)
    let batteryLeft: Int?
    let batteryRight: Int?
    let batteryCase: Int?
    // Single-battery accessories (AirPods Max, Magic Keyboard/Mouse/Trackpad, controllers)
    let batteryMain: Int?
    let isChargingMain: Bool?

    // Firmware & hardware identifiers
    let firmwareVersion: String?
    let caseFirmwareVersion: String?
    let serialNumber: String?
    let serialNumberLeft: String?
    let serialNumberRight: String?

    var hasAnyBattery: Bool {
        batteryLeft != nil || batteryRight != nil || batteryCase != nil || batteryMain != nil
    }

    var isMultiBatteryEarbuds: Bool {
        batteryLeft != nil || batteryRight != nil || batteryCase != nil
    }

    /// Primary summary percentage (average of active earbuds, or main battery, or case).
    var primaryPercent: Int? {
        if let l = batteryLeft, let r = batteryRight {
            return (l + r) / 2
        }
        return batteryMain ?? batteryLeft ?? batteryRight ?? batteryCase
    }

    var symbol: String {
        switch category {
        case .airPods:
            let lower = modelName.lowercased()
            if lower.contains("max") { return "airpodsmax" }
            if lower.contains("pro") { return "airpodspro" }
            return "airpods"
        case .headphones:
            return "beats.earphones"
        case .appleWatchBLE:
            return "applewatch"
        case .keyboard:
            return "keyboard"
        case .mouse:
            return "magicmouse"
        case .trackpad:
            return "rectangle.and.hand.point.up.left"
        case .controller:
            return "gamecontroller"
        case .other:
            return "dot.radiowaves.left.and.right"
        }
    }

    var connectionBadgeText: String {
        if isConnectedToMac {
            return "已连接此 Mac"
        }
        if category == .appleWatchBLE {
            if let rssi {
                return "近场蓝牙在线 (\(rssi) dBm)"
            }
            return "已绑定同一 Apple 账户"
        }
        if hasAnyBattery {
            return "iCloud / 近场广播同步"
        }
        if let rssi {
            return "近场在线 (\(rssi) dBm)"
        }
        return "待机"
    }

    var signalQualityText: String? {
        guard let rssi else { return nil }
        let quality: String
        switch rssi {
        case (-50)...0: quality = "极强"
        case (-68)..<(-50): quality = "良好"
        case (-82)..<(-68): quality = "一般"
        default: quality = "较弱"
        }
        return "\(rssi) dBm（\(quality)）"
    }

    static func resolveModel(name: String, vendorID: UInt16?, productID: UInt16?, minorType: String?) -> (String, AccessoryCategory) {
        let cleanName = name.replacingOccurrences(of: "\u{00A0}", with: " ")
        let lowerName = cleanName.lowercased()
        let lowerMinor = (minorType ?? "").lowercased()

        if let pid = productID, vendorID == 0x004C || vendorID == nil {
            if let known = appleProductMap[pid] {
                return known
            }
        }

        if lowerName.contains("apple watch") || lowerMinor.contains("watch") {
            return ("Apple Watch", .appleWatchBLE)
        }
        if lowerName.contains("airpods max") {
            return ("AirPods Max", .airPods)
        }
        if lowerName.contains("airpods pro") {
            return ("AirPods Pro", .airPods)
        }
        if lowerName.contains("airpods") {
            return ("AirPods", .airPods)
        }
        if lowerName.contains("beats") || lowerName.contains("powerbeats") {
            return (cleanName, .headphones)
        }
        if lowerMinor.contains("headphone") || lowerMinor.contains("headset") || lowerMinor.contains("earbud") {
            return (cleanName, .headphones)
        }
        if lowerMinor.contains("keyboard") || lowerName.contains("keyboard") || lowerName.contains("键盘") {
            return ("妙控键盘 / 蓝牙键盘", .keyboard)
        }
        if lowerMinor.contains("mouse") || lowerName.contains("mouse") || lowerName.contains("鼠标") {
            return ("妙控鼠标 / 蓝牙鼠标", .mouse)
        }
        if lowerMinor.contains("trackpad") || lowerName.contains("trackpad") || lowerName.contains("妙控板") {
            return ("妙控板", .trackpad)
        }
        if lowerMinor.contains("gamepad") || lowerMinor.contains("joystick") || lowerName.contains("controller") {
            return (cleanName, .controller)
        }
        return (cleanName, .other)
    }

    private static let appleProductMap: [UInt16: (String, AccessoryCategory)] = [
        0x2002: ("AirPods (第 1 代)", .airPods),
        0x200F: ("AirPods (第 2 代)", .airPods),
        0x2013: ("AirPods (第 3 代)", .airPods),
        0x2019: ("AirPods (第 4 代)", .airPods),
        0x201B: ("AirPods (第 4 代, 主动降噪)", .airPods),
        0x200E: ("AirPods Pro (第 1 代)", .airPods),
        0x2014: ("AirPods Pro (第 2 代, Lightning)", .airPods),
        0x2024: ("AirPods Pro (第 2 代, USB-C)", .airPods),
        0x2025: ("AirPods Pro (第 3 代)", .airPods),
        0x2026: ("AirPods Pro (第 3 代)", .airPods),
        0x2027: ("AirPods Pro (第 3 代)", .airPods),
        0x200A: ("AirPods Max (Lightning)", .airPods),
        0x201F: ("AirPods Max (USB-C)", .airPods),
        0x2020: ("AirPods Max (USB-C)", .airPods),
        0x200B: ("Powerbeats Pro", .headphones),
        0x201D: ("Powerbeats Pro 2", .headphones),
        0x200D: ("Beats Flex", .headphones),
        0x2011: ("Beats Studio Buds", .headphones),
        0x2012: ("Beats Fit Pro", .headphones),
        0x2016: ("Beats Studio Buds +", .headphones),
        0x2017: ("Beats Studio Pro", .headphones),
        0x0265: ("妙控板 (第 2 代)", .trackpad),
        0x0324: ("妙控板 (USB-C)", .trackpad),
        0x0267: ("妙控键盘", .keyboard),
        0x029C: ("妙控键盘 (带触控 ID)", .keyboard),
        0x0320: ("妙控键盘 (USB-C)", .keyboard),
        0x0321: ("妙控键盘 (带触控 ID, USB-C)", .keyboard),
        0x0269: ("妙控鼠标 (第 2 代)", .mouse),
        0x0323: ("妙控鼠标 (USB-C)", .mouse)
    ]
}
