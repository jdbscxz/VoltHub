import AppKit
import CoreGraphics
import Foundation
import Observation

struct LiveSample: Identifiable, Hashable, Sendable {
    let date: Date
    let inputWatts: Double?
    let systemLoadWatts: Double?
    let batteryWatts: Double?
    let hottestTemp: Double?
    var id: Date { date }
}

enum MenuBarDisplayMode: String, CaseIterable, Identifiable {
    case deviceBatteries = "全设备电量"
    case wattsAndDevices = "功耗 + 设备电量"
    case wattsAndTemp = "功耗 + 温度"
    case percentAndWatts = "电量 + 功耗"
    case wattsOnly = "仅显示功耗"
    case iconOnly = "仅显示图标"

    var id: String { rawValue }

    var showsDeviceBatteries: Bool {
        self == .deviceBatteries || self == .wattsAndDevices
    }
}

struct MenuBarBadgeItem: Equatable {
    let symbol: String
    let text: String
    let isCharging: Bool
}

@MainActor
@Observable
final class PowerMonitor {
    static let dashboardWindowID = "vh.dashboard"

    /// Published to the main Dashboard window (paused whenever unfocused, non-key, occluded,
    /// or inside Mission Control / Exposé / App Switcher so ZERO `@Observable` mutations or
    /// CoreAnimation commits occur in background / Mission Control).
    private(set) var snapshot = PowerSnapshot()
    private(set) var live: [LiveSample] = []

    /// Published ONLY while the Menu Bar popover is actually open on screen.
    private(set) var popoverSnapshot = PowerSnapshot()
    private(set) var popoverIOSDevices: [IOSDeviceSnapshot] = []
    private(set) var popoverAccessories: [BluetoothAccessorySnapshot] = []

    /// Connected iPhones / iPads / Wi-Fi paired Apple Watches discovered via `MobileDevice.framework`.
    private(set) var iosDevices: [IOSDeviceSnapshot] = []
    private(set) var iosLiveByUDID: [String: [IOSLiveSample]] = [:]
    /// AirPods, Beats, Magic Keyboard/Mouse/Trackpad, and nearby Bluetooth Apple Watch.
    private(set) var bluetoothAccessories: [BluetoothAccessorySnapshot] = []
    private(set) var isScanningIOSDevices: Bool = false

    private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    private(set) var sessions: [ChargeSession] = []
    private(set) var currentSession: ChargeSession?
    private(set) var sessionTotals = EnergyTotals()
    private(set) var sensorServiceCount: Int = 0
    private(set) var smcAvailable: Bool = false

    /// True only when the app is active, the Dashboard window is visible & key, and
    /// Mission Control / Dock overlays are not active.
    private(set) var isDashboardActive: Bool = false

    var menuBarMode: MenuBarDisplayMode {
        didSet {
            UserDefaults.standard.set(menuBarMode.rawValue, forKey: "vh.menuBarMode")
            onMenuBarChange?()
        }
    }

    var menuBarShowMac: Bool {
        didSet {
            UserDefaults.standard.set(menuBarShowMac, forKey: "vh.menuBarShowMac")
            onMenuBarChange?()
        }
    }

    var menuBarShowIOS: Bool {
        didSet {
            UserDefaults.standard.set(menuBarShowIOS, forKey: "vh.menuBarShowIOS")
            onMenuBarChange?()
        }
    }

    var menuBarShowWatch: Bool {
        didSet {
            UserDefaults.standard.set(menuBarShowWatch, forKey: "vh.menuBarShowWatch")
            onMenuBarChange?()
        }
    }

    var menuBarShowAccessories: Bool {
        didSet {
            UserDefaults.standard.set(menuBarShowAccessories, forKey: "vh.menuBarShowAccessories")
            onMenuBarChange?()
        }
    }

    var refreshInterval: Double {
        didSet { UserDefaults.standard.set(refreshInterval, forKey: "vh.refreshInterval") }
    }

    // MARK: - Unobserved background telemetry state

    @ObservationIgnored private(set) var latestSnapshot = PowerSnapshot()
    @ObservationIgnored var onMenuBarChange: (() -> Void)?

