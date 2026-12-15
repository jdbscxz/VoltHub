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

    private var lastTitle: String = "\0"
    private var lastSymbol: String = ""
    private var lastModeKey: String = ""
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

    private func updateButton() {
        guard let button = statusItem.button else { return }
        let symbol = monitor.menuBarSymbol
        let title = monitor.menuBarTitle
        let mode = monitor.menuBarMode
        let modeKey = mode.rawValue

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
