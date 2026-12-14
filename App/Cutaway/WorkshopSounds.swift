import AppKit

/// Short sounds for the disk map and for saving a new disk image,
/// synthesised at first use so the app ships no audio files. In the map
/// they play only for clicks in the map itself. They all follow
/// both the system setting for interface sound effects and the app's own
/// setting. A click sounds once for what it did: a tick when it only moves
/// the selection, a fold or unfold when it closes or opens a detail, and a
/// fold followed by an unfold when it swaps one detail for another.
@MainActor
final class WorkshopSounds {
    enum Cue: CaseIterable {
        /// A pointer click selects a block: a feeler gauge touching metal.
        case tick
        /// A detail slides out of its partition and latches.
        case unfold
        /// A detail slides back and seats.
        case fold
        /// A new disk image is saved: its lid presses home.
        case seal
    }

    static let shared = WorkshopSounds()
    static let settingKey = "fpw.mapSounds"

    private var sounds: [Cue: NSSound] = [:]
    private var armedUntil = Date.distantPast
    private var unfoldDueUntil = Date.distantPast

    /// Allows a sound for the next change to the map. Called when a click
    /// in the map is about to change the selection, so keyboard navigation
    /// and selection changes made elsewhere stay silent.
    func arm() { armedUntil = Date().addingTimeInterval(0.6) }

    /// Plays the sound for a change to the map, if a click armed it. Every
    /// change uses up the arming, whether or not it sounds, so a later
    /// change from elsewhere stays silent. `thenUnfold` reserves the unfold
    /// for a fold that another detail's unfold will follow.
    func change(_ cue: Cue?, thenUnfold: Bool = false) {
        let armed = Date() < armedUntil
        armedUntil = .distantPast
        unfoldDueUntil = armed && thenUnfold ? Date().addingTimeInterval(1) : .distantPast
        if armed, let cue { play(cue) }
    }

    /// The unfold reserved by `change(_:thenUnfold:)`, once the fold is done.
    func unfoldIfDue() {
        guard Date() < unfoldDueUntil else { return }
        unfoldDueUntil = .distantPast
        play(.unfold)
    }

    /// Plays a cue now, subject to the settings.
    func play(_ cue: Cue) {
        guard Self.enabled else { return }
        let sound = sounds[cue] ?? NSSound(data: Self.wave(Self.samples(for: cue)))
        sounds[cue] = sound
        sound?.volume = 0.55
        sound?.stop()
        sound?.play()
    }

    static var enabled: Bool {
        guard UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true else { return false }
        let system = CFPreferencesCopyAppValue("com.apple.sound.uiaudio.enabled" as CFString, "com.apple.systemsound" as CFString)
        return (system as? NSNumber)?.boolValue ?? true
    }

    /// A detent on a Force Touch trackpad as the pointer crosses into
    /// another block. Silent hardware simply ignores it.
    static func detent() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    // MARK: Synthesis

    private static let rate = 44_100.0

    static func samples(for cue: Cue) -> [Float] {
        switch cue {
        case .tick:
            var out = [Float](repeating: 0, count: Int(rate * 0.03))
            ping(&out, at: 0, frequency: 3_150, decay: 0.0028, amplitude: 0.32)
            ping(&out, at: 0.0004, frequency: 5_400, decay: 0.0012, amplitude: 0.14)
            return out
        case .unfold:
            var out = [Float](repeating: 0, count: Int(rate * 0.2))
            slide(&out, duration: 0.15, from: 700, to: 2_800, amplitude: 0.11)
            ping(&out, at: 0.138, frequency: 1_900, decay: 0.004, amplitude: 0.34)
            ping(&out, at: 0.152, frequency: 1_250, decay: 0.007, amplitude: 0.30)
            return out
        case .seal:
            var out = [Float](repeating: 0, count: Int(rate * 0.16))
            ping(&out, at: 0, frequency: 2_300, decay: 0.002, amplitude: 0.22)
            ping(&out, at: 0.006, frequency: 160, decay: 0.03, amplitude: 0.42)
            ping(&out, at: 0.008, frequency: 1_100, decay: 0.006, amplitude: 0.18)
            return out
        case .fold:
            var out = [Float](repeating: 0, count: Int(rate * 0.18))
            ping(&out, at: 0, frequency: 1_500, decay: 0.004, amplitude: 0.22)
            slide(&out, duration: 0.12, from: 2_400, to: 500, amplitude: 0.09)
            ping(&out, at: 0.118, frequency: 210, decay: 0.02, amplitude: 0.34)
            return out
        }
    }

    /// A decaying sine with a burst of noise at its start.
    private static func ping(_ out: inout [Float], at start: Double, frequency: Double, decay: Double, amplitude: Double) {
        var noise = Noise(seed: UInt64(frequency))
        let first = Int(start * rate)
        for index in first..<out.count {
            let t = Double(index - first) / rate
            let envelope = exp(-t / decay)
            guard envelope > 0.0005 else { break }
            let tone = sin(2 * .pi * frequency * t) * envelope
            let grit = noise.next() * exp(-t / (decay * 0.25)) * 0.5
            out[index] += Float(amplitude * (tone + grit))
        }
    }

    /// Noise through two low-pass stages whose cutoff sweeps between two
    /// frequencies: a soft slide rather than a hiss.
    private static func slide(_ out: inout [Float], duration: Double, from: Double, to: Double, amplitude: Double) {
        var noise = Noise(seed: 7)
        var first = 0.0
        var second = 0.0
        let count = min(out.count, Int(duration * rate))
        for index in 0..<count {
            let t = Double(index) / Double(count)
            let cutoff = from + (to - from) * t
            let alpha = 1 - exp(-2 * .pi * cutoff / rate)
            first += alpha * (noise.next() - first)
            second += alpha * (first - second)
            let envelope = pow(sin(.pi * t), 1.5)
            out[index] += Float(amplitude * second * envelope * 4.5)
        }
    }

    /// 16-bit mono PCM in a WAVE container.
    static func wave(_ samples: [Float]) -> Data {
        var data = Data()
        func put(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        put("RIFF"); put(UInt32(36) + bytes); put("WAVE")
        put("fmt "); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate) * 2); put(UInt16(2)); put(UInt16(16))
        put("data"); put(bytes)
        for sample in samples { put(Int16(max(-1, min(1, sample)) * 32_767)) }
        return data
    }

    /// Deterministic white noise, so every play sounds the same.
    private struct Noise {
        var state: UInt64
        init(seed: UInt64) { state = seed &* 6_364_136_223_846_793_005 &+ 1 }
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(Int64(bitPattern: state) >> 11) / Double(1 << 52)
        }
    }
}
