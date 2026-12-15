import Charts
import SwiftUI

struct PowerView: View {
    @Environment(PowerMonitor.self) private var monitor

    var body: some View {
        let s = monitor.snapshot
        let headline = s.headline
        let accent = VHStyle.powerColor(charging: s.externalConnected, watts: headline?.watts ?? 0)
        let badge: String = {
            if s.externalConnected {
                if s.isCharging { return "充电中" }
                if s.fullyCharged { return "已充满 · 外接电源" }
                return s.chargeStatusText ?? "外接电源供电"
            }
            return "电池供电"
        }()

        ScrollView {
            VStack(spacing: 16) {
                // Hero panel: Signature PowerRing + 4 Live Metric Tiles
                InstrumentPanel("实时功耗", icon: "bolt.circle") {
                    HStack(spacing: 6) {
                        if let pct = s.percent {
                            Label("\(pct)%", systemImage: s.isCharging ? "battery.100percent.bolt" : "battery.100percent")
                                .monospacedDigit()
                                .foregroundStyle(s.isCharging ? .green : .secondary)
                        }
                    }
                } content: {
                    HStack(alignment: .center, spacing: 24) {
                        PowerRingView(
                            watts: headline?.watts,
                            caption: headline?.caption ?? "暂无读数",
                            maxWatts: max(s.adapterRatedWatts ?? 70, 70),
                            accent: accent,
                            badgeText: badge,
                            isCharging: s.isCharging,
                            isWindowActive: monitor.isDashboardActive
                        )

                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            MetricTile(
                                caption: "整机系统功耗",
                                value: s.systemLoadWatts.map { String(format: "%.1f", $0) } ?? "—",
                                unit: "W",
                                accent: .blue,
                                footnote: "Mac 当前总负载"
                            )
                            MetricTile(
                                caption: (s.batteryWatts ?? 0) >= 0 ? "充入电池" : "电池放电",
                                value: s.batteryWatts.map { String(format: "%+.1f", $0) } ?? "—",
                                unit: "W",
                                accent: (s.batteryWatts ?? 0) >= 0 ? .green : .orange,
                                footnote: batteryRailFootnote(s)
                            )
                            MetricTile(
                                caption: "适配器输入",
                                value: s.adapterInputWatts.map { String(format: "%.1f", $0) } ?? (s.externalConnected ? "0.0" : "—"),
                                unit: "W",
                                accent: .mint,
                                footnote: inputRailFootnote(s)
                            )
                            MetricTile(
                                caption: "全机最高温度",
                                value: s.hottestSensor.map { VHStyle.formatCelsius($0.value) } ?? "—",
                                unit: "",
                                accent: s.hottestSensor.map { VHStyle.tempColor($0.value) } ?? .secondary,
                                footnote: s.hottestSensor?.name ?? "无温度读数"
                            )
                        }
                    }
                }

                LivePowerChartPanel(
                    samples: monitor.live,
                    externalConnected: s.externalConnected
                )

                // Battery Health & Telemetry + USB-C Power Out (equal card heights & flush margins)
                HStack(alignment: .top, spacing: 16) {
                    InstrumentPanel("电池健康与电芯遥测", icon: "battery.100percent", fillsHeight: true) {
                        Text(s.batteryHealthPercent.map { String(format: "健康度 %.1f%%", $0) } ?? "—")
                            .monospacedDigit()
                    } content: {
                        VStack(spacing: 6) {
                            if let pct = s.percent {
                                BarRow(
                                    title: "当前电量",
                                    subtitle: s.isCharging ? "充电中" : (s.fullyCharged ? "已充满" : "放电中"),
                                    valueText: "\(pct)%",
                                    fraction: Double(pct) / 100.0,
                                    color: pct <= 20 ? .red : (s.isCharging ? .green : .blue)
                                )
                                Divider().padding(.vertical, 2)
                            }
                            DetailRow(
                                label: "电池健康度",
                                value: s.batteryHealthPercent.map { String(format: "%.1f%%", $0) } ?? "—"
                            )
                            DetailRow(
                                label: "循环次数",
                                value: s.cycleCount.map { "\($0) / \(s.designCycleCount ?? 1000) 次" } ?? "—"
                            )
                            DetailRow(
                                label: "容量（当前 / 最大 / 设计）",
                                value: capacitySummary(s)
                            )
                            DetailRow(
                                label: "电芯电压 / 电流",
                                value: batteryRailFootnote(s) ?? "—"
                            )
                            DetailRow(
                                label: "电池温度",
                                value: s.batteryTemperature.map { VHStyle.formatCelsius($0) } ?? "—"
                            )
                            if let tte = s.timeRemainingMinutes, !s.externalConnected {
                                DetailRow(label: "预计剩余续航", value: VHStyle.formatDuration(minutes: tte))
                            }
                            if let ttf = s.timeToFullMinutes, s.isCharging {
                                DetailRow(label: "预计充满时间", value: VHStyle.formatDuration(minutes: ttf))
                            }
                            if let status = s.chargeStatusText {
                                DetailRow(label: "系统充电状态", value: status, mono: false)
                            }
                        }
                    }

                    if !s.usbPowerOutPorts.isEmpty {
                        InstrumentPanel("USB-C 对外供电", icon: "cable.connector", fillsHeight: true) {
                            Text("\(s.usbPowerOutPorts.count) 个活跃接口")
                        } content: {
                            VStack(spacing: 10) {
                                ForEach(s.usbPowerOutPorts) { port in
                                    VStack(alignment: .leading, spacing: 4) {
                                        DetailRow(
                                            label: "接口 \(port.portIndex)",
                                            value: String(format: "%.2f W", port.watts)
                                        )
                                        Text(String(format: "%.2f V × %.3f A（上限 %.1f V / %.1f A）",
                                                    port.voltageVolts, port.currentAmps,
                                                    port.configuredVoltageVolts, port.configuredCurrentAmps))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                    if port.id != s.usbPowerOutPorts.last?.id {
                                        Divider()
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: 300)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
    }

    private func batteryRailFootnote(_ s: PowerSnapshot) -> String? {
        guard let v = s.batteryVoltageVolts, let i = s.batteryCurrentAmps else { return nil }
        return String(format: "%.2f V · %+.2f A", v, i)
    }

    private func inputRailFootnote(_ s: PowerSnapshot) -> String? {
        if let v = s.inputVoltageVolts, let i = s.inputCurrentAmps {
            return String(format: "%.2f V · %.2f A", v, i)
        }
        if let rated = s.adapterRatedWatts {
            return String(format: "额定上限 %.0f W", rated)
        }
        return s.externalConnected ? "已连接" : "未接电源"
    }

    private func capacitySummary(_ s: PowerSnapshot) -> String {
        let cur = s.rawCurrentCapacityMAh.map { "\($0)" } ?? "—"
        let maxC = s.rawMaxCapacityMAh.map { "\($0)" } ?? "—"
        let des = s.designCapacityMAh.map { "\($0)" } ?? "—"
        return "\(cur) / \(maxC) / \(des) mAh"
    }
}

/// Live power chart panel where mouse hover mutates ONLY `ChartHoverModel`,
/// never re-evaluating `InstrumentPanel`, `Chart`, `GeometryReader`, or `onContinuousHover`.
private struct LivePowerChartPanel: View {
    let samples: [LiveSample]
    let externalConnected: Bool

    @State private var hover = ChartHoverModel()

    var body: some View {
        let hasInput = externalConnected || samples.contains { ($0.inputWatts ?? 0) > 0.05 }

        InstrumentPanel("实时功耗曲线（最近 3 分钟）", icon: "chart.xyaxis.line") {
            LivePowerHoverHeader(hover: hover, samples: samples, hasInput: hasInput)
        } content: {
            if samples.count < 2 {
                Text("正在采集数据…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 185)
            } else {
                let firstDate = samples.first!.date
                let lastDate = max(samples.last!.date, firstDate.addingTimeInterval(1))
                let hasBattCharge = samples.contains { ($0.batteryWatts ?? -1) >= 0 }
                let hasBattDischarge = samples.contains { ($0.batteryWatts ?? 1) < 0 }
                let legendPairs: [(String, Color)] = {
                    var pairs: [(String, Color)] = [("整机功耗", .blue)]
                    if hasInput { pairs.append(("适配器输入", .mint)) }
                    if hasBattCharge { pairs.append(("电池充电", .green)) }
                    if hasBattDischarge { pairs.append(("电池放电", .orange)) }
                    return pairs
                }()
                let peakW = samples.reduce(10.0) { acc, pt in
                    max(acc, pt.systemLoadWatts ?? 0, pt.inputWatts ?? 0, abs(pt.batteryWatts ?? 0))
                }
                let upperY = max(ceil(peakW * 1.18 / 10.0) * 10.0, 20.0)

                LivePowerStaticChart(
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
                            LivePowerCrosshairCanvas(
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
                .frame(height: 185)
            }
        }
    }
}

private struct LivePowerHoverHeader: View {
    let hover: ChartHoverModel
    let samples: [LiveSample]
    let hasInput: Bool

    private var hoveredSample: LiveSample? {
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
                    if let sys = h.systemLoadWatts {
                        Text(String(format: "整机 %.1fW", max(sys, 0)))
                            .foregroundStyle(.blue)
                            .monospacedDigit()
                    }
                    if hasInput, let inp = h.inputWatts {
                        Text(String(format: "输入 %.1fW", max(inp, 0)))
                            .foregroundStyle(.mint)
                            .monospacedDigit()
                    }
                    if let batt = h.batteryWatts {
                        Text(String(format: "电池 %+.1fW", batt))
                            .foregroundStyle(batt >= 0 ? .green : .orange)
                            .monospacedDigit()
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

private struct LivePowerCrosshairCanvas: View {
    let hover: ChartHoverModel
    let samples: [LiveSample]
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
            if let sys = h.systemLoadWatts, let py = proxy.position(forY: max(sys, 0)) {
                dots.append((plotRect.minY + py, .blue, 3.8))
            }
            if hasInput, let inp = h.inputWatts, let py = proxy.position(forY: max(inp, 0)) {
                dots.append((plotRect.minY + py, .mint, 3.8))
            }
            if let batt = h.batteryWatts, let py = proxy.position(forY: abs(batt)) {
                dots.append((plotRect.minY + py, batt >= 0 ? .green : .orange, 3.4))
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

private struct LivePowerStaticChart: View, Equatable {
    let samples: [LiveSample]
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
                if let sys = pt.systemLoadWatts {
                    let clampedSys = max(sys, 0.0)
                    AreaMark(
                        x: .value("时间", pt.date),
                        yStart: .value("基线", 0.0),
                        yEnd: .value("功率", clampedSys),
                        series: .value("面积", "整机面积")
                    )
                    .foregroundStyle(.blue.opacity(0.08))
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value("时间", pt.date),
                        y: .value("功率", clampedSys)
                    )
                    .foregroundStyle(by: .value("曲线", "整机功耗"))
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.monotone)
                }
                if hasInput, let inp = pt.inputWatts {
                    LineMark(
                        x: .value("时间", pt.date),
                        y: .value("功率", max(inp, 0.0))
                    )
                    .foregroundStyle(by: .value("曲线", "适配器输入"))
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.monotone)
                }
                if let batt = pt.batteryWatts {
                    LineMark(
                        x: .value("时间", pt.date),
                        y: .value("功率", abs(batt))
                    )
                    .foregroundStyle(by: .value("曲线", batt >= 0 ? "电池充电" : "电池放电"))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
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
                        Text("\(Int(v.rounded()))W")
                            .monospacedDigit()
                    }
                }
            }
        }
        .transaction { $0.animation = nil }
    }
}
