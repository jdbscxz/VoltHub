import AppKit
import Darwin
import Foundation
import Observation

enum FanControlProfile: String, CaseIterable, Identifiable, Sendable {
    case automatic = "系统自动"
    case smartCurve = "智能降温"
    case manual = "手动定速"

    var id: String { rawValue }
}

@MainActor
@Observable
final class FanControlManager {
    private(set) var isAuthorized: Bool = false
    private(set) var isAuthorizing: Bool = false
    private(set) var profile: FanControlProfile = .automatic
    var manualFraction: Double = 0.45
    private(set) var appliedTargetRPM: Int?
    private(set) var thermalFailsafeActive: Bool = false
    private(set) var errorMessage: String?

    @ObservationIgnored private var clientFD: Int32 = -1
    @ObservationIgnored private var listenFD: Int32 = -1
    @ObservationIgnored private var socketPath: String?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var lastSmartEval: Date = .distantPast
    @ObservationIgnored private var lastSentFraction: Double?
    @ObservationIgnored private var lastSentAuto: Bool = true
    @ObservationIgnored private let ioQueue = DispatchQueue(label: "local.volthub.mac.fanctl", qos: .userInitiated)

    init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.shutdownAndRestoreAuto()
            }
        }
    }

    // MARK: - User Actions

    func selectProfile(_ newProfile: FanControlProfile, currentSnapshot: PowerSnapshot) {
        errorMessage = nil
        if newProfile == .automatic {
            profile = .automatic
            thermalFailsafeActive = false
            appliedTargetRPM = nil
            if isAuthorized {
                sendAutoCommand()
            }
            return
        }

        Task {
            if !isAuthorized {
                let ok = await authorizeHelper()
                guard ok else { return }
            }
            self.profile = newProfile
            self.lastSentFraction = nil
            self.lastSentAuto = false
            if newProfile == .manual {
                self.scheduleManualWrite(fraction: self.manualFraction, immediate: true)
            } else if newProfile == .smartCurve {
                self.lastSmartEval = .distantPast
                self.evaluateThermalTick(snapshot: currentSnapshot)
            }
        }
    }

    func updateManualFraction(_ fraction: Double) {
        let clamped = min(max(fraction, 0.0), 1.0)
        manualFraction = clamped
        guard profile == .manual else { return }
        if !isAuthorized {
            Task {
                if await authorizeHelper() {
                    scheduleManualWrite(fraction: clamped, immediate: true)
                }
            }
            return
        }
        scheduleManualWrite(fraction: clamped, immediate: false)
    }

    func applyManualPreset(_ fraction: Double, currentSnapshot: PowerSnapshot) {
        manualFraction = min(max(fraction, 0.0), 1.0)
        if profile != .manual {
            selectProfile(.manual, currentSnapshot: currentSnapshot)
        } else {
            updateManualFraction(manualFraction)
        }
    }

    /// Called by `PowerMonitor` on every background telemetry tick.
    /// Zero `@Observable` mutations unless `appliedTargetRPM` or `thermalFailsafeActive` actually changes.
    func evaluateThermalTick(snapshot: PowerSnapshot) {
        guard isAuthorized, profile != .automatic else { return }

        let socTemp = snapshot.socTemperature ?? snapshot.hottestSensor?.value ?? 40.0
        let battTemp = snapshot.batteryTemperature ?? 30.0

        // Hardware safety floor: >= 93°C forces 100% cooling regardless of manual setting
        if socTemp >= 93.0 {
            if !thermalFailsafeActive {
                thermalFailsafeActive = true
            }
            if lastSentFraction != 1.0 {
                lastSentFraction = 1.0
                lastSentAuto = false
                sendFractionCommand(1.0)
            }
            return
        } else if thermalFailsafeActive && socTemp < 86.0 {
            thermalFailsafeActive = false
            lastSentFraction = nil
            if profile == .manual {
                scheduleManualWrite(fraction: manualFraction, immediate: true)
                return
            }
        } else if thermalFailsafeActive {
            return
        }

        guard profile == .smartCurve else { return }
        let now = snapshot.date
        guard now.timeIntervalSince(lastSmartEval) >= 3.0 else { return }
        lastSmartEval = now

        // Blend SoC temperature & fast-charging battery warmth (`battTemp + 12°C`)
        let effectiveTemp = max(socTemp, battTemp + 12.0)

        if effectiveTemp < 44.0 {
            // Cool enough: let macOS stop the fan completely (0 RPM silent)
            if !lastSentAuto {
                lastSentAuto = true
                lastSentFraction = nil
                if appliedTargetRPM != nil { appliedTargetRPM = nil }
                sendAutoCommand()
            }
            return
        }

        // Smooth ramp: 45°C -> 10% (`~2740 RPM`), 78°C -> 100% (`6550 RPM`)
        let rawFrac = min(max((effectiveTemp - 44.0) / (78.0 - 44.0), 0.08), 1.0)
        let steppedFrac = (rawFrac * 20.0).rounded() / 20.0 // 5% hysteresis steps
        if let prev = lastSentFraction, !lastSentAuto, abs(prev - steppedFrac) < 0.045 {
            return
        }
        lastSentAuto = false
        lastSentFraction = steppedFrac
        sendFractionCommand(steppedFrac)
    }

    func shutdownAndRestoreAuto() {
        debounceTask?.cancel()
        let fd = clientFD
        clientFD = -1
        if fd >= 0 {
            let cmd = Array("QUIT\n".utf8)
            _ = cmd.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            close(fd)
        }
        if listenFD >= 0 {
            close(listenFD)
            listenFD = -1
        }
        if let path = socketPath {
            unlink(path)
            socketPath = nil
        }
        isAuthorized = false
    }

    // MARK: - Privileged Helper Launch & IPC

    func authorizeHelper() async -> Bool {
        if isAuthorized, clientFD >= 0 { return true }
        guard !isAuthorizing else { return false }
        isAuthorizing = true
        errorMessage = nil
        defer { isAuthorizing = false }

        guard let helperURL = resolveHelperURL() else {
            errorMessage = "未找到风扇控制助手组件 VoltHubFanHelper"
            return false
        }

        let sockPath = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("vhfan-\(getpid())-\(Int.random(in: 1000...9999)).sock")
        unlink(sockPath)

        let srv = socket(AF_UNIX, SOCK_STREAM, 0)
        guard srv >= 0 else {
            errorMessage = "创建本地控制通道失败"
            return false
        }
        chmod(sockPath, 0o600)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(sockPath.utf8)
        let maxPath = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxPath else {
            close(srv)
            errorMessage = "临时路径过长"
            return false
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in pathBytes.enumerated() { buf[i] = b }
            buf[pathBytes.count] = 0
        }

        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(srv, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRC == 0, Darwin.listen(srv, 1) == 0 else {
            close(srv)
            unlink(sockPath)
            errorMessage = "绑定本地控制套接字失败"
            return false
        }
        chmod(sockPath, 0o666) // Protected by directory 0700 + one-time 128-bit session token

        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let parentPID = getpid()
        let helperPath = helperURL.path

        // Accept connection asynchronously while AppleScript prompts for admin password / Touch ID
        let acceptTask = Task.detached(priority: .userInitiated) { () -> Int32 in
            var pfd = pollfd(fd: srv, events: Int16(POLLIN), revents: 0)
            let prc = poll(&pfd, 1, 60_000) // up to 60s for user to authenticate
            guard prc > 0 else { return -1 }
            var caddr = sockaddr_un()
            var clen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let cfd = withUnsafeMutablePointer(to: &caddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(srv, sa, &clen)
                }
            }
            guard cfd >= 0 else { return -1 }

            var rfd = pollfd(fd: cfd, events: Int16(POLLIN), revents: 0)
            guard poll(&rfd, 1, 3000) > 0 else {
                close(cfd)
                return -1
            }
            var buf = [UInt8](repeating: 0, count: 256)
            let n = Darwin.recv(cfd, &buf, buf.count, 0)
            guard n > 0 else {
                close(cfd)
                return -1
            }
            let hello = String(decoding: buf[0..<n], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard hello == "HELLO \(token)" else {
                close(cfd)
                return -1
            }
            return cfd
        }

        let launchResult = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
            let escapedHelper = helperPath.replacingOccurrences(of: "'", with: "'\\''")
            let escapedSock = sockPath.replacingOccurrences(of: "'", with: "'\\''")
            let shellCmd = "'\(escapedHelper)' --socket '\(escapedSock)' --parent-pid \(parentPID) --token \(token) </dev/null >/dev/null 2>&1 &"
            let appleScriptSrc = "do shell script \"\(shellCmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"

            var errDict: NSDictionary?
            let script = NSAppleScript(source: appleScriptSrc)
            _ = script?.executeAndReturnError(&errDict)
            if let errDict {
                let code = (errDict[NSAppleScript.errorNumber] as? Int) ?? -1
                if code == -128 {
                    return .failure(NSError(domain: "FanAuth", code: -128, userInfo: [NSLocalizedDescriptionKey: "已取消管理员授权"]))
                }
                let msg = (errDict[NSAppleScript.errorMessage] as? String) ?? "管理员授权失败"
                return .failure(NSError(domain: "FanAuth", code: code, userInfo: [NSLocalizedDescriptionKey: msg]))
            }
            return .success(())
        }.value

        switch launchResult {
        case .failure(let err):
            close(srv)
            unlink(sockPath)
            _ = await acceptTask.value
            if (err as NSError).code != -128 {
                errorMessage = err.localizedDescription
            }
            return false
        case .success:
            let cfd = await acceptTask.value
            close(srv)
            unlink(sockPath) // Unlink immediately after connect so no other process can ever touch it!
            guard cfd >= 0 else {
                errorMessage = "风扇助手握手超时，请重试"
                return false
            }
            self.clientFD = cfd
            self.isAuthorized = true
            return true
        }
    }

    private func resolveHelperURL() -> URL? {
        if let execURL = Bundle.main.executableURL {
            let sibling = execURL.deletingLastPathComponent().appendingPathComponent("VoltHubFanHelper")
            if FileManager.default.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        return nil
    }

    private func scheduleManualWrite(fraction: Double, immediate: Bool) {
        debounceTask?.cancel()
        if immediate {
            lastSentFraction = fraction
            lastSentAuto = false
            sendFractionCommand(fraction)
            return
        }
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, let self else { return }
            self.lastSentFraction = fraction
            self.lastSentAuto = false
            self.sendFractionCommand(fraction)
        }
    }

    private func sendFractionCommand(_ fraction: Double) {
        let fd = clientFD
        guard fd >= 0 else { return }
        let line = String(format: "FRAC %.4f\n", min(max(fraction, 0.0), 1.0))
        sendCommand(fd: fd, command: line)
    }

    private func sendAutoCommand() {
        let fd = clientFD
        guard fd >= 0 else { return }
        sendCommand(fd: fd, command: "AUTO\n")
    }

    private func sendCommand(fd: Int32, command: String) {
        ioQueue.async { [weak self] in
            let bytes = Array(command.utf8)
            let sent = bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            guard sent > 0 else {
                Task { @MainActor [weak self] in
                    self?.handleHelperDisconnect()
                }
                return
            }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, 4500) > 0 else { return }
            var buf = [UInt8](repeating: 0, count: 256)
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            guard n > 0 else {
                Task { @MainActor [weak self] in
                    self?.handleHelperDisconnect()
                }
                return
            }
            let reply = String(decoding: buf[0..<n], as: UTF8.self)
                .components(separatedBy: "\n")
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            Task { @MainActor [weak self] in
                guard let self else { return }
                if reply.hasPrefix("OK MANUAL ") {
                    if let rpm = Int(reply.dropFirst(10)), self.appliedTargetRPM != rpm {
                        self.appliedTargetRPM = rpm
                    }
                } else if reply == "OK AUTO" {
                    if self.appliedTargetRPM != nil {
                        self.appliedTargetRPM = nil
                    }
                } else if reply.hasPrefix("ERR ") {
                    self.errorMessage = String(reply.dropFirst(4))
                }
            }
        }
    }

    private func handleHelperDisconnect() {
        if clientFD >= 0 {
            close(clientFD)
            clientFD = -1
        }
        isAuthorized = false
        profile = .automatic
        appliedTargetRPM = nil
        thermalFailsafeActive = false
    }
}
