import AppKit
import SwiftUI

/// Native AppKit `NSStatusItem` + lazy `NSPopover` menu bar controller.
///
/// Keeps zero offscreen `NSHostingController` / SwiftUI windows alive when closed, uses
/// push callbacks instead of polling, preserves native vibrant `NSStatusBarButtonCell`
/// text rendering across Mission Control dark/light bar transitions, and locks horizontal
/// width so digit transitions never jitter the status bar icon.
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let monitor: PowerMonitor
    private let titleFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
    private let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)

    private var lastTitle: String = "\0"
    private var lastSymbol: String = ""
    private var lastModeKey: String = ""
    private var lastBadgesKey: String = "\0"
    private var lockedLength: CGFloat = 0

    var onOpenDashboard: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    init(monitor: PowerMonitor) {
        self.monitor = monitor
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.popover = NSPopover()
        super.init()

        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 300, height: 320)
        popover.delegate = self

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.imagePosition = .imageLeading
            button.imageHugsTitle = false
            button.font = titleFont
        }

        monitor.onMenuBarChange = { [weak self] in
            self?.updateButton()
        }

        updateButton()
    }

    private func makeHostingController() -> NSHostingController<some View> {
        NSHostingController(
            rootView: MenuBarPopoverView(
                onOpenDashboard: { [weak self] in
                    self?.popover.performClose(nil)
                    self?.onOpenDashboard?()
                },
                onOpenSettings: { [weak self] in
                    self?.popover.performClose(nil)
                    self?.onOpenSettings?()
                }
            )
            .environment(monitor)
        )
    }

    private func canonicalTemplate(for mode: MenuBarDisplayMode) -> String? {
        switch mode {
        case .deviceBatteries, .wattsAndDevices:
            return nil
        case .wattsAndTemp:
            return " 99.9W · 99°C"
        case .percentAndWatts:
            return " 100% · 99.9W"
        case .wattsOnly:
            return " 99.9W"
        case .iconOnly:
            return nil
        }
    }

    private func measureWidth(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: titleFont]).width
    }

    private func renderCompositeBadgesImage(_ badges: [MenuBarBadgeItem]) -> (NSImage, CGFloat) {
        let barHeight: CGFloat = 22.0
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        let boltConfig = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .bold)
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: NSColor.black
        ]

        struct PreparedBadge {
            let icon: NSImage?
            let bolt: NSImage?
            let text: NSString
            let textSize: NSSize
            let width: CGFloat
        }

        let boltTemplate = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(boltConfig)

        var prepared: [PreparedBadge] = []
        prepared.reserveCapacity(badges.count)

        for item in badges {
            let icon = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(iconConfig)
            let bolt = item.isCharging ? boltTemplate : nil
            let nsText = item.text as NSString
            let tSize = nsText.size(withAttributes: textAttrs)

            var w: CGFloat = 0
            if let icon {
                w += ceil(icon.size.width) + (bolt != nil ? 1.5 : 3.0)
            }
            if let bolt {
                w += ceil(bolt.size.width) + 1.5
            }
            w += ceil(tSize.width)

            prepared.append(PreparedBadge(
                icon: icon,
                bolt: bolt,
                text: nsText,
                textSize: tSize,
                width: w
            ))
        }

        let separatorGap: CGFloat = 6.0
        let separatorWidth: CGFloat = 1.0
        var totalWidth: CGFloat = 2.0
        for (idx, p) in prepared.enumerated() {
            if idx > 0 {
                totalWidth += separatorGap + separatorWidth + separatorGap
            }
            totalWidth += p.width
        }
        totalWidth = ceil(totalWidth + 2.0)

        let image = NSImage(size: NSSize(width: totalWidth, height: barHeight), flipped: false) { _ in
            var x: CGFloat = 2.0
            for (idx, p) in prepared.enumerated() {
                if idx > 0 {
                    x += separatorGap
                    let sepRect = NSRect(
                        x: x,
                        y: round((barHeight - 10.0) * 0.5),
                        width: separatorWidth,
                        height: 10.0
                    )
                    NSColor.black.withAlphaComponent(0.22).setFill()
                    NSBezierPath(roundedRect: sepRect, xRadius: 0.5, yRadius: 0.5).fill()
                    x += separatorWidth + separatorGap
                }

                if let icon = p.icon {
                    let iy = round((barHeight - icon.size.height) * 0.5)
                    icon.draw(
                        in: NSRect(x: x, y: iy, width: icon.size.width, height: icon.size.height),
                        from: .zero,
                        operation: .sourceOver,
                        fraction: 1.0
                    )
                    x += ceil(icon.size.width) + (p.bolt != nil ? 1.5 : 3.0)
                }

                if let bolt = p.bolt {
                    let by = round((barHeight - bolt.size.height) * 0.5)
                    bolt.draw(
                        in: NSRect(x: x, y: by, width: bolt.size.width, height: bolt.size.height),
                        from: .zero,
                        operation: .sourceOver,
                        fraction: 1.0
                    )
                    x += ceil(bolt.size.width) + 1.5
                }

                let ty = round((barHeight - p.textSize.height) * 0.5)
                p.text.draw(at: NSPoint(x: x, y: ty), withAttributes: textAttrs)
                x += ceil(p.textSize.width)
            }
            return true
        }
        image.isTemplate = true
        return (image, totalWidth)
    }

    private func updateButton() {
        guard let button = statusItem.button else { return }
        let mode = monitor.menuBarMode
        let modeKey = mode.rawValue

        if mode.showsDeviceBatteries {
            let badges = monitor.menuBarBadges
            if !badges.isEmpty {
                let badgesKey = "\(modeKey)|" + badges.map { "\($0.symbol):\($0.text):\($0.isCharging ? 1 : 0)" }.joined(separator: "|")
                if badgesKey != lastBadgesKey {
                    lastBadgesKey = badgesKey
                    lastModeKey = modeKey
                    lastTitle = "\0"
                    lastSymbol = ""

                    let (compositeImage, imgWidth) = renderCompositeBadgesImage(badges)
                    button.title = ""
                    button.imagePosition = .imageOnly
                    button.image = compositeImage
                    lockedLength = ceil(imgWidth + 10.0)
                    if abs(statusItem.length - lockedLength) > 0.5 {
                        statusItem.length = lockedLength
                    }
                }
                return
            }
        }

        lastBadgesKey = "\0"
        let symbol = monitor.menuBarSymbol
        let title = monitor.menuBarTitle

        if modeKey != lastModeKey {
            lastModeKey = modeKey
            if let template = canonicalTemplate(for: mode) {
                lockedLength = ceil(measureWidth(template) + 26.0)
            } else {
                lockedLength = 28.0
            }
        }

        if symbol != lastSymbol {
            lastSymbol = symbol
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "VoltHub")?
                .withSymbolConfiguration(config)
            img?.isTemplate = true
            button.image = img
        }

        if title != lastTitle {
            lastTitle = title
            if title.isEmpty {
                button.title = ""
                button.imagePosition = .imageOnly
                lockedLength = 28.0
            } else {
                let displayTitle = " \(title)"
                button.imagePosition = .imageLeading
                button.title = displayTitle
                let needed = ceil(measureWidth(displayTitle) + 26.0)
                if needed > lockedLength {
                    lockedLength = needed
                }
            }
        }

        if abs(statusItem.length - lockedLength) > 0.5 {
            statusItem.length = lockedLength
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            monitor.setPopoverVisible(true)
            if popover.contentViewController == nil {
                popover.contentViewController = makeHostingController()
            }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        monitor.setPopoverVisible(false)
        popover.contentViewController = nil
    }
}
