import Darwin
import Foundation
import IOKit

// MARK: - Privileged AppleSMC Fan Writer (`VoltHubFanHelper`)
//
// Launched on demand once per session when the user unlocks manual/smart fan control.
// Connects to `VoltHub`'s private 0700 Unix domain socket, authenticates with a
// one-time session token, handles Apple Silicon M1–M4 (`Ftst` + `F0Md` + `F0Tg`) writes,
// and ALWAYS restores macOS automatic fan control (`Ftst = 0`, `F*Md = 0`) if the parent
// app quits, crashes, or disconnects.

private final class SMCFanController {
    private struct SMCKeyDataVers {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct SMCKeyDataPLimitData {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    private struct SMCKeyDataKeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        var pad0: UInt8 = 0
        var pad1: UInt8 = 0
        var pad2: UInt8 = 0
    }

    private typealias SMCBytes = (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    )

    private struct SMCKeyData {
        var key: UInt32 = 0
        var vers = SMCKeyDataVers()
        var pLimitData = SMCKeyDataPLimitData()
        var keyInfo = SMCKeyDataKeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var pad: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: SMCBytes = (
            0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,
            0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0
        )
    }

    private var connection: io_connect_t = 0
    private var keyInfoCache: [UInt32: SMCKeyDataKeyInfo] = [:]
    private(set) var hasWrittenManual = false

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var conn: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
        self.connection = conn
    }

