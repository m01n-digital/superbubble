import Cocoa
import AVFoundation

/// Der Diktier-Ablauf als eine einzige Zustandsmaschine – es gibt nie zwei Aufnahmen oder Transkriptionen gleichzeitig:
///
///   idle ──Start──▶ starting ──erster Audiopuffer──▶ recording ──Stopp──▶ transcribing ──Ergebnis/Fehler──▶ idle
///            └──────────── Abbruch / Fehler ───────────────┴──────────────────────────────────────────────▶ idle
///
/// "starting" heißt: Mikrofon wird hochgefahren. Erst wenn es wirklich Daten liefert, wechselt der Zustand auf
/// "recording" und erst dann kommen Ton-Signal und Figur – was danach gesprochen wird, ist aufgenommen.
final class DictationController {
    enum State: String { case idle, starting, recording, transcribing }

    private(set) var state: State = .idle
    /// Letzter Fehler bzw. letzte Info für die Anzeige im Menü.
    private(set) var lastError: String?
    private(set) var lastInfo: String?
    private(set) var lastStartLatencyMs: Double?
    private(set) var transcriptionStarted: CFTimeInterval = 0

    var onChange: (() -> Void)?
    /// Wie ein Diktat geendet hat (für die kurze Reaktion der Figur). Wird unmittelbar VOR dem Wechsel nach `idle`
    /// aufgerufen, also nach dem Einfügen des Textes – es verzögert nichts.
    enum Outcome: String { case success, empty, failed }
    var onOutcome: ((Outcome) -> Void)?
    /// Die Einrichtung soll geöffnet werden (Modell oder Berechtigung fehlt).
    var onNeedsSetup: (() -> Void)?
    /// Das Mikrofon ist nicht nutzbar oder mitten im Diktat ausgefallen. Der Bool sagt, ob bereits Gesprochenes gerettet
    /// wird (dann läuft direkt danach die Transkription). Ohne Rettung ist der Zustand beim Aufruf schon `idle` und
    /// `lastError` gesetzt (in der Regel `menuMessage()`); mit Rettung kommt der Aufruf unmittelbar vor dem Wechsel nach
    /// `transcribing`, `lastInfo` trägt dann `menuMessage(savedSpeech: true)`.
    /// Dritter Fall, vorläufige Warnung: Das Mikrofon liefert mitten im Diktat nur digitale Stille, ist laut Geräteprüfung
    /// aber nutzbar. Dann kommt `(.noSignal, false)` im Zustand `recording`, die Aufnahme läuft weiter und `lastError`
    /// trägt die Meldung, bis `onMicrophoneWarningResolved` sie aufhebt oder das Diktat endet.
    var onMicrophoneWarning: ((MicrophoneProblem, Bool) -> Void)?
    /// Nach einer vorläufigen Warnung liefert das Mikrofon wieder ein Signal: Warnung ausblenden, das Diktat läuft weiter.
    var onMicrophoneWarningResolved: (() -> Void)?
    /// Die Aufnahme startet, aber der Systemstandard nimmt statt des gewählten Mikrofons (dieser Name) auf.
    var onMicrophoneFallback: ((String) -> Void)?
    /// LAB: „Schreien GROSSSCHREIBEN“ (Menü, Standard an). Aus -> keine Schrei-Fenster an die Engine, Text wie bisher.
    var shoutUppercaseEnabled: () -> Bool = { true }
    /// LAB: „Zwischenablage nach Einfügen wiederherstellen“ (Standard aus). Gilt nur für frische Diktate, die wirklich
    /// eingefügt wurden; nie für „Erneut transkribieren“ aus der History und nie in den „kopiert“-Fällen.
    var restoreClipboardEnabled: () -> Bool = { false }

    let sounds: SoundEffects
    private let playStartSound: () -> Bool
    private let playDoneSound: () -> Void
    static let trailingSilenceSamples = 4000   // 250 ms bei 16 kHz
    let stopTailDelay: TimeInterval
    /// Während des Nachlaufs bleibt der Zustand recording. Auch ein fehlendes Einfügeziel ist endgültig.
    private var pendingStop: (timer: DispatchWorkItem, target: PasteService.Target?)?
    private let microphonePreflight: () -> MicrophonePreflight
    private let microphoneAuthorization: () -> AVAuthorizationStatus
    private let mediaDuckDelay: TimeInterval
    /// Weg des gerade gespielten Starttons (nil = unbekannt).
    private let startSoundRoute: () -> SoundEffects.PlaybackRoute?
    /// Obergrenze für die gemeldete Geräte-Latenz beim Stummschalten nach dem Startton.
    static let maxDuckLatency: TimeInterval = 0.35
    private var pendingDuck: DispatchWorkItem?
    let media: MediaDucking
    let restricted: Bool
    var muteMediaEnabled: () -> Bool = { false }
    var mode: DictationMode = .automatic
    /// Füllwörter entfernen (Einstellung). Die Sprache dafür kommt aus dem jeweiligen Transkriptionsauftrag.
    var fillerCleanupEnabled: () -> Bool = { false }

