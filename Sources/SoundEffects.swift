import Cocoa
import CoreAudio

final class SoundEffects {
    /// Wohin ein Signalton geht.
    enum PlaybackRoute: Equatable {
        /// Standard-Ausgabegerät, bei Bluetooth mit stillem Vorlauf.
        case defaultOutput(leadingSilenceMs: Int)
        /// Gerät für Systemtöne (Systemeinstellungen → Ton).
        case systemOutput(uid: String)

        var deviceUID: String? { if case .systemOutput(let uid) = self { return uid } else { return nil } }
        var leadingSilenceMs: Int { if case .defaultOutput(let ms) = self { return ms } else { return 0 } }
        var playsOnDefaultOutput: Bool { deviceUID == nil }
    }

    /// Momentaufnahme der Ausgabegeräte für `resolveRoute`.
    struct OutputFacts {
        var defaultID: AudioDeviceID?
        var defaultTransport: UInt32?
        var systemID: AudioDeviceID?
        var systemTransport: UInt32?
        var systemUID: String?
        var systemAlive = false
        var lidClosed: Bool?
    }

    /// Stiller Vorlauf über Bluetooth, damit der Ton nicht in das Anlaufen der Übertragung fällt (gesetzter Wert, nicht je Gerät gemessen).
    static let bluetoothPrerollMs = 120
    static let startDuration: TimeInterval = 0.105
    enum Cue: CaseIterable { case start, done, cancel, busy, pop, error }
    private let restricted: Bool
    var enabled: () -> Bool = { true }
    var currentRoute: () -> PlaybackRoute = SoundEffects.liveRoute
    private var cache: [Cue: (route: PlaybackRoute, sound: NSSound)] = [:]

    init(restricted: Bool) { self.restricted = restricted }

    @discardableResult
    func play(_ cue: Cue) -> Bool {
        guard !restricted, enabled() else { return false }
        guard let sound = prepare(cue, route: currentRoute()) else { return false }
        if sound.isPlaying { sound.stop() }
        return sound.play()
    }

    /// Weg, den der letzte Ton dieser Art genommen hat; nil, solange keiner gespielt wurde.
    func lastRoute(_ cue: Cue) -> PlaybackRoute? { cache[cue]?.route }

    /// Fertiger Ton für diesen Weg, ohne ihn zu spielen. Wechselt der Weg (Bluetooth an/aus, Deckel auf/zu), entsteht er neu.
    func prepare(_ cue: Cue, route: PlaybackRoute) -> NSSound? {
        if let cached = cache[cue] {
            if cached.route == route { return cached.sound }
            if cached.sound.isPlaying { cached.sound.stop() }
            cache[cue] = nil
        }
        guard let sound = NSSound(data: Self.playbackWav(cue, leadingSilenceMs: route.leadingSilenceMs)) else { return nil }
        sound.playbackDeviceIdentifier = route.deviceUID
        cache[cue] = (route, sound)
        return sound
    }

    /// Ein kurzer Ton über Bluetooth weckt die Übertragung kalt auf und beendet sie gleich wieder. Ist Bluetooth das
    /// Standard-Ausgabegerät, spielt deshalb das Systemton-Gerät, sofern es ein anderes, hörbares Gerät ist.
    static func resolveRoute(_ facts: OutputFacts) -> PlaybackRoute {
        guard CoreAudioOutput.isBluetoothTransport(facts.defaultTransport) else { return .defaultOutput(leadingSilenceMs: 0) }
        guard let id = facts.systemID, id != facts.defaultID, facts.systemAlive, let uid = facts.systemUID, !uid.isEmpty,
              let transport = facts.systemTransport, !CoreAudioOutput.isBluetoothTransport(transport),
              transport != kAudioDeviceTransportTypeBuiltIn || facts.lidClosed != true else {
            return .defaultOutput(leadingSilenceMs: bluetoothPrerollMs)
        }
        return .systemOutput(uid: uid)
    }

    /// Weg nach dem aktuellen Stand des Systems. Fragt nur Eigenschaften ab.
    static func liveRoute() -> PlaybackRoute {
        let output = CoreAudioOutput()
        var facts = OutputFacts()
        facts.defaultID = output.defaultDevice()
        facts.defaultTransport = facts.defaultID.flatMap(output.transportType)
        if CoreAudioOutput.isBluetoothTransport(facts.defaultTransport), let id = output.defaultSystemOutputDevice() {
            facts.systemID = id
            facts.systemTransport = output.transportType(id)
            facts.systemUID = output.deviceUID(id)
            facts.systemAlive = output.isAlive(id)
            facts.lidClosed = MicrophoneDevice.isClamshellClosed()
        }
        return resolveRoute(facts)
    }

    /// `wav(cue)` mit vorangestellter Stille.
    static func playbackWav(_ cue: Cue, leadingSilenceMs: Int) -> Data {
        let tone = wav(cue)
        guard leadingSilenceMs > 0 else { return tone }
        let pcm = tone.dropFirst(44).withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count - 1, by: 2).map { Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self)) }
        }
        return AudioCapture.wavData(samples: [Int16](repeating: 0, count: Int(Double(leadingSilenceMs) * 24.0)) + pcm, sampleRate: 24000)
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