    deinit {
        if hasWrittenManual {
            _ = restoreAutomatic()
        }
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    var fanCount: Int {
        max(Int(readDouble("FNum") ?? 0), 0)
    }

    func setAllFans(fraction: Double) -> Result<Int, Error> {
        let count = fanCount
        guard count > 0, count <= 8 else {
            return .failure(NSError(domain: "SMC", code: 1, userInfo: [NSLocalizedDescriptionKey: "未检测到可控风扇"]))
        }

        // Step 1: On M3 / M4 Macs (`Ftst` key present), signal `thermalmonitord` to yield System Mode (3)
        if hasKey("Ftst") {
            let currentFtst = Int(readDouble("Ftst") ?? 0)
            if currentFtst != 1 {
                _ = writeUInt8("Ftst", value: 1)
            }
        }

        // Step 2: Switch every fan into Manual Mode (`F*Md = 1`), waiting up to 3.0s for `thermalmonitord` to release Mode 3
        hasWrittenManual = true
        for i in 0..<count {
            let modeKey = "F\(i)Md"
            if hasKey(modeKey) {
                var unlocked = false
                for _ in 0..<30 {
                    _ = writeUInt8(modeKey, value: 1)
                    if Int(readDouble(modeKey) ?? 0) == 1 {
                        unlocked = true
                        break
                    }
                    usleep(100_000) // 100ms
                }
                if !unlocked {
                    // Fallback: try classic Intel/older `FS! ` bitmask if present
                    if hasKey("FS! ") {
                        let mask = UInt16((1 << count) - 1)
                        _ = writeUInt16BE("FS! ", value: mask)
                    }
                }
            }
        }

        // Step 3: Compute and write clamped target RPM (`F*Tg`) for each fan
        let clampedFrac = min(max(fraction, 0.0), 1.0)
        var primaryTarget = 0
        for i in 0..<count {
            let minRPM = readDouble("F\(i)Mn") ?? 2000
            let maxRPM = max(readDouble("F\(i)Mx") ?? 6500, minRPM + 100)
            let target = (minRPM + (maxRPM - minRPM) * clampedFrac).rounded()
            if i == 0 { primaryTarget = Int(target) }
            if !writeRPM("F\(i)Tg", rpm: target) {
                return .failure(NSError(domain: "SMC", code: 2, userInfo: [NSLocalizedDescriptionKey: "写入 F\(i)Tg 失败"]))
            }
        }

        return .success(primaryTarget)
    }

    func restoreAutomatic() -> Bool {
        let count = fanCount
        if hasKey("FS! ") {
            _ = writeUInt16BE("FS! ", value: 0)
        }
        if count > 0, count <= 8 {
            for i in 0..<count {
                _ = writeUInt8("F\(i)Md", value: 0)
            }
        }
        if hasKey("Ftst") {
            _ = writeUInt8("Ftst", value: 0)
            usleep(80_000)
            if count > 0, count <= 8 {
                for i in 0..<count {
                    _ = writeUInt8("F\(i)Md", value: 0)
                }
            }
        }
        hasWrittenManual = false
        return true
    }

    // MARK: - Low-level SMC Read / Write

    private func hasKey(_ key: String) -> Bool {
        guard let code = fourCC(key) else { return false }
        return keyInfo(for: code) != nil
    }

    private func readDouble(_ keyString: String) -> Double? {
        guard let keyCode = fourCC(keyString),
              let info = keyInfo(for: keyCode),
              info.dataSize > 0 else { return nil }

        var input = SMCKeyData()
        input.key = keyCode
        input.keyInfo.dataSize = info.dataSize
        input.data8 = 5 // kSMCReadKey

        var output = SMCKeyData()
        guard callSMC(&input, &output) else { return nil }

        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(info.dataSize))) }
        switch decodeFourCC(info.dataType) {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            let v = Double(Float(bitPattern: bits))
            return v.isFinite ? v : nil
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) / 4.0
        case "ui8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(bytes[0])
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double(UInt16(bytes[0]) | (UInt16(bytes[1]) << 8))
        default:
            return nil
        }
    }

    private func writeUInt8(_ keyString: String, value: UInt8) -> Bool {
        guard let keyCode = fourCC(keyString),
              let info = keyInfo(for: keyCode),
              info.dataSize >= 1 else { return false }
        var input = SMCKeyData()
        input.key = keyCode
        input.keyInfo.dataSize = info.dataSize
        input.data8 = 6 // kSMCWriteKey
        withUnsafeMutableBytes(of: &input.bytes) { buf in
            buf[0] = value
        }
        var output = SMCKeyData()
        return callSMC(&input, &output)
    }

    private func writeUInt16BE(_ keyString: String, value: UInt16) -> Bool {
        guard let keyCode = fourCC(keyString),
              let info = keyInfo(for: keyCode),
              info.dataSize >= 2 else { return false }
        var input = SMCKeyData()
        input.key = keyCode
        input.keyInfo.dataSize = info.dataSize
        input.data8 = 6 // kSMCWriteKey
        withUnsafeMutableBytes(of: &input.bytes) { buf in
            buf[0] = UInt8((value >> 8) & 0xff)
            buf[1] = UInt8(value & 0xff)
        }
        var output = SMCKeyData()
        return callSMC(&input, &output)
    }

    private func writeRPM(_ keyString: String, rpm: Double) -> Bool {
        guard let keyCode = fourCC(keyString),
              let info = keyInfo(for: keyCode) else { return false }
        var input = SMCKeyData()
        input.key = keyCode
        input.keyInfo.dataSize = info.dataSize
        input.data8 = 6 // kSMCWriteKey

        let typeStr = decodeFourCC(info.dataType)
        switch typeStr {
        case "flt ":
            guard info.dataSize >= 4 else { return false }
            var f = Float(rpm)
            withUnsafeBytes(of: &f) { src in
                withUnsafeMutableBytes(of: &input.bytes) { dst in
                    for idx in 0..<4 { dst[idx] = src[idx] }
                }
            }
        case "fpe2":
            guard info.dataSize >= 2 else { return false }
            let raw = UInt16(min(max(rpm * 4.0, 0), Double(UInt16.max)))
            withUnsafeMutableBytes(of: &input.bytes) { dst in
                dst[0] = UInt8((raw >> 8) & 0xff)
                dst[1] = UInt8(raw & 0xff)
            }
        default:
            return false
        }

        var output = SMCKeyData()
        return callSMC(&input, &output)
    }

    private func keyInfo(for keyCode: UInt32) -> SMCKeyDataKeyInfo? {
        if let cached = keyInfoCache[keyCode] { return cached }
        var input = SMCKeyData()
        input.key = keyCode
        input.data8 = 9 // kSMCGetKeyInfo
        var output = SMCKeyData()
        guard callSMC(&input, &output) else { return nil }
        keyInfoCache[keyCode] = output.keyInfo
        return output.keyInfo
    }

    private func callSMC(_ input: inout SMCKeyData, _ output: inout SMCKeyData) -> Bool {
        var outputSize = MemoryLayout<SMCKeyData>.stride
        let kr = IOConnectCallStructMethod(
            connection,
            2,
            &input,
            MemoryLayout<SMCKeyData>.stride,
            &output,
            &outputSize
        )
        return kr == KERN_SUCCESS && output.result == 0
    }

    private func fourCC(_ s: String) -> UInt32? {
        let utf8 = Array(s.utf8)
        guard utf8.count == 4 else { return nil }
        return (UInt32(utf8[0]) << 24) | (UInt32(utf8[1]) << 16) | (UInt32(utf8[2]) << 8) | UInt32(utf8[3])
    }

    private func decodeFourCC(_ code: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xff),
            UInt8((code >> 16) & 0xff),
            UInt8((code >> 8) & 0xff),
            UInt8(code & 0xff)
        ]
        return String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - Entry Point & Dead-Man's Switch Socket Loop

