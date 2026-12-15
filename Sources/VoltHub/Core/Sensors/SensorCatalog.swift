import Foundation

/// Thermal zones tailored for Apple Silicon MacBooks.
enum ThermalZone: String, CaseIterable, Identifiable, Sendable {
    case soc
    case pmu
    case battery
    case storage
    case charger
    case surface
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .soc: return "芯片核心（SoC / Die）"
        case .pmu: return "电源管理与主板（PMU）"
        case .battery: return "电池"
        case .storage: return "固态硬盘（NAND）"
        case .charger: return "充电芯片（Charge IC）"
        case .surface: return "机身表面 / 掌托"
        case .other: return "其他传感器"
        }
    }

    var symbol: String {
        switch self {
        case .soc: return "cpu"
        case .pmu: return "bolt.horizontal.circle"
        case .battery: return "battery.100"
        case .storage: return "internaldrive"
        case .charger: return "bolt.square"
        case .surface: return "laptopcomputer"
        case .other: return "thermometer.medium"
        }
    }

    var order: Int { ThermalZone.allCases.firstIndex(of: self) ?? 99 }
}

enum SensorCatalog {
    /// Returns true if the sensor is a fixed calibration constant (e.g. `PMU tcal`, `PMU2 tcal`).
    static func isCalibrationConstant(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("tcal")
    }

    static func zone(for name: String) -> ThermalZone {
        let lower = name.lowercased()
        if lower.contains("battery") || lower.contains("gas gauge") {
            return .battery
        }
        if lower.contains("nand") || lower.contains("ssd") || lower.contains("storage") {
            return .storage
        }
        if lower.contains("charger") || lower.contains("tq0") || lower.contains("tq1") {
            return .charger
        }
        if lower.contains("tdie") || lower.contains("pacc") || lower.contains("eacc")
            || lower.contains("soc") || lower.contains("gpu") || lower.contains("ane")
            || lower.contains("isp") || lower.contains("pmgr") {
            return .soc
        }
        if lower.contains("tdev") || lower.contains("pmu") || lower.contains("vreg") {
            return .pmu
        }
        if lower.contains("skin") || lower.contains("palm") || lower.contains("airflow") || lower.contains("chassis") {
            return .surface
        }
        return .other
    }
}
