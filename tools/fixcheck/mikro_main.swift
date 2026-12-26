import Cocoa
import AVFoundation
import CoreAudio

// Prüft die Mikrofon-Erkennung an unverändertem App-Code (AudioCapture, DictationController):
//   A. Prüfung vor dem Start als reine Funktion (Deckel, Geräteliste, Standard-Eingang, Stummschaltung)
//   B. Überwachung auf totes Signal in AudioCapture (digitale Stille am Stück, eine Meldung je Stillephase, veraltete
//      Meldungen verworfen, Entwarnung bei wiederkehrendem Signal)
//   C. Diktier-Controller: blockierter Start, Berechtigung hat Vorrang, Ersatz-Mikrofon, Startfehler, einzelne
//      Modifikatortaste (Tastenkürzel wie ⌘C bleibt still, Kurztipp und Halten warnen)
//   D. Diktier-Controller: digitale Stille während der Aufnahme (Gerät nutzbar: weiter aufnehmen, vorläufige Warnung,
//      Entwarnung; Ausfall bestätigt: Abbruch mit Rettung) und beim Stopp
//   E. Diktier-Controller: Abbruch mitten im Diktat (Mikrofon weg) mit und ohne Sprache, gescheiterte Rettung
//   F. Texte und lesende Abfragen am echten System
// Es wird kein Mikrofon geöffnet (der Audiostart ist durch `startOverrideForTest` ersetzt, Puffer kommen über
// `processForTest`), kein Ton gespielt (gesperrter Controller, gezählter Startton), keine Engine gestartet (das VAD-Modell
// fehlt absichtlich, der Start endet davor) und nur in eine eigene Zwischenablage geschrieben. Abschnitt F fragt am echten
// System ausschließlich Eigenschaften ab (Geräteliste, Standard-Eingang, Deckel).
// Aufruf: mikrocheck <arbeitsordner> <Resources>
let arguments = CommandLine.arguments
guard arguments.count == 3 else { print("Aufruf: mikrocheck <arbeitsordner> <Resources>"); exit(64) }
let root = URL(fileURLWithPath: arguments[1]).appendingPathComponent("mikro-" + UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
L10n.resourcesRootOverride = URL(fileURLWithPath: arguments[2], isDirectory: true)
L10n.select(.de)
PasteService.testOnlyTargetBundleID = "pruefung.kein-ziel"   // es gibt in dieser Prüfung nie ein Einfügeziel

var checks = 0, failures = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    checks += 1
    if !ok { failures += 1 }
    print("[\(ok ? "OK" : "FEHL")] \(label)\(detail.isEmpty ? "" : " | \(detail)")")
}
func spin(_ seconds: Double) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
}
@discardableResult
func wait(_ seconds: Double, until condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    return condition()
}

// MARK: Testsignale (48 kHz mono, Puffer wie der Mikrofon-Tap)

let sampleRate = 48000.0
let chunk = Int(AudioCapture.tapBufferSize(for: sampleRate))
let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!

enum Signal { case zero, roomNoise, speech }

/// Fortlaufender Erzeuger, damit aufeinanderfolgende Abschnitte phasenrichtig und reproduzierbar bleiben.
final class Generator {
    private var index = 0
    private var seed: UInt64 = 0x9E3779B97F4A7C15
    private func uniform() -> Float {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Float(seed >> 40) / Float(1 << 24) * 2 - 1
    }
    func sample(_ signal: Signal) -> Float {
        defer { index += 1 }
        switch signal {
        case .zero: return 0
        // Gleichverteiltes Rauschen mit RMS 3e-4 (leiser Raum am eingebauten Mikrofon): Amplitude = RMS · √3.
        case .roomNoise: return uniform() * 3e-4 * Float(3.0).squareRoot()
        // Stimmähnlich: 180 Hz mit zwei Obertönen, im Silbentakt (4 Hz) moduliert, Spitze 0,08 (normales Sprechen).
        case .speech:
            let t = Double(index) / sampleRate
            let voice = sin(2 * .pi * 180 * t) + 0.5 * sin(2 * .pi * 360 * t) + 0.25 * sin(2 * .pi * 540 * t)
            let syllable = 0.55 + 0.45 * sin(2 * .pi * 4 * t)
            return Float(0.08 / 1.75 * voice * syllable)
        }
    }
}

/// Speist `seconds` Audio in Tap-Puffern ein, als käme es vom Mikrofon.
func feed(_ audio: AudioCapture, _ signal: Signal, seconds: Double, generator: Generator = Generator()) {
    var remaining = Int((seconds * sampleRate).rounded())
    while remaining > 0 {
        let n = min(chunk, remaining)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buffer.frameLength = AVAudioFrameCount(n)
        let data = buffer.floatChannelData![0]
        for i in 0..<n { data[i] = generator.sample(signal) }
        audio.processForTest(buffer)
        remaining -= n
    }
}

do {
    let g = Generator()
    let noise = (0..<48000).map { _ in g.sample(.roomNoise) }
    let rms = (noise.reduce(Float(0)) { $0 + $1 * $1 } / Float(noise.count)).squareRoot()
    check("Testsignal Raumrauschen: RMS um 3e-4, mehr als das Hundertfache der Totsignal-Schwelle",
          (2.5e-4...3.5e-4).contains(rms) && rms > 100 * AudioCapture.deadSignalRMSThreshold, String(format: "RMS %.2e", rms))
    check("Schwellen wie festgelegt: 1e-6 RMS, 1,5 s am Stück",
          AudioCapture.deadSignalRMSThreshold == 1e-6 && AudioCapture.deadSignalHoldSeconds == 1.5)
}

// MARK: A. Prüfung vor dem Start (reine Funktion)
print("== A. Prüfung vor dem Start (reine Funktion) ==")

func facts(_ id: AudioDeviceID, _ uid: String, _ name: String, channels: Int = 1, alive: Bool = true, muted: Bool? = false,
           builtIn: Bool = false) -> InputDeviceFacts {
    InputDeviceFacts(id: id, uid: uid, name: name, inputChannels: channels, alive: alive, inputMuted: muted, builtIn: builtIn)
}
let builtIn = facts(92, "BuiltInMicrophoneDevice", "MacBook Pro-Mikrofon", builtIn: true)
let usb = facts(40, "usb-1", "USB-Mikrofon")
let second = facts(41, "usb-2", "Studio-Mikrofon")
func preflight(_ uid: String, _ devices: [InputDeviceFacts], standard: AudioDeviceID?, lid: Bool?) -> MicrophonePreflight {
    MicrophoneDevice.preflight(selectedUID: uid, devices: devices, defaultInputID: standard, lidClosed: lid)
}
let matrix: [(String, MicrophonePreflight, MicrophonePreflight)] = [
    ("1 leere Geräteliste", preflight("", [], standard: nil, lid: false), .blocked(.noDevice)),
    ("2 Standard-Eingang unbekannt", preflight("", [usb], standard: nil, lid: false), .blocked(.noDevice)),
    ("3 Gerät mit 0 Eingangs-Kanälen", preflight("", [facts(40, "usb-1", "USB-Mikrofon", channels: 0)], standard: 40, lid: false), .blocked(.noDevice)),
    ("4 Gerät lebt nicht", preflight("", [facts(40, "usb-1", "USB-Mikrofon", alive: false)], standard: 40, lid: false), .blocked(.noDevice)),
    ("5 eingebautes Mikrofon, Deckel zu", preflight("", [builtIn], standard: 92, lid: true), .blocked(.lidClosed)),
    ("6 Deckel zu, kein Gerät in der Liste", preflight("", [], standard: nil, lid: true), .blocked(.lidClosed)),
    ("7 eingebautes Mikrofon, Deckel offen", preflight("", [builtIn], standard: 92, lid: false), .ok(fallbackFrom: nil)),
    ("8 Mac ohne Deckel (Zustand unbekannt)", preflight("", [builtIn], standard: 92, lid: nil), .ok(fallbackFrom: nil)),
    ("9 Zielgerät stumm geschaltet", preflight("", [facts(40, "usb-1", "USB-Mikrofon", muted: true)], standard: 40, lid: false), .blocked(.muted("USB-Mikrofon"))),
    ("10 Stummschaltung nicht abfragbar", preflight("", [facts(40, "usb-1", "USB-Mikrofon", muted: nil)], standard: 40, lid: false), .ok(fallbackFrom: nil)),
    ("11 Wunschgerät fehlt, Standard nutzbar", preflight("weg", [usb], standard: 40, lid: false), .ok(fallbackFrom: "Mikrofon")),
    ("11b Wunschgerät fehlt, gemerkter Name bekannt",
     MicrophoneDevice.preflight(selectedUID: "weg", devices: [usb], defaultInputID: 40, lidClosed: false, selectedName: "Reise-Mikrofon"),
     .ok(fallbackFrom: "Reise-Mikrofon")),
    ("12 Wunschgerät fehlt, kein Standard", preflight("weg", [], standard: nil, lid: false), .blocked(.noDevice)),
    ("13 USB-Mikrofon, Deckel zu", preflight("", [builtIn, usb], standard: 40, lid: true), .ok(fallbackFrom: nil)),
    // Ergänzende Fälle zu den sechs Regeln
    ("Regel 2: gewähltes Gerät hat Vorrang vor dem Standard", preflight("usb-2", [usb, second], standard: 40, lid: false), .ok(fallbackFrom: nil)),
    ("Regel 2: gewähltes Gerät lebt nicht, Standard übernimmt mit Namen",
     preflight("usb-2", [usb, facts(41, "usb-2", "Studio-Mikrofon", alive: false)], standard: 40, lid: false), .ok(fallbackFrom: "Studio-Mikrofon")),
    ("Regel 2: gewähltes Gerät nicht nutzbar und zugleich Standard", preflight("usb-1", [facts(40, "usb-1", "USB-Mikrofon", channels: 0)], standard: 40, lid: false),
     .blocked(.noDevice)),
    ("Regel 3: Wunschgerät fehlt, Deckel zu, kein Standard", preflight("weg", [], standard: nil, lid: true), .blocked(.lidClosed)),
    ("Regel 4: eingebautes Mikrofon fest gewählt, Deckel zu, kein anderes Gerät", preflight("BuiltInMicrophoneDevice", [builtIn], standard: 92, lid: true),
     .blocked(.lidClosed)),
    ("Regel 4 Ausnahme: eingebautes Mikrofon fest gewählt, Deckel zu, Standard ist das USB-Mikrofon",
     preflight("BuiltInMicrophoneDevice", [builtIn, usb], standard: 40, lid: true), .ok(fallbackFrom: "MacBook Pro-Mikrofon")),
    ("Regel 4: Wunschgerät fehlt, Standard ist das eingebaute Mikrofon, Deckel zu", preflight("weg", [builtIn], standard: 92, lid: true), .blocked(.lidClosed)),
    ("Regel 4: gewähltes USB-Mikrofon bleibt Ziel, auch wenn der Standard eingebaut und der Deckel zu ist",
     preflight("usb-1", [builtIn, usb], standard: 92, lid: true), .ok(fallbackFrom: nil)),
    ("Regel 5: gewähltes Gerät stumm, obwohl ein anderes der Standard ist",
     preflight("usb-2", [usb, facts(41, "usb-2", "Studio-Mikrofon", muted: true)], standard: 40, lid: false), .blocked(.muted("Studio-Mikrofon"))),
    ("Regel 5 nach der Ausnahme: Ersatzgerät stumm",
     preflight("BuiltInMicrophoneDevice", [builtIn, facts(40, "usb-1", "USB-Mikrofon", muted: true)], standard: 40, lid: true), .blocked(.muted("USB-Mikrofon"))),
    ("Regel 4 vor Regel 5: eingebaut, Deckel zu und stumm meldet den Deckel",
     preflight("", [facts(92, "BuiltInMicrophoneDevice", "MacBook Pro-Mikrofon", muted: true, builtIn: true)], standard: 92, lid: true), .blocked(.lidClosed))
]
for (label, got, expected) in matrix { check("Vorab-Prüfung \(label) → \(expected)", got == expected, got == expected ? "" : "erhalten \(got)") }

