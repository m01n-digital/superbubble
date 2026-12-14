import Cocoa

final class SoundEffects {
    static let startDuration: TimeInterval = 0.105
    enum Cue: CaseIterable { case start, done, cancel, busy, pop, error }
    private let restricted: Bool
    var enabled: () -> Bool = { true }
    private var cache: [Cue: NSSound] = [:]

    init(restricted: Bool) { self.restricted = restricted }

    @discardableResult
    func play(_ cue: Cue) -> Bool {
        guard !restricted, enabled() else { return false }
        if cache[cue] == nil { cache[cue] = NSSound(data: Self.wav(cue)) }
        guard let sound = cache[cue] else { return false }
        if sound.isPlaying { sound.stop() }
        return sound.play()
    }

    static func wav(_ cue: Cue) -> Data {
        let rate = 24000
        let duration: Double
        let notes: [(onset: Double, frequency: Double, gain: Double)]
        switch cue {
        case .start: duration = startDuration; notes = [(0, 355, 0.13), (0.038, 480, 0.10)]
        case .done: duration = 0.100; notes = [(0, 350, 0.15), (0.022, 260, 0.07)]
        case .cancel: duration = 0.115; notes = [(0, 225, 0.10), (0.059, 185, 0.08)]
        case .pop: duration = 0.110; notes = []
        case .busy: duration = 0.080; notes = [(0, 235, 0.08)]
        // Fehlerton (Mikrofon nicht nutzbar): zwei tiefe Töne, eine Quinte abwärts (G3 -> C3), je mit leiser Oktave darüber,
        // damit sie auch auf kleinen Lautsprechern hörbar bleiben. Tiefer, lauter und mit größerem Sprung als `cancel`.
        case .error: duration = 0.116; notes = [(0, 196, 0.17), (0, 392, 0.045), (0.056, 131, 0.17), (0.056, 262, 0.045)]
        }
        let samples: [Int16] = (0..<Int(duration * Double(rate))).map { index in
            let t = Double(index) / Double(rate)
            var sample = 0.0
            if cue == .pop {
                // Integrate an exponential pitch rise from 185 to 640 Hz.
                let phase = 2 * Double.pi * (640 * t + 455 / 48.0 * expm1(-48 * t))
                let attack = 1 - exp(-460 * t)
                let tail = min(1, (duration - t) / 0.014)
                let envelope = attack * exp(-32 * t) * tail * tail * (3 - 2 * tail)
                sample = envelope * (0.47 * sin(phase) + 0.060 * exp(-18 * t) * sin(2.12 * phase))
            }
            for note in notes where t >= note.onset {
                let age = t - note.onset
                let envelope = (1 - exp(-age * 400)) * exp(-age * 58) * min(1, (duration - t) * 180)
                let phase = note.frequency * age
                sample += note.gain * envelope * sin(2 * .pi * phase)
            }
            return Int16(sample * Double(Int16.max))
        }
        return AudioCapture.wavData(samples: samples, sampleRate: UInt32(rate))
    }
}
