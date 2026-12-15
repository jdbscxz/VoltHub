import AppKit
import Observation
import SwiftUI

enum SidebarTab: String, CaseIterable, Identifiable {
    case power = "功耗与电池"
    case thermal = "温度与风扇"
    case adapter = "电源适配器"
    case iosDevices = "生态设备"
    case history = "充电历史"
    case rawData = "原始数据"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .power: return "bolt.fill"
        case .thermal: return "thermometer.medium"
        case .adapter: return "powerplug.fill"
        case .iosDevices: return "apps.iphone"
        case .history: return "clock.arrow.circlepath"
        case .rawData: return "waveform.path.ecg"
        }
    }
}

@MainActor
final class VoltHubAppDelegate: NSObject, NSApplicationDelegate {
    var onReopenDashboard: (() -> Void)?

    /// Keep VoltHub running in the menu bar (`NSStatusItem`) when the user closes
    /// the main Dashboard window via the red `×` traffic light or `⌘W`.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Reopen the single Dashboard window when the user clicks the Dock icon while closed.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            onReopenDashboard?()
        }
        return true
    }
}

/// Decoupled navigation model shared between `DashboardRootView` and `ViewMenuCommands`
/// without `FocusedValues` / `@FocusedBinding` churn on key-window transitions.
@MainActor
@Observable
final class NavigationState {
    var selectedTab: SidebarTab = .power
}

/// Synchronously tags the hosting `NSWindow` with `PowerMonitor.dashboardWindowID`
/// as soon as the view hierarchy attaches to the window.
private struct DashboardWindowAccessor: NSViewRepresentable {
    @Environment(PowerMonitor.self) private var monitor

    func makeNSView(context: Context) -> WindowTaggingView {
        let view = WindowTaggingView()
        let monitor = self.monitor
        view.onWindowAttached = { [weak monitor] in
            monitor?.recomputeDashboardActive()
        }
        return view
    }

    func updateNSView(_ nsView: WindowTaggingView, context: Context) {}

    final class WindowTaggingView: NSView {
        var onWindowAttached: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            if window.identifier?.rawValue != PowerMonitor.dashboardWindowID {
                window.identifier = NSUserInterfaceItemIdentifier(PowerMonitor.dashboardWindowID)
            }
            onWindowAttached?()
        }
    }
}

/// Vibrant-filter-free custom sidebar row (`ImageLayer` & `CGDrawingLayer` render with
/// `compositingFilter = nil` and `filters = []` across `.key`, `.active`, and `.inactive`,
/// avoiding `List(.sidebar)`'s `vibrantColorMatrixSourceOver` + `NSScrollPocket` blinking
/// during Mission Control / Stage Manager transitions).
private struct SidebarRowButton: View {
    let tab: SidebarTab
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(nsColor: .controlAccentColor))
                    .frame(width: 18, alignment: .center)

                Text(tab.rawValue)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        Color(nsColor: .labelColor)
                            .opacity(isSelected ? 0.10 : (isHovered ? 0.05 : 0.0))
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SidebarSectionGroup: View {
    let title: String
    let tabs: [SidebarTab]
    let selectedTab: SidebarTab
    let onSelect: (SidebarTab) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            ForEach(tabs) { tab in
                SidebarRowButton(
                    tab: tab,
                    isSelected: selectedTab == tab,
                    action: { onSelect(tab) }
                )
            }
        }
    }
}

