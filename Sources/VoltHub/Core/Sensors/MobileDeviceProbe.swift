import CoreFoundation
import Foundation

/// Discovers and polls USB & Wi-Fi paired iPhones / iPads via macOS's built-in
/// `MobileDevice.framework` + `com.apple.mobile.diagnostics_relay` (`IOPMPowerSource`).
///
/// Runs all blocking USB/Wi-Fi socket handshakes on its own dedicated utility queue so
/// slow Wi-Fi devices never delay Mac's 1 Hz local SMC/HID telemetry.
final class MobileDeviceProbe: @unchecked Sendable {
    // MARK: - C Function Signatures (verified against arm64e MobileDevice.framework)

    private typealias NotificationCallbackFn = @convention(c) (UnsafeRawPointer?, UnsafeMutableRawPointer?) -> Void
    private typealias SubscribeWithOptionsFn = @convention(c) (
        NotificationCallbackFn,
        UInt32,
        UInt32,
        UnsafeMutableRawPointer?,
        UnsafeMutablePointer<UnsafeRawPointer?>?,
        CFDictionary?
    ) -> UInt32
    private typealias CreateDeviceListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias CopyDeviceIDFn = @convention(c) (CFTypeRef) -> Unmanaged<CFString>?
    private typealias GetInterfaceTypeFn = @convention(c) (CFTypeRef) -> Int32
    private typealias DeviceOpFn = @convention(c) (CFTypeRef) -> Int32
    private typealias CopyValueFn = @convention(c) (CFTypeRef, CFString?, CFString?) -> Unmanaged<CFTypeRef>?
    private typealias SecureStartServiceFn = @convention(c) (
        CFTypeRef,
        CFString,
        CFDictionary?,
        UnsafeMutablePointer<Unmanaged<CFTypeRef>?>
    ) -> Int32
    private typealias ServiceSendMessageFn = @convention(c) (CFTypeRef, CFTypeRef, Int) -> Int32
    private typealias ServiceReceiveMessageFn = @convention(c) (
        CFTypeRef,
        UnsafeMutablePointer<Unmanaged<CFTypeRef>?>,
        UnsafeMutablePointer<Int>?
    ) -> Int32
    private typealias ServiceInvalidateFn = @convention(c) (CFTypeRef) -> Int32

    private struct Symbols: @unchecked Sendable {
        let subscribeWithOptions: SubscribeWithOptionsFn
        let createDeviceList: CreateDeviceListFn?
        let copyDeviceID: CopyDeviceIDFn
        let getInterfaceType: GetInterfaceTypeFn
        let connect: DeviceOpFn
        let disconnect: DeviceOpFn
        let isPaired: DeviceOpFn
        let pair: DeviceOpFn?
        let validatePairing: DeviceOpFn
        let startSession: DeviceOpFn
        let stopSession: DeviceOpFn
        let copyValue: CopyValueFn
        let secureStartService: SecureStartServiceFn
        let sendMessage: ServiceSendMessageFn
        let receiveMessage: ServiceReceiveMessageFn
        let invalidateService: ServiceInvalidateFn
    }

    private struct TrackedHandle: @unchecked Sendable {
        let udid: String
        let device: CFTypeRef
        let interfaceType: Int32 // 1 = USB, 2 = Wi-Fi
    }

    private let syms: Symbols?
    private let lock = NSLock()
    /// Keyed by `"udid#interfaceType"` so USB and Wi-Fi handles are tracked distinctly,
    /// while `pollAll()` prefers USB (`1`) whenever both are present.
    private var trackedHandles: [String: TrackedHandle] = [:]
    private var lastWiFiPollByUDID: [String: Date] = [:]
    private var cachedWiFiSnapshots: [String: IOSDeviceSnapshot] = [:]
    private var watchPollInFlight: Set<String> = []
    private var diagnosticsUnsupportedUDIDs: Set<String> = []
    private var subscriptionRef: UnsafeRawPointer?
    private let workerQueue = DispatchQueue(label: "local.volthub.mac.mobiledevice", qos: .utility)
    private let watchQueue = DispatchQueue(label: "local.volthub.mac.mobiledevice.watch", qos: .utility)