do {
    let mic = MicrophoneDevice(id: 92, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro-Mikrofon")
    var reads = 0, binds = 0
    let bypass = MicrophoneDevice.route(uid: mic.uid, preferSystemDefault: true, devices: { reads += 1; return [mic] }) { _ in binds += 1; return true }
    check("Ersatz beschlossen: das gewählte Gerät wird weder aufgelistet noch gebunden, der Systemstandard nimmt auf",
          bypass == .missing && reads == 0 && binds == 0)
    let normal = MicrophoneDevice.route(uid: mic.uid, devices: { reads += 1; return [mic] }) { _ in binds += 1; return true }
    check("Ohne Ersatz bindet die Aufnahme wie bisher das gewählte Gerät", normal == .selected && reads == 1 && binds == 1)
    check("Kein gewähltes Gerät: Systemstandard, unabhängig vom Ersatz-Schalter",
          MicrophoneDevice.route(uid: "", preferSystemDefault: true, devices: { [mic] }) { _ in true } == .system)
}

// MARK: B. Überwachung auf totes Signal (AudioCapture)
print("== B. Überwachung auf totes Signal (AudioCapture) ==")

/// Eine Aufnahme ohne Engine: Start über die Testnaht, Meldungen gesammelt.
func capture() -> (audio: AudioCapture, reports: () -> [Bool], starts: () -> Int, recoveries: () -> Int) {
    let audio = AudioCapture()
    var reports: [Bool] = [], starts = 0, recoveries = 0
    audio.onSilentInput = { reports.append($0) }
    audio.onSignalRecovered = { recoveries += 1 }
    audio.startOverrideForTest = { starts += 1 }
    return (audio, { reports }, { starts }, { recoveries })
}
do {
    let c = capture()
    try c.audio.start()
    check("Testnaht: start() öffnet keine Engine und keinen Wächter, die Attrappe läuft genau einmal",
          c.starts() == 1 && !c.audio.isRunning && !c.audio.watchdogActive)
    feed(c.audio, .zero, seconds: 1.4); spin(0.05)
    check("1,4 s digitale Stille: noch keine Meldung", c.reports().isEmpty)
    feed(c.audio, .zero, seconds: 0.2); spin(0.05)
    check("1,6 s digitale Stille am Stück: genau eine Meldung, davor kein Signal", c.reports() == [false], "\(c.reports())")
    feed(c.audio, .zero, seconds: 3.0); spin(0.05)
    check("Weitere 3 s Stille: es bleibt bei der einen Meldung, keine Entwarnung", c.reports() == [false] && c.recoveries() == 0, "\(c.reports())")
    let result = c.audio.stop()
    check("Ergebnis der toten Aufnahme: Samples vorhanden, höchster Pegel 0", result.samples16k.count > 16000 * 4 && result.maxRMS == 0,
          "\(result.samples16k.count) Samples, maxRMS \(result.maxRMS)")
}
do {
    let c = capture()
    try c.audio.start()
    feed(c.audio, .roomNoise, seconds: 1.6); spin(0.05)
    check("1,6 s Raumrauschen (RMS 3e-4): keine Meldung", c.reports().isEmpty, "\(c.reports())")
    let result = c.audio.stop()
    check("Raumrauschen liegt weit über der Schwelle", result.maxRMS > 100 * AudioCapture.deadSignalRMSThreshold, "maxRMS \(result.maxRMS)")
}
do {
    let c = capture(), g = Generator()
    try c.audio.start()
    feed(c.audio, .speech, seconds: 0.6, generator: g)
    feed(c.audio, .zero, seconds: 1.6, generator: g); spin(0.05)
    check("Erst Sprache, dann 1,6 s digitale Stille: eine Meldung, davor gab es ein Signal", c.reports() == [true], "\(c.reports())")
    _ = c.audio.stop()
}
do {
    let c = capture(), g = Generator()
    try c.audio.start()
    feed(c.audio, .zero, seconds: 1.0, generator: g)
    feed(c.audio, .roomNoise, seconds: Double(chunk) / sampleRate, generator: g)
    feed(c.audio, .zero, seconds: 1.0, generator: g); spin(0.05)
    check("Stille mit einem einzigen Rausch-Puffer dazwischen (1,0 s + 1,0 s): keine Meldung, es zählt nur Stille am Stück", c.reports().isEmpty, "\(c.reports())")
    feed(c.audio, .zero, seconds: 0.6, generator: g); spin(0.05)
    check("Nach weiteren 0,6 s Stille (1,6 s am Stück): Meldung, davor gab es ein Signal", c.reports() == [true], "\(c.reports())")
    _ = c.audio.stop()
}
do {
    let c = capture()
    try c.audio.start()
    feed(c.audio, .zero, seconds: 1.6)
    _ = c.audio.stop()
    spin(0.05)
    check("Aufnahme vor der Zustellung beendet: die verspätete Meldung wird verworfen", c.reports().isEmpty, "\(c.reports())")
    try c.audio.start()
    feed(c.audio, .zero, seconds: 1.0)
    try c.audio.start()
    feed(c.audio, .zero, seconds: 1.0); spin(0.05)
    check("Neustart setzt die Zählung zurück (1,0 s vor und 1,0 s nach start()): keine Meldung", c.reports().isEmpty, "\(c.reports())")
    feed(c.audio, .zero, seconds: 0.6); spin(0.05)
    check("Die neue Aufnahme meldet nach ihren eigenen 1,6 s wieder genau einmal", c.reports() == [false], "\(c.reports())")
    _ = c.audio.stop()
}
do {
    // Veraltete Meldung: die Stille ist erkannt, aber vor der Zustellung auf dem Main-Thread kommt wieder ein Signal.
    let c = capture(), g = Generator()
    try c.audio.start()
    feed(c.audio, .zero, seconds: 1.6, generator: g)        // Meldung wartet auf den Main-Thread
    feed(c.audio, .speech, seconds: 0.3, generator: g)      // Signal ist zurück, bevor sie zugestellt wird
    spin(0.05)
    check("Signal kehrt vor der Zustellung zurück: die veraltete Stillemeldung wird verworfen, keine Entwarnung ohne Meldung",
          c.reports().isEmpty && c.recoveries() == 0 && c.audio.staleSilentReports == 1,
          "Meldungen \(c.reports()), Entwarnungen \(c.recoveries()), verworfen \(c.audio.staleSilentReports)")
    feed(c.audio, .zero, seconds: 1.6, generator: g); spin(0.05)
    check("Danach wird eine neue Stillephase wieder gemeldet (davor gab es ein Signal)", c.reports() == [true], "\(c.reports())")
    _ = c.audio.stop()
}
do {
    // Zugestellte Meldung, dann wieder Signal: genau eine Entwarnung, die nächste Stillephase meldet erneut.
    let c = capture(), g = Generator()
    try c.audio.start()
    feed(c.audio, .zero, seconds: 1.6, generator: g); spin(0.05)
    check("Stille zugestellt: eine Meldung, noch keine Entwarnung", c.reports() == [false] && c.recoveries() == 0)
    feed(c.audio, .speech, seconds: 0.1, generator: g); spin(0.05)
    check("Erster Puffer mit Signal nach gemeldeter Stille: genau eine Entwarnung", c.recoveries() == 1, "\(c.recoveries())")
    feed(c.audio, .speech, seconds: 1.0, generator: g); spin(0.05)
    check("Weiteres Signal: es bleibt bei der einen Entwarnung", c.recoveries() == 1 && c.reports() == [false], "\(c.recoveries())")
    feed(c.audio, .zero, seconds: 1.6, generator: g); spin(0.05)
    feed(c.audio, .roomNoise, seconds: 0.1, generator: g); spin(0.05)
    check("Zweite Stillephase: zweite Meldung (davor Signal) und zweite Entwarnung, nichts als veraltet verworfen",
          c.reports() == [false, true] && c.recoveries() == 2 && c.audio.staleSilentReports == 0, "\(c.reports()), \(c.recoveries())")
    feed(c.audio, .zero, seconds: 1.6, generator: g)
    _ = c.audio.stop()
    feed(c.audio, .speech, seconds: 0.1, generator: g); spin(0.05)
    check("Nach dem Stopp kommt weder eine Meldung noch eine Entwarnung an", c.reports() == [false, true] && c.recoveries() == 2)
}
do {
    let c = capture()
    c.audio.startOverrideForTest = { throw AudioCapture.CaptureError.noInputDevice }
    var thrown: Error?
    do { try c.audio.start() } catch { thrown = error }
    check("Testnaht reicht Startfehler durch", { if case AudioCapture.CaptureError.noInputDevice? = thrown { return true }; return false }())
}

// MARK: Diktier-Controller ohne Mikrofon, Ton und Engine

final class Output: MediaOutput {
    var muted: UInt32 = 0
    var calls: [String] = []
    func defaultDevice() -> AudioDeviceID? { calls.append("device"); return 10 }
    func mute(_ device: AudioDeviceID) -> UInt32? { muted }
    func volume(_ device: AudioDeviceID) -> Float32? { 0.5 }
    func setMute(_ value: UInt32, device: AudioDeviceID) -> Bool { calls.append("mute \(value)"); muted = value; return true }
    func setVolume(_ value: Float32, device: AudioDeviceID) -> Bool { calls.append("volume \(value)"); return true }
}

/// Ein Controller mit eigenem Datenordner, eigener Zwischenablage, gezähltem Startton, Medien-Attrappe und ersetztem
/// Audiostart. `restricted`: kein Ton, kein Einfügeziel. Die Engine startet nie (VAD-Modell fehlt absichtlich).
final class Rig {
    let dir: URL
    let out = Output()
    let history: HistoryStore
    let board = NSPasteboard.withUniqueName()
    var preflight = MicrophonePreflight.ok(fallbackFrom: nil)
    var authorization = AVAuthorizationStatus.authorized
    var startError: Error?
    var preflightCalls = 0, startTones = 0, audioStarts = 0, needsSetup = 0
    var warnings: [(problem: MicrophoneProblem, saved: Bool, state: DictationController.State)] = []
    /// Entwarnungen nach einer vorläufigen Warnung (`onMicrophoneWarningResolved`).
    var resolved = 0
    /// `lastInfo` im Moment der jeweiligen Warnung (bei einer Rettung die Zusage, dass Gesprochenes eingefügt wird).
    var infoAtWarning: [String?] = []
    var fallbacks: [String] = []
    var outcomes: [DictationController.Outcome] = []
    var states: [DictationController.State] = []
    private(set) var ctrl: DictationController!

    var events: [String] = []

    // Bestehende Prüfungen werten den Stopp synchron aus. Nachlauf separat mit laufender Main Queue prüfen.
    init(_ name: String, stopTailDelay: TimeInterval = 0) {
        dir = root.appendingPathComponent(name, isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = dir.appendingPathComponent("attrappe.bin")
        try! Data("kein echtes Modell".utf8).write(to: model)
        let models = ModelStore(labSupportDir: dir, devOverridePath: model.path, defaults: MemoryDefaults())
        history = HistoryStore(supportDir: dir)
        board.clearContents(); board.setString("Nutzer-Inhalt", forType: .string)
        let whisper = WhisperService(modelPathProvider: { models.usablePath }, engineOverride: "/usr/bin/true", port: 18989,
                                     vadModelOverride: dir.appendingPathComponent("kein-vad.bin").path, signalOrphan: { _, _ in -1 })
        ctrl = DictationController(whisper: whisper, models: models, history: history, restricted: true,
                                   media: MediaDucking(restricted: false, backend: out), pasteboard: board, mediaDuckDelay: 0,
                                   playStartSound: { [unowned self] in self.startTones += 1; return true },
                                   microphonePreflight: { [unowned self] in self.preflightCalls += 1; return self.preflight },
                                   microphoneAuthorization: { [unowned self] in self.authorization },
                                   stopTailDelay: stopTailDelay, playDoneSound: { [unowned self] in self.events.append("done") })
        ctrl.audio.onStopForTest = { [unowned self] in self.events.append("stop") }
        ctrl.muteMediaEnabled = { true }
        ctrl.shoutUppercaseEnabled = { false }
        ctrl.audio.startOverrideForTest = { [unowned self] in
            self.audioStarts += 1
            if let error = self.startError { throw error }
        }
        ctrl.onMicrophoneWarning = { [unowned self] problem, saved in
            self.warnings.append((problem, saved, self.ctrl.state))
            self.infoAtWarning.append(self.ctrl.lastInfo)
        }
        ctrl.onMicrophoneWarningResolved = { [unowned self] in self.resolved += 1 }
        ctrl.onMicrophoneFallback = { [unowned self] in self.fallbacks.append($0) }
        ctrl.onNeedsSetup = { [unowned self] in self.needsSetup += 1 }
        ctrl.onOutcome = { [unowned self] in self.outcomes.append($0) }
        ctrl.onChange = { [unowned self] in self.states.append(self.ctrl.state) }
    }

    /// Laufende Aufnahme herstellen: Start, erster Audiopuffer, dann 0,3 s echte Zeit (die Sprach-Prüfung verlangt
    /// mindestens 0,25 s Aufnahmedauer nach der Uhr). Danach ist die Medien-Stummschaltung aktiv.
    func goLive() {
        ctrl.recordingDidStart()
        ctrl.audio.prepareResamplerForTest(inputSampleRate: sampleRate)
        ctrl.audio.onFirstBuffer?()
        spin(0.3)
    }

    var recordings: [String] { (try? FileManager.default.contentsOfDirectory(atPath: history.recordingsDir.path)) ?? [] }
    /// Samples der einzigen gespeicherten Aufnahme (16 kHz), sonst leer.
    var savedPCM: [Int16] {
        guard recordings.count == 1 else { return [] }
        return AudioCapture.readWAV16(history.recordingsDir.appendingPathComponent(recordings[0])) ?? []
    }
    var warningList: String { warnings.map { "\($0.problem) gerettet=\($0.saved) Zustand=\($0.state.rawValue)" }.joined(separator: "; ") }
    func close() { ctrl.shutdown(); board.releaseGlobally() }
}

/// Exakte Dauer des Nutzsignals plus 250 ms digitale Endstille.
func hasEndSilence(_ pcm: [Int16], recordedSeconds: Double) -> Bool {
    pcm.count == Int((recordedSeconds * 16000).rounded()) + 4000 && pcm.suffix(4000).allSatisfy { $0 == 0 }
}

/// Höchster Betrag in einem Zeitfenster (Sekunden) einer 16-kHz-Aufnahme.
func peak(_ pcm: [Int16], _ from: Double, _ to: Double) -> Int {
    let a = max(0, Int(from * 16000)), b = min(pcm.count, Int(to * 16000))
    return a < b ? pcm[a..<b].map { abs(Int($0)) }.max() ?? 0 : 0
}

// MARK: C. Start: blockiert, Berechtigung, Ersatz, Startfehler
print("== C. Diktier-Controller: Start ==")

for problem in [MicrophoneProblem.lidClosed, .noDevice, .muted("USB-Mikrofon")] {
    let r = Rig("start-\(UUID().uuidString)")
    r.preflight = .blocked(problem)
    r.ctrl.toggleFromMenu()
    spin(0.05)
    check("Blockierter Start (\(problem)): Zustand bleibt Leerlauf, genau eine Warnung ohne Rettung",
          r.ctrl.state == .idle && r.warnings.count == 1 && r.warnings.first?.problem == problem && r.warnings.first?.saved == false
          && r.warnings.first?.state == .idle, r.warningList)
    check("Blockierter Start (\(problem)): Meldung gesetzt, kein Startton, kein Audiostart, Medien unberührt, keine Bubble-Reaktion",
          r.ctrl.lastError == problem.menuMessage() && r.startTones == 0 && r.audioStarts == 0 && r.out.calls.isEmpty && r.outcomes.isEmpty
          && r.needsSetup == 0 && !r.states.contains(.starting) && !r.states.contains(.recording), r.ctrl.lastError ?? "(nichts)")
    // Derselbe Weg über eine Diktier-Taste, die keine einzelne Modifikatortaste ist (F-Taste, Kombination): die Warnung
    // kommt sofort beim Drücken, Loslassen löst nichts weiter aus.
    r.ctrl.hotkeyPressed()
    let atPress = r.warnings.count
    r.ctrl.hotkeyReleased(heldSeconds: 1.2, chord: false)
    spin(0.5)
    check("Blockierter Start (\(problem)) über eine Taste ohne Kürzel-Mehrdeutigkeit: zweite Warnung sofort beim Drücken, weiter Leerlauf, weiter kein Ton und kein Audiostart",
          atPress == 2 && r.ctrl.state == .idle && r.warnings.count == 2 && r.warnings.last?.problem == problem && r.startTones == 0 && r.audioStarts == 0
          && r.out.calls.isEmpty && r.recordings.isEmpty && r.history.entries.isEmpty, r.warningList)
    r.close()
}

// Einzelne Modifikatortaste (Standard: ⌘ rechts): beim Drücken ist offen, ob ein Tastenkürzel wie ⌘C folgt. Ein blockierter
// Start warnt deshalb erst, wenn daraus kein Kürzel wird. Der Fehlerton hängt in der App 1:1 an dieser Warnung (siehe F).
for problem in [MicrophoneProblem.lidClosed, .noDevice] {
    func rig() -> Rig { let r = Rig("modifier-\(UUID().uuidString)"); r.preflight = .blocked(problem); return r }
    func quiet(_ r: Rig) -> Bool {
        r.warnings.isEmpty && r.ctrl.lastError == nil && r.ctrl.lastInfo == nil && r.ctrl.state == .idle && r.startTones == 0 && r.audioStarts == 0
            && r.out.calls.isEmpty && r.outcomes.isEmpty
    }
    func warnedOnce(_ r: Rig) -> Bool {
        r.warnings.count == 1 && r.warnings[0].problem == problem && r.warnings[0].saved == false && r.warnings[0].state == .idle
            && r.ctrl.lastError == problem.menuMessage() && r.ctrl.state == .idle && r.startTones == 0 && r.audioStarts == 0
    }
    do {
        let r = rig()
        r.ctrl.hotkeyPressed(modifierOnly: true)
        let atPress = quiet(r)
        r.ctrl.hotkeyChord()
        r.ctrl.hotkeyReleased(heldSeconds: 0.12, chord: true)
        spin(0.7)   // deutlich über die Halte-Schwelle hinaus: auch nachträglich kommt nichts
        check("Modifikatortaste, Mikrofon blockiert (\(problem)): Drücken → Kürzel (⌘C) → Loslassen: 0 Warnungen, kein Fehler im Menü, nichts gestartet",
              atPress && quiet(r) && r.preflightCalls == 1, "\(r.warningList) | Fehler \(r.ctrl.lastError ?? "(nichts)")")
        r.close()
    }
    do {
        let r = rig()
        r.ctrl.hotkeyPressed(modifierOnly: true)
        let atPress = quiet(r)
        r.ctrl.hotkeyReleased(heldSeconds: 0.10, chord: false)
        let atRelease = warnedOnce(r)
        spin(0.7)
        check("Modifikatortaste, Mikrofon blockiert (\(problem)): Kurztipp ohne Kürzel: genau 1 Warnung, sofort beim Loslassen, keine zweite danach",
              atPress && atRelease && warnedOnce(r), r.warningList)
        r.close()
    }
    do {
        let r = rig()
        let t0 = CACurrentMediaTime()
        r.ctrl.hotkeyPressed(modifierOnly: true)
        let atPress = quiet(r)
        spin(0.2)
        let early = quiet(r)
        wait(1.5) { !r.warnings.isEmpty }
        let delay = CACurrentMediaTime() - t0
        let afterHold = warnedOnce(r)
        r.ctrl.hotkeyReleased(heldSeconds: delay + 0.3, chord: false)
        spin(0.7)
        check("Modifikatortaste, Mikrofon blockiert (\(problem)): Halten ohne Kürzel: nach 0,2 s noch still, genau 1 Warnung ab der Schwelle (0,35 s), beim Loslassen keine zweite",
              atPress && early && afterHold && warnedOnce(r) && delay >= DictationController.chordWindow && delay < 0.9,
              String(format: "Warnung nach %.2f s | %@", delay, r.warningList))
        r.close()
    }
    do {
        let r = rig()
        r.ctrl.hotkeyPressed(modifierOnly: true)
        wait(1.5) { !r.warnings.isEmpty }
        r.ctrl.hotkeyChord()   // Taste erst nach der Schwelle: wie bei einer laufenden Aufnahme kein Kürzel mehr
        r.ctrl.hotkeyReleased(heldSeconds: 0.9, chord: true)
        spin(0.5)
        check("Modifikatortaste, Mikrofon blockiert (\(problem)): weitere Taste erst nach der Schwelle: es bleibt bei genau 1 Warnung", warnedOnce(r), r.warningList)
        r.close()
    }
    do {
        let r = rig()
        r.ctrl.toggleFromMenu()
        check("Menüstart, Mikrofon blockiert (\(problem)): sofort genau 1 Warnung, ohne Wartezeit", warnedOnce(r), r.warningList)
        r.close()
    }
    do {
        let r = rig()
        r.ctrl.hotkeyPressed(modifierOnly: true)
        r.ctrl.escapePressed()
        spin(0.7)
        let afterEscape = quiet(r)
        r.ctrl.hotkeyPressed(modifierOnly: true)
        r.ctrl.hotkeyPressAbsorbed()   // ⌥ rechts dient jetzt dem Umziehen der Figur: es folgt kein Loslassen
        spin(0.7)
        let afterAbsorb = quiet(r)
        r.ctrl.hotkeyPressed(modifierOnly: true)
        r.ctrl.toggleFromMenu()        // Menüstart, während die Warnung noch wartet: genau eine, nicht zwei
        spin(0.7)
        check("Modifikatortaste, Mikrofon blockiert (\(problem)): Esc und entzogener Druck bleiben still, ein Menüstart währenddessen warnt genau einmal",
              afterEscape && afterAbsorb && warnedOnce(r), r.warningList)
        r.close()
    }
    do {
        // ⌘C, danach ein echter Diktat-Versuch (Kurztipp): nur der zweite warnt.
        let r = rig()
        r.ctrl.hotkeyPressed(modifierOnly: true); r.ctrl.hotkeyChord(); r.ctrl.hotkeyReleased(heldSeconds: 0.15, chord: true)
        r.ctrl.hotkeyPressed(modifierOnly: true); r.ctrl.hotkeyReleased(heldSeconds: 0.08, chord: false)
        spin(0.7)
        check("Modifikatortaste, Mikrofon blockiert (\(problem)): erst ⌘C, dann Kurztipp: genau 1 Warnung (für den Kurztipp)", warnedOnce(r), r.warningList)
        r.close()
    }
    do {
        // Tipp → ⌘C: die Meldung des Tipps bleibt exakt erhalten, das verworfene Zurückstellen löscht sie nicht still.
        let r = rig()
        r.ctrl.hotkeyPressed(modifierOnly: true); r.ctrl.hotkeyReleased(heldSeconds: 0.08, chord: false)
        let before = r.ctrl.lastError
        r.ctrl.hotkeyPressed(modifierOnly: true); r.ctrl.hotkeyChord(); r.ctrl.hotkeyReleased(heldSeconds: 0.15, chord: true)
        spin(0.7)
        check("Modifikatortaste, Mikrofon blockiert (\(problem)): Tipp (Warnung), danach ⌘C: Fehlermeldung bleibt erhalten, keine zusätzliche Warnung",
              before == problem.menuMessage() && r.ctrl.lastError == before && r.warnings.count == 1 && r.ctrl.state == .idle,
              "\(r.warningList) | Fehler \(r.ctrl.lastError ?? "(nichts)")")
        r.close()
    }
}
do {
    // Dieselben Wege über den echten HotkeyMonitor, verdrahtet wie im AppDelegate (Ereignisse nur eingespeist, kein Tap).
    func wired(_ name: String) -> (Rig, HotkeyMonitor) {
        let r = Rig(name), hk = HotkeyMonitor(key: .rightCommand)
        r.preflight = .blocked(.lidClosed)
        hk.onPress = { [unowned r, unowned hk] in r.ctrl.hotkeyPressed(modifierOnly: hk.isModifierOnly) }
        hk.onRelease = { [unowned r] held, chord in r.ctrl.hotkeyReleased(heldSeconds: held, chord: chord) }
        hk.onChord = { [unowned r] in r.ctrl.hotkeyChord() }
        return (r, hk)
    }
    let rightCommand: UInt = 0x100000 | 0x10, t = CACurrentMediaTime()
    do {
        let (r, hk) = wired("monitor-kuerzel")
        hk.handle(isFlagsChanged: true, keyCode: 54, flagsRaw: rightCommand, isRepeat: false, now: t)          // ⌘ rechts drücken
        hk.handle(isFlagsChanged: false, keyCode: 8, flagsRaw: rightCommand, isRepeat: false, now: t + 0.12)   // C
        hk.handle(isFlagsChanged: true, keyCode: 54, flagsRaw: 0, isRepeat: false, now: t + 0.25)              // ⌘ rechts loslassen
        spin(0.7)
        check("HotkeyMonitor ⌘ rechts + C bei zugeklapptem MacBook: einzelne Modifikatortaste erkannt, 0 Warnungen, kein Fehler im Menü",
              hk.isModifierOnly && r.warnings.isEmpty && r.ctrl.lastError == nil && r.ctrl.hotkeyPressCount == 1, r.warningList)
        hk.handle(isFlagsChanged: true, keyCode: 54, flagsRaw: rightCommand, isRepeat: false, now: t + 2.0)
        hk.handle(isFlagsChanged: true, keyCode: 54, flagsRaw: 0, isRepeat: false, now: t + 2.1)
        check("HotkeyMonitor ⌘ rechts als Kurztipp: genau 1 Warnung beim Loslassen",
              r.warnings.count == 1 && r.warnings[0].problem == .lidClosed && r.ctrl.lastError == MicrophoneProblem.lidClosed.menuMessage(), r.warningList)
        hk.handle(isFlagsChanged: true, keyCode: 54, flagsRaw: rightCommand, isRepeat: false, now: t + 4.0)
        hk.handle(isFlagsChanged: true, keyCode: 56, flagsRaw: rightCommand | 0x20000, isRepeat: false, now: t + 4.1)   // ⇧ dazu: Kürzel
        hk.handle(isFlagsChanged: true, keyCode: 54, flagsRaw: 0x20000, isRepeat: false, now: t + 4.2)
        spin(0.7)
        check("HotkeyMonitor ⌘ rechts + weitere Modifikatortaste (⌘⇧…): bleibt still, es bleibt bei der einen Warnung", r.warnings.count == 1, r.warningList)
        r.close()
    }
    do {
        let (r, hk) = wired("monitor-eigene-taste")
        hk.custom = CustomShortcut(keyCode: 96, modifiers: 0)   // F5 als Diktier-Taste
        let pressed = hk.handleCustom(code: 96, flags: 0, down: true, repeated: false, now: t)
        check("HotkeyMonitor eigene Taste (F5): keine einzelne Modifikatortaste, die Warnung kommt sofort beim Drücken",
              pressed && !hk.isModifierOnly && r.warnings.count == 1 && r.warnings[0].problem == .lidClosed, r.warningList)
        _ = hk.handleCustom(code: 96, flags: 0, down: false, repeated: false, now: t + 0.1)
        spin(0.5)
        check("HotkeyMonitor eigene Taste (F5): Loslassen bringt keine zweite Warnung", r.warnings.count == 1, r.warningList)
        r.close()
    }
}
do {
    // Nutzbares Mikrofon: die einzelne Modifikatortaste verhält sich wie bisher (Start sofort, Kürzel bricht still ab).
    let r = Rig("modifier-ok")
    r.ctrl.hotkeyPressed(modifierOnly: true)
    let started = r.ctrl.state == .starting && r.audioStarts == 1
    r.ctrl.hotkeyChord()
    r.ctrl.hotkeyReleased(heldSeconds: 0.12, chord: true)
    spin(0.5)
    check("Modifikatortaste, Mikrofon nutzbar: Aufnahme startet sofort wie bisher, ein Kürzel bricht sie still ab, keine Warnung",
          started && r.ctrl.state == .idle && r.warnings.isEmpty && r.ctrl.lastInfo == nil, "\(r.warningList) | Fehler \(r.ctrl.lastError ?? "(nichts)")")
    // Startfehler „kein Eingabegerät“ (Prüfung sah noch ein Gerät): dieselbe Zurückstellung wie beim blockierten Start.
    r.startError = AudioCapture.CaptureError.noInputDevice
    let errorBeforeChord = r.ctrl.lastError   // Meldung des ersten Starts (VAD-Modell fehlt): ⌘C lässt sie jetzt stehen
    r.ctrl.hotkeyPressed(modifierOnly: true); r.ctrl.hotkeyChord(); r.ctrl.hotkeyReleased(heldSeconds: 0.12, chord: true)
    spin(0.5)
    let chordQuiet = r.warnings.isEmpty && r.ctrl.lastError == errorBeforeChord && r.ctrl.state == .idle
    r.ctrl.hotkeyPressed(modifierOnly: true); r.ctrl.hotkeyReleased(heldSeconds: 0.1, chord: false)
    check("Modifikatortaste, Audiostart meldet „kein Eingabegerät“: ⌘C bleibt still, der Kurztipp warnt genau einmal „kein Gerät“",
          chordQuiet && r.warnings.count == 1 && r.warnings[0].problem == .noDevice && r.ctrl.lastError == "Kein Mikrofon-Eingang verfügbar"
          && r.ctrl.state == .idle, "\(r.warningList) | chordQuiet \(chordQuiet) Fehler \(r.ctrl.lastError ?? "(nichts)")")
    r.close()
}
for status in [AVAuthorizationStatus.denied, .notDetermined, .restricted] {
    let r = Rig("recht-\(UUID().uuidString)")
    r.authorization = status
    r.preflight = .blocked(.lidClosed)
    r.ctrl.toggleFromMenu()
    check("Berechtigung fehlt (Status \(status.rawValue)) und Mikrofon blockiert: Einrichtung genau einmal, keine Mikrofon-Warnung, Prüfung nicht einmal gefragt",
          r.needsSetup == 1 && r.warnings.isEmpty && r.preflightCalls == 0 && r.ctrl.state == .idle && r.audioStarts == 0 && r.startTones == 0
          && (r.ctrl.lastError ?? "").contains("Mikrofon") && r.ctrl.lastError != MicrophoneProblem.lidClosed.menuMessage(), r.ctrl.lastError ?? "(nichts)")
    r.close()
}
do {
    let r = Rig("ersatz")
    r.preflight = .ok(fallbackFrom: "Studio-Mikrofon")
    r.ctrl.toggleFromMenu()
    check("Ersatz-Mikrofon: Aufnahme startet, Hinweis genau einmal mit dem Namen, keine Warnung, Systemstandard für diese Aufnahme vorgemerkt",
          r.ctrl.state == .starting && r.fallbacks == ["Studio-Mikrofon"] && r.warnings.isEmpty && r.audioStarts == 1 && r.preflightCalls == 1
          && r.ctrl.audio.preferSystemDefault, "Zustand \(r.ctrl.state.rawValue), Hinweise \(r.fallbacks)")
    check("Vor dem ersten Audiopuffer: kein Startton, keine Stummschaltung", r.startTones == 0 && r.out.calls.isEmpty)
    r.ctrl.audio.onFirstBuffer?()
    spin(0.05)
    check("Erster Audiopuffer: Aufnahme läuft, Startton genau einmal, Medien stumm", r.ctrl.state == .recording && r.startTones == 1 && r.out.muted == 1)
    r.ctrl.cancelRecording(silent: true)
    check("Abbruch: Leerlauf, Medien wieder an", r.ctrl.state == .idle && r.out.muted == 0)
    r.preflight = .ok(fallbackFrom: nil)
    r.ctrl.toggleFromMenu()
    check("Nächster Start ohne Ersatz: kein weiterer Hinweis, gewähltes Mikrofon gilt wieder",
          r.ctrl.state == .starting && r.fallbacks == ["Studio-Mikrofon"] && r.audioStarts == 2 && !r.ctrl.audio.preferSystemDefault)
    r.ctrl.cancelRecording(silent: true)
    r.close()
}
do {
    let r = Rig("startfehler")
    r.startError = AudioCapture.CaptureError.noInputDevice
    r.ctrl.toggleFromMenu()
    check("Audiostart meldet „kein Eingabegerät“: Leerlauf, bisherige Meldung bleibt, dazu genau eine Warnung „kein Gerät“, kein Startton",
          r.ctrl.state == .idle && r.ctrl.lastError == "Kein Mikrofon-Eingang verfügbar" && r.audioStarts == 1 && r.startTones == 0
          && r.warnings.count == 1 && r.warnings.first?.problem == .noDevice && r.warnings.first?.saved == false, r.warningList)
    r.startError = AudioCapture.CaptureError.engineStart("Prüfung")
    r.ctrl.toggleFromMenu()
    check("Anderer Startfehler (Engine): Meldung wie bisher, keine zusätzliche Mikrofon-Warnung",
          r.ctrl.state == .idle && r.ctrl.lastError == "Audio-Engine startet nicht: Prüfung" && r.warnings.count == 1, r.ctrl.lastError ?? "(nichts)")
    r.close()
}
do {
    // Ohne Testnaht bleibt ein gesperrter Controller gesperrt: kein Start, keine Prüfung, keine Warnung.
    let r = Rig("gesperrt")
    r.ctrl.audio.startOverrideForTest = nil
    r.preflight = .blocked(.noDevice)
    r.ctrl.toggleFromMenu()
    check("Gesperrter Testlauf ohne Testnaht: Start bleibt gesperrt wie bisher", r.ctrl.state == .idle && r.preflightCalls == 0 && r.warnings.isEmpty && r.states.isEmpty)
    r.close()
}

// MARK: D. Digitale Stille während der Aufnahme und beim Stopp
print("== D. Diktier-Controller: digitale Stille ==")

do {
    // Nullanlauf bei nutzbarem Gerät (z. B. Rausch-Gate, Stummtaste am Mikrofon): vorläufig warnen, weiter aufnehmen.
    let r = Rig("nullanlauf-sprache"), g = Generator()
    r.goLive()
    check("Aufnahme läuft, Medien stumm", r.ctrl.state == .recording && r.out.muted == 1 && r.startTones == 1)
    feed(r.ctrl.audio, .zero, seconds: 1.6, generator: g)
    wait(1.0) { !r.warnings.isEmpty }
    spin(0.05)
    check("1,6 s digitale Stille am Anfang, Gerät laut Prüfung nutzbar: genau eine vorläufige Warnung „kein Signal“, die Aufnahme läuft weiter",
          r.warnings.count == 1 && r.warnings[0].problem == .noSignal && r.warnings[0].saved == false && r.warnings[0].state == .recording
          && r.ctrl.state == .recording && r.preflightCalls == 1, r.warningList)
    check("Vorläufige Warnung: Meldung im Menü, Medien weiter stumm, nichts gespeichert, keine Transkription, keine Entwarnung",
          r.ctrl.lastError == MicrophoneProblem.noSignal.menuMessage() && r.out.muted == 1 && r.recordings.isEmpty && r.history.entries.isEmpty
          && !r.states.contains(.transcribing) && !r.states.contains(.idle) && r.resolved == 0 && r.outcomes.isEmpty, r.ctrl.lastError ?? "(nichts)")
    feed(r.ctrl.audio, .zero, seconds: 3.0, generator: g); spin(0.05)
    check("Weitere 3 s Stille: keine zweite Warnung, die Aufnahme läuft weiter", r.warnings.count == 1 && r.ctrl.state == .recording, r.warningList)
    feed(r.ctrl.audio, .speech, seconds: 1.2, generator: g)
    wait(1.0) { r.resolved > 0 }
    check("Danach Sprache: Warnung genau einmal aufgehoben, Meldung im Menü weg, die Aufnahme läuft weiter",
          r.resolved == 1 && r.ctrl.lastError == nil && r.ctrl.state == .recording && r.warnings.count == 1 && r.out.muted == 1,
          "Entwarnungen \(r.resolved), Fehler \(r.ctrl.lastError ?? "(nichts)")")
    r.ctrl.toggleFromMenu()
    let pcm = r.savedPCM
    check("Stopp: Transkription startet ohne weitere Warnung, die Aufnahme (5,8 s) enthält die Sprache nach der Stille",
          r.states.contains(.transcribing) && r.warnings.count == 1 && hasEndSilence(pcm, recordedSeconds: 5.8)
          && peak(pcm, 0.2, 4.4) <= 2 && peak(pcm, 4.7, 5.7) > 4000 && r.out.muted == 0,
          "\(pcm.count) Samples, Spitze Stille \(peak(pcm, 0.2, 4.4)), Spitze Sprache \(peak(pcm, 4.7, 5.7))")
    r.close()
}
do {
    // Nullanlauf, es kommt nie ein Signal: beim Stopp greift wie bisher die Warnung „kein Signal“.
    let r = Rig("nullanlauf-stopp")
    r.goLive()
    feed(r.ctrl.audio, .zero, seconds: 1.6)
    wait(1.0) { !r.warnings.isEmpty }
    feed(r.ctrl.audio, .zero, seconds: 1.0); spin(0.05)
    r.ctrl.toggleFromMenu()
    spin(0.05)
    check("Nie ein Signal, dann Stopp: nach der vorläufigen Warnung die endgültige „kein Signal“, Leerlauf, nichts gespeichert, keine „leer“-Reaktion",
          r.warnings.count == 2 && r.warnings[0].state == .recording && r.warnings[1].problem == .noSignal && r.warnings[1].saved == false
          && r.warnings[1].state == .idle && r.ctrl.state == .idle && r.ctrl.lastError == MicrophoneProblem.noSignal.menuMessage()
          && r.out.muted == 0 && r.outcomes.isEmpty && r.recordings.isEmpty && r.history.entries.isEmpty && r.resolved == 0
          && r.board.string(forType: .string) == "Nutzer-Inhalt" && !r.states.contains(.transcribing), r.warningList)
    r.close()
}
do {
    // Sprache, Nullpause bei nutzbarem Gerät, weitere Sprache: ein Diktat, beide Abschnitte bleiben erhalten.
    let r = Rig("pause-zwei-abschnitte"), g = Generator()
    r.goLive()
    feed(r.ctrl.audio, .speech, seconds: 1.2, generator: g)
    feed(r.ctrl.audio, .zero, seconds: 1.6, generator: g)
    wait(1.0) { !r.warnings.isEmpty }
    spin(0.05)
    check("Sprache, dann 1,6 s digitale Stille bei nutzbarem Gerät: vorläufige Warnung, kein Abbruch, keine Transkription",
          r.warnings.count == 1 && r.warnings[0].problem == .noSignal && r.warnings[0].saved == false && r.warnings[0].state == .recording
          && r.ctrl.state == .recording && !r.states.contains(.transcribing) && r.recordings.isEmpty && r.out.muted == 1, r.warningList)
    feed(r.ctrl.audio, .speech, seconds: 1.2, generator: g)
    wait(1.0) { r.resolved > 0 }
    check("Weitere Sprache: Warnung aufgehoben, Meldung weg, dieselbe Aufnahme läuft weiter",
          r.resolved == 1 && r.ctrl.lastError == nil && r.ctrl.state == .recording && r.audioStarts == 0 && r.recordings.isEmpty)
    r.ctrl.toggleFromMenu()
    let pcm = r.savedPCM
    check("Stopp: genau eine Aufnahme von 4,0 s, beide Sprachabschnitte vollständig darin (verstärkt), dazwischen die Stille",
          r.states.contains(.transcribing) && r.warnings.count == 1 && hasEndSilence(pcm, recordedSeconds: 4.0)
          && peak(pcm, 0.1, 1.1) > 4000 && peak(pcm, 1.4, 2.6) <= 2 && peak(pcm, 2.9, 3.9) > 4000 && r.out.muted == 0,
          "\(pcm.count) Samples, Spitzen \(peak(pcm, 0.1, 1.1)) / \(peak(pcm, 1.4, 2.6)) / \(peak(pcm, 2.9, 3.9))")
    r.close()
}
do {
    // Veraltete Stillemeldung: das Signal ist zurück, bevor die Meldung auf dem Main-Thread ankommt.
    let r = Rig("veraltet"), g = Generator()
    r.goLive()
    feed(r.ctrl.audio, .speech, seconds: 0.6, generator: g)
    feed(r.ctrl.audio, .zero, seconds: 1.6, generator: g)     // Meldung wartet auf den Main-Thread
    feed(r.ctrl.audio, .speech, seconds: 0.6, generator: g)   // Signal ist wieder da
    spin(0.3)
    check("Signal kehrt vor der Zustellung zurück: kein Fehlalarm (keine Warnung, keine Meldung, keine Geräteprüfung), Aufnahme läuft",
          r.warnings.isEmpty && r.resolved == 0 && r.ctrl.lastError == nil && r.ctrl.state == .recording && r.preflightCalls == 0
          && r.ctrl.audio.staleSilentReports == 1 && r.out.muted == 1, "\(r.warningList) | verworfen \(r.ctrl.audio.staleSilentReports)")
    r.ctrl.cancelRecording(silent: true)
    r.close()
}
do {
    // Ersatz-Mikrofon (Systemstandard statt Wunschgerät) mit Sprechpause: die Aufnahme bleibt intakt.
    let r = Rig("ersatz-pause"), g = Generator()
    r.preflight = .ok(fallbackFrom: "Studio-Mikrofon")
    r.ctrl.toggleFromMenu()
    r.ctrl.audio.prepareResamplerForTest(inputSampleRate: sampleRate)
    r.ctrl.audio.onFirstBuffer?()
    spin(0.3)
    feed(r.ctrl.audio, .speech, seconds: 1.2, generator: g)
    feed(r.ctrl.audio, .zero, seconds: 1.6, generator: g)
    wait(1.0) { !r.warnings.isEmpty }
    let during = r.ctrl.state == .recording && r.warnings.count == 1 && r.warnings[0].problem == .noSignal && r.warnings[0].state == .recording
    feed(r.ctrl.audio, .speech, seconds: 1.2, generator: g)
    wait(1.0) { r.resolved > 0 }
    r.ctrl.toggleFromMenu()
    let pcm = r.savedPCM
    check("Ersatz-Mikrofon mit Nullpause: Hinweis einmal, vorläufige Warnung und Entwarnung, kein Abbruch, beide Sprachabschnitte in einer Aufnahme (4,0 s)",
          during && r.fallbacks == ["Studio-Mikrofon"] && r.resolved == 1 && r.audioStarts == 1 && r.states.contains(.transcribing)
          && r.warnings.count == 1 && hasEndSilence(pcm, recordedSeconds: 4.0) && peak(pcm, 0.1, 1.1) > 4000 && peak(pcm, 2.9, 3.9) > 4000
          && r.ctrl.audio.preferSystemDefault,
          "\(r.warningList) | \(pcm.count) Samples, Spitzen \(peak(pcm, 0.1, 1.1)) / \(peak(pcm, 2.9, 3.9))")
    r.close()
}
do {
    let r = Rig("tot-deckel")
    r.goLive()
    r.preflight = .blocked(.lidClosed)   // der Deckel ist inzwischen zu
    feed(r.ctrl.audio, .zero, seconds: 1.6)
    wait(1.0) { !r.warnings.isEmpty }
    spin(0.05)
    check("Totes Signal bei geschlossenem Deckel (Ausfall bestätigt): Aufnahme sofort beendet, Warnung nennt den Deckel, nichts gespeichert",
          r.warnings.count == 1 && r.warnings.first?.problem == .lidClosed && r.warnings.first?.saved == false && r.warnings.first?.state == .idle
          && r.ctrl.state == .idle && r.ctrl.lastError == MicrophoneProblem.lidClosed.menuMessage() && r.out.muted == 0 && r.recordings.isEmpty
          && r.history.entries.isEmpty && r.outcomes.isEmpty && !r.states.contains(.transcribing), r.warningList)
    r.close()
}
do {
    let r = Rig("leise-live")
    r.goLive()
    feed(r.ctrl.audio, .roomNoise, seconds: 1.6)
    spin(0.3)
    check("1,6 s Raumrauschen während der Aufnahme: keine Warnung, Aufnahme läuft weiter", r.warnings.isEmpty && r.ctrl.state == .recording && r.out.muted == 1,
          r.warningList)
    r.ctrl.cancelRecording(silent: true)
    r.close()
}
do {
    // Bestätigter Ausfall mitten im Diktat: Deckel zu nach gesprochener Sprache. Sofortiger Abbruch, die Sprache wird gerettet.
    let r = Rig("rettung-deckel"), g = Generator()
    r.goLive()
    feed(r.ctrl.audio, .speech, seconds: 1.2, generator: g)
    r.preflight = .blocked(.lidClosed)
    feed(r.ctrl.audio, .zero, seconds: 1.6, generator: g)
    wait(1.0) { !r.warnings.isEmpty }
    check("Erst Sprache, dann Deckel zu und 1,6 s digitale Stille: genau eine Warnung „Deckel“ mit Rettung, gemeldet unmittelbar vor der Transkription",
          r.warnings.count == 1 && r.warnings.first?.problem == .lidClosed && r.warnings.first?.saved == true && r.warnings.first?.state == .recording
          && r.resolved == 0, r.warningList)
    check("Rettung: die Transkription wurde sofort gestartet, Medien wieder an", r.states.contains(.transcribing) && r.out.muted == 0,
          r.states.map(\.rawValue).joined(separator: " → "))
    let pcm = r.savedPCM
    // Das Testsignal erreicht roh etwa 2.080 von 32.767; die Speicherung verstärkt leise Sprache bis zum Faktor 5.
    check("Rettung: genau eine Aufnahme gespeichert, 2,8 s lang, Sprache darin (verstärkt)",
          r.recordings.count == 1 && hasEndSilence(pcm, recordedSeconds: 2.8) && (8000...16000).contains(peak(pcm, 0, 2.8)) && peak(pcm, 0.1, 1.1) > 4000,
          "\(pcm.count) Samples, Spitze \(peak(pcm, 0, 2.8))")
    // Die Engine dieser Prüfung startet absichtlich nicht: die Aufnahme muss dann erneut transkribierbar in der History liegen.
    let idle = wait(2.0) { r.ctrl.state == .idle }
    let entry = r.history.entries.first
    check("Rettung ohne Engine: nichts verloren, genau ein erneut transkribierbarer History-Eintrag mit dieser Aufnahme",
          idle && r.history.entries.count == 1 && entry?.status == .failed
          && entry.flatMap { r.history.wavURL(for: $0) } != nil && (r.ctrl.lastError ?? "").contains("History"), r.ctrl.lastError ?? "(nichts)")
    r.close()
}
do {
    // Die Stillemeldung trifft ein, als noch kein Signal da war; bis zum bestätigten Ausfall kam aber Sprache dazu.
    // Entscheidend sind die endgültigen Samples aus dem Stopp, nicht der Stand zum Zeitpunkt der Meldung.
    let r = Rig("rettung-endgueltige-samples"), g = Generator()
    r.goLive()
    feed(r.ctrl.audio, .zero, seconds: 1.6, generator: g)
    wait(1.0) { !r.warnings.isEmpty }                       // vorläufig: Gerät noch nutzbar
    feed(r.ctrl.audio, .speech, seconds: 1.2, generator: g)
    wait(1.0) { r.resolved > 0 }
    r.preflight = .blocked(.lidClosed)
    feed(r.ctrl.audio, .zero, seconds: 1.6, generator: g)
    wait(1.0) { r.warnings.count > 1 }
    let pcm = r.savedPCM
    check("Stille, Sprache, dann bestätigter Ausfall: Rettung anhand der endgültigen Samples, die Sprache (4,4 s Aufnahme) wird transkribiert",
          r.warnings.count == 2 && r.warnings[1].problem == .lidClosed && r.warnings[1].saved == true && r.states.contains(.transcribing)
          && hasEndSilence(pcm, recordedSeconds: 4.4) && peak(pcm, 1.7, 2.7) > 4000, "\(r.warningList) | \(pcm.count) Samples")
    r.close()
}
do {
    let r = Rig("tot-stopp")
    r.goLive()
    feed(r.ctrl.audio, .zero, seconds: 0.8)
    r.ctrl.toggleFromMenu()
    spin(0.05)
    check("Stopp nach 0,8 s digitaler Stille: Warnung „kein Signal“, nicht still „Keine Sprache erkannt“",
          r.warnings.count == 1 && r.warnings.first?.problem == .noSignal && r.warnings.first?.saved == false && r.ctrl.state == .idle
          && r.outcomes.isEmpty && r.ctrl.lastInfo == nil && r.ctrl.lastError == MicrophoneProblem.noSignal.menuMessage() && r.out.muted == 0,
          "\(r.warningList) | Info \(r.ctrl.lastInfo ?? "(nichts)")")
    r.close()
}
do {
    let r = Rig("tot-stopp-deckel")
    r.goLive()
    r.preflight = .blocked(.lidClosed)
    feed(r.ctrl.audio, .zero, seconds: 0.8)
    r.ctrl.toggleFromMenu()
    check("Stopp nach digitaler Stille bei geschlossenem Deckel: Warnung nennt den Deckel",
          r.warnings.count == 1 && r.warnings.first?.problem == .lidClosed && r.ctrl.lastError == MicrophoneProblem.lidClosed.menuMessage(), r.warningList)
    r.close()
}
do {
    let r = Rig("leise-stopp")
    r.goLive()
    feed(r.ctrl.audio, .roomNoise, seconds: 0.8)
    r.ctrl.toggleFromMenu()
    spin(0.05)
    check("Stopp nach 0,8 s Raumrauschen: wie bisher „leer“ mit „Keine Sprache erkannt“, keine Mikrofon-Warnung, kein Fehler",
          r.warnings.isEmpty && r.outcomes == [.empty] && r.ctrl.state == .idle && r.ctrl.lastError == nil
          && r.ctrl.lastInfo == "Keine Sprache erkannt. Nichts transkribiert.", "\(r.warningList) | Info \(r.ctrl.lastInfo ?? "(nichts)")")
    r.close()
}
do {
    let r = Rig("sprache-stopp")
    r.goLive()
    feed(r.ctrl.audio, .speech, seconds: 1.2)
    r.ctrl.toggleFromMenu()
    check("Normaler Stopp mit Sprache: unverändert, Transkription startet, keine Mikrofon-Warnung, eine Aufnahme gespeichert",
          r.warnings.isEmpty && r.states.contains(.transcribing) && r.recordings.count == 1 && r.out.muted == 0, r.warningList)
    r.close()
}
do {
    let r = Rig("zu-kurz")
    r.ctrl.recordingDidStart()
    r.ctrl.audio.onFirstBuffer?()
    feed(r.ctrl.audio, .zero, seconds: 0.1)
    r.ctrl.toggleFromMenu()
    check("Versehentlicher Kurztipp (0,1 s) bleibt „Zu kurz“ ohne Warnung", r.warnings.isEmpty && r.ctrl.lastInfo == "Zu kurz. Nichts transkribiert." && r.ctrl.state == .idle,
          r.ctrl.lastInfo ?? "(nichts)")
    r.close()
}

// MARK: Nachlauf, Filterende und digitale Endstille
print("== Aufnahmestopp ==")

do {
    // Unabhängige Referenz: dieselben Daten in einem Aufruf, sofort mit Stream-Ende.
    let g = Generator()
    let input = (0..<48000).map { _ in g.sample(.speech) }
    let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
    source.frameLength = 48000
    source.floatChannelData![0].update(from: input, count: input.count)
    let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    let converter = AVAudioConverter(from: format, to: output)!
    converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
    let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 17000)!
    var sent = false
    var error: NSError?
    let status = converter.convert(to: buffer, error: &error) { _, flag in
        if sent { flag.pointee = .endOfStream; return nil }
        sent = true
        flag.pointee = .haveData
        return source
    }
    let reference = Array(UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength)))
    check("Einblock-Referenz: genau 16000 Samples", error == nil && status != .error && reference.count == 16000)
    let resampler = AudioCapture.Resampler(inputSampleRate: sampleRate)!
    var pcm: [Int16] = []
    input.withUnsafeBufferPointer { data in
        for offset in stride(from: 0, to: input.count, by: chunk) {
            pcm += resampler.process(samples: data.baseAddress! + offset, frameCount: min(chunk, input.count - offset))!
        }
    }
    let tail = resampler.flush()
    check("Flush liefert den fehlenden Filterrest samplegleich zur Einblock-Referenz",
          tail.contains { $0 != 0 } && pcm + tail == reference && resampler.flush().isEmpty, "\(tail.count) Samples")
    let audio = AudioCapture()
    audio.prepareResamplerForTest(inputSampleRate: sampleRate)
    feed(audio, .speech, seconds: 1)
    check("stopEngine übernimmt den Filterrest genau einmal", audio.stop().samples16k == reference && audio.stop().samples16k.isEmpty)
}