    let audio = AudioCapture()
    let whisper: WhisperService
    let models: ModelStore
    let history: HistoryStore

    private var recordingStart: CFTimeInterval = 0
    private var startRequested: CFTimeInterval = 0
    private var activityToken: NSObjectProtocol?
    private var jobID = 0
    private let textTransform: ((String) -> String)?

    // Zustand der Diktier-Taste innerhalb eines Tastendrucks
    private var pressStartedRecording = false
    private var pressShouldStop = false
    /// So lange nach dem Drücken gilt eine weitere Taste als Tastenkürzel (⌘C), danach als Teil des Diktats.
    static let chordWindow: TimeInterval = 0.35
    /// Start über eine einzelne Modifikatortaste, den das Mikrofon blockiert hat: Meldung und Warnung warten, bis klar ist,
    /// ob der Druck ein Tastenkürzel wird (dann entfallen sie) oder ein Diktat (Loslassen bzw. Halten über `chordWindow`).
    private var deferredBlockedStart: (problem: MicrophoneProblem, message: String, timer: DispatchWorkItem)?
    /// Läuft die vorläufige Warnung „kein Signal“ der laufenden Aufnahme (siehe `onMicrophoneWarning`)?
    private var silenceWarningActive = false

    /// Zwischenablage für die Auslieferung: im normalen Betrieb `.general`, in Testläufen eine eigene (`TestRunIsolation`).
    let pasteboard: NSPasteboard

    init(whisper: WhisperService, models: ModelStore, history: HistoryStore, textTransform: ((String) -> String)? = nil,
         restricted: Bool = false, media: MediaDucking? = nil, pasteboard: NSPasteboard = .general,
         mediaDuckDelay: TimeInterval = SoundEffects.startDuration + 0.010, playStartSound: (() -> Bool)? = nil,
         microphonePreflight: (() -> MicrophonePreflight)? = nil, microphoneAuthorization: (() -> AVAuthorizationStatus)? = nil,
         stopTailDelay: TimeInterval = 0.15, playDoneSound: (() -> Void)? = nil,
         startSoundRoute: (() -> SoundEffects.PlaybackRoute?)? = nil) {
        self.restricted = restricted
        self.media = media ?? MediaDucking(restricted: restricted)
        let sounds = SoundEffects(restricted: restricted)
        self.sounds = sounds
        self.playStartSound = playStartSound ?? { sounds.play(.start) }
        self.playDoneSound = playDoneSound ?? { sounds.play(.done) }
        self.startSoundRoute = startSoundRoute ?? { sounds.lastRoute(.start) }
        self.stopTailDelay = stopTailDelay
        self.mediaDuckDelay = mediaDuckDelay
        let capture = audio
        self.microphonePreflight = microphonePreflight ?? {
            MicrophoneDevice.livePreflight(selectedUID: capture.microphoneUID(), selectedName: capture.microphoneName())
        }
        self.microphoneAuthorization = microphoneAuthorization ?? { AVCaptureDevice.authorizationStatus(for: .audio) }
        self.whisper = whisper
        self.models = models
        self.history = history
        self.textTransform = textTransform
        self.pasteboard = pasteboard
        whisper.onStateChange = { [weak self] in self?.onChange?() }
        audio.onFirstBuffer = { [weak self] in self?.microphoneIsLive() }
        audio.onFailure = { [weak self] message in self?.recordingFailed(message) }
        audio.onSilentInput = { [weak self] _ in self?.microphoneWentSilent() }
        audio.onSignalRecovered = { [weak self] in self?.microphoneSignalRecovered() }
    }

    var elapsedTranscriptionSeconds: Int {
        state == .transcribing ? Int(CACurrentMediaTime() - transcriptionStarted) : 0
    }

    private func changed() { onChange?() }

    private func setIdle(error: String? = nil, info: String? = nil) {
        state = .idle
        // Ein Fehler beendet auch jede vorläufige Zusage (z. B. „Bereits Gesprochenes wird eingefügt.“ einer Rettung).
        if let e = error { lastError = e; lastInfo = nil; NSLog("Superbubble: \(e)") }
        if let i = info { lastInfo = i }
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
        changed()
    }

    // MARK: Diktier-Taste

    /// Zähler für die Laufzeitdiagnose: wie oft die Diktier-Taste tatsächlich angekommen ist.
    private(set) var hotkeyPressCount = 0

