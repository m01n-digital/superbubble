import Cocoa
import AVFoundation
import MetalKit
import ServiceManagement

/// Aktivitätszustand der App. Die Figur leitet sich NUR daraus ab:
///   recording    -> sichtbar, sprachreaktiv (mitplappern)
///   transcribing -> sichtbar, nachdenklich, kein Lip-Sync (Entscheidung 17.11.2026)
///   hidden       -> abtauchen, danach Render-Stopp + orderOut. Es gibt keinen sichtbaren Idle-Modus und keinen Schalter dafür.
enum LabPhase: String {
    case hidden, recording, transcribing, holding

    static func resolve(recording: Bool, transcribing: Bool, holding: Bool) -> Self {
        if recording { return .recording }
        if transcribing { return .transcribing }
        return holding ? .holding : .hidden
    }
}

/// App-Identität von Superbubble (früher „Bubblehead Lab“). Der Typname bleibt aus Kompatibilität mit den Prüfwerkzeugen.
enum LabIdentity {
    static let appName = "Superbubble"
    static let bundleID = "com.m01n.superbubble"
    /// Ältere Apps, die parallel laufen können (Doppelaufnahme-Schutz): Original (WebKit) und die bisherige Lab-App.
    static let originalBundleID = "com.m01n.bubblehead"
    static let legacyLabBundleID = "com.m01n.bubblehead.lab"
    static var olderBundleIDs: [String] { [originalBundleID, legacyLabBundleID] }
    static let supportFolderName = "Superbubble"
    /// Weckruf einer zweiten Instanz an die laufende (main.swift postet, AppDelegate holt daraufhin sein Fenster nach vorn).
    static let reopenNotification = Notification.Name("com.m01n.superbubble.reopen")
    /// Datenordner der bisherigen Lab-App (nur Quelle der einmaligen, rein kopierenden Migration; sonst nie angefasst).
    static let legacyLabFolderName = "Bubblehead Lab"
    /// Datenordner der Original-App (wird nie gelesen oder beschrieben; nur als geschützter Ordner für `--daten`).
    static let originalFolderName = "Bubblehead"

    /// Nur für isolierte Testläufe (`--daten <ordner>`): eigener Datenordner statt des echten Superbubble-Ordners.
    static var supportDirOverride: URL?

    static var supportDir: URL {
        if let o = supportDirOverride { return o }
        return realSupportDir
    }

