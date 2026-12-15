import AppKit
import Observation
import SwiftUI

/// Lightweight observable hover state so mouse movement over charts never re-evaluates
/// `InstrumentPanel`, `Chart`, `GeometryReader`, or `onContinuousHover` modifiers.
@MainActor
@Observable
final class ChartHoverModel {
    var fraction: Double?
}

enum VHStyle {
    static let snappy = Animation.snappy(duration: 0.28, extraBounce: 0.04)
    static let smooth = Animation.spring(response: 0.42, dampingFraction: 0.84)
    static let hover = Animation.easeOut(duration: 0.14)
    static let zhLocale = Locale(identifier: "zh_Hans_CN")

    static func formatSessionDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = zhLocale
        f.dateFormat = "yyyy年M月d日 HH:mm"
        return f.string(from: date)
    }

    static func formatCelsius(_ celsius: Double, decimals: Int = 1) -> String {
        String(format: "%.\(decimals)f°C", celsius)
    }

    static func tempColor(_ celsius: Double) -> Color {
        switch celsius {
        case ..<32: return .cyan
        case 32..<42: return .green
        case 42..<55: return .yellow
        case 55..<70: return .orange
        default: return .red
        }
    }

    static func powerColor(charging: Bool, watts: Double) -> Color {
        if charging {
            return watts > 40 ? .mint : .green
        }
        return watts > 25 ? .orange : .blue
    }

    static func formatDuration(minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 { return "\(h) 小时 \(m) 分钟" }
        return "\(m) 分钟"
    }

    static func formatDuration(seconds: TimeInterval) -> String {
        let total = Int(max(seconds, 0))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return "\(h) 小时 \(m) 分" }
        if m > 0 { return "\(m) 分 \(s) 秒" }
        return "\(s) 秒"
    }
}

/// Content-layer surface panel following Apple HIG layer discipline:
/// crisp semantic surface without offscreen shadow blurs or stacked glass materials.
struct InstrumentPanel<Content: View, Trailing: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let title: String
    let icon: String?
    let fillsHeight: Bool
    let trailing: Trailing
    let content: Content

    init(
        _ title: String,
        icon: String? = nil,
        fillsHeight: Bool = false,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.fillsHeight = fillsHeight
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                trailing
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(height: 24)
            content
            if fillsHeight {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
        .padding(16)
        .background(panelBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                    lineWidth: 0.75
                )
        )
    }

    private var panelBackground: Color {
        if reduceTransparency {
            return Color(nsColor: .controlBackgroundColor)
        }
        return Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.78 : 0.92)
    }
}

extension InstrumentPanel where Trailing == EmptyView {
    init(_ title: String, icon: String? = nil, fillsHeight: Bool = false, @ViewBuilder content: () -> Content) {
        self.init(title, icon: icon, fillsHeight: fillsHeight, trailing: { EmptyView() }, content: content)
    }
}

/// Crisp, single-line metric card with uniform height and zero scroll-jank tracking areas.
struct MetricTile: View {
    @Environment(\.colorScheme) private var colorScheme

    let caption: String
    let value: String
    let unit: String
    var accent: Color = .primary
    var footnote: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            if let footnote {
                Text(footnote)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.038))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.75)
        )
    }
}

/// Signature precision instrument dial with calibrated ticks.
struct PowerRingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState

    let watts: Double?
    let caption: String
    let maxWatts: Double
    let accent: Color
    let badgeText: String
    var isCharging: Bool = false
    var isWindowActive: Bool = true

    private var progress: Double {
        guard let w = watts, maxWatts > 0 else { return 0 }
        return min(max(w / maxWatts, 0), 1)
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [accent.opacity(0.16), accent.opacity(0.0)],
                        center: .center,
                        startRadius: 20,
                        endRadius: 106
                    )
                )
                .frame(width: 212, height: 212)

            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let outerR = min(size.width, size.height) / 2 - 2
                let totalTicks = 36
                let startAngle = Angle.degrees(140)
                let sweep = 260.0

                for i in 0...totalTicks {
                    let frac = Double(i) / Double(totalTicks)
                    let angle = Angle.degrees(startAngle.degrees + sweep * frac)
                    let isMajor = i % 6 == 0
                    let tickLen: CGFloat = isMajor ? 7 : 3.5
                    let innerR = outerR - tickLen
                    let cosA = cos(angle.radians)
                    let sinA = sin(angle.radians)

                    var path = Path()
                    path.move(to: CGPoint(x: center.x + CGFloat(cosA) * innerR, y: center.y + CGFloat(sinA) * innerR))
                    path.addLine(to: CGPoint(x: center.x + CGFloat(cosA) * outerR, y: center.y + CGFloat(sinA) * outerR))

                    let lit = frac <= progress && progress > 0.005
                    let color = lit ? accent.opacity(isMajor ? 0.9 : 0.55) : Color.primary.opacity(isMajor ? 0.22 : 0.1)
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: isMajor ? 1.5 : 1, lineCap: .round))
                }
            }
            .frame(width: 204, height: 204)

            Circle()
                .trim(from: 0.138, to: 0.862)
                .stroke(Color.primary.opacity(0.09), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(90))
                .frame(width: 174, height: 174)

            Circle()
                .trim(from: 0.138, to: 0.138 + 0.724 * progress)
                .stroke(
                    AngularGradient(
                        colors: [accent.opacity(0.55), accent],
                        center: .center,
                        startAngle: .degrees(140),
                        endAngle: .degrees(400)
                    ),
                    style: StrokeStyle(lineWidth: 12, lineCap: .round)
                )
                .rotationEffect(.degrees(90))
                .shadow(color: accent.opacity(0.32), radius: 7)
                .frame(width: 174, height: 174)

            VStack(spacing: 5) {
                HStack(spacing: 4) {
                    if isCharging {
                        Image(systemName: "bolt.fill")
                            .font(.caption2)
                            .symbolEffect(
                                .pulse.byLayer,
                                isActive: !reduceMotion && controlActiveState == .key && isWindowActive
                            )
                    }
                    Text(badgeText)
                        .font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(accent.opacity(0.14), in: Capsule())
                .foregroundStyle(accent)

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(watts.map { String(format: "%.1f", $0) } ?? "—")
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text("W")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 212, height: 204)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(badgeText)，\(caption) \(watts.map { String(format: "%.1f 瓦", $0) } ?? "无读数")")
    }
}

/// Lightweight read-only detail row (no per-row NSTrackingArea or heavy selectable NSTextView).
struct DetailRow: View {
    let label: String
    let value: String
    var mono: Bool = true

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(value)
                .font(mono ? .callout.monospacedDigit() : .callout)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .font(.callout)
        .padding(.vertical, 3)
    }
}

/// Lightweight read-only progress bar row for smooth 120Hz scrolling.
struct BarRow: View {
    let title: String
    let subtitle: String?
    let valueText: String
    let fraction: Double
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(valueText)
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(color)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(color.gradient)
                        .frame(width: max(4, geo.size.width * min(max(fraction, 0), 1)))
                }
            }
            .frame(height: 5.5)
        }
        .padding(.vertical, 5)
    }
}

extension View {
    /// Native macOS 26+ Liquid Glass selectable button style for filter pills, mode switchers,
    /// and presets inside a `GlassEffectContainer`.
    @ViewBuilder
    func glassSelectable(isSelected: Bool, tint: Color? = nil) -> some View {
        if isSelected {
            self.buttonStyle(.glassProminent)
                .tint(tint)
        } else {
            self.buttonStyle(.glass)
        }
    }
}
