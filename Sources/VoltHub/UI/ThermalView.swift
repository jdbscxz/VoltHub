import Charts
import SwiftUI

struct ThermalView: View {
    @Environment(PowerMonitor.self) private var monitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var expandedZones: Set<ThermalZone> = [.soc, .battery]

    var body: some View {
        let s = monitor.snapshot
        let colCount = s.primaryFan != nil ? 5 : 4
        let summaryCols = Array(repeating: GridItem(.flexible(), spacing: 10), count: colCount)

        ScrollView {
            VStack(spacing: 16) {
                // Summary metrics: fixed column count so card heights never jump
                LazyVGrid(columns: summaryCols, spacing: 10) {
                    MetricTile(
                        caption: "全机最高温度",
                        value: s.hottestSensor.map { VHStyle.formatCelsius($0.value) } ?? "—",
                        unit: "",
                        accent: s.hottestSensor.map { VHStyle.tempColor($0.value) } ?? .secondary,
                        footnote: s.hottestSensor?.name ?? "—"
                    )
                    MetricTile(
                        caption: "芯片核心峰值",
                        value: s.socTemperature.map { VHStyle.formatCelsius($0) } ?? "—",
                        unit: "",
                        accent: s.socTemperature.map { VHStyle.tempColor($0) } ?? .secondary,
                        footnote: "PMU tdie 传感器"
                    )
                    MetricTile(
                        caption: "电池温度中位数",
                        value: s.batteryTemperature.map { VHStyle.formatCelsius($0) } ?? "—",
                        unit: "",
                        accent: s.batteryTemperature.map { VHStyle.tempColor($0) } ?? .secondary,
                        footnote: "电量计传感器"
                    )
                    MetricTile(
                        caption: "系统温控状态",
                        value: monitor.thermalStateLabel,
                        unit: "",
                        accent: monitor.thermalState == .nominal ? .green : .orange,
                        footnote: "ProcessInfo.thermalState"
                    )
                    if let fan = s.primaryFan {
                        MetricTile(
                            caption: "风扇转速",
                            value: String(format: "%.0f", fan.currentRPM),
                            unit: "RPM",
                            accent: fan.currentRPM > 10 ? .cyan : .secondary,
                            footnote: String(format: "范围 %.0f–%.0f RPM", fan.minRPM, fan.maxRPM)
                        )
                    }
                }

                // Fan panel with interactive AppleSMC fan control (Auto / Smart Curve / Manual RPM)
                if let fans = s.smc?.fans, !fans.isEmpty {
                    FanControlPanel(fans: fans)
                }

                // Rolling temperature chart with zero-rebuild hover & sticky Y-axis hysteresis
                ThermalTrendChartPanel(samples: monitor.live)

                // Progressive-disclosure collapsible thermal zones
                VStack(spacing: 12) {
                    HStack {
                        Text("分区温度传感器")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        let allExpanded = expandedZones.count == s.temperaturesByZone.count
                        Button {
                            withAnimation(reduceMotion ? nil : VHStyle.snappy) {
                                if allExpanded {
                                    expandedZones.removeAll()
                                } else {
                                    expandedZones = Set(s.temperaturesByZone.map(\.zone))
                                }
                            }
                        } label: {
                            Label(
                                allExpanded ? "全部收起" : "全部展开",
                                systemImage: allExpanded ? "chevron.up" : "chevron.down"
                            )
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 4)

                    ForEach(s.temperaturesByZone) { group in
                        let isExpanded = expandedZones.contains(group.zone)
                        VStack(alignment: .leading, spacing: 0) {
                            Button {
                                withAnimation(reduceMotion ? nil : VHStyle.snappy) {
                                    if isExpanded {
                                        expandedZones.remove(group.zone)
                                    } else {
                                        expandedZones.insert(group.zone)
                                    }
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                    Image(systemName: group.zone.symbol)
                                        .foregroundStyle(.secondary)
                                    Text(group.zone.title)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text("\(group.readings.count) 个")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                    Spacer()
                                    if let rep = group.representative {
                                        Text(VHStyle.formatCelsius(rep))
                                            .font(.headline.monospacedDigit())
                                            .foregroundStyle(VHStyle.tempColor(rep))
                                    }
                                }
                                .padding(14)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if isExpanded {
                                Divider().padding(.horizontal, 14)
                                LazyVStack(spacing: 4) {
                                    ForEach(group.readings) { r in
                                        let isCal = SensorCatalog.isCalibrationConstant(r.name)
                                        BarRow(
                                            title: r.name,
                                            subtitle: isCal ? "校准常量" : (r.key.isEmpty ? nil : r.key),
                                            valueText: VHStyle.formatCelsius(r.value),
                                            fraction: min(max((r.value - 20.0) / 80.0, 0.04), 1.0),
                                            color: isCal ? .secondary : VHStyle.tempColor(r.value)
                                        )
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                        }
                        .background(
                            Color(nsColor: .controlBackgroundColor).opacity(0.85),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                        )
                    }
                }
            }
            .padding(20)
        }
    }
}

/// Peak temperature trend panel:
/// - `ChartHoverModel` keeps hover updates strictly inside `ThermalHoverHeader` and `ThermalCrosshairCanvas`.
/// - Hysteresis Y-axis range prevents 0.1°C jitter from bouncing `floorY`/`ceilY` between 5° steps.
private struct ThermalTrendChartPanel: View {
    let samples: [LiveSample]

    @State private var hover = ChartHoverModel()
    @State private var stableBounds: (floor: Double, ceil: Double)?

    private func resolvedBounds() -> (floor: Double, ceil: Double) {
        let temps = samples.compactMap(\.hottestTemp)
        let minT = temps.min() ?? 35.0
        let maxT = temps.max() ?? 55.0
        let step = 10.0

        if let prev = stableBounds {
            var f = prev.floor
            var c = prev.ceil
            if minT < f + 1.5 {
                f = max(floor((minT - 4.0) / step) * step, 0.0)
            } else if minT > f + step + 4.0 {
                f = max(floor((minT - 4.0) / step) * step, 0.0)
            }
            if maxT > c - 1.5 {
                c = max(ceil((maxT + 5.0) / step) * step, f + step * 2)
            } else if maxT < c - step - 4.0 {
                c = max(ceil((maxT + 5.0) / step) * step, f + step * 2)
            }
            return (f, max(c, f + step * 2))
        }

        let f = max(floor((minT - 4.0) / step) * step, 0.0)
        let c = max(ceil((maxT + 5.0) / step) * step, f + step * 2)
        return (f, c)
    }

    var body: some View {
        let bounds = resolvedBounds()

        InstrumentPanel("峰值温度趋势", icon: "thermometer.high") {
            ThermalHoverHeader(hover: hover, samples: samples)
        } content: {
            if samples.count < 2 {
                Text("正在采集数据…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 155)
            } else {
                let firstDate = samples.first!.date
                let lastDate = max(samples.last!.date, firstDate.addingTimeInterval(1))

                ThermalStaticChart(
                    samples: samples,
                    firstDate: firstDate,
                    lastDate: lastDate,
                    floorY: bounds.floor,
                    ceilY: bounds.ceil
                )
                .equatable()
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        let plotRect = proxy.plotFrame.map { geo[$0] } ?? .zero

                        ZStack {
                            ThermalCrosshairCanvas(
                                hover: hover,
                                samples: samples,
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
                .onChange(of: samples.last?.date) { _, _ in
                    let next = resolvedBounds()
                    if stableBounds?.floor != next.floor || stableBounds?.ceil != next.ceil {
                        stableBounds = (next.floor, next.ceil)
                    }
                }
                .onAppear {
                    if stableBounds == nil {
                        stableBounds = (bounds.floor, bounds.ceil)
                    }
                }
            }
        }
    }
}

private struct ThermalHoverHeader: View {
    let hover: ChartHoverModel
    let samples: [LiveSample]

    private var hoveredSample: LiveSample? {
        guard let frac = hover.fraction, samples.count >= 2,
              let first = samples.first?.date, let last = samples.last?.date else { return nil }
        let target = first.addingTimeInterval(last.timeIntervalSince(first) * frac)
        return samples.min { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if let h = hoveredSample, let t = h.hottestTemp {
                HStack(spacing: 8) {
                    Text(h.date.formatted(date: .omitted, time: .standard))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(VHStyle.formatCelsius(t))
                        .foregroundStyle(VHStyle.tempColor(t))
                        .monospacedDigit()
                        .fontWeight(.semibold)
                }
                .font(.caption)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Color.primary.opacity(0.06), in: Capsule())
            } else {
                Text("悬停查看精确数值 · °C")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(height: 22)
            }
        }
        .frame(height: 22)
    }
}

private struct ThermalCrosshairCanvas: View {
    let hover: ChartHoverModel
    let samples: [LiveSample]
    let proxy: ChartProxy
    let plotRect: CGRect

    var body: some View {
        let resolved: (x: CGFloat, y: CGFloat, color: Color)? = {
            guard let frac = hover.fraction, samples.count >= 2, plotRect.width > 1,
                  let first = samples.first?.date, let last = samples.last?.date else { return nil }
            let target = first.addingTimeInterval(last.timeIntervalSince(first) * frac)
            guard let h = samples.min(by: { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }),
                  let t = h.hottestTemp,
                  let px = proxy.position(forX: h.date),
                  let py = proxy.position(forY: t) else { return nil }
            let x = min(max(plotRect.minX + px, plotRect.minX), plotRect.maxX)
            let y = min(max(plotRect.minY + py, plotRect.minY), plotRect.maxY)
            return (x, y, VHStyle.tempColor(t))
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

            let r: CGFloat = 4.0
            let halo = CGRect(x: resolved.x - r - 1.5, y: resolved.y - r - 1.5, width: (r + 1.5) * 2, height: (r + 1.5) * 2)
            ctx.fill(Path(ellipseIn: halo), with: .color(bg))
            let dot = CGRect(x: resolved.x - r, y: resolved.y - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: dot), with: .color(resolved.color))
        }
    }
}

private struct ThermalStaticChart: View, Equatable {
    let samples: [LiveSample]
    let firstDate: Date
    let lastDate: Date
    let floorY: Double
    let ceilY: Double

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.samples == rhs.samples
            && lhs.floorY == rhs.floorY
            && lhs.ceilY == rhs.ceilY
    }

    var body: some View {
        Chart {
            ForEach(samples) { pt in
                if let val = pt.hottestTemp {
                    AreaMark(
                        x: .value("时间", pt.date),
                        yStart: .value("基线", floorY),
                        yEnd: .value("温度", val)
                    )
                    .foregroundStyle(.orange.opacity(0.14))
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value("时间", pt.date),
                        y: .value("温度", val)
                    )
                    .foregroundStyle(.orange)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.monotone)
                }
            }
        }
        .chartXScale(domain: firstDate...lastDate)
        .chartYScale(domain: floorY...ceilY)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text("\(Int(v.rounded()))°C")
                            .monospacedDigit()
                    }
                }
            }
        }
        .transaction { $0.animation = nil }
    }
}