    /// `modifierOnly`: die Diktier-Taste ist eine einzelne Modifikatortaste (⌘ rechts, ⌥ rechts, ⌃ rechts, Fn), auf die ein
    /// Tastenkürzel wie ⌘C folgen kann. Blockiert das Mikrofon den Start, wartet die Warnung dann auf die Entscheidung.
    func hotkeyPressed(modifierOnly: Bool = false) {
        hotkeyPressCount += 1
        pressStartedRecording = false
        pressShouldStop = false
        guard pendingStop == nil else { return }   // auch keinen Ton ins laufende Mikrofon spielen
        switch state {
        case .idle:
            startRecording(deferBlockedWarning: modifierOnly)
            pressStartedRecording = (state == .starting || state == .recording)
        case .starting, .recording:
            if mode == .toggleOnly { stopRecordingAndTranscribe() } else { pressShouldStop = true }
        case .transcribing:
            // Keine zweite Aufnahme, solange noch gerechnet wird.
            sounds.play(.busy)
        }
    }

    func hotkeyReleased(heldSeconds: Double, chord: Bool) {
        defer { pressStartedRecording = false; pressShouldStop = false }
        guard pendingStop == nil else { return }
        // Blockierter Start: ohne Kürzel war es ein Diktat-Versuch (Kurztipp), die Warnung kommt jetzt.
        resolveDeferredBlockedStart(warn: !chord)
        if pressStartedRecording {
            if mode != .toggleOnly && chord && heldSeconds < 0.45 {
                cancelRecording(silent: true)          // war ein Tastenkürzel, kein Diktat
            } else if mode.stopsOnRelease(duration: heldSeconds) {
                stopRecordingAndTranscribe()           // gedrückt halten = sprechen, loslassen = fertig
            }
            // kurzer Tipp: Aufnahme läuft weiter bis zum nächsten Tipp
        } else if pressShouldStop && !chord {
            stopRecordingAndTranscribe()
        }
    }

    /// Andere Taste während des Haltens: war die Aufnahme gerade erst durch diesen Druck gestartet, ist es ein Tastenkürzel.
    func hotkeyChord() {
        // Ein Kürzel nach dem Stopp-Wunsch darf das fertige Diktat nicht verwerfen.
        guard pendingStop == nil else { return }
        resolveDeferredBlockedStart(warn: false)   // Tastenkürzel statt Diktat: der blockierte Start bleibt still
        if mode != .toggleOnly, pressStartedRecording, state == .starting || state == .recording,
           CACurrentMediaTime() - startRequested < Self.chordWindow {
            cancelRecording(silent: true)
            pressStartedRecording = false
        }
    }

    func escapePressed() {
        resolveDeferredBlockedStart(warn: false)
        if state == .starting || state == .recording { cancelRecording(silent: false) }
    }

    /// Der laufende Tastendruck gehört nicht mehr dem Diktat (z. B. ⌥ rechts dient jetzt dem Umziehen der Figur): es
    /// folgen weder Kürzel noch Loslassen, eine zurückgestellte Warnung entfällt.
    func hotkeyPressAbsorbed() {
        resolveDeferredBlockedStart(warn: false)
    }

    /// Zurückgestellte Warnung eines blockierten Starts auslösen (`warn`) oder still verwerfen. Ohne Zurückstellung wirkungslos.
    private func resolveDeferredBlockedStart(warn: Bool) {
        guard let pending = deferredBlockedStart else { return }
        deferredBlockedStart = nil
        pending.timer.cancel()
        guard warn, state == .idle else { return }
        setIdle(error: pending.message)
        onMicrophoneWarning?(pending.problem, false)
    }

