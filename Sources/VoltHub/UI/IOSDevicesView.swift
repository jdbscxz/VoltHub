import AppKit
import Charts
import SwiftUI

private enum EcosystemSelection: Equatable, Hashable {
    case ios(String)
    case accessory(String)
}

struct IOSDevicesView: View {
    @Environment(PowerMonitor.self) private var monitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: EcosystemSelection?
    @State private var isDeviceListExpanded = true

    private var activeSelection: EcosystemSelection? {
        let iosList = monitor.iosDevices
        let accList = monitor.bluetoothAccessories

        if let sel = selection {
            switch sel {
            case .ios(let udid) where iosList.contains(where: { $0.udid == udid }):
                return sel
            case .accessory(let id) where accList.contains(where: { $0.id == id }):
                return sel
            default:
                break
            }
        }
        if let firstIOS = iosList.first {
            return .ios(firstIOS.udid)
        }
        if let firstAcc = accList.first {
            return .accessory(firstAcc.id)
        }
        return nil
    }

    var body: some View {
        let devices = monitor.iosDevices
        let accessories = monitor.bluetoothAccessories
        let totalCount = devices.count + accessories.count

        ScrollView {
            VStack(spacing: 16) {
                // Top discovery & vertically expandable ecosystem selector list
                InstrumentPanel("Apple 生态设备实时监测", icon: "apps.iphone") {
                    HStack(spacing: 8) {
                        Text(totalCount == 0 ? "正在后台搜索生态设备…" : "已发现 \(totalCount) 台生态设备")
                        GlassEffectContainer(spacing: 6) {
                            HStack(spacing: 6) {
                                if totalCount > 1 {
                                    Button {
                                        withAnimation(reduceMotion ? nil : VHStyle.snappy) {
                                            isDeviceListExpanded.toggle()
                                        }
                                    } label: {
                                        Label(
                                            isDeviceListExpanded ? "收起" : "展开全部",
                                            systemImage: isDeviceListExpanded ? "chevron.up" : "chevron.down"
                                        )
                                    }
                                    .buttonStyle(.glass)
                                    .controlSize(.small)
                                }
                                Button {
                                    monitor.scanIOSDevicesNow()
                                } label: {
                                    Label(
                                        monitor.isScanningIOSDevices ? "扫描中…" : "立即刷新",
                                        systemImage: "arrow.clockwise"
                                    )
                                }
                                .buttonStyle(.glass)
                                .controlSize(.small)
                                .disabled(monitor.isScanningIOSDevices)
                            }
                        }
                    }
                } content: {
                    if totalCount == 0 {
                        emptyStateContent
                    } else {
                        ecosystemVerticalSelector(devices: devices, accessories: accessories)
                    }
                }

                switch activeSelection {
                case .ios(let udid):
                    if let dev = devices.first(where: { $0.udid == udid }) {
                        if dev.pairingState != .ready {
                            pairingNoticePanel(dev)
                        } else {
                            connectedDeviceDashboard(dev)
                        }
                    }
                case .accessory(let id):
                    if let acc = accessories.first(where: { $0.id == id }) {
                        accessoryDashboard(acc)
                    }
                case nil:
                    EmptyView()
                }
            }
            .padding(20)
        }
    }

    // MARK: - Subviews

    private var emptyStateContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            ContentUnavailableView {
                Label("暂未发现已连接的 iPhone、iPad、AirPods 或 Apple Watch", systemImage: "apps.iphone")
            } description: {
                Text("支持通过 USB / Wi-Fi（RemoteXPC）隔空读取 iPhone、iPad 与已配对 Apple Watch 的实时充放电瓦数、电池温度与真实健康度，并支持读取 AirPods 左耳 / 右耳 / 充电盒三仓电量。")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)

