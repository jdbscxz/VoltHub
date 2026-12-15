import Foundation
import IOKit

/// Lightweight AppleSMC reader for fan speeds and system/DC-in power on Apple Silicon Macs.
final class SMCReader: @unchecked Sendable {
    struct FanReading: Identifiable, Hashable, Sendable {
        let index: Int
        let currentRPM: Double
        let targetRPM: Double
        let minRPM: Double
        let maxRPM: Double
        let modeRaw: Int // 1 = Manual, 0 or 3 = System Auto
        var id: Int { index }

        var isManualMode: Bool { modeRaw == 1 }

        var fraction: Double {
            guard maxRPM > minRPM, currentRPM >= minRPM * 0.5 else { return 0 }
            return min(max((currentRPM - minRPM) / (maxRPM - minRPM), 0), 1)
        }
    }

    struct Snapshot: Hashable, Sendable {
        let fans: [FanReading]
        let systemTotalWatts: Double? // PSTR (1 Hz)
        let dcInWatts: Double?        // PDTR (1 Hz)
        let dcInVolts: Double?        // VD0R (1 Hz)
        let dcInAmps: Double?         // ID0R (1 Hz)
        let batteryWatts: Double?     // PB0R or B0AV * B0AC (1 Hz)
        let batteryVolts: Double?     // B0AV (1 Hz)
        let batteryAmps: Double?      // B0AC (1 Hz)
    }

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

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var conn: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
        self.connection = conn
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    func readSnapshot() -> Snapshot {
        let fanCount = Int(readDouble("FNum") ?? 0)
        var fans: [FanReading] = []
        if fanCount > 0, fanCount <= 8 {
            for i in 0..<fanCount {
                let current = readDouble("F\(i)Ac") ?? 0
                let target = readDouble("F\(i)Tg") ?? 0
                let minVal = readDouble("F\(i)Mn") ?? 0
                let maxVal = readDouble("F\(i)Mx") ?? 0
                let mode = Int(readDouble("F\(i)Md") ?? 0)
                fans.append(FanReading(
                    index: i,
                    currentRPM: current,
                    targetRPM: target,
                    minRPM: minVal,
                    maxRPM: maxVal,
                    modeRaw: mode
                ))
            }
        }
        let bVolts: Double? = {
            guard let mv = readDouble("B0AV"), mv > 3000, mv < 25000 else { return nil }
            return mv / 1000.0
        }()
        let bAmps: Double? = {
            guard let ma = readDouble("B0AC"), abs(ma) < 30000 else { return nil }
            return ma / 1000.0
        }()
        let directBattWatts = readDouble("PB0R")
        let computedBattWatts: Double? = {
            if let direct = directBattWatts, abs(direct) < 500 {
                return direct
            }
            if let v = bVolts, let i = bAmps {
                return v * i
            }
            return nil
        }()

        return Snapshot(
            fans: fans,
            systemTotalWatts: readDouble("PSTR"),
            dcInWatts: readDouble("PDTR"),
            dcInVolts: readDouble("VD0R"),
            dcInAmps: readDouble("ID0R"),
            batteryWatts: computedBattWatts,
            batteryVolts: bVolts,
            batteryAmps: bAmps
        )
    }

    func readDouble(_ keyString: String) -> Double? {
        guard let keyCode = fourCC(keyString) else { return nil }
        guard let info = keyInfo(for: keyCode), info.dataSize > 0 else { return nil }

        var input = SMCKeyData()
        input.key = keyCode
        input.keyInfo.dataSize = info.dataSize
        input.data8 = 5 // kSMCReadKey

        var output = SMCKeyData()
        guard callSMC(&input, &output) else { return nil }

        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(info.dataSize))) }
        let typeStr = decodeFourCC(info.dataType)

        switch typeStr {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            let val = Double(Float(bitPattern: bits))
            return val.isFinite ? val : nil
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        case "ui8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(bytes[0])
        case "si8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(Int8(bitPattern: bytes[0]))
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            #if arch(arm64)
            return Double(UInt16(bytes[0]) | (UInt16(bytes[1]) << 8))
            #else
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            #endif
        case "si16":
            guard bytes.count >= 2 else { return nil }
            #if arch(arm64)
            let raw = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
            #else
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            #endif
            return Double(Int16(bitPattern: raw))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            #if arch(arm64)
            let raw = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
            #else
            let raw = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            #endif
            return Double(raw)
        default:
            return nil
        }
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
            2, // kSMCHandleYPCEvent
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