    var isAvailable: Bool { syms != nil }

    init() {
        let path = "/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice"
        guard let handle = dlopen(path, RTLD_NOW) else {
            self.syms = nil
            return
        }
        func load<T>(_ name: String, _ type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }

        guard let subscribeWithOptions = load("AMDeviceNotificationSubscribeWithOptions", SubscribeWithOptionsFn.self),
              let copyDeviceID = load("AMDeviceCopyDeviceIdentifier", CopyDeviceIDFn.self),
              let getInterfaceType = load("AMDeviceGetInterfaceType", GetInterfaceTypeFn.self),
              let connect = load("AMDeviceConnect", DeviceOpFn.self),
              let disconnect = load("AMDeviceDisconnect", DeviceOpFn.self),
              let isPaired = load("AMDeviceIsPaired", DeviceOpFn.self),
              let validatePairing = load("AMDeviceValidatePairing", DeviceOpFn.self),
              let startSession = load("AMDeviceStartSession", DeviceOpFn.self),
              let stopSession = load("AMDeviceStopSession", DeviceOpFn.self),
              let copyValue = load("AMDeviceCopyValue", CopyValueFn.self),
              let secureStartService = load("AMDeviceSecureStartService", SecureStartServiceFn.self),
              let sendMessage = load("AMDServiceConnectionSendMessage", ServiceSendMessageFn.self),
              let receiveMessage = load("AMDServiceConnectionReceiveMessage", ServiceReceiveMessageFn.self),
              let invalidateService = load("AMDServiceConnectionInvalidate", ServiceInvalidateFn.self)
        else {
            self.syms = nil
            return
        }

        self.syms = Symbols(
            subscribeWithOptions: subscribeWithOptions,
            createDeviceList: load("AMDCreateDeviceList", CreateDeviceListFn.self),
            copyDeviceID: copyDeviceID,
            getInterfaceType: getInterfaceType,
            connect: connect,
            disconnect: disconnect,
            isPaired: isPaired,
            pair: load("AMDevicePair", DeviceOpFn.self),
            validatePairing: validatePairing,
            startSession: startSession,
            stopSession: stopSession,
            copyValue: copyValue,
            secureStartService: secureStartService,
            sendMessage: sendMessage,
            receiveMessage: receiveMessage,
            invalidateService: invalidateService
        )

        startDiscoveryThread()
    }

    // MARK: - Background RunLoop Discovery (USB + Wi-Fi Paired Devices)

    private func startDiscoveryThread() {
        guard syms != nil else { return }
        let thread = Thread { [weak self] in
            guard let self, let syms = self.syms else { return }
            let rawSelf = Unmanaged.passUnretained(self).toOpaque()
            let options: [String: Any] = [
                "NotificationOptionSearchForPairedDevices": true,
                "NotificationOptionEnableRemoteXPC": true,
                "NotificationOptionEnableUSBMux": true
            ]
            let callback: NotificationCallbackFn = { infoPtr, contextPtr in
                guard let infoPtr, let contextPtr else { return }
                let probe = Unmanaged<MobileDeviceProbe>.fromOpaque(contextPtr).takeUnretainedValue()
                probe.handleNotification(infoPtr)
            }
            var subRef: UnsafeRawPointer?
            _ = syms.subscribeWithOptions(callback, 0, 0, rawSelf, &subRef, options as CFDictionary)
            self.subscriptionRef = subRef
            CFRunLoopRun()
        }
        thread.name = "VoltHub.MobileDeviceDiscovery"
        thread.qualityOfService = .utility
        thread.start()
    }