            Divider()

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("iPhone / iPad / Apple Watch（USB 或 Wi-Fi 隔空）", systemImage: "wifi")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("首次用数据线连接并在设备上点击「信任此电脑」（Apple Watch 可在连线时通过 Xcode 设备窗口完成一次信任），此后处于同一 Wi-Fi 即可自动无线监控功率与温度。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 6) {
                    Label("AirPods 与妙控蓝牙配件（开盒 / 近场自动同步）", systemImage: "airpodspro")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("已绑定同一 Apple 账户或曾配对过的 AirPods、Beats、妙控键盘 / 鼠标 / 触控板，无需正连接在 Mac 音频上，开盒或近场广播即可读取三仓独立电量与固件信息。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func ecosystemVerticalSelector(
        devices: [IOSDeviceSnapshot],
        accessories: [BluetoothAccessorySnapshot]
    ) -> some View {
        let current = activeSelection
        let totalCount = devices.count + accessories.count
        let visibleDevices = isDeviceListExpanded
            ? devices
            : devices.filter { current == .ios($0.udid) }
        let visibleAccessories = isDeviceListExpanded
            ? accessories
            : accessories.filter { current == .accessory($0.id) }

        return VStack(spacing: 8) {
            ForEach(visibleDevices) { dev in
                let isSelected = (current == .ios(dev.udid))
                Button {
                    if !isDeviceListExpanded && totalCount > 1 {
                        withAnimation(reduceMotion ? nil : VHStyle.snappy) {
                            isDeviceListExpanded = true
                        }
                    } else {
                        selection = .ios(dev.udid)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: dev.symbol)
                            .font(.title2)
                            .foregroundStyle(isSelected ? .blue : .secondary)
                            .frame(width: 28, alignment: .center)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(dev.name)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Label(dev.transport.rawValue, systemImage: dev.transport.symbol)
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.primary.opacity(0.07), in: Capsule())
                                    .foregroundStyle(.secondary)
                            }
                            Text("\(dev.modelDisplayName) · \(dev.osLabel) \(dev.iosVersion)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 12)

                        iosRowTrailingSummary(dev)

                        if !isDeviceListExpanded && totalCount > 1 {
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            ForEach(visibleAccessories) { acc in
                let isSelected = (current == .accessory(acc.id))
                Button {
                    if !isDeviceListExpanded && totalCount > 1 {
                        withAnimation(reduceMotion ? nil : VHStyle.snappy) {
                            isDeviceListExpanded = true
                        }
                    } else {
                        selection = .accessory(acc.id)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: acc.symbol)
                            .font(.title2)
                            .foregroundStyle(isSelected ? .blue : .secondary)
                            .frame(width: 28, alignment: .center)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(acc.name)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(acc.isConnectedToMac ? "已连 Mac" : (acc.category == .appleWatchBLE ? "近场蓝牙" : "蓝牙同步"))
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.primary.opacity(0.07), in: Capsule())
                                    .foregroundStyle(.secondary)
                            }
                            Text(accessoryStripSubtitle(acc))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 12)

                        accessoryStripTrailingBadge(acc)

                        if !isDeviceListExpanded && totalCount > 1 {
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func iosRowTrailingSummary(_ dev: IOSDeviceSnapshot) -> some View {
        if dev.pairingState != .ready {
            Text("待信任配对")
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.orange.opacity(0.14), in: Capsule())
                .foregroundStyle(.orange)
        } else {
            HStack(spacing: 10) {
                if let bw = dev.batteryWatts {
                    Text(String(format: "%+.1f W", bw))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(bw >= 0 ? .green : .orange)
                }
                if let t = dev.temperatureCelsius {
                    Text(VHStyle.formatCelsius(t))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(VHStyle.tempColor(t))
                }
                if let pct = dev.percent {
                    HStack(spacing: 3) {
                        if dev.isCharging {
                            Image(systemName: "bolt.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                        Text("\(pct)%")
                            .font(.callout.monospacedDigit().weight(.semibold))
                            .foregroundStyle(dev.isCharging ? .green : .primary)
                    }
                }
            }
        }
    }

    private func accessoryStripSubtitle(_ acc: BluetoothAccessorySnapshot) -> String {
        if acc.category == .appleWatchBLE {
            if let rssi = acc.rssi {
                return "Apple Watch · 信号 \(rssi) dBm"
            }
            return "Apple Watch · 点击查看无线配对说明"
        }
        if let fw = acc.firmwareVersion {
            return "\(acc.modelName) · 固件 \(fw)"
        }
        return acc.modelName
    }

    @ViewBuilder
    private func accessoryStripTrailingBadge(_ acc: BluetoothAccessorySnapshot) -> some View {
        if acc.isMultiBatteryEarbuds {
            HStack(spacing: 8) {
                if let l = acc.batteryLeft {
                    Text("左耳 \(l)%")
                }
                if let r = acc.batteryRight {
                    Text("右耳 \(r)%")
                }
                if let c = acc.batteryCase {
                    Text("充电盒 \(c)%")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(.primary)
        } else if let main = acc.batteryMain {
            Text("\(main)%")
                .font(.callout.monospacedDigit().weight(.semibold))
                .foregroundStyle(main <= 20 ? .red : .primary)
        } else if acc.category == .appleWatchBLE {
            Text("待配对")
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.14), in: Capsule())
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private func pairingNoticePanel(_ dev: IOSDeviceSnapshot) -> some View {
        InstrumentPanel("\(dev.name) · 需要首次信任授权", icon: dev.isWatch ? "applewatch.radiowaves.left.and.right" : "lock.iphone") {
            Text("\(dev.modelDisplayName) · \(dev.osLabel) \(dev.iosVersion)")
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(dev.isWatch ? "已通过 Wi-Fi 发现你的 \(dev.modelDisplayName)，等待手表端确认信任" : dev.pairingState.statusText)
                            .font(.callout.weight(.semibold))
                        Text(
                            dev.isWatch
                                ? "请保持手表戴在手腕并处于解锁状态，在手表「设置 → 隐私与安全性 → 开发者模式」开启后，打开 Mac 上的 Xcode（Window → Devices and Simulators）并在表盘点击一次「信任」，即可无线读取手表的实时电量、磁吸充电功率、温度与真实健康度。"
                                : "机型：\(dev.modelDisplayName)（\(dev.osLabel) \(dev.iosVersion)）· 完成信任后将自动开始读取电池电芯与充电器数据。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }

                if dev.isWatch {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            if FileManager.default.fileExists(atPath: "/Applications/Xcode.app") {
                                Button {
                                    NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Xcode.app"))
                                } label: {
                                    Label("打开 Xcode 设备窗口完成配对", systemImage: "hammer")
                                }
                                .buttonStyle(.glass)
                                .controlSize(.small)
                            }
                            Button {
                                monitor.scanIOSDevicesNow()
                            } label: {
                                Label("已完成信任，立即刷新", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func connectedDeviceDashboard(_ dev: IOSDeviceSnapshot) -> some View {
        let samples = monitor.iosLiveByUDID[dev.udid] ?? []
        if dev.isWatch && !dev.diagnosticsAvailable {
            connectedWatchDashboard(dev, samples: samples)
        } else {
            connectedFullDiagnosticsDashboard(dev, samples: samples)
        }
    }

    @ViewBuilder
    private func connectedWatchDashboard(_ dev: IOSDeviceSnapshot, samples: [IOSLiveSample]) -> some View {
        let pct = dev.percent ?? 0
        let ringTint = dev.isCharging ? .green : batteryTint(pct)
        let rateInfo = watchPercentRateSummary(samples: samples, isCharging: dev.isCharging, currentPercent: dev.percent)

        InstrumentPanel("\(dev.name) · 实时电量与无线充电遥测", icon: dev.symbol) {
            HStack(spacing: 6) {
                Label(dev.transport.rawValue, systemImage: dev.transport.symbol)
                Text("·")
                Text("\(dev.modelDisplayName) (\(dev.osLabel) \(dev.iosVersion))")
            }
        } content: {
            HStack(alignment: .center, spacing: 24) {
                WatchBatteryRingView(
                    percent: dev.percent,
                    tint: ringTint,
                    badgeText: dev.chargeBadgeText,
                    isCharging: dev.isCharging
                )

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    MetricTile(
                        caption: "当前手表电量",
                        value: dev.percent.map { "\($0)" } ?? "—",
                        unit: dev.percent != nil ? "%" : "",
                        accent: ringTint,
                        footnote: dev.fullyCharged ? "电芯已充满截止" : "GasGauge 实时电芯计"
                    )
                    MetricTile(
                        caption: "磁吸供电状态",
                        value: dev.externalConnected ? (dev.isCharging ? "磁吸快充" : "已接电源") : "腕上续航",
                        unit: "",
                        accent: dev.externalConnected ? .green : .blue,
                        footnote: dev.externalConnected ? "无线感应充电座已吸附" : "内置锂电池独立供电"
                    )
                    MetricTile(
                        caption: dev.isCharging ? "充电速率估算" : "续航变化趋势",
                        value: rateInfo.value,
                        unit: rateInfo.unit,
                        accent: dev.isCharging ? .mint : .primary,
                        footnote: rateInfo.footnote
                    )
                    MetricTile(
                        caption: "芯片与系统平台",
                        value: dev.chipDisplayName?.replacingOccurrences(of: "Apple ", with: "") ?? dev.productType,
                        unit: "",
                        accent: .indigo,
                        footnote: dev.buildVersion.map { "\(dev.osLabel) \(dev.iosVersion) (\($0))" } ?? "\(dev.osLabel) \(dev.iosVersion)"
                    )
                }
            }
        }

        WatchBatteryChartPanel(
            deviceName: dev.name,
            samples: samples,
            isCharging: dev.isCharging
        )

        HStack(alignment: .top, spacing: 16) {
            InstrumentPanel("电池与磁吸供电状态", icon: "battery.100percent", fillsHeight: true) {
                Text(dev.externalConnected ? "无线供电中" : "电池供电")
                    .foregroundStyle(dev.externalConnected ? .green : .secondary)
            } content: {
                VStack(spacing: 6) {
                    if let p = dev.percent {
                        BarRow(
                            title: "当前电量",
                            subtitle: dev.isCharging ? "磁吸充电中" : (dev.fullyCharged ? "已充满" : "放电中"),
                            valueText: "\(p)%",
                            fraction: Double(p) / 100.0,
                            color: ringTint
                        )
                        Divider().padding(.vertical, 2)
                    }
                    DetailRow(
                        label: "供电方式",
                        value: dev.externalConnected ? "Apple Watch 磁吸无线充电" : "内置锂离子电池供电",
                        mono: false
                    )
                    DetailRow(
                        label: "磁吸充电座感应",
                        value: dev.externalConnected ? "已吸附连接" : "未连接",
                        mono: false
                    )
                    DetailRow(
                        label: "充电电流状态",
                        value: dev.isCharging ? "正在充入电芯" : (dev.fullyCharged ? "已满充保护截止" : "未在充电"),
                        mono: false
                    )
                    DetailRow(
                        label: "预计充满时间",
                        value: rateInfo.etaText,
                        mono: false
                    )
                    DetailRow(
                        label: "无线连接通道",
                        value: "\(dev.transport.rawValue)（加密 Lockdown 同步）",
                        mono: false
                    )

                    Text("注：watchOS 系统未开放 diagnostics_relay 底层电芯毫伏与温度寄存器，当前通过无线加密通道实时同步电量百分比与磁吸充电状态。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
            }

            InstrumentPanel("手表硬件与固件规格", icon: "applewatch", fillsHeight: true) {
                Text(dev.productType)
                    .monospaced()
            } content: {
                VStack(spacing: 6) {
                    DetailRow(label: "识别机型", value: dev.modelDisplayName, mono: false)
                    if let mn = dev.modelNumber {
                        DetailRow(label: "销售型号", value: mn)
                    }
                    if let chip = dev.chipDisplayName {
                        let hwSuffix = dev.hardwareModel.map { " (\($0))" } ?? ""
                        DetailRow(label: "处理器平台", value: "\(chip)\(hwSuffix)", mono: false)
                    }
                    DetailRow(
                        label: "系统版本",
                        value: dev.buildVersion.map { "\(dev.osLabel) \(dev.iosVersion) (\($0))" } ?? "\(dev.osLabel) \(dev.iosVersion)"
                    )
                    if let fw = dev.firmwareVersion {
                        DetailRow(label: "引导固件版本", value: fw)
                    }
                    if let sn = dev.serialNumber {
                        DetailRow(label: "设备序列号", value: sn)
                    }
                    if let bt = dev.bluetoothAddress {
                        DetailRow(label: "蓝牙硬件地址", value: bt)
                    }
                    if let wifi = dev.wifiAddress {
                        DetailRow(label: "Wi-Fi 硬件地址", value: wifi)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func watchPercentRateSummary(
        samples: [IOSLiveSample],
        isCharging: Bool,
        currentPercent: Int?
    ) -> (value: String, unit: String, footnote: String, etaText: String) {
        let valid = samples.compactMap { s -> (Date, Int)? in
            guard let p = s.percent else { return nil }
            return (s.date, p)
        }
        guard valid.count >= 2,
              let first = valid.first,
              let last = valid.last else {
            return ("采集中", "", "正在建立电量变化基线", isCharging ? "正在根据电量增速估算…" : "未在充电")
        }
        let dt = last.0.timeIntervalSince(first.0)
        let dp = last.1 - first.1
        if dt >= 20, dp != 0 {
            let perHour = Double(dp) / (dt / 3600.0)
            let clamped = min(max(perHour, -150.0), 180.0)
            var eta = isCharging ? "正在持续计算…" : "未在充电"
            if isCharging, clamped > 1.0, let cur = currentPercent, cur < 100 {
                let mins = Int(((Double(100 - cur) / clamped) * 60.0).rounded())
                if mins > 0 && mins < 360 {
                    eta = mins >= 60 ? "约 \(mins / 60) 小时 \(mins % 60) 分钟" : "约 \(mins) 分钟"
                }
            } else if currentPercent == 100 {
                eta = "已达 100%"
            }
            return (
                String(format: "%+.1f", clamped),
                "%/h",
                "基于最近 \(Int(dt / 60) + 1) 分钟曲线推算",
                eta
            )
        }
        let steadyEta = (currentPercent == 100) ? "已达 100%" : (isCharging ? "等待跳变点推算（每 1% 更新）" : "未在充电")
        return (
            isCharging ? "充电保持" : "平稳待机",
            "",
            "已连续追踪 \(valid.count) 个采样点",
            steadyEta
        )
    }

    @ViewBuilder
    private func connectedFullDiagnosticsDashboard(_ dev: IOSDeviceSnapshot, samples: [IOSLiveSample]) -> some View {
        let headline = dev.headline
        let accent = VHStyle.powerColor(charging: dev.externalConnected, watts: headline?.watts ?? 0)

        // Hero Dial + 4 Key Metrics
        InstrumentPanel("\(dev.name) · 实时充放电遥测", icon: dev.symbol) {
            HStack(spacing: 6) {
                Label(dev.transport.rawValue, systemImage: dev.transport.symbol)
                Text("·")
                Text("\(dev.modelDisplayName) (\(dev.osLabel) \(dev.iosVersion))")
            }
        } content: {
            HStack(alignment: .center, spacing: 24) {
                PowerRingView(
                    watts: headline?.watts,
                    caption: headline?.caption ?? (dev.diagnosticsAvailable ? "待机" : "基础模式"),
                    maxWatts: dev.isWatch ? max(dev.adapterRatedWatts ?? 10, 10) : max(dev.adapterRatedWatts ?? 35, 30),
                    accent: accent,
                    badgeText: dev.chargeBadgeText,
                    isCharging: dev.isCharging,
                    isWindowActive: monitor.isDashboardActive
                )

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    MetricTile(
                        caption: "\(dev.deviceShortLabel)端口输入",
                        value: dev.systemInputWatts.map { String(format: "%.2f", $0) } ?? (dev.externalConnected ? "0.00" : "—"),
                        unit: "W",
                        accent: .mint,
                        footnote: inputRailFootnote(dev)
                    )
                    MetricTile(
                        caption: (dev.batteryWatts ?? 0) >= 0 ? "充入电芯功率" : "电芯放电功率",
                        value: dev.batteryWatts.map { String(format: "%+.2f", $0) } ?? "—",
                        unit: "W",
                        accent: (dev.batteryWatts ?? 0) >= 0 ? .green : .orange,
                        footnote: cellRailFootnote(dev) ?? "电芯实时母线"
                    )
                    if let temp = dev.temperatureCelsius {
                        MetricTile(
                            caption: "电池电芯温度",
                            value: VHStyle.formatCelsius(temp),
                            unit: "",
                            accent: VHStyle.tempColor(temp),
                            footnote: thermalFootnote(dev)
                        )
                    } else {
                        MetricTile(
                            caption: "\(dev.deviceShortLabel)整机负载",
                            value: dev.systemLoadWatts.map { String(format: "%.2f", $0) } ?? "—",
                            unit: "W",
                            accent: .blue,
                            footnote: dev.percent.map { "当前电量 \($0)%" } ?? "SystemLoad"
                        )
                    }
                    MetricTile(
                        caption: "真实电池健康度",
                        value: dev.healthPercent.map { String(format: "%.1f", $0) } ?? "—",
                        unit: "%",
                        accent: (dev.healthPercent ?? 100) >= 85 ? .green : .orange,
                        footnote: healthFootnote(dev)
                    )
                }
            }
        }

        // Real-time iPhone Power Chart (with hover temperature readout)
        IOSLiveChartPanel(
            deviceName: dev.name,
            samples: samples,
            externalConnected: dev.externalConnected
        )

        // Two-column details: Battery Health & Charger/PD (equal card heights & flush margins)
        HStack(alignment: .top, spacing: 16) {
            InstrumentPanel("电池健康与电芯详情", icon: "battery.100percent", fillsHeight: true) {
                Text(dev.productType)
                    .monospaced()
            } content: {
                VStack(spacing: 6) {
                    if let pct = dev.percent {
                        BarRow(
                            title: "当前电量",
                            subtitle: dev.isCharging ? "充电中" : (dev.fullyCharged ? "已充满" : "放电中"),
                            valueText: "\(pct)%",
                            fraction: Double(pct) / 100.0,
                            color: pct <= 20 ? .red : (dev.isCharging ? .green : .blue)
                        )
                        Divider().padding(.vertical, 2)
                    }
                    DetailRow(
                        label: "标称电池健康度",
                        value: dev.healthPercent.map { String(format: "%.1f%%", $0) } ?? "—"
                    )
                    if let rawH = dev.rawHealthPercent {
                        DetailRow(
                            label: "原始电芯健康度 (RawMax)",
                            value: String(format: "%.1f%%", rawH)
                        )
                    }
                    DetailRow(
                        label: "电池循环次数",
                        value: dev.cycleCount.map { "\($0) 次" } ?? "—"
                    )
                    DetailRow(
                        label: "容量（当前 / 标称 / 设计）",
                        value: capacitySummary(dev)
                    )
                    if let rawMax = dev.rawMaxCapacityMAh {
                        DetailRow(
                            label: "实测原始满充容量",
                            value: "\(rawMax) mAh"
                        )
                    }
                    DetailRow(
                        label: "电芯电压 / 电流",
                        value: cellRailFootnote(dev) ?? "—"
                    )
                    if let sysLoad = dev.systemLoadWatts {
                        DetailRow(
                            label: "\(dev.deviceShortLabel)系统负载",
                            value: String(format: "%.2f W", sysLoad)
                        )
                    }
                    if let temp = dev.temperatureCelsius {
                        DetailRow(
                            label: "电芯实时温度",
                            value: VHStyle.formatCelsius(temp)
                        )
                    }
                    if let vTemp = dev.virtualTemperatureCelsius {
                        DetailRow(
                            label: "机身等效温度 (Virtual)",
                            value: VHStyle.formatCelsius(vTemp)
                        )
                    }
                    if let minT = dev.lifetimeMinTempCelsius, let maxT = dev.lifetimeMaxTempCelsius {
                        let avgSuffix = dev.lifetimeAvgTempCelsius.map { "（均值 \(VHStyle.formatCelsius($0, decimals: 0))）" } ?? ""
                        DetailRow(
                            label: "生涯历史温度范围",
                            value: "\(VHStyle.formatCelsius(minT)) ~ \(VHStyle.formatCelsius(maxT))\(avgSuffix)"
                        )
                    }
                    if let r = dev.internalResistanceMilliohms {
                        DetailRow(
                            label: "电芯等效内阻 (RSS)",
                            value: "\(r) mΩ"
                        )
                    }
                    DetailRow(
                        label: "连接通道",
                        value: dev.transport.rawValue,
                        mono: false
                    )
                }
            }

            InstrumentPanel("\(dev.deviceShortLabel)充电器与供电握手", icon: "powerplug", fillsHeight: true) {
                Text(dev.externalConnected ? (dev.isWirelessCharging ? "无线供电" : "有线快充") : "未接充电器")
                    .foregroundStyle(dev.externalConnected ? .green : .secondary)
            } content: {
                if !dev.externalConnected {
                    Text("当前 \(dev.deviceClass) 未连接充电器，正由自身电池供电（仍可隔空实时监测\(dev.deviceShortLabel)放电功率与电池健康度）。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(spacing: 6) {
                        DetailRow(
                            label: "供电类型",
                            value: dev.isWirelessCharging ? (dev.isWatch ? "Apple Watch 磁吸无线充电" : "MagSafe / Qi 无线充电") : "USB-C / PD 有线充电",
                            mono: false
                        )
                        if let mfr = dev.adapterManufacturer, !mfr.isEmpty {
                            DetailRow(label: "充电器厂商", value: mfr, mono: false)
                        }
                        if let name = dev.adapterName, !name.isEmpty {
                            DetailRow(label: "充电器型号", value: name, mono: false)
                        }
                        if let sn = dev.adapterSerial, !sn.isEmpty {
                            DetailRow(label: "充电器序列号", value: sn)
                        }
                        DetailRow(
                            label: "协议额定上限",
                            value: dev.adapterRatedWatts.map { String(format: "%.0f W", $0) } ?? "—"
                        )
                        if let nv = dev.adapterNegotiatedVolts, let na = dev.adapterNegotiatedAmps {
                            DetailRow(
                                label: "当前握手协议档位",
                                value: String(format: "%.1f V × %.2f A", nv, na)
                            )
                        }
                        if let sysIn = dev.systemInputWatts {
                            DetailRow(
                                label: "\(dev.deviceShortLabel)端口实测输入",
                                value: String(format: "%.2f W", sysIn)
                            )
                        }
                        DetailRow(
                            label: "实际充入电芯",
                            value: dev.batteryWatts.map { String(format: "%+.2f W", $0) } ?? "—"
                        )

                        if !dev.adapterProfiles.isEmpty {
                            Divider().padding(.vertical, 4)
                            Text("充电器广播 PDO 档位 (\(dev.adapterProfiles.count))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            ForEach(dev.adapterProfiles) { p in
                                let isActivePDO = (dev.activePDProfileIndex == p.index)
                                HStack {
                                    HStack(spacing: 5) {
                                        Text("档位 #\(p.index + 1)")
                                            .foregroundStyle(isActivePDO ? .primary : .secondary)
                                        if isActivePDO {
                                            Text("当前握手")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.green.opacity(0.15), in: Capsule())
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    Spacer()
                                    Text(String(format: "%@ (%.0f W)", p.label, p.watts))
                                        .font(.callout.monospacedDigit())
                                        .fontWeight(isActivePDO ? .semibold : .regular)
                                        .foregroundStyle(isActivePDO ? .green : .primary)
                                }
                                .font(.callout)
                                .padding(.vertical, 3)
                            }
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func cellRailFootnote(_ dev: IOSDeviceSnapshot) -> String? {
        guard let v = dev.voltageVolts, let i = dev.currentAmps else { return nil }
        return String(format: "%.3f V · %+.2f A", v, i)
    }

    private func inputRailFootnote(_ dev: IOSDeviceSnapshot) -> String {
        if let v = dev.systemInputVolts, let a = dev.systemInputAmps {
            return String(format: "%.2f V · %.2f A", v, a)
        }
        if let rated = dev.adapterRatedWatts {
            return String(format: "协议上限 %.0f W", rated)
        }
        return dev.externalConnected ? "已接电源" : "未接充电器"
    }

    private func healthFootnote(_ dev: IOSDeviceSnapshot) -> String {
        let cyc = dev.cycleCount.map { "循环 \($0) 次" }
        let raw = dev.rawHealthPercent.map { String(format: "原始 %.1f%%", $0) }
        return [cyc, raw].compactMap { $0 }.joined(separator: " · ")
    }

    private func thermalFootnote(_ dev: IOSDeviceSnapshot) -> String {
        var parts: [String] = []
        if let vt = dev.virtualTemperatureCelsius {
            parts.append("机身 \(VHStyle.formatCelsius(vt))")
        }
        if let maxT = dev.lifetimeMaxTempCelsius {
            parts.append("历史峰值 \(VHStyle.formatCelsius(maxT))")
        }
        return parts.isEmpty ? "AppleSmartBatteryPack 电芯" : parts.joined(separator: " · ")
    }

    private func capacitySummary(_ dev: IOSDeviceSnapshot) -> String {
        let cur = dev.rawCurrentCapacityMAh.map { "\($0)" } ?? "—"
        let nom = (dev.nominalMaxCapacityMAh ?? dev.rawMaxCapacityMAh).map { "\($0)" } ?? "—"
        let des = dev.designCapacityMAh.map { "\($0)" } ?? "—"
        return "\(cur) / \(nom) / \(des) mAh"
    }

    // MARK: - AirPods / Apple Watch BLE / Magic Accessory Dashboards

    @ViewBuilder
    private func accessoryDashboard(_ acc: BluetoothAccessorySnapshot) -> some View {
        if acc.category == .appleWatchBLE {
            appleWatchBLEDashboard(acc)
        } else if acc.isMultiBatteryEarbuds {
            multiCellEarbudsDashboard(acc)
        } else {
            singleCellAccessoryDashboard(acc)
        }
    }

    @ViewBuilder
    private func multiCellEarbudsDashboard(_ acc: BluetoothAccessorySnapshot) -> some View {
        InstrumentPanel("\(acc.name) · 三仓独立电量遥测", icon: acc.symbol) {
            HStack(spacing: 6) {
                Text(acc.connectionBadgeText)
                    .foregroundStyle(acc.isConnectedToMac ? .green : .secondary)
                Text("·")
                Text(acc.modelName)
            }
        } content: {
            HStack(spacing: 14) {
                EarbudPodGaugeTile(
                    title: "左耳 (L)",
                    symbol: acc.symbol,
                    percent: acc.batteryLeft,
                    footnote: acc.serialNumberLeft.map { "序列号 \($0)" } ?? "左声道单元"
                )
                EarbudPodGaugeTile(
                    title: "右耳 (R)",
                    symbol: acc.symbol,
                    percent: acc.batteryRight,
                    footnote: acc.serialNumberRight.map { "序列号 \($0)" } ?? "右声道单元"
                )
                EarbudPodGaugeTile(
                    title: "充电盒",
                    symbol: "airpodspro.chargingcase.wireless.fill",
                    percent: acc.batteryCase,
                    footnote: acc.serialNumber.map { "序列号 \($0)" } ?? "MagSafe / USB-C 充电盒"
                )
            }
        }

        HStack(alignment: .top, spacing: 16) {
            InstrumentPanel("电量分布与连接状态", icon: "battery.100percent", fillsHeight: true) {
                Text(acc.isConnectedToMac ? "音频已连接" : "近场广播")
                    .foregroundStyle(acc.isConnectedToMac ? .green : .secondary)
            } content: {
                VStack(spacing: 6) {
                    if let l = acc.batteryLeft {
                        BarRow(
                            title: "左耳电量",
                            subtitle: "Left",
                            valueText: "\(l)%",
                            fraction: Double(l) / 100.0,
                            color: batteryTint(l)
                        )
                    }
                    if let r = acc.batteryRight {
                        BarRow(
                            title: "右耳电量",
                            subtitle: "Right",
                            valueText: "\(r)%",
                            fraction: Double(r) / 100.0,
                            color: batteryTint(r)
                        )
                    }
                    if let c = acc.batteryCase {
                        BarRow(
                            title: "充电盒电量",
                            subtitle: "Case",
                            valueText: "\(c)%",
                            fraction: Double(c) / 100.0,
                            color: batteryTint(c)
                        )
                    }
                    Divider().padding(.vertical, 2)
                    DetailRow(
                        label: "当前连接状态",
                        value: acc.isConnectedToMac ? "已连接此 Mac" : "盒内待机 / 已连 iPhone（BLE 同步）",
                        mono: false
                    )
                    if let sig = acc.signalQualityText {
                        DetailRow(label: "蓝牙信号强度", value: sig)
                    }
                    DetailRow(label: "设备类型", value: acc.category.rawValue, mono: false)
                }
            }

            InstrumentPanel("固件与硬件标识", icon: "cpu", fillsHeight: true) {
                if let pid = acc.productID {
                    Text(String(format: "0x%04X", pid))
                        .monospaced()
                }
            } content: {
                VStack(spacing: 6) {
                    DetailRow(label: "识别型号", value: acc.modelName, mono: false)
                    DetailRow(label: "耳机固件版本", value: acc.firmwareVersion ?? "—")
                    DetailRow(label: "充电盒固件版本", value: acc.caseFirmwareVersion ?? "—")
                    DetailRow(label: "充电盒 / 主序列号", value: acc.serialNumber ?? "—")
                    if let snL = acc.serialNumberLeft {
                        DetailRow(label: "左耳序列号 (L)", value: snL)
                    }
                    if let snR = acc.serialNumberRight {
                        DetailRow(label: "右耳序列号 (R)", value: snR)
                    }
                    DetailRow(label: "蓝牙硬件地址", value: acc.address ?? "—")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func singleCellAccessoryDashboard(_ acc: BluetoothAccessorySnapshot) -> some View {
        HStack(alignment: .top, spacing: 16) {
            InstrumentPanel("\(acc.name) · 电量与状态", icon: acc.symbol, fillsHeight: true) {
                Text(acc.connectionBadgeText)
                    .foregroundStyle(acc.isConnectedToMac ? .green : .secondary)
            } content: {
                VStack(spacing: 6) {
                    if let pct = acc.batteryMain {
                        BarRow(
                            title: "当前电量",
                            subtitle: (acc.isChargingMain == true) ? "充电中" : nil,
                            valueText: "\(pct)%",
                            fraction: Double(pct) / 100.0,
                            color: (acc.isChargingMain == true) ? .green : batteryTint(pct)
                        )
                        Divider().padding(.vertical, 2)
                    }
                    DetailRow(label: "连接状态", value: acc.isConnectedToMac ? "已连接此 Mac" : "蓝牙待机", mono: false)
                    if let charging = acc.isChargingMain {
                        DetailRow(label: "供电状态", value: charging ? "正在充电" : "电池供电", mono: false)
                    }
                    if let sig = acc.signalQualityText {
                        DetailRow(label: "蓝牙信号强度", value: sig)
                    }
                }
            }

            InstrumentPanel("硬件规格信息", icon: "cpu", fillsHeight: true) {
                Text(acc.category.rawValue)
            } content: {
                VStack(spacing: 6) {
                    DetailRow(label: "识别型号", value: acc.modelName, mono: false)
                    if let fw = acc.firmwareVersion {
                        DetailRow(label: "固件版本", value: fw)
                    }
                    if let sn = acc.serialNumber {
                        DetailRow(label: "序列号", value: sn)
                    }
                    DetailRow(label: "蓝牙硬件地址", value: acc.address ?? "—")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func appleWatchBLEDashboard(_ acc: BluetoothAccessorySnapshot) -> some View {
        InstrumentPanel("\(acc.name) · 近场蓝牙已发现", icon: "applewatch.radiowaves.left.and.right") {
            Text(acc.connectionBadgeText)
                .foregroundStyle(.green)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    MetricTile(
                        caption: "近场发现在线",
                        value: "已发现",
                        unit: "",
                        accent: .green,
                        footnote: "同一 Apple 账户蓝牙广播"
                    )
                    MetricTile(
                        caption: "蓝牙信号强度",
                        value: acc.rssi.map { "\($0)" } ?? "待机",
                        unit: acc.rssi != nil ? "dBm" : "",
                        accent: .blue,
                        footnote: acc.signalQualityText ?? "低功耗 BLE 近场通道"
                    )
                    MetricTile(
                        caption: "无线功率 / 温度遥测",
                        value: "待配对",
                        unit: "",
                        accent: .orange,
                        footnote: "完成一次信任即可隔空读取"
                    )
                }

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text("由于 watchOS 将手表电量加密在手表与 iPhone 的专属通道内，普通蓝牙广播无法直接读取电量百分比（macOS 系统自带的电池小组件同样无法显示 Apple Watch）。只需完成下方一次性的局域网 Wi-Fi 信任配对，VoltHub 即可像监测 iPhone 一样隔空读取手表的实时电量、磁吸充电功率、电池温度与真实健康度。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }

        HStack(alignment: .top, spacing: 16) {
            InstrumentPanel("3 步开启 Apple Watch 无线遥测", icon: "sparkles", fillsHeight: true) {
                Text("仅需首次设置")
            } content: {
                VStack(alignment: .leading, spacing: 10) {
                    watchStepRow(
                        index: "1",
                        title: "将配对的 iPhone 插线连接此 Mac",
                        detail: "保持 Apple Watch 戴在手腕处于解锁状态，并确保手表、手机与 Mac 连接在同一 Wi-Fi。"
                    )
                    watchStepRow(
                        index: "2",
                        title: "在 Xcode 中配对并开启手表开发者模式",
                        detail: "打开 Xcode（⇧⌘2 设备窗口），点击左上角「+ → Pair Nearby Device」（或在右侧 Info 中选择配对手表），即可唤醒手表「设置 → 隐私与安全性」底部的「开发者模式」，开启并重启确认一次即可。"
                    )
                    watchStepRow(
                        index: "3",
                        title: "拔掉数据线，永久享受局域网隔空监测",
                        detail: "配对成功后无需再插线，此处将自动切换为完整的 Apple Watch 实时充放电功率环、温度与健康度仪表盘。"
                    )

                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            if FileManager.default.fileExists(atPath: "/Applications/Xcode.app") {
                                Button {
                                    NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Xcode.app"))
                                } label: {
                                    Label("打开 Xcode 配对设备", systemImage: "hammer")
                                }
                                .buttonStyle(.glass)
                                .controlSize(.small)
                            }
                            Button {
                                monitor.scanIOSDevicesNow()
                            } label: {
                                Label("已完成信任，立即扫描", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 4)
                }
            }

            InstrumentPanel("已捕获的近场硬件信息", icon: "applewatch", fillsHeight: true) {
                Text("BLE")
                    .monospaced()
            } content: {
                VStack(spacing: 6) {
                    DetailRow(label: "设备名称", value: acc.name, mono: false)
                    DetailRow(label: "识别类别", value: "Apple Watch", mono: false)
                    DetailRow(label: "蓝牙硬件地址", value: acc.address ?? "—")
                    DetailRow(label: "近场信号质量", value: acc.signalQualityText ?? "近场低功耗待机", mono: false)
                    DetailRow(label: "RemoteXPC 配对状态", value: "等待首次信任授权", mono: false)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func watchStepRow(index: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(index)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.blue)
                .frame(width: 20, height: 20)
                .background(Color.blue.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func batteryTint(_ percent: Int) -> Color {
        if percent <= 20 { return .red }
        if percent <= 40 { return .orange }
        return .green
    }
}

private struct WatchBatteryRingView: View {
    let percent: Int?
    let tint: Color
    let badgeText: String
    let isCharging: Bool

    var body: some View {
        let fraction = min(max(Double(percent ?? 0) / 100.0, 0), 1)

        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 13)
                    .frame(width: 158, height: 158)

                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(tint.gradient, style: StrokeStyle(lineWidth: 13, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 158, height: 158)

                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        if isCharging {
                            Image(systemName: "bolt.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                        Text(badgeText)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isCharging ? .green : .secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background((isCharging ? Color.green : Color.primary).opacity(0.10), in: Capsule())

                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(percent.map { "\($0)" } ?? "—")
                            .font(.system(size: 38, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.primary)
                        if percent != nil {
                            Text("%")
                                .font(.system(size: 16, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text("手表实时电量")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 184)
        .padding(.vertical, 6)
    }
}

/// Zero-twitch real-time battery percentage chart for paired Apple Watch.
private struct WatchBatteryChartPanel: View {
    let deviceName: String
    let samples: [IOSLiveSample]
    let isCharging: Bool

    @State private var hover = ChartHoverModel()

    var body: some View {
        let validSamples = samples.filter { $0.percent != nil }
        let tint: Color = isCharging ? .green : .blue

        InstrumentPanel("\(deviceName) 实时电量趋势曲线", icon: "chart.xyaxis.line") {
            WatchHoverHeader(hover: hover, samples: validSamples, isCharging: isCharging)
        } content: {
            if validSamples.count < 2 {
                Text("正在采集 \(deviceName) 的实时电量曲线（每约 6 秒无线同步一次）…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                let firstDate = validSamples.first!.date
                let lastDate = max(validSamples.last!.date, firstDate.addingTimeInterval(1))

                WatchStaticPercentChart(
                    samples: validSamples,
                    firstDate: firstDate,
                    lastDate: lastDate,
                    tint: tint
                )
                .equatable()
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        let plotRect = proxy.plotFrame.map { geo[$0] } ?? .zero

                        ZStack {
                            WatchCrosshairCanvas(
                                hover: hover,
                                samples: validSamples,
                                tint: tint,
                                proxy: proxy,
                                plotRect: plotRect
                            )
                            .allowsHitTesting(false)

                            Color.clear
                                .contentShape(Rectangle())
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let loc):
                                        guard plotRect.width > 1 else { return }
                                        let clamped = min(max((loc.x - plotRect.minX) / plotRect.width, 0), 1)
                                        let quantized = (clamped * 500).rounded() / 500
                                        if hover.fraction != quantized {
                                            hover.fraction = quantized
                                        }
                                    case .ended:
                                        if hover.fraction != nil {
                                            hover.fraction = nil
                                        }
                                    }
                                }
                        }
                    }
                }
                .frame(height: 155)
            }
        }
    }
}

private struct WatchHoverHeader: View {
    let hover: ChartHoverModel
    let samples: [IOSLiveSample]
    let isCharging: Bool

    private var hoveredSample: IOSLiveSample? {
        guard let frac = hover.fraction, samples.count >= 2,
              let first = samples.first?.date, let last = samples.last?.date else { return nil }
        let target = first.addingTimeInterval(last.timeIntervalSince(first) * frac)
        return samples.min { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if let h = hoveredSample, let pct = h.percent {
                HStack(spacing: 8) {
                    Text(h.date.formatted(date: .omitted, time: .standard))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text("电量 \(pct)%")
                        .monospacedDigit()
                        .foregroundStyle(isCharging ? .green : .blue)
                }
                .font(.caption)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Color.primary.opacity(0.06), in: Capsule())
            } else {
                Text("悬停查看精确数值 · \(samples.count) 点")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(height: 22)
            }
        }
        .frame(height: 22)
    }
}

private struct WatchCrosshairCanvas: View {
    let hover: ChartHoverModel
    let samples: [IOSLiveSample]
    let tint: Color
    let proxy: ChartProxy
    let plotRect: CGRect

    var body: some View {
        let resolved: (x: CGFloat, y: CGFloat)? = {
            guard let frac = hover.fraction, samples.count >= 2, plotRect.width > 1,
                  let first = samples.first?.date, let last = samples.last?.date else { return nil }
            let target = first.addingTimeInterval(last.timeIntervalSince(first) * frac)
            guard let h = samples.min(by: { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }),
                  let pct = h.percent,
                  let px = proxy.position(forX: h.date),
                  let py = proxy.position(forY: Double(pct)) else { return nil }
            let x = min(max(plotRect.minX + px, plotRect.minX), plotRect.maxX)
            return (x, plotRect.minY + py)
        }()
        let rect = plotRect
        let bg = Color(nsColor: .controlBackgroundColor)

        Canvas { ctx, _ in
            guard let resolved else { return }
            var rule = Path()
            rule.move(to: CGPoint(x: resolved.x, y: rect.minY))
            rule.addLine(to: CGPoint(x: resolved.x, y: rect.maxY))
            ctx.stroke(
                rule,
                with: .color(Color.primary.opacity(0.28)),
                style: StrokeStyle(lineWidth: 1, dash: [3, 3])
            )
            let r: CGFloat = 3.8
            let halo = CGRect(x: resolved.x - r - 1.5, y: resolved.y - r - 1.5, width: (r + 1.5) * 2, height: (r + 1.5) * 2)
            ctx.fill(Path(ellipseIn: halo), with: .color(bg))
            let dot = CGRect(x: resolved.x - r, y: resolved.y - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: dot), with: .color(tint))
        }
    }
}

private struct WatchStaticPercentChart: View, Equatable {
    let samples: [IOSLiveSample]
    let firstDate: Date
    let lastDate: Date
    let tint: Color

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.samples == rhs.samples && lhs.tint == rhs.tint
    }

    var body: some View {
        Chart {
            ForEach(samples) { pt in
                if let pct = pt.percent {
                    let val = Double(pct)
                    AreaMark(
                        x: .value("时间", pt.date),
                        yStart: .value("基线", 0.0),
                        yEnd: .value("电量", val)
                    )
                    .foregroundStyle(tint.opacity(0.12))
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value("时间", pt.date),
                        y: .value("电量", val)
                    )
                    .foregroundStyle(tint)
                    .lineStyle(StrokeStyle(lineWidth: 2.2))
                    .interpolationMethod(.monotone)
                }
            }
        }
        .chartXScale(domain: firstDate...lastDate)
        .chartYScale(domain: 0...100)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(String(format: "%.0f%%", v))
                            .monospacedDigit()
                    }
                }
            }
        }
        .transaction { $0.animation = nil }
    }
}

private struct EarbudPodGaugeTile: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: String
    let symbol: String
    let percent: Int?
    let footnote: String

    private var tint: Color {
        guard let p = percent else { return .secondary }
        if p <= 20 { return .red }
        if p <= 40 { return .orange }
        return .green
    }

    var body: some View {
        let fraction = Double(percent ?? 0) / 100.0

        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 8)
                    .frame(width: 84, height: 84)
                Circle()
                    .trim(from: 0, to: min(max(fraction, 0), 1))
                    .stroke(tint.gradient, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 84, height: 84)
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(percent != nil ? .primary : .tertiary)
            }

            VStack(spacing: 3) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(percent.map { "\($0)%" } ?? "未在盒 / 离线")
                    .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(percent != nil ? tint : .secondary)
                Text(footnote)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.038))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
        )
    }
}

/// Zero-twitch dual-series real-time power chart for connected iPhone/iPad.
private struct IOSLiveChartPanel: View {
    let deviceName: String
    let samples: [IOSLiveSample]
    let externalConnected: Bool

    @State private var hover = ChartHoverModel()

    var body: some View {
        let hasInput = externalConnected || samples.contains { ($0.inputWatts ?? 0) > 0.05 }

        InstrumentPanel("\(deviceName) 实时功率曲线", icon: "chart.xyaxis.line") {
            IOSHoverHeader(hover: hover, samples: samples, hasInput: hasInput)
        } content: {
            if samples.count < 2 {
                Text("正在采集 \(deviceName) 的实时功率曲线（每 2–3 秒自动更新）…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 170)
            } else {
                let firstDate = samples.first!.date
                let lastDate = max(samples.last!.date, firstDate.addingTimeInterval(1))
                let peakW = samples.reduce(5.0) { acc, pt in
                    max(acc, abs(pt.batteryWatts ?? 0), pt.inputWatts ?? 0, pt.systemLoadWatts ?? 0)
                }
                let upperY = max(ceil(peakW * 1.2 / 5.0) * 5.0, 10.0)
                let hasCharge = samples.contains { ($0.batteryWatts ?? -1) >= 0 }
                let hasDischarge = samples.contains { ($0.batteryWatts ?? 1) < 0 }
                let legendPairs: [(String, Color)] = {
                    var pairs: [(String, Color)] = []
                    if hasInput { pairs.append(("端口输入", .mint)) }
                    if hasCharge { pairs.append(("充入电芯", .green)) }
                    if hasDischarge { pairs.append(("电芯放电", .orange)) }
                    return pairs.isEmpty ? [("电芯功率", .green)] : pairs
                }()

                IOSStaticChart(
                    samples: samples,
                    hasInput: hasInput,
                    firstDate: firstDate,
                    lastDate: lastDate,
                    upperY: upperY,
                    legendDomain: legendPairs.map(\.0),
                    legendRange: legendPairs.map(\.1)
                )
                .equatable()
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        let plotRect = proxy.plotFrame.map { geo[$0] } ?? .zero

                        ZStack {
                            IOSCrosshairCanvas(
                                hover: hover,
                                samples: samples,
                                hasInput: hasInput,
                                proxy: proxy,
                                plotRect: plotRect
                            )
                            .allowsHitTesting(false)

                            Color.clear
                                .contentShape(Rectangle())
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let loc):
                                        guard plotRect.width > 1 else { return }
                                        let clamped = min(max((loc.x - plotRect.minX) / plotRect.width, 0), 1)
                                        let quantized = (clamped * 500).rounded() / 500
                                        if hover.fraction != quantized {
                                            hover.fraction = quantized
                                        }
                                    case .ended:
                                        if hover.fraction != nil {
                                            hover.fraction = nil
                                        }
                                    }
                                }
                        }
                    }
                }
                .frame(height: 175)
            }
        }
    }
}

private struct IOSHoverHeader: View {
    let hover: ChartHoverModel
    let samples: [IOSLiveSample]
    let hasInput: Bool

    private var hoveredSample: IOSLiveSample? {
        guard let frac = hover.fraction, samples.count >= 2,
              let first = samples.first?.date, let last = samples.last?.date else { return nil }
        let target = first.addingTimeInterval(last.timeIntervalSince(first) * frac)
        return samples.min { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if let h = hoveredSample {
                HStack(spacing: 8) {
                    Text(h.date.formatted(date: .omitted, time: .standard))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if hasInput, let inp = h.inputWatts {
                        Text(String(format: "输入 %.2fW", max(inp, 0)))
                            .foregroundStyle(.mint)
                            .monospacedDigit()
                    }
                    if let bw = h.batteryWatts {
                        Text(String(format: "电芯 %+.2fW", bw))
                            .foregroundStyle(bw >= 0 ? .green : .orange)
                            .monospacedDigit()
                    }
                    if let t = h.temperatureCelsius {
                        Text(VHStyle.formatCelsius(t))
                            .foregroundStyle(VHStyle.tempColor(t))
                            .monospacedDigit()
                    }
                    if let pct = h.percent {
                        Text("\(pct)%")
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    }
                }
                .font(.caption)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Color.primary.opacity(0.06), in: Capsule())
            } else {
                Text("悬停查看精确数值 · \(samples.count) 点")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(height: 22)
            }
        }
        .frame(height: 22)
    }
}

private struct IOSCrosshairCanvas: View {
    let hover: ChartHoverModel
    let samples: [IOSLiveSample]
    let hasInput: Bool
    let proxy: ChartProxy
    let plotRect: CGRect

    var body: some View {
        let resolved: (x: CGFloat, dots: [(y: CGFloat, color: Color, r: CGFloat)])? = {
            guard let frac = hover.fraction, samples.count >= 2, plotRect.width > 1,
                  let first = samples.first?.date, let last = samples.last?.date else { return nil }
            let target = first.addingTimeInterval(last.timeIntervalSince(first) * frac)
            guard let h = samples.min(by: { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }),
                  let px = proxy.position(forX: h.date) else { return nil }
            let x = min(max(plotRect.minX + px, plotRect.minX), plotRect.maxX)
            var dots: [(CGFloat, Color, CGFloat)] = []
            if hasInput, let inp = h.inputWatts, let py = proxy.position(forY: max(inp, 0)) {
                dots.append((plotRect.minY + py, .mint, 3.8))
            }
            if let bw = h.batteryWatts, let py = proxy.position(forY: abs(bw)) {
                dots.append((plotRect.minY + py, bw >= 0 ? .green : .orange, 3.6))
            }
            return (x, dots)
        }()
        let rect = plotRect
        let bg = Color(nsColor: .controlBackgroundColor)

        Canvas { ctx, _ in
            guard let resolved else { return }
            var rule = Path()
            rule.move(to: CGPoint(x: resolved.x, y: rect.minY))
            rule.addLine(to: CGPoint(x: resolved.x, y: rect.maxY))
            ctx.stroke(
                rule,
                with: .color(Color.primary.opacity(0.28)),
                style: StrokeStyle(lineWidth: 1, dash: [3, 3])
            )
            for d in resolved.dots {
                let halo = CGRect(x: resolved.x - d.r - 1.5, y: d.y - d.r - 1.5, width: (d.r + 1.5) * 2, height: (d.r + 1.5) * 2)
                ctx.fill(Path(ellipseIn: halo), with: .color(bg))
                let dot = CGRect(x: resolved.x - d.r, y: d.y - d.r, width: d.r * 2, height: d.r * 2)
                ctx.fill(Path(ellipseIn: dot), with: .color(d.color))
            }
        }
    }
}

private struct IOSStaticChart: View, Equatable {
    let samples: [IOSLiveSample]
    let hasInput: Bool
    let firstDate: Date
    let lastDate: Date
    let upperY: Double
    let legendDomain: [String]
    let legendRange: [Color]

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.samples == rhs.samples
            && lhs.hasInput == rhs.hasInput
            && lhs.upperY == rhs.upperY
            && lhs.legendDomain == rhs.legendDomain
    }

    var body: some View {
        Chart {
            ForEach(samples) { pt in
                if hasInput, let inp = pt.inputWatts {
                    let w = max(inp, 0.0)
                    AreaMark(
                        x: .value("时间", pt.date),
                        yStart: .value("基线", 0.0),
                        yEnd: .value("功率", w),
                        series: .value("面积", "输入面积")
                    )
                    .foregroundStyle(.mint.opacity(0.10))
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value("时间", pt.date),
                        y: .value("功率", w)
                    )
                    .foregroundStyle(by: .value("类别", "端口输入"))
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.monotone)
                }

                if let bw = pt.batteryWatts {
                    LineMark(
                        x: .value("时间", pt.date),
                        y: .value("功率", abs(bw))
                    )
                    .foregroundStyle(by: .value("类别", bw >= 0 ? "充入电芯" : "电芯放电"))
                    .lineStyle(StrokeStyle(lineWidth: hasInput ? 1.6 : 2.0, dash: hasInput ? [4, 3] : []))
                    .interpolationMethod(.monotone)
                }
            }
        }
        .chartXScale(domain: firstDate...lastDate)
        .chartYScale(domain: 0...upperY)
        .chartForegroundStyleScale(domain: legendDomain, range: legendRange)
        .chartLegend(position: .top, alignment: .leading)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(String(format: "%.0fW", v))
                            .monospacedDigit()
                    }
                }
            }
        }
        .transaction { $0.animation = nil }
    }
}