    let fanController = FanControlManager()
    @ObservationIgnored private let probe = SensorProbe()
    @ObservationIgnored private let mobileProbe = MobileDeviceProbe()
    @ObservationIgnored private let bluetoothProbe = BluetoothAccessoryProbe()
    @ObservationIgnored private let energy = EnergyAccumulator()
    @ObservationIgnored private let store = SessionStore()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var iosTask: Task<Void, Never>?
    @ObservationIgnored private var observerTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var tick = 0
    @ObservationIgnored private var lastSampleWrite: Date = .distantPast
    @ObservationIgnored private var lastPersist: Date = .distantPast
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var isPopoverVisible = false
    @ObservationIgnored private var liveBuffer: [LiveSample] = []
    @ObservationIgnored private var latestIOSDevices: [IOSDeviceSnapshot] = []
    @ObservationIgnored private var latestAccessories: [BluetoothAccessorySnapshot] = []
    @ObservationIgnored private var iosLiveBuffer: [String: [IOSLiveSample]] = [:]
    @ObservationIgnored private var liveSessions: [ChargeSession] = []
    @ObservationIgnored private var liveCurrentSession: ChargeSession?
    @ObservationIgnored private var liveSessionTotals = EnergyTotals()
    @ObservationIgnored private var latestServiceCount = 0
    @ObservationIgnored private var latestSmcAvailable = false
    @ObservationIgnored private let maxLiveSamples = 180

    var mobileDeviceAvailable: Bool { mobileProbe.isAvailable }