    private func handleNotification(_ infoPtr: UnsafeRawPointer) {
        guard let syms else { return }
        let devOpaque = infoPtr.load(as: UnsafeRawPointer?.self)
        let msg = infoPtr.load(fromByteOffset: 8, as: UInt32.self)
        guard let devOpaque else { return }
        let dev = Unmanaged<CFTypeRef>.fromOpaque(devOpaque).takeUnretainedValue()

        guard let udid = syms.copyDeviceID(dev)?.takeRetainedValue() as String?, !udid.isEmpty else { return }
        let iface = max(syms.getInterfaceType(dev), 1)
        let key = "\(udid)#\(iface)"

        lock.lock()
        defer { lock.unlock() }
        switch msg {
        case 1: // ADNCI_MSG_CONNECTED
            trackedHandles[key] = TrackedHandle(udid: udid, device: dev, interfaceType: iface)
        case 2, 3: // ADNCI_MSG_DISCONNECTED / UNSUBSCRIBED
            trackedHandles.removeValue(forKey: key)
            if !trackedHandles.values.contains(where: { $0.udid == udid }) {
                cachedWiFiSnapshots.removeValue(forKey: udid)
                lastWiFiPollByUDID.removeValue(forKey: udid)
            }
        default:
            break
        }
    }

    // MARK: - Polling