struct DashboardRootView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let navigationState: NavigationState
    let menuBarController: MenuBarController
    let appDelegate: VoltHubAppDelegate

    var body: some View {
        let activeTab = navigationState.selectedTab

        NavigationSplitView {
            VStack(alignment: .leading, spacing: 14) {
                SidebarSectionGroup(
                    title: "实时监测",
                    tabs: [.power, .thermal, .adapter, .iosDevices],
                    selectedTab: activeTab,
                    onSelect: { navigationState.selectedTab = $0 }
                )

                SidebarSectionGroup(
                    title: "记录与诊断",
                    tabs: [.history, .rawData],
                    selectedTab: activeTab,
                    onSelect: { navigationState.selectedTab = $0 }
                )

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            Group {
                switch activeTab {
                case .power: PowerView()
                case .thermal: ThermalView()
                case .adapter: AdapterView()
                case .iosDevices: IOSDevicesView()
                case .history: HistoryView()
                case .rawData: RawDataView()
                }
            }
            .frame(minWidth: 560, maxWidth: .infinity, minHeight: 500, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
            .background(DashboardWindowAccessor().frame(width: 0, height: 0))
            .navigationTitle(activeTab.rawValue)
            .navigationSubtitle("\(PowerSnapshot.chipName) · \(PowerSnapshot.modelIdentifier)")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        openSettings()
                    } label: {
                        Label("偏好设置", systemImage: "gearshape")
                    }
                    .help("打开偏好设置 (⌘,)")
                }
            }
        }
        .onAppear {
            let openWindow = openWindow
            let openSettings = openSettings
            let showDashboard: () -> Void = {
                NSApp.activate(ignoringOtherApps: true)
                if let existing = NSApp.windows.first(where: { $0.identifier?.rawValue == PowerMonitor.dashboardWindowID }) {
                    if existing.isMiniaturized {
                        existing.deminiaturize(nil)
                    }
                    if existing.isVisible {
                        existing.makeKeyAndOrderFront(nil)
                        return
                    }
                }
                openWindow(id: "dashboard")
                DispatchQueue.main.async {
                    NSApp.windows
                        .first(where: { $0.identifier?.rawValue == PowerMonitor.dashboardWindowID })?
                        .makeKeyAndOrderFront(nil)
                }
            }
            menuBarController.onOpenDashboard = showDashboard
            appDelegate.onReopenDashboard = showDashboard
            menuBarController.onOpenSettings = {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
        }
    }
}

private struct ViewMenuCommands: Commands {
    let navigationState: NavigationState

    var body: some Commands {
        CommandMenu("监测视图") {
            Button("功耗与电池") { navigationState.selectedTab = .power }
                .keyboardShortcut("1", modifiers: .command)
            Button("温度与风扇") { navigationState.selectedTab = .thermal }
                .keyboardShortcut("2", modifiers: .command)
            Button("电源适配器") { navigationState.selectedTab = .adapter }
                .keyboardShortcut("3", modifiers: .command)
            Button("生态设备") { navigationState.selectedTab = .iosDevices }
                .keyboardShortcut("4", modifiers: .command)
            Divider()
            Button("充电历史") { navigationState.selectedTab = .history }
                .keyboardShortcut("5", modifiers: .command)
            Button("原始数据") { navigationState.selectedTab = .rawData }
                .keyboardShortcut("6", modifiers: .command)
        }
    }
}

@main
struct VoltHubApp: App {
    @NSApplicationDelegateAdaptor(VoltHubAppDelegate.self) private var appDelegate
    @State private var monitor: PowerMonitor
    @State private var navigationState: NavigationState
    @State private var menuBarController: MenuBarController

    init() {
        let m = PowerMonitor()
        _monitor = State(initialValue: m)
        _navigationState = State(initialValue: NavigationState())
        _menuBarController = State(initialValue: MenuBarController(monitor: m))
    }

    var body: some Scene {
        Window("VoltHub", id: "dashboard") {
            DashboardRootView(
                navigationState: navigationState,
                menuBarController: menuBarController,
                appDelegate: appDelegate
            )
            .environment(monitor)
        }
        .defaultSize(width: 940, height: 650)
        .commands {
            CommandGroup(replacing: .newItem) {}
            ViewMenuCommands(navigationState: navigationState)
        }

        Settings {
            SettingsView()
                .environment(monitor)
        }
    }
}