do {
    let r = Rig("standard")
    let ctrl = DictationController(whisper: r.ctrl.whisper, models: r.ctrl.models, history: r.history, restricted: true, pasteboard: r.board)
    check("Standard: 150 ms Nachlauf, 250 ms Endstille", ctrl.stopTailDelay == 0.15 && DictationController.trailingSilenceSamples == 4000)
    r.close()
}

do {
    let r = Rig("stopp-vor-erstem-puffer", stopTailDelay: 0.08)
    r.ctrl.toggleFromMenu()
    r.ctrl.toggleFromMenu()
    r.ctrl.audio.onFirstBuffer?()
    check("Stopp vor dem ersten Puffer: sofort beendet, später Startton ausgeschlossen",
          r.events == ["stop"] && r.ctrl.state == .idle && r.startTones == 0 && r.out.muted == 0 && r.recordings.isEmpty)
    r.close()
}

do {
    let r = Rig("automatik-kurztipp", stopTailDelay: 0.08)
    r.ctrl.hotkeyPressed()
    r.ctrl.audio.onFirstBuffer?()
    r.ctrl.hotkeyReleased(heldSeconds: 0.1, chord: false)
    spin(0.12)
    check("Automatik: ein Kurztipp lässt die Aufnahme laufen", r.ctrl.state == .recording && r.events.isEmpty)
    r.ctrl.hotkeyPressed()
    r.ctrl.hotkeyReleased(heldSeconds: 0.1, chord: false)
    r.ctrl.hotkeyPressed()
    check("Zweiter Tipp löst nur einen Nachlauf aus", r.events.isEmpty && wait(1) { r.ctrl.state == .idle } && r.events == ["stop"])
    r.ctrl.toggleFromMenu()
    r.ctrl.audio.onFirstBuffer?()
    r.ctrl.hotkeyReleased(heldSeconds: 0.5, chord: false)
    spin(0.12)
    check("Verspätetes Loslassen beendet keine neue Menüaufnahme",
          r.ctrl.state == .recording && r.audioStarts == 2 && r.events == ["stop"])
    r.close()
}