    func pollDevices() async -> [IOSDeviceSnapshot] {
        guard syms != nil else { return [] }
        return await withCheckedContinuation { continuation in
            workerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: [])
                    return
                }
                continuation.resume(returning: self.pollDevicesSync())
            }
        }
    }

    private func pollDevicesSync() -> [IOSDeviceSnapshot] {
        guard let syms else { return [] }

        // Merge synchronous USB list (`AMDCreateDeviceList`) with hotplug USB + Wi-Fi table
        var chosenByUDID: [String: TrackedHandle] = [:]

        lock.lock()
        for item in trackedHandles.values {
            if let existing = chosenByUDID[item.udid] {
                if item.interfaceType == 1 && existing.interfaceType != 1 {
                    chosenByUDID[item.udid] = item
                }
            } else {
                chosenByUDID[item.udid] = item
            }
        }
        lock.unlock()

        if let list = syms.createDeviceList?()?.takeRetainedValue() as? [CFTypeRef] {
            for dev in list {
                let iface = max(syms.getInterfaceType(dev), 1)
                guard let udid = syms.copyDeviceID(dev)?.takeRetainedValue() as String?,
                      !udid.isEmpty else { continue }
                if let existing = chosenByUDID[udid], existing.interfaceType == 1 {
                    continue
                }
                chosenByUDID[udid] = TrackedHandle(udid: udid, device: dev, interfaceType: iface)
            }
        }

        guard !chosenByUDID.isEmpty else { return [] }

        let now = Date.now
        var results: [IOSDeviceSnapshot] = []

        for udid in chosenByUDID.keys.sorted() {
            guard let handle = chosenByUDID[udid] else { continue }

            // Companion-bridged devices (`interfaceType == 3`, e.g. Apple Watch) communicate
            // over iPhone's BLE/Wi-Fi tunnel (~1.5s per session). Poll them asynchronously on
            // `watchQueue` so iPhone USB/Wi-Fi 1–3s wattage telemetry never stalls.
            if handle.interfaceType == 3 {
                lock.lock()
                let lastPoll = lastWiFiPollByUDID[udid]
                let cached = cachedWiFiSnapshots[udid]
                let inFlight = watchPollInFlight.contains(udid)
                let shouldSchedule = !inFlight && (lastPoll == nil || now.timeIntervalSince(lastPoll!) >= 6.0)
                if shouldSchedule {
                    watchPollInFlight.insert(udid)
                }
                lock.unlock()

                if shouldSchedule {
                    watchQueue.async { [weak self] in
                        self?.pollCompanionWatchSync(handle: handle, syms: syms)
                    }
                }

                if let cached, now.timeIntervalSince(cached.date) < 120.0 {
                    results.append(cached)
                } else if cached == nil {
                    // First poll: wait briefly (up to 2.5s) if possible so initial launch populates Watch immediately
                    let deadline = Date.now.addingTimeInterval(2.4)
                    while Date.now < deadline {
                        Thread.sleep(forTimeInterval: 0.12)
                        lock.lock()
                        let fresh = cachedWiFiSnapshots[udid]
                        let stillRunning = watchPollInFlight.contains(udid)
                        lock.unlock()
                        if let fresh {
                            results.append(fresh)
                            break
                        }
                        if !stillRunning { break }
                    }
                }
                continue
            }

            // Throttle wireless (Wi-Fi / RemoteXPC) polls to once every 3.0 seconds
            if handle.interfaceType != 1 {
                lock.lock()
                let lastPoll = lastWiFiPollByUDID[udid]
                let cached = cachedWiFiSnapshots[udid]
                lock.unlock()
                if let lastPoll, let cached, now.timeIntervalSince(lastPoll) < 3.0 {
                    results.append(cached)
                    continue
                }
            }

            if let snap = readSingleDevice(handle: handle, syms: syms, now: now) {
                if handle.interfaceType != 1 {
                    lock.lock()
                    lastWiFiPollByUDID[udid] = now
                    cachedWiFiSnapshots[udid] = snap
                    lock.unlock()
                }
                results.append(snap)
            } else if handle.interfaceType != 1 {
                // Keep last good Wi-Fi snapshot briefly if one wireless packet timed out
                lock.lock()
                let cached = cachedWiFiSnapshots[udid]
                lock.unlock()
                if let cached, now.timeIntervalSince(cached.date) < 25.0 {
                    results.append(cached)
                }
            }
        }

        return results
    }

    private func pollCompanionWatchSync(handle: TrackedHandle, syms: Symbols) {
        let now = Date.now
        let snap = readSingleDevice(handle: handle, syms: syms, now: now)
        lock.lock()
        watchPollInFlight.remove(handle.udid)
        if let snap {
            lastWiFiPollByUDID[handle.udid] = Date.now
            cachedWiFiSnapshots[handle.udid] = snap
        }
        lock.unlock()
    }

    private func readSingleDevice(handle: TrackedHandle, syms: Symbols, now: Date) -> IOSDeviceSnapshot? {
        let dev = handle.device
        let transport: IOSConnectionTransport = {
            switch handle.interfaceType {
            case 1: return .usb
            case 3: return .companion
            default: return .wifi
            }
        }()

        guard syms.connect(dev) == 0 else { return nil }
        defer { _ = syms.disconnect(dev) }

        func strVal(_ domain: String?, _ key: String) -> String? {
            let domCF = domain.map { $0 as CFString }
            let raw = syms.copyValue(dev, domCF, key as CFString)?.takeRetainedValue() as? String
            return raw?.replacingOccurrences(of: "\u{00A0}", with: " ")
        }

        // Unauthenticated basic lockdown keys work even before pairing session starts
        let fallbackName = strVal(nil, "DeviceName") ?? "iPhone"
        let fallbackClass = strVal(nil, "DeviceClass") ?? "iPhone"
        let fallbackProduct = strVal(nil, "ProductType") ?? ""
        let fallbackVersion = strVal(nil, "ProductVersion") ?? ""

        // Surface iPhone, iPad, and Wi-Fi RemoteXPC / Companion paired Apple Watch
        guard fallbackClass == "iPhone" || fallbackClass == "iPad" || fallbackClass == "Watch" else { return nil }

        if syms.isPaired(dev) == 0 {
            _ = syms.pair?(dev)
            if syms.isPaired(dev) == 0 {
                return unauthenticatedSnapshot(
                    udid: handle.udid,
                    now: now,
                    name: fallbackName,
                    deviceClass: fallbackClass,
                    productType: fallbackProduct,
                    iosVersion: fallbackVersion,
                    transport: transport,
                    state: .unpaired
                )
            }
        }

        // Fast path: start session directly without redundant `validatePairing` (saves ~9s on Apple Watch BLE bridge).
        // Fall back to `validatePairing` only when `startSession` fails.
        var sessionRC = syms.startSession(dev)
        if sessionRC != 0 {
            let validateRC = syms.validatePairing(dev)
            if validateRC != 0 {
                // 0xe800001a = kAMDPasswordProtectedError
                let state: IOSPairingState = (UInt32(bitPattern: validateRC) == 0xe800001a)
                    ? .passwordProtected
                    : .unpaired
                return unauthenticatedSnapshot(
                    udid: handle.udid,
                    now: now,
                    name: fallbackName,
                    deviceClass: fallbackClass,
                    productType: fallbackProduct,
                    iosVersion: fallbackVersion,
                    transport: transport,
                    state: state
                )
            }
            sessionRC = syms.startSession(dev)
        }
        guard sessionRC == 0 else {
            let state: IOSPairingState = (UInt32(bitPattern: sessionRC) == 0xe800001a)
                ? .passwordProtected
                : .sessionFailed(String(format: "0x%08x", UInt32(bitPattern: sessionRC)))
            return unauthenticatedSnapshot(
                udid: handle.udid,
                now: now,
                name: fallbackName,
                deviceClass: fallbackClass,
                productType: fallbackProduct,
                iosVersion: fallbackVersion,
                transport: transport,
                state: state
            )
        }
        defer { _ = syms.stopSession(dev) }

        let rootDict = syms.copyValue(dev, nil, nil)?.takeRetainedValue() as? [String: Any]
        func rootStr(_ key: String) -> String? {
            if let s = (rootDict?[key] as? String)?.replacingOccurrences(of: "\u{00A0}", with: " "), !s.isEmpty {
                return s
            }
            return strVal(nil, key)
        }

        let name = rootStr("DeviceName") ?? fallbackName
        let deviceClass = rootStr("DeviceClass") ?? fallbackClass
        let productType = rootStr("ProductType") ?? fallbackProduct
        let marketingName = rootStr("MarketingName")
        let iosVersion = rootStr("ProductVersion") ?? fallbackVersion
        let buildVersion = rootStr("BuildVersion")
        let serialNumber = rootStr("SerialNumber")
        let modelBase = rootStr("ModelNumber")
        let regionInfo = rootStr("RegionInfo")
        let modelNumber: String? = {
            if let m = modelBase, let r = regionInfo { return "\(m)\(r)" }
            return modelBase
        }()
        let hardwareModel = rootStr("HardwareModel")
        let hardwarePlatform = rootStr("HardwarePlatform")
        let firmwareVersion = rootStr("FirmwareVersion")
        let bluetoothAddress = rootStr("BluetoothAddress")?.uppercased()
        let wifiAddress = rootStr("WiFiAddress")?.uppercased()

        let modelDisplay = IOSDeviceSnapshot.friendlyModelName(
            productType: productType,
            marketingName: marketingName,
            deviceClass: deviceClass
        )

        // 1. Lockdownd `com.apple.mobile.battery` domain
        let battDomain = syms.copyValue(dev, "com.apple.mobile.battery" as CFString, nil)?
            .takeRetainedValue() as? [String: Any]

        // 2. Deep IORegistry via `com.apple.mobile.diagnostics_relay`
        // Skip once proven unsupported (e.g. retail watchOS returns 0xe800005d) to avoid wasting bridge airtime.
        lock.lock()
        let skipDiag = diagnosticsUnsupportedUDIDs.contains(handle.udid)
        lock.unlock()
        let diagResult = skipDiag
            ? (powerSource: nil, batteryPack: nil)
            : queryDiagnosticsBatteryRegistries(udid: handle.udid, dev: dev, syms: syms)
        let ioReg = diagResult.powerSource
        let packReg = diagResult.batteryPack
        let diagAvailable = (ioReg != nil || packReg != nil)

        let batteryData = ioReg?["BatteryData"] as? [String: Any]
        let packBatteryData = packReg?["BatteryData"] as? [String: Any]
        let packLifetime = (packBatteryData?["LifetimeData"] as? [String: Any])
            ?? (batteryData?["LifetimeData"] as? [String: Any])
        let adapterDetails = ioReg?["AdapterDetails"] as? [String: Any]
        let telemetry = ioReg?["PowerTelemetryData"] as? [String: Any]

        let percent = Self.int("BatteryCurrentCapacity", in: battDomain)
            ?? Self.int("CurrentCapacity", in: ioReg)
        let isCharging = Self.bool("BatteryIsCharging", in: battDomain)
            ?? Self.bool("IsCharging", in: ioReg)
            ?? false
        let externalConnected = Self.bool("ExternalConnected", in: ioReg)
            ?? Self.bool("ExternalConnected", in: battDomain)
            ?? isCharging
        let fullyCharged = Self.bool("FullyCharged", in: ioReg)
            ?? Self.bool("FullyCharged", in: battDomain)
            ?? (externalConnected && !isCharging && (percent ?? 0) >= 100)

        let vMV = Self.int("Voltage", in: ioReg)
            ?? Self.int("AppleRawBatteryVoltage", in: ioReg)
            ?? Self.int("Voltage", in: batteryData)
        let iMA = Self.signedInt64("InstantAmperage", in: ioReg)
            ?? Self.signedInt64("Amperage", in: ioReg)
            ?? Self.signedInt64("InstantAmperage", in: batteryData)

        let voltageV: Double? = (vMV != nil && vMV! > 1000) ? Double(vMV!) / 1000.0 : nil
        let currentA: Double? = (iMA != nil && abs(iMA!) < 50_000) ? Double(iMA!) / 1000.0 : nil

        let battWatts: Double? = {
            if let v = voltageV, let i = currentA {
                return v * i
            }
            if let mw = Self.signedInt64("BatteryPower", in: telemetry) ?? Self.signedInt64("BatteryPower", in: batteryData),
               abs(mw) < 200_000 {
                return Double(mw) / 1000.0
            }
            return nil
        }()

        let sysInVolts: Double? = {
            if let mv = Self.int("SystemVoltageIn", in: telemetry), mv > 500, mv < 60_000 {
                return Double(mv) / 1000.0
            }
            return nil
        }()
        let sysInAmps: Double? = {
            if let ma = Self.int("SystemCurrentIn", in: telemetry), ma >= 0, ma < 20_000 {
                return Double(ma) / 1000.0
            }
            return nil
        }()
        let sysInputWatts: Double? = {
            guard externalConnected else { return nil }
            if let mw = Self.int("SystemPowerIn", in: telemetry), mw > 0, mw < 200_000 {
                return Double(mw) / 1000.0
            }
            if let v = sysInVolts, let a = sysInAmps, v * a > 0 {
                return v * a
            }
            return nil
        }()
        let sysLoadWatts: Double? = {
            if let mw = Self.int("SystemLoad", in: telemetry), mw > 0, mw < 200_000 {
                return Double(mw) / 1000.0
            }
            return nil
        }()

        func decodeCentiCelsius(_ raw: Int?) -> Double? {
            guard let raw, raw != 0 else { return nil }
            let c = abs(raw) > 200 ? Double(raw) / 100.0 : Double(raw)
            return (-30.0...120.0).contains(c) ? c : nil
        }

        let tempC: Double? = {
            if let c = decodeCentiCelsius(
                Self.int("Temperature", in: packBatteryData)
                    ?? Self.int("Temperature", in: ioReg)
                    ?? Self.int("Temperature", in: batteryData)
            ) {
                return c
            }
            // Q16.16 fixed-point fallback (`AlgoTemperature`, e.g. 0x001a8000 = 26.5°C)
            if let algo = Self.int("AlgoTemperature", in: packBatteryData), algo > 65536 {
                let c = Double(Int32(bitPattern: UInt32(truncatingIfNeeded: algo))) / 65536.0
                if (-30.0...120.0).contains(c) { return c }
            }
            return nil
        }()

        let virtualTempC = decodeCentiCelsius(Self.int("VirtualTemperature", in: packBatteryData))
        let lifeMinTempC: Double? = {
            guard let raw = Self.int("MinimumTemperature", in: packLifetime), raw != 0 else { return nil }
            let c = Double(raw) / 10.0
            return (-40.0...120.0).contains(c) ? c : nil
        }()
        let lifeMaxTempC: Double? = {
            guard let raw = Self.int("MaximumTemperature", in: packLifetime), raw != 0 else { return nil }
            let c = Double(raw) / 10.0
            return (-40.0...120.0).contains(c) ? c : nil
        }()
        let lifeAvgTempC: Double? = {
            guard let raw = Self.int("AverageTemperature", in: packLifetime), (-40...120).contains(raw) else { return nil }
            return Double(raw)
        }()
        let resistanceMilliohms: Int? = {
            if let r = Self.int("RSSFiltered", in: packBatteryData) ?? Self.int("RSS", in: packBatteryData),
               r > 0, r < 2000 {
                return r
            }
            return nil
        }()

        let cycles = Self.int("CycleCount", in: ioReg)
            ?? Self.int("CycleCount", in: packBatteryData)
            ?? Self.int("CycleCount", in: batteryData)
        let designCap = Self.int("DesignCapacity", in: ioReg) ?? Self.int("DesignCapacity", in: batteryData)
        let nominalCap = Self.int("NominalChargeCapacity", in: ioReg) ?? Self.int("NominalChargeCapacity", in: batteryData)
        let rawMaxCap = Self.int("AppleRawMaxCapacity", in: ioReg) ?? Self.int("AppleRawMaxCapacity", in: batteryData)
        let rawCurCap = Self.int("AppleRawCurrentCapacity", in: ioReg) ?? Self.int("AppleRawCurrentCapacity", in: batteryData)

        let adapterDesc = (adapterDetails?["Description"] as? String)
        let adapterName = (adapterDetails?["Name"] as? String)
        let adapterManufacturer = (adapterDetails?["Manufacturer"] as? String)
        let adapterSerial = (adapterDetails?["SerialString"] as? String)
        let activePDIdx = Self.int("UsbHvcHvcIndex", in: adapterDetails)
        let lowerDesc = adapterDesc?.lowercased() ?? ""
        let isWireless = (Self.bool("IsWireless", in: adapterDetails)
            ?? (lowerDesc.contains("wireless") || lowerDesc.contains("inductive")))
            || deviceClass == "Watch"

        let ratedW: Double? = {
            if let w = Self.int("Watts", in: adapterDetails), w > 0, w < 500 {
                return Double(w)
            }
            return nil
        }()
        let negV: Double? = {
            if let mv = Self.int("Voltage", in: adapterDetails) ?? Self.int("AdapterVoltage", in: adapterDetails),
               mv > 0, mv < 60_000 {
                return Double(mv) / 1000.0
            }
            return nil
        }()
        let negA: Double? = {
            if let ma = Self.int("Current", in: adapterDetails), ma > 0, ma < 20_000 {
                return Double(ma) / 1000.0
            }
            return nil
        }()

        var profiles: [PDProfile] = []
        if let menu = adapterDetails?["UsbHvcMenu"] as? [[String: Any]] {
            for (idx, item) in menu.enumerated() {
                let mv = Self.int("MaxVoltage", in: item) ?? 0
                let ma = Self.int("MaxCurrent", in: item) ?? 0
                guard mv > 0, ma > 0, !(mv == 65535 && ma == 65535) else { continue }
                profiles.append(PDProfile(index: idx, voltageMillivolts: mv, currentMilliamps: ma))
            }
        }

        return IOSDeviceSnapshot(
            udid: handle.udid,
            date: now,
            name: name,
            deviceClass: deviceClass,
            productType: productType,
            modelDisplayName: modelDisplay,
            iosVersion: iosVersion,
            transport: transport,
            pairingState: .ready,
            percent: percent,
            isCharging: isCharging,
            externalConnected: externalConnected,
            fullyCharged: fullyCharged,
            isWirelessCharging: isWireless,
            diagnosticsAvailable: diagAvailable,
            voltageVolts: voltageV,
            currentAmps: currentA,
            batteryWatts: battWatts,
            systemInputWatts: sysInputWatts,
            systemInputVolts: sysInVolts,
            systemInputAmps: sysInAmps,
            systemLoadWatts: sysLoadWatts,
            temperatureCelsius: tempC,
            virtualTemperatureCelsius: virtualTempC,
            lifetimeMinTempCelsius: lifeMinTempC,
            lifetimeMaxTempCelsius: lifeMaxTempC,
            lifetimeAvgTempCelsius: lifeAvgTempC,
            internalResistanceMilliohms: resistanceMilliohms,
            cycleCount: cycles,
            designCapacityMAh: designCap,
            nominalMaxCapacityMAh: nominalCap,
            rawMaxCapacityMAh: rawMaxCap,
            rawCurrentCapacityMAh: rawCurCap,
            adapterName: adapterName,
            adapterManufacturer: adapterManufacturer,
            adapterSerial: adapterSerial,
            adapterDescription: adapterDesc,
            adapterRatedWatts: ratedW,
            adapterNegotiatedVolts: negV,
            adapterNegotiatedAmps: negA,
            activePDProfileIndex: activePDIdx,
            adapterProfiles: profiles,
            buildVersion: buildVersion,
            serialNumber: serialNumber,
            modelNumber: modelNumber,
            hardwareModel: hardwareModel,
            hardwarePlatform: hardwarePlatform,
            firmwareVersion: firmwareVersion,
            bluetoothAddress: bluetoothAddress,
            wifiAddress: wifiAddress
        )
    }

    private func queryDiagnosticsBatteryRegistries(
        udid: String,
        dev: CFTypeRef,
        syms: Symbols
    ) -> (powerSource: [String: Any]?, batteryPack: [String: Any]?) {
        var connUnmanaged: Unmanaged<CFTypeRef>?
        let rc = syms.secureStartService(
            dev,
            "com.apple.mobile.diagnostics_relay" as CFString,
            nil,
            &connUnmanaged
        )
        if UInt32(bitPattern: rc) == 0xe800005d {
            // Service absent on retail watchOS
            lock.lock()
            diagnosticsUnsupportedUDIDs.insert(udid)
            lock.unlock()
            return (nil, nil)
        }
        guard rc == 0, let conn = connUnmanaged?.takeRetainedValue() else { return (nil, nil) }
        defer {
            let bye: [String: Any] = ["Request": "Goodbye"]
            _ = syms.sendMessage(conn, bye as CFDictionary, 200)
            _ = syms.invalidateService(conn)
        }

        func fetchClass(_ entryClass: String) -> [String: Any]? {
            let req: [String: Any] = [
                "Request": "IORegistry",
                "EntryClass": entryClass
            ]
            guard syms.sendMessage(conn, req as CFDictionary, 200) == 0 else { return nil }
            var respUnmanaged: Unmanaged<CFTypeRef>?
            var fmt: Int = 0
            guard syms.receiveMessage(conn, &respUnmanaged, &fmt) == 0,
                  let respDict = respUnmanaged?.takeRetainedValue() as? [String: Any],
                  let diag = respDict["Diagnostics"] as? [String: Any],
                  let ioReg = diag["IORegistry"] as? [String: Any],
                  !ioReg.isEmpty
            else { return nil }
            return ioReg
        }

        let ps = fetchClass("IOPMPowerSource") ?? fetchClass("AppleSmartBattery")
        let pack = fetchClass("AppleSmartBatteryPack") ?? fetchClass("AppleSmartBatteryBank")
        return (ps, pack)
    }

    private func unauthenticatedSnapshot(
        udid: String,
        now: Date,
        name: String,
        deviceClass: String,
        productType: String,
        iosVersion: String,
        transport: IOSConnectionTransport,
        state: IOSPairingState
    ) -> IOSDeviceSnapshot {
        IOSDeviceSnapshot(
            udid: udid,
            date: now,
            name: name,
            deviceClass: deviceClass,
            productType: productType,
            modelDisplayName: IOSDeviceSnapshot.friendlyModelName(
                productType: productType,
                marketingName: nil,
                deviceClass: deviceClass
            ),
            iosVersion: iosVersion,
            transport: transport,
            pairingState: state,
            percent: nil,
            isCharging: false,
            externalConnected: false,
            fullyCharged: false,
            isWirelessCharging: false,
            diagnosticsAvailable: false,
            voltageVolts: nil,
            currentAmps: nil,
            batteryWatts: nil,
            systemInputWatts: nil,
            systemInputVolts: nil,
            systemInputAmps: nil,
            systemLoadWatts: nil,
            temperatureCelsius: nil,
            virtualTemperatureCelsius: nil,
            lifetimeMinTempCelsius: nil,
            lifetimeMaxTempCelsius: nil,
            lifetimeAvgTempCelsius: nil,
            internalResistanceMilliohms: nil,
            cycleCount: nil,
            designCapacityMAh: nil,
            nominalMaxCapacityMAh: nil,
            rawMaxCapacityMAh: nil,
            rawCurrentCapacityMAh: nil,
            adapterName: nil,
            adapterManufacturer: nil,
            adapterSerial: nil,
            adapterDescription: nil,
            adapterRatedWatts: nil,
            adapterNegotiatedVolts: nil,
            adapterNegotiatedAmps: nil,
            activePDProfileIndex: nil,
            adapterProfiles: []
        )
    }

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
}