    /// Das Mikrofon blockiert den Start. Sofort melden, außer der Start kam über eine einzelne Modifikatortaste: dann erst,
    /// wenn kein Tastenkürzel daraus wird (Loslassen ohne weitere Taste oder Halten über `chordWindow`).
    private func microphoneBlockedStart(_ problem: MicrophoneProblem, message: String, deferred: Bool) {
        guard deferred else {
            setIdle(error: message)
            onMicrophoneWarning?(problem, false)
            return
        }
        let timer = DispatchWorkItem { [weak self] in self?.resolveDeferredBlockedStart(warn: true) }
        deferredBlockedStart = (problem, message, timer)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.chordWindow, execute: timer)
    }

    // MARK: Menü

    func toggleFromMenu() {
        switch state {
        case .idle: startRecording()
        case .starting, .recording: stopRecordingAndTranscribe()
        case .transcribing: sounds.play(.busy)
        }
    }

    func cancelFromMenu() {
        switch state {
        case .starting, .recording: cancelRecording(silent: false)
        case .transcribing: whisper.cancelCurrent()   // Aufnahme bleibt in der History erhalten
        case .idle: break
        }
    }

    // MARK: Aufnahme

    /// `deferBlockedWarning`: siehe `hotkeyPressed(modifierOnly:)`. Menü und andere Starts warnen sofort.
    private func startRecording(deferBlockedWarning: Bool = false) {
        // Gesperrte Testläufe öffnen nie ein Mikrofon. Ersetzt ein Prüfwerkzeug den Audiostart (`startOverrideForTest`),
        // darf die Kette trotzdem laufen: Ton, Medien und Einfügeziel bleiben durch `restricted` weiter gesperrt.
        guard state == .idle, !restricted || audio.startOverrideForTest != nil else { return }
        resolveDeferredBlockedStart(warn: false)   // ein neuer Start ersetzt eine noch wartende Warnung
        guard whisper.enginePath != nil else {
            setIdle(error: L10n.t("Die Sprach-Engine fehlt in dieser App"))
            return
        }
        guard models.usablePath != nil else {
            setIdle(error: L10n.t("Das Sprachmodell fehlt noch. Bitte in den Einstellungen laden."))
            onNeedsSetup?()
            return
        }
        switch microphoneAuthorization() {
        case .authorized:
            break
        case .notDetermined:
            setIdle(error: L10n.t("Das Mikrofon ist noch nicht freigegeben. Bitte in den Einstellungen erlauben."))
            onNeedsSetup?()
            return
        default:
            setIdle(error: L10n.t("Kein Mikrofonzugriff (Systemeinstellungen → Datenschutz & Sicherheit → Mikrofon)"))
            onNeedsSetup?()
            return
        }
        // Prüfung vor dem Start (nur lesend): ohne nutzbares Mikrofon gibt es keinen Startton, keine Aufnahme, keine Bubble.
        switch microphonePreflight() {
        case .blocked(let problem):
            microphoneBlockedStart(problem, message: problem.menuMessage(), deferred: deferBlockedWarning)
            return
        case .ok(let fallbackFrom):
            audio.preferSystemDefault = fallbackFrom != nil
            if let missing = fallbackFrom { onMicrophoneFallback?(missing) }
        }
        startRequested = CACurrentMediaTime()
        do {
            try audio.start()
        } catch {
            if case AudioCapture.CaptureError.noInputDevice = error {
                microphoneBlockedStart(.noDevice, message: "\(error)", deferred: deferBlockedWarning)
            } else {
                setIdle(error: "\(error)")
            }
            return
        }
        if activityToken == nil {
            activityToken = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "Superbubble Diktat")
        }
        // Erst jetzt sind Meldungen veraltet: ein zurückgestellter Start, den ⌘C verwirft, lässt sie unangetastet.
        lastError = nil
        lastInfo = nil
        recordingDidStart()
        // Engine schon jetzt anstoßen, damit das Modell während des Sprechens lädt.
        whisper.ensureRunning { [weak self] error in
            guard let self = self, let error = error, self.state == .starting || self.state == .recording else { return }
            self.lastError = "\(error)"
            self.changed()
        }
        changed()
    }

    func recordingDidStart() {
        cancelPendingDuck()
        silenceWarningActive = false
        state = .starting
    }

    /// Das Mikrofon liefert die ersten Daten: jetzt ist die App wirklich aufnahmebereit.
    private func microphoneIsLive() {
        guard state == .starting else { return }
        state = .recording
        recordingStart = CACurrentMediaTime()
        // Vor dem Startton fragen: Er kann das Gerät selbst wecken, stummzuschalten ist nur, was schon lief.
        let mediaPlaying = muteMediaEnabled() && media.isDefaultOutputRunning()
        let played = playStartSound()
        if mediaPlaying {
            if played {
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingDuck = nil
                    guard self.state == .recording, self.muteMediaEnabled() else { return }
                    self.media.begin()
                }
                pendingDuck = item
                DispatchQueue.main.asyncAfter(deadline: .now() + startDuckDelay(), execute: item)
            } else {
                media.begin()
            }
        }
        changed()
    }

    /// Wartezeit, bis der Startton wirklich verklungen ist. Läuft er über das Gerät, das gleich stumm wird, zählen dessen
    /// Vorlauf und Latenz mit (Bluetooth: über 100 ms), sonst schnitte die Stummschaltung ihn ab.
    private func startDuckDelay() -> TimeInterval {
        guard mediaDuckDelay > 0, let route = startSoundRoute(), route.playsOnDefaultOutput else { return mediaDuckDelay }
        return mediaDuckDelay + Double(route.leadingSilenceMs) / 1000 + min(Self.maxDuckLatency, media.defaultOutputLatencySeconds())
    }

    private func cancelPendingDuck() {
        pendingDuck?.cancel()
        pendingDuck = nil
    }

    private func stopAudio() -> AudioCapture.Result {
        pendingStop?.timer.cancel()
        pendingStop = nil
        pressStartedRecording = false
        pressShouldStop = false
        cancelPendingDuck()
        let result = audio.stop()
        media.restore()
        return result
    }

    private func recordingTarget() -> PasteService.Target? {
        if let pendingStop { return pendingStop.target }
        return restricted ? nil : PasteService.captureTarget()
    }

    /// Die Aufnahme ist nicht mehr zu retten (Mikrofon abgezogen, Engine startet nicht neu, Wächter gibt auf). Was bis
    /// dahin gesprochen wurde, geht nicht verloren: es wird wie beim normalen Stopp geprüft und transkribiert.
    private func recordingFailed(_ message: String) {
        guard state == .starting || state == .recording else { return }
        let wasLive = state == .recording
        let target = recordingTarget()
        let result = stopAudio()
        NSLog("Superbubble: Aufnahme abgebrochen: \(message)")
        // Kam nie ein Audiopuffer an, war das Mikrofon nicht getrennt, sondern von Anfang an ohne Signal.
        let problem = wasLive ? MicrophoneProblem.lost : deadSignalProblem()
        if wasLive, rescueSpeech(result, problem: problem, target: target) { return }
        setIdle(error: problem.menuMessage())
        onMicrophoneWarning?(problem, false)
    }

    /// Das Mikrofon liefert seit `AudioCapture.deadSignalHoldSeconds` nur digitale Stille. Erst die Geräteprüfung, dann
    /// die Entscheidung:
    /// - Ausfall bestätigt (Deckel zu, Gerät weg, stumm geschaltet): Aufnahme beenden. Enthält sie verwertbare Sprache
    ///   (gemessen an den endgültigen Samples), wird diese transkribiert.
    /// - Gerät laut Prüfung nutzbar (Sprechpause hinter einem Rausch-Gate, Stummtaste am Mikrofon): weiter aufnehmen und
    ///   nur vorläufig warnen. Kommt wieder ein Signal, hebt `microphoneSignalRecovered()` die Warnung auf.
    private func microphoneWentSilent() {
        guard state == .starting || state == .recording else { return }
        let problem: MicrophoneProblem
        if case .blocked(let blocked) = microphonePreflight() {
            problem = blocked
        } else if pendingStop != nil {
            // Der Stopp ist schon angefordert. Keine vorläufige Warnung mehr abwarten.
            problem = .noSignal
        } else {
            guard !silenceWarningActive else { return }
            silenceWarningActive = true
            if lastError == nil { lastError = MicrophoneProblem.noSignal.menuMessage() }   // ein Engine-Fehler bleibt stehen
            onMicrophoneWarning?(.noSignal, false)
            changed()
            return
        }
        let wasLive = state == .recording
        let target = recordingTarget()
        let result = stopAudio()
        if wasLive, rescueSpeech(result, problem: problem, target: target) { return }
        setIdle(error: problem.menuMessage())
        onMicrophoneWarning?(problem, false)
    }

    /// Nach einer vorläufigen Warnung liefert das Mikrofon wieder ein Signal: Warnung und Meldung aufheben, weiter aufnehmen.
    private func microphoneSignalRecovered() {
        guard silenceWarningActive, state == .starting || state == .recording else { return }
        silenceWarningActive = false
        if lastError == MicrophoneProblem.noSignal.menuMessage() { lastError = nil }
        onMicrophoneWarningResolved?()
        changed()
    }

    /// Grund für ein totes Signal: Die Prüfung vor dem Start kennt Deckel, Stummschaltung und fehlendes Gerät; sieht sie
    /// nichts davon, liefert das Mikrofon schlicht kein Signal.
    private func deadSignalProblem() -> MicrophoneProblem {
        if case .blocked(let problem) = microphonePreflight() { return problem }
        return .noSignal
    }

    /// Rettet bereits Gesprochenes nach einem Mikrofonausfall mit derselben Sprach-Prüfung wie beim normalen Stopp.
    /// true = erledigt (Transkription läuft oder das Speichern ist gescheitert und gemeldet), false = keine verwertbare Sprache.
    private func rescueSpeech(_ result: AudioCapture.Result, problem: MicrophoneProblem, target: PasteService.Target?) -> Bool {
        lastStartLatencyMs = result.startLatencyMs
        let duration = CACurrentMediaTime() - recordingStart
        guard case .speech(let midPeak) = Self.speechCheck(samples: result.samples16k, duration: duration) else { return false }
        let message = problem.menuMessage(savedSpeech: true)
        let started = saveAndTranscribe(result, midPeak: midPeak, duration: duration, target: target) {
            self.lastInfo = message
            self.onMicrophoneWarning?(problem, true)
        }
        if !started { onMicrophoneWarning?(problem, false) }
        return true
    }

    func cancelRecording(silent: Bool) {
        guard state == .starting || state == .recording else { return }
        _ = stopAudio()
        if !silent { sounds.play(.cancel) }
        setIdle(info: silent ? nil : L10n.t("Aufnahme abgebrochen"))
    }

    /// Rechner geht schlafen o. Ä.: laufende Aufnahme verwerfen, laufende Transkription weiterlaufen lassen.
    func systemInterrupted() {
        if state == .starting || state == .recording {
            _ = stopAudio()
            setIdle(info: L10n.t("Aufnahme wegen Ruhezustand verworfen"))
        } else {
            media.restore()
        }
    }

    private func stopRecordingAndTranscribe() {
        guard pendingStop == nil, state == .starting || state == .recording else { return }
        cancelPendingDuck()   // Aktives Ducking bleibt bis zum Audiostopp bestehen.
        let target = recordingTarget()
        guard state == .recording, stopTailDelay > 0 else {
            finishRecording(target: target)
            return
        }
        let timer = DispatchWorkItem { [weak self] in
            guard let self, let stop = self.pendingStop, self.state == .recording else { return }
            self.finishRecording(target: stop.target)
        }
        pendingStop = (timer, target)
        DispatchQueue.main.asyncAfter(deadline: .now() + stopTailDelay, execute: timer)
    }

    private func finishRecording(target: PasteService.Target?) {
        let wasLive = state == .recording
        let result = stopAudio()
        lastStartLatencyMs = result.startLatencyMs
        guard wasLive else {
            setIdle(info: L10n.t("Das Mikrofon war noch nicht bereit. Nichts aufgenommen."))
            return
        }
        let duration = CACurrentMediaTime() - recordingStart
        let check = Self.speechCheck(samples: result.samples16k, duration: duration)
        if check == .tooShort {
            setIdle(info: L10n.t("Zu kurz. Nichts transkribiert."))
            return
        }
        // Totes Mikrofon: die ganze Aufnahme war digitale Stille. Das ist kein leises Diktat, sondern ein Gerätefehler
        // (kurze Diktate unter `AudioCapture.deadSignalHoldSeconds`, die die Live-Überwachung noch nicht gemeldet hat).
        if result.maxRMS <= AudioCapture.deadSignalRMSThreshold {
            let problem = deadSignalProblem()
            setIdle(error: problem.menuMessage())
            onMicrophoneWarning?(problem, false)
            return
        }
        guard case .speech(let midPeak) = check else {
            onOutcome?(.empty)
            setIdle(info: L10n.t("Keine Sprache erkannt. Nichts transkribiert."))
            return
        }
        playDoneSound()
        saveAndTranscribe(result, midPeak: midPeak, duration: duration, target: target)
    }

    /// Ergebnis der Sprach-Prüfung einer Aufnahme (Schwellen wie im Original).
    enum SpeechCheck: Equatable { case tooShort, noSpeech, speech(midPeak: Int32) }

    /// Enthält die Aufnahme verwertbare Sprache? Gilt für den normalen Stopp und für die Rettung nach einem Mikrofonausfall.
    static func speechCheck(samples: [Int16], duration: Double) -> SpeechCheck {
        guard samples.count > 4000, duration >= 0.25 else { return .tooShort }
        let trim = min(1600, samples.count / 4)
        let midSlice = samples[trim..<(samples.count - trim)]
        var midPeak: Int32 = 0
        for s in midSlice {
            let a = abs(Int32(s))
            if a > midPeak { midPeak = a }
        }
        let windowSize = 800
        var activeSpeechWindows = 0
        var idx = midSlice.startIndex
        while idx + windowSize <= midSlice.endIndex {
            var sumSq: Double = 0
            for j in idx..<(idx + windowSize) {
                let v = Double(samples[j])
                sumSq += v * v
            }
            if sqrt(sumSq / Double(windowSize)) >= 85.0 { activeSpeechWindows += 1 }
            idx += windowSize
        }
        guard midPeak >= 600, activeSpeechWindows >= 2 else { return .noSpeech }
        return .speech(midPeak: midPeak)
    }

    /// Verstärkt leise Sprache, speichert die Aufnahme und startet die Transkription. `announce` läuft, sobald die
    /// Aufnahme sicher auf der Platte liegt, unmittelbar vor dem Wechsel nach `transcribing`.
    /// false = die Aufnahme konnte nicht gespeichert werden (Zustand `idle`, `lastError` gesetzt).
    @discardableResult
    private func saveAndTranscribe(_ result: AudioCapture.Result, midPeak: Int32, duration: Double, target: PasteService.Target?,
                                   announce: (() -> Void)? = nil) -> Bool {
        var samples = result.samples16k
        if midPeak < 12000 {
            let gain = min(5.0, 16000.0 / Double(midPeak))
            for i in 0..<samples.count {
                samples[i] = Int16(max(-32767.0, min(32767.0, Double(samples[i]) * gain)))
            }
        }
        let id = "\(Int(Date().timeIntervalSince1970 * 1000))"
        let wavURL = history.newRecordingURL(id: id)
        // Sprachprüfung und Schrei-Fenster beziehen sich ausschließlich auf die Aufnahme.
        let shout = shoutUppercaseEnabled() ? result.shoutIntervals : []
        samples.append(contentsOf: repeatElement(0, count: Self.trailingSilenceSamples))
        guard AudioCapture.writeWAV(samples: samples, sampleRate: 16000, to: wavURL) else {
            setIdle(error: L10n.t("Die Aufnahme konnte nicht gespeichert werden"))
            return false
        }
        announce?()
        transcribe(wavURL: wavURL, id: id, duration: duration, midPeak: midPeak, target: target, existingEntry: false, shout: shout)
        return true
    }

    // MARK: Transkription

    private func transcribe(wavURL: URL, id: String, duration: Double, midPeak: Int32, target: PasteService.Target?, existingEntry: Bool,
                            shout: [ClosedRange<Double>] = []) {
        state = .transcribing
        transcriptionStarted = CACurrentMediaTime()
        jobID += 1
        let job = jobID
        if activityToken == nil {
            activityToken = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "Superbubble Transkription")
        }
        changed()

        let t0 = transcriptionStarted
        whisper.transcribeWithLanguage(wavURL: wavURL, audioSeconds: duration, shoutIntervals: shout) { [weak self] result in
            guard let self = self, self.jobID == job, self.state == .transcribing else { return }
            let ms = Int((CACurrentMediaTime() - t0) * 1000)
            // Nichts verwerfen: Aufnahme bleibt als fehlgeschlagener Eintrag in der History und kann erneut transkribiert werden.
            // Das gilt auch für `repetitionLoop` (Wiederholungsschleife in beiden Läufen): der Schleifen-Text kommt hier
            // gar nicht an, es wird nichts eingefügt und die Zwischenablage bleibt unberührt.
            let failed: (WhisperService.WhisperError) -> Void = { error in
                let note = "\(error)"
                if existingEntry {
                    self.history.update(id: id) {
                        $0.note = note
                        $0.processingMs = ms
                        if $0.status == .failed, $0.text.isEmpty, let partial = error.partialText { $0.text = partial }
                    }
                } else {
                    self.history.add(HistoryEntry(id: id, timestamp: Date(), durationSeconds: duration, processingMs: ms, text: error.partialText ?? "",
                                                  wavFile: wavURL.lastPathComponent, status: .failed, note: note))
                }
                self.onOutcome?(.failed)
                self.setIdle(error: L10n.f("%@. Die Aufnahme liegt in der History und kann erneut transkribiert werden.", note))
            }
            switch result {
            case .failure(let error):
                failed(error)
            case .success(let transcription):
                let rawText = transcription.text
                // Füllwörter (nur wenn eingeschaltet) in genau der Sprache, die dieser Auftrag an Whisper geschickt hat.
                let usedLanguage = transcription.language
                let input = self.fillerCleanupEnabled()
                    ? TextCleanup.apply(Self.stripOuterGuillemets(rawText), language: usedLanguage) : rawText
                let transformed = self.textTransform?(input) ?? Self.stripOuterGuillemets(input)
                let cleaned = transformed.trimmingCharacters(in: .whitespacesAndNewlines)
                if DictationController.isHallucination(cleaned, midPeak: midPeak) {
                    // Zweitlauf nach erkannter Schleife ohne verwertbaren Text: der erste Lauf hat Sprache gehört, die
                    // Aufnahme ist also nicht still. Sie wird nicht gelöscht, sondern wie bei der Schleife in beiden
                    // Läufen als erneut transkribierbarer Fehler-Eintrag behalten.
                    if transcription.afterLoop {
                        failed(.repetitionLoopDetected)
                        return
                    }
                    if existingEntry {
                        self.history.update(id: id) { $0.note = L10n.t("Kein verwertbarer Text erkannt"); $0.processingMs = ms }
                    } else {
                        try? FileManager.default.removeItem(at: wavURL)
                    }
                    self.onOutcome?(.empty)
                    self.setIdle(info: L10n.t("Kein verwertbarer Text erkannt"))
                    return
                }
                if existingEntry {
                    self.history.update(id: id) { $0.text = cleaned; $0.status = .ok; $0.note = nil; $0.processingMs = ms }
                } else {
                    self.history.add(HistoryEntry(id: id, timestamp: Date(), durationSeconds: duration, processingMs: ms, text: cleaned,
                                                  wavFile: wavURL.lastPathComponent, status: .ok, note: nil))
                }
                // Sofort ausliefern – keine Mindestdauer, keine Verzögerung.
                let outcome = self.deliver(cleaned, to: target, existingEntry: existingEntry)
                self.onOutcome?(.success)
                self.setIdle(info: L10n.f("%@ · %.1f s Aufnahme, %d ms Transkription", outcome.message, duration, ms))
            }
        }
    }

    /// Liefert einen fertigen Text aus (immer über `pasteboard`). Zwischenablage nur bei frischem Diktat mit Ziel
    /// wiederherstellen (History-Retry: Text bleibt für ⌘V liegen).
    func deliver(_ text: String, to target: PasteService.Target?, existingEntry: Bool) -> PasteService.Outcome {
        let restore = !existingEntry && target != nil && restoreClipboardEnabled()
        return PasteService.deliver(text, to: target, restoreClipboard: restore, pasteboard: pasteboard)
    }

    var lastDictation: HistoryEntry? {
        history.entries.first { $0.status == .ok && !$0.text.isEmpty }
    }

    @discardableResult
    func repasteLast() -> PasteService.Outcome? {
        guard let entry = lastDictation else { return nil }
        let target = restricted ? nil : PasteService.captureTarget()
        return deliver(entry.text, to: target, existingEntry: false)
    }

    /// Fehlgeschlagenen History-Eintrag erneut transkribieren. Das Ergebnis wird NICHT eingefügt, nur in die Zwischenablage gelegt.
    func retry(entryID: String) {
        guard state == .idle else { sounds.play(.busy); return }
        guard let entry = history.entry(id: entryID), let wav = history.wavURL(for: entry) else {
            lastError = L10n.t("Zu diesem Eintrag gibt es keine Aufnahme mehr")
            changed()
            return
        }
        lastError = nil
        lastInfo = nil
        transcribe(wavURL: wav, id: entry.id, duration: entry.durationSeconds, midPeak: Int32.max, target: nil, existingEntry: true)
    }

    /// Test-/Entwicklungsweg (`--transkribiere <wav>`): schickt eine vorhandene 16-kHz-WAV durch denselben Ablauf
    /// ab dem Ende der Aufnahme (Ziel merken, transkribieren, History, ausliefern).
    func transcribeFile(_ wav: URL) {
        guard state == .idle else { return }
        lastError = nil
        lastInfo = nil
        let id = "\(Int(Date().timeIntervalSince1970 * 1000))"
        let copyURL = history.newRecordingURL(id: id)
        do {
            try FileManager.default.copyItem(at: wav, to: copyURL)
        } catch {
            setIdle(error: L10n.f("Test-Aufnahme nicht lesbar: %@", error.localizedDescription))
            return
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: copyURL.path)[.size] as? NSNumber)?.doubleValue ?? 0
        let duration = max(0, (bytes - 44) / 32000)
        // Schrei-Fenster aus der Datei (dieselbe Verarbeitung wie das Mikrofon). Erneutes Transkribieren aus der History
        // (`retry`) nutzt keine Schrei-Fenster: die gespeicherte WAV ist verstärkt und taugt nicht als Lautstärke-Maß.
        let shout = shoutUppercaseEnabled() ? (AudioCapture.readWAV16(copyURL).map { AudioCapture.shoutIntervals(samples16k: $0) } ?? []) : []
        transcribe(wavURL: copyURL, id: id, duration: duration, midPeak: Int32.max, target: PasteService.captureTarget(), existingEntry: false, shout: shout)
    }

    /// Entfernt `»` am Anfang und `«` am Ende nur, wenn sonst keine Guillemets im Text stehen.
    static func stripOuterGuillemets(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.hasPrefix("»"), trimmed.hasSuffix("«") else {
            return trimmed
        }
        let inner = trimmed.dropFirst().dropLast()
        guard !inner.contains("»"), !inner.contains("«") else {
            return trimmed
        }
        return String(inner).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Halluzinationsfilter des Originals.
    private static func isHallucination(_ cleaned: String, midPeak: Int32) -> Bool {
        let strippedPunct = cleaned.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        let lower = cleaned.lowercased()
        let always: Set<String> = [
            "thanks for watching.", "thanks for watching!", "konec.", "konec",
            "danke fürs zuschauen!", "danke fürs zuschauen.", "vielen dank fürs zuschauen!", "vielen dank fürs zuschauen.",
            "untertitel der amara.org-community", "untertitel im auftrag des zdf für funk, 2017"
        ]
        let quiet: Set<String> = ["thank you.", "thank you", "vielen dank.", "vielen dank", "you", "bye."]
        let isSubtitleCredit = always.contains(lower) || lower.contains("amara.org") || lower.contains("im auftrag des zdf") || lower.contains("wdr mediagroup")
        let isQuiet = (midPeak < 2800) && quiet.contains(lower)
        return strippedPunct.isEmpty || isSubtitleCredit || isQuiet
    }

    deinit {
        pendingStop?.timer.cancel()
        cancelPendingDuck()
        media.restore()
    }

    func shutdown() {
        resolveDeferredBlockedStart(warn: false)
        if state == .starting || state == .recording {
            cancelRecording(silent: true)
        } else {
            media.restore()
            if audio.isRunning { _ = audio.stop() }
        }
        whisper.shutdown()
    }
}