// Das Ereignispaar trägt die echte Tastendauer. Der Main-Thread verarbeitet das Loslassen erst später.
for custom in [false, true] {
    let name = custom ? "F5" : "⌘ rechts"
    let r = Rig("automatik-main-thread-\(custom)")
    defer { r.close() }
    r.ctrl.mode = .automatic
    let hk = HotkeyMonitor(key: .rightCommand)
    let keyCode: UInt16 = custom ? 96 : UInt16(hk.key.rawValue)
    if custom { hk.custom = CustomShortcut(keyCode: keyCode, modifiers: 0) }

    var releases: [Double] = []
    hk.onPress = { [unowned hk] in r.ctrl.hotkeyPressed(modifierOnly: hk.isModifierOnly) }
    hk.onRelease = { held, chord in
        releases.append(held)
        r.ctrl.hotkeyReleased(heldSeconds: held, chord: chord)
    }

    let t0 = CACurrentMediaTime()
    let expected = custom ? 0.110 : 0.104
    let downFlags: NSEvent.ModifierFlags = custom ? [] : [.command, .init(rawValue: hk.key.deviceMask)]
    let down = NSEvent.keyEvent(with: custom ? .keyDown : .flagsChanged, location: .zero, modifierFlags: downFlags,
                                timestamp: t0, windowNumber: 0, context: nil,
                                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
    let up = NSEvent.keyEvent(with: custom ? .keyUp : .flagsChanged, location: .zero, modifierFlags: [],
                              timestamp: t0 + expected, windowNumber: 0, context: nil,
                              characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
    _ = hk.handle(down)
    let started = r.ctrl.state == .starting && r.audioStarts == 1
    let beforeSleep = CACurrentMediaTime()
    Thread.sleep(forTimeInterval: 0.50)
    let blocked = CACurrentMediaTime() - beforeSleep
    _ = hk.handle(up)
    let held = releases.first ?? -1
    let detail = String(format: "Haltedauer %.3f s, Main-Thread-Pause %.3f s", held, blocked)
    check("\(name): Kurztipp behält seine Ereignisdauer trotz Main-Thread-Pause",
          Thread.isMainThread && blocked >= 0.50 && releases.count == 1 && abs(held - expected) < 0.001, detail)
    r.ctrl.audio.onFirstBuffer?()
    check("\(name): Kurztipp löst im Automatikmodus keinen Aufnahmestopp aus",
          started && releases.count == 1 && !DictationMode.automatic.stopsOnRelease(duration: held)
          && r.ctrl.state == .recording && r.events.isEmpty, "Zustand: \(r.ctrl.state.rawValue)")
}

do {
    let base: CGEventTimestamp = 80_000_000_000
    let down = HotkeyMonitor.cgEventTimestamp(base)
    let up104 = HotkeyMonitor.cgEventTimestamp(base + 104_000_000)
    let up149 = HotkeyMonitor.cgEventTimestamp(base + 149_000_000)
    check("CGEvent: Nanosekunden ergeben 104 und 149 ms Haltedauer",
          abs(up104 - down - 0.104) < 1e-9 && abs(up149 - down - 0.149) < 1e-9)
    check("CGEvent: Zeitstempel null nutzt die Ausweichuhr",
          HotkeyMonitor.cgEventTimestamp(0, fallback: { 42 }) == 42)
    check("NSEvent: ungültige Zeitstempel nutzen die Ausweichuhr",
          [0.0, -1, .nan, .infinity].allSatisfy {
              HotkeyMonitor.eventTimestamp(seconds: $0, fallback: { 42 }) == 42
          })

    let hk = HotkeyMonitor(key: .rightCommand)
    var releases: [Double] = []
    hk.onRelease = { held, _ in releases.append(held) }
    hk.handle(isFlagsChanged: true, keyCode: 54, flagsRaw: hk.key.deviceMask, isRepeat: false, now: up104)
    hk.handle(isFlagsChanged: true, keyCode: 54, flagsRaw: 0, isRepeat: false, now: down)
    hk.custom = CustomShortcut(keyCode: 96, modifiers: 0)
    _ = hk.handleCustom(code: 96, flags: 0, down: true, repeated: false, now: up149)
    _ = hk.handleCustom(code: 96, flags: 0, down: false, repeated: false, now: down)
    check("Absteigende Ereigniszeit ergibt bei Modifikatortaste und eigenem Kürzel null Haltedauer",
          releases == [0, 0])
}

for mode in [DictationMode.holdOnly, .automatic, .toggleOnly] {
    let r = Rig("nachlauf-\(mode)", stopTailDelay: 0.08)
    r.ctrl.mode = mode
    r.ctrl.hotkeyPressed()
    r.ctrl.audio.prepareResamplerForTest(inputSampleRate: sampleRate)
    r.ctrl.audio.onFirstBuffer?()
    spin(0.3)
    let g = Generator()
    feed(r.ctrl.audio, .speech, seconds: 0.45, generator: g)
    if mode == .toggleOnly {
        r.ctrl.hotkeyReleased(heldSeconds: 0.1, chord: false)
        r.ctrl.hotkeyPressed()
    }
    let start = CACurrentMediaTime()
    r.ctrl.hotkeyReleased(heldSeconds: 0.5, chord: false)
    r.ctrl.hotkeyPressed()
    r.ctrl.hotkeyReleased(heldSeconds: 0.5, chord: false)
    r.ctrl.toggleFromMenu()
    spin(0.02)
    check("\(mode): zweiter Druck und Menü während des Nachlaufs bleiben lautlos und starten nichts",
          r.ctrl.state == .recording && r.audioStarts == 1 && r.events.isEmpty && r.out.muted == 1 && r.recordings.isEmpty)
    feed(r.ctrl.audio, .speech, seconds: 0.05, generator: g)
    let stopped = wait(1) { !r.events.isEmpty }
    let elapsed = CACurrentMediaTime() - start
    spin(0.12)
    check("\(mode): erst Stopp, dann genau ein Abschlusston, Medien wieder an",
          stopped && elapsed >= 0.075 && r.events == ["stop", "done"] && r.out.muted == 0 && r.audioStarts == 1
          && r.states.contains(.transcribing) && r.ctrl.state == .idle, "\(r.events), \(elapsed) s")
    let reference = AudioCapture()
    reference.prepareResamplerForTest(inputSampleRate: sampleRate)
    feed(reference, .speech, seconds: 0.5)
    let amplified = reference.stop().samples16k.map { Int16(Int($0) * 5) }
    check("\(mode): alle Samples einschließlich Nachlauf unverändert nach Verstärkung, exakt 4000 Nullen nur hinten",
          amplified.count == 8000 && r.savedPCM == amplified + [Int16](repeating: 0, count: 4000), "\(r.savedPCM.count) Samples")
    r.close()
}

do {
    let r = Rig("zu-kurz-trotz-endstille", stopTailDelay: 0.08)
    r.goLive()
    feed(r.ctrl.audio, .speech, seconds: 0.24)
    r.ctrl.toggleFromMenu()
    check("3840 echte Sprachsamples bleiben trotz ausreichender Laufzeit zu kurz",
          wait(1) { r.ctrl.state == .idle } && r.ctrl.lastInfo == "Zu kurz. Nichts transkribiert."
          && r.events == ["stop"] && r.recordings.isEmpty && !r.states.contains(.transcribing))
    r.close()
}

// In „Nur tippen“ löst schon das Drücken den Stopp aus. Das Kürzel kommt noch vor dem Loslassen.
// In den anderen Modi gehört es zum nächsten Tastendruck nach dem Stopp.
for mode in [DictationMode.holdOnly, .automatic, .toggleOnly] {
    let r = Rig("nachlauf-kuerzel-\(mode)", stopTailDelay: 0.15)
    r.ctrl.mode = mode
    let hk = HotkeyMonitor(key: .rightCommand)
    var chords = 0
    hk.onPress = { [unowned r, unowned hk] in r.ctrl.hotkeyPressed(modifierOnly: hk.isModifierOnly) }
    hk.onRelease = { [unowned r] held, chord in r.ctrl.hotkeyReleased(heldSeconds: held, chord: chord) }
    hk.onChord = { [unowned r] in chords += 1; r.ctrl.hotkeyChord() }
    let rightCommand: UInt = 0x100000 | 0x10
    func command(_ down: Bool) {
        hk.handle(isFlagsChanged: true, keyCode: 54, flagsRaw: down ? rightCommand : 0, isRepeat: false, now: CACurrentMediaTime())
    }
    command(true)
    r.ctrl.audio.prepareResamplerForTest(inputSampleRate: sampleRate)
    r.ctrl.audio.onFirstBuffer?()
    if mode == .toggleOnly { command(false) }
    spin(0.5)
    feed(r.ctrl.audio, .speech, seconds: 0.5)
    if mode != .toggleOnly { command(false) }
    command(true)
    spin(0.05)
    check("\(mode): vor Kürzel im Nachlauf noch kein Stopp", r.events.isEmpty && r.ctrl.state == .recording && r.out.muted == 1)
    hk.handle(isFlagsChanged: false, keyCode: 9, flagsRaw: rightCommand, isRepeat: false, now: CACurrentMediaTime()) // V
    command(false)
    check("\(mode): Kürzel im Nachlauf lässt Aufnahme und Medien unverändert",
          chords == 1 && r.audioStarts == 1 && r.events.isEmpty && r.ctrl.state == .recording && r.out.muted == 1)
    let finished = wait(1) { r.ctrl.state == .idle }
    check("\(mode): trotz Kürzel genau ein Stopp mit Abschlusston, Transkription und vollständiger WAV",
          finished && r.events == ["stop", "done"] && r.out.muted == 0 && r.states.contains(.transcribing)
          && r.recordings.count == 1 && r.history.entries.count == 1 && hasEndSilence(r.savedPCM, recordedSeconds: 0.5)
          && peak(r.savedPCM, 0.1, 0.5) > 4000, "\(r.events), \(r.recordings.count) WAV")
    r.close()
}

do {
    // Der Startton hat das Ducking für den nächsten Durchlauf der Main Queue vorgemerkt.
    let r = Rig("nachlauf-ohne-spaetes-ducking", stopTailDelay: 0.08)
    r.ctrl.toggleFromMenu()
    r.ctrl.audio.onFirstBuffer?()
    r.ctrl.toggleFromMenu()
    let finished = wait(1) { r.ctrl.state == .idle }
    check("Früher Stopp: während des Nachlaufs keine neue Stummschaltung",
          finished && r.events == ["stop"] && r.out.calls.isEmpty, "\(r.out.calls)")
    r.close()
}

for path in ["cancel", "escape", "menu", "sleep", "shutdown", "failure", "silent", "blocked"] {
    let r = Rig("nachlauf-abbruch-" + path, stopTailDelay: 0.08)
    r.goLive()
    let failure = ["failure", "silent", "blocked"].contains(path)
    feed(r.ctrl.audio, failure ? .zero : .speech, seconds: 0.5)
    r.ctrl.toggleFromMenu()
    check("\(path): Nachlauf aktiv", r.events.isEmpty && r.ctrl.state == .recording && r.out.muted == 1)
    switch path {
    case "cancel": r.ctrl.cancelRecording(silent: false)
    case "escape": r.ctrl.escapePressed()
    case "menu": r.ctrl.cancelFromMenu()
    case "sleep": r.ctrl.systemInterrupted()
    case "shutdown": r.ctrl.shutdown()
    case "failure": r.ctrl.audio.onFailure?("Prüfung")
    case "silent": r.ctrl.audio.onSilentInput?(false)
    case "blocked": r.preflight = .blocked(.lidClosed); r.ctrl.audio.onSilentInput?(false)
    default: fatalError()
    }
    check("\(path): sofort gestoppt und Medien freigegeben", r.ctrl.state == .idle && r.events == ["stop"] && r.out.muted == 0
          && r.warnings.count == (failure ? 1 : 0))
    if path == "escape" {
        r.ctrl.hotkeyPressed()
        r.ctrl.audio.onFirstBuffer?()
        spin(0.12)
        check("Alter Timer lässt die nächste Aufnahme laufen", r.ctrl.state == .recording && r.events == ["stop"] && r.out.muted == 1)
        r.ctrl.cancelRecording(silent: true)
    }
    spin(0.12)
    check("\(path): kein später Stopp, keine Transkription", r.events == (path == "escape" ? ["stop", "stop"] : ["stop"])
          && r.ctrl.state == .idle && r.recordings.isEmpty && r.history.entries.isEmpty && !r.states.contains(.transcribing))
    r.close()
}

for path in ["failure", "silent", "blocked"] {
    let r = Rig("nachlauf-rettung-" + path, stopTailDelay: 0.08)
    r.goLive()
    feed(r.ctrl.audio, .speech, seconds: 0.5)
    r.ctrl.toggleFromMenu()
    if path == "failure" { r.ctrl.audio.onFailure?("Prüfung") }
    else {
        if path == "blocked" { r.preflight = .blocked(.lidClosed) }
        r.ctrl.audio.onSilentInput?(true)
    }
    check("\(path): sofortige Rettung im Nachlauf ohne Abschlusston", r.events == ["stop"] && r.out.muted == 0
          && r.warnings.count == 1 && r.warnings.first?.saved == true && r.states.contains(.transcribing))
    spin(0.12)
    check("\(path): nur eine Rettung mit Endstille", r.events == ["stop"] && hasEndSilence(r.savedPCM, recordedSeconds: 0.5)
          && peak(r.savedPCM, 0.1, 0.5) > 4000)
    r.close()
}

// MARK: E. Abbruch mitten im Diktat (Mikrofon weg)
print("== E. Diktier-Controller: Abbruch mitten im Diktat ==")

do {
    let r = Rig("abbruch-sprache")
    r.goLive()
    feed(r.ctrl.audio, .speech, seconds: 1.2)
    r.ctrl.audio.onFailure?("Prüfung")
    check("Mikrofon fällt nach gesprochener Sprache weg: genau eine Warnung „getrennt“ mit Rettung, unmittelbar vor der Transkription",
          r.warnings.count == 1 && r.warnings.first?.problem == .lost && r.warnings.first?.saved == true && r.warnings.first?.state == .recording,
          r.warningList)
    check("Mit der Rettung nennt das Menü das Einfügen (Stand im Moment der Warnung)",
          r.infoAtWarning.count == 1 && r.infoAtWarning[0] == "Mikrofon getrennt. Bereits Gesprochenes wird eingefügt.", "\(r.infoAtWarning)")
    let pcm = r.recordings.first.flatMap { AudioCapture.readWAV16(r.history.recordingsDir.appendingPathComponent($0)) } ?? []
    check("Kein Datenverlust: Transkription gestartet, Aufnahme (1,2 s) gespeichert, Medien wieder an",
          r.states.contains(.transcribing) && r.recordings.count == 1 && hasEndSilence(pcm, recordedSeconds: 1.2) && r.out.muted == 0,
          "\(pcm.count) Samples, Zustände \(r.states.map(\.rawValue).joined(separator: " → "))")
    check("Ohne Engine bleibt die gerettete Aufnahme erneut transkribierbar in der History",
          wait(2.0) { r.ctrl.state == .idle } && r.history.entries.count == 1 && r.history.entries.first?.status == .failed
          && r.history.entries.first.flatMap { r.history.wavURL(for: $0) } != nil)
    check("Gescheiterte Rettung: das Einfüge-Versprechen ist weg, im Menü steht nur noch der Fehler mit dem Verweis auf die History",
          r.ctrl.lastInfo == nil && (r.ctrl.lastError ?? "").contains("History") && r.outcomes == [.failed],
          "Info \(r.ctrl.lastInfo ?? "(nichts)") | Fehler \(r.ctrl.lastError ?? "(nichts)")")
    // Danach ⌘ rechts + C bei blockiertem Mikrofon: der bisherige Fehler bleibt, es erscheint keine Info.
    let errorBefore = r.ctrl.lastError
    r.preflight = .blocked(.lidClosed)
    r.ctrl.hotkeyPressed(modifierOnly: true); r.ctrl.hotkeyChord(); r.ctrl.hotkeyReleased(heldSeconds: 0.15, chord: true)
    spin(0.7)
    check("Nach gescheiterter Rettung: ⌘ rechts + C bei blockiertem Mikrofon lässt den bisherigen Fehler stehen, Info bleibt leer",
          errorBefore != nil && r.ctrl.lastError == errorBefore && r.ctrl.lastInfo == nil && r.ctrl.state == .idle,
          "Info \(r.ctrl.lastInfo ?? "(nichts)") | Fehler \(r.ctrl.lastError ?? "(nichts)")")
    r.close()
}
do {
    let r = Rig("abbruch-leise")
    r.goLive()
    feed(r.ctrl.audio, .roomNoise, seconds: 1.2)
    r.ctrl.audio.onFailure?("Prüfung")
    check("Mikrofon fällt ohne Sprache weg: Warnung „getrennt“ ohne Rettung, Leerlauf, Meldung gesetzt, nichts gespeichert",
          r.warnings.count == 1 && r.warnings.first?.problem == .lost && r.warnings.first?.saved == false && r.warnings.first?.state == .idle
          && r.ctrl.state == .idle && r.ctrl.lastError == MicrophoneProblem.lost.menuMessage() && r.recordings.isEmpty && r.history.entries.isEmpty
          && !r.states.contains(.transcribing) && r.out.muted == 0, r.warningList)
    r.close()
}
do {
    let r = Rig("abbruch-vor-start")
    r.ctrl.recordingDidStart()
    r.ctrl.audio.onFailure?("Prüfung")
    check("Mikrofon liefert von Anfang an nichts (Abbruch vor dem ersten Audiopuffer): Warnung „kein Signal“ statt „getrennt“",
          r.warnings.count == 1 && r.warnings.first?.problem == .noSignal && r.warnings.first?.saved == false && r.ctrl.state == .idle
          && r.ctrl.lastError == MicrophoneProblem.noSignal.menuMessage() && r.startTones == 0, r.warningList)
    r.ctrl.audio.onFailure?("Prüfung")
    check("Abbruch-Meldung im Leerlauf bleibt ohne Wirkung", r.warnings.count == 1)
    r.close()
}

// MARK: F. Texte und lesende Abfragen am echten System
print("== F. Texte und lesende Abfragen ==")

do {
    let problems: [MicrophoneProblem] = [.noDevice, .lidClosed, .muted("USB-Mikrofon"), .noSignal, .lost]
    let labels = ["Kein Mikrofon angeschlossen", "Kein Mikrofon · MacBook zugeklappt", "Mikrofon stumm", "Kein Signal vom Mikrofon", "Mikrofon getrennt"]
    let messages = ["Kein Mikrofon gefunden. Bitte ein Mikrofon anschließen.",
                    "Das MacBook ist zugeklappt, das eingebaute Mikrofon ist aus. Bitte ein externes Mikrofon anschließen oder das MacBook aufklappen.",
                    "„USB-Mikrofon“ ist stumm geschaltet.",
                    "Das Mikrofon liefert kein Signal. Bitte das Mikrofon prüfen oder in den Einstellungen ein anderes wählen.",
                    "Mikrofon getrennt. Die Aufnahme wurde beendet."]
    check("Kurztexte der fünf Fälle (Deutsch)", problems.map(\.shortLabel) == labels, problems.map(\.shortLabel).joined(separator: " | "))
    check("Menütexte der fünf Fälle (Deutsch)", problems.map { $0.menuMessage() } == messages)
    check("Menütext „getrennt“ mit Rettung", MicrophoneProblem.lost.menuMessage(savedSpeech: true) == "Mikrofon getrennt. Bereits Gesprochenes wird eingefügt.")
    let all = labels + messages + [MicrophoneProblem.lost.menuMessage(savedSpeech: true), MicrophoneDevice.unknownSelectionName]
    let words = all.flatMap { $0.components(separatedBy: CharacterSet.letters.inverted) }
    check("Texte ohne typografische Gedankenstriche und ohne Verniedlichungen",
          !all.contains { $0.contains("–") || $0.contains("—") } && !words.contains { $0.hasSuffix("chen") || $0.hasSuffix("lein") })
}
do {
    // Nur Eigenschaften lesen: kein Gerät wird geöffnet, nichts wird verändert.
    let devices = MicrophoneDevice.probeInputs(), listed = MicrophoneDevice.inputs()
    let standard = MicrophoneDevice.defaultInputDeviceID(), lid = MicrophoneDevice.isClamshellClosed()
    for d in devices {
        print("    Eingabegerät „\(d.name)“: \(d.inputChannels) Kanäle, lebt \(d.alive), stumm \(d.inputMuted.map { "\($0)" } ?? "nicht abfragbar"), eingebaut \(d.builtIn)\(d.id == standard ? ", Standard-Eingang" : "")")
    }
    print("    Deckel: \(lid.map { $0 ? "zu" : "offen" } ?? "kein Deckel gemeldet") | Vorab-Prüfung ohne festes Mikrofon: \(MicrophoneDevice.livePreflight(selectedUID: ""))")
    check("Echte Abfrage: dieselben Geräte wie die bisherige Liste, Kanalzahlen nie negativ",
          devices.map(\.uid) == listed.map(\.uid) && devices.map(\.id) == listed.map(\.id) && devices.allSatisfy { $0.inputChannels >= 0 }, "\(devices.count) Geräte")
    check("Echte Abfrage: ein gemeldeter Standard-Eingang steht in der Geräteliste", standard == nil || devices.contains { $0.id == standard })
    check("Echte Abfrage: Ergebnis stimmt mit der reinen Funktion auf denselben Fakten überein",
          MicrophoneDevice.livePreflight(selectedUID: "") == MicrophoneDevice.preflight(selectedUID: "", devices: devices, defaultInputID: standard, lidClosed: lid))
}

do {
    // Verdrahtung in der App (Quelltext): der Fehlerton hängt ausschließlich an `onMicrophoneWarning`; jede oben gezählte
    // Warnung ist also genau ein Fehlerton, keine Warnung heißt kein Ton. Die Diktier-Taste meldet, ob sie eine einzelne
    // Modifikatortaste ist, die Entwarnung blendet die Warnung an der Bubble aus.
    let sources = URL(fileURLWithPath: arguments[2]).deletingLastPathComponent().appendingPathComponent("Sources")
    let app = (try? String(contentsOf: sources.appendingPathComponent("AppDelegate.swift"), encoding: .utf8)) ?? ""
    let all = ((try? FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "swift" }.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
    let errorTones = all.reduce(0) { $0 + $1.components(separatedBy: "play(.error)").count - 1 }
    var inWarning = false
    if let start = app.range(of: "dictation.onMicrophoneWarning = {"), let end = app.range(of: "dictation.onMicrophoneWarningResolved = {") {
        inWarning = start.upperBound < end.lowerBound && app[start.upperBound..<end.lowerBound].contains("self.dictation.sounds.play(.error)")
    }
    check("App: der Fehlerton wird an genau einer Stelle gespielt, in der Mikrofon-Warnung", errorTones == 1 && inWarning, "\(errorTones) Stellen")
    check("App: Diktier-Taste meldet die einzelne Modifikatortaste, entzogener Druck und Entwarnung sind verdrahtet",
          app.contains("self.dictation.hotkeyPressed(modifierOnly: self.hotkey.isModifierOnly)") && app.contains("self.dictation.hotkeyPressAbsorbed()")
          && app.contains("self?.overlay?.cancelMicrophoneWarning()"))
}

do {
    // Regression Absturz beim Stoppen (20.12.2026, EXC_BAD_ACCESS in AUHAL::AUIOProc): Wird der Input-Callback abgebaut, während
    // der IO-Thread noch läuft, stürzt die App ab. Die Aufnahme läuft über eine eigene AUHAL-Unit statt über `removeTap` einer
    // Engine; dieselbe Reihenfolge gilt dort in `shutDownUnit()`: erst anhalten, dann abbauen.
    // Geprüft am Quelltext, weil dafür weder Mikrofon noch Unit laufen dürfen. Gezählt wird je nur der Rumpf der Funktion.
    let sources = URL(fileURLWithPath: arguments[2]).deletingLastPathComponent().appendingPathComponent("Sources")
    let capture = (try? String(contentsOf: sources.appendingPathComponent("AudioCapture.swift"), encoding: .utf8)) ?? ""
    func body(_ signature: String) -> String {
        guard let start = capture.range(of: signature + " {") else { return "" }
        var depth = 1, idx = start.upperBound
        while idx < capture.endIndex && depth > 0 {
            if capture[idx] == "{" { depth += 1 } else if capture[idx] == "}" { depth -= 1 }
            idx = capture.index(after: idx)
        }
        return String(capture[start.upperBound..<idx])
    }
    /// Jeder Schritt steht genau einmal im Rumpf, in dieser Reihenfolge.
    func ordered(_ text: String, _ steps: [String]) -> Bool {
        let at = steps.compactMap { text.range(of: $0)?.lowerBound }
        return at.count == steps.count && at == at.sorted() && steps.allSatisfy { text.components(separatedBy: $0).count == 2 }
    }
    let teardown = ["AudioOutputUnitStop(unit)", "AudioUnitUninitialize(unit)", "AudioComponentInstanceDispose(unit)"]
    check("MicrophoneInput.shutDownUnit: anhalten vor dem Abbau von Callback und Unit (sonst Absturz im CoreAudio-IO-Thread)",
          ordered(body("private func shutDownUnit()"), teardown))
    check("Angehalten wird die Unit nur dort",
          capture.components(separatedBy: "AudioOutputUnitStop(").count == 2 && capture.components(separatedBy: "AudioUnitUninitialize(").count == 2)
    check("MicrophoneInput.stop: erst anhalten, dann den Rest übergeben, dann den Empfänger lösen",
          ordered(body("func stop()"), ["shutDownUnit()", "deliver(all: true)", "handler = nil"]))
    check("AudioCapture.stopEngine: genau ein stop(), danach erst der Filterrest",
          ordered(body("private func stopEngine()"), ["input?.stop()", "resampler?.flush()"]))
    // Regression Bluetooth-Knacken (25.12.2026): Eine AVAudioEngine öffnet zum Mikrofon immer auch das Standard-Ausgabegerät.
    check("Aufnahme ohne AVAudioEngine, Ausgang der Unit ausgeschaltet",
          !capture.contains("AVAudioEngine(") && !capture.contains(".inputNode")
          && capture.contains("kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0)"))
    // Regression Listener-Leck (25.12.2026): CoreAudio gab als Block angemeldete Beobachter trotz `noErr` nie frei.
    let calls = capture.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
    check("Geräte-Beobachter: An- und Abmeldung mit derselben C-Funktion und Nummer, nie als Block",
          !calls.contains("PropertyListenerBlock")
          && calls.contains("AudioObjectAddPropertyListener(object, &address, Self.listener, UnsafeMutableRawPointer(bitPattern: number))")
          && calls.contains("AudioObjectRemovePropertyListener(entry.object, &entry.address, Self.listener, UnsafeMutableRawPointer(bitPattern: number))"))
    // Echte Anmeldung am Systemobjekt, ohne ein Gerät zu öffnen oder zu ändern.
    final class Marker { static var alive = 0; init() { Self.alive += 1 }; deinit { Self.alive -= 1 } }
    let before = AudioPropertyObserver.activeCount
    var registered = 0, activeDuring = 0
    for _ in 0..<8 {
        let marker = Marker()
        let observer = AudioPropertyObserver { withExtendedLifetime(marker) {} }
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices]
        where observer.observe(AudioObjectID(kAudioObjectSystemObject), selector) { registered += 1 }
        activeDuring += AudioPropertyObserver.activeCount - before
        observer.removeAll()
    }
    check("Geräte-Beobachter: 8 Runden mit 24 Anmeldungen, danach ist jeder Empfänger freigegeben",
          registered == 24 && activeDuring == 8 && AudioPropertyObserver.activeCount == before && Marker.alive == 0, "\(Marker.alive) übrig")
}

print("Mikro: \(checks) Prüfungen, \(failures) Fehler")
try? FileManager.default.removeItem(at: root)
exit(failures == 0 ? 0 : 1)