/// Interactive AppleSMC Fan Control Panel supporting Apple Silicon M1–M4 (`Ftst` + `F*Md` + `F*Tg`).
private struct FanControlPanel: View {
    @Environment(PowerMonitor.self) private var monitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState

    let fans: [SMCReader.FanReading]

    private var primaryMin: Double { fans.first?.minRPM ?? 2300 }
    private var primaryMax: Double { max(fans.first?.maxRPM ?? 6550, primaryMin + 100) }

    private func previewRPM(for fraction: Double) -> Int {
        Int((primaryMin + (primaryMax - primaryMin) * min(max(fraction, 0), 1)).rounded())
    }

    var body: some View {
        let ctl = monitor.fanController
        let spinning = fans.contains { $0.currentRPM > 10 }
        let sliderBinding = Binding<Double>(
            get: { ctl.manualFraction },
            set: { ctl.updateManualFraction($0) }
        )

        InstrumentPanel("散热风扇与转速控制（AppleSMC）", icon: "fan") {
            HStack(spacing: 8) {
                if ctl.isAuthorizing {
                    Text("等待管理员授权…")
                        .foregroundStyle(.orange)
                } else {
                    Text(ctl.profile.rawValue)
                        .fontWeight(.medium)
                        .foregroundStyle(ctl.profile == .automatic ? Color.secondary : Color.cyan)
                }
                ZStack {
                    Image(systemName: "fan.fill")
                        .font(.caption)
                        .foregroundStyle(spinning ? .cyan : .secondary)
                        .symbolEffect(
                            .rotate,
                            isActive: spinning && !reduceMotion && controlActiveState == .key && monitor.isDashboardActive
                        )
                }
                .frame(width: 16, height: 16)
                .clipped()
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                // Live RPM bars for every fan
                VStack(spacing: 6) {
                    ForEach(fans) { fan in
                        let sub: String = {
                            if fan.isManualMode, fan.targetRPM > 10 {
                                return String(format: "范围 %.0f–%.0f · 目标 %.0f RPM", fan.minRPM, fan.maxRPM, fan.targetRPM)
                            }
                            return String(format: "%.0f – %.0f RPM", fan.minRPM, fan.maxRPM)
                        }()
                        BarRow(
                            title: fans.count > 1 ? "风扇 \(fan.index + 1)" : "主散热风扇",
                            subtitle: sub,
                            valueText: fan.currentRPM < 10 ? "0 RPM（静音停转）" : String(format: "%.0f RPM", fan.currentRPM),
                            fraction: fan.fraction,
                            color: fan.currentRPM < 10 ? .secondary : .cyan
                        )
                    }
                }

                Divider()

                // Mode selector (Liquid Glass filter pills)
                HStack(spacing: 12) {
                    Text("控制策略")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)

                    GlassEffectContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            ForEach(FanControlProfile.allCases) { mode in
                                let isSelected = ctl.profile == mode
                                Button(mode.rawValue) {
                                    ctl.selectProfile(mode, currentSnapshot: monitor.snapshot)
                                }
                                .glassSelectable(
                                    isSelected: isSelected,
                                    tint: mode == .automatic ? nil : .cyan
                                )
                                .controlSize(.small)
                            }
                        }
                    }
                    .disabled(ctl.isAuthorizing)

                    Spacer()

                    if !ctl.isAuthorized {
                        Label("首次切换需 Touch ID / 密码授权一次", systemImage: "lock.shield")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else {
                        Label("退出应用自动恢复系统默认", systemImage: "checkmark.shield")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if ctl.profile == .manual {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("目标转速：\(previewRPM(for: ctl.manualFraction)) RPM（\(Int((ctl.manualFraction * 100).rounded()))%）")
                                .font(.callout.monospacedDigit().weight(.medium))
                                .foregroundStyle(.cyan)
                            Spacer()
                            GlassEffectContainer(spacing: 6) {
                                HStack(spacing: 6) {
                                    presetButton("最低", fraction: 0.0)
                                    presetButton("35%", fraction: 0.35)
                                    presetButton("60%", fraction: 0.60)
                                    presetButton("80%", fraction: 0.80)
                                    presetButton("满速", fraction: 1.0)
                                }
                            }
                        }

                        HStack(spacing: 10) {
                            Text("\(Int(primaryMin))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Slider(value: sliderBinding, in: 0.0...1.0)
                                .tint(.cyan)
                            Text("\(Int(primaryMax)) RPM")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else if ctl.profile == .smartCurve {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.mint)
                        Text(
                            ctl.appliedTargetRPM != nil
                                ? "智能积极降温运行中（当前目标 \(ctl.appliedTargetRPM!) RPM）：结合核心温度与快充电池发热提前主动散热。"
                                : "智能积极降温待命（当前温度较低 <44°C，保持 0 RPM 静音；升温或快充发热时自动提前起转）。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if ctl.thermalFailsafeActive {
                    Label("过热保护已触发（核心 ≥93°C）：已强制 100% 满速散热，降温至 86°C 以下自动恢复原档位。", systemImage: "flame.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                }

                if let err = ctl.errorMessage {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private func presetButton(_ title: String, fraction: Double) -> some View {
        let ctl = monitor.fanController
        let isSelected = ctl.profile == .manual && abs(ctl.manualFraction - fraction) < 0.03
        return Button(title) {
            ctl.applyManualPreset(fraction, currentSnapshot: monitor.snapshot)
        }
        .glassSelectable(isSelected: isSelected, tint: .cyan)
        .controlSize(.small)
    }
}