private func detachStandardStreams() {
    _ = setsid()
    let devNull = open("/dev/null", O_RDWR)
    if devNull >= 0 {
        dup2(devNull, STDIN_FILENO)
        dup2(devNull, STDOUT_FILENO)
        dup2(devNull, STDERR_FILENO)
        if devNull > STDERR_FILENO {
            close(devNull)
        }
    }
}

private func writeLine(_ fd: Int32, _ line: String) {
    let payload = Array((line + "\n").utf8)
    _ = payload.withUnsafeBytes { buf in
        Darwin.send(fd, buf.baseAddress, buf.count, 0)
    }
}

private func runHelper() {
    let args = CommandLine.arguments
    var socketPath: String?
    var parentPID: pid_t = 0
    var token: String?

    var idx = 1
    while idx < args.count {
        switch args[idx] {
        case "--socket" where idx + 1 < args.count:
            socketPath = args[idx + 1]; idx += 2
        case "--parent-pid" where idx + 1 < args.count:
            parentPID = pid_t(args[idx + 1]) ?? 0; idx += 2
        case "--token" where idx + 1 < args.count:
            token = args[idx + 1]; idx += 2
        default:
            idx += 1
        }
    }

    guard let socketPath, parentPID > 1, let token, !token.isEmpty else {
        exit(2)
    }

    detachStandardStreams()
    signal(SIGPIPE, SIG_IGN)

    guard let smc = SMCFanController() else {
        exit(3)
    }

    let sock = socket(AF_UNIX, SOCK_STREAM, 0)
    guard sock >= 0 else { exit(4) }
    defer {
        _ = smc.restoreAutomatic()
        close(sock)
    }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard pathBytes.count < maxLen else { exit(5) }
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        for (i, b) in pathBytes.enumerated() { buf[i] = b }
        buf[pathBytes.count] = 0
    }

    let connectRC = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            Darwin.connect(sock, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connectRC == 0 else { exit(6) }

    writeLine(sock, "HELLO \(token)")

    var buffer = Data()
    var readChunk = [UInt8](repeating: 0, count: 512)

    while true {
        // Dead-man's switch: verify parent `VoltHub` process is still alive
        if kill(parentPID, 0) != 0 && errno == ESRCH {
            break
        }

        var pfd = pollfd(fd: sock, events: Int16(POLLIN), revents: 0)
        let prc = poll(&pfd, 1, 1000) // 1s watchdog tick
        if prc < 0 {
            if errno == EINTR { continue }
            break
        }
        if prc == 0 {
            continue
        }
        if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 && (pfd.revents & Int16(POLLIN)) == 0 {
            break
        }

        let n = Darwin.recv(sock, &readChunk, readChunk.count, 0)
        if n <= 0 {
            break
        }
        buffer.append(contentsOf: readChunk[0..<n])

        while let nlRange = buffer.firstRange(of: Data([0x0A])) {
            let lineData = buffer.subdata(in: 0..<nlRange.lowerBound)
            buffer.removeSubrange(0..<nlRange.upperBound)
            let line = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line == "QUIT" {
                _ = smc.restoreAutomatic()
                writeLine(sock, "OK QUIT")
                return
            } else if line == "AUTO" {
                _ = smc.restoreAutomatic()
                writeLine(sock, "OK AUTO")
            } else if line.hasPrefix("FRAC ") {
                let valStr = String(line.dropFirst(5))
                if let frac = Double(valStr) {
                    switch smc.setAllFans(fraction: frac) {
                    case .success(let targetRPM):
                        writeLine(sock, "OK MANUAL \(targetRPM)")
                    case .failure(let err):
                        writeLine(sock, "ERR \(err.localizedDescription)")
                    }
                }
            }
        }
    }
}

runHelper()
