import Foundation

struct PDProfile: Identifiable, Hashable, Sendable {
    let index: Int
    let voltageMillivolts: Int
    let currentMilliamps: Int

    var id: Int { index }
    var volts: Double { Double(voltageMillivolts) / 1000.0 }
    var amps: Double { Double(currentMilliamps) / 1000.0 }
    var watts: Double { volts * amps }
    var label: String { String(format: "%.1f V × %.2f A", volts, amps) }
}

struct USBPowerOutPort: Identifiable, Hashable, Sendable {
    let portIndex: Int
    let voltageVolts: Double
    let currentAmps: Double
    let watts: Double
    let configuredVoltageVolts: Double
    let configuredCurrentAmps: Double

    var id: Int { portIndex }
}

struct ZoneTemperatures: Identifiable, Hashable, Sendable {
    let zone: ThermalZone
    let readings: [HIDSensors.Reading]
    let representative: Double?
    var id: ThermalZone { zone }
}

/// Immutable snapshot of all battery, adapter, power telemetry, thermal, and fan readings.
struct PowerSnapshot: @unchecked Sendable {
    let date: Date
    let registry: [String: Any]
    let powerSource: [String: Any]?
    let adapterDetails: [String: Any]?
    let chargeStatus: [String: Any]?
    let sensors: [HIDSensors.Reading]
    let smc: SMCReader.Snapshot?

    // Derived thermal data
    let temperatures: [HIDSensors.Reading]
    let excludedTemperatures: [String]
    let temperaturesByZone: [ZoneTemperatures]
    let hottestSensor: HIDSensors.Reading?
    let batteryTemperature: Double?
    let socTemperature: Double?

    // Derived power data (watts)
    let adapterInputWatts: Double?
    let systemLoadWatts: Double?
    let batteryWatts: Double? // positive = charging, negative = discharging
    let adapterEfficiencyLossWatts: Double?
    let inputVoltageVolts: Double?
    let inputCurrentAmps: Double?

    // Derived battery telemetry
    let percent: Int?
    let isCharging: Bool
    let externalConnected: Bool
    let fullyCharged: Bool
    let batteryVoltageVolts: Double?
    let batteryCurrentAmps: Double?
    let cycleCount: Int?
    let designCycleCount: Int?
    let designCapacityMAh: Int?
    let rawMaxCapacityMAh: Int?
    let nominalChargeCapacityMAh: Int?
    let rawCurrentCapacityMAh: Int?
    let timeRemainingMinutes: Int?
    let timeToFullMinutes: Int?
    let chargeStatusText: String?

    // Adapter & USB-C Power Out
    let adapterName: String?
    let adapterRatedWatts: Double?
    let adapterRatedVolts: Double?
    let adapterRatedAmps: Double?
    let adapterProfiles: [PDProfile]
    let usbPowerOutPorts: [USBPowerOutPort]

