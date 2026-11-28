import Foundation
import AVFoundation
import Accelerate
import CoreAudio
import AudioToolbox

struct MicrophoneDevice: Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String

    static func inputs() -> [Self] {
        var devices = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &devices, 0, nil, &bytes) == noErr, bytes > 0 else { return [] }
        var ids = Array(repeating: AudioDeviceID(0), count: Int(bytes) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &devices, 0, nil, &bytes, &ids) == noErr else { return [] }
        func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var value: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout.size(ofValue: value))
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
            return value?.takeRetainedValue() as String?
        }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
            return Self(id: id, uid: uid, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    enum Route { case system, selected, missing, bindingFailed }

    static func route(uid: String, devices: () -> [Self], bind: (Self) -> Bool) -> Route {
        guard !uid.isEmpty else { return .system }
        guard let device = devices().first(where: { $0.uid == uid }) else { return .missing }
        return bind(device) ? .selected : .bindingFailed
    }
}

/// Mikrofon-Aufnahme für das Lab. Port des CoreAudio-Taps aus dem Original (`startAudioTap`), aber:
/// die AVAudioEngine existiert und läuft NUR zwischen `start()` und `stop()` – nicht den ganzen Tag.
/// Gerätewechsel-/Aussetzer-Recovery gibt es nur während einer laufenden Aufnahme und nur begrenzt oft.
final class AudioCapture {
    struct Result {
        let samples16k: [Int16]
        let maxRMS: Float
        /// Zeit vom Start-Wunsch bis zum ersten gelieferten Audiopuffer. Alles davor wurde NICHT aufgenommen.
        let startLatencyMs: Double?
        let restarts: Int
        /// Zeitfenster (Sekunden auf der Zeitachse von `samples16k`), in denen die Wut-Hüllkurve – dieselbe, die die Figur
        /// in den Wut-Modus bringt – über `shoutTimelineLevel` lag. Grundlage der abschnittsweisen Großschreibung.
        var shoutIntervals: [ClosedRange<Double>] = []
    }

    enum CaptureError: Error, CustomStringConvertible {
        case noInputDevice
        case engineStart(String)
        var description: String {
            switch self {
            case .noInputDevice: return L10n.t("Kein Mikrofon-Eingang verfügbar")
            case .engineStart(let m): return L10n.f("Audio-Engine startet nicht: %@", m)
            }
        }
    }

    final class Resampler {
        private let inputFormat: AVAudioFormat
        private let outputFormat: AVAudioFormat
        private let converter: AVAudioConverter

