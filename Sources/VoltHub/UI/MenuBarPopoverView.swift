import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @Environment(PowerMonitor.self) private var monitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState

    var onOpenDashboard: () -> Void
    var onOpenSettings: () -> Void

    var body: some View {
        let s = monitor.popoverSnapshot
        let headerSymbol = s.externalConnected
            ? (s.isCharging ? "bolt.fill" : "powerplug.fill")
            : "battery.100percent"

        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: headerSymbol)
                    .foregroundStyle(s.externalConnected ? .green : .blue)
                    .symbolEffect(
                        .pulse.byLayer,
                        isActive: s.isCharging && !reduceMotion && controlActiveState == .key
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text("VoltHub")
                        .font(.headline)
                    Text(s.externalConnected ? (s.isCharging ? "正在充电" : "外接电源供电") : "电池供电")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(s.percent.map { "\($0)%" } ?? "—")
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(s.isCharging ? .green : .primary)
            }

            Divider()

            // Key numbers
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                MetricTile(
                    caption: "整机功耗",
                    value: s.systemLoadWatts.map { String(format: "%.1f", $0) } ?? "—",
                    unit: "W",
                    accent: .blue
                )
                MetricTile(
                    caption: s.externalConnected ? "适配器输入" : "电池放电",
                    value: (s.externalConnected ? s.adapterInputWatts : s.batteryWatts.map(abs))
                        .map { String(format: "%.1f", $0) } ?? "—",
                    unit: "W",
                    accent: s.externalConnected ? .mint : .orange
                )
                MetricTile(
                    caption: "最高核心温度",
                    value: s.hottestSensor.map { VHStyle.formatCelsius($0.value) } ?? "—",
                    unit: "",
                    accent: s.hottestSensor.map { VHStyle.tempColor($0.value) } ?? .secondary
                )
                MetricTile(
                    caption: "电池温度",
                    value: s.batteryTemperature.map { VHStyle.formatCelsius($0) } ?? "—",
                    unit: "",
                    accent: s.batteryTemperature.map { VHStyle.tempColor($0) } ?? .secondary
                )
            }

            // Secondary rows
            VStack(spacing: 3) {
                if let h = s.batteryHealthPercent, let c = s.cycleCount {
                    DetailRow(label: "电池健康度", value: String(format: "%.1f%%（%d 次循环）", h, c))
                }
                if let fan = s.primaryFan {
                    DetailRow(label: "风扇转速", value: fan.currentRPM < 10 ? "0 RPM（停转）" : String(format: "%.0f RPM", fan.currentRPM))
                    HStack(spacing: 6) {
                        Text("风扇模式")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        GlassEffectContainer(spacing: 5) {
                            HStack(spacing: 5) {
                                ForEach(FanControlProfile.allCases) { mode in
                                    let active = monitor.fanController.profile == mode
                                    Button(mode.rawValue) {
                                        monitor.fanController.selectProfile(mode, currentSnapshot: s)
                                    }
                                    .glassSelectable(
                                        isSelected: active,
                                        tint: mode == .automatic ? nil : .cyan
                                    )
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }
                    .padding(.top, 2)
                }
                if let tte = s.timeRemainingMinutes, !s.externalConnected {
                    DetailRow(label: "预计续航", value: VHStyle.formatDuration(minutes: tte))
                } else if let ttf = s.timeToFullMinutes, s.isCharging {
                    DetailRow(label: "预计充满", value: VHStyle.formatDuration(minutes: ttf))
                }
            }

            let visibleAccessories = monitor.popoverAccessories.filter { $0.hasAnyBattery || $0.category == .appleWatchBLE }
            if !monitor.popoverIOSDevices.isEmpty || !visibleAccessories.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("Apple 生态设备")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(monitor.popoverIOSDevices) { dev in
                        HStack(spacing: 6) {
                            Image(systemName: dev.symbol)
                                .font(.caption)
                                .foregroundStyle(.blue)
                                .frame(width: 14, alignment: .center)
                            Text(dev.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let bw = dev.batteryWatts {
                                Text(String(format: "%+.1fW", bw))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(bw >= 0 ? .green : .orange)
                            }
                            if let t = dev.temperatureCelsius {
                                Text(VHStyle.formatCelsius(t))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(VHStyle.tempColor(t))
                            }
                            if let pct = dev.percent {
                                HStack(spacing: 2) {
                                    if dev.isCharging && dev.batteryWatts == nil {
                                        Image(systemName: "bolt.fill")
                                            .font(.system(size: 9))
                                            .foregroundStyle(.green)
                                    }
                                    Text("\(pct)%")
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(dev.isCharging ? .green : .primary)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    ForEach(visibleAccessories) { acc in
                        HStack(spacing: 6) {
                            Image(systemName: acc.symbol)
                                .font(.caption)
                                .foregroundStyle(acc.isConnectedToMac ? .blue : .secondary)
                                .frame(width: 14, alignment: .center)
                            Text(acc.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if acc.isMultiBatteryEarbuds {
                                HStack(spacing: 5) {
                                    if let l = acc.batteryLeft {
                                        Text("L \(l)%")
                                    }
                                    if let r = acc.batteryRight {
                                        Text("R \(r)%")
                                    }
                                    if let c = acc.batteryCase {
                                        Text("盒 \(c)%")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .font(.caption.monospacedDigit())
                            } else if let main = acc.batteryMain {
                                Text("\(main)%")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                            } else if acc.category == .appleWatchBLE {
                                Text(acc.rssi.map { "近场 (\($0)dBm)" } ?? "待配对")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Divider()

            // Actions
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        onOpenDashboard()
                    } label: {
                        Label("打开仪表盘", systemImage: "gauge.with.dots.needle.67percent")
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)

                    Spacer()

                    Button {
                        onOpenSettings()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help("偏好设置 (⌘,)")

                    Button("退出") {
                        NSApp.terminate(nil)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}
