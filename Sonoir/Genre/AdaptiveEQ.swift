import Foundation

/// Learns what tracks in each curve normally sound like (from your own listening), and works out
/// a small per-track correction that nudges an unusual recording back towards that norm.
///
/// Levels are per EQ band (32 Hz … 16 kHz) in dB, made relative to the 500 Hz–2 kHz average so
/// loudness differences between tracks cancel out.
struct AdaptiveReferences: Codable {
    struct Entry: Codable {
        var levels: [Float]
        var count: Int
    }

    var entries: [String: Entry] = [:]

    static let minTracks = 5                 // tracks needed before a reference is trusted
    static let strength: Float = 0.5         // correct half the difference, keep the record's character
    static let globalKey = "all"
    private static let storageKey = "adaptive_references_v14"
    private static let labels = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]

    // Per-band limits (dB). Little extra boost at 32 Hz because the MR4 can't play much there.
    private static let maxCut: [Float] = [-3, -3, -3, -3, -3, -3, -3, -3, -3, -2]
    private static let maxBoost: [Float] = [1, 3, 3, 3, 3, 3, 3, 3, 3, 2]

    static var zeros: [Float] { [Float](repeating: 0, count: 10) }

    // MARK: - Persistence

    static func load(legacy:Bool = false) -> AdaptiveReferences {
        guard let data = UserDefaults.standard.data(forKey: legacy ? "adaptive_references" : storageKey),
              let refs = try? JSONDecoder().decode(AdaptiveReferences.self, from: data) else {
            return AdaptiveReferences()
        }
        return refs
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    mutating func reset() {
        entries = [:]
        save()
    }

    var totalTracks: Int { entries[Self.globalKey]?.count ?? 0 }

    func count(for key: String) -> Int { entries[key]?.count ?? 0 }

    /// True when there are enough learned tracks (for this curve or overall) to compare against.
    func hasReference(for key: String) -> Bool {
        if let entry = entries[key], entry.count >= Self.minTracks { return true }
        if let global = entries[Self.globalKey], global.count >= Self.minTracks { return true }
        return false
    }

    // MARK: - Correction

    static func relative(_ levels: [Float]) -> [Float] {
        guard levels.count == 10 else { return zeros }
        let mid = (levels[4] + levels[5] + levels[6]) / 3
        return levels.map { $0 - mid }
    }

    /// Returns the correction (dB per band) for a measured track, and a short description.
    /// When `learn` is true, the track is then added to the reference for `key` and the global one.
    mutating func correction(for measured: [Float], key: String, learn: Bool) -> (correction: [Float], note: String) {
        guard measured.count == 10 else { return (Self.zeros, "") }
        let track = Self.relative(measured)

        var reference: Entry?
        if let entry = entries[key], entry.count >= Self.minTracks, entry.levels.count == 10 {
            reference = entry
        } else if let global = entries[Self.globalKey], global.count >= Self.minTracks, global.levels.count == 10 {
            reference = global
        }

        var result = Self.zeros
        let note: String
        if let reference {
            let local = key != Self.globalKey && count(for:key) >= Self.minTracks
            let confidence = min(1,Float(reference.count)/20) * (local ? 1 : 0.5)
            let raw = zip(reference.levels, track).map { normal, measured -> Float in
                let delta = normal - measured
                return max(0,abs(delta)-1) * (delta < 0 ? -1 : 1) * Self.strength * confidence
            }
            // Smooth across neighbouring bands so the correction is a gentle shape, not spikes.
            for i in 0..<10 {
                let left = raw[max(0, i - 1)]
                let right = raw[min(9, i + 1)]
                var value = 0.25 * left + 0.5 * raw[i] + 0.25 * right
                value = min(Self.maxBoost[i], max(Self.maxCut[i], value))
                if abs(value) < 0.5 { value = 0 }
                result[i] = (value * 2).rounded() / 2      // 0.5 dB steps
            }
            note = Self.describe(result)
        } else {
            let have = max(count(for: key), totalTracks)
            note = "Adaptive: learning your library (\(have)/\(Self.minTracks) tracks)"
        }

        if learn {
            add(track, to: key)
            if key != Self.globalKey { add(track, to: Self.globalKey) }
        }
        return (result, note)
    }

    private mutating func add(_ track: [Float], to key: String) {
        var entry = entries[key] ?? Entry(levels: track, count: 0)
        // Running average for the first 20 tracks, then a slow moving average (keeps adapting).
        guard entry.levels.count == 10, entry.count >= 0, entry.count < Int.max else { return }
        let alpha = max(1 / Float(entry.count + 1), 0.05)
        entry.levels = zip(entry.levels, track).map { $0 + min(8,max(-8,$1 - $0)) * alpha }
        entry.count += 1
        entries[key] = entry
    }

    static func describe(_ correction: [Float]) -> String {
        let parts = correction.enumerated().compactMap { index, value -> String? in
            guard value != 0 else { return nil }
            let sign = value > 0 ? "+" : "−"
            let magnitude = abs(value)
            let text = magnitude == magnitude.rounded() ? String(Int(magnitude)) : String(format: "%.1f", magnitude)
            return "\(labels[index]) \(sign)\(text)"
        }
        return parts.isEmpty ? "Adaptive: no change needed" : "Adaptive: " + parts.joined(separator: " · ")
    }
}