    private static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    }

    /// Der echte Datenordner von Superbubble (unabhängig von `--daten`).
    static var realSupportDir: URL { applicationSupport.appendingPathComponent(supportFolderName, isDirectory: true) }

    /// Echter Datenordner der bisherigen Lab-App (Migrationsquelle, 100 % read-only).
    static var legacyLabSupportDir: URL { applicationSupport.appendingPathComponent(legacyLabFolderName, isDirectory: true) }

    /// Ordner, die ein Testlauf (`--daten`) nie benutzen darf – zusätzlich zum eigenen echten Ordner.
    static var otherProtectedDirs: [URL] {
        [legacyLabSupportDir, applicationSupport.appendingPathComponent(originalFolderName, isDirectory: true)]
    }

    /// Kanonischer Vergleichspfad, auch für (noch) nicht existierende Pfade:
    /// 1. lexikalisch normieren (`.`/`..`, doppelte Schrägstriche),
    /// 2. den tiefsten tatsächlich existierenden Vorfahren suchen und per `realpath` kanonisch auflösen
    ///    (Symlinks, Firmlinks, auf der Platte gespeicherte Schreibweise),
    /// 3. die noch fehlenden Restkomponenten wieder anhängen,
    /// 4. Unicode kanonisch zusammensetzen und klein schreiben (macOS-Standardvolumes sind case-insensitiv).
    static func canonicalComparablePath(_ url: URL) -> String {
        // Komponente für Komponente von der Wurzel aus auflösen: `..` wirkt immer auf den bereits physisch
        // aufgelösten Elternordner (nie lexikalisch vor einem Symlink).
        let raw = url.path.isEmpty ? "/" : url.path
        var base = "/"
        if let r = realpath("/", nil) { base = String(cString: r); free(r) }
        var missing: [String] = []
        for c in raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            if c == "." { continue }
            if c == ".." {
                if !missing.isEmpty { missing.removeLast() }
                else { base = (base as NSString).deletingLastPathComponent; if base.isEmpty { base = "/" } }
                continue
            }
            if missing.isEmpty {
                let cand = (base == "/" ? "" : base) + "/" + c
                var st = stat()
                if lstat(cand, &st) == 0, let r = realpath(cand, nil) {
                    base = String(cString: r); free(r)
                } else {
                    missing.append(c)
                }
            } else {
                missing.append(c)
            }
        }
        // Bewusst als Zeichenkette zusammensetzen (siehe oben).
        var out = base
        for c in missing { out += (out.hasSuffix("/") ? "" : "/") + c }
        if out.count > 1 && out.hasSuffix("/") { out.removeLast() }
        return out.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// true nur für einen Ordner, der weder einer der geschützten Ordner ist noch in einem liegt noch einen enthält (auch nicht `/`).
    /// Geschützt: der echte Superbubble-Ordner sowie die Ordner der bisherigen Lab-App und des Originals.
    /// `protected`/`alsoProtected` sind nur für Prüfwerkzeuge austauschbar; im Betrieb immer die echten Ordner.
    static func isSeparateDataDir(_ dir: URL?, protected: URL = realSupportDir, alsoProtected: [URL] = otherProtectedDirs) -> Bool {
        guard let dir = dir else { return false }
        let d = canonicalComparablePath(dir)
        if d == "/" { return false }
        for p in [protected] + alsoProtected {
            let real = canonicalComparablePath(p)
            if d == real || d.hasPrefix(real + "/") || real.hasPrefix(d + "/") { return false }
        }
        return true
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, SettingsHost {
    private lazy var belly = BellyTray(restricted: launchOptions.isTestRun)
    private var bellyMonitor: Any?
    private var statusItem: NSStatusItem!
    private lazy var statusMenu: NSMenu = {
        let menu = AppMenus.statusMenu(statusMenuState(), actions: menuActions)
        menu.delegate = self
        return menu
    }()
    private(set) var overlay: OverlayController?
    private var rendererError: String?

    private let models: ModelStore
    private let history: HistoryStore
    private let dictionary: DictionaryStore
    private let whisper: WhisperService
    private let dictation: DictationController
    private let hotkey: HotkeyMonitor
    /// Einstellungsfenster (ersetzt Einrichtung und Wörterbuch). Jeder Testlauf (`isTestRun`) sperrt es: nichts wird verändert.
    private lazy var settingsWindow: SettingsWindowController = {
        let w = SettingsWindowController(host: self, models: models, dictionary: dictionary, locked: launchOptions.isTestRun,
                                         accessibilityTrusted: { [unowned self] in self.readAccessibilityTrust() },
                                         system: launchOptions.isTestRun ? .inert : .live)
        // Fenster zu: Dauer-Vorschau am echten Bildschirmrand sofort beenden (Zero-Idle).
        w.readMicrophones = { [weak self] in
            guard let self, !self.settingsLocked else { return [] }
            let devices = MicrophoneDevice.inputs()
            let uid = self.settingsDefaults.string(forKey: "microphoneUID")
            if let name = devices.first(where: { $0.uid == uid })?.name, name != self.settingsDefaults.string(forKey: "microphoneName") {
                self.settingsDefaults.set(name, forKey: "microphoneName")
            }
            return devices
        }
        w.onClose = { [weak self] in self?.settingsWindowDidClose() }
        return w
    }()
    /// Geführte Einrichtung (Sprachmodell → Mikrofon → Bedienungshilfen → Fertig). Jeder Testlauf sperrt sie (keine Systemdialoge).
    private lazy var onboardingWindow = OnboardingWindowController(host: self, models: models, locked: launchOptions.isTestRun,
                                                                   accessibilityTrusted: { [unowned self] in self.readAccessibilityTrust() },
                                                                   system: launchOptions.isTestRun ? .inert : .live,
                                                                   openSettings: { [unowned self] section in self.openSettingsFromOnboarding(section) })
    /// Weckruf einer zweiten Instanz (nur außerhalb von Testläufen registriert).
    private var reopenObserver: NSObjectProtocol?
    private lazy var historyWindow = HistoryWindowController(history: history, pasteboard: pasteboard,
                                                             onRetry: { [unowned self] id in self.dictation.retry(entryID: id) })
    /// Ziel aller Menüpunkte (Menüleiste, Kontextmenü der Figur, App-Hauptmenü).
    private let menuActions = MenuActions()
    /// Selbst-Updater. Jeder Testlauf (`isTestRun`): gesperrt, also kein Netzwerk, kein Zeitgeber, keine Defaults.
    private lazy var updates: UpdateCoordinator = {
        let running = AppUpdater.runningVersion
        let c = UpdateCoordinator(defaults: settingsDefaults, restricted: launchOptions.isTestRun) {
            AppUpdater(configuration: .production, currentVersion: running.version, currentBuild: running.build)
        }
        c.onChange = { [weak self] in self?.updatePhaseChanged() }
        c.onAutomaticFind = { [weak self] m in self?.automaticUpdateFound(m) }
        return c
    }()
    /// Installationsweg, nur bei Bedarf ermittelt (Probe-Ordner im Elternordner, deshalb nicht bei jeder Aktualisierung).
    private var updateInstallability: AppUpdater.Installability?
    var updatesForTest: UpdateCoordinator { updates }

    // Grafik-Demo: Folge von Schritten (Plappern, Schreien, Flüstern, Nachdenken), optional mit Abschluss-Reaktion.
    enum DemoStyle: String { case plappern, schreien, fluestern, denken }
    struct DemoStep {
        let style: DemoStyle
        let seconds: Double
        init(_ style: DemoStyle, _ seconds: Double) { self.style = style; self.seconds = seconds }
    }
    /// Ausdrucks-Tour: Schreien -> Flüstern -> Grübeln -> "Aha!".
    static let expressionTour: [DemoStep] = [.init(.schreien, 2.6), .init(.fluestern, 2.4), .init(.denken, 2.6)]
    /// Kurzer Ablauf mit leerem Ergebnis: Plappern -> Grübeln -> "Hä?".
    static let confusedTour: [DemoStep] = [.init(.plappern, 1.4), .init(.denken, 1.2)]

    private var demoSteps: [DemoStep] = []
    private var demoStepIndex = -1
    private var demoOutcome: BubbleSim.Reaction?
    private var demoStart: CFTimeInterval = 0
    private var demoWork: [DispatchWorkItem] = []
    /// Strikte Einmal-Timer für die Demo-Schritte (`asyncAfter` darf bis zu 10 % streuen; der Grafiktest braucht
    /// verlässliche Schrittgrenzen). Laufen nur während einer Demo.
    private var demoTimers: [DispatchSourceTimer] = []
    private var demoStyle: DemoStyle? { demoStepIndex >= 0 && demoStepIndex < demoSteps.count ? demoSteps[demoStepIndex].style : nil }
    private var demoRecording: Bool { demoStyle.map { $0 != .denken } ?? false }
    private var demoThinking: Bool { demoStyle == .denken }

    private var transcribingTimer: Timer?
    /// Name des Wunsch-Mikrofons, das beim letzten Start fehlte (aus `onMicrophoneFallback`).
    private var microphoneFallbackName: String?

    /// Mikrofon-Hinweis fürs Menü und die Diagnose. Läuft die letzte Aufnahme über den Systemstandard, weil das Wunsch-Mikrofon
    /// fehlte, wird es beim Namen genannt; sonst gilt der Hinweis der Aufnahme selbst (z. B. Gerät ließ sich nicht aktivieren).
    /// Gebunden an die Route des letzten Starts: nimmt das Wunsch-Mikrofon wieder auf, verschwindet der Hinweis von selbst.
    private var microphoneNotice: String? {
        if dictation.audio.microphoneRoute == .missing, let name = microphoneFallbackName {
            return L10n.f("Anderes Mikrofon aktiv: „%@“ ist nicht verfügbar.", name)
        }
        return dictation.audio.fallbackNotice
    }
    private var signalSource: DispatchSourceSignal?
    private var workspaceObservers: [NSObjectProtocol] = []
    /// Einstellungen dieser Instanz: normal `UserDefaults.standard` (= `com.m01n.superbubble`), in jedem Testlauf rein im
    /// Speicher (`MemoryDefaults`: liest und schreibt nie echte Defaults, keine Plist).
    private let settingsDefaults: UserDefaults
    var settingsDefaultsForTest: UserDefaults { settingsDefaults }
    private var selectedColorId: Int
    /// Wunschfarbe für Farb-ID 6 („Eigene Farbe“, Schlüssel `customColorHex`).
    private var customColor: CustomBubbleColor
    /// Bildschirm-Position der Figur (Standard: unten rechts). Unbekannte gespeicherte Werte fallen auf den Standard zurück.
    /// „Schreien GROSSSCHREIBEN“: Standard an, wird gemerkt; Grafiktest-Instanzen speichern nie (siehe restrictedTestInstance).
    private lazy var shoutSetting = ShoutUppercaseSetting(defaults: settingsDefaults, restricted: launchOptions.grafikTest)
    private lazy var positionSetting = PositionSetting(defaults: settingsDefaults, restricted: launchOptions.grafikTest)
    private lazy var selectedPosition: OverlayPosition = positionSetting.stored
    /// Gemerkter Bildschirm (Display-UUID, nil = Automatisch). Grafiktest-Instanzen speichern nie und lesen ihn auch nicht.
    private lazy var displaySetting = DisplaySetting(defaults: settingsDefaults, restricted: launchOptions.grafikTest)
    /// „Zwischenablage nach Einfügen wiederherstellen“: Standard aus; Testläufe (`isTestRun`) lesen und schreiben nie.
    private lazy var restoreClipboardSetting = RestoreClipboardSetting(defaults: settingsDefaults, restricted: launchOptions.isTestRun)
    /// App-Sprache (auto/de/en) und Diktier-Sprache (Whisper). Grafiktest-Instanzen lesen und speichern nie.
    private lazy var appLanguageSetting = AppLanguageSetting(defaults: settingsDefaults, restricted: launchOptions.grafikTest)
    /// Ab Werk gilt die Systemsprache; der Fenstertest bekommt keine Systemsprache (-> „Automatisch“), damit seine Bilder
    /// auf jedem Rechner gleich aussehen.
    private lazy var dictationLanguageSetting = DictationLanguageSetting(defaults: settingsDefaults, restricted: launchOptions.grafikTest,
                                                                         preferredLanguages: launchOptions.windowTest ? { [] } : { Locale.preferredLanguages })
    /// Autostart beim Anmelden (SMAppService.mainApp). Nie automatisch eingeschaltet; Testläufe (`isTestRun`) fassen ihn nie an.
    private lazy var launchAtLogin = LaunchAtLogin(restricted: launchOptions.isTestRun)
    /// LAB Optik & Licht: Lichtquelle, Götterspeise (an/aus, Gel-Dichte), Durchklick. Ab Werk alles wie bisher;
    /// Testläufe (`isTestRun`) lesen und speichern nie (immer Standard).
    private lazy var figureSizeSetting = FigureSizeSetting(defaults: settingsDefaults, restricted: launchOptions.isTestRun)
    private lazy var bezelShadowSetting = BezelShadowSetting(defaults: settingsDefaults, restricted: launchOptions.isTestRun)
    private lazy var lightModeSetting = LightModeSetting(defaults: settingsDefaults, restricted: launchOptions.isTestRun)
    private lazy var jellyGlassSetting = JellyGlassSetting(defaults: settingsDefaults, restricted: launchOptions.isTestRun)
    private lazy var jellyStrengthSetting = JellyStrengthSetting(defaults: settingsDefaults, restricted: launchOptions.isTestRun)
    private lazy var clickThroughSetting = ClickThroughSetting(defaults: settingsDefaults, restricted: launchOptions.isTestRun)
    private lazy var hoverPeekSetting = HoverPeekSetting(defaults: settingsDefaults, restricted: launchOptions.isTestRun)
    /// Freie 3D-Stile (Etappe 2): Stil (Standard „Klassisch“) und freie Position. Testläufe (`isTestRun`) lesen und speichern nie.
    private lazy var figureStyleSetting = FigureStyleSetting(defaults: settingsDefaults, restricted: launchOptions.isTestRun)
    private lazy var freePositionSetting = FreePositionSetting(defaults: settingsDefaults, restricted: launchOptions.isTestRun)
    private lazy var figureStyle: FigureStyle = figureStyleSetting.stored
    private lazy var freePosition: FreePosition = freePositionSetting.stored
    /// Live-Hintergrund für die freie Lichtbrechung: derselbe Hardware-Rahmen wie die Götterspeise (ohne eigenen Schalter:
    /// bei „Lichtbrechung“ ist die Brechung der Stil selbst). Ohne Freigabe/Unterstützung zeigt sie den deckenden Kristall-Look.
    private var freeBackdropEnabled: Bool { figureStyle.usesBackdropCapture && jellySupported }
    /// Live-Hintergrund für die Götterspeise (nur bei eingeschaltetem Effekt, erteiltem Recht und sichtbarer Figur; nie im Testlauf).
    private var backdropCapture: BackdropCapture?
    /// Leistungseinschätzung dieses Macs: Hardware einmal gelesen, Stromsparmodus bei jedem Abruf live.
    private var macAssessment: MacCapability.Assessment { MacCapability.current() }
    /// Götterspeise ist auf Apple Silicon ab 16 GiB verfügbar. Auf knappen Macs startet weder
    /// der Götterspeise-Shader noch die Bildschirmaufnahme, auch wenn der gespeicherte Schalter an ist.
    var effectiveJellyEnabled: Bool { jellyGlassSetting.isEnabled && jellySupported }
    /// Nur Prüfungen (Grafiktest): Hardwarefreigabe unabhängig von der echten Hardware erzwingen (nil = echt).
    var jellySupportOverrideForTest: Bool?
    private var jellySupported: Bool { jellySupportOverrideForTest ?? macAssessment.supportsJellyGlass }
    private var powerStateObserver: NSObjectProtocol?
    /// Letzter gemeldeter Zustand der Bildschirmaufnahme (für das Einstellungsfenster).
    private var captureLiveState: BackdropCapture.LiveState = .idle
    /// Nutzer hat „Zugriff erlauben …“ oder „Systemeinstellungen öffnen …“ geklickt: Hinweis auf möglichen Neustart zeigen.
    private var screenCaptureRequested = false
    private var screenCaptureRequestPending = false
    private var screenCaptureNotice: ScreenCaptureNotice?

    // Dauer-Vorschau am echten Bildschirmrand (Umschalter in „Figur & Aussehen“): Figur bleibt sichtbar, bis sie
    // ausgeschaltet, das Einstellungsfenster geschlossen, ein echtes Diktat gestartet oder der Mac schlafen gelegt wird.
    private(set) var edgePreviewActive = false
    /// Zuletzt am Rand gespielter Ausdruck (nil = ruhiges freundliches Plappern).
    private(set) var edgePreviewExpression: FigurePreviewController.Expression?
    private var edgePreviewStart: CFTimeInterval = 0
    /// Zwischenablage dieser Instanz: normal `.general`; jeder Testlauf eine eigene (System-Zwischenablage bleibt unberührt).
    private let pasteboard: NSPasteboard
    private var launchAtLoginError: String?
    private var screenObserver: NSObjectProtocol?

    private let launchOptions: LaunchOptions
    private var grafikTest: GrafikTest?

    init(options: LaunchOptions) {
        launchOptions = options
        let defaults = TestRunIsolation.defaults(testRun: options.isTestRun)
        settingsDefaults = defaults
        selectedColorId = CustomBubbleColor.validColorId(defaults.object(forKey: "colorId"))   // 0...6, sonst Lava
        customColor = CustomBubbleColor.stored(in: defaults)
        let support = LabIdentity.supportDir
        let models = ModelStore(labSupportDir: support, devOverridePath: options.modelPath, defaults: defaults)
        self.models = models
        // Testlauf mit eigenem `--daten`: jeder Datei-Zugriff bleibt ohne Links innerhalb dieses Ordners.
        history = HistoryStore(supportDir: support, readOnly: options.windowTest || options.grafikTest, containmentRoot: LabIdentity.supportDirOverride)
        let dictionary = DictionaryStore(supportDir: support, containmentRoot: LabIdentity.supportDirOverride)
        self.dictionary = dictionary
        whisper = WhisperService(modelPathProvider: { models.usablePath }, engineOverride: options.enginePath, port: options.isTestRun ? 19346 : WhisperService.port, promptProvider: { dictionary.currentPrompt() })
        whisper.usesCohere = { models.selectedModel == .cohere && !models.usesDevOverride }
        // Schleifen-Wächter: erkennt Wiederholungsschleifen der Engine, löst den Zweitlauf ohne Fenster-Kontext aus und
        // verhindert, dass Schleifen-Text ausgeliefert wird. Ins Protokoll geht nur der Kurzbefund ohne Diktatinhalt.
        whisper.loopGuard = { TranscriptGuard.verdict(text: $0, units: $1, contextFree: $2, firstPass: $3, cohere: $4)?.summary }
        let pb = TestRunIsolation.pasteboard(testRun: options.isTestRun)
        pasteboard = pb
        dictation = DictationController(whisper: whisper, models: models, history: history, textTransform: { dictionary.apply(to: $0) },
                                        restricted: options.isTestRun, pasteboard: pb)
        let storedKey = HotkeyMonitor.Key(rawValue: defaults.object(forKey: "hotkeyCode") as? Int ?? HotkeyMonitor.Key.rightCommand.rawValue)
        hotkey = HotkeyMonitor(key: storedKey ?? .rightCommand)
        if !options.isTestRun, let code = defaults.object(forKey: "hotkeyCustomKeyCode") as? Int, let keyCode = UInt16(exactly: code),
           let modifiers = defaults.object(forKey: "hotkeyCustomModifiers") as? UInt {
            hotkey.custom = CustomShortcut(keyCode: keyCode, modifiers: modifiers, name: defaults.string(forKey: "hotkeyCustomName") ?? "")
        }
        super.init()
    }

    var phase: LabPhase {
        let restingPreview = edgePreviewActive && dictation.state == .idle && !demoThinking
        return .resolve(recording: dictation.state == .recording || demoRecording || restingPreview,
                        transcribing: dictation.state == .transcribing || demoThinking,
                        holding: !escapeSuspended && figureStyle.supportsBellyTray && (belly.count > 0 || overlay?.bellyDragWake == true))
    }

    // MARK: Start / Ende

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Ordner-Isolation (`--daten`, `--ausgabe`, Testlauf ohne `--daten`) prüft main.swift schon vor dem Anlegen der Stores.
        if launchOptions.grafikTest, let raw = launchOptions.positionRaw, launchOptions.positionOverride == nil {
            let ids = OverlayPosition.allCases.map(\.rawValue).joined(separator: ", ")
            GrafikTest.writeFailure(options: launchOptions, message: "Unbekannte Position '\(raw)' (erlaubt: \(ids))")
            exit(64)
        }
        if launchOptions.grafikTest, let raw = launchOptions.customColorRaw, launchOptions.customColorOverride == nil {
            GrafikTest.writeFailure(options: launchOptions, message: "Ungültige eigene Farbe '\(raw)' (erwartet #RRGGBB)")
            exit(64)
        }
        if launchOptions.grafikTest, let bad = launchOptions.notchInvalid {
            GrafikTest.writeFailure(options: launchOptions, message: "Ungültige Notch-Angabe '\(bad)' (erwartet BxH, z. B. 186x38.5; B 40–600, H 10–80)")
            exit(64)
        }
        // Bewusst NICHT beim Start: kein Mikrofon, keine Sprach-Engine, kein Download, keine Systemabfrage, kein Dauer-Timer.
        L10n.select(appLanguageSetting.stored)
        whisper.languageProvider = { [weak self] in self?.dictationLanguageSetting.stored ?? .standard }
        setupMenuActions()
        NSApp.mainMenu = AppMenus.mainMenu(actions: menuActions)
        setupRenderer()
        setupStatusBar()

        dictation.onChange = { [weak self] in self?.dictationChanged() }
        dictation.shoutUppercaseEnabled = { [weak self] in self?.shoutSetting.isEnabled ?? true }
        dictation.mode = DictationMode(rawValue: settingsDefaults.string(forKey: "dictationMode") ?? "") ?? .automatic
        dictation.muteMediaEnabled = { [weak self] in self?.settingsDefaults.bool(forKey: "muteMediaWhileDictating") == true }
        dictation.sounds.enabled = { [weak self] in self?.settingsDefaults.object(forKey: "soundEffectsEnabled") as? Bool ?? true }
        dictation.fillerCleanupEnabled = { [weak self] in self?.settingsDefaults.bool(forKey: "removeFillerWords") == true }
        dictation.audio.microphoneUID = { [weak self] in self?.settingsDefaults.string(forKey: "microphoneUID") ?? "" }
        // Gemerkter Name des Wunsch-Mikrofons: der Ersatz-Hinweis nennt es beim Namen, auch wenn es gerade fehlt.
        dictation.audio.microphoneName = { [weak self] in self?.settingsDefaults.string(forKey: "microphoneName") ?? "" }
        dictation.restoreClipboardEnabled = { [weak self] in self?.restoreClipboardSetting.isEnabled ?? false }
        // Modell löschen: nie während eines Diktats; das gewählte Modell erst nach Beenden der eigenen Engine.
        models.deletionBlockedReason = { [weak self] in
            guard let self = self else { return nil }
            return self.dictation.state == .idle ? nil : L10n.t("Ein Diktat läuft")
        }
        models.onWillDeleteSelectedModel = { [weak self] in self?.whisper.shutdown() }
        // Kurze Reaktion der Figur auf das Ergebnis. Kommt nach dem Einfügen und vor dem Abtauchen; verzögert nichts.
        dictation.onOutcome = { [weak self] outcome in
            // Eine laufende Mikrofon-Warnung (gerettetes Diktat) behält das Gesicht: kein „Aha!“ unter dem roten Kreuz.
            guard self?.overlay?.microphoneWarningActive != true else { return }
            switch outcome {
            case .success: self?.overlay?.playReaction(.aha)
            case .empty, .failed: self?.overlay?.playReaction(.confused)
            }
        }
        // Mikrofon nicht nutzbar oder mitten im Diktat ausgefallen: tiefer Fehlerton (folgt dem Ton-Schalter), Figur grau mit
        // flachem rotem Kreuz und kurzem Label. Reihenfolge laut DictationController:
        // - ohne Rettung ist der Zustand schon `idle`, `applyPhase()` hat `setDrive(.none)` bereits gesetzt. Die Warnung startet
        //   danach, hält die Figur selbst oben (verborgen taucht sie auf) und taucht nach ≈3,1 s in den Zero-Idle ab. Weitere
        //   `setDrive(.none)` ändern nichts (gleicher Antrieb).
        // - mit Rettung kommt der Aufruf noch in `recording`, direkt danach `transcribing` -> `setDrive(.thinking)`. Das lässt die
        //   Warnung stehen; nur ein neues Diktat (`setDrive(.speaking)`) bricht sie ab.
        // - vorläufig (digitale Stille mitten im Diktat, Gerät laut Prüfung nutzbar): Aufruf in `recording`, die Aufnahme läuft
        //   weiter. Kommt wieder ein Signal, blendet `onMicrophoneWarningResolved` Kreuz und Label sofort aus.
        dictation.onMicrophoneWarning = { [weak self] problem, savedSpeech in
            guard let self = self else { return }
            NSLog("Superbubble: Mikrofon-Warnung \(problem)\(savedSpeech ? " (Gesprochenes wird gerettet)" : "")")
            self.dictation.sounds.play(.error)
            self.overlay?.showMicrophoneWarning(text: problem.shortLabel)
        }
        dictation.onMicrophoneWarningResolved = { [weak self] in
            NSLog("Superbubble: Mikrofon liefert wieder ein Signal, Warnung aufgehoben")
            self?.overlay?.cancelMicrophoneWarning()
        }
        // Wunsch-Mikrofon fehlt, der Systemstandard nimmt normal auf: nur ein Hinweis im Menü, kein Kreuz, kein Ausgrauen.
        dictation.onMicrophoneFallback = { [weak self] missingName in
            self?.microphoneFallbackName = missingName
        }
        dictation.onNeedsSetup = { [weak self] in
            guard let self = self, !self.launchOptions.isTestRun else { return }
            if self.onboardingStepsOpen { self.onboardingWindow.show() }
            else { self.settingsWindow.show(SettingsWindowController.initialSection(models: self.models)) }
        }
        models.onChange = { [weak self] in
            self?.modelStateChanged()
        }
        history.onChange = { [weak self] in
            self?.historyWindow.reload()
        }
        // Rechtsklick (oder ⌃-Klick) auf die sichtbare Figur: ruhiges Kontextmenü mit den letzten Diktaten.
        overlay?.contextMenuProvider = { [weak self] in self?.figureContextMenu() }
        // Einzelne Modifikatortaste: aus dem Druck kann noch ein Tastenkürzel (⌘C) werden. Blockiert das Mikrofon den Start,
        // wartet die Warnung deshalb auf Kürzel (entfällt), Loslassen oder längeres Halten (kommt).
        hotkey.onPress = { [weak self] in
            guard let self = self else { return }
            self.dictation.hotkeyPressed(modifierOnly: self.hotkey.isModifierOnly)
        }
        hotkey.onRelease = { [weak self] held, chord in self?.dictation.hotkeyReleased(heldSeconds: held, chord: chord) }
        hotkey.onChord = { [weak self] in self?.dictation.hotkeyChord() }
        hotkey.onEscape = { [weak self] action in
            switch action {
            case .cancelMove: _ = self?.overlay?.consumeEscapeForMove()
            case .cancelDictation: self?.dictation.escapePressed()
            default: break
            }
        }
        overlay?.onMovingChanged = { [weak self] _ in self?.updateEscapeCapture() }
        overlay?.hotkeyHandlesEscape = { [weak self] in self?.hotkey.isInstalled == true }
        // ⌥ + Ziehen (Umziehen) gegen die Diktier-Taste absichern: liegt der Zeiger auf der sichtbaren Figur, gehört ⌥ dem
        // Umziehen – ein ⌥-Rechts-Druck startet/stoppt dann kein Diktat, ⌥ neben gehaltener ⌘ Rechts/Fn ist kein Kürzel.
        hotkey.optionBelongsToMove = { [weak self] in self?.overlay?.pointerEngagedWithFigure ?? false }
        // Griff mit ⌥ (oder Umziehen begonnen), während die Diktier-Taste ⌥ Rechts schon gehalten wird: diesen Druck dem
        // Diktat entziehen (Loslassen beendet dann keine Aufnahme; sie läuft wie nach einem kurzen Tipp weiter).
        // Außerdem gehört ein gerade gehaltenes ⌥ ab jetzt bis zu seinem Loslassen dem Umziehen (kein Kürzel beim Loslassen,
        // auch wenn der Zeiger die Figur nach dem Absetzen schon verlassen hat).
        overlay?.onOptionDrag = { [weak self] in
            guard let self = self else { return }
            self.hotkey.noteOptionUsedForMove()
            if self.hotkey.custom == nil, HotkeyMonitor.doublesAsMoveModifier(self.hotkey.key), self.hotkey.isHeld,
               self.hotkey.absorbCurrentPress() {
                self.dictation.hotkeyPressAbsorbed()
            }
        }

        // Menü „Bildschirm“ aktuell halten (Bildschirm angeschlossen/abgesteckt, MacBook auf-/zugeklappt).
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.settingsWindow.refresh()
        }

        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.systemWillSleep()
        })
        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.escapeSuspended = false
            self?.updateEscapeCapture()
            self?.applyPhase()
        })
        // Die Original-App ist eine Menüleisten-App: für solche Apps verschickt macOS KEINE didLaunch/didTerminate-Mitteilungen.
        // Deshalb die Liste der laufenden Apps beobachten (KVO, kein Polling); sie ändert sich nur, wenn eine App startet oder endet.
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateHotkeyActivation() }
        }
        installDiagnosticsSignal()
        // Zweitstart (Programme/Spotlight/direkter Start): die zweite Instanz weckt diese hier. Nie in Testläufen.
        if !launchOptions.isTestRun {
            reopenObserver = DistributedNotificationCenter.default().addObserver(forName: LabIdentity.reopenNotification, object: nil, queue: .main) { [weak self] _ in
                self?.bringToFrontOrOpenWindow()
            }
        }
        updateHotkeyActivation()
        PasteService.testOnlyTargetBundleID = launchOptions.testOnlyTargetBundleID
        // Automatische Update-Prüfung: nie in Testläufen (dort ist der Updater zusätzlich gesperrt).
        if !launchOptions.isTestRun { updates.scheduleAutomaticChecks() }

        if launchOptions.grafikTest {
            if let overlay = overlay {
                if let c = launchOptions.colorOverride { overlay.colorId = c }   // nur für diesen Lauf, wird nicht gespeichert
                if let c = launchOptions.customColorOverride { overlay.customColor = c }
                // Grafiktest mit eigener Farbe: gezielt auf deren Pipelines warten, damit jeder Test-Frame sie benutzt
                // (die App selbst wartet nie, sie zeigt bis dahin die farblich nächste feste Farbe).
                if overlay.colorId == CustomBubbleColor.colorId && !overlay.renderer.waitForOwnColor() {
                    GrafikTest.writeFailure(options: launchOptions, message: "Shader der eigenen Farbe nicht verfügbar")
                    if !launchOptions.stay { exit(2) }
                }
                let test = GrafikTest(app: self, overlay: overlay, options: launchOptions)
                grafikTest = test
                test.start()
            } else {
                GrafikTest.writeFailure(options: launchOptions, message: rendererError ?? "Renderer nicht verfügbar")
                if !launchOptions.stay { exit(2) }
            }
        } else if let cancelAfter = launchOptions.modelTestCancelAfter {
            runModelTest(cancelAfter: cancelAfter)
        } else if launchOptions.windowTest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.runWindowTest() }
        } else if let wav = launchOptions.transcribeFile {
            // Test-/Entwicklungsweg: vorhandene WAV durch den echten Ablauf schicken.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.dictation.transcribeFile(URL(fileURLWithPath: wav))
            }
        } else if let seconds = launchOptions.testRecordSeconds {
            // Test-/Entwicklungsweg: echte Mikrofon-Aufnahme über denselben Weg wie der Menüpunkt.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.dictation.toggleFromMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                    guard let self = self, self.dictation.state == .starting || self.dictation.state == .recording else { return }
                    self.dictation.toggleFromMenu()
                }
            }
        } else if !launchOptions.noSetup, !launchOptions.isTestRun, onboardingStepsOpen {
            // Erststart/Einrichtung: der geführte Assistent, beim ersten offenen Schritt. Er fragt selbst nichts ab;
            // Systemabfragen und der Download kommen erst auf Klick.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.onboardingWindow.show() }
        } else if !launchOptions.noSetup, !launchOptions.isTestRun,
                  SettingsWindowController.needsAttention(models: models, engineAvailable: whisper.enginePath != nil) {
            // Nur noch die Sprach-Engine fehlt (Entwicklungsbuild): Einstellungen im passenden Bereich mit Hinweis.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self = self else { return }
                self.settingsWindow.show(SettingsWindowController.initialSection(models: self.models))
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        cleanup()
    }

    /// Räumt alles Eigene ab: Tasten-Monitor, Demo-Timer, Audio, eigene Sprach-Engine, Overlay.
    func cleanup() {
        if let monitor = bellyMonitor { NSEvent.removeMonitor(monitor); bellyMonitor = nil }
        belly.cleanup()
        escapeSuspended = true
        updateEscapeCapture()
        runningAppsObservation = nil
        if let o = reopenObserver { DistributedNotificationCenter.default().removeObserver(o) }
        reopenObserver = nil
        hotkey.stop()
        backdropCapture?.stop()   // LAB Götterspeise: Bildschirmaufnahme sofort beenden
        if let o = powerStateObserver { NotificationCenter.default.removeObserver(o) }
        powerStateObserver = nil
        cancelDemo(apply: false)
        endEdgePreview()
        transcribingTimer?.invalidate()
        transcribingTimer = nil
        models.cancelDownload()
        updates.shutdown()        // Update-Zeitgeber und laufende Update-Anfrage beenden
        dictation.shutdown()      // beendet nur die selbst gestartete Engine
        overlay?.forceHide()
        if launchOptions.isTestRun { pasteboard.releaseGlobally() }   // eigene Test-Zwischenablage wieder freigeben
    }

    private func setupRenderer() {
        guard let device = MTLCreateSystemDefaultDevice() else {
            rendererError = RendererError.noDevice.description
            return
        }
        guard let url = Bundle.main.url(forResource: "Shaders", withExtension: "metal") else {
            rendererError = RendererError.shaderSourceMissing("Shaders.metal").description
            return
        }
        do {
            let source = try String(contentsOf: url, encoding: .utf8)
            let renderer = try BubbleRenderer(device: device, shaderSource: source)
            let overlay = OverlayController(renderer: renderer, colorId: selectedColorId)
            overlay.customColor = customColor
            if selectedColorId == CustomBubbleColor.colorId || launchOptions.colorOverride == CustomBubbleColor.colorId {
                renderer.prepareOwnColor()   // Shader der eigenen Farbe im Hintergrund übersetzen, nicht im ersten Frame
            }
            // Grafiktest: immer die ausdrücklich genannte Position (`--position`), sonst unten rechts – nie die gespeicherte.
            overlay.figureSize = figureSizeSetting.stored
            overlay.freePosition = freePosition
            overlay.figureStyle = figureStyle
            overlay.onFreeMoved = { [weak self] p, uuid in self?.userMovedFreeFigure(to: p, display: uuid) }
            if figureStyle.isFreeFloating { renderer.prepareFreeStyles() }   // Shader im Hintergrund, nie im ersten Frame
            overlay.position = launchOptions.grafikTest ? (launchOptions.positionOverride ?? .standard) : selectedPosition
            // Grafiktest: MacBook-Notch nachstellen (`--notch`), damit oben-mitte auch ohne Notch-Display prüfbar ist.
            if launchOptions.grafikTest, let n = launchOptions.notchSimulation {
                overlay.notchProvider = { NotchGeometry.simulated(in: $0.frame, width: n.width, height: n.height) }
            }
            overlay.levelProvider = { [unowned self] in self.currentLevels() }
            overlay.freeVoiceProvider = { [unowned self] in self.currentFreeVoice() }
            overlay.onHidden = { [weak self] in self?.grafikTest?.overlayDidHide() }
            // Grafiktest: immer automatisch (Fokus-Bildschirm), nie der gemerkte Bildschirm der Lab-App.
            overlay.pinnedDisplayUUID = launchOptions.grafikTest ? nil : displaySetting.stored
            overlay.onUserMoved = { [weak self] p, uuid in self?.userMovedOverlay(to: p, display: uuid) }
            // LAB Optik & Licht (ab Werk: Standardlicht, klassisches Gel, kein Durchklick).
            overlay.applyOptics(lightMode: lightModeSetting.stored, jellyEnabled: effectiveJellyEnabled, jellyStrength: jellyStrengthSetting.value,
                            bezelShadow: bezelShadowSetting.value)
            overlay.clickThrough = clickThroughSetting.isEnabled
            overlay.clickThroughHoverPeek = hoverPeekSetting.isEnabled
            if !launchOptions.isTestRun {
                // Testläufe bekommen gar keine Aufnahme-Instanz: dort kann nichts ScreenCaptureKit erreichen.
                let capture = BackdropCapture(renderer: renderer, testRun: false, fps: { [weak self] in self?.macAssessment.recommendedCaptureFPS ?? 30 })
                capture.onLiveStateChanged = { [weak self] st in
                    self?.captureLiveState = st
                    self?.settingsWindow.refresh()
                }
                backdropCapture = capture
            }
            overlay.onPresenceChanged = { [weak self] _ in self?.updateBackdropCapture() }
            overlay.onPanelGeometryChanged = { [weak self] in self?.updateBackdropCapture() }
            // Ziel-Marke angelegt: Ausschlussliste der Aufnahme nachziehen, bevor sie je sichtbar wird.
            overlay.onOwnWindowsChanged = { [weak self] in self?.updateBackdropCapture() }
            // Space-Duck: Frische des Götterspeise-Hintergrunds nach einem Schreibtischwechsel (nil = keine laufende Aufnahme).
            overlay.backdropFrameClock = { [weak self] in
                guard let c = self?.backdropCapture, c.isRunning else { return nil }
                return c.lastDeliveredDisplayTime
            }
            // Stromsparmodus an/aus im laufenden Betrieb: Aufnahme-Bildrate (60/30 ↔ 20 Hz) und Hinweis sofort nachziehen.
            powerStateObserver = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { [weak self] _ in
                DispatchQueue.main.async { self?.powerStateChanged() }
            }
            self.overlay = overlay
            if !launchOptions.isTestRun {
                belly.onTension = {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                belly.onPop = { [weak self] in
                    NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                    guard let dictation = self?.dictation, dictation.state != .starting, dictation.state != .recording else { return }
                    dictation.sounds.play(.pop)
                }
                overlay.belly = belly
                belly.changed = { [weak self] in self?.applyPhase() }
                overlay.onBellyWakeChanged = { [weak self] in self?.applyPhase() }
                overlay.dragPasteboard = NSPasteboard(name: .drag)
                bellyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
                    let released = event.type == .leftMouseUp
                    guard let self, released || !self.escapeSuspended else { return }
                    self.overlay?.externalDragEvent(at: NSEvent.mouseLocation, released: released)
                }
            }
        } catch {
            // Kein Ersatz-Renderer, keine Wiederholungen: Fehler anzeigen, Figur bleibt aus. Diktieren geht trotzdem.
            rendererError = "\(error)"
            NSLog("Superbubble: Renderer nicht verfügbar – \(error)")
        }
    }

    // MARK: Zustand -> Figur

    private func applyPhase() {
        switch phase {
        case .recording: overlay?.setDrive(.speaking)
        case .transcribing: overlay?.setDrive(.thinking)
        case .holding: overlay?.setDrive(.holding)
        case .hidden: overlay?.setDrive(.none)
        }
        updateStatusBarIcon()
        rebuildMenu()
    }

    private func dictationChanged() {
        updateEscapeCapture()
        if dictation.state != .idle {
            cancelDemo(apply: false)   // echtes Diktat hat Vorrang vor der Demo
            endEdgePreview()           // … und vor der Dauer-Vorschau am Rand
        }
        // Neues Diktat bricht eine laufende Abschluss-Reaktion sofort ab – schon beim Hochfahren des Mikrofons.
        if dictation.state == .starting || dictation.state == .recording { overlay?.cancelReaction() }
        if dictation.state == .transcribing {
            if transcribingTimer == nil {
                // Nur während einer Transkription: Sekundenanzeige in der Menüleiste.
                let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.updateStatusBarIcon() }
                t.tolerance = 0.2
                RunLoop.main.add(t, forMode: .common)
                transcribingTimer = t
            }
        } else {
            transcribingTimer?.invalidate()
            transcribingTimer = nil
        }
        applyPhase()
        settingsWindow.refresh()
        if dictation.state == .idle, launchOptions.isDictationTest { finishTranscribeTest() }
    }

    private func currentLevels() -> (level: Double, syllable: Double, tilt: Double, anger: Double, whisper: Double) {
        if dictation.state == .recording { return dictation.audio.levels() }
        if demoStyle == nil && edgePreviewActive && dictation.state == .idle {
            // Dauer-Vorschau ohne gewählten Ausdruck: ruhiges, freundliches Plappern.
            let t = CACurrentMediaTime() - edgePreviewStart
            let phrase = max(0.0, sin(t * 2.4))
            let lvl = phrase > 0.2 ? (0.32 + 0.22 * abs(sin(t * 11.0))) : 0.0
            let syl = phrase > 0.2 ? (0.30 + 0.45 * abs(sin(t * 15.5))) : 0.0
            return (lvl, syl, sin(t * 3.0) * 0.4, 0, 0)
        }
        guard let style = demoStyle, style != .denken else { return (0, 0, 0, 0, 0) }
        let t = CACurrentMediaTime() - demoStart
        switch style {
        case .schreien:
            // Synthetisches Schreien: fast durchgehend voller Pegel, harte Silben, Wut-Wert steigt in ~0,25 s auf.
            let phrase = max(0.0, sin(t * 2.6))
            let lvl = 0.90 + 0.10 * abs(sin(t * 11.0))
            let syl = phrase > 0.10 ? (0.55 + 0.45 * abs(sin(t * 8.5))) : 0.35
            let anger = min(1, t / 0.25) * (0.93 + 0.07 * sin(t * 5.0))
            return (lvl, syl, sin(t * 4.0) * 0.7, anger, 0)
        case .fluestern:
            // Synthetisches Flüstern: knapp über der Sprechschwelle, kleine Silben.
            let phrase = max(0.0, sin(t * 3.2))
            let lvl = phrase > 0.15 ? (0.13 + 0.07 * abs(sin(t * 12.0))) : 0.07
            let syl = phrase > 0.15 ? (0.10 + 0.16 * abs(sin(t * 15.0))) : 0.05
            return (lvl, syl, sin(t * 3.0) * 0.3, 0, min(1, t / 0.4))
        default:
            // Synthetisches Plappern wie im Original-Demo, aber mit Zeit relativ zum Demo-Start.
            let phrase = max(0.0, sin(t * 3.8))
            let lvl = phrase > 0.15 ? (0.45 + 0.42 * abs(sin(t * 14.0))) : 0.0
            let syl = phrase > 0.15 ? (0.35 + 0.65 * abs(sin(t * 19.5))) : 0.0
            return (lvl, syl, sin(t * 5.0) * 0.6, 0, 0)
        }
    }

    /// Freie 3D-Stile: eigener Stimm-Kanal. Aufnahme -> echtes Mikrofon (`freeVoiceSignals`); Dauer-Vorschau und Ausdrucks-Demos
    /// -> stumme synthetische Stimme (Vorschau wechselt zwischen normalem und lauterem Sprechen); sonst Stille.
    private func currentFreeVoice() -> FreeVoiceInput? {
        if dictation.state == .recording { return FreeVoiceInput(dictation.audio.freeVoiceSignals()) }
        if demoStyle == nil && edgePreviewActive && dictation.state == .idle {
            return FreeVoiceInput.demo(.talk, t: CACurrentMediaTime() - edgePreviewStart)
        }
        guard let style = demoStyle else { return .silent }
        let t = CACurrentMediaTime() - demoStart
        switch style {
        case .schreien: return FreeVoiceInput.demo(.shout, t: t)
        case .fluestern: return FreeVoiceInput.demo(.whisper, t: t)
        case .plappern: return FreeVoiceInput.demo(.talk, t: t)
        case .denken: return .silent
        }
    }

    private func systemWillSleep() {
        escapeSuspended = true
        updateEscapeCapture()
        cancelDemo(apply: false)
        endEdgePreview()
        dictation.systemInterrupted()
        overlay?.forceHide()
        applyPhase()
    }

    // MARK: Diktier-Taste

    private var runningAppsObservation: NSKeyValueObservation?

    /// Laufende ältere Bubblehead-Apps (Original `com.m01n.bubblehead`, bisherige Lab-App `com.m01n.bubblehead.lab`).
    /// Läuft eine davon, pausiert Superbubble die Diktier-Taste – sonst würden zwei Apps gleichzeitig aufnehmen.
    private var runningOlderApps: [String] {
        var names: [String] = []
        if !NSRunningApplication.runningApplications(withBundleIdentifier: LabIdentity.originalBundleID).filter({ !$0.isTerminated }).isEmpty { names.append("Bubblehead") }
        if !NSRunningApplication.runningApplications(withBundleIdentifier: LabIdentity.legacyLabBundleID).filter({ !$0.isTerminated }).isEmpty { names.append("Bubblehead Lab") }
        return names
    }

    private var olderAppRunning: Bool { !runningOlderApps.isEmpty }

    /// Warum die Diktier-Taste aus ist (nil = sie darf aktiv sein).
    private var recordingShortcut = false
    private var hotkeyDisabledReason: String? {
        if recordingShortcut { return L10n.t("Kürzelaufnahme aktiv") }
        if launchOptions.grafikTest { return L10n.t("aus (Grafiktest)") }
        if launchOptions.isTestRun { return L10n.t("aus (Testlauf)") }   // jeder Testlauf, auch `--daten` allein
        let older = runningOlderApps
        if !older.isEmpty {
            return L10n.f("pausiert, solange „%@“ läuft (keine Doppelaufnahme)", older.joined(separator: L10n.t("“ und „")))
        }
        return nil
    }

    /// Lange Statuszeile (Diagnose).
    private var hotkeyStatusLine: String {
        if let reason = hotkeyDisabledReason { return L10n.f("Diktier-Taste %@: %@", hotkey.label, reason) }
        if !hotkey.isInstalled { return L10n.f("Diktier-Taste %@: aus", hotkey.label) }
        return L10n.f("Diktier-Taste %@: aktiv", hotkey.label) + (PasteService.isTrusted ? "" : " " + L10n.t("(Bedienungshilfen fehlen noch)"))
    }

    /// Kompakte Zeile fürs Menüleisten-Menü.
    private var hotkeyMenuLine: String {
        if hotkeyDisabledReason != nil || !hotkey.isInstalled {
            return olderAppRunning ? L10n.t("⏸ Diktier-Taste pausiert: ältere Bubblehead-App läuft") : L10n.f("Diktier-Taste %@: aus", hotkey.label)
        }
        return L10n.f("Diktier-Taste: %@", hotkey.label) + (readAccessibilityTrust() ? "" : " " + L10n.t("(Bedienungshilfen fehlen)"))
    }

    /// Installiert oder entfernt den Tasten-Monitor passend zur Lage. Läuft eine ältere Bubblehead-App, lauscht Superbubble nicht mit.
    private func updateHotkeyActivation() {
        defer { updateEscapeCapture() }
        let shouldRun = hotkeyDisabledReason == nil
        guard shouldRun != hotkey.isInstalled || !hotkeyActivationInitialized else { return }
        hotkeyActivationInitialized = true
        if shouldRun {
            hotkeyStartedWithTrust = PasteService.isTrusted
            hotkey.start()
        } else {
            hotkey.stop()
        }
        rebuildMenu()
        settingsWindow.refresh()
    }

    private var escapeSuspended = false

    private func updateEscapeCapture() {
        guard !escapeSuspended, !launchOptions.isTestRun, hotkey.isInstalled else {
            hotkey.resetEscapeCapture()
            return
        }
        hotkey.updateEscapeCapture(dictating: dictation.state == .starting || dictation.state == .recording,
                                   moving: overlay?.isMoving == true, testRun: launchOptions.isTestRun, trusted: PasteService.isTrusted)
    }

    private var hotkeyActivationInitialized = false
    private var hotkeyStartedWithTrust = false

    // Menü und Fenster merken auch einen Entzug. Eine Freigabe verarbeitet der erste Beobachter.
    private func readAccessibilityTrust() -> Bool {
        let trusted = PasteService.isTrusted
        if !trusted { hotkeyStartedWithTrust = false }
        return trusted
    }

    private func restartHotkeyIfNewlyTrusted() {
        guard !launchOptions.isTestRun, hotkey.isInstalled, readAccessibilityTrust(), !hotkeyStartedWithTrust else { return }
        hotkeyStartedWithTrust = true
        hotkey.stop()
        hotkey.start()
        updateEscapeCapture()
    }

    private func selectHotkey(_ key: HotkeyMonitor.Key) {
        guard !settingsLocked else { return }
        hotkey.custom = nil
        for k in ["hotkeyCustomKeyCode", "hotkeyCustomModifiers", "hotkeyCustomName"] { settingsDefaults.removeObject(forKey: k) }
        hotkey.key = key
        settingsDefaults.set(key.rawValue, forKey: "hotkeyCode")   // eigene Defaults-Domain com.m01n.superbubble
        rebuildMenu()
    }

    // MARK: Grafik-Demo (stumm, synthetische Pegel, kein Mikrofon, keine Engine, keine Zwischenablage)

    /// Startet die stumme Demo auf dem echten Renderer: `talk` Sekunden Plappern, danach `think` Sekunden Nachdenken, dann Abtauchen.
    func startDemo(talk: Double, think: Double) {
        startDemo(steps: [DemoStep(.plappern, talk), DemoStep(.denken, think)])
    }

    /// Stumme Demo als Schrittfolge; nach dem letzten Schritt optional eine Abschluss-Reaktion, dann Abtauchen.
    func startDemo(steps: [DemoStep], outcome: BubbleSim.Reaction? = nil) {
        guard overlay != nil, dictation.state == .idle else { return }   // echtes Diktat hat Vorrang
        cancelDemo(apply: false)
        let valid = steps.filter { $0.seconds > 0 }
        guard !valid.isEmpty else { applyPhase(); return }
        demoSteps = valid
        demoOutcome = outcome
        enterDemoStep(0)
    }

    private func scheduleDemo(after seconds: Double, _ item: DispatchWorkItem) {
        demoWork.append(item)
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        t.schedule(deadline: .now() + max(0, seconds), repeating: .never, leeway: .milliseconds(1))
        t.setEventHandler { if !item.isCancelled { item.perform() } }
        demoTimers.append(t)
        t.resume()
    }

    private func clearDemoTimers() {
        demoWork.forEach { $0.cancel() }
        demoWork.removeAll()
        demoTimers.forEach { $0.cancel() }
        demoTimers.removeAll()
    }

    private func enterDemoStep(_ index: Int) {
        clearDemoTimers()
        guard index < demoSteps.count else {
            // Ende der Demo: wie ein echtes Diktatende erst die Reaktion, dann Abtauchen.
            let reaction = demoOutcome
            demoSteps = []
            demoStepIndex = -1
            demoOutcome = nil
            if let r = reaction { overlay?.playReaction(r) }
            applyPhase()
            return
        }
        let previous = demoStyle
        demoStepIndex = index
        let style = demoSteps[index].style
        // Synthetische Stimme beginnt mit jedem neuen Stil von vorn (Wut/Flüstern steigen dann sanft auf).
        if previous != style { demoStart = CACurrentMediaTime() }
        let next = DispatchWorkItem { [weak self] in
            guard let self = self, self.demoStepIndex == index else { return }
            self.enterDemoStep(index + 1)
        }
        scheduleDemo(after: demoSteps[index].seconds, next)
        applyPhase()
    }

    func cancelDemo(apply: Bool = true) {
        clearDemoTimers()
        let wasDemo = demoStyle != nil
        demoSteps = []
        demoStepIndex = -1
        demoOutcome = nil
        if apply && wasDemo { applyPhase() }
    }

    var demoTimersPending: Int { demoWork.filter { !$0.isCancelled }.count }

    /// Ablauf einer stummen Demo am echten Rand. Die sechs Einzelfälle zeigen genau den Ausdruck, den der Nutzer in der
    /// Vorschau gewählt hat (gleiche Dauern wie in der Vorschau; „Aha!“/„Hä?“ nach kurzem Nachdenken, wie nach einem Diktat).
    static func demoPlan(_ kind: SettingsAction.Preview) -> (steps: [DemoStep], outcome: BubbleSim.Reaction?) {
        switch kind {
        case .talkThink: return ([DemoStep(.plappern, 4.0), DemoStep(.denken, 2.5)], nil)
        case .expressions: return (expressionTour, .aha)
        case .confused: return (confusedTour, .confused)
        case .plappern: return ([DemoStep(.plappern, 4.0)], nil)
        case .nachdenken: return ([DemoStep(.denken, 3.0)], nil)
        case .schreien: return ([DemoStep(.schreien, 2.8)], nil)
        case .fluestern: return ([DemoStep(.fluestern, 2.8)], nil)
        case .aha: return ([DemoStep(.denken, 1.1)], .aha)
        case .hae: return ([DemoStep(.denken, 0.9)], .confused)
        }
    }

    private func playPreview(_ kind: SettingsAction.Preview) {
        let plan = AppDelegate.demoPlan(kind)
        startDemo(steps: plan.steps, outcome: plan.outcome)   // gesperrt während eines Diktats (startDemo prüft das)
    }

    // MARK: Dauer-Vorschau am echten Bildschirmrand

    /// Ein-/Ausschalten der Dauer-Vorschau. Gesperrt nur durch ein echtes Diktat (nie durch die Vorschau selbst).
    func setEdgePreview(_ on: Bool) {
        if on {
            guard overlay != nil, dictation.state == .idle, !edgePreviewActive else { return }
            edgePreviewActive = true
            edgePreviewExpression = nil
            edgePreviewStart = CACurrentMediaTime()
            applyPhase()
        } else {
            endEdgePreview()
        }
        settingsWindow.refresh()
    }

    /// Ausdruck an der echten Figur, solange die Dauer-Vorschau läuft; danach zurück ins ruhige Plappern (kein Abtauchen).
    func playEdgeExpression(_ e: FigurePreviewController.Expression) {
        guard edgePreviewActive, dictation.state == .idle else { return }
        edgePreviewExpression = e
        playPreview(e.realEdgeDemo)
    }

    /// Dauer-Vorschau beenden (Umschalter aus, Fenster zu, echtes Diktat, Ruhezustand, Beenden): sofort Abtauchen.
    func endEdgePreview() {
        guard edgePreviewActive else { return }
        edgePreviewActive = false
        edgePreviewExpression = nil
        if dictation.state == .idle { cancelDemo(apply: false) }
        applyPhase()
    }

    /// Einstellungsfenster geschlossen: Dauer-Vorschau aus (Zero-Idle).
    func settingsWindowDidClose() {
        endEdgePreview()
    }

    // MARK: Menüleiste, Kontextmenü, Hauptmenü

    private func setupMenuActions() {
        menuActions.clearBelly = { [weak self] in self?.belly.clear() }
        menuActions.revealBelly = { [weak self] id in
            guard let file = self?.belly.items.first(where: { $0.id == id }) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([file.source.url])
        }
        menuActions.toggleDictation = { [weak self] in self?.toggleRecordingFromMenu() }
        menuActions.cancelDictation = { [weak self] in self?.cancelFromMenu() }
        menuActions.openHistory = { [weak self] in self?.openHistory() }
        menuActions.chooseModel = { [weak self] model in
            guard let self, !self.settingsLocked else { return }
            if self.models.isInstalled(model) { self.selectModel(model) }
            else { self.downloadModel(model); self.openSettingsFromOnboarding(.model) }
        }
        menuActions.openSettings = { [weak self] in self?.openSettings() }
        menuActions.checkForUpdates = { [weak self] in self?.menuCheckForUpdates() }
        menuActions.openOnboarding = { [weak self] in self?.openOnboarding() }
        menuActions.quit = { NSApp.terminate(nil) }
        menuActions.copyLast = { [weak self] in
            guard let self, let entry = self.dictation.lastDictation else { return }
            self.copyHistoryEntry(id: entry.id)
        }
        menuActions.repasteLast = { [weak self] in _ = self?.dictation.repasteLast() }
        menuActions.copyEntry = { [weak self] id in self?.copyHistoryEntry(id: id) }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if !launchOptions.isTestRun, let button = statusItem.button {
            let drop = BellyStatusDropView(frame: button.bounds)
            drop.autoresizingMask = [.width, .height]
            drop.receive = { [weak self] in self?.overlay?.receiveBelly($0) == true }
            // Bauch-Ablage nur beim klassischen Rand-Stil (frei schwebend: kein Drop-Ziel, auch nicht am Menüleisten-Symbol).
            drop.acceptsDrop = { [weak self] in
                self?.overlay != nil && self?.belly.draggingItemID == nil && self?.figureStyle.supportsBellyTray == true
            }
            drop.registerForDraggedTypes(BellyEdgeWake.types)
            button.addSubview(drop)
        }
        statusItem.menu = statusMenu
        updateStatusBarIcon()
    }

    private func updateStatusBarIcon() {
        guard let button = statusItem?.button else { return }
        var badge = StatusIcon.Badge.none
        var title = ""
        switch dictation.state {
        case .starting: badge = .starting
        case .recording: badge = .recording
        case .transcribing:
            badge = .transcribing
            let s = dictation.elapsedTranscriptionSeconds
            if s >= 3 { title = " \(s) s" }
        case .idle:
            if demoRecording || demoThinking { badge = .demo }
            else if dictation.lastError != nil || rendererError != nil { badge = .error }
        }
        button.image = StatusIcon.image(colorId: selectedColorId, badge: badge, customColor: customColor)
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeft
        button.title = title
        button.toolTip = "Superbubble"
    }

    private func clip(_ s: String, _ n: Int) -> String { AppMenus.clip(s, n) }

    /// Grafik- und Fenstertest-Instanz (laufen ggf. neben der produktiven App): kein Diktat (Menü und Handler), keine
    /// Einstellungen, kein History-Fenster, kein Kopieren. Gilt immer, auch wenn keine andere Instanz läuft.
    private var restrictedTestInstance: Bool { launchOptions.grafikTest || launchOptions.windowTest }
    /// Jeder Testlauf (Grafik-, Fenster-, Diktat-, Modelltest, `--nur-ziel`): Einstellungen, Modelle, Dateien und Autostart
    /// werden nie verändert (zusätzlich zur Sperre im Einstellungsfenster selbst).
    private var settingsLocked: Bool { launchOptions.isTestRun }

    /// Modell, Engine, Mikrofon oder Bedienungshilfen fehlen noch.
    private var needsSetup: Bool { SettingsWindowController.needsAttention(models: models, engineAvailable: whisper.enginePath != nil) }

    /// Der Einrichtungsassistent hat noch etwas zu tun (Sprachmodell, Mikrofon oder Bedienungshilfen fehlen).
    private var onboardingStepsOpen: Bool {
        !OnboardingWindowController.openSteps(hasModel: models.usablePath != nil, microphone: AVCaptureDevice.authorizationStatus(for: .audio),
                                              trusted: PasteService.isTrusted).isEmpty
    }

    private func statusMenuState() -> AppMenus.StatusState {
        var st = AppMenus.StatusState()
        st.restricted = restrictedTestInstance
        st.bellyCount = belly.count
        st.bellyHiddenByStyle = !figureStyle.supportsBellyTray
        if launchOptions.windowTest && !launchOptions.grafikTest {
            st.restrictedTitle = L10n.t("Superbubble · Fenstertest")
            st.restrictedQuitTitle = L10n.t("Fenstertest beenden")
        }
        switch dictation.state {
        case .idle: st.dictation = .idle
        case .starting: st.dictation = .starting
        case .recording: st.dictation = .recording
        case .transcribing: st.dictation = .transcribing
        }
        switch dictation.state {
        case .starting: st.statusText = L10n.t("🟡 Mikrofon startet …")
        case .recording: st.statusText = L10n.t("🔴 Aufnahme läuft (Esc bricht ab)")
        case .transcribing: st.statusText = L10n.t("⏳ Text entsteht lokal …")
        case .idle:
            switch demoStyle {
            case .plappern?: st.statusText = L10n.t("▶️ Vorschau: Plappern (stumm)")
            case .schreien?: st.statusText = L10n.t("▶️ Vorschau: Schreien (stumm)")
            case .fluestern?: st.statusText = L10n.t("▶️ Vorschau: Flüstern (stumm)")
            case .denken?: st.statusText = L10n.t("▶️ Vorschau: Nachdenken (stumm)")
            case nil:
                st.statusText = phase == .holding && belly.count > 0 ? AppMenus.bellyStatus(belly.count) : L10n.t("Bereit")
            }
        }
        // Gespeicherte eigene Meldungen erscheinen in der aktuellen Sprache (auch nach einem Sprachwechsel); Fremdtexte bleiben.
        if let e = rendererError { st.notices.append(L10n.f("⚠️ Figur aus: %@", L10n.display(e))) }
        if let e = dictation.lastError { st.notices.append("⚠️ " + L10n.display(e)) }
        if let i = dictation.lastInfo { st.notices.append("ℹ️ " + L10n.display(i)) }
        st.hasLastDictation = dictation.lastDictation != nil
        if let notice = microphoneNotice { st.notices.append(notice) }
        st.hotkeyLine = hotkeyMenuLine
        st.selectedModel = models.selectedModel
        st.installedModels = models.installedModels
        st.canChooseModel = !settingsLocked && !models.isDownloading && models.state != .verifying && !models.usesDevOverride
        st.needsSetup = needsSetup
        st.setupStepsOpen = onboardingStepsOpen
        if let m = updates.phase.manifest, !isIncompatibleUpdate { st.updateVersion = m.version }
        return st
    }

    private func rebuildMenu() {
        guard let menu = statusItem?.menu else { return }
        menuNeedsUpdate(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        AppMenus.populateStatusMenu(menu, state: statusMenuState(), actions: menuActions)
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        restartHotkeyIfNewlyTrusted()
    }

    /// Kontextmenü der Figur. Grafiktest: nur neutraler Hinweis, ohne History oder Einstellungen anzufassen.
    private func figureContextMenu() -> NSMenu {
        AppMenus.figureContextMenu(entries: restrictedTestInstance ? [] : history.entries, restricted: restrictedTestInstance, actions: menuActions,
                                   belly: belly.items, bellyHiddenByStyle: !figureStyle.supportsBellyTray)
    }

    private func toggleRecordingFromMenu() { if !restrictedTestInstance { dictation.toggleFromMenu() } }
    private func cancelFromMenu() { if !restrictedTestInstance { dictation.cancelFromMenu() } }

    // Nur Prüfungen (tools/fixcheck menu): Menüleiste und Menü-Handler genau wie in der App, ohne die App zu starten.
    func testOnlyStatusMenu() -> NSMenu {
        setupMenuActions()
        return statusMenu
    }
    func testOnlyToggleDictationFromMenu() {
        setupMenuActions()
        menuActions.toggleDictation()
    }
    var dictationIdleForTest: Bool { dictation.state == .idle }
    /// Wie oft die echten Systemeinstellungen „Anmeldeobjekte“ wirklich aufgerufen wurden (Prüfung: Testlauf = 0).
    private(set) var loginItemsSettingsOpened = 0
    private func openHistory() { if !restrictedTestInstance { historyWindow.show() } }
    private func openSettings() {
        guard !restrictedTestInstance else { return }
        settingsWindow.show(settingsWindow.isVisible ? nil : (needsSetup ? SettingsWindowController.initialSection(models: models) : nil))
    }

    // MARK: Updates

    private var isIncompatibleUpdate: Bool { if case .incompatible = updates.phase { return true }; return false }

    private func updatePhaseChanged() {
        if updates.phase.manifest != nil, updateInstallability == nil, !launchOptions.isTestRun {
            updateInstallability = AppUpdater.installability(of: Bundle.main.bundleURL)
        }
        rebuildMenu()
        settingsWindow.refresh()
    }

    /// Menüleiste „Nach Updates suchen …“ / „Update auf X verfügbar …“: Einstellungen → Allgemein, Karte „Updates“ zeigen und
    /// (falls noch nichts angeboten wird) sofort manuell prüfen.
    private func menuCheckForUpdates() {
        guard !restrictedTestInstance else { return }
        settingsWindow.show(.general)
        settingsWindow.revealUpdates()
        if updates.phase.manifest == nil && !updates.phase.isBusy { perform(.checkForUpdates) }
    }

    /// Automatische Prüfung fand ein neues Update: einmal je Build-Nummer ruhig die Einstellungen zeigen, aber nur, wenn gerade
    /// kein Diktat, keine Vorschau und keine Bauch-Ablage-Geste läuft. Sonst bleibt es beim Eintrag im Menü und in den Einstellungen.
    private func automaticUpdateFound(_ m: UpdateManifest) {
        guard !launchOptions.isTestRun, dictation.state == .idle, demoStyle == nil, !edgePreviewActive, belly.pulledID == nil,
              updates.claimNotice(for: m) else { return }
        settingsWindow.show(.general)
        settingsWindow.revealUpdates()
    }

    /// „Jetzt aktualisieren“ (bzw. „Update laden & im Finder zeigen“): laden, prüfen, dann tauschen oder im Finder zeigen.
    private func installUpdate() {
        guard !launchOptions.isTestRun, case .available = updates.phase, dictation.state == .idle else { return }
        let way = AppUpdater.installability(of: Bundle.main.bundleURL)
        updateInstallability = way
        updates.downloadOffered { [weak self] verified in
            guard let self = self else { return }
            switch way {
            case .direct(let target): self.applyVerifiedUpdate(verified, target: target)
            case .manual: self.revealVerifiedUpdate(verified)
            }
        }
    }

    /// Normalfall: neben dem Ziel stagen und erneut prüfen, eigene Engine stoppen, das NEUE Binary als Helfer starten, beenden.
    private func applyVerifiedUpdate(_ v: AppUpdater.VerifiedUpdate, target: URL) {
        let busy = UpdateError.busy(L10n.t("Bitte beende zuerst das laufende Diktat."))
        guard dictation.state == .idle else { try? FileManager.default.removeItem(at: v.workDir); updates.markFailed(busy); return }
        updates.markInstalling(v.manifest)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let staged = Result { try AppUpdater.stageForInstall(v, target: target, codeValidator: { try AppUpdater.verifyCodeSignature($0) }) }
            try? FileManager.default.removeItem(at: v.workDir)
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch staged {
                case .failure(let e):
                    NSLog("Superbubble: Update nicht vorbereitet – \(e)")
                    self.updates.markFailed(e as? UpdateError ?? .staging("\(e)"))
                case .success(let st):
                    guard self.dictation.state == .idle else {
                        try? FileManager.default.removeItem(at: st.stagingDir); self.updates.markFailed(busy); return
                    }
                    // Eigene Engine (nur Port \(WhisperService.port), nie fremde Prozesse) bestätigt beenden, erst dann der Helfer.
                    self.whisper.shutdownAndWait(timeout: 4.0) { stopped in
                        guard stopped, self.dictation.state == .idle else {
                            try? FileManager.default.removeItem(at: st.stagingDir)
                            self.updates.markFailed(stopped ? busy : .engineRunning)
                            return
                        }
                        do {
                            try AppUpdater.launchApplier(st, oldPID: getpid())
                            NSApp.terminate(nil)
                        } catch {
                            try? FileManager.default.removeItem(at: st.stagingDir)
                            self.updates.markFailed(error as? UpdateError ?? .staging("\(error)"))
                        }
                    }
                }
            }
        }
    }

    /// Kein Selbst-Tausch möglich: geprüfte App sichtbar ablegen (Downloads, sonst der private Arbeitsordner) und zeigen.
    private func revealVerifiedUpdate(_ v: AppUpdater.VerifiedUpdate) {
        var shown = v.app
        if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first,
           let out = try? AppUpdater.exportForManualInstall(v, into: downloads) {
            shown = out
            try? FileManager.default.removeItem(at: v.workDir)
        }
        updates.markRevealed(v.manifest, shown)
        NSWorkspace.shared.activateFileViewerSelecting([shown])
    }

    /// Einrichtungsassistent öffnen (Menü, Banner „Einrichtung öffnen …“). Nie in einem Testlauf.
    private func openOnboarding() {
        guard !launchOptions.isTestRun else { return }
        onboardingWindow.show()
    }

    /// „Anderes Modell wählen …“ / „Einstellungen öffnen …“ im Assistenten.
    private func openSettingsFromOnboarding(_ section: SettingsWindowController.Section?) {
        guard !launchOptions.isTestRun else { return }
        settingsWindow.show(section)
    }

    /// Zweitstart bzw. erneutes Öffnen (Finder, Programme, Spotlight, Dock): offenes Einrichtungs- oder Einstellungsfenster
    /// nach vorn holen; sonst bei offener Einrichtung den Assistenten, sonst die Einstellungen öffnen. Nie in Testläufen.
    func bringToFrontOrOpenWindow() {
        guard !launchOptions.isTestRun else { return }
        if onboardingWindow.isVisible { onboardingWindow.show() }
        else if settingsWindow.isVisible { settingsWindow.show(nil) }
        else if onboardingStepsOpen { onboardingWindow.show() }
        else { openSettings() }
    }

    /// `open -a Superbubble`, Doppelklick im Finder oder Spotlight bei laufender App: LaunchServices startet keine zweite
    /// Instanz, sondern meldet sich hier.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        bringToFrontOrOpenWindow()
        return false
    }

    /// Kopiert ein Diktat in die Zwischenablage DIESER Instanz (Testläufe: eigene, isolierte – nie `.general`).
    private func copyHistoryEntry(id: String) {
        guard !restrictedTestInstance, let entry = history.entry(id: id) else { return }
        let pb = pasteboard
        pb.clearContents()
        pb.setString(entry.text, forType: .string)
    }

    private func modelStateChanged() {
        // Den Rückfall auf das vorher aktive Modell (Abbruch/Fehler des gestarteten Downloads) erledigt ModelStore selbst.
        rebuildMenu()
        settingsWindow.refresh()
        onboardingWindow.refresh()
    }

    private func selectModel(_ model: ModelStore.WhisperModel) {
        guard !settingsLocked else { return }
        guard dictation.state == .idle, !models.isDownloading, models.state != .verifying, !models.usesDevOverride else {
            dictation.sounds.play(.busy)
            return
        }
        guard model != models.selectedModel else { return }
        models.selectModel(model)   // eigene Defaults-Domain com.m01n.superbubble
        whisper.shutdown()
        rebuildMenu()
        settingsWindow.refresh()
    }

    /// „Laden“ auf einer Modellkarte: Modell wählen und den geprüften Download starten (nur auf ausdrücklichen Klick).
    private func downloadModel(_ model: ModelStore.WhisperModel) {
        guard !settingsLocked, dictation.state == .idle, !models.isDownloading, models.state != .verifying, !models.usesDevOverride else { return }
        if model != models.selectedModel { whisper.shutdown() }   // Engine hält sonst das bisherige Modell geladen
        models.downloadSwitching(to: model)
        settingsWindow.refresh()
    }

    private func deleteModel(_ model: ModelStore.WhisperModel) {
        guard !settingsLocked else { return }
        do {
            try models.deleteModel(model)
        } catch {
            let fail = NSAlert()
            fail.messageText = L10n.t("Nicht gelöscht")
            fail.informativeText = "\(error)"
            fail.runModal()
        }
        rebuildMenu()
        settingsWindow.refresh()
    }

    private func selectColor(_ id: Int) {
        guard !settingsLocked else { return }
        selectedColorId = CustomBubbleColor.validColorId(id)
        settingsDefaults.set(selectedColorId, forKey: "colorId")   // eigene Defaults-Domain com.m01n.superbubble
        // Eigene Farbe zum ersten Mal: den Vorschlag (Violett) ausdrücklich merken, damit Anzeige und Speicher übereinstimmen.
        if selectedColorId == CustomBubbleColor.colorId {
            settingsDefaults.set(customColor.hex, forKey: CustomBubbleColor.defaultsKey)
            overlay?.renderer.prepareOwnColor()
        }
        overlay?.colorId = selectedColorId
        updateStatusBarIcon()
    }

    /// Wunschfarbe aus dem Farbwähler (live beim Ziehen, vom Einstellungsfenster gedrosselt): wählt zugleich „Eigene Farbe“.
    private func selectCustomColor(_ c: CustomBubbleColor) {
        guard !settingsLocked else { return }
        customColor = c
        settingsDefaults.set(c.hex, forKey: CustomBubbleColor.defaultsKey)   // eigene Defaults-Domain com.m01n.superbubble
        overlay?.customColor = c
        if selectedColorId != CustomBubbleColor.colorId {
            selectedColorId = CustomBubbleColor.colorId
            settingsDefaults.set(selectedColorId, forKey: "colorId")
            overlay?.colorId = selectedColorId
        }
        updateStatusBarIcon()
    }

    private func selectPosition(_ p: OverlayPosition) {
        guard !settingsLocked else { return }
        selectedPosition = p
        positionSetting.set(p)   // eigene Defaults-Domain com.m01n.superbubble
        overlay?.position = p
    }

    /// Umziehen per ⌥-Ziehen: Stelle wie eine Auswahl merken: Position UND Bildschirm. Grafiktest-Instanzen speichern nie
    /// (die Figur zieht nur für diesen Lauf um).
    private func userMovedOverlay(to p: OverlayPosition, display uuid: String?) {
        guard positionSetting.set(p) else { return }   // eigene Defaults-Domain; Grafiktest: nie
        selectedPosition = p
        if let u = uuid { displaySetting.set(u) }
        settingsWindow.refresh()
    }

    /// Stromsparmodus gewechselt: neue Ziel-Bildrate an die laufende Aufnahme, aktueller Hinweis ins Einstellungsfenster.
    private func powerStateChanged() {
        updateBackdropCapture()
        settingsWindow.refresh()
    }

    /// LAB Götterspeise: Aufnahme starten/aktualisieren/stoppen (nur Effekt an + Recht erteilt + Figur sichtbar).
    /// Freie Stile: nur „Lichtbrechung“ nimmt auf (gleiche Mac- und Freigabe-Regeln); die anderen 4 nie.
    private func updateBackdropCapture() {
        if figureStyle.isFreeFloating {
            backdropCapture?.update(enabled: freeBackdropEnabled, overlay: overlay)
            return
        }
        backdropCapture?.update(enabled: effectiveJellyEnabled, overlay: overlay)
    }

    /// Live-Stilwechsel (ohne Neustart): Figur, Aufnahme, Bauch-Phase, Menüs und Einstellungen ziehen sofort nach.
    /// Dateien in der Bauch-Ablage bleiben unangetastet (beim Zurückwechseln auf „Klassisch“ sofort wieder im Bauch).
    private func selectFigureStyle(_ style: FigureStyle) {
        guard !settingsLocked, figureStyleSetting.set(style) else { return }
        figureStyle = style
        if style.isFreeFloating { overlay?.renderer.prepareFreeStyles() }
        overlay?.figureStyle = style
        applyOptics()      // Hintergrund-Regeln des neuen Stils (inkl. Aufnahme an/aus)
        applyPhase()       // Bauch-Halten nur klassisch
    }

    private func selectFreePosition(_ p: FreePosition) {
        guard !settingsLocked, freePositionSetting.set(p) else { return }
        freePosition = p
        overlay?.freePosition = p
    }

    private func resetFreePosition() {
        guard !settingsLocked, freePositionSetting.reset() else { return }
        freePosition = .standard
        overlay?.freePosition = .standard
    }

    /// Freies Ziehen losgelassen: freie Position (und bei Bildschirmwechsel den Bildschirm) merken. Die 8 Rand-Positionen
    /// (`PositionSetting`) bleiben unberührt. Testläufe speichern nie.
    private func userMovedFreeFigure(to p: FreePosition, display uuid: String?) {
        guard freePositionSetting.set(p) else { return }
        freePosition = p
        if let u = uuid { displaySetting.set(u) }
        settingsWindow.refresh()
    }

    private func applyOptics() {
        overlay?.applyOptics(lightMode: lightModeSetting.stored, jellyEnabled: effectiveJellyEnabled, jellyStrength: jellyStrengthSetting.value,
                            bezelShadow: bezelShadowSetting.value)
        overlay?.clickThrough = clickThroughSetting.isEnabled
        overlay?.clickThroughHoverPeek = hoverPeekSetting.isEnabled
        updateBackdropCapture()
    }

    /// Nur auf ausdrücklichen Klick in den Einstellungen: Systemabfrage „Bildschirmaufnahme“ (nie im Testlauf).
    private func requestScreenCapture() {
        guard !launchOptions.isTestRun, !settingsLocked, !screenCaptureRequestPending else { return }
        screenCaptureRequestPending = true
        screenCaptureRequested = true
        screenCaptureNotice = nil
        BackdropCapture.requestAccess(testRun: launchOptions.isTestRun) { [weak self] granted in
            guard let self else { return }
            self.screenCaptureRequestPending = false
            self.screenCaptureNotice = granted ? nil : .requestFailed
            if granted { self.updateBackdropCapture() }
            self.settingsWindow.refresh()
        }
    }

    private func openScreenCaptureSettings() {
        guard !launchOptions.isTestRun, !settingsLocked else { return }
        let opened = BackdropCapture.screenCaptureSettingsURLs.contains { address in
            URL(string: address).map { NSWorkspace.shared.open($0) } ?? false
        }
        screenCaptureNotice = opened ? nil : .settingsFailed
    }

    private func selectDisplay(_ uuid: String?) {
        guard !settingsLocked else { return }
        displaySetting.set(uuid)   // eigene Defaults-Domain com.m01n.superbubble; nil = Automatisch
        overlay?.pinnedDisplayUUID = uuid
    }

    /// Nur auf ausdrücklichen Klick im Einstellungsfenster: Anmeldeobjekt registrieren bzw. entfernen (nie automatisch beim Start).
    private func setLaunchAtLogin(_ on: Bool) {
        guard !launchAtLogin.restricted, !settingsLocked else { return }
        do {
            try launchAtLogin.setEnabled(on)
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = "\(error)"
            dictation.sounds.play(.busy)
        }
    }

    /// Systemeinstellungen → Allgemein → Anmeldeobjekte (direkte API ab macOS 13 statt einer URL).
    private func openLoginItemsSettings() {
        // Dritte Schleuse nach Fenster und perform(): nie in Testläufen oder einer gesperrten Autostart-Instanz.
        guard !launchOptions.isTestRun, !settingsLocked, !launchAtLogin.restricted else { return }
        loginItemsSettingsOpened += 1
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: SettingsHost

    func settingsSnapshot() -> SettingsSnapshot {
        var s = SettingsSnapshot()
        s.hotkeyKey = hotkey.key
        s.customShortcut = hotkey.custom
        s.mode = dictation.mode
        s.microphoneUID = settingsDefaults.string(forKey: "microphoneUID") ?? ""
        s.microphoneName = settingsDefaults.string(forKey: "microphoneName") ?? ""
        s.muteMedia = settingsDefaults.bool(forKey: "muteMediaWhileDictating")
        s.sounds = settingsDefaults.object(forKey: "soundEffectsEnabled") as? Bool ?? true
        s.removeFillers = settingsDefaults.bool(forKey: "removeFillerWords")
        s.olderAppRunning = olderAppRunning
        s.hotkeyActive = hotkeyDisabledReason == nil && hotkey.isInstalled
        if s.hotkeyActive {
            s.hotkeyStatusText = L10n.f("Aktiv: %@ startet und beendet das Diktat", hotkey.label) + (PasteService.isTrusted ? "." : " " + L10n.t("(Bedienungshilfen fehlen noch)."))
        } else if s.olderAppRunning {
            s.hotkeyStatusText = L10n.f("Pausiert, solange „%@“ läuft (keine Doppelaufnahme). Danach sofort wieder aktiv.", runningOlderApps.joined(separator: L10n.t("“ und „")))
        } else {
            s.hotkeyStatusText = launchOptions.grafikTest ? L10n.t("Aus (Grafiktest)") : (launchOptions.isTestRun ? L10n.t("Aus (Testlauf)") : L10n.t("Aus"))
        }
        s.engineAvailable = whisper.enginePath != nil
        s.engineStateText = whisper.state.label
        s.colorId = selectedColorId
        s.customColor = customColor
        s.position = overlay?.position ?? selectedPosition
        s.pinnedDisplayUUID = restrictedTestInstance ? nil : displaySetting.stored
        s.shoutUppercase = shoutSetting.isEnabled
        s.restoreClipboard = restoreClipboardSetting.isEnabled
        s.launchAtLoginRestricted = launchAtLogin.restricted
        let loginStatus = launchAtLogin.status   // genau einmal lesen: Wert und Text aus derselben Abfrage
        s.launchAtLogin = loginStatus
        s.launchAtLoginText = launchAtLogin.statusText(for: loginStatus)
        s.launchAtLoginError = launchAtLoginError.map { L10n.display($0) }
        s.dictationIdle = dictation.state == .idle && demoStyle == nil
        s.dictationRunning = dictation.state != .idle
        s.edgePreviewActive = edgePreviewActive
        s.overlayAvailable = overlay != nil
        s.dataDir = LabIdentity.supportDir
        s.appLanguage = L10n.selection
        s.dictationLanguage = dictationLanguageSetting.stored
        s.figureSize = figureSizeSetting.stored
        s.figureStyle = overlay?.figureStyle ?? figureStyle
        s.freePosition = overlay?.freePosition ?? freePosition
        s.bezelShadow = bezelShadowSetting.value
        s.lightMode = lightModeSetting.stored
        s.jellySupported = jellySupported
        s.jellyGlass = jellyGlassSetting.isEnabled && jellySupported
        s.jellyStrength = jellyStrengthSetting.value
        s.clickThrough = clickThroughSetting.isEnabled
        s.clickThroughHoverPeek = hoverPeekSetting.isEnabled
        s.macAssessment = macAssessment
        s.captureLiveState = captureLiveState
        s.screenCaptureRequested = screenCaptureRequested
        s.screenCaptureNotice = screenCaptureNotice
        s.screenCaptureRequestPending = screenCaptureRequestPending
        // Rein lesend und nur außerhalb von Testläufen (dort: „nicht erteilt“, ohne Systemabfrage).
        s.screenCaptureGranted = BackdropCapture.permissionGranted(testRun: launchOptions.isTestRun)
        s.screenCaptureLocked = launchOptions.isTestRun
        let running = AppUpdater.runningVersion
        s.appVersion = running.version
        s.appBuild = running.build
        s.update = updates.phase
        s.updateAutoCheck = launchOptions.isTestRun ? true : updates.autoCheckEnabled
        s.updateLastCheck = updates.lastCheck
        s.updateInstallability = updateInstallability ?? .direct(Bundle.main.bundleURL)
        s.bellyCount = belly.count
        return s
    }

    @discardableResult
    func perform(_ action: SettingsAction) -> String? {
        // Zweite Schleuse (die erste sitzt im Fenster): Testläufe verändern nichts.
        if settingsLocked && !action.isReadOnly { return "Testlauf – gesperrt" }
        var failure: String?
        switch action {
        case .hotkey(let k): selectHotkey(k)
        case .shortcutRecording(let active):
            recordingShortcut = active
            updateHotkeyActivation()
        case .customShortcut(let shortcut):
            settingsDefaults.set(Int(shortcut.keyCode), forKey: "hotkeyCustomKeyCode")
            settingsDefaults.set(Int(shortcut.modifiers), forKey: "hotkeyCustomModifiers")
            settingsDefaults.set(shortcut.keyName, forKey: "hotkeyCustomName")
            hotkey.custom = shortcut
        case .mode(let mode):
            dictation.mode = mode
            settingsDefaults.set(mode.rawValue, forKey: "dictationMode")
        case .microphone(let uid, let name):
            settingsDefaults.set(uid, forKey: "microphoneUID")
            settingsDefaults.set(name, forKey: "microphoneName")
        case .muteMedia(let on): settingsDefaults.set(on, forKey: "muteMediaWhileDictating")
        case .sounds(let on): settingsDefaults.set(on, forKey: "soundEffectsEnabled")
        case .previewSound: dictation.sounds.play(.start)
        case .removeFillers(let on): settingsDefaults.set(on, forKey: "removeFillerWords")
        case .color(let id): selectColor(id)
        case .customColor(let c):
            selectCustomColor(c)
            return nil   // Farbwähler: live beim Ziehen, ohne Menü- und Fenster-Neuaufbau bei jedem Zwischenwert
        case .position(let p): selectPosition(p)
        case .display(let uuid): selectDisplay(uuid)
        case .shoutUppercase(let on): shoutSetting.set(on)   // eigene Defaults-Domain com.m01n.superbubble
        case .restoreClipboard(let on): restoreClipboardSetting.set(on)
        case .launchAtLogin(let on): setLaunchAtLogin(on)
        case .openLoginItems: openLoginItemsSettings()
        case .selectModel(let m): selectModel(m)
        case .downloadModel(let m): downloadModel(m)
        case .cancelDownload: models.cancelDownload()
        case .deleteModel(let m): deleteModel(m)
        case .preview(let kind): playPreview(kind)
        case .edgePreview(let on): setEdgePreview(on)
        case .edgeExpression(let e): playEdgeExpression(e)
        case .saveDictionary(let prompt, let rules):
            // Nur die Fehlerursache; den (lokalisierten) Satz „Speichern fehlgeschlagen: …“ bildet das Fenster genau einmal.
            do { try dictionary.update(prompt: prompt, replacements: rules) } catch { failure = error.localizedDescription }
        case .writeDiagnostics:
            if let url = writeDiagnostics(tag: "einstellungen") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case .revealDataDir:
            let dir = LabIdentity.supportDir
            if FileManager.default.fileExists(atPath: dir.path) { NSWorkspace.shared.activateFileViewerSelecting([dir]) }
        case .appLanguage(let l):
            appLanguageSetting.set(l)   // eigene Defaults-Domain com.m01n.superbubble
            applyAppLanguage(l)
            return nil
        case .figureSize(let size):
            if figureSizeSetting.set(size) { overlay?.figureSize = size }
        case .figureStyle(let style):
            selectFigureStyle(style)
        case .freePosition(let p):
            selectFreePosition(p)
            return nil   // Ziehen im Monitor-Bild: live, ohne Menü- und Fenster-Neuaufbau bei jedem Zwischenwert
        case .resetFreePosition:
            resetFreePosition()
        case .bezelShadow(let shadow):
            if bezelShadowSetting.set(shadow) { overlay?.renderer.optics.bezelShadow = shadow }
            return nil
        case .lightMode(let m):
            lightModeSetting.set(m)   // eigene Defaults-Domain com.m01n.superbubble
            applyOptics()
        case .jellyGlass(let on):
            // Harte Sperre: auf einem knappen Mac lässt sich der Effekt nicht einschalten (Ausschalten geht immer).
            if on && !jellySupported { return L10n.t("Götterspeise braucht mindestens Apple Silicon mit 16 GB Arbeitsspeicher") }
            jellyGlassSetting.set(on)
            applyOptics()
        case .jellyStrength(let v):
            jellyStrengthSetting.set(v)
            applyOptics()
            return nil   // Regler: live, ohne Menü-Neuaufbau bei jedem Zwischenwert
        case .clickThrough(let on):
            clickThroughSetting.set(on)
            applyOptics()
        case .clickThroughHoverPeek(let on):
            hoverPeekSetting.set(on)
            overlay?.clickThroughHoverPeek = hoverPeekSetting.isEnabled
        case .requestScreenCapture:
            requestScreenCapture()
        case .openScreenCaptureSettings:
            openScreenCaptureSettings()
        case .screenCaptureGranted:
            screenCaptureNotice = nil
            updateBackdropCapture()
            return nil
        case .dictationLanguage(let l):
            // Kein Neustart nötig: whisper-server übernimmt das Formularfeld `language` je Anfrage (gemessen, siehe WhisperService).
            dictationLanguageSetting.set(l)
        case .accessibilityGranted:
            restartHotkeyIfNewlyTrusted()
            onboardingWindow.refresh()
        case .openOnboarding:
            openOnboarding()
        case .checkForUpdates:
            if updateInstallability == nil { updateInstallability = AppUpdater.installability(of: Bundle.main.bundleURL) }
            updates.checkNow(manual: true)
        case .installUpdate: installUpdate()
        case .cancelUpdate: updates.cancel()
        case .skipUpdate: updates.skipOffered()
        case .revealUpdate:
            if case .revealed(_, let url) = updates.phase { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case .autoCheckUpdates(let on): updates.setAutoCheck(on)
        }
        rebuildMenu()
        settingsWindow.refresh()
        return failure
    }

    // MARK: Sprache der Oberfläche

    /// Setzt die App-Sprache und schaltet sofort alles Sichtbare um: Einstellungsfenster (alle Bereiche, Seitenleiste, Titel;
    /// ein ungespeicherter Wörterbuch-Entwurf bleibt), Menüleisten-Menü, App-Hauptmenü, Kontextmenü (wird je Öffnen gebaut)
    /// und History-Fenster.
    func applyAppLanguage(_ l: AppLanguage) {
        L10n.select(l)
        relocalizeAll()
    }

    private func relocalizeAll() {
        NSApp.mainMenu = AppMenus.mainMenu(actions: menuActions)
        updateStatusBarIcon()
        rebuildMenu()
        settingsWindow.relocalize()
        historyWindow.relocalize()
        onboardingWindow.relocalize()
    }

    // MARK: Laufzeitdiagnose

    func diagnosticsSnapshot(tag: String) -> [String: Any] {
        var d: [String: Any] = [
            "tag": tag,
            "time": ISO8601DateFormatter().string(from: Date()),
            "pid": Int(getpid()),
            "bundleID": Bundle.main.bundleIdentifier ?? "?",
            "phase": phase.rawValue,
            "bellyCount": belly.count,
            "bellyDragWake": overlay?.bellyDragWake ?? false,
            "bellyPullActive": belly.pulledID != nil,
            "bellyFrames": overlay?.renderer.bellyFrames ?? 0,
            "dictationState": dictation.state.rawValue,
            "globalHotkeyMonitorsInstalled": hotkey.isInstalled,
            "hotkeyPressCount": dictation.hotkeyPressCount,
            "settingsWindowVisible": settingsWindow.isVisible,
            "onboardingWindowVisible": onboardingWindow.isVisible,
            "onboardingPolling": onboardingWindow.isPolling,
            "hotkeyStatus": hotkeyStatusLine,
            "olderBubbleheadAppsRunning": runningOlderApps,
            "accessibilityTrusted": PasteService.isTrusted,
            "microphoneAuthorization": AVCaptureDevice.authorizationStatus(for: .audio).rawValue,
            "audioEngineRunning": dictation.audio.isRunning,
            "audioWatchdogTimerActive": dictation.audio.watchdogActive,
            "transcribingTimerActive": transcribingTimer != nil,
            "demoTimersPending": demoTimersPending,
            "modelState": models.state.label,
            "selectedModel": models.selectedModel.rawValue,
            "modelDownloadActive": models.isDownloading,
            "dictionaryRuleCount": dictionary.replacements.count,
            "dictionaryHasPrompt": !dictionary.currentPrompt().isEmpty,
            "engineAvailable": whisper.enginePath != nil,
            "whisperState": whisper.state.label,
            "whisperPort": whisper.port,
            "whisperThreads": WhisperService.threadCount,
            "whisperOwnProcessRunning": whisper.isProcessRunning,
            "historyEntries": history.entries.count,
            "shoutUppercase": shoutSetting.isEnabled,
            "restoreClipboard": restoreClipboardSetting.isEnabled,
            "colorId": selectedColorId,
            "customColorHex": customColor.hex,
            "figureSize": figureSizeSetting.stored.rawValue,
            "figureStyle": figureStyle.rawValue,
            "freePosition": [Double(freePosition.x), Double(freePosition.y)],
            "freeBackdropEnabled": freeBackdropEnabled,
            "bezelShadowStrength": bezelShadowSetting.value.strength,
            "bezelShadowSoftness": bezelShadowSetting.value.softness,
            "bezelShadowDepth": bezelShadowSetting.value.depth,
            "lightMode": lightModeSetting.stored.rawValue,
            "jellyGlassEnabled": jellyGlassSetting.isEnabled,
            "jellySupported": jellySupported,
            "jellyEffective": effectiveJellyEnabled,
            "edgePreviewActive": edgePreviewActive,
            "edgePreviewExpression": edgePreviewExpression?.rawValue ?? "",
            "captureLiveState": captureLiveState.diagnosticName,
            "screenCaptureGranted": BackdropCapture.permissionGranted(testRun: launchOptions.isTestRun),
            "screenCaptureRequested": screenCaptureRequested,
            "jellyStrength": jellyStrengthSetting.value,
            "clickThrough": clickThroughSetting.isEnabled,
            "clickThroughHoverPeek": hoverPeekSetting.isEnabled,
            "macCapability": [macAssessment.tier.rawValue, macAssessment.chipName, macAssessment.gpuCores ?? 0, macAssessment.memoryGiB,
                              macAssessment.recommendedCaptureFPS] as [Any],
            "backdropCapture": backdropCapture?.diagnostics ?? ["vorhanden": false],
            "launchAtLogin": launchAtLogin.restricted ? "gesperrt" : launchAtLogin.status.rawValue,
            "recommendedModel": models.recommendedModel.rawValue,
            "installedModels": ModelStore.WhisperModel.allCases.filter { models.isInstalled($0) }.map(\.rawValue),
            "hotkeySwallowedPresses": hotkey.swallowedPresses,
            "hotkeyAbsorbedPresses": hotkey.absorbedPresses,
            "appLanguage": L10n.selection.rawValue,
            "appLanguageResolved": L10n.current.rawValue,
            "dictationLanguage": dictationLanguageSetting.stored.whisperCode,
            "settingsPreviewActive": settingsWindow.previewActive,
            "settingsPreviewPaused": settingsWindow.previewPaused,
            "settingsPreviewHasTargets": settingsWindow.previewHasTargets,
            "updatePhase": updates.phase.diagnosticName,
            "updateAutoCheck": updates.autoCheckEnabled,
            "updateTimerActive": updates.automaticCheckScheduled,
            "updateNetworkOperations": updates.networkOperations
        ]
        if let pid = whisper.processID { d["whisperOwnPID"] = Int(pid) }
        if let notice = microphoneNotice { d["microphoneFallback"] = notice }
        if let ms = dictation.lastStartLatencyMs { d["lastMicrophoneStartLatencyMs"] = ms }
        if let o = overlay { d["overlay"] = o.diagnostics } else { d["rendererError"] = rendererError ?? "unbekannt" }
        if let e = dictation.lastError { d["lastError"] = e }
        if let i = dictation.lastInfo { d["lastInfo"] = i }
        return d
    }

    @discardableResult
    func writeDiagnostics(tag: String) -> URL? {
        let dir = LabIdentity.supportDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let snap = diagnosticsSnapshot(tag: tag)
        guard let pretty = try? JSONSerialization.data(withJSONObject: snap, options: [.prettyPrinted, .sortedKeys]),
              let line = try? JSONSerialization.data(withJSONObject: snap, options: [.sortedKeys]) else { return nil }
        let latest = dir.appendingPathComponent("diagnose-letzte.json")
        try? pretty.write(to: latest)
        let log = dir.appendingPathComponent("diagnose.jsonl")
        if let h = try? FileHandle(forWritingTo: log) {
            h.seekToEndOfFile(); h.write(line); h.write("\n".data(using: .utf8)!); try? h.close()
        } else {
            try? (line + "\n".data(using: .utf8)!).write(to: log)
        }
        return latest
    }

    @objc private func writeDiagnosticsFromMenu() {
        if let url = writeDiagnostics(tag: "menue") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// `kill -USR1 <eigene PID>` schreibt die Diagnose, ohne den Renderer zu wecken (für Messungen im verborgenen Zustand).
    private func installDiagnosticsSignal() {
        signal(SIGUSR1, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        src.setEventHandler { [weak self] in self?.writeDiagnostics(tag: "sigusr1") }
        src.resume()
        signalSource = src
    }

    // MARK: Testlauf `--modelltest`: echter Download über denselben Weg wie der Knopf in der Einrichtung

    private func runModelTest(cancelAfter: Double) {
        var lastPrinted = -1
        let started = CACurrentMediaTime()
        func log(_ s: String) { print(String(format: "MODELLTEST %6.1f s  %@", CACurrentMediaTime() - started, s)); fflush(stdout) }
        log("Ausgangszustand: \(models.state.label)")
        if models.state == .ready { log("Modell bereits vorhanden – nichts zu laden"); exit(0) }
        models.onChange = { [weak self] in
            guard let self = self else { return }
            self.rebuildMenu()
            switch self.models.state {
            case .downloading(let r, let t):
                let step = t > 0 ? Int(Double(r) / Double(t) * 20) : 0     // alle 5 %
                if step != lastPrinted { lastPrinted = step; log(self.models.state.label) }
            case .ready:
                log("FERTIG: \(self.models.state.label)")
                exit(0)
            case .failed:
                log("FEHLER: \(self.models.state.label)")
                exit(1)
            case .missing:
                log("Zustand: fehlt (abgebrochen)")
                let part = self.models.modelURL.path + ".part"
                log("Teil-Datei übrig: \(FileManager.default.fileExists(atPath: part)), Zieldatei vorhanden: \(FileManager.default.fileExists(atPath: self.models.modelURL.path))")
                exit(cancelAfter > 0 ? 0 : 1)
            case .verifying:
                log(self.models.state.label)
            }
        }
        models.startDownload()
        if cancelAfter > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + cancelAfter) { [weak self] in
                log("Abbruch angefordert")
                self?.models.cancelDownload()
            }
        }
    }

    // MARK: Testlauf `--fenstertest`: eigene Fenster als PNG (ohne Bildschirmaufnahme, ohne Anzeigen)

    private func runWindowTest() {
        // Fenster nur aufbauen und in PNGs zeichnen: nichts wird angezeigt, die App kommt nicht nach vorn.
        // Vier Durchläufe: Deutsch und Englisch, je Hell- und Dunkelmodus (nur für diesen Lauf, nichts wird gespeichert).
        let dir = launchOptions.outputDir ?? LabIdentity.supportDir.appendingPathComponent("fenstertest", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        settingsWindow.snapshotMode = true
        var written: [String] = []
        var failures: [String] = []
        var passes = WindowTest.passes.makeIterator()

        func nextPass() {
            guard let pass = passes.next() else { finish(); return }
            let appearance = NSAppearance(named: pass.appearance)!
            NSApp.appearance = appearance
            if L10n.select(pass.language) {
                NSApp.mainMenu = AppMenus.mainMenu(actions: menuActions)
                settingsWindow.relocalize()
                historyWindow.relocalize()
            }
            let suffix = pass.fileSuffix
            var tiles: [(label: String, image: NSBitmapImageRep)] = []
            var sections = SettingsWindowController.Section.allCases.makeIterator()
            func nextSection() {
                guard let section = sections.next() else {
                    renderOptik { finishPass() }
                    return
                }
                renderSection(section)
            }
            // LAB Optik & Licht: „Figur & Aussehen“ noch einmal mit eingeschalteter Götterspeise (Live-Vorschau mit Brechung des
            // Display-Motivs), Lichtquelle „Passend zur Position“ und Durchklick – nur für die Abbildung, nichts wird gespeichert.
            // Zweiter Durchgang: dieselbe Karte auf einem M2 mit 8 GiB (Götterspeise gesperrt, klassisches Gel bleibt aktiv).
            func renderOptik(then done: @escaping () -> Void) {
                renderOptikVariant(name: "einstellungen-optik-\(suffix).png", { s in
                    s.figureSize = .large
                    s.bezelShadow = BezelShadowConfig(strength: 1.5, depth: 1.8)
                    s.macAssessment = MacCapability.evaluate(chipName: "Apple M2", gpuCores: 8, memoryBytes: 16 << 30, hasUnifiedMemory: true, lowPowerMode: false)
                    s.jellySupported = true
                    s.jellyGlass = true; s.jellyStrength = JellyStrengthSetting.standard; s.lightMode = .autoEdge; s.clickThrough = true
                    s.clickThroughHoverPeek = false
                    s.edgePreviewActive = true
                }) {
                    renderOptikVariant(name: "einstellungen-optik-gesperrt-\(suffix).png", { s in
                        s.jellySupported = false; s.jellyGlass = false
                        s.macAssessment = MacCapability.evaluate(chipName: "Apple M2", gpuCores: 8, memoryBytes: 8 << 30, hasUnifiedMemory: true, lowPowerMode: false)
                    }) {
                        // Eigene Farbe aktiv (7. Feld gewählt, Vorschau und Porträt in der Wunschfarbe; nur Abbildung).
                        renderOptikVariant(name: "einstellungen-figur-eigene-\(suffix).png", { s in
                            s.colorId = CustomBubbleColor.colorId; s.customColor = .standard
                        }) {
                            // Dasselbe bei der Mindestbreite 700 pt (Farbfelder brechen sauber auf 4 + 3 um).
                            renderOptikVariant(name: "einstellungen-figur-eigene-700-\(suffix).png", width: 700, { s in
                                s.colorId = CustomBubbleColor.colorId; s.customColor = .standard
                            }) { renderFlatStyles(then: done) }
                        }
                    }
                }
            }
            // Freie 3D-Stile (Etappe 2): Stilraster mit gewähltem freiem Stil, freie Position im Monitor-Bild, „Position zurücksetzen“,
            // Hinweis zu Bauch-Ablage/Rahmen-Schatten (3 wartende Dateien) und der ehrliche Lichtbrechungs-Status. Nur Abbildung.
            func renderFlatStyles(then done: @escaping () -> Void) {
                renderOptikVariant(name: "einstellungen-stil-2d-\(suffix).png", { s in
                    s.figureStyle = .afterglow
                    s.freePosition = FreePosition(x: 0.5, y: 0.5)
                }) {
                    renderOptikVariant(name: "einstellungen-stil-2d-700-\(suffix).png", width: 700, { s in
                        s.figureStyle = .echo
                        s.freePosition = FreePosition(x: 0.5, y: 0.5)
                    }) {
                        renderOptikVariant(name: "einstellungen-stil-klassisch-\(suffix).png", { s in
                            s.figureStyle = .classic
                        }) {
                            renderOptikVariant(name: "einstellungen-stil-klassisch-700-\(suffix).png", width: 700, { s in
                                s.figureStyle = .classic
                            }) { renderFreeStyles(then: done) }
                        }
                    }
                }
            }
            func renderFreeStyles(then done: @escaping () -> Void) {
                renderOptikVariant(name: "einstellungen-stil-frei-\(suffix).png", { s in
                    s.figureStyle = .velvetFlower; s.freePosition = FreePosition(x: 0.3, y: 0.62); s.bellyCount = 3
                    s.colorId = 5; s.clickThrough = true
                }) {
                    renderOptikVariant(name: "einstellungen-stil-frei-700-\(suffix).png", width: 700, { s in
                        s.figureStyle = .neonGel; s.freePosition = .standard; s.bellyCount = 1; s.colorId = 1
                    }) {
                        renderOptikVariant(name: "einstellungen-stil-lichtbrechung-\(suffix).png", { s in
                            s.figureStyle = .refraction; s.freePosition = FreePosition(x: 0.55, y: 0.45)
                            s.jellySupported = true; s.screenCaptureGranted = false; s.screenCaptureLocked = false
                            s.macAssessment = MacCapability.evaluate(chipName: "Apple M4 Pro", gpuCores: 20, memoryBytes: 24 << 30, hasUnifiedMemory: true, lowPowerMode: false)
                        }) {
                            renderOptikVariant(name: "einstellungen-stil-lichtbrechung-gesperrt-\(suffix).png", { s in
                                // 8-GB-Mac wie im Produktivbetrieb: keine Testlauf-Sperre, damit Bild und Status den echten Text zeigen
                                // („Nicht genutzt · Dieser Mac zeigt den deckenden Kristall-Look“), Monitor-Bühne ohne Demo-Brechung.
                                s.figureStyle = .refraction; s.freePosition = .standard
                                s.jellySupported = false; s.jellyGlass = false; s.screenCaptureLocked = false
                                s.macAssessment = MacCapability.evaluate(chipName: "Apple M2", gpuCores: 8, memoryBytes: 8 << 30, hasUnifiedMemory: true, lowPowerMode: false)
                            }) { renderUpdates(then: done) }
                        }
                    }
                }
            }
            // Updates: „Allgemein“ mit eingespeisten Zuständen (verfügbar, Download läuft, schreibgeschützter Ort). Kein Netzwerk:
            // der Updater ist im Testlauf gesperrt, alles hier ist nur Abbildung.
            func renderUpdates(then done: @escaping () -> Void) {
                let m = WindowTest.sampleUpdate
                let checked = Date().addingTimeInterval(-20 * 60)
                renderOptikVariant(name: "einstellungen-allgemein-update-\(suffix).png", section: .general, { s in
                    s.update = .available(m); s.updateLastCheck = checked; s.bellyCount = 2
                }) {
                    renderOptikVariant(name: "einstellungen-allgemein-update-laden-\(suffix).png", section: .general, { s in
                        s.update = .downloading(m, 0.42); s.updateLastCheck = checked
                    }) {
                        renderOptikVariant(name: "einstellungen-allgemein-update-finder-\(suffix).png", section: .general, { s in
                            s.update = .available(m); s.updateLastCheck = checked; s.updateInstallability = .manual(.readOnlyVolume)
                        }) {
                            renderOptikVariant(name: "einstellungen-allgemein-update-aktuell-\(suffix).png", section: .general, { s in
                                s.update = .upToDate; s.updateLastCheck = checked
                            }, then: done)
                        }
                    }
                }
            }
            func renderOptikVariant(name: String, section: SettingsWindowController.Section = .appearance, width: CGFloat = 760,
                                    _ override: @escaping (inout SettingsSnapshot) -> Void, then done: @escaping () -> Void) {
                settingsWindow.snapshotOverride = override
                settingsWindow.offscreenWidth = width
                settingsWindow.prepareOffscreen(section)
                settingsWindow.windowForTest?.appearance = appearance
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self = self else { return }
                    self.settingsWindow.refresh()
                    if let w = self.settingsWindow.windowForTest, let rep = WindowTest.render(w) {
                        if name.hasPrefix("einstellungen-stil-2d-") {
                            let hint = self.settingsWindow.colorHintForTest
                            let width = hint?.bounds.width ?? 0
                            let space = NSRect(x: 0, y: 0, width: width, height: 1000)
                            let required = hint?.cell?.cellSize(forBounds: space).height ?? 1000
                            let visible = hint.map { $0.visibleRect.intersection($0.bounds) } ?? .zero
                            print("FENSTERTEST \(name) Farbhinweis sichtbar \(visible.height) pt, benötigt \(required) pt")
                            if hint?.isHidden != false || width <= 0 || visible.width < width || visible.height < required {
                                failures.append("Farbhinweis " + name)
                            }
                        }
                        if WindowTest.writePNG(rep, to: dir.appendingPathComponent(name), root: dir) { written.append(name) } else { failures.append(name) }
                    } else { failures.append(name) }
                    self.settingsWindow.snapshotOverride = nil
                    self.settingsWindow.offscreenWidth = 760
                    done()
                }
            }
            func finishPass() {
                do {
                    historyWindow.prepareOffscreenForTest()
                    historyWindow.windowForTest?.appearance = appearance
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        guard let self = self else { return }
                        if let w = self.historyWindow.windowForTest, let rep = WindowTest.render(w) {
                            let name = "history-\(suffix).png"
                            if WindowTest.writePNG(rep, to: dir.appendingPathComponent(name), root: dir) { written.append(name) } else { failures.append(name) }
                            tiles.append(("History", rep))
                        } else { failures.append("history-\(suffix).png") }
                        if let sheet = WindowTest.contactSheet(tiles, title: WindowTest.sheetTitle(dark: pass.appearance == .darkAqua),
                                                               appearance: appearance) {
                            let name = "superbubble-ui-\(suffix).png"
                            if WindowTest.writePNG(sheet, to: dir.appendingPathComponent(name), root: dir) { written.append(name) } else { failures.append(name) }
                        }
                        renderSetup(pass, appearance) { nextPass() }
                    }
                }
            }
            func renderSection(_ section: SettingsWindowController.Section) {
                settingsWindow.prepareOffscreen(section)
                settingsWindow.windowForTest?.appearance = appearance
                // Einen Durchlauf der Run-Loop abwarten, damit Layout und Darstellung (Hell/Dunkel) vollständig stehen.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self = self else { return }
                    self.settingsWindow.refresh()
                    if let w = self.settingsWindow.windowForTest, let rep = WindowTest.render(w) {
                        let name = "einstellungen-\(section.slug)-\(suffix).png"
                        if WindowTest.writePNG(rep, to: dir.appendingPathComponent(name), root: dir) { written.append(name) } else { failures.append(name) }
                        tiles.append((section.title, rep))
                    } else { failures.append("einstellungen-\(section.slug)-\(suffix).png") }
                    nextSection()
                }
            }
            nextSection()
        }

        // Einrichtung: vier Assistenten-Schritte und „Allgemein“ im unfreigegebenen Zustand (eigene, gesperrte Instanzen mit
        // eingespeisten Zuständen: keine Systemabfrage, kein Download, kein Finder; Fenster werden nie angezeigt).
        func renderSetup(_ pass: WindowTest.Pass, _ appearance: NSAppearance, then done: @escaping () -> Void) {
            let suffix = pass.fileSuffix
            var tiles: [(label: String, image: NSBitmapImageRep)] = []
            var hasModel = false, mic: AVAuthorizationStatus = .notDetermined, trusted = false
            let ob = OnboardingWindowController(host: self, models: models, locked: true, hasModel: { hasModel }, microphoneStatus: { mic },
                                                accessibilityTrusted: { trusted }, engineAvailable: { true }, system: .inert, openSettings: { _ in })
            ob.snapshotMode = true
            var states = WindowTest.setupStates.makeIterator()
            func nextState() {
                guard let st = states.next() else { renderOpenGeneral(); return }
                hasModel = st.hasModel; mic = st.microphone; trusted = st.trusted
                ob.prepareOffscreen()
                ob.windowForTest?.appearance = appearance
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    ob.refresh()
                    let name = "einrichtung-\(st.step.slug)-\(suffix).png"
                    if ob.displayedStep == st.step, let w = ob.windowForTest, let rep = WindowTest.render(w) {
                        if WindowTest.writePNG(rep, to: dir.appendingPathComponent(name), root: dir) { written.append(name) } else { failures.append(name) }
                        tiles.append((L10n.f("Einrichtung · %@", st.step.title), rep))
                    } else { failures.append(name) }
                    nextState()
                }
            }
            func renderOpenGeneral() {
                let sw = SettingsWindowController(host: self, models: models, dictionary: dictionary, locked: true, accessibilityTrusted: { false },
                                                  microphoneStatus: { .notDetermined }, previewEngineFactory: { nil }, system: .inert)
                sw.snapshotMode = true
                sw.prepareOffscreen(.general)
                sw.windowForTest?.appearance = appearance
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    sw.refresh()
                    let name = "einstellungen-allgemein-offen-\(suffix).png"
                    if let w = sw.windowForTest, let rep = WindowTest.render(w) {
                        if WindowTest.writePNG(rep, to: dir.appendingPathComponent(name), root: dir) { written.append(name) } else { failures.append(name) }
                        tiles.append((L10n.t("Allgemein · noch nicht freigegeben"), rep))
                    } else { failures.append(name) }
                    let sheetName = "superbubble-einrichtung-\(suffix).png"
                    if let sheet = WindowTest.contactSheet(tiles, title: WindowTest.setupSheetTitle(dark: pass.appearance == .darkAqua),
                                                           appearance: appearance, columns: 5, tileWidth: 560) {
                        if WindowTest.writePNG(sheet, to: dir.appendingPathComponent(sheetName), root: dir) { written.append(sheetName) } else { failures.append(sheetName) }
                    } else { failures.append(sheetName) }
                    ob.close(); sw.windowForTest?.close()
                    done()
                }
            }
            nextState()
        }

        func finish() {
            print("FENSTERTEST \(written.count) PNGs geschrieben nach \(dir.path)" + (failures.isEmpty ? "" : " – FEHLER: \(failures.joined(separator: ", "))"))
            for n in written { print("  \(n)") }
            print("FENSTERTEST Vorschau: Metal \(settingsWindow.previewEngineAvailable ? "ja" : "nein"), aktiv \(settingsWindow.previewActive), Render-Ziele \(settingsWindow.previewHasTargets)")
            fflush(stdout)
            if !failures.isEmpty { exit(1) }
            NSApp.terminate(nil)
        }

        nextPass()
    }

    // MARK: Testlauf `--transkribiere`

    private var transcribeTestFinished = false

    private func finishTranscribeTest() {
        guard !transcribeTestFinished else { return }
        transcribeTestFinished = true
        var result: [String: Any] = ["time": ISO8601DateFormatter().string(from: Date())]
        if let e = dictation.lastError { result["error"] = e }
        if let i = dictation.lastInfo { result["info"] = i }
        if let entry = history.entries.first {
            result["text"] = entry.text
            result["status"] = entry.status.rawValue
            result["processingMs"] = entry.processingMs
            result["durationSeconds"] = entry.durationSeconds
        }
        result["diagnostics"] = diagnosticsSnapshot(tag: "transkribiere")
        if let dir = launchOptions.outputDir {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: dir.appendingPathComponent("transkript-test.json"))
            }
        }
        print("TRANSKRIPT-TEST: \(dictation.lastError ?? dictation.lastInfo ?? "ohne Ergebnis")")
        fflush(stdout)
        if !launchOptions.stay {
            // Dem Zielfenster kurz Zeit geben, das Einfügen zu verarbeiten, dann regulär beenden.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NSApp.terminate(nil) }
        }
    }
}

extension FreeVoiceInput {
    /// 1:1 aus dem freien Stimm-Kanal der Aufnahme (`AudioCapture.freeVoiceSignals()`).
    init(_ s: FreeVoiceSignals) {
        self.init(loudness: s.loudness, bass: s.bass, mid: s.mid, high: s.high, whisper: s.whisper,
                  syllable: s.syllable, phrase: s.phrase, rms: s.rms, anger: s.anger,
                  chest: s.chest, lowMid: s.lowMid, openMid: s.openMid, upperMid: s.upperMid, presence: s.presence, sibilance: s.sibilance,
                  centroid: s.centroid, flatness: s.flatness, flux: s.flux, fluxHigh: s.fluxHigh,
                  pitch: s.pitch, voiced: s.voiced, vowelOpen: s.vowelOpen, vowelBright: s.vowelBright, hasTimbre: s.hasTimbre)
    }
}