    init() {
        let d = UserDefaults.standard
        if !d.bool(forKey: "vh.menuBarDefaultedToDevices_v1") {
            d.set(true, forKey: "vh.menuBarDefaultedToDevices_v1")
            d.set(MenuBarDisplayMode.deviceBatteries.rawValue, forKey: "vh.menuBarMode")
            menuBarMode = .deviceBatteries
        } else {
            menuBarMode = (d.string(forKey: "vh.menuBarMode") ?? d.string(forKey: "mw" + ".menuBarMode"))
                .flatMap(MenuBarDisplayMode.init(rawValue:)) ?? .deviceBatteries
        }
        menuBarShowMac = d.object(forKey: "vh.menuBarShowMac") as? Bool ?? true
        menuBarShowIOS = d.object(forKey: "vh.menuBarShowIOS") as? Bool ?? true
        menuBarShowWatch = d.object(forKey: "vh.menuBarShowWatch") as? Bool ?? true
        menuBarShowAccessories = d.object(forKey: "vh.menuBarShowAccessories") as? Bool ?? true
        let savedInterval = d.double(forKey: "vh.refreshInterval")
        let legacyInterval = d.double(forKey: "mw" + ".refreshInterval")
        let interval = savedInterval > 0 ? savedInterval : legacyInterval
        refreshInterval = interval > 0 ? interval : 1.0

        let notificationNames: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification,
            NSApplication.willResignActiveNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.willCloseNotification
        ]
        for name in notificationNames {
            let token = NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.recomputeDashboardActive()
                }
            }
            observerTokens.append(token)
        }

        Task {
            let loaded = await store.load()
            let merged = (self.liveSessions + loaded).sorted { $0.start > $1.start }
            self.liveSessions = merged
            self.isLoaded = true
            if self.isDashboardActive || self.tick <= 1 {
                if self.sessions != merged {
                    self.sessions = merged
                }
            }
        }
        start()
    }

    func start() {
        if task == nil {
            task = Task { [weak self] in
                while let self, !Task.isCancelled {
                    await self.refresh()
                    let sleepSeconds = max(self.refreshInterval, 0.5)
                    try? await Task.sleep(for: .seconds(sleepSeconds))
                }
            }
        }
        if iosTask == nil {
            iosTask = Task { [weak self] in
                while let self, !Task.isCancelled {
                    await self.refreshIOSDevices()
                    try? await Task.sleep(for: .seconds(2.0))
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        iosTask?.cancel()
        iosTask = nil
    }

    func scanIOSDevicesNow() {
        guard !isScanningIOSDevices else { return }
        isScanningIOSDevices = true
        Task { [weak self] in
            guard let self else { return }
            await self.refreshIOSDevices(forceBluetoothRefresh: true)
            try? await Task.sleep(for: .milliseconds(350))
            self.isScanningIOSDevices = false
        }
    }

    func setPopoverVisible(_ visible: Bool) {
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible
        if visible {
            popoverSnapshot = latestSnapshot
            popoverIOSDevices = latestIOSDevices
            popoverAccessories = latestAccessories
        }
    }

    func recomputeDashboardActive() {
        let active = computeDashboardActive()
        guard active != isDashboardActive else { return }
        isDashboardActive = active
        if active, tick >= 1 {
            flushDashboardState()
        }
    }

    private func computeDashboardActive() -> Bool {
        guard NSApp.isActive else { return false }
        let hasKeyDashboard = NSApp.windows.contains { window in
            window.identifier?.rawValue == Self.dashboardWindowID
                && window.isVisible
                && !window.isMiniaturized
                && window.isKeyWindow
                && window.occlusionState.contains(.visible)
        }
        guard hasKeyDashboard else { return false }
        guard !Self.isMissionControlOrOverlayActive() else { return false }
        return true
    }

    /// Detects Mission Control / App Exposé / Cmd+Tab App Switcher overlays, which do NOT
    /// fire `NSApplication.willResignActiveNotification` on macOS.
    private static func isMissionControlOrOverlayActive() -> Bool {
        guard let dockPID = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.dock")
            .first?.processIdentifier
        else {
            return false
        }
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }
        let screenCount = max(NSScreen.screens.count, 1)
        var dockWindowCount = 0
        for info in windowList {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == dockPID else { continue }
            dockWindowCount += 1
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            if layer != 20 || dockWindowCount > screenCount {
                return true
            }
        }
        return false
    }

    private func refresh() async {
        let nextTick = tick + 1
        let rescan = (nextTick == 1) || (nextTick % 30 == 0)
        let result = await probe.read(rescanHID: rescan)
        guard !Task.isCancelled else { return }

        tick = nextTick
        latestSnapshot = result.snapshot
        latestServiceCount = result.serviceCount
        latestSmcAvailable = result.smcAvailable
        appendLive(result.snapshot)
        updateSession(result.snapshot)
        fanController.evaluateThermalTick(snapshot: result.snapshot)

        onMenuBarChange?()

        if isPopoverVisible {
            popoverSnapshot = result.snapshot
        }

        let active = computeDashboardActive()
        if active != isDashboardActive {
            isDashboardActive = active
        }

        if active || tick == 1 {
            flushDashboardState()
        }
    }

    private func flushDashboardState() {
        let currentThermal = ProcessInfo.processInfo.thermalState
        if thermalState != currentThermal {
            thermalState = currentThermal
        }
        if sensorServiceCount != latestServiceCount {
            sensorServiceCount = latestServiceCount
        }
        if smcAvailable != latestSmcAvailable {
            smcAvailable = latestSmcAvailable
        }
        snapshot = latestSnapshot
        live = liveBuffer
        if sessions != liveSessions {
            sessions = liveSessions
        }
        if currentSession != liveCurrentSession {
            currentSession = liveCurrentSession
        }
        if sessionTotals != liveSessionTotals {
            sessionTotals = liveSessionTotals
        }
        if iosDevices != latestIOSDevices {
            iosDevices = latestIOSDevices
        }
        if iosLiveByUDID != iosLiveBuffer {
            iosLiveByUDID = iosLiveBuffer
        }
        if bluetoothAccessories != latestAccessories {
            bluetoothAccessories = latestAccessories
        }
    }

    private func refreshIOSDevices(forceBluetoothRefresh: Bool = false) async {
        async let polledIOS = mobileProbe.pollDevices()
        async let polledBT = bluetoothProbe.pollAccessories(forceRefresh: forceBluetoothRefresh)
        let (polled, rawAccessories) = await (polledIOS, polledBT)
        guard !Task.isCancelled else { return }

        // If an Apple Watch is already paired via Wi-Fi RemoteXPC (`MobileDevice`),
        // omit its Bluetooth-only placeholder card so it isn't shown twice.
        let hasPairedWatch = polled.contains(where: \.isWatch)
        let filteredAccessories = hasPairedWatch
            ? rawAccessories.filter { $0.category != .appleWatchBLE }
            : rawAccessories

        latestIOSDevices = polled
        latestAccessories = filteredAccessories

        let activeUDIDs = Set(polled.map(\.udid))
        for stale in iosLiveBuffer.keys where !activeUDIDs.contains(stale) {
            iosLiveBuffer.removeValue(forKey: stale)
        }
        for dev in polled where dev.pairingState == .ready {
            var arr = iosLiveBuffer[dev.udid] ?? []
            if let last = arr.last, abs(dev.date.timeIntervalSince(last.date)) < 0.8 {
                continue
            }
            arr.append(IOSLiveSample(
                date: dev.date,
                batteryWatts: dev.batteryWatts,
                inputWatts: dev.systemInputWatts,
                systemLoadWatts: dev.systemLoadWatts,
                temperatureCelsius: dev.temperatureCelsius,
                percent: dev.percent
            ))
            if arr.count > maxLiveSamples {
                arr.removeFirst(arr.count - maxLiveSamples)
            }
            iosLiveBuffer[dev.udid] = arr
        }

        if isPopoverVisible {
            if popoverIOSDevices != polled {
                popoverIOSDevices = polled
            }
            if popoverAccessories != filteredAccessories {
                popoverAccessories = filteredAccessories
            }
        }
        onMenuBarChange?()
        if computeDashboardActive() || tick <= 1 {
            if iosDevices != polled {
                iosDevices = polled
            }
            if iosLiveByUDID != iosLiveBuffer {
                iosLiveByUDID = iosLiveBuffer
            }
            if bluetoothAccessories != filteredAccessories {
                bluetoothAccessories = filteredAccessories
            }
        }
    }

    private func appendLive(_ s: PowerSnapshot) {
        let point = LiveSample(
            date: s.date,
            inputWatts: s.adapterInputWatts,
            systemLoadWatts: s.systemLoadWatts,
            batteryWatts: s.batteryWatts,
            hottestTemp: s.hottestSensor?.value
        )
        liveBuffer.append(point)
        if liveBuffer.count > maxLiveSamples {
            liveBuffer.removeFirst(liveBuffer.count - maxLiveSamples)
        }
    }

    private func updateSession(_ s: PowerSnapshot) {
        if s.externalConnected {
            if liveCurrentSession == nil {
                energy.reset()
                liveCurrentSession = ChargeSession(
                    start: s.date,
                    end: nil,
                    startPercent: s.percent ?? 0,
                    endPercent: s.percent ?? 0,
                    adapterName: s.adapterName,
                    adapterRatedWatts: s.adapterRatedWatts
                )
                lastSampleWrite = .distantPast
            }
            energy.add(s)
            liveSessionTotals = energy.totals
            recordSample(s)
        } else if var open = liveCurrentSession {
            open.end = s.date
            open.totals = energy.totals
            liveCurrentSession = nil
            energy.reset()
            liveSessionTotals = EnergyTotals()
            if open.totals.inputWattHours > 0.01 || open.gainedPercent > 0 {
                liveSessions.insert(open, at: 0)
                persist()
            }
        }

        if liveCurrentSession != nil, s.date.timeIntervalSince(lastPersist) >= 30 {
            persist()
        }
    }

    private func recordSample(_ s: PowerSnapshot) {
        guard var session = liveCurrentSession else { return }
        session.endPercent = s.percent ?? session.endPercent
        session.totals = energy.totals
        session.peakInputWatts = max(session.peakInputWatts, s.adapterInputWatts ?? 0)
        session.peakBatteryWatts = max(session.peakBatteryWatts, max(s.batteryWatts ?? 0, 0))
        if let bt = s.batteryTemperature {
            session.peakBatteryTemperature = max(session.peakBatteryTemperature ?? bt, bt)
        }
        if session.adapterName == nil { session.adapterName = s.adapterName }
        if session.adapterRatedWatts == nil { session.adapterRatedWatts = s.adapterRatedWatts }

        let dynamicInterval: TimeInterval = session.samples.count < 60 ? 2.0 : SessionStore.sampleInterval
        let shouldRecord = session.samples.isEmpty
            || s.date.timeIntervalSince(lastSampleWrite) >= dynamicInterval

        if shouldRecord {
            lastSampleWrite = s.date
            let offset = session.samples.isEmpty ? 0.0 : max(s.date.timeIntervalSince(session.start), 0.0)
            session.samples.append(ChargeSample(
                offset: offset,
                inputWatts: s.adapterInputWatts ?? 0.0,
                batteryWatts: s.batteryWatts,
                systemLoadWatts: s.systemLoadWatts,
                percent: s.percent ?? session.endPercent,
                batteryTemperature: s.batteryTemperature,
                hottestTemperature: s.hottestSensor?.value
            ))
            if session.samples.count > SessionStore.maxSamples {
                session.samples = session.samples.enumerated().compactMap { $0.offset.isMultiple(of: 2) ? $0.element : nil }
            }
        }
        liveCurrentSession = session
    }

    private func persist() {
        guard isLoaded else { return }
        lastPersist = .now
        let all = liveSessions + (liveCurrentSession.map { [$0] } ?? [])
        Task { await store.save(all) }
    }

    func deleteSession(_ session: ChargeSession) {
        liveSessions.removeAll { $0.id == session.id }
        sessions = liveSessions
        persist()
    }

    func deleteAllSessions() {
        liveSessions.removeAll()
        sessions.removeAll()
        Task { await store.deleteAll() }
    }

    /// Tabular-width stabilized string shown in the macOS menu bar (uses `@ObservationIgnored` `latestSnapshot`).
    var menuBarTitle: String {
        let s = latestSnapshot
        let fig = "\u{2007}" // Unicode Figure Space: exact width of one tabular digit

        let wStr: String = {
            guard let h = s.headline else { return "\(fig)—W" }
            let w = max(h.watts, 0)
            let formatted = String(format: "%.1fW", w)
            return w < 10.0 ? "\(fig)\(formatted)" : formatted
        }()

        let tStr: String = {
            guard let t = s.hottestSensor?.value else { return "" }
            let rounded = Int(t.rounded())
            let raw = "\(rounded)°C"
            return (rounded >= 0 && rounded < 10) ? "\(fig)\(raw)" : raw
        }()

        let pStr: String = {
            guard let p = s.percent else { return "" }
            return p < 10 ? "\(fig)\(p)%" : "\(p)%"
        }()

        switch menuBarMode {
        case .deviceBatteries, .wattsAndDevices:
            return ""
        case .wattsAndTemp:
            return tStr.isEmpty ? wStr : "\(wStr) · \(tStr)"
        case .percentAndWatts:
            return pStr.isEmpty ? wStr : "\(pStr) · \(wStr)"
        case .wattsOnly:
            return wStr
        case .iconOnly:
            return ""
        }
    }

    var menuBarBadges: [MenuBarBadgeItem] {
        guard menuBarMode.showsDeviceBatteries else { return [] }
        var items: [MenuBarBadgeItem] = []

        if menuBarMode == .wattsAndDevices {
            let fig = "\u{2007}"
            let wText: String = {
                guard let h = latestSnapshot.headline else { return "\(fig)—W" }
                let w = max(h.watts, 0)
                let formatted = String(format: "%.1fW", w)
                return w < 10.0 ? "\(fig)\(formatted)" : formatted
            }()
            items.append(MenuBarBadgeItem(
                symbol: menuBarSymbol,
                text: wText,
                isCharging: false
            ))
        }

        if menuBarShowMac, let macPct = latestSnapshot.percent {
            items.append(MenuBarBadgeItem(
                symbol: "laptopcomputer",
                text: "\(macPct)%",
                isCharging: latestSnapshot.isCharging
            ))
        }

        let sortedIOS = latestIOSDevices.sorted { lhs, rhs in
            if lhs.isWatch != rhs.isWatch {
                return !lhs.isWatch
            }
            return lhs.udid < rhs.udid
        }
        for dev in sortedIOS where dev.pairingState == .ready {
            guard let pct = dev.percent else { continue }
            if dev.isWatch {
                guard menuBarShowWatch else { continue }
            } else {
                guard menuBarShowIOS else { continue }
            }
            items.append(MenuBarBadgeItem(
                symbol: dev.symbol,
                text: "\(pct)%",
                isCharging: dev.isCharging
            ))
        }

        if menuBarShowAccessories {
            for acc in latestAccessories where acc.category != .appleWatchBLE {
                guard let pct = acc.primaryPercent else { continue }
                items.append(MenuBarBadgeItem(
                    symbol: acc.symbol,
                    text: "\(pct)%",
                    isCharging: acc.isChargingMain == true
                ))
            }
        }

        return items
    }

    var menuBarSymbol: String {
        if latestSnapshot.externalConnected {
            return latestSnapshot.isCharging ? "bolt.fill" : "powerplug.fill"
        }
        return "battery.100percent"
    }

    var thermalStateLabel: String {
        switch thermalState {
        case .nominal: return "正常"
        case .fair: return "微热"
        case .serious: return "较热（降频）"
        case .critical: return "过热（严重降频）"
        @unknown default: return "未知"
        }
    }

    func diagnosticSummary() -> String {
        var lines: [String] = []
        lines.append("VoltHub 诊断报告 — \(snapshot.date.ISO8601Format())")
        lines.append("机型: \(PowerSnapshot.modelIdentifier) (\(PowerSnapshot.chipName))")
        lines.append("HID 温度传感器: \(sensorServiceCount) 个, AppleSMC: \(smcAvailable ? "已连接" : "不可用")")
        lines.append("电池: \(snapshot.percent.map { "\($0)%" } ?? "无"), 充电中: \(snapshot.isCharging ? "是" : "否"), 外接电源: \(snapshot.externalConnected ? "是" : "否")")
        if let v = snapshot.batteryVoltageVolts, let i = snapshot.batteryCurrentAmps {
            lines.append(String(format: "电池母线: %.3f V, %.3f A, %.2f W", v, i, snapshot.batteryWatts ?? 0))
        }
        if let sys = snapshot.systemLoadWatts {
            lines.append(String(format: "整机功耗: %.2f W", sys))
        }
        if let inp = snapshot.adapterInputWatts {
            lines.append(String(format: "电源输入: %.2f W", inp))
        }
        if let h = snapshot.batteryHealthPercent, let c = snapshot.cycleCount {
            lines.append(String(format: "电池健康度: %.1f%% (循环 %d / %d 次)", h, c, snapshot.designCycleCount ?? 1000))
        }
        if let fans = snapshot.smc?.fans, !fans.isEmpty {
            for f in fans {
                lines.append(String(format: "风扇 %d: %.0f RPM (%.0f–%.0f)", f.index + 1, f.currentRPM, f.minRPM, f.maxRPM))
            }
        }
        if !latestIOSDevices.isEmpty {
            lines.append("\n--- 已连接 iOS 设备 (\(latestIOSDevices.count)) ---")
            for dev in latestIOSDevices {
                let pct = dev.percent.map { "\($0)%" } ?? "—"
                let watts = dev.batteryWatts.map { String(format: "%+.2fW", $0) } ?? "—"
                let temp = dev.temperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "—"
                lines.append("  \(dev.name) (\(dev.modelDisplayName), iOS \(dev.iosVersion), \(dev.transport.rawValue)): \(pct), 电芯 \(watts), 温度 \(temp)")
            }
        }
        lines.append("\n--- 温度传感器 (\(snapshot.temperatures.count)) ---")
        for t in snapshot.temperatures.sorted(by: { $0.value > $1.value }) {
            lines.append(String(format: "  %-28s %6.2f °C", (t.name as NSString).utf8String!, t.value))
        }
        return lines.joined(separator: "\n")
    }
}