    static let modelIdentifier: String = {
        var size: Int = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var buf = [UInt8](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        return String(decoding: buf.prefix(while: { $0 != 0 }), as: UTF8.self)
    }()

    static let chipName: String = {
        var size: Int = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "Apple Silicon" }
        var buf = [UInt8](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        return String(decoding: buf.prefix(while: { $0 != 0 }), as: UTF8.self)
    }()

    init(
        date: Date = .now,
        registry: [String: Any] = [:],
        powerSource: [String: Any]? = nil,
        adapterDetails: [String: Any]? = nil,
        chargeStatus: [String: Any]? = nil,
        sensors: [HIDSensors.Reading] = [],
        smc: SMCReader.Snapshot? = nil
    ) {
        self.date = date
        self.registry = registry
        self.powerSource = powerSource
        self.adapterDetails = adapterDetails
        self.chargeStatus = chargeStatus
        self.sensors = sensors
        self.smc = smc

        // 1. Filter & group temperatures
        var validTemps: [HIDSensors.Reading] = []
        var excluded: [String] = []
        for r in sensors where r.kind == .temperature {
            guard HIDSensors.plausibleCelsius.contains(r.value) else {
                excluded.append("\(r.name): \(String(format: "%.1f°C", r.value))（超出合理范围）")
                continue
            }
            if r.value == 0.0 {
                excluded.append("\(r.name): 0.0°C（未启用）")
                continue
            }
            if r.name.lowercased().contains("tdev"), r.value < -10.0 {
                excluded.append("\(r.name): \(String(format: "%.1f°C", r.value))（异常哨兵值）")
                continue
            }
            validTemps.append(r)
        }
        self.temperatures = validTemps
        self.excludedTemperatures = excluded

        var grouped: [ThermalZone: [HIDSensors.Reading]] = [:]
        var hottestByZone: [ThermalZone: HIDSensors.Reading] = [:]
        var hottestAll: HIDSensors.Reading?

        for r in validTemps {
            let zone = SensorCatalog.zone(for: r.name)
            grouped[zone, default: []].append(r)
            if SensorCatalog.isCalibrationConstant(r.name) { continue }
            if r.value > (hottestByZone[zone]?.value ?? -.greatestFiniteMagnitude) {
                hottestByZone[zone] = r
            }
            if r.value > (hottestAll?.value ?? -.greatestFiniteMagnitude) {
                hottestAll = r
            }
        }
        self.hottestSensor = hottestAll

        let batteryReadings = (grouped[.battery] ?? [])
            .filter { !SensorCatalog.isCalibrationConstant($0.name) }
            .map(\.value)
            .sorted()
        let batteryMedian: Double? = batteryReadings.isEmpty ? nil : {
            let mid = batteryReadings.count / 2
            return batteryReadings.count.isMultiple(of: 2)
                ? (batteryReadings[mid - 1] + batteryReadings[mid]) / 2.0
                : batteryReadings[mid]
        }()
        self.batteryTemperature = batteryMedian ?? Self.registryBatteryTemp(registry)
        self.socTemperature = hottestByZone[.soc]?.value

        self.temperaturesByZone = grouped
            .map { zone, list in
                let sorted = list.sorted { a, b in
                    let aCal = SensorCatalog.isCalibrationConstant(a.name)
                    let bCal = SensorCatalog.isCalibrationConstant(b.name)
                    if aCal != bCal { return !aCal }
                    return a.value > b.value
                }
                let rep = (zone == .battery) ? batteryMedian : hottestByZone[zone]?.value
                return ZoneTemperatures(zone: zone, readings: sorted, representative: rep)
            }
            .sorted { $0.zone.order < $1.zone.order }

        // 2. Battery & PowerTelemetryData from AppleSmartBattery
        let telemetry = registry["PowerTelemetryData"] as? [String: Any]
        let batteryData = registry["BatteryData"] as? [String: Any]

        self.externalConnected = Self.bool("ExternalConnected", in: registry)
            ?? Self.bool("ExternalConnected", in: powerSource)
            ?? false
        self.isCharging = Self.bool("IsCharging", in: registry)
            ?? Self.bool("Is Charging", in: powerSource)
            ?? false
        self.fullyCharged = Self.bool("FullyCharged", in: registry)
            ?? Self.bool("Is Charged", in: powerSource)
            ?? false
        self.percent = Self.int("CurrentCapacity", in: registry)
            ?? Self.int("Current Capacity", in: powerSource)

        let vBattMV = Self.int("Voltage", in: registry) ?? Self.int("AppleRawBatteryVoltage", in: registry)
        let iBattMA = Self.signedInt64("InstantAmperage", in: registry) ?? Self.signedInt64("Amperage", in: registry)
        let regBattVolts = vBattMV.map { Double($0) / 1000.0 }
        let regBattAmps = iBattMA.map { Double($0) / 1000.0 }
        self.batteryVoltageVolts = smc?.batteryVolts ?? regBattVolts
        self.batteryCurrentAmps = smc?.batteryAmps ?? regBattAmps

        // Battery power: prefer 1 Hz SMC battery rail (`PB0R` or `B0AV * B0AC`),
        // fallback to `PowerTelemetryData.BatteryPower` (~45s cadence), then registry V*I.
        let telemetryBattMW = Self.signedInt64("BatteryPower", in: telemetry)
        if let smcBW = smc?.batteryWatts, abs(smcBW) < 500 {
            self.batteryWatts = smcBW
        } else if let mw = telemetryBattMW, abs(mw) < 500_000 {
            self.batteryWatts = Double(mw) / 1000.0
        } else if let v = self.batteryVoltageVolts, let i = self.batteryCurrentAmps {
            self.batteryWatts = v * i
        } else {
            self.batteryWatts = nil
        }

        // System Load: prefer 1 Hz SMC `PSTR`, fallback to `PowerTelemetryData.SystemLoad`,
        // fallback to `abs(batteryWatts)` when running on battery.
        let telemetrySysLoadMW = Self.int("SystemLoad", in: telemetry)
        if let pstr = smc?.systemTotalWatts, pstr > 0, pstr < 500 {
            self.systemLoadWatts = pstr
        } else if let mw = telemetrySysLoadMW, mw > 0, mw < 500_000 {
            self.systemLoadWatts = Double(mw) / 1000.0
        } else if !self.externalConnected, let bw = self.batteryWatts {
            self.systemLoadWatts = abs(bw)
        } else {
            self.systemLoadWatts = nil
        }

        // Input power: prefer 1 Hz SMC `PDTR` (`VD0R` / `ID0R`), fallback to `PowerTelemetryData.SystemPowerIn`,
        // and guarantee `0.0` (never `nil`) when `externalConnected` is true during initial PD handshake ramp-up.
        let vInMV = Self.int("SystemVoltageIn", in: telemetry)
        let iInMA = Self.int("SystemCurrentIn", in: telemetry)
        let regInVolts = (vInMV ?? 0) > 0 ? Double(vInMV!) / 1000.0 : nil
        let regInAmps = (iInMA ?? 0) > 0 ? Double(iInMA!) / 1000.0 : nil

        let telemetryPowerInMW = Self.int("SystemPowerIn", in: telemetry)
        if self.externalConnected {
            if let vd0r = smc?.dcInVolts, vd0r > 0.5, vd0r < 60 {
                self.inputVoltageVolts = vd0r
            } else {
                self.inputVoltageVolts = regInVolts
            }
            if let id0r = smc?.dcInAmps, id0r >= 0, id0r < 30 {
                self.inputCurrentAmps = id0r
            } else {
                self.inputCurrentAmps = regInAmps
            }

            if let pdtr = smc?.dcInWatts, pdtr >= 0, pdtr < 500 {
                self.adapterInputWatts = pdtr
            } else if let mw = telemetryPowerInMW, mw >= 0, mw < 500_000 {
                self.adapterInputWatts = Double(mw) / 1000.0
            } else if let v = self.inputVoltageVolts, let i = self.inputCurrentAmps {
                self.adapterInputWatts = max(v * i, 0)
            } else {
                self.adapterInputWatts = 0.0
            }
        } else {
            self.inputVoltageVolts = nil
            self.inputCurrentAmps = nil
            self.adapterInputWatts = nil
        }

        let lossMW = Self.int("AdapterEfficiencyLoss", in: telemetry)
        self.adapterEfficiencyLossWatts = (lossMW ?? 0) > 0 ? Double(lossMW!) / 1000.0 : nil

        // Battery Health & Cycles
        self.cycleCount = Self.int("CycleCount", in: registry)
        self.designCycleCount = Self.int("DesignCycleCount9C", in: registry) ?? 1000
        self.designCapacityMAh = Self.int("DesignCapacity", in: batteryData) ?? Self.int("DesignCapacity", in: registry)
        self.rawMaxCapacityMAh = Self.int("AppleRawMaxCapacity", in: batteryData) ?? Self.int("AppleRawMaxCapacity", in: registry)
        self.nominalChargeCapacityMAh = Self.int("NominalChargeCapacity", in: batteryData) ?? Self.int("NominalChargeCapacity", in: registry)
        self.rawCurrentCapacityMAh = Self.int("AppleRawCurrentCapacity", in: batteryData) ?? Self.int("AppleRawCurrentCapacity", in: registry)

        let tte = Self.int("AvgTimeToEmpty", in: registry) ?? Self.int("TimeRemaining", in: registry)
        self.timeRemainingMinutes = (tte != nil && tte! > 0 && tte! < 65535) ? tte : nil
        let ttf = Self.int("AvgTimeToFull", in: registry)
        self.timeToFullMinutes = (ttf != nil && ttf! > 0 && ttf! < 65535) ? ttf : nil
        self.chargeStatusText = chargeStatus?["chargeStatus"] as? String

        // 3. Adapter details
        let mergedAdapter = adapterDetails ?? (registry["AdapterDetails"] as? [String: Any])
        self.adapterName = (mergedAdapter?["Name"] as? String)
            ?? (mergedAdapter?["Description"] as? String)
        if let watts = Self.int("Watts", in: mergedAdapter), watts > 0 {
            self.adapterRatedWatts = Double(watts)
        } else {
            self.adapterRatedWatts = nil
        }
        if let mv = Self.int("AdapterVoltage", in: mergedAdapter), mv > 0 {
            self.adapterRatedVolts = Double(mv) / 1000.0
        } else {
            self.adapterRatedVolts = nil
        }
        if let ma = Self.int("Current", in: mergedAdapter), ma > 0 {
            self.adapterRatedAmps = Double(ma) / 1000.0
        } else {
            self.adapterRatedAmps = nil
        }

        // USB-PD profiles
        var profiles: [PDProfile] = []
        if let menu = mergedAdapter?["UsbHvcMenu"] as? [[String: Any]] {
            for (idx, item) in menu.enumerated() {
                let mv = Self.int("MaxVoltage", in: item) ?? 0
                let ma = Self.int("MaxCurrent", in: item) ?? 0
                guard mv > 0, ma > 0, !(mv == 65535 && ma == 65535) else { continue }
                profiles.append(PDProfile(index: idx, voltageMillivolts: mv, currentMilliamps: ma))
            }
        }
        self.adapterProfiles = profiles

        // 4. USB-C Downstream Power Out
        var outPorts: [USBPowerOutPort] = []
        if let outList = registry["PowerOutDetails"] as? [[String: Any]] {
            for item in outList {
                let portIdx = Self.int("PortIndex", in: item) ?? 0
                let vMV = Self.int("AdapterVoltage", in: item) ?? Self.int("ConfiguredVoltage", in: item) ?? 0
                let iMA = Self.int("Current", in: item) ?? 0
                let wMW = Self.int("Watts", in: item) ?? (vMV * iMA / 1000)
                let cfgV = Self.int("ConfiguredVoltage", in: item) ?? 0
                let cfgI = Self.int("ConfiguredCurrent", in: item) ?? 0
                guard wMW > 0 || iMA > 0 else { continue }
                outPorts.append(USBPowerOutPort(
                    portIndex: portIdx,
                    voltageVolts: Double(vMV) / 1000.0,
                    currentAmps: Double(iMA) / 1000.0,
                    watts: Double(wMW) / 1000.0,
                    configuredVoltageVolts: Double(cfgV) / 1000.0,
                    configuredCurrentAmps: Double(cfgI) / 1000.0
                ))
            }
        }
        self.usbPowerOutPorts = outPorts
    }

    /// Battery health percentage based on AppleRawMaxCapacity / DesignCapacity.
    var batteryHealthPercent: Double? {
        guard let design = designCapacityMAh, design > 0,
              let maxCap = rawMaxCapacityMAh ?? nominalChargeCapacityMAh else { return nil }
        return Double(maxCap) / Double(design) * 100.0
    }

    var primaryFan: SMCReader.FanReading? { smc?.fans.first }

    /// Primary headline watts & caption for the main dial.
    var headline: (watts: Double, caption: String)? {
        if externalConnected {
            if let input = adapterInputWatts {
                return (input, "电源适配器输入")
            }
            if let batt = batteryWatts, batt > 0 {
                return (batt, "充入电池")
            }
            if let sys = systemLoadWatts {
                return (sys, "整机系统功耗")
            }
        } else {
            if let sys = systemLoadWatts {
                return (sys, "整机系统功耗")
            }
            if let batt = batteryWatts {
                return (abs(batt), "电池放电功率")
            }
        }
        return nil
    }

    // MARK: - Helpers

    private static func int(_ key: String, in dict: [String: Any]?) -> Int? {
        guard let val = dict?[key] else { return nil }
        if let n = val as? NSNumber { return n.intValue }
        return val as? Int
    }

    private static func signedInt64(_ key: String, in dict: [String: Any]?) -> Int64? {
        guard let val = dict?[key] else { return nil }
        if let n = val as? NSNumber { return n.int64Value }
        if let i = val as? Int64 { return i }
        if let u = val as? UInt64 { return Int64(bitPattern: u) }
        return nil
    }

    private static func bool(_ key: String, in dict: [String: Any]?) -> Bool? {
        guard let val = dict?[key] else { return nil }
        if let b = val as? Bool { return b }
        if let n = val as? NSNumber { return n.boolValue }
        return nil
    }

    private static func registryBatteryTemp(_ registry: [String: Any]) -> Double? {
        guard let raw = int("Temperature", in: registry), raw > 0 else { return nil }
        let c = Double(raw) / 100.0
        return HIDSensors.plausibleCelsius.contains(c) ? c : nil
    }
}
