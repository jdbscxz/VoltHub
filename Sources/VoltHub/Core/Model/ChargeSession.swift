import Foundation

struct ChargeSample: Codable, Identifiable, Hashable, Sendable {
    let offset: TimeInterval
    let inputWatts: Double?
    let batteryWatts: Double?
    let systemLoadWatts: Double?
    let percent: Int
    let batteryTemperature: Double?
    let hottestTemperature: Double?

    var id: TimeInterval { offset }
}

struct EnergyTotals: Codable, Hashable, Sendable {
    var inputWattHours: Double = 0
    var batteryWattHours: Double = 0
    var systemWattHours: Double = 0
    var integratedSeconds: TimeInterval = 0
}

struct ChargeSession: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    let start: Date
    var end: Date?
    let startPercent: Int
    var endPercent: Int
    var adapterName: String?
    var adapterRatedWatts: Double?
    var peakInputWatts: Double = 0
    var peakBatteryWatts: Double = 0
    var peakBatteryTemperature: Double?
    var totals = EnergyTotals()
    var samples: [ChargeSample] = []

    var duration: TimeInterval {
        (end ?? .now).timeIntervalSince(start)
    }

    var gainedPercent: Int {
        max(endPercent - startPercent, 0)
    }
}

/// Trapezoidal integrator for Wh totals over continuous ticks (<= 10s gap).
final class EnergyAccumulator {
    private(set) var totals = EnergyTotals()
    private var previous: PowerSnapshot?

    func reset() {
        totals = EnergyTotals()
        previous = nil
    }

    func add(_ current: PowerSnapshot) {
        defer { previous = current }
        guard let prev = previous else { return }
        let dt = current.date.timeIntervalSince(prev.date)
        guard dt > 0, dt <= 10 else { return }
        let hours = dt / 3600.0

        var addedAny = false
        if let a = prev.adapterInputWatts, let b = current.adapterInputWatts {
            totals.inputWattHours += (a + b) / 2.0 * hours
            addedAny = true
        }
        if let a = prev.batteryWatts, let b = current.batteryWatts, a > 0, b > 0 {
            totals.batteryWattHours += (a + b) / 2.0 * hours
            addedAny = true
        }
        if let a = prev.systemLoadWatts, let b = current.systemLoadWatts {
            totals.systemWattHours += (a + b) / 2.0 * hours
            addedAny = true
        }
        if addedAny {
            totals.integratedSeconds += dt
        }
    }
}

/// Persists charging sessions to `~/Library/Application Support/VoltHub/sessions.json`.
actor SessionStore {
    static let sampleInterval: TimeInterval = 10
    static let maxSessions = 60
    static let maxSamples = 1200

    private let fileURL: URL

    init() {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("VoltHub", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let targetURL = dir.appendingPathComponent("sessions.json")

        // One-time seamless migration from legacy directory if present
        if !fm.fileExists(atPath: targetURL.path) {
            let legacyURL = appSupport
                .appendingPathComponent("MiniWatts" + "Mac", isDirectory: true)
                .appendingPathComponent("sessions.json")
            if fm.fileExists(atPath: legacyURL.path) {
                try? fm.copyItem(at: legacyURL, to: targetURL)
            }
        }
        self.fileURL = targetURL
    }

    func load() -> [ChargeSession] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ChargeSession].self, from: data)
        else { return [] }
        return decoded
    }

    func save(_ sessions: [ChargeSession]) {
        let trimmed = Array(sessions.prefix(Self.maxSessions))
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
