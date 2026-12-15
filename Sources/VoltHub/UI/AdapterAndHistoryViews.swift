import AppKit
import Charts
import SwiftUI

struct AdapterView: View {
    @Environment(PowerMonitor.self) private var monitor

    var body: some View {
        let s = monitor.snapshot

        ScrollView {
            VStack(spacing: 16) {
                InstrumentPanel("电源适配器", icon: "powerplug") {
                    Text(s.externalConnected ? "已连接" : "未连接")
                        .fontWeight(.medium)
                        .foregroundStyle(s.externalConnected ? .green : .secondary)
                } content: {
                    if !s.externalConnected {
                        ContentUnavailableView {
                            Label("未连接电源适配器", systemImage: "powerplug")
                        } description: {
                            Text("接入 USB-C 或 MagSafe 充电器后，将自动读取 USB-PD 握手协议档位与实时输入功率。")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    } else {
                        VStack(spacing: 6) {
                            DetailRow(label: "适配器名称", value: s.adapterName ?? "USB-C / MagSafe 适配器", mono: false)
                            DetailRow(label: "额定功率上限", value: s.adapterRatedWatts.map { String(format: "%.0f W", $0) } ?? "—")
                            if let rv = s.adapterRatedVolts, let ra = s.adapterRatedAmps {
                                DetailRow(label: "协商供电协议", value: String(format: "%.2f V × %.2f A", rv, ra))
                            }
                            DetailRow(label: "实时输入功率", value: s.adapterInputWatts.map { String(format: "%.2f W", $0) } ?? "—")
                            if let iv = s.inputVoltageVolts, let ii = s.inputCurrentAmps {
                                DetailRow(label: "实时输入母线", value: String(format: "%.2f V × %.2f A", iv, ii))
                            }
                            if let loss = s.adapterEfficiencyLossWatts {
                                DetailRow(label: "适配器转换损耗", value: String(format: "%.2f W", loss))
                            }
                        }
                    }
                }

                if !s.adapterProfiles.isEmpty {
                    InstrumentPanel("USB-PD 广播档位菜单（UsbHvcMenu）", icon: "list.bullet.rectangle") {
                        Text("\(s.adapterProfiles.count) 个档位")
                    } content: {
                        VStack(spacing: 6) {
                            ForEach(s.adapterProfiles) { p in
                                DetailRow(
                                    label: "档位 #\(p.index + 1)",
                                    value: String(format: "%@ (%.0f W)", p.label, p.watts)
                                )
                            }
                        }
                    }
                }

                InstrumentPanel("USB-C 下行对外供电", icon: "cable.connector") {
                    Text("\(s.usbPowerOutPorts.count) 个活跃接口")
                } content: {
                    if s.usbPowerOutPorts.isEmpty {
                        Text("当前没有外接 USB-C 设备正在从 Mac 取电。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        VStack(spacing: 10) {
                            ForEach(s.usbPowerOutPorts) { port in
                                VStack(spacing: 4) {
                                    DetailRow(label: "接口 \(port.portIndex) 输出功率", value: String(format: "%.2f W", port.watts))
                                    DetailRow(
                                        label: "实测电压 / 电流",
                                        value: String(format: "%.3f V × %.3f A", port.voltageVolts, port.currentAmps)
                                    )
                                    DetailRow(
                                        label: "配置供电上限",
                                        value: String(format: "%.1f V × %.1f A", port.configuredVoltageVolts, port.configuredCurrentAmps)
                                    )
                                }
                                if port.id != s.usbPowerOutPorts.last?.id {
                                    Divider()
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }
}

struct HistoryView: View {
    @Environment(PowerMonitor.self) private var monitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmClearAll = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                ActiveChargeSessionSection()

                SavedSessionsPanel(confirmClearAll: $confirmClearAll)
            }
            .padding(20)
        }
        .confirmationDialog("确定要清空全部充电记录吗？", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("清空全部", role: .destructive) {
                withAnimation(reduceMotion ? nil : VHStyle.snappy) {
                    monitor.deleteAllSessions()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作无法撤销，所有已保存的充电会话将被永久删除。")
        }
    }
}

/// Isolated active-session observer so 1-second charging ticks never re-evaluate saved historical sessions.
private struct ActiveChargeSessionSection: View {
    @Environment(PowerMonitor.self) private var monitor

    var body: some View {
        if let active = monitor.currentSession {
            InstrumentPanel("当前充电会话", icon: "bolt.badge.clock") {
                Text("进行中 · \(VHStyle.formatDuration(seconds: active.duration))")
                    .monospacedDigit()
                    .foregroundStyle(.green)
            } content: {
                SessionSummaryAndChart(session: active, isLive: true)
            }
        }
    }
}

private struct SavedSessionsPanel: View {
    @Environment(PowerMonitor.self) private var monitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var confirmClearAll: Bool

    var body: some View {
        InstrumentPanel("历史充电记录", icon: "clock.arrow.circlepath") {
            HStack(spacing: 10) {
                Text("共 \(monitor.sessions.count) 条")
                if !monitor.sessions.isEmpty {
                    Button(role: .destructive) {
                        confirmClearAll = true
                    } label: {
                        Label("清空全部", systemImage: "trash")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }
        } content: {
            if monitor.sessions.isEmpty {
                ContentUnavailableView {
                    Label("暂无历史充电记录", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("接入电源后会自动开始记录充电功率曲线与充入能量（Wh），拔掉电源时自动保存。")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else {
                LazyVStack(spacing: 14) {
                    ForEach(monitor.sessions) { session in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .center) {
                                Text(VHStyle.formatSessionDate(session.start))
                                    .font(.headline.monospacedDigit())
                                if let name = session.adapterName, !name.isEmpty {
                                    Text(name)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text("\(session.startPercent)% → \(session.endPercent)%")
                                    .font(.callout.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(.green)
                                Button {
                                    withAnimation(reduceMotion ? nil : VHStyle.snappy) {
                                        monitor.deleteSession(session)
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.glass)
                                .controlSize(.mini)
                                .help("删除此条记录")
                            }
                            SessionSummaryAndChart(session: session, isLive: false)
                        }
                        .padding(14)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.75)
                        )
                    }
                }
            }
        }
    }
}

private struct SessionSummaryAndChart: View {
    let session: ChargeSession
    let isLive: Bool

    private static let fourColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Self.fourColumns, spacing: 10) {
                MetricTile(
                    caption: "充电时长",
                    value: VHStyle.formatDuration(seconds: session.duration),
                    unit: ""
                )
                MetricTile(
                    caption: "输入总电量",
                    value: String(format: "%.2f", session.totals.inputWattHours),
                    unit: "Wh",
                    accent: .mint
                )
                MetricTile(
                    caption: "充入电池",
                    value: String(format: "%.2f", session.totals.batteryWattHours),
                    unit: "Wh",
                    accent: .green
                )
                MetricTile(
                    caption: "峰值输入",
                    value: String(format: "%.1f", session.peakInputWatts),
                    unit: "W",
                    accent: .blue
                )
            }
            if session.samples.count >= 2 {
                ChargeSessionChartView(session: session, isLive: isLive)
            } else if isLive {
                Text("正在采集实时充电功率曲线…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
        }
    }
}

private struct ChargeSessionChartView: View {
    let session: ChargeSession
    let isLive: Bool

    @State private var hover = ChartHoverModel()

    private var hasPositiveBattery: Bool {
        session.samples.contains { ($0.batteryWatts ?? 0) > 0.1 }
    }

    private var maxOffset: Double {
        max(session.samples.last?.offset ?? 0, 1.0)
    }

    private var upperY: Double {
        let samplePeak = session.samples.reduce(0.0) { acc, pt in
            max(acc, pt.inputWatts ?? 0, max(pt.batteryWatts ?? 0, 0))
        }
        let peak = max(samplePeak, session.peakInputWatts, session.peakBatteryWatts, 10.0)
        return max(ceil(peak * 1.18 / 10.0) * 10.0, 20.0)
    }

    var body: some View {
        let hasBatt = hasPositiveBattery
        let upper = upperY
        let maxSec = maxOffset

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("充电功率曲线")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                SessionHoverHeader(
                    hover: hover,
                    samples: session.samples,
                    hasPositiveBattery: hasBatt,
                    maxOffset: maxSec
                )
            }
            .frame(height: 22)

            SessionStaticChart(
                samples: session.samples,
                hasPositiveBattery: hasBatt,
                maxOffset: maxSec,
                upperY: upper
            )
            .equatable()
            .chartOverlay { proxy in
                GeometryReader { geo in
                    let plotRect = proxy.plotFrame.map { geo[$0] } ?? .zero

                    ZStack {
                        SessionCrosshairCanvas(
                            hover: hover,
                            samples: session.samples,
                            hasPositiveBattery: hasBatt,
                            maxOffset: maxSec,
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
            .frame(height: isLive ? 175 : 150)
        }
        .padding(.top, 4)
    }

    static func formatElapsedAxis(_ seconds: Double, totalSeconds: Double) -> String {
        let s = max(Int(seconds.rounded()), 0)
        if totalSeconds < 600 {
            return String(format: "%d:%02d", s / 60, s % 60)
        } else if totalSeconds < 3600 {
            if s % 60 == 0 {
                return "\(s / 60)m"
            }
            return String(format: "%d:%02d", s / 60, s % 60)
        } else {
            let h = s / 3600
            let m = (s % 3600) / 60
            return m == 0 ? "\(h)h" : String(format: "%dh%02dm", h, m)
        }
    }
}

private struct SessionHoverHeader: View {
    let hover: ChartHoverModel
    let samples: [ChargeSample]
    let hasPositiveBattery: Bool
    let maxOffset: Double

    private var hoveredSample: ChargeSample? {
        guard let frac = hover.fraction, !samples.isEmpty else { return nil }
        let targetSec = maxOffset * frac
        return samples.min { abs($0.offset - targetSec) < abs($1.offset - targetSec) }
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if let h = hoveredSample {
                HStack(spacing: 8) {
                    Text("+\(ChargeSessionChartView.formatElapsedAxis(h.offset, totalSeconds: maxOffset))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if let w = h.inputWatts ?? (h.offset == 0 ? 0.0 : nil) {
                        Text(String(format: "输入 %.1fW", max(w, 0)))
                            .foregroundStyle(.mint)
                            .monospacedDigit()
                    }
                    if hasPositiveBattery, let bw = h.batteryWatts {
                        Text(String(format: "电池 %.1fW", max(bw, 0)))
                            .foregroundStyle(.green)
                            .monospacedDigit()
                    }
                    Text("\(h.percent)%")
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                .font(.caption)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Color.primary.opacity(0.06), in: Capsule())
            } else {
                Text("悬停查看精确数值 · \(samples.count) 点")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(height: 22)
            }
        }
        .frame(height: 22)
    }
}

private struct SessionCrosshairCanvas: View {
    let hover: ChartHoverModel
    let samples: [ChargeSample]
    let hasPositiveBattery: Bool
    let maxOffset: Double
    let proxy: ChartProxy
    let plotRect: CGRect

    var body: some View {
        let resolved: (x: CGFloat, dots: [(y: CGFloat, color: Color, r: CGFloat)])? = {
            guard let frac = hover.fraction, !samples.isEmpty, plotRect.width > 1 else { return nil }
            let targetSec = maxOffset * frac
            guard let h = samples.min(by: { abs($0.offset - targetSec) < abs($1.offset - targetSec) }),
                  let px = proxy.position(forX: h.offset) else { return nil }
            let x = min(max(plotRect.minX + px, plotRect.minX), plotRect.maxX)
            var dots: [(CGFloat, Color, CGFloat)] = []
            if let w = h.inputWatts ?? (h.offset == 0 ? 0.0 : nil), let py = proxy.position(forY: max(w, 0)) {
                dots.append((plotRect.minY + py, .mint, 3.8))
            }
            if hasPositiveBattery, let bw = h.batteryWatts, let py = proxy.position(forY: max(bw, 0)) {
                dots.append((plotRect.minY + py, .green, 3.4))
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

private struct SessionStaticChart: View, Equatable {
    let samples: [ChargeSample]
    let hasPositiveBattery: Bool
    let maxOffset: Double
    let upperY: Double

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.samples == rhs.samples
            && lhs.hasPositiveBattery == rhs.hasPositiveBattery
            && lhs.maxOffset == rhs.maxOffset
            && lhs.upperY == rhs.upperY
    }

    private func effectiveInputWatts(for sample: ChargeSample, index: Int) -> Double? {
        if let w = sample.inputWatts {
            return max(w, 0.0)
        }
        return index == 0 ? 0.0 : nil
    }

    var body: some View {
        let styleDomain = hasPositiveBattery ? ["适配器输入", "充入电池"] : ["适配器输入"]
        let styleRange: [Color] = hasPositiveBattery ? [.mint, .green] : [.mint]

        Chart {
            ForEach(Array(samples.enumerated()), id: \.element.id) { index, sample in
                if let w = effectiveInputWatts(for: sample, index: index) {
                    AreaMark(
                        x: .value("时间", sample.offset),
                        yStart: .value("基线", 0.0),
                        yEnd: .value("功率", w),
                        series: .value("面积", "输入面积")
                    )
                    .foregroundStyle(.mint.opacity(0.10))
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value("时间", sample.offset),
                        y: .value("功率", w)
                    )
                    .foregroundStyle(by: .value("类别", "适配器输入"))
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.monotone)
                }

                if hasPositiveBattery, let bw = sample.batteryWatts {
                    LineMark(
                        x: .value("时间", sample.offset),
                        y: .value("功率", max(bw, 0.0))
                    )
                    .foregroundStyle(by: .value("类别", "充入电池"))
                    .lineStyle(StrokeStyle(lineWidth: 1.6, dash: [4, 3]))
                    .interpolationMethod(.monotone)
                }
            }
        }
        .chartXScale(domain: 0...maxOffset)
        .chartYScale(domain: 0...upperY)
        .chartForegroundStyleScale(domain: styleDomain, range: styleRange)
        .chartLegend(position: .top, alignment: .leading)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let sec = value.as(Double.self) {
                        Text(ChargeSessionChartView.formatElapsedAxis(sec, totalSeconds: maxOffset))
                            .monospacedDigit()
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text("\(Int(v.rounded()))W")
                            .monospacedDigit()
                    }
                }
            }
        }
        .transaction { $0.animation = nil }
    }
}

private enum RawSensorSortOrder: String, CaseIterable, Identifiable {
    case byName = "按名称"
    case byTemp = "按温度"
    var id: String { rawValue }
}

struct RawDataView: View {
    @Environment(PowerMonitor.self) private var monitor
    @State private var copied = false
    @State private var searchText = ""
    @State private var sortOrder: RawSensorSortOrder = .byName

    private var filteredTemperatures: [HIDSensors.Reading] {
        let base: [HIDSensors.Reading]
        switch sortOrder {
        case .byName:
            base = monitor.snapshot.temperatures.sorted { ($0.name, $0.index) < ($1.name, $1.index) }
        case .byTemp:
            base = monitor.snapshot.temperatures.sorted { ($0.value, $0.name) > ($1.value, $1.name) }
        }
        guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return base }
        let q = searchText.lowercased()
        return base.filter { $0.name.lowercased().contains(q) || $0.key.lowercased().contains(q) }
    }

    var body: some View {
        let s = monitor.snapshot

        ScrollView {
            VStack(spacing: 16) {
                InstrumentPanel("硬件探针状态", icon: "cpu") {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(monitor.diagnosticSummary(), forType: .string)
                        withAnimation(VHStyle.snappy) { copied = true }
                        Task {
                            try? await Task.sleep(for: .seconds(1.6))
                            withAnimation(VHStyle.snappy) { copied = false }
                        }
                    } label: {
                        Label(copied ? "已复制诊断报告" : "复制诊断报告", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                } content: {
                    VStack(spacing: 4) {
                        DetailRow(label: "机型标识符", value: PowerSnapshot.modelIdentifier)
                        DetailRow(label: "芯片型号", value: PowerSnapshot.chipName, mono: false)
                        DetailRow(label: "HID 温度传感器数", value: "\(monitor.sensorServiceCount) 个")
                        DetailRow(label: "AppleSMC 连接", value: monitor.smcAvailable ? "已连接" : "不可用", mono: false)
                        DetailRow(label: "MobileDevice (iOS 诊断通道)", value: monitor.mobileDeviceAvailable ? "已就绪（已连接 \(monitor.iosDevices.count) 台）" : "不可用", mono: false)
                        if let smc = s.smc {
                            DetailRow(label: "SMC PSTR（整机总功耗）", value: smc.systemTotalWatts.map { String(format: "%.2f W", $0) } ?? "—")
                            DetailRow(label: "SMC PDTR（电源输入）", value: smc.dcInWatts.map { String(format: "%.2f W", $0) } ?? "—")
                            DetailRow(label: "SMC 电池母线功率", value: smc.batteryWatts.map { String(format: "%+.2f W", $0) } ?? "—")
                        }
                    }
                }

                if !s.excludedTemperatures.isEmpty {
                    InstrumentPanel("已过滤的异常 / 哨兵读数", icon: "exclamationmark.triangle") {
                        Text("已排除 \(s.excludedTemperatures.count) 项")
                    } content: {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(s.excludedTemperatures, id: \.self) { line in
                                Text(line)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                InstrumentPanel("全部实时 HID 温度传感器（原始摄氏度）", icon: "waveform.path.ecg") {
                    HStack(spacing: 8) {
                        Text("\(filteredTemperatures.count) / \(s.temperatures.count) 个")
                        GlassEffectContainer(spacing: 5) {
                            HStack(spacing: 5) {
                                ForEach(RawSensorSortOrder.allCases) { mode in
                                    Button(mode.rawValue) {
                                        sortOrder = mode
                                    }
                                    .glassSelectable(isSelected: sortOrder == mode)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                } content: {
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            TextField("搜索传感器名称或 SMC Key…", text: $searchText)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                            if !searchText.isEmpty {
                                Button("清除") {
                                    searchText = ""
                                }
                                .buttonStyle(.glass)
                                .controlSize(.small)
                            }
                        }

                        LazyVStack(spacing: 2) {
                            ForEach(filteredTemperatures) { r in
                                DetailRow(
                                    label: r.key.isEmpty ? r.name : "\(r.name) [\(r.key)]",
                                    value: String(format: "%.2f °C", r.value)
                                )
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }
}

struct SettingsView: View {
    @Environment(PowerMonitor.self) private var monitor

    var body: some View {
        @Bindable var m = monitor

        Form {
            Section("显示与菜单栏") {
                Picker("顶部菜单栏显示内容", selection: $m.menuBarMode) {
                    ForEach(MenuBarDisplayMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }

                if m.menuBarMode.showsDeviceBatteries {
                    Toggle("在菜单栏显示 Mac 电量", isOn: $m.menuBarShowMac)
                    Toggle("在菜单栏显示 iPhone / iPad 电量", isOn: $m.menuBarShowIOS)
                    Toggle("在菜单栏显示 Apple Watch 电量", isOn: $m.menuBarShowWatch)
                    Toggle("在菜单栏显示 AirPods 与蓝牙配件电量", isOn: $m.menuBarShowAccessories)
                }

                Picker("传感器刷新频率", selection: $m.refreshInterval) {
                    Text("每 1 秒").tag(1.0)
                    Text("每 2 秒").tag(2.0)
                    Text("每 5 秒").tag(5.0)
                }
            }

            Section("关于 VoltHub") {
                DetailRow(label: "当前硬件", value: "\(PowerSnapshot.chipName) (\(PowerSnapshot.modelIdentifier))", mono: false)
                DetailRow(label: "数据来源", value: "IOKit · IOHIDEventSystemClient · AppleSMC", mono: false)
                DetailRow(label: "网络权限", value: "无任何网络代码（100% 本地运行）", mono: false)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 390)
    }
}