        init?(inputSampleRate: Double) {
            guard inputSampleRate > 0,
                  let inFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputSampleRate, channels: 1, interleaved: false),
                  let outFmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000.0, channels: 1, interleaved: true),
                  let conv = AVAudioConverter(from: inFmt, to: outFmt) else {
                return nil
            }
            conv.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            inputFormat = inFmt
            outputFormat = outFmt
            converter = conv
        }

        func process(samples: UnsafePointer<Float>, frameCount: Int) -> [Int16]? {
            guard frameCount > 0 else { return [] }
            guard let inBuf = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frameCount)),
                  let inData = inBuf.floatChannelData?[0] else { return nil }
            inBuf.frameLength = AVAudioFrameCount(frameCount)
            inData.update(from: samples, count: frameCount)

            let outCap = AVAudioFrameCount(ceil(Double(frameCount) * 16000.0 / inputFormat.sampleRate)) + 64
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outCap) else { return nil }

            var error: NSError?
            var provided = false
            let status = converter.convert(to: outBuf, error: &error) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return inBuf
            }
            guard error == nil, (status == .haveData || status == .inputRanDry) else { return nil }
            let count = Int(outBuf.frameLength)
            guard count > 0, let outPtr = outBuf.int16ChannelData?[0] else { return [] }
            return Array(UnsafeBufferPointer(start: outPtr, count: count))
        }
    }

    static let maxRestarts = 3

    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var watchdog: DispatchSourceTimer?
    private var restarts = 0
    private var startRequested: CFTimeInterval = 0

    // Vom Audio-Thread geschrieben, vom Main-Thread gelesen -> immer unter `lock`.
    private let lock = NSLock()
    private var samples: [Int16] = []
    private var fastEnv: Float = 0, slowEnv: Float = 0, pitchTilt: Float = 0
    // Ausdruck (neu): ungeklemmte Lautheit für Wut/Schreien, Leise-Anteil für Flüstern. Alles sanft geglättet.
    private var loudEnv: Float = 0, loudHold: Float = 0, angerEnv: Float = 0
    private var softHold: Float = 0, whisperEnv: Float = 0
    private var maxRMS: Float = 0
    private var resampleAccum = 0.0
    private var resampler: Resampler?
    private var lastBufferTime: CFTimeInterval = 0
    private var firstBufferLatencyMs: Double?
    // Schrei-Zeitachse (unter `lock`): abgeschlossene Fenster und Beginn eines offenen Fensters (Sekunden, 16-kHz-Achse).
    private var shoutClosed: [ClosedRange<Double>] = []
    private var shoutOpenSince: Double?

    /// Ab diesem Wert der Wut-Hüllkurve gilt ein Moment als geschrien (die Figur zeigt dort schon Schrei-Mund und Wut-Symbol).
    static let shoutTimelineLevel: Float = 0.45

    /// Wird auf dem Main-Thread aufgerufen, wenn die Aufnahme nicht mehr zu retten ist.
    var onFailure: ((String) -> Void)?
    /// Wird einmal pro Aufnahme auf dem Main-Thread aufgerufen, sobald das Mikrofon wirklich Daten liefert.
    /// Erst dann signalisiert die App "bereit" – alles ab diesem Moment ist aufgenommen.
    var onFirstBuffer: (() -> Void)?

    var isRunning: Bool { engine != nil }
    var watchdogActive: Bool { watchdog != nil }

    /// Pegel für die Figur: level, syllable, tilt (Formeln wie im Original-UI-Timer) plus die Ausdruckswerte
    /// `anger` (0 bei normalem Sprechen, bis 1 bei lautem, zornigem Sprechen/Schreien) und `whisper` (anhaltend sehr leise).
    func levels() -> (level: Double, syllable: Double, tilt: Double, anger: Double, whisper: Double) {
        lock.lock(); defer { lock.unlock() }
        let syl = min(1.0, max(0.0, (fastEnv - slowEnv * 0.5) * 2.0 + fastEnv * 0.65))
        return (Double(fastEnv), Double(syl), Double(pitchTilt), Double(angerEnv), Double(whisperEnv))
    }

    // MARK: Ausdrucks-Kennwerte (Wut / Flüstern)

    /// RMS-Schwellen (Rohpegel 0…1, ungeklemmt). Normales Sprechen liegt am eingebauten Mikrofon deutlich unter `shoutLow`;
    /// erst lautes, anhaltendes Sprechen bzw. Schreien erreicht `shoutHigh`.
    static let shoutLow: Float = 0.11, shoutHigh: Float = 0.27, shoutHoldLevel: Float = 0.10
    /// Zuschlag auf den Pegel bei leisem Sprechen (siehe analyze): RMS 0,007 -> 0,19 + 0,16 statt 0,19.
    static let quietBoost: Float = 0.16
    /// Flüstern: Sprache knapp über dem Noise-Gate (0,003), aber ohne laute Spitzen.
    static let whisperLow: Float = 0.0042, whisperHigh: Float = 0.022, whisperBreak: Float = 0.032

    @inline(__always) private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// Ein Audiopuffer (Dauer `dt` s): aktualisiert `angerEnv` und `whisperEnv`. Nur unter `lock` aufrufen.
    private func updateExpression(rms: Float, hfRatio: Float, dt: Float) {
        guard rms.isFinite, hfRatio.isFinite, dt.isFinite, dt > 0 else { return }
        // Lautheit: schneller Anstieg, langsames Abklingen (ungeklemmt, damit Schreien nicht in der Sättigung verschwindet).
        let atk = 1 - expf(-dt / 0.035), rel = 1 - expf(-dt / 0.22)
        loudEnv += (rms - loudEnv) * (rms > loudEnv ? atk : rel)
        // Anhaltende Lautstärke: ~0,3 s laut füllt, ~0,9 s Ruhe leert.
        if rms > AudioCapture.shoutHoldLevel { loudHold = min(1, loudHold + dt / 0.30) } else { loudHold = max(0, loudHold - dt / 0.90) }
        // Schärfe/Höhenanteil: gepresste, zornige Stimme hat mehr Obertöne -> senkt die Schwelle etwas und verstärkt.
        let sharp = AudioCapture.smooth(0.22, 0.62, hfRatio)
        let loud = AudioCapture.smooth(AudioCapture.shoutLow - 0.02 * sharp, AudioCapture.shoutHigh - 0.04 * sharp, loudEnv)
        let angerRaw = min(1, loud * (0.40 + 0.60 * loudHold) * (0.90 + 0.30 * sharp))
        let aAtk = 1 - expf(-dt / 0.07), aRel = 1 - expf(-dt / 0.35)
        angerEnv += (angerRaw - angerEnv) * (angerRaw > angerEnv ? aAtk : aRel)
        if angerEnv < 0.002 { angerEnv = 0 }

        // Flüstern: leise Aktivität füllt langsam, laute Spitzen leeren schnell, Pausen halten den Wert (Wortlücken).
        if rms >= AudioCapture.whisperBreak {
            softHold = max(0, softHold - dt / 0.12)
        } else if rms >= AudioCapture.whisperLow && rms <= AudioCapture.whisperHigh {
            softHold = min(1, softHold + dt / 0.70 * (0.75 + 0.25 * sharp))
        } else if rms > AudioCapture.whisperHigh {
            softHold = max(0, softHold - dt / 0.45)
        } else {
            softHold = max(0, softHold - dt / 4.0)
        }
        let wTarget = AudioCapture.smooth(0.35, 0.85, softHold)
        whisperEnv += (wTarget - whisperEnv) * (1 - expf(-dt / 0.25))
        if whisperEnv < 0.002 { whisperEnv = 0 }
        if !(loudEnv.isFinite && loudHold.isFinite && angerEnv.isFinite && softHold.isFinite && whisperEnv.isFinite) {
            loudEnv = 0; loudHold = 0; angerEnv = 0; softHold = 0; whisperEnv = 0
        }
    }

    func start() throws {
        precondition(Thread.isMainThread)
        stopEngine()
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        fastEnv = 0; slowEnv = 0; pitchTilt = 0; maxRMS = 0
        loudEnv = 0; loudHold = 0; angerEnv = 0; softHold = 0; whisperEnv = 0
        shoutClosed.removeAll(); shoutOpenSince = nil
        resampleAccum = 0
        lastBufferTime = 0
        firstBufferLatencyMs = nil
        lock.unlock()
        restarts = 0
        startRequested = CACurrentMediaTime()
        try startEngine()

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.watchdogTick() }
        timer.resume()
        watchdog = timer
    }

    /// Beendet die Aufnahme, gibt Engine/Tap/Beobachter frei und liefert die 16-kHz-Samples.
    func stop() -> Result {
        precondition(Thread.isMainThread)
        stopEngine()
        watchdog?.cancel()
        watchdog = nil
        lock.lock()
        var result = Result(samples16k: samples, maxRMS: maxRMS, startLatencyMs: firstBufferLatencyMs, restarts: restarts)
        result.shoutIntervals = currentShoutIntervals()
        samples.removeAll()
        shoutClosed.removeAll(); shoutOpenSince = nil
        fastEnv = 0; slowEnv = 0; pitchTilt = 0
        loudEnv = 0; loudHold = 0; angerEnv = 0; softHold = 0; whisperEnv = 0
        lock.unlock()
        return result
    }

    var microphoneUID: () -> String = { "" }
    private(set) var microphoneRoute = MicrophoneDevice.Route.system

    var fallbackNotice: String? {
        switch microphoneRoute {
        case .missing: return L10n.t("Mikrofon nicht angeschlossen. Systemstandard wird verwendet.")
        case .bindingFailed: return L10n.t("Mikrofon konnte nicht aktiviert werden. Systemstandard wird verwendet.")
        default: return nil
        }
    }

    private func startEngine() throws {
        var engine = AVAudioEngine()
        microphoneRoute = MicrophoneDevice.route(uid: microphoneUID(), devices: MicrophoneDevice.inputs) { device in
            guard let unit = engine.inputNode.audioUnit else { return false }
            var id = device.id
            return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                        &id, UInt32(MemoryLayout.size(ofValue: id))) == noErr
        }
        if microphoneRoute == .bindingFailed { engine = AVAudioEngine() }
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw CaptureError.noInputDevice }
        let inSampleRate = format.sampleRate
        lock.lock()
        resampler = Resampler(inputSampleRate: inSampleRate)
        lock.unlock()

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.process(buffer: buffer, inSampleRate: inSampleRate)
        }
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.restart(reason: L10n.t("Audio-Konfiguration geändert (Mikrofonwechsel)"))
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            if let o = configObserver { NotificationCenter.default.removeObserver(o) }
            configObserver = nil
            lock.lock()
            resampler = nil
            lock.unlock()
            throw CaptureError.engineStart(error.localizedDescription)
        }
        self.engine = engine
    }

    private func stopEngine() {
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        configObserver = nil
        if let e = engine {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
        }
        engine = nil
        lock.lock()
        resampler = nil
        lock.unlock()
    }

    private func restart(reason: String) {
        guard engine != nil else { return }   // nur bei laufender Aufnahme
        restarts += 1
        if restarts > AudioCapture.maxRestarts {
            onFailure?(L10n.f("Mikrofon nach %d Neustarts weiter ohne Signal (%@)", AudioCapture.maxRestarts, reason))
            return
        }
        stopEngine()
        lock.lock()
        resampleAccum = 0
        lastBufferTime = CACurrentMediaTime()   // Schonfrist für den Watchdog
        lock.unlock()
        do {
            try startEngine()
        } catch {
            onFailure?("\(error)")
        }
    }

    private func watchdogTick() {
        guard engine != nil else { return }
        let now = CACurrentMediaTime()
        lock.lock()
        let last = lastBufferTime
        lock.unlock()
        let reference = last > 0 ? last : startRequested
        if now - reference > 1.8 {
            restart(reason: L10n.t("seit 1,8 s keine Audiodaten"))
        }
    }

    // Audio-Thread
    private func process(buffer: AVAudioPCMBuffer, inSampleRate: Double) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let frameLength = Int(buffer.frameLength)
        if frameLength == 0 { return }
        // Ungültige Samples (NaN/Inf, z. B. bei Treiber-Aussetzern) würden RMS und alle fortgeschriebenen Hüllkurven
        // dauerhaft vergiften. Dann wird nur dieser Puffer bereinigt (ungültig -> 0); gültige Puffer bleiben unkopiert.
        var bad = false
        for i in 0..<frameLength where !channelData[i].isFinite { bad = true; break }
        if bad {
            let cleaned = (0..<frameLength).map { channelData[$0].isFinite ? channelData[$0] : 0 }
            cleaned.withUnsafeBufferPointer { analyze($0.baseAddress!, frameLength: frameLength, inSampleRate: inSampleRate) }
        } else {
            analyze(UnsafePointer(channelData), frameLength: frameLength, inSampleRate: inSampleRate)
        }
    }

    private func analyze(_ channelData: UnsafePointer<Float>, frameLength: Int, inSampleRate: Double) {
        let now = CACurrentMediaTime()

        var rms: Float = 0.0
        vDSP_rmsqv(channelData, 1, &rms, vDSP_Length(frameLength))

        var diffSum: Float = 0.0
        if frameLength > 1 {
            for i in 1..<frameLength {
                diffSum += abs(channelData[i] - channelData[i - 1])
            }
        }
        let hfRatio = diffSum / (Float(frameLength) * max(rms, 0.0001))
        let gated = max(0.0, rms - 0.003)
        // LAB: leises Sprechen knapp über dem Noise-Gate sichtbar machen. Zur Original-Kennlinie kommt ein weicher Zuschlag,
        // der erst ab RMS 0,0035 einsetzt (bis 0,006 voll), ab 0,022 wieder ausläuft und ab 0,040 null ist. Stille und
        // Grundrauschen bis 0,0035 bleiben exakt wie bisher (bis 0,003 strikt 0), normales und lautes Sprechen unverändert.
        let quietBoost = AudioCapture.quietBoost * AudioCapture.smooth(0.0035, 0.006, rms) * (1 - AudioCapture.smooth(0.022, 0.040, rms))
        let norm = min(1.0, powf(gated * 24.0, 0.70) + quietBoost)
        let tilt = min(1.0, max(-1.0, (hfRatio - 0.35) * 1.8))

        // Tiefpassgefiltertes Resampling auf 16 kHz mono Int16 via AVAudioConverter (Fallback: nächster Nachbar).
        let ratio = inSampleRate / 16000.0
        var outChunk: [Int16] = []

        lock.lock()
        let isFirst = firstBufferLatencyMs == nil
        if isFirst { firstBufferLatencyMs = (now - startRequested) * 1000 }
        lastBufferTime = now
        fastEnv = fastEnv * 0.45 + norm * 0.55
        slowEnv = slowEnv * 0.82 + norm * 0.18
        pitchTilt = pitchTilt * 0.7 + tilt * 0.3
        updateExpression(rms: rms, hfRatio: hfRatio, dt: Float(Double(frameLength) / inSampleRate))
        // Letzte Sicherung: ein nicht endlicher Zustand darf nie stehen bleiben.
        if !(fastEnv.isFinite && slowEnv.isFinite && pitchTilt.isFinite) { fastEnv = 0; slowEnv = 0; pitchTilt = 0 }
        if rms > maxRMS { maxRMS = rms }
        if let converted = resampler?.process(samples: channelData, frameCount: frameLength) {
            outChunk = converted
        } else {
            outChunk.reserveCapacity(Int(Double(frameLength) / ratio) + 4)
            var pos = resampleAccum
            while Int(pos) < frameLength {
                let clamped = max(-1.0, min(1.0, channelData[Int(pos)]))
                outChunk.append(Int16(clamped * 32767.0))
                pos += ratio
            }
            resampleAccum = pos - Double(frameLength)
        }
        samples.append(contentsOf: outChunk)
        // Schrei-Zeitachse: Zustand nach diesem Puffer gilt für sein Ende auf der 16-kHz-Achse.
        let tEnd = Double(samples.count) / 16000.0
        if angerEnv >= AudioCapture.shoutTimelineLevel {
            if shoutOpenSince == nil { shoutOpenSince = tEnd }
        } else if let since = shoutOpenSince {
            shoutClosed.append(since...max(since, tEnd))
            shoutOpenSince = nil
        }
        lock.unlock()
        if isFirst {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.engine != nil else { return }
                self.onFirstBuffer?()
            }
        }
    }

    /// Schrei-Fenster bis jetzt (ein offenes Fenster endet am aktuellen Ende der Aufnahme). Nur unter `lock` aufrufen.
    private func currentShoutIntervals() -> [ClosedRange<Double>] {
        var out = shoutClosed
        if let since = shoutOpenSince { out.append(since...max(since, Double(samples.count) / 16000.0)) }
        return out
    }

    /// Schrei-Fenster einer vorhandenen 16-kHz-Aufnahme: läuft in 1024er-Puffern durch dieselbe Verarbeitung wie das
    /// Mikrofon (ohne Engine, ohne Gerät). Für `--transkribiere` und Prüfwerkzeuge.
    static func shoutIntervals(samples16k: [Int16]) -> [ClosedRange<Double>] {
        let cap = AudioCapture()
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false) else { return [] }
        var i = 0
        while i < samples16k.count {
            let n = min(1024, samples16k.count - i)
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)), let ch = buf.floatChannelData?[0] else { return [] }
            buf.frameLength = AVAudioFrameCount(n)
            for k in 0..<n { ch[k] = Float(samples16k[i + k]) / 32767.0 }
            cap.processForTest(buf)
            i += n
        }
        cap.lock.lock(); defer { cap.lock.unlock() }
        return cap.currentShoutIntervals()
    }

    /// 16-bit-PCM-Mono-WAV lesen (Datenblock suchen; nur für `--transkribiere` und Prüfwerkzeuge).
    static func readWAV16(_ url: URL) -> [Int16]? {
        guard let d = try? Data(contentsOf: url), d.count > 44 else { return nil }
        var pos = 12
        while pos + 8 <= d.count {
            let id = String(data: d[pos..<pos + 4], encoding: .ascii) ?? ""
            let size = Int(d[pos + 4]) | Int(d[pos + 5]) << 8 | Int(d[pos + 6]) << 16 | Int(d[pos + 7]) << 24
            if id == "data" {
                let end = min(d.count, pos + 8 + size)
                return stride(from: pos + 8, to: end - 1, by: 2).map { Int16(bitPattern: UInt16(d[$0]) | UInt16(d[$0 + 1]) << 8) }
            }
            pos += 8 + size + (size & 1)
        }
        return nil
    }

    /// Nur für Prüfwerkzeuge (`tools/ausdruckcheck`): einen Puffer so verarbeiten, als käme er vom Mikrofon.
    /// Startet keine Engine und fasst kein Gerät an.
    func processForTest(_ buffer: AVAudioPCMBuffer) {
        process(buffer: buffer, inSampleRate: buffer.format.sampleRate)
    }

    // MARK: WAV

    /// 16-bit-PCM-WAV (mono) schreiben – wie `writeWAV` im Original.
    static func writeWAV(samples: [Int16], sampleRate: UInt32, to url: URL) -> Bool {
        do {
            try wavData(samples: samples, sampleRate: sampleRate).write(to: url)
            return true
        } catch {
            NSLog("Superbubble: WAV schreiben fehlgeschlagen: \(error)")
            return false
        }
    }

    static func wavData(samples: [Int16], sampleRate: UInt32) -> Data {
        let dataSize = UInt32(samples.count) * 2
        var header = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value) { header.append(contentsOf: $0) } }
        header.append("RIFF".data(using: .ascii)!)
        append((36 + dataSize).littleEndian)
        header.append("WAVE".data(using: .ascii)!)
        header.append("fmt ".data(using: .ascii)!)
        append(UInt32(16).littleEndian)
        append(UInt16(1).littleEndian)
        append(UInt16(1).littleEndian)
        append(sampleRate.littleEndian)
        append((sampleRate * 2).littleEndian)
        append(UInt16(2).littleEndian)
        append(UInt16(16).littleEndian)
        header.append("data".data(using: .ascii)!)
        append(dataSize.littleEndian)
        var fileData = header
        samples.withUnsafeBufferPointer { ptr in
            fileData.append(UnsafeBufferPointer(start: UnsafeRawPointer(ptr.baseAddress)?.assumingMemoryBound(to: UInt8.self), count: Int(dataSize)))
        }
        return fileData
    }
}
