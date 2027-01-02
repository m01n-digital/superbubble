import Cocoa
import AVFoundation

enum ScreenCaptureNotice {
    case requestFailed, settingsFailed

    var text: String {
        switch self {
        case .requestFailed:
            return L10n.t("Superbubble hat keinen Zugriff erhalten. Öffne die Systemeinstellungen und schalte Superbubble unter „Bildschirm- & Systemaudioaufnahme“ ein.")
        case .settingsFailed:
            return L10n.t("Öffne im Apple-Menü die Systemeinstellungen und wähle unter „Datenschutz & Sicherheit“ die Bildschirm- & Systemaudioaufnahme.")
        }
    }
}

/// Momentaufnahme des App-Zustands für das Einstellungsfenster (liefert der AppDelegate, Prüfungen ein Ersatz).
struct SettingsSnapshot {
    var hotkeyKey: HotkeyMonitor.Key = .rightCommand
    /// Kurzstatus der Diktier-Taste und ob sie gerade lauscht.
    var customShortcut: CustomShortcut?
    var hotkeyLabel: String { customShortcut?.label ?? hotkeyKey.label }
    var mode = DictationMode.automatic
    var microphoneUID = ""
    var microphoneName = ""
    var muteMedia = false
    var sounds = true
    var removeFillers = false
    var hotkeyActive = false
    var hotkeyStatusText = ""
    /// Eine ältere Bubblehead-App (Original oder Lab) läuft: der Hotkey ist pausiert (keine Doppelaufnahme).
    var olderAppRunning = false
    var engineAvailable = false
    var engineStateText = "aus"
    var colorId = 3
    /// Wunschfarbe für Farb-ID 6 („Eigene Farbe“).
    var customColor = CustomBubbleColor.standard
    var position: OverlayPosition = .standard
    var pinnedDisplayUUID: String?
    var shoutUppercase = true
    var restoreClipboard = false
    var launchAtLogin: LaunchAtLogin.Status = .notRegistered
    var launchAtLoginText = ""
    var launchAtLoginRestricted = false
    var launchAtLoginError: String?
    var dictationIdle = true
    /// Ein echtes Diktat läuft (sperrt die Dauer-Vorschau am Rand; die Vorschau selbst sperrt sich nie).
    var dictationRunning = false
    /// Dauer-Vorschau am echten Bildschirmrand ist an.
    var edgePreviewActive = false
    var overlayAvailable = true
    var dataDir: URL = LabIdentity.supportDir
    /// Gewählte App-Sprache (auto/de/en) und Diktier-Sprache (Whisper).
    var appLanguage: AppLanguage = .auto
    var dictationLanguage: DictationLanguage = .standard
    /// LAB Optik & Licht (Standard: wie bisher).
    var figureSize: FigureSize = .medium
    /// Freie 3D-Stile (Etappe 2): Darstellungsstil und freie Position.
    var figureStyle: FigureStyle = .classic
    var freePosition: FreePosition = .standard
    var bezelShadow = BezelShadowConfig.standard
    var lightMode: LightMode = .standard
    var jellyGlass = false
    /// Götterspeise auf diesem Mac verfügbar (Apple Silicon ab 16 GiB). false = Schalter gesperrt, klassisches Gel bleibt.
    var jellySupported = false
    var jellyStrength = JellyStrengthSetting.standard
    var clickThrough = false
    var clickThroughHoverPeek = false
    /// Leistungseinschätzung dieses Macs (nil = unbekannt).
    var macAssessment: MacCapability.Assessment?
    /// Bildschirmaufnahme erteilt (rein lesend geprüft); im Testlauf immer false und gesperrt (keine Abfrage).
    var screenCaptureGranted = false
    var screenCaptureLocked = false
    /// Ehrlicher Live-Status der Aufnahme und ob der Nutzer gerade um Freigabe gebeten hat (Neustart-Hinweis).
    var captureLiveState: BackdropCapture.LiveState = .idle
    var screenCaptureRequested = false
    var screenCaptureNotice: ScreenCaptureNotice?
    var screenCaptureRequestPending = false
    /// Updates: Version dieser App, Zustand des Updaters, automatische Prüfung, Installationsweg und Bauch-Ablage (Hinweis).
    var appVersion = "0"
    var appBuild = 0
    var update: UpdateCoordinator.Phase = .idle
    var updateAutoCheck = true
    var updateLastCheck: Date?
    var updateInstallability: AppUpdater.Installability = .direct(URL(fileURLWithPath: "/Applications/Superbubble.app"))
    var bellyCount = 0
}

/// Was das Fenster auslösen kann. Alles läuft über `SettingsHost.perform`; im gesperrten Testlauf kommt davon nichts an,
/// was Einstellungen, Modelle, Dateien oder den Autostart verändert.
enum SettingsAction: Equatable {
    /// Stumme Demo an der echten Figur. `talkThink`/`expressions`/`confused`: Touren (Menü, ältere Wege);
    /// die sechs Einzelfälle spielen genau den in der Vorschau gewählten Ausdruck (Knopf „Am echten Bildschirmrand testen“).
    enum Preview: Equatable { case talkThink, expressions, confused, plappern, nachdenken, schreien, fluestern, aha, hae }
    case hotkey(HotkeyMonitor.Key)
    case shortcutRecording(Bool)
    case customShortcut(CustomShortcut)
    case mode(DictationMode)
    case microphone(String, String)
    case muteMedia(Bool)
    case sounds(Bool)
    case previewSound
    case removeFillers(Bool)
    case color(Int)
    /// Wunschfarbe aus dem Farbwähler (wählt zugleich Farb-ID 6). Live beim Ziehen, gedrosselt.
    case customColor(CustomBubbleColor)
    case position(OverlayPosition)
    case display(String?)
    case shoutUppercase(Bool)
    case restoreClipboard(Bool)
    case launchAtLogin(Bool)
    case openLoginItems
    case selectModel(ModelStore.WhisperModel)
    case downloadModel(ModelStore.WhisperModel)
    case cancelDownload
    case deleteModel(ModelStore.WhisperModel)
    case preview(Preview)
    /// Dauer-Vorschau am echten Bildschirmrand an/aus und ein Ausdruck an der echten Figur (nur bei laufender Dauer-Vorschau).
    case edgePreview(Bool)
    case edgeExpression(FigurePreviewController.Expression)
    case saveDictionary(prompt: String, rules: [ReplacementRule])
    case writeDiagnostics
    case revealDataDir
    case accessibilityGranted
    /// Einrichtungsassistenten öffnen (reine Navigation; die App öffnet ihn nie in einem Testlauf).
    case openOnboarding
    case appLanguage(AppLanguage)
    case dictationLanguage(DictationLanguage)
    /// LAB Optik & Licht
    case figureSize(FigureSize)
    /// Freie 3D-Stile: Stil (live), freie Position (Klick/Ziehen im Monitor-Bild, live) und „Position zurücksetzen“.
    case figureStyle(FigureStyle)
    case freePosition(FreePosition)
    case resetFreePosition
    case bezelShadow(BezelShadowConfig)
    case lightMode(LightMode)
    case jellyGlass(Bool)
    case jellyStrength(Double)
    case clickThrough(Bool)
    case clickThroughHoverPeek(Bool)
    /// Nur auf ausdrücklichen Klick: Systemabfrage „Bildschirmaufnahme“ bzw. Systemeinstellungen öffnen (nie im Testlauf).
    case screenCaptureGranted
    case requestScreenCapture
    case openScreenCaptureSettings
    /// Updates (nie im Testlauf: dort gesperrt, kein Netzwerk).
    case checkForUpdates
    case installUpdate
    case cancelUpdate
    case skipUpdate
    case revealUpdate
    case autoCheckUpdates(Bool)

    /// Nur Anzeige/Navigation (ändert keine Daten): auch im gesperrten Testlauf erlaubt.
    var isReadOnly: Bool {
        switch self {
        // „Anmeldeobjekte öffnen“ ruft ServiceManagement auf: nie im gesperrten Testlauf (deshalb nicht „nur Anzeige“).
        case .revealDataDir, .openOnboarding: return true
        default: return false
        }
    }
}

protocol SettingsHost: AnyObject {
    func settingsSnapshot() -> SettingsSnapshot
    /// Führt die Aktion aus. Rückgabe: Fehlermeldung, falls sie fehlschlug (z. B. Wörterbuch nicht schreibbar), sonst nil.
    @discardableResult
    func perform(_ action: SettingsAction) -> String?
}

/// Natives Einstellungsfenster (Seitenleiste + 5 Bereiche). Ersetzt Einrichtungs- und Wörterbuch-Fenster.
/// Systemabfragen (Mikrofon, Bedienungshilfen) kommen nur nach einem Klick hier, nie beim App-Start.
final class SettingsWindowController: NSObject, NSWindowDelegate, NSTextViewDelegate, NSTextFieldDelegate {
    enum Section: Int, CaseIterable {
        case general, appearance, model, dictionary, diagnostics

        var title: String {
            switch self {
            case .general: return L10n.t("Allgemein")
            case .appearance: return L10n.t("Figur & Aussehen")
            case .model: return L10n.t("Sprachmodell")
            case .dictionary: return L10n.t("Wörterbuch")
            case .diagnostics: return L10n.t("Erweitert & Diagnose")
            }
        }
        var subtitle: String {
            switch self {
            case .general: return L10n.t("Diktier-Taste, Sprache, Verhalten beim Start und Berechtigungen.")
            case .appearance: return L10n.t("Stil, Farbe, Platz auf dem Bildschirm und Ausdruck der Figur.")
            case .model: return L10n.t("Alle Modelle erkennen Sprache direkt auf diesem Mac.")
            case .dictionary: return L10n.t("Eigene Begriffe und feste Ersetzungen für bessere Ergebnisse.")
            case .diagnostics: return L10n.t("App-Infos, Sprach-Engine und Datenordner.")
            }
        }
        var symbol: String {
            switch self {
            case .general: return "gearshape.fill"
            case .appearance: return "sparkles"
            case .model: return "waveform"
            case .dictionary: return "text.book.closed.fill"
            case .diagnostics: return "stethoscope"
            }
        }
        var tileColor: NSColor {
            switch self {
            case .general: return .systemGray
            case .appearance: return .systemPink
            case .model: return .systemBlue
            case .dictionary: return .systemOrange
            case .diagnostics: return .systemGreen
            }
        }
        /// Dateiname-Teil der Fenstertest-PNGs.
        var slug: String {
            switch self {
            case .general: return "allgemein"
            case .appearance: return "figur"
            case .model: return "modell"
            case .dictionary: return "woerterbuch"
            case .diagnostics: return "diagnose"
            }
        }
    }

    /// Farbfelder in Anzeige-Reihenfolge (Farb-ID, lokalisierter Name); zuletzt die frei wählbare eigene Farbe.
    static var colorChoices: [(id: Int, name: String)] {
        [(3, L10n.t("Lava")), (1, L10n.t("Kobalt")), (2, L10n.t("Sonnengelb")), (0, L10n.t("Mint")), (4, L10n.t("SlimeGrün")), (5, L10n.t("Himbeere")),
         (CustomBubbleColor.colorId, L10n.t("Eigene Farbe"))]
    }

    /// Einstellungsbereich „Datenschutz & Sicherheit → Bedienungshilfen“, in dieser Reihenfolge versucht.
    static let accessibilitySettingsURLs = [
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        "x-apple.systempreferences:com.apple.preference.security"
    ]
    static let microphoneSettingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    static var accessibilityManualPath: String {
        L10n.t("Von Hand: Apple-Menü → Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen → „Superbubble“ einschalten. Fehlt die App in der Liste, mit „+“ hinzufügen (meist im Ordner „Programme“).")
    }

    // MARK: Abhängigkeiten

    private weak var host: SettingsHost?
    private let models: ModelStore
    private let dictionary: DictionaryStore
    /// Testlauf: nichts verändern (Einstellungen, Modelle, Dateien, Autostart, Systemabfragen).
    let locked: Bool
    private let accessibilityTrusted: () -> Bool
    private let microphoneStatus: () -> AVAuthorizationStatus
    /// Legt den eigenen Vorschau-Renderer an (nur beim ersten Öffnen von „Figur & Aussehen“). nil = kein Metal.
    private let previewEngineFactory: () -> FigurePreviewEngine?
    /// Systemabfragen (Mikrofon, Bedienungshilfen, Systemeinstellungen, Finder, nach vorn holen). Prüfungen: Zähler.
    private let system: SetupSystemActions

    /// Fenster-PNG: Seitenleiste als gezeichnete Fläche statt Material (Material lässt sich offscreen nicht abbilden),
    /// Vorschau als synchron gerenderter Metal-Frame statt laufender MTKView.
    var snapshotMode = false
    /// Nur Prüfungen: Vorschau auch im nie angezeigten Fenster starten (sonst läuft sie nur bei sichtbarem Fenster).
    var previewRequiresVisibleWindow = true
    /// Zählt Aktionen, die die Sperre abgefangen hat (Prüfungen).
    private(set) var blockedActions = 0
    /// Fenster wird geschlossen (Dauer-Vorschau am Rand beenden: Zero-Idle).
    var onClose: (() -> Void)?

    private var window: NSWindow?
    var readMicrophones: () -> [MicrophoneDevice] = { [] }
    private var microphones: [MicrophoneDevice] = []
    private var recorder: Any?
    private weak var recorderButton: NSButton?

    private var refreshTimer: Timer?
    private var activeObserver: NSObjectProtocol?
    private var keyObserver: NSObjectProtocol?
    private var lastTrusted: Bool?
    private var lastMicAuthorized: Bool?
    private var lastScreenCaptureGranted: Bool?
    private(set) var currentSection: Section = .general

    private var sidebarItems: [SidebarItemView] = []
    private let contentStack = NSStackView()
    private let pageTitle = NSTextField(labelWithString: "")
    private let pageSubtitle = NSTextField(labelWithString: "")
    private var scrollView: NSScrollView?
    private var sidebarSnapshotFill: NSView?
    private var pages: [Section: NSView] = [:]
    private var updaters: [Section: (SettingsSnapshot) -> Void] = [:]
    /// Wie oft die Oberfläche in eine neue Sprache umgebaut wurde (Prüfungen).
    private(set) var relocalizations = 0

    init(host: SettingsHost, models: ModelStore, dictionary: DictionaryStore, locked: Bool,
         accessibilityTrusted: @escaping () -> Bool = { PasteService.isTrusted },
         microphoneStatus: @escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) },
         previewEngineFactory: @escaping () -> FigurePreviewEngine? = { FigurePreviewEngine.make() },
         system: SetupSystemActions = .live) {
        self.host = host
        self.models = models
        self.dictionary = dictionary
        self.locked = locked
        self.accessibilityTrusted = accessibilityTrusted
        self.microphoneStatus = microphoneStatus
        self.previewEngineFactory = previewEngineFactory
        self.system = system
        super.init()
    }

    var isVisible: Bool { window?.isVisible ?? false }
    var windowForTest: NSWindow? { window }

    // MARK: Einrichtung

    /// Fehlende Voraussetzungen fürs Diktieren (leer = alles bereit).
    static func missingRequirements(models: ModelStore, engineAvailable: Bool, micAuthorized: Bool, accessibilityTrusted: Bool) -> [String] {
        var m: [String] = []
        if models.usablePath == nil { m.append(L10n.t("Sprachmodell laden")) }
        if !engineAvailable { m.append(L10n.t("Sprach-Engine fehlt (Entwicklungsbuild ohne whisper-server)")) }
        if !micAuthorized { m.append(L10n.t("Mikrofon erlauben")) }
        if !accessibilityTrusted { m.append(L10n.t("Bedienungshilfen freigeben")) }
        return m
    }

    static func isSetupComplete(models: ModelStore, engineAvailable: Bool,
                                micAuthorized: Bool = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                                accessibilityTrusted: Bool = PasteService.isTrusted) -> Bool {
        missingRequirements(models: models, engineAvailable: engineAvailable, micAuthorized: micAuthorized, accessibilityTrusted: accessibilityTrusted).isEmpty
    }

    static func needsAttention(models: ModelStore, engineAvailable: Bool) -> Bool {
        !isSetupComplete(models: models, engineAvailable: engineAvailable)
    }

    /// Erststart: fehlt ein benutzbares Modell, direkt der Modell-Bereich, sonst „Allgemein“ (mit Einrichtungs-Hinweis).
    static func initialSection(models: ModelStore) -> Section {
        models.usablePath == nil ? .model : .general
    }

    // MARK: Anzeigen

    func show(_ section: Section? = nil) {
        prepareForShow(section)
        guard let w = window else { return }
        system.activateApp()
        let opening = !w.isVisible
        if opening && !w.isMiniaturized { w.center() }
        system.orderFront(w)
        // Beim ersten Anzeigen wählt AppKit unter Umständen selbst das erste Farbfeld aus.
        if opening && w.firstResponder is ColorSwatchView { w.makeFirstResponder(nil) }
        if activeObserver == nil {
            // Rückkehr aus den Systemeinstellungen: Freigaben sofort neu lesen.
            activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            }
        }
        if keyObserver == nil {
            // Fenster wird wieder aktiv (z. B. Rückkehr aus den Systemeinstellungen): Freigaben und Aufnahme-Status sofort neu.
            keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [weak self] _ in
                self?.refresh()
            }
        }
        if refreshTimer == nil {
            // Nur solange das Fenster offen ist: Freigaben werden außerhalb der App erteilt und müssen nachgelesen werden.
            let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.refresh() }
            t.tolerance = 0.5
            RunLoop.main.add(t, forMode: .common)
            refreshTimer = t
        }
        updatePreviewActivity()
    }

    /// Alles für das Anzeigen vorbereiten, ohne das Fenster nach vorn zu holen (auch für Prüfungen).
    /// Ein offenes Fenster oder ein ungespeicherter Wörterbuch-Entwurf wird NICHT mit dem gespeicherten Stand überschrieben.
    func prepareForShow(_ section: Section? = nil) {
        if window == nil { build() }
        if !locked { microphones = readMicrophones() }
        let alreadyOpen = window?.isVisible ?? false
        if !alreadyOpen && !dictionaryDirty {
            dictionary.reloadIfModified()
            populateDictionary()
        }
        select(section ?? currentSection)
    }

    func windowWillClose(_ notification: Notification) {
        endShortcutRecording()
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let o = activeObserver { NotificationCenter.default.removeObserver(o) }
        activeObserver = nil
        if let o = keyObserver { NotificationCenter.default.removeObserver(o) }
        keyObserver = nil
        detachColorPanel(keepPending: true)   // letzte Wunschfarbe übernehmen, Farbwähler lösen und schließen
        cancelStyleThumbnails()   // laufende Kachel-Arbeit beenden; beim Wiederöffnen wird Fehlendes neu geplant
        stopPreview()   // Zero-Idle: sofort anhalten und Render-Ziele freigeben
        onClose?()      // Dauer-Vorschau am echten Rand beenden
    }

    func windowDidMiniaturize(_ notification: Notification) { updatePreviewActivity() }
    func windowDidDeminiaturize(_ notification: Notification) { updatePreviewActivity() }
    /// Verdeckt, ausgeblendet (⌘H) oder auf einem anderen Space: Vorschau anhalten; wieder sichtbar: weiter.
    func windowDidChangeOcclusionState(_ notification: Notification) { updatePreviewActivity() }

    /// Breite des Fensters für Fenster-PNGs und Prüfungen (Standard 760 pt, Mindestbreite 700 pt = `minSize`).
    var offscreenWidth: CGFloat = 760
    /// Prüfungen: Farbfeld-Reihe der Seite „Figur & Aussehen“.
    private(set) weak var swatchGridForTest: SwatchGridView?
    private(set) weak var colorHintForTest: WrappingLabel?

    /// Nur für Fenster-PNGs/Prüfungen: aufbauen und füllen, ohne das Fenster zu zeigen oder die App nach vorn zu holen.
    func prepareOffscreen(_ section: Section) {
        if window == nil { build() }
        populateDictionary()
        select(section)
        guard let win = window else { return }
        win.setContentSize(NSSize(width: offscreenWidth, height: 560))
        win.contentView?.layoutSubtreeIfNeeded()
        if snapshotMode, let doc = scrollView?.documentView {
            // Fenster-PNG: Fenster auf die Inhaltshöhe ziehen (es ist frei vergrößerbar), damit jeder Bereich ganz sichtbar ist.
            for _ in 0..<3 { win.contentView?.layoutSubtreeIfNeeded() }
            refresh()
            let needed = doc.fittingSize.height + 34
            win.setContentSize(NSSize(width: offscreenWidth, height: max(560, min(2400, needed))))
            win.contentView?.layoutSubtreeIfNeeded()
        }
    }

    func select(_ section: Section) {
        if section != .general { endShortcutRecording() }
        if window == nil { build() }
        currentSection = section
        for item in sidebarItems { item.isSelected = item.index == section.rawValue }
        pageTitle.stringValue = section.title
        pageSubtitle.stringValue = section.subtitle
        let isNew = pages[section] == nil
        let page = pages[section] ?? buildPage(section)
        pages[section] = page
        if isNew && section == .dictionary { populateDictionary() }
        if contentStack.arrangedSubviews.count > 2 {
            contentStack.arrangedSubviews[2...].forEach { $0.removeFromSuperview() }
        }
        contentStack.addArrangedSubview(page)
        page.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -2 * SettingsStyle.pageInsetX).isActive = true
        refresh()
        if section == .appearance { window?.recalculateKeyViewLoop() }
        scrollView?.contentView.scroll(to: .zero)
        scrollView?.reflectScrolledClipView(scrollView!.contentView)
        window?.contentView?.layoutSubtreeIfNeeded()
        updatePreviewActivity()
    }

    /// Anzeige an den echten Zustand anpassen (nur der sichtbare Bereich; Eingaben im Wörterbuch bleiben unberührt).
    func refresh() {
        guard window != nil, !isRefreshing else { return }   // Schutz gegen Re-Entranz (Host ruft synchron refresh())
        let trusted = accessibilityTrusted()
        let newlyGranted = lastTrusted == false && trusted
        let micAuthorized = microphoneStatus() == .authorized
        let newlyAuthorized = lastMicAuthorized == false && micAuthorized
        lastMicAuthorized = micAuthorized
        lastTrusted = trusted   // VOR dem Rückruf merken: ein erneutes refresh() sieht „erteilt“ und meldet nicht noch einmal
        isRefreshing = true
        if !locked, isVisible, currentSection == .general { microphones = readMicrophones() }
        let s = snapshot
        let newlyCaptureGranted = lastScreenCaptureGranted == false && s.screenCaptureGranted
        lastScreenCaptureGranted = s.screenCaptureGranted
        updaters[currentSection]?(s)
        sidebarSnapshotFill?.isHidden = !snapshotMode
        isRefreshing = false
        if newlyGranted || newlyAuthorized || newlyCaptureGranted { focusAfterPermissionChange() }
        if newlyCaptureGranted { send(.screenCaptureGranted) }
        if newlyGranted { send(.accessibilityGranted) }   // darf synchron refresh() auslösen: feuert genau einmal
    }

    private var isRefreshing = false

    // MARK: Sprache (Live-Umschaltung ohne Neustart)

    /// Baut Seitenleiste, Fenstertitel und alle Bereiche in der aktuellen Sprache (`L10n.current`) neu auf. Der gewählte
    /// Bereich bleibt, ein ungespeicherter Wörterbuch-Entwurf (Text, Regeln, Status „ungespeichert“) bleibt vollständig erhalten.
    func relocalize() {
        guard let win = window else { return }
        endShortcutRecording()
        let keepSection = currentSection
        stopPreview()
        pages.removeAll()
        updaters.removeAll()
        sidebarItems.removeAll()
        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        buildContent(win)
        for row in ruleRows {
            row.original.placeholderString = L10n.t("Erkannt")
            row.with.placeholderString = L10n.t("Ersetzen durch")
        }
        dictStatus.stringValue = L10n.display(dictStatus.stringValue)   // „Gespeichert“ / Speicherfehler in der neuen Sprache
        relocalizations += 1
        select(keepSection)
    }

    // MARK: Vorschau (Zero-Idle)

    private var previewEngine: FigurePreviewEngine?
    private var previewEngineTried = false
    private(set) var previewController: FigurePreviewController?
    private weak var stage: DisplayStageView?
    private var lastPreviewExpression: FigurePreviewController.Expression = .plappern
    private var snapshotKey: String?

    /// Vorschau-Renderer: einmalig bei Bedarf (eigener Renderer, nie der des Desktop-Overlays).
    private func ensurePreviewEngine() -> FigurePreviewEngine? {
        if !previewEngineTried {
            previewEngineTried = true
            previewEngine = previewEngineFactory()
        }
        return previewEngine
    }

    private func ensurePreviewController(colorId: Int, position: OverlayPosition) -> FigurePreviewController? {
        if let p = previewController { return p }
        guard let e = ensurePreviewEngine() else { return nil }
        let p = FigurePreviewController(engine: e, colorId: colorId, position: position)
        previewController = p
        return p
    }

    /// Soll die Live-Figur gerade laufen? Nur sichtbares, nicht minimiertes, nicht verdecktes Fenster im Bereich „Figur & Aussehen“.
    var previewShouldRun: Bool {
        guard let win = window, !snapshotMode, currentSection == .appearance, previewController != nil else { return false }
        if !previewRequiresVisibleWindow { return true }
        return win.isVisible && !win.isMiniaturized && win.occlusionState.contains(.visible)
    }

    func updatePreviewActivity() {
        guard let p = previewController else { return }
        if previewShouldRun { p.activate() } else { stopPreview() }
    }

    /// Sofort anhalten: `isPaused = true`, Vorschau-Timer gestoppt, `releaseTransientResources()` (keine Render-Ziele).
    private func stopPreview() {
        previewController?.deactivate()
        previewEngine?.renderer.releaseTransientResources()
    }

    /// Diagnose: läuft die Vorschau, hält ihr Renderer Render-Ziele?
    var previewActive: Bool { previewController?.isActive ?? false }
    var previewPaused: Bool { previewController?.view.isPaused ?? true }
    var previewHasTargets: Bool { previewEngine?.renderer.hasTargets ?? false }
    var previewEngineAvailable: Bool { previewEngine != nil }
    var previewEngineForTest: FigurePreviewEngine? { previewEngine }

    private func playPreviewExpression(_ e: FigurePreviewController.Expression) {
        lastPreviewExpression = e
        previewController?.play(e)
        // Läuft die Dauer-Vorschau am echten Rand, spielt die echte Figur denselben Ausdruck (danach ruhiges Plappern).
        if snapshot.edgePreviewActive { send(.edgeExpression(e)) }
        refresh()   // Hinweis nennt den gewählten Ausdruck
    }

    /// Zuletzt in der Vorschau gewählter Ausdruck (bestimmt die Demo am echten Rand).
    var lastPreviewExpressionForTest: FigurePreviewController.Expression { lastPreviewExpression }

    // MARK: Eigene Farbe (nativer Farbwähler)

    /// Live-Aktualisierung der Seite „Figur & Aussehen“ (Vorschau, Feld, Porträt) beim Ziehen im Farbwähler.
    private var customColorLiveUpdate: ((CustomBubbleColor) -> Void)?
    /// Vorzustand des geteilten Farbwählers vor unserer Übernahme (bisheriger Empfänger nur schwach gehalten).
    private struct PanelLoan {
        weak var target: AnyObject?
        var action: Selector?
        var showsAlpha: Bool
        var isContinuous: Bool
        var wasVisible: Bool
    }
    /// non-nil, solange wir den Farbwähler übernommen haben.
    private var panelLoan: PanelLoan?
    /// Den Farbwähler haben wir geöffnet (nur dann schließen wir ihn wieder).
    var colorPanelOpenedByUs: Bool { panelLoan.map { !$0.wasVisible } ?? false }
    /// Ziel und Aktion des Farbwählers zeigen (noch) auf dieses Fenster.
    var colorPanelTargetsUs: Bool {
        panelLoan != nil && NSColorPanel.sharedColorPanelExists && SettingsWindowController.panelIsOurs(NSColorPanel.shared, self)
    }
    /// Drosselung: höchstens ~30 Übernahmen pro Sekunde (Figur, Vorschau, Menüleiste), die letzte kommt immer an.
    private var pendingCustomColor: CustomBubbleColor?
    private var customColorThrottle: Timer?
    /// Porträt der eigenen Farbe: höchstens ~8 Metal-Renderings pro Sekunde, immer mit der zuletzt gewählten Farbe.
    private var customPortraitTimer: Timer?
    private var customPortraitTarget: (color: CustomBubbleColor, swatch: ColorSwatchView?)?
    /// Prüfungen: wie oft der Farbwähler geöffnet bzw. eine Wunschfarbe übernommen wurde.
    private(set) var colorPanelOpens = 0
    private var customColorsSent = 0
    var customColorsSentForTest: Int { customColorsSent }

    deinit { detachColorPanel(keepPending: false, deallocating: true) }

    // NSColorPanel hat nur öffentliche Setter. Die Getter `target`/`action` beantwortet AppKit (geprüft per `responds(to:)`);
    // fehlen sie, gilt die eigene Buchführung (`panelLoan`), Fremd-Empfänger werden dann nicht wiederhergestellt.
    private static func panelTarget(_ p: NSColorPanel) -> AnyObject? {
        let sel = NSSelectorFromString("target")
        guard p.responds(to: sel) else { return nil }
        return p.perform(sel)?.takeUnretainedValue()
    }
    private static func panelAction(_ p: NSColorPanel) -> Selector? {
        let sel = NSSelectorFromString("action")
        guard p.responds(to: sel), let imp = p.method(for: sel) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Selector?
        return unsafeBitCast(imp, to: Getter.self)(p, sel)
    }
    private static var panelAccessorsAvailable: Bool {
        NSColorPanel.instancesRespond(to: NSSelectorFromString("target")) && NSColorPanel.instancesRespond(to: NSSelectorFromString("action"))
    }
    /// Gehören Ziel UND Aktion gerade uns?
    private static func panelIsOurs(_ p: NSColorPanel, _ me: SettingsWindowController) -> Bool {
        guard panelAccessorsAvailable else { return me.panelLoan != nil }
        return panelTarget(p) === me && panelAction(p) == #selector(colorPanelChanged(_:))
    }

    /// Klick auf ein Farbfeld. „Eigene Farbe“ wählt Farb-ID 6 und öffnet den Farbwähler (auch bei schon aktiver eigener
    /// Farbe); eine feste Farbe löst den Farbwähler. Gesperrt (Testlauf): nur `blockedActions`, kein Farbwähler.
    private func pickColor(_ id: Int) {
        guard !snapshot.figureStyle.hasOwnColors else { return }
        if id == CustomBubbleColor.colorId {
            guard send(.color(id)) else { return }
            openColorPanel()
        } else {
            detachColorPanel(keepPending: false)
            send(.color(id))
        }
    }

    private func openColorPanel() {
        guard !locked else { blockedActions += 1; return }
        let panel = NSColorPanel.shared
        // Vorzustand nur sichern, wenn der Farbwähler gerade nicht (mehr) an uns hängt.
        if !(panelLoan != nil && SettingsWindowController.panelIsOurs(panel, self)) {
            panelLoan = PanelLoan(target: SettingsWindowController.panelTarget(panel), action: SettingsWindowController.panelAction(panel),
                                  showsAlpha: panel.showsAlpha, isContinuous: panel.isContinuous, wasVisible: panel.isVisible)
        }
        panel.setTarget(nil)          // Startfarbe setzen, ohne sie an irgendwen als Änderung zu melden
        panel.setAction(nil)
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = snapshot.customColor.nsColor
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        colorPanelOpens += 1
        panel.orderFront(nil)
    }

    @objc func colorPanelChanged(_ sender: NSColorPanel) {
        guard !locked, !snapshot.figureStyle.hasOwnColors, colorPanelTargetsUs, let c = CustomBubbleColor(color: sender.color) else { return }
        pendingCustomColor = c
        if customColorThrottle == nil { flushCustomColor() }
    }

    /// Einmal-Timer auf dem Hauptlauf in allen üblichen Modi (auch `eventTracking` beim Ziehen im Farbwähler).
    private static func commonTimer(_ interval: TimeInterval, _ block: @escaping (Timer) -> Void) -> Timer {
        let t = Timer(timeInterval: interval, repeats: false, block: block)
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    private func flushCustomColor() {
        guard let c = pendingCustomColor else { customColorThrottle = nil; return }
        pendingCustomColor = nil
        if c != snapshot.customColor || snapshot.colorId != CustomBubbleColor.colorId {
            send(.customColor(c))
            customColorsSent += 1
        }
        customColorLiveUpdate?(c)
        customColorThrottle = SettingsWindowController.commonTimer(1.0 / 30) { [weak self] _ in
            self?.customColorThrottle = nil
            if self?.pendingCustomColor != nil { self?.flushCustomColor() }
        }
    }

    /// Farbwähler ablösen. Gehören Ziel und Aktion noch uns: bisherigen Empfänger samt Aktion, `showsAlpha` und
    /// `isContinuous` wiederherstellen und nur schließen, wenn wir ihn geöffnet haben. Hat inzwischen jemand anderes
    /// übernommen: nichts anfassen. Erzeugt nie einen Farbwähler. `keepPending`: noch gedrosselte letzte Farbe übernehmen.
    /// `deallocating`: AppKit hält das Ziel des Farbwählers schwach; im `deinit` ist es schon genullt. Dann gilt die Bindung als
    /// unsere, wenn die Aktion noch unsere ist und kein anderes Ziel gesetzt wurde.
    private func detachColorPanel(keepPending: Bool, deallocating: Bool = false) {
        if keepPending, pendingCustomColor != nil { customColorThrottle?.invalidate(); customColorThrottle = nil; flushCustomColor() }
        customColorThrottle?.invalidate()
        customColorThrottle = nil
        pendingCustomColor = nil
        guard let loan = panelLoan else { return }
        panelLoan = nil
        guard NSColorPanel.sharedColorPanelExists else { return }
        let panel = NSColorPanel.shared
        if SettingsWindowController.panelAccessorsAvailable {
            let target = SettingsWindowController.panelTarget(panel)
            let ours = target === self || (deallocating && target == nil)
            guard ours, SettingsWindowController.panelAction(panel) == #selector(colorPanelChanged(_:)) else { return }
        }
        panel.setTarget(loan.target)
        panel.setAction(loan.action)
        panel.showsAlpha = loan.showsAlpha
        panel.isContinuous = loan.isContinuous
        if !loan.wasVisible && panel.isVisible { panel.orderOut(nil) }
    }

    private func scheduleCustomPortrait(_ c: CustomBubbleColor, swatch: ColorSwatchView?) {
        customPortraitTarget = (c, swatch)
        if snapshotMode { renderCustomPortrait(); return }   // Fenstertest: sofort und synchron
        guard customPortraitTimer == nil else { return }
        customPortraitTimer = SettingsWindowController.commonTimer(0.12) { [weak self] _ in
            self?.customPortraitTimer = nil
            self?.renderCustomPortrait()
        }
    }

    private func renderCustomPortrait() {
        guard let t = customPortraitTarget else { return }
        customPortraitTarget = nil
        if let img = previewEngine?.portrait(colorId: CustomBubbleColor.colorId, customColor: t.color) { t.swatch?.portrait = img }
        if styleThumbColor.0 == CustomBubbleColor.colorId { refreshClassicStyleTile() }
    }

    // MARK: Stil-Miniaturen (Etappe 2, asynchron seit Etappe 3b)
    //
    // Der Hauptthread plant nur und setzt fertige Bilder ein: freie Stile rendert `FigurePreviewEngine` auf ihrer eigenen
    // Hintergrund-Queue (nie Shader-Warten, GPU-Ende oder Readback hier). Klassisch hat einen eigenen Ausschnitt im Porträt-Cache.
    // Vollständig ist eine Farbe erst, wenn wirklich alle acht Kacheln ein Bild haben: Fensterschluss bricht laufende Arbeit ab und
    // vergisst den Farbschlüssel; jedes `refresh()` plant fehlende Kacheln wieder ein (Schließen vor dem ersten Kachel-Takt,
    // Wiederöffnen mit derselben Farbe -> trotzdem 9/9).

    private weak var styleGridForTest: StyleGridView?
    private var styleThumbTiles: [StyleTileView] = []
    /// Farbe, für die die Kacheln zuletzt geplant wurden ("<id>|<hex>"); "" = neu planen.
    private var styleThumbKey = ""
    /// Gebündelte Neuplanung beim Farbwechsel (auch Ziehen im Farbwähler).
    private var styleThumbTimer: Timer?
    private var styleThumbColor: (Int, CustomBubbleColor) = (0, .standard)
    /// Auf den Shader-Rückruf der freien Stile wartend (einmal je Planung).
    private var styleThumbAwaitingShaders = false
    /// Diagnose/Prüfungen: Planungen und eingesetzte Bilder.
    private(set) var styleThumbPlans = 0, styleThumbDeliveries = 0

    /// Nur Prüfungen: Kacheln (Stil, aktiv, Miniatur vorhanden, Rahmen) des Stilrasters.
    var styleTilesForTest: [(style: FigureStyle, selected: Bool, hasThumbnail: Bool, frame: NSRect)] {
        styleThumbTiles.map { ($0.style, $0.isSelected, $0.thumbnail != nil, $0.frame) }
    }
    /// Nur Prüfungen: Engine-Zustand der Kacheln (offene Aufträge, Render-Threads der freien Miniaturen).
    var styleThumbDiagnostics: (pending: Int, mainRenders: Int, backgroundRenders: Int, plans: Int, deliveries: Int) {
        let t = previewEngine?.styleThumbRenderThreads ?? (main: 0, background: 0)
        return (previewEngine?.styleThumbsPending ?? 0, t.main, t.background, styleThumbPlans, styleThumbDeliveries)
    }

    private var styleThumbsComplete: Bool { !styleThumbTiles.isEmpty && styleThumbTiles.allSatisfy { $0.thumbnail != nil } }
    private var styleThumbWindowLive: Bool { window?.isVisible == true || !previewRequiresVisibleWindow }

    /// Kacheln auf eine Farbe setzen: Gecachtes sofort, Fehlendes als Hintergrund-Auftrag (fertige Bilder kommen einzeln über
    /// den Hauptthread). Freie Stile ohne fertige Shader: nach deren Rückruf neu. Fenstertest: synchron und vollständig.
    private func updateStyleThumbnails(colorId: Int, customColor: CustomBubbleColor) {
        styleThumbKey = "\(colorId)|\(customColor.hex)"
        styleThumbColor = (colorId, customColor)
        styleThumbPlans += 1
        let pal = StatusIcon.palette(colorId: colorId, customColor: customColor)
        var missing: [StyleTileView] = []
        for t in styleThumbTiles {
            t.placeholderColor = pal.mid
            if let e = previewEngine, let img = e.cachedStyleThumbnail(t.style, colorId: colorId, customColor: customColor) {
                t.thumbnail = img
            } else if t.style != .classic || snapshotMode || t.thumbnail == nil {
                t.thumbnail = nil
                missing.append(t)
            }
        }
        guard !missing.isEmpty, let engine = ensurePreviewEngine() else { return }
        if snapshotMode {
            // Nur Fenster-PNG (nie die App): synchron, damit das Bild vollständig ist.
            for t in missing { t.thumbnail = engine.styleThumbnail(t.style, colorId: colorId, customColor: customColor, waitForShaders: true) }
            return
        }
        requestMissingStyleThumbnails()
    }

    /// Fehlende Kacheln der aktuellen Farbe anfordern (nur bei sichtbarem Fenster; sonst beim nächsten `refresh()`).
    private func requestMissingStyleThumbnails() {
        guard !snapshotMode, styleThumbWindowLive, let engine = previewEngine else { return }
        let key = styleThumbKey
        let (cid, cc) = styleThumbColor
        var needShaders = false
        for t in styleThumbTiles where t.thumbnail == nil {
            let r = engine.requestStyleThumbnail(t.style, colorId: cid, customColor: cc) { [weak self, weak t] img in
                guard let self, let t, t.style.hasOwnColors || self.styleThumbKey == key, let img else { return }
                t.thumbnail = img
                self.styleThumbDeliveries += 1
            }
            if let img = r.image { t.thumbnail = img }
            else if !r.scheduled && t.style != .classic { needShaders = true }
        }
        if needShaders && !styleThumbAwaitingShaders && !engine.renderer.freeStylesReady && !engine.renderer.freeStylesFailed {
            styleThumbAwaitingShaders = true
            engine.renderer.prepareFreeStyles { [weak self] in
                guard let self else { return }
                self.styleThumbAwaitingShaders = false
                self.requestMissingStyleThumbnails()
            }
        }
    }

    /// Feste Farben sofort aus dem Cache anzeigen. Bei einem Cache-Miss das Bild bis zum Porträt-Render behalten.
    private func refreshClassicStyleTile() {
        guard let e = previewEngine, let t = styleThumbTiles.first(where: { $0.style == .classic }) else { return }
        let (cid, cc) = styleThumbColor
        t.placeholderColor = StatusIcon.palette(colorId: cid, customColor: cc).mid
        let image = e.cachedStyleThumbnail(.classic, colorId: cid, customColor: cc)
        if let image, t.thumbnail !== image { t.thumbnail = image }
    }

    /// Farbänderung (auch beim Ziehen im Farbwähler): gebündelt nach kurzer Ruhe neu planen.
    private func scheduleStyleThumbnails(colorId: Int, customColor: CustomBubbleColor) {
        let key = "\(colorId)|\(customColor.hex)"
        guard key != styleThumbKey || snapshotMode else { return }
        if snapshotMode { updateStyleThumbnails(colorId: colorId, customColor: customColor); return }
        styleThumbKey = key
        styleThumbColor = (colorId, customColor)
        refreshClassicStyleTile()
        previewEngine?.beginStyleThumbnailBatch()   // Aufträge der alten Farbe sind überholt
        styleThumbTimer?.invalidate()
        styleThumbTimer = SettingsWindowController.commonTimer(0.15) { [weak self] _ in
            guard let self else { return }
            self.styleThumbTimer = nil
            self.updateStyleThumbnails(colorId: self.styleThumbColor.0, customColor: self.styleThumbColor.1)
        }
    }

    /// Bei jedem `refresh()`: neue Farbe -> neu planen; gleiche Farbe, aber noch nicht 9/9 und nichts unterwegs -> Fehlendes
    /// erneut anfordern (deckt Schließen/Wiederöffnen, verdecktes Fenster und späte Shader ab).
    private func syncStyleThumbnails(colorId: Int, customColor: CustomBubbleColor) {
        if styleThumbKey != "\(colorId)|\(customColor.hex)" { scheduleStyleThumbnails(colorId: colorId, customColor: customColor); return }
        guard !snapshotMode, !styleThumbsComplete, styleThumbTimer == nil, (previewEngine?.styleThumbsPending ?? 0) == 0 else { return }
        refreshClassicStyleTile()
        requestMissingStyleThumbnails()
    }

    /// Fensterschluss: Kachel-Timer und laufende Aufträge beenden; der Farbschlüssel wird vergessen, damit das nächste Öffnen
    /// Fehlendes sicher neu plant.
    private func cancelStyleThumbnails() {
        styleThumbTimer?.invalidate()
        styleThumbTimer = nil
        styleThumbAwaitingShaders = false
        previewEngine?.cancelStyleThumbnails()
        styleThumbKey = ""
    }

    // MARK: Aktionen (eine Schleuse für alles)

    /// Leitet eine Aktion an die App weiter, außer im gesperrten Testlauf (dort nur reine Anzeige-Aktionen).
    @discardableResult
    func send(_ action: SettingsAction) -> Bool {
        lastActionError = nil
        if locked && !action.isReadOnly { blockedActions += 1; return false }
        lastActionError = host?.perform(action)
        return true
    }

    /// Fehlermeldung der zuletzt weitergeleiteten Aktion (nil = erfolgreich).
    private(set) var lastActionError: String?

    // MARK: Aufbau

    private func build() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.titlebarAppearsTransparent = true
        win.collectionBehavior.insert(.moveToActiveSpace)
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 700, height: 500)
        win.delegate = self
        win.tabbingMode = .disallowed
        window = win
        buildContent(win)
    }

    /// Seitenleiste und Inhaltsbereich in der aktuellen Sprache (auch beim Sprachwechsel).
    private func buildContent(_ win: NSWindow) {
        win.title = L10n.t("Superbubble · Einstellungen")
        let root = NSView()
        // Seitenleiste
        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow
        sidebar.state = .followsWindowActiveState
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        let snapFill = FillView(color: SettingsStyle.sidebarSnapshotFill)
        snapFill.isHidden = !snapshotMode
        sidebarSnapshotFill = snapFill
        let divider = FillView(color: .separatorColor)

        let appIcon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        appIcon.translatesAutoresizingMaskIntoConstraints = false
        appIcon.widthAnchor.constraint(equalToConstant: 34).isActive = true
        appIcon.heightAnchor.constraint(equalToConstant: 34).isActive = true
        let appName = NSTextField(labelWithString: "Superbubble")
        appName.font = .systemFont(ofSize: 13, weight: .semibold)
        let appSub = NSTextField(labelWithString: L10n.t("Einstellungen"))
        appSub.font = .systemFont(ofSize: 11)
        appSub.textColor = .secondaryLabelColor
        let nameStack = NSStackView(views: [appName, appSub])
        nameStack.orientation = .vertical
        nameStack.alignment = .leading
        nameStack.spacing = 0
        let header = NSStackView(views: [appIcon, nameStack])
        header.orientation = .horizontal
        header.spacing = 8
        header.alignment = .centerY

        let items = NSStackView()
        items.orientation = .vertical
        items.alignment = .leading
        items.spacing = 2
        for s in Section.allCases {
            let item = SidebarItemView(index: s.rawValue, title: s.title, symbol: s.symbol, tileColor: s.tileColor)
            item.onClick = { [weak self] i in if let sec = Section(rawValue: i) { self?.select(sec) } }
            sidebarItems.append(item)
            items.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: items.widthAnchor).isActive = true
        }
        let sideStack = NSStackView(views: [header, items])
        sideStack.orientation = .vertical
        sideStack.alignment = .leading
        sideStack.spacing = 16
        sideStack.translatesAutoresizingMaskIntoConstraints = false
        items.widthAnchor.constraint(equalTo: sideStack.widthAnchor).isActive = true
        sidebar.addSubview(sideStack)

        // Inhalt
        pageTitle.font = .systemFont(ofSize: 22, weight: .bold)
        pageSubtitle.font = .systemFont(ofSize: 12)
        pageSubtitle.textColor = .secondaryLabelColor
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 4
        contentStack.edgeInsets = NSEdgeInsets(top: 6, left: SettingsStyle.pageInsetX, bottom: 28, right: SettingsStyle.pageInsetX)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(pageTitle)
        contentStack.addArrangedSubview(pageSubtitle)
        contentStack.setCustomSpacing(18, after: pageSubtitle)
        let doc = FlippedStackContainer()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(contentStack)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = doc
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scrollView = scroll

        for v in [snapFill, sidebar, divider, scroll] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        win.contentView = root
        let titleBarBottom = win.contentLayoutGuide as? NSLayoutGuide
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: SettingsStyle.sidebarWidth),
            snapFill.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            snapFill.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            snapFill.topAnchor.constraint(equalTo: sidebar.topAnchor),
            snapFill.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            sideStack.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 46),
            sideStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            sideStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -10),
            scroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: titleBarBottom?.topAnchor ?? root.topAnchor, constant: 0),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: doc.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
        header.leadingAnchor.constraint(equalTo: sideStack.leadingAnchor, constant: 6).isActive = true
    }

    private func buildPage(_ s: Section) -> NSView {
        let page = NSStackView()
        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = 8
        page.translatesAutoresizingMaskIntoConstraints = false
        let b = PageBuilder(page: page)
        switch s {
        case .general: updaters[s] = buildGeneral(b)
        case .appearance: updaters[s] = buildAppearance(b)
        case .model: updaters[s] = buildModel(b)
        case .dictionary: updaters[s] = buildDictionary(b)
        case .diagnostics: updaters[s] = buildDiagnostics(b)
        }
        return page
    }

    /// Nur Fenstertest: Zustand für die Abbildung überschreiben (z. B. Götterspeise an), ohne etwas zu speichern.
    var snapshotOverride: ((inout SettingsSnapshot) -> Void)?
    private var snapshot: SettingsSnapshot {
        var s = host?.settingsSnapshot() ?? SettingsSnapshot()
        snapshotOverride?(&s)
        return s
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> ClosureButton {
        let b = ClosureButton(title: title, handler: action)
        b.bezelStyle = .rounded
        b.controlSize = .regular
        return b
    }

    private func switchControl(_ action: @escaping (Bool) -> Void) -> ClosureSwitch {
        let s = ClosureSwitch(handler: action)
        s.controlSize = .small
        return s
    }

    private func statusLine(_ dot: StatusDot, _ label: NSTextField) -> NSStackView {
        let s = NSStackView(views: [dot, label])
        s.orientation = .horizontal
        s.alignment = .centerY
        s.distribution = .fill
        s.spacing = 6
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return s
    }

    // MARK: Bereich „Allgemein“

    func windowDidResignKey(_ notification: Notification) { endShortcutRecording() }

    private func endShortcutRecording() {
        guard let recorder else { return }
        NSEvent.removeMonitor(recorder)
        self.recorder = nil
        recorderButton?.title = L10n.t("Eigenes Kürzel aufnehmen …")
        send(.shortcutRecording(false))
    }

    private func beginShortcutRecording() {
        guard !locked, recorder == nil, snapshot.dictationIdle else { return }
        send(.shortcutRecording(true))
        recorderButton?.title = L10n.t("Kürzel drücken · Esc bricht ab")
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == HotkeyMonitor.escapeKeyCode { self.endShortcutRecording(); return nil }
            guard !event.isARepeat else { return nil }
            let name = event.characters(byApplyingModifiers: []) ?? ""
            if let shortcut = CustomShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags.rawValue, name: name) {
                self.send(.customShortcut(shortcut))
                self.endShortcutRecording()
            } else {
                self.recorderButton?.title = L10n.t("Anderes Kürzel · Esc bricht ab")
            }
            return nil
        }
    }

    private func buildGeneral(_ b: PageBuilder) -> (SettingsSnapshot) -> Void {
        // Einrichtungs-Hinweis (nur bei Bedarf sichtbar)
        let bannerRow = SettingsRow(title: L10n.t("Einrichtung noch nicht abgeschlossen"), detail: "", symbol: "exclamationmark.triangle.fill",
                                    symbolColor: .systemOrange, titleWeight: .semibold)
        let bannerText = bannerRow.detailLabel!
        bannerText.textColor = .labelColor
        // Führt durch die offenen Schritte (nur sichtbar, solange der Assistent etwas zu tun hat).
        let setupButton = ProminentButton(title: L10n.t("Einrichtung öffnen …")) { [weak self] in self?.send(.openOnboarding) }
        setupButton.large = false
        bannerRow.setAccessory(setupButton)
        let bannerCard = SettingsCard(rows: [bannerRow], tint: .systemOrange)
        b.add(bannerCard, after: 14)
        // Ruhiger Update-Hinweis (nur bei verfügbarem Update); die Bedienung selbst sitzt in der Karte „Updates“ unten.
        let updateBannerRow = SettingsRow(title: "", detail: L10n.t("Details und Installation unten unter „Updates“."),
                                          symbol: "arrow.down.circle.fill", symbolColor: .controlAccentColor, titleWeight: .semibold)
        updateBannerRow.detailLabel?.textColor = .labelColor
        let updateBannerButton = smallButton(L10n.t("Anzeigen")) { [weak self] in self?.revealUpdates() }
        updateBannerRow.setAccessory(updateBannerButton)
        let updateBanner = SettingsCard(rows: [updateBannerRow], tint: .controlAccentColor)
        b.add(updateBanner, after: 14)

        // Diktier-Taste
        let keyPopup = ClosurePopUp { [weak self] tag in
            if let k = HotkeyMonitor.Key(rawValue: tag) { self?.send(.hotkey(k)) }
        }
        for key in HotkeyMonitor.Key.allCases {
            keyPopup.addItem(withTitle: key.label)
            keyPopup.lastItem?.tag = key.rawValue
        }
        let record = smallButton(L10n.t("Eigenes Kürzel aufnehmen …")) { [weak self] in self?.beginShortcutRecording() }
        recorderButton = record
        let keyRow = SettingsRow(title: L10n.t("Diktier-Taste"), symbol: "keyboard",
                                 extra: NSStackView.horizontal([keyPopup, record], spacing: 8))
        let mode = ClosurePopUp { [weak self] index in self?.send(.mode(DictationMode.allCases[index])) }
        for (index, choice) in DictationMode.allCases.enumerated() {
            mode.addItem(withTitle: choice.label)
            mode.lastItem?.tag = index
        }
        let modeRow = SettingsRow(title: L10n.t("Diktiermodus"), symbol: "switch.2", accessory: mode)
        let mic = ClosurePopUp { _ in }
        mic.widthAnchor.constraint(lessThanOrEqualToConstant: 245).isActive = true
        mic.onSelectItem = { [weak self] item in
            let device = item.representedObject as? MicrophoneDevice
            self?.send(.microphone(device?.uid ?? "", device?.name ?? ""))
        }
        let inputRow = SettingsRow(title: L10n.t("Mikrofon"), symbol: "mic", accessory: mic)
        mic.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let mute = switchControl { [weak self] in self?.send(.muteMedia($0)) }
        let muteRow = SettingsRow(title: L10n.t("Medien beim Diktieren stummschalten"), symbol: "speaker.slash", accessory: mute)
        let sounds = switchControl { [weak self] in self?.send(.sounds($0)) }
        let preview = smallButton(L10n.t("Probehören")) { [weak self] in self?.send(.previewSound) }
        let soundRow = SettingsRow(title: L10n.t("Töne abspielen"), symbol: "speaker.wave.2",
                                   accessory: NSStackView.horizontal([preview, sounds], spacing: 8))
        let fillers = switchControl { [weak self] in self?.send(.removeFillers($0)) }
        let fillerRow = SettingsRow(title: L10n.t("Füllwörter entfernen"), symbol: "text.badge.minus", accessory: fillers)
        let shout = switchControl { [weak self] in self?.send(.shoutUppercase($0)) }
        let shoutRow = SettingsRow(title: L10n.t("Schreien GROSSSCHREIBEN"), detail: L10n.t("Nur gebrüllte Abschnitte des Diktats werden in Großbuchstaben eingefügt."),
                                   symbol: "textformat.size", accessory: shout)
        let hkDot = StatusDot()
        let hkLabel = WrappingLabel("", size: 12, color: .labelColor)
        let hkRow = PaddedView(statusLine(hkDot, hkLabel), insetY: 11)
        b.heading(L10n.t("Diktier-Taste"))
        b.add(SettingsCard(rows: [keyRow, modeRow, inputRow, hkRow]), after: 14)
        b.heading(L10n.t("Diktat-Verhalten"))
        b.add(SettingsCard(rows: [muteRow, soundRow, shoutRow, fillerRow]), after: 14)

        // Sprache: App-Oberfläche und Diktat
        let appLangPopup = ClosurePopUp { _ in }
        for l in AppLanguage.allCases {
            appLangPopup.addItem(withTitle: l.menuTitle)
            appLangPopup.lastItem?.representedObject = l.rawValue
        }
        appLangPopup.onSelectItem = { [weak self] item in
            guard let raw = item.representedObject as? String, let l = AppLanguage(rawValue: raw) else { return }
            // Nach dem Menü-Ereignis: die Oberfläche (samt diesem Menü) wird in der neuen Sprache neu aufgebaut.
            DispatchQueue.main.async { self?.send(.appLanguage(l)) }
        }
        let appLangRow = SettingsRow(title: L10n.t("App-Sprache"), detail: L10n.t("Wechselt sofort, ohne Neustart."),
                                     symbol: "globe", accessory: appLangPopup)
        let dictLangPopup = ClosurePopUp { _ in }
        for l in DictationLanguage.primary {
            dictLangPopup.addItem(withTitle: l.menuTitle)
            dictLangPopup.lastItem?.representedObject = l.rawValue
        }
        dictLangPopup.menu?.addItem(.separator())
        for l in DictationLanguage.more {
            dictLangPopup.addItem(withTitle: l.menuTitle)
            dictLangPopup.lastItem?.representedObject = l.rawValue
        }
        dictLangPopup.onSelectItem = { [weak self] item in
            guard let raw = item.representedObject as? String, let l = DictationLanguage(rawValue: raw) else { return }
            self?.send(.dictationLanguage(l))
        }
        let whisperLanguageHint = L10n.t("„Deutsch“ bleibt bei deutschen Diktaten mit englischen Fachbegriffen am stabilsten. „Automatisch erkennen“ passt, wenn ganze Diktate mal deutsch, mal englisch sind.")
        let dictLangRow = SettingsRow(title: L10n.t("Diktier-Sprache"),
                                      detail: whisperLanguageHint,
                                      symbol: "waveform", accessory: dictLangPopup)
        b.heading(L10n.t("Sprache"))
        b.add(SettingsCard(rows: [appLangRow, dictLangRow]), after: 14)

        // Verhalten & Start
        let loginSwitch = switchControl { [weak self] on in self?.send(.launchAtLogin(on)) }
        let loginRow = SettingsRow(title: L10n.t("Beim Anmelden automatisch starten"), detail: "", symbol: "power", accessory: loginSwitch)
        let loginButton = button(L10n.t("Anmeldeobjekte öffnen …")) { [weak self] in self?.send(.openLoginItems) }
        loginButton.controlSize = .small
        let clipSwitch = switchControl { [weak self] on in self?.send(.restoreClipboard(on)) }
        let clipRow = SettingsRow(title: L10n.t("Zwischenablage nach Einfügen wiederherstellen"),
                                  detail: L10n.t("Nach dem Einfügen liegt nach etwa ¼ s wieder der vorige Inhalt in der Zwischenablage. Konnte nicht eingefügt werden, bleibt das Diktat für ⌘V liegen."),
                                  symbol: "doc.on.clipboard", accessory: clipSwitch)
        let moveRow = SettingsRow(title: L10n.t("Figur verschieben"),
                                  detail: L10n.t("⌥ Option gedrückt halten und an eine Ecke oder Kante ziehen (Esc bricht ab)."),
                                  symbol: "hand.draw")
        b.heading(L10n.t("Verhalten & Start"))
        b.add(SettingsCard(rows: [loginRow, clipRow, moveRow]), after: 14)

        // Berechtigungen
        let micDot = StatusDot(), micLabel = NSTextField(labelWithString: "")
        micLabel.font = .systemFont(ofSize: 11.5)
        let micButton = button("") { [weak self] in self?.microphoneAction() }
        let micRow = SettingsRow(title: L10n.t("Mikrofon"), detail: L10n.t("Nötig, um deine Sprache aufzunehmen. Aufgenommen wird nur zwischen Start und Ende eines Diktats."),
                                 symbol: "mic.fill", accessory: micButton, extra: statusLine(micDot, micLabel))
        let axDot = StatusDot(), axLabel = NSTextField(labelWithString: "")
        axLabel.font = .systemFont(ofSize: 11.5)
        // Fehlt die Freigabe: rechts nur EIN kompakter Hauptknopf (wie beim Mikrofon), die beiden Hilfsknöpfe ungedrängt in einer
        // eigenen Aktionszeile unter dem Text. Drei Knöpfe nebeneinander passen auf Deutsch bei 700–760 pt nicht einzeilig.
        let axPrompt = button(L10n.t("Abfrage zeigen")) { [weak self] in self?.accessibilityPrompt() }
        let axButton = smallButton(L10n.t("Systemeinstellungen öffnen …")) { [weak self] in self?.accessibilityOpenSettings() }
        let axReveal = smallButton(L10n.t("Superbubble im Finder zeigen")) { [weak self] in self?.revealApp() }
        let axButtons = NSStackView.horizontal([axButton, axReveal], spacing: 8)
        self.axActionButtons = axButtons
        let axRow = SettingsRow(title: L10n.t("Bedienungshilfen"), detail: L10n.t("Für die Diktier-Taste und das Einfügen an der Cursor-Position. Ohne Freigabe landet der Text nur in der Zwischenablage."),
                                symbol: "accessibility", accessory: axPrompt, extra: statusLine(axDot, axLabel))
        let axManual = WrappingLabel(SettingsWindowController.accessibilityManualPath, size: 11)
        let axNotice = WrappingLabel("", size: 11, color: .systemOrange)
        let axManualRow = PaddedView(NSStackView.vertical([axButtons, axManual, axNotice], spacing: 8), insetX: SettingsWindowController.actionRowInsetX, insetY: 10)
        let permCard = SettingsCard(rows: [micRow, axRow, axManualRow])
        b.heading(L10n.t("Berechtigungen"))
        b.add(permCard, after: 14)
        self.axNotice = axNotice
        let updateUI = buildUpdates(b, banner: updateBanner, bannerRow: updateBannerRow)

        return { [weak self] s in
            guard let self = self else { return }
            updateUI(s)
            updateBannerButton.isEnabled = !self.locked || self.snapshotMode
            let micAuth = self.microphoneStatus()
            let trusted = self.accessibilityTrusted()
            let missing = SettingsWindowController.missingRequirements(models: self.models, engineAvailable: s.engineAvailable,
                                                                       micAuthorized: micAuth == .authorized, accessibilityTrusted: trusted)
            bannerCard.isHidden = missing.isEmpty
            bannerText.stringValue = L10n.f("Noch offen: %@.", missing.joined(separator: " · "))
            let assistantHasWork = !OnboardingWindowController.openSteps(hasModel: self.models.usablePath != nil, microphone: micAuth, trusted: trusted).isEmpty
            if bannerRow.accessory !== (assistantHasWork ? setupButton : nil) { bannerRow.setAccessory(assistantHasWork ? setupButton : nil) }
            setupButton.isEnabled = !self.locked || self.snapshotMode
            if let custom = keyPopup.menu?.item(withTag: -2) { keyPopup.menu?.removeItem(custom) }
            if let shortcut = s.customShortcut {
                keyPopup.addItem(withTitle: shortcut.label)
                keyPopup.lastItem?.tag = -2
            }
            keyPopup.selectItem(withTag: s.customShortcut == nil ? s.hotkeyKey.rawValue : -2)
            mode.selectItem(at: DictationMode.allCases.firstIndex(of: s.mode)!)
            mic.removeAllItems()
            mic.addItem(withTitle: L10n.t("Systemstandard"))
            for device in self.microphones {
                let item = NSMenuItem(title: device.name, action: nil, keyEquivalent: "")
                item.representedObject = device
                mic.menu?.addItem(item)
                if device.uid == s.microphoneUID { mic.select(item) }
            }
            if !s.microphoneUID.isEmpty, !self.microphones.contains(where: { $0.uid == s.microphoneUID }) {
                mic.addItem(withTitle: L10n.f("%@ (nicht angeschlossen · Systemstandard)", s.microphoneName.isEmpty ? L10n.t("Mikrofon") : s.microphoneName))
                mic.lastItem?.isEnabled = false
                mic.select(mic.lastItem)
            }
            mic.toolTip = mic.selectedItem?.title
            for control in [keyPopup, mode, mic, record] as [NSControl] { control.isEnabled = !self.locked && s.dictationIdle }
            for control in [mute, sounds, fillers, shout] { control.isEnabled = !self.locked }
            preview.isEnabled = !self.locked && s.sounds
            mute.state = s.muteMedia ? .on : .off
            sounds.state = s.sounds ? .on : .off
            fillers.state = s.removeFillers ? .on : .off
            shout.state = s.shoutUppercase ? .on : .off
            hkDot.color = s.hotkeyActive ? .systemGreen : (s.olderAppRunning ? .systemOrange : .tertiaryLabelColor)
            hkLabel.stringValue = s.hotkeyStatusText

            if let i = appLangPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == s.appLanguage.rawValue }) { appLangPopup.selectItem(at: i) }
            if let i = dictLangPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == s.dictationLanguage.rawValue }) { dictLangPopup.selectItem(at: i) }
            appLangPopup.isEnabled = !self.locked
            dictLangRow.detailLabel?.stringValue = self.models.selectedModel == .cohere
                ? L10n.t("Bei „Automatisch erkennen“ bestimmt Cohere die Sprache selbst. Für Türkisch und Ukrainisch brauchst du Whisper.")
                : whisperLanguageHint
            dictLangPopup.isEnabled = !self.locked && s.dictationIdle

            loginSwitch.state = s.launchAtLogin.isOn ? .on : .off
            // .notFound (macOS 27: noch kein Anmeldeobjekt) = aus und bedienbar; gesperrt nur Testlauf, Test-Instanz, unbekannter Zustand.
            loginSwitch.isEnabled = LaunchAtLogin.canToggle(status: s.launchAtLogin, locked: self.locked, restricted: s.launchAtLoginRestricted)
            var loginDetail = self.locked || s.launchAtLoginRestricted ? L10n.t("Im Testlauf gesperrt. Ändert keine echten Anmeldeobjekte.") : s.launchAtLoginText
            if s.launchAtLogin == .notRegistered && !self.locked { loginDetail = L10n.t("Startet nicht automatisch. Wird nie von selbst eingeschaltet.") }
            if let e = s.launchAtLoginError { loginDetail += "\n⚠️ " + L10n.display(e) }
            loginRow.detailLabel?.stringValue = loginDetail
            loginRow.setAccessory(s.launchAtLogin == .requiresApproval && !self.locked
                                  ? NSStackView.horizontal([loginButton, loginSwitch], spacing: 10) : loginSwitch)
            clipSwitch.state = s.restoreClipboard ? .on : .off
            clipSwitch.isEnabled = !self.locked
            if self.locked { clipRow.detailLabel?.stringValue = L10n.t("Im Testlauf gesperrt. Ändert keine echten Einstellungen.") }

            switch micAuth {
            case .authorized:
                micDot.color = .systemGreen; micLabel.stringValue = L10n.t("Erteilt"); micButton.isHidden = true
            case .notDetermined:
                micDot.color = .systemOrange; micLabel.stringValue = L10n.t("Erforderlich, noch nicht gefragt")
                micButton.title = L10n.t("Zugriff erlauben …"); micButton.isHidden = false
            default:
                micDot.color = .systemOrange; micLabel.stringValue = L10n.t("Erforderlich, wurde abgelehnt")
                micButton.title = L10n.t("Systemeinstellungen öffnen …"); micButton.isHidden = false
            }
            micButton.isEnabled = !self.locked || self.snapshotMode
            if micRow.accessory !== (micButton.isHidden ? nil : micButton) { micRow.setAccessory(micButton.isHidden ? nil : micButton) }
            axDot.color = trusted ? .systemGreen : .systemOrange
            axLabel.stringValue = trusted ? L10n.t("Erteilt") : L10n.t("Erforderlich")
            if axRow.accessory !== (trusted ? nil : axPrompt) { axRow.setAccessory(trusted ? nil : axPrompt) }
            if trusted != axManualRow.isHidden { permCard.setRows(trusted ? [micRow, axRow] : [micRow, axRow, axManualRow]) }
            axManualRow.isHidden = trusted
            // Fenster-PNG zeigt die Knöpfe wie im echten Fenster; die Sperre selbst sitzt in den Aktionen (`guard !locked`).
            for b in [axPrompt, axButton, axReveal] { b.isEnabled = !self.locked || self.snapshotMode }
            if trusted { axNotice.stringValue = "" }
            axNotice.isHidden = axNotice.stringValue.isEmpty
        }
    }

    // MARK: Karte „Updates“ (Bereich „Allgemein“)

    private weak var updateCard: NSView?

    /// Statuszeile unter „Version …“ (ohne Fenster prüfbar).
    static func updateStatusText(_ phase: UpdateCoordinator.Phase, lastCheck: Date?) -> String {
        let checked = lastCheck.map { L10n.f("Zuletzt geprüft: %@", updateDateText($0)) }
        switch phase {
        case .idle: return checked ?? L10n.t("Noch nicht geprüft.")
        case .checking: return L10n.t("Prüfe auf Updates …")
        case .upToDate: return [L10n.t("Auf dem neuesten Stand."), checked].compactMap { $0 }.joined(separator: " ")
        case .available(let m): return checked ?? L10n.f("Superbubble %@ ist verfügbar.", m.version)
        case .incompatible(let m): return L10n.f("Superbubble %@ braucht macOS %@ oder neuer. Auf diesem Mac bleibt die aktuelle Version.", m.version, m.minOS)
        case .downloading(let m, _): return L10n.f("Lade Superbubble %@ …", m.version)
        case .verifying: return L10n.t("Prüfe Signatur und Inhalt …")
        case .installing: return L10n.t("Superbubble wird aktualisiert und startet gleich neu …")
        case .revealed: return L10n.t("Das geprüfte Update liegt im Finder bereit.")
        case .failed(let message): return message
        }
    }

    static func updateDateText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: L10n.current == .de ? "de_DE" : "en_US")
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f.string(from: d)
    }

    /// Warum sich Superbubble an diesem Ort nicht selbst ersetzt (manueller Weg über den Finder).
    static func manualInstallText(_ reason: AppUpdater.ManualReason) -> String {
        let why: String
        switch reason {
        case .readOnlyVolume: why = L10n.t("Superbubble läuft gerade von einem schreibgeschützten Ort (zum Beispiel direkt aus dem Disk-Image) und kann sich dort nicht selbst ersetzen.")
        case .translocated: why = L10n.t("macOS hat Superbubble aus einem geschützten Zwischenordner gestartet (App-Translocation). Dort kann sich Superbubble nicht selbst ersetzen.")
        case .notWritable: why = L10n.t("Superbubble hat an seinem Speicherort keine Schreibrechte und kann sich dort nicht selbst ersetzen.")
        case .unexpectedLocation: why = L10n.t("Superbubble liegt nicht als App an einem bekannten Ort und ersetzt sich deshalb nicht selbst.")
        }
        return why + " " + L10n.t("Das Update wird geladen, geprüft und im Finder gezeigt. Zieh „Superbubble“ dann in den Ordner „Programme“.")
    }

    /// Einstellungen → Allgemein zeigen und die Karte „Updates“ in den sichtbaren Bereich holen.
    func revealUpdates() {
        if currentSection != .general { select(.general) }
        guard let card = updateCard else { return }
        window?.contentView?.layoutSubtreeIfNeeded()
        card.scrollToVisible(card.bounds)
    }

    private func buildUpdates(_ b: PageBuilder, banner: SettingsCard, bannerRow: SettingsRow) -> (SettingsSnapshot) -> Void {
        let checkButton = smallButton(L10n.t("Nach Updates suchen")) { [weak self] in self?.send(.checkForUpdates) }
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let versionRow = SettingsRow(title: "", detail: "", symbol: "arrow.triangle.2.circlepath", accessory: checkButton)

        let hint = WrappingLabel("", size: 11, color: .secondaryLabelColor)
        let bar = NSProgressIndicator()
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 100
        bar.controlSize = .small
        let percent = NSTextField(labelWithString: "")
        percent.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        percent.textColor = .secondaryLabelColor
        let progressRow = NSStackView.horizontal([bar, percent], spacing: 8)
        let install = ProminentButton(title: L10n.t("Jetzt aktualisieren")) { [weak self] in self?.send(.installUpdate) }
        install.large = false
        let later = smallButton(L10n.t("Später")) { [weak self] in self?.send(.skipUpdate) }
        let cancel = smallButton(L10n.t("Abbrechen")) { [weak self] in self?.send(.cancelUpdate) }
        let reveal = smallButton(L10n.t("Im Finder zeigen")) { [weak self] in self?.send(.revealUpdate) }
        let buttons = NSStackView.horizontal([install, later, cancel, reveal], spacing: 8)
        let offerExtra = NSStackView.vertical([hint, progressRow, buttons], spacing: 8)
        for v in [hint, progressRow] as [NSView] { v.widthAnchor.constraint(equalTo: offerExtra.widthAnchor).isActive = true }
        let offerRow = SettingsRow(title: "", detail: "", symbol: "arrow.down.circle.fill", symbolColor: .controlAccentColor,
                                   titleWeight: .semibold, extra: offerExtra)
        offerRow.detailLabel?.textColor = .labelColor

        let autoSwitch = switchControl { [weak self] on in self?.send(.autoCheckUpdates(on)) }
        let autoRow = SettingsRow(title: L10n.t("Automatisch nach Updates suchen"),
                                  detail: L10n.t("Einmal am Tag. Übertragen wird nur die Versionsnummer, keine Geräte- oder Nutzungsdaten."),
                                  symbol: "clock.arrow.circlepath", accessory: autoSwitch)
        let card = SettingsCard(rows: [versionRow, autoRow])
        b.heading(L10n.t("Updates"))
        b.add(card)
        updateCard = card
        var showsOffer = false

        return { [weak self] s in
            guard let self = self else { return }
            let usable = !self.locked || self.snapshotMode
            versionRow.titleLabel.stringValue = L10n.f("Version %@ (Build %d)", s.appVersion, s.appBuild)
            versionRow.detailLabel?.stringValue = SettingsWindowController.updateStatusText(s.update, lastCheck: s.updateLastCheck)
            if case .checking = s.update {
                if versionRow.accessory !== spinner { versionRow.setAccessory(spinner) }
                spinner.startAnimation(nil)
            } else {
                spinner.stopAnimation(nil)
                if versionRow.accessory !== checkButton { versionRow.setAccessory(checkButton) }
            }
            checkButton.isEnabled = usable && !s.update.isBusy

            let m = s.update.manifest
            if (m != nil) != showsOffer {
                showsOffer = m != nil
                card.setRows(showsOffer ? [versionRow, offerRow, autoRow] : [versionRow, autoRow])
            }
            var available = false, downloading = false, progress: Double?, revealed = false
            switch s.update {
            case .available: available = true
            case .downloading(_, let p): downloading = true; progress = p
            case .verifying, .installing: progress = 1
            case .revealed: revealed = true
            default: break
            }
            if let m = m {
                if case .incompatible = s.update {
                    offerRow.titleLabel.stringValue = L10n.f("Superbubble %@ braucht macOS %@", m.version, m.minOS)
                } else if revealed {
                    offerRow.titleLabel.stringValue = L10n.f("Superbubble %@ liegt geprüft im Finder", m.version)
                } else {
                    offerRow.titleLabel.stringValue = L10n.f("Superbubble %@ ist verfügbar", m.version)
                }
                offerRow.detailLabel?.stringValue = m.localizedNotes()
            }
            var hints: [String] = []
            if available {
                if case .manual(let reason) = s.updateInstallability { hints.append(SettingsWindowController.manualInstallText(reason)) }
                if s.dictationRunning { hints.append(L10n.t("Bitte beende zuerst das laufende Diktat.")) }
                else if s.bellyCount > 0 && s.updateInstallability.isDirect {
                    hints.append(L10n.t("Superbubble startet beim Aktualisieren neu und leert dabei die Bauch-Ablage. Deine Originaldateien bleiben unverändert."))
                }
            }
            if revealed { hints.append(L10n.t("Zieh „Superbubble“ aus diesem Ordner in den Ordner „Programme“ und starte es dort.")) }
            hint.stringValue = hints.joined(separator: "\n")
            hint.isHidden = hints.isEmpty
            progressRow.isHidden = progress == nil
            bar.doubleValue = (progress ?? 0) * 100
            percent.stringValue = progress.map { "\(Int(($0 * 100).rounded(.down))) %" } ?? ""
            install.title = s.updateInstallability.isDirect ? L10n.t("Jetzt aktualisieren") : L10n.t("Update laden & im Finder zeigen")
            install.isHidden = !available
            later.isHidden = !available
            cancel.isHidden = !downloading
            reveal.isHidden = !revealed
            buttons.isHidden = !(available || downloading || revealed)
            install.isEnabled = usable && !s.dictationRunning
            for c in [later, cancel, reveal] { c.isEnabled = usable }

            autoSwitch.state = s.updateAutoCheck ? .on : .off
            autoSwitch.isEnabled = !self.locked
            autoRow.detailLabel?.stringValue = self.locked && !self.snapshotMode
                ? L10n.t("Im Testlauf gesperrt. Prüft nie automatisch.")
                : L10n.t("Einmal am Tag. Übertragen wird nur die Versionsnummer, keine Geräte- oder Nutzungsdaten.")

            if case .available(let am) = s.update {
                banner.isHidden = false
                bannerRow.titleLabel.stringValue = L10n.f("Superbubble %@ ist verfügbar", am.version)
            } else {
                banner.isHidden = true
            }
        }
    }

    private var axNotice: NSTextField?
    private weak var axActionButtons: NSStackView?
    /// Aktionszeile unter „Bedienungshilfen“ beginnt bündig mit dem Zeilentext (Symbol 22 pt + 8 pt Abstand).
    static let actionRowInsetX: CGFloat = SettingsStyle.rowInsetX + 30

    /// Nur Prüfungen: die Aktionszeile der Bedienungshilfen (Breite muss bei 700 pt Fensterbreite passen).
    var accessibilityActionRowForTest: NSStackView? { axActionButtons }
    /// Platz für die Aktionszeile bei einer Fensterbreite (Inhalt minus Seitenleiste, Seiten- und Karteneinzug).
    static func accessibilityActionRowAvailableWidth(windowWidth: CGFloat) -> CGFloat {
        windowWidth - SettingsStyle.sidebarWidth - 1 - 2 * SettingsStyle.pageInsetX - actionRowInsetX - SettingsStyle.rowInsetX
    }

    private func smallButton(_ title: String, _ action: @escaping () -> Void) -> ClosureButton {
        let b = button(title, action)
        b.controlSize = .small
        b.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        return b
    }

    private func microphoneAction() {
        guard !locked else { blockedActions += 1; return }
        if microphoneStatus() == .notDetermined {
            system.requestMicrophone { [weak self] granted in
                DispatchQueue.main.async {
                    if !granted { self?.focusAfterPermissionChange() }
                    self?.refresh()
                }
            }
        } else {
            _ = system.openMicrophoneSettings()
        }
    }

    private func focusAfterPermissionChange() {
        guard !locked, !snapshotMode, let w = window, w.isVisible || !previewRequiresVisibleWindow else { return }
        system.activateApp()
        system.orderFront(w)
    }

    /// Apples eigene Abfrage: trägt Superbubble in die Liste ein, erscheint aber asynchron und nicht bei jedem Aufruf,
    /// deshalb zusätzlich der Weg über die Systemeinstellungen.
    private func accessibilityPrompt() {
        guard !locked else { blockedActions += 1; return }
        system.requestAccessibility()
        axNotice?.stringValue = L10n.t("Falls keine Abfrage erscheint: „Systemeinstellungen öffnen …“ benutzen.")
        refresh()
    }

    private func revealApp() {
        guard !locked else { blockedActions += 1; return }
        system.revealApp()
    }

    private func accessibilityOpenSettings() {
        guard !locked else { blockedActions += 1; return }
        let opened = system.openAccessibilitySettings()
        axNotice?.stringValue = opened ? L10n.t("Systemeinstellungen geöffnet: „Superbubble“ einschalten und hierher zurückkommen. Der Status aktualisiert sich selbst.")
                                       : L10n.t("Die Systemeinstellungen ließen sich nicht öffnen. Bitte den Weg von Hand gehen (siehe oben).")
        refresh()
    }

    // MARK: Bereich „Figur & Aussehen“

    @objc private func pickFigureSize(_ control: NSSegmentedControl) {
        guard FigureSize.allCases.indices.contains(control.selectedSegment) else { return }
        send(.figureSize(FigureSize.allCases[control.selectedSegment]))
    }

    private func buildAppearance(_ b: PageBuilder) -> (SettingsSnapshot) -> Void {
        let s0 = snapshot
        // Stil: 4 × 2 Kacheln mit echten Metal-Miniaturen (asynchron gecacht; nur im Fenstertest fertig gerendert abgewartet)
        let styleTiles = FigureStyle.allCases.map { StyleTileView(style: $0) }
        for t in styleTiles {
            t.onClick = { [weak self] st in
                if st.hasOwnColors { self?.detachColorPanel(keepPending: true) }
                self?.send(.figureStyle(st))
            }
        }
        let styleGrid = StyleGridView(styleTiles)
        styleGridForTest = styleGrid
        styleThumbTiles = styleTiles
        b.heading(L10n.t("Stil"))
        b.add(SettingsCard(rows: [PaddedView(styleGrid, insetX: 10, insetY: 10)]), after: 14)

        // Bühne: modernes Apple-Display mit Live-3D-Figur und 8 Positionspunkten (freie Stile: freie Position im Bild)
        let preview = ensurePreviewController(colorId: s0.colorId, position: s0.position)
        preview?.figureStyle = s0.figureStyle
        let stage = DisplayStageView(preview: preview)
        stage.selected = s0.position
        stage.figureStyle = s0.figureStyle
        stage.freePosition = s0.freePosition
        stage.onPick = { [weak self] p in self?.send(.position(p)) }
        stage.onFreePick = { [weak self] p in
            guard let self, self.send(.freePosition(p)) else { return }
            self.refresh()
        }
        self.stage = stage
        let stageBox = NSView()
        stageBox.translatesAutoresizingMaskIntoConstraints = false
        stageBox.addSubview(stage)
        NSLayoutConstraint.activate([
            stage.centerXAnchor.constraint(equalTo: stageBox.centerXAnchor),
            stage.topAnchor.constraint(equalTo: stageBox.topAnchor),
            stage.bottomAnchor.constraint(equalTo: stageBox.bottomAnchor)
        ])
        let posLabel = NSTextField(labelWithString: "")
        posLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        let sizes = NSSegmentedControl(labels: FigureSize.allCases.map(\.label), trackingMode: .selectOne,
                                       target: self, action: #selector(pickFigureSize(_:)))
        sizes.controlSize = .small
        sizes.isEnabled = !locked
        sizes.setAccessibilityLabel(L10n.t("Figurengröße"))
        let sizeRow = SettingsRow(title: L10n.t("Figurengröße"), symbol: "arrow.up.left.and.arrow.down.right", accessory: sizes)
        let posHint = WrappingLabel(L10n.t("Klick auf einen Punkt setzt die Figur an diese Ecke oder Kante. Unterwegs geht es auch mit ⌥ Option und Ziehen."), size: 11.5)
        let resetFree = smallButton(L10n.t("Position zurücksetzen")) { [weak self] in
            guard let self, self.send(.resetFreePosition) else { return }
            self.refresh()
        }
        resetFree.setAccessibilityIdentifier("resetFreePosition")
        let stageBody = NSStackView.vertical([stageBox, posLabel, posHint, resetFree], spacing: 4)
        stageBody.setCustomSpacing(8, after: posHint)
        stageBody.setCustomSpacing(12, after: stageBox)
        stageBox.widthAnchor.constraint(equalTo: stageBody.widthAnchor).isActive = true

        // Ausdrücke direkt in der Vorschau
        var exprButtons: [ClosureButton] = []
        for e in FigurePreviewController.Expression.allCases {
            let btn = button(e.title) { [weak self] in self?.playPreviewExpression(e) }
            btn.controlSize = .small
            exprButtons.append(btn)
        }
        let exprRow = NSStackView.horizontal(exprButtons, spacing: 6)
        let exprTitle = NSTextField(labelWithString: L10n.t("Ausdruck ausprobieren"))
        exprTitle.font = .systemFont(ofSize: 13)
        let exprBody = NSStackView.vertical([exprTitle, exprRow], spacing: 8)

        // Dauer-Vorschau an der echten Figur am Bildschirmrand (Umschalter statt Kurz-Demo)
        let realEdge = switchControl { [weak self] on in
            guard let self = self else { return }
            self.send(.edgePreview(on))
            self.refresh()
        }
        realEdge.setAccessibilityIdentifier("edgePreviewSwitch")
        let realRow = SettingsRow(title: L10n.t("Vorschau am Bildschirmrand"), detail: "", symbol: "rectangle.inset.bottomright.filled", accessory: realEdge)

        b.heading(L10n.t("Vorschau & Position"))
        b.add(SettingsCard(rows: [PaddedView(stageBody, insetY: 14), sizeRow, PaddedView(exprBody, insetY: 11), realRow]), after: 14)

        // Gel-Farbe: echte Metal-Porträts
        let engine = ensurePreviewEngine()
        // Porträt der eigenen Farbe erst, wenn deren Shader (im Hintergrund) übersetzt sind: bis dahin die Ersatz-Kugel.
        // Fenster-PNG (nie in der App): auf die Shader warten, damit Bild und Porträt die echte Wunschfarbe zeigen.
        if snapshotMode { engine?.renderer.waitForOwnColor() }
        let ownReady = engine?.renderer.ownColorReady == true
        let swatches = SettingsWindowController.colorChoices.map {
            ColorSwatchView(colorId: $0.id, name: $0.name, portrait: $0.id == CustomBubbleColor.colorId && !ownReady ? nil
                            : engine?.portrait(colorId: $0.id, customColor: s0.customColor))
        }
        for sw in swatches { sw.onClick = { [weak self] id in self?.pickColor(id) } }
        let customSwatch = swatches.first { $0.isCustom }
        customSwatch?.customColor = s0.customColor
        // Farbwähler live: Figur am Rand und Menüleiste über die App, hier Vorschau sofort und Porträt gedrosselt.
        let applyCustom: (CustomBubbleColor) -> Void = { [weak self] c in
            guard let self else { return }
            preview?.customColor = c
            preview?.colorId = CustomBubbleColor.colorId
            for sw in swatches { sw.isSelected = sw.isCustom }
            customSwatch?.customColor = c
            self.scheduleCustomPortrait(c, swatch: customSwatch)
            self.scheduleStyleThumbnails(colorId: CustomBubbleColor.colorId, customColor: c)
        }
        customColorLiveUpdate = applyCustom
        if !ownReady, let e = engine {
            e.renderer.prepareOwnColor { [weak self] in
                guard let self else { return }
                self.scheduleCustomPortrait(self.snapshot.customColor, swatch: customSwatch)
            }
        }
        let swatchRow = SwatchGridView(swatches)
        swatchGridForTest = swatchRow
        // Stil-Kacheln erst jetzt planen: der eigene Ausschnitt für Klassisch liegt jetzt im Porträt-Cache.
        updateStyleThumbnails(colorId: s0.colorId, customColor: s0.customColor)
        b.heading(L10n.t("Gel-Farbe"))
        b.add(SettingsCard(rows: [PaddedView(swatchRow, insetX: 10, insetY: 10)]), after: 14)

        let colorHint = WrappingLabel(L10n.t("Die 2D-Stile haben eigene Farben. Deine Farbwahl gilt wieder bei den anderen sechs Stilen."))
        colorHint.measureCellHeight = true
        colorHint.setContentCompressionResistancePriority(.required, for: .vertical)
        colorHintForTest = colorHint
        b.add(colorHint, after: 14)

        let displayPopup = ClosurePopUp { _ in }
        displayPopup.onSelectItem = { [weak self] item in self?.send(.display(item.representedObject as? String)) }
        let displayRow = SettingsRow(title: L10n.t("Bildschirm"), detail: L10n.t("Automatisch folgt die Figur dem aktiven Bildschirm."), symbol: "display", accessory: displayPopup)
        // LAB Optik & Licht: Lichtquelle, Götterspeise (mit Mac-Einschätzung, Gel-Dichte, Bildschirmaufnahme), Durchklick
        let optics = buildOpticsCard()
        b.heading(L10n.t("Optik & Licht"))
        b.add(optics.card, after: 14)

        b.heading(L10n.t("Bildschirm & Ausdruck"))
        b.add(SettingsCard(rows: [displayRow]))

        return { [weak self] s in
            guard let self = self else { return }
            for t in styleTiles { t.isSelected = t.style == s.figureStyle; t.isEnabled = !self.locked }
            self.syncStyleThumbnails(colorId: s.colorId, customColor: s.customColor)
            let free = s.figureStyle.isFreeFloating
            stage.figureStyle = s.figureStyle
            stage.freePosition = s.freePosition
            resetFree.isHidden = !free
            resetFree.isEnabled = !self.locked && s.freePosition != .standard
            posHint.stringValue = free
                ? L10n.t("Klick oder Ziehen im Bild setzt die Bubble frei an ihren Platz. Auf dem Bildschirm lässt sie sich direkt mit der Maus verschieben (im Durchklick-Modus mit ⌥ Option).")
                : L10n.t("Klick auf einen Punkt setzt die Figur an diese Ecke oder Kante. Unterwegs geht es auch mit ⌥ Option und Ziehen.")
            let ownColors = s.figureStyle.hasOwnColors
            if ownColors {
                self.detachColorPanel(keepPending: false)
                if self.window?.firstResponder is ColorSwatchView { self.window?.makeFirstResponder(nil) }
            }
            colorHint.isHidden = !ownColors
            for sw in swatches {
                sw.isEnabled = !ownColors
                sw.isSelected = sw.colorId == s.colorId
            }
            if let cs = customSwatch, cs.customColor != s.customColor {
                cs.customColor = s.customColor
                self.scheduleCustomPortrait(s.customColor, swatch: cs)
            }
            preview?.customColor = s.customColor
            sizes.selectedSegment = FigureSize.allCases.firstIndex(of: s.figureSize)!
            stage.figureSize = s.figureSize
            stage.selected = s.position
            preview?.colorId = s.colorId
            preview?.optics = RenderOptics(lightMode: s.lightMode, jellyEnabled: s.jellyGlass, jellyStrength: s.jellyStrength, bezelShadow: s.bezelShadow)
            // Lichtbrechung: Demo-Brechung vor dem App-Fenster-Motiv nur auf Macs, die sie live können. Auf 8-GB-Macs ehrlich der
            // deckende Kristall-Look wie das echte Overlay (kein Motiv, keine Brechung).
            let freeRefraction = free && s.figureStyle.usesBackdropCapture && s.jellySupported
            preview?.freeBackdropAllowed = s.jellySupported
            stage.jellyBackdrop = free ? freeRefraction : s.jellyGlass
            optics.update(s)
            posLabel.stringValue = free ? s.figureStyle.label + " · " + s.figureStyle.placementLabel : s.position.label
            // Fenstertest: echter, synchron gerenderter Metal-Frame statt der (offscreen leeren) MTKView
            if self.snapshotMode, let p = preview {
                let key = "\(s.position.rawValue)-\(s.colorId)-\(s.customColor.hex)-\(s.lightMode.rawValue)-\(s.jellyGlass)-\(s.jellyStrength)-\(s.figureSize.rawValue)-\(s.bezelShadow.strength)-\(s.bezelShadow.softness)-\(s.bezelShadow.depth)-\(s.figureStyle.rawValue)-\(s.freePosition.x)-\(s.freePosition.y)-\(s.jellySupported)"
                if self.snapshotKey != key || stage.snapshotImage == nil {
                    self.snapshotKey = key
                    if free {
                        stage.snapshotImage = p.snapshotFrame(scale: stage.scale * 2, backdrop: freeRefraction
                                                              ? stage.backdropImage(rect: stage.freePanelRect, scale: 2) : nil)
                    } else {
                        stage.snapshotImage = p.snapshotFrame(scale: stage.scale * 2, backdrop: s.jellyGlass ? stage.backdropImage(for: s.position, scale: 2) : nil)
                    }
                }
            }
            for btn in exprButtons { btn.isEnabled = preview != nil }
            // Bildschirm-Auswahl
            displayPopup.removeAllItems()
            displayPopup.addItem(withTitle: L10n.t("Automatisch (aktiver Bildschirm)"))
            displayPopup.lastItem?.representedObject = nil
            let screens = NSScreen.screens
            let entries = screens.map { sc in
                DisplayMenu.Entry(name: sc.localizedName, width: Int(sc.frame.width.rounded()), height: Int(sc.frame.height.rounded()),
                                  notch: NotchGeometry.of(sc) != nil)
            }
            var found = false
            for (sc, title) in zip(screens, DisplayMenu.titles(entries)) {
                let uuid = OverlayController.displayUUID(of: sc)
                displayPopup.addItem(withTitle: title)
                displayPopup.lastItem?.representedObject = uuid
                displayPopup.lastItem?.isEnabled = uuid != nil
                if let u = uuid, u == s.pinnedDisplayUUID { displayPopup.select(displayPopup.lastItem); found = true }
            }
            if s.pinnedDisplayUUID == nil { displayPopup.selectItem(at: 0) }
            if s.pinnedDisplayUUID != nil && !found {
                displayPopup.addItem(withTitle: L10n.t("Gemerkter Bildschirm (nicht angeschlossen)"))
                displayPopup.lastItem?.representedObject = s.pinnedDisplayUUID
                displayPopup.select(displayPopup.lastItem)
                displayRow.detailLabel?.stringValue = L10n.t("Der gemerkte Bildschirm ist gerade nicht angeschlossen. Die Figur erscheint so lange auf dem aktiven Bildschirm.")
            } else {
                displayRow.detailLabel?.stringValue = L10n.t("Automatisch folgt die Figur dem aktiven Bildschirm.")
            }
            // Gesperrt nur durch ein echtes Diktat; die laufende Dauer-Vorschau bleibt immer ausschaltbar.
            realEdge.isEnabled = s.overlayAvailable && (!s.dictationRunning || s.edgePreviewActive)
            realEdge.state = s.edgePreviewActive ? .on : .off
            realRow.titleLabel.stringValue = free ? L10n.t("Am echten Bildschirm testen") : L10n.t("Vorschau am Bildschirmrand")
            realRow.detailLabel?.stringValue = !s.overlayAvailable ? L10n.t("Die Figur ist in dieser Sitzung nicht verfügbar (Grafik-Fehler).")
                : s.dictationRunning ? L10n.t("Gesperrt, solange ein Diktat läuft.")
                : free && s.edgePreviewActive ? L10n.t("Die echte Bubble schwebt stumm an ihrer freien Position: Stil, Farbe, Größe und Ausdrücke wirken sofort, mit der Maus lässt sie sich direkt verschieben. Taucht beim Ausschalten, beim Schließen dieses Fensters oder bei einem echten Diktat wieder ab.")
                : free ? L10n.t("Zeigt die echte Bubble stumm an ihrer freien Position auf dem Bildschirm, damit du Stil, Farbe und Größe sofort siehst. Ohne Mikrofon, ohne Text.")
                : s.edgePreviewActive ? L10n.t("Die echte Figur bleibt am Bildschirmrand sichtbar: Farbe, Position, Größe, Licht, Rahmen-Schatten, Götterspeise, Gel-Dichte und Ausdrücke wirken sofort. Taucht beim Ausschalten, beim Schließen dieses Fensters oder bei einem echten Diktat wieder ab.")
                : L10n.t("Zeigt die echte Figur dauerhaft stumm am Bildschirmrand, damit du Größe, Rahmen-Schatten und weitere Änderungen sofort siehst. Ohne Mikrofon, ohne Text.")
        }
    }

    // MARK: Karte „Optik & Licht“

    private func buildShadowRow() -> (row: SettingsRow, update: (BezelShadowConfig) -> Void) {
        var current = BezelShadowConfig.standard
        var update: (BezelShadowConfig) -> Void = { _ in }
        let change: (BezelShadowConfig) -> Void = { [weak self] config in
            guard self?.send(.bezelShadow(config)) == true else { return }
            self?.previewController?.optics.bezelShadow = config
            update(config)
        }
        let reset = smallButton(L10n.t("Zurücksetzen")) { change(.standard) }
        func control(_ title: String, _ low: String, _ high: String, _ range: ClosedRange<Double>,
                     _ edit: @escaping (Double) -> BezelShadowConfig) -> (NSView, ClosureSlider) {
            let slider = ClosureSlider(value: 0) { change(edit($0)) }
            slider.minValue = range.lowerBound
            slider.maxValue = range.upperBound
            slider.controlSize = .small
            slider.isEnabled = !locked
            slider.setAccessibilityLabel(L10n.t(title))
            slider.widthAnchor.constraint(equalToConstant: 145).isActive = true
            let labels = [title, low, high].map { NSTextField(labelWithString: L10n.t($0)) }
            for label in labels { label.font = .systemFont(ofSize: 11.5) }
            labels[0].widthAnchor.constraint(equalToConstant: 64).isActive = true
            labels[1].widthAnchor.constraint(equalToConstant: 38).isActive = true
            labels[1].alignment = .right
            for label in labels.dropFirst() { label.textColor = .secondaryLabelColor }
            return (NSStackView.horizontal([labels[0], labels[1], slider, labels[2]], spacing: 6), slider)
        }
        let strength = control("Stärke", "Aus", "Kräftig", BezelShadowConfig.strengthRange) {
            BezelShadowConfig(strength: $0, softness: current.softness, depth: current.depth)
        }
        let softness = control("Weichheit", "Scharf", "Weich", BezelShadowConfig.softnessRange) {
            BezelShadowConfig(strength: current.strength, softness: $0, depth: current.depth)
        }
        let depth = control("Tiefe", "Kurz", "Tief", BezelShadowConfig.depthRange) {
            BezelShadowConfig(strength: current.strength, softness: current.softness, depth: $0)
        }
        let actionsLocked = locked
        update = { [weak reset, weak a = strength.1, weak b = softness.1, weak c = depth.1] config in
            current = config
            for (slider, value) in [(a, config.strength), (b, config.softness), (c, config.depth)] {
                if let slider = slider, !slider.isTracking { slider.doubleValue = value }
            }
            reset?.isEnabled = !actionsLocked && !config.isStandard
        }
        let row = SettingsRow(title: L10n.t("Rahmen- & Notch-Schatten"), symbol: "square.on.square",
                              accessory: reset, extra: NSStackView.vertical([strength.0, softness.0, depth.0], spacing: 5))
        return (row, update)
    }

    private struct OpticsCard {
        let card: SettingsCard
        let update: (SettingsSnapshot) -> Void
    }

    private func buildOpticsCard() -> OpticsCard {
        // 1. Lichtquelle
        let lightPopup = ClosurePopUp { _ in }
        for m in LightMode.allCases {
            lightPopup.addItem(withTitle: m.label)
            lightPopup.lastItem?.representedObject = m.rawValue
        }
        lightPopup.onSelectItem = { [weak self] item in
            guard let raw = item.representedObject as? String, let m = LightMode(rawValue: raw) else { return }
            self?.send(.lightMode(m))
        }
        let lightRow = SettingsRow(title: L10n.t("Lichtquelle"),
                                   detail: L10n.t("„Passend zur Position“ richtet das Licht zur anliegenden Bildschirmkante aus: der Rahmen wirft dann einen gewölbten 3D-Schatten auf die Figur, der Glanz auf dem Kopf bleibt freundlich oben."),
                                   symbol: "sun.max.fill", accessory: lightPopup)

        let shadows = buildShadowRow()

        // 2. Götterspeise + Mac-Einschätzung
        let jellySwitch = switchControl { [weak self] on in self?.send(.jellyGlass(on)) }
        let macDot = StatusDot(), macTitle = NSTextField(wrappingLabelWithString: "")
        macTitle.font = .systemFont(ofSize: 11.5, weight: .medium)
        let macDetail = WrappingLabel("", size: 11)
        let macBox = NSStackView.vertical([statusLine(macDot, macTitle), macDetail], spacing: 3)
        let jellyRow = SettingsRow(title: L10n.t("Götterspeise-Effekt (Lichtbrechung)"),
                                   detail: L10n.t("Die Figur wird zu massiver, saftiger Götterspeise: was dahinter liegt, scheint gebrochen und tief eingefärbt durch."),
                                   symbol: "drop.fill", accessory: jellySwitch, extra: macBox)

        // 2a. Gel-Dichte (nur bei eingeschaltetem Effekt)
        let slider = ClosureSlider(value: JellyStrengthSetting.standard) { [weak self] v in
            // Live: die Vorschau folgt dem Regler sofort (nur wenn die Aktion angenommen wurde, nie im gesperrten Testlauf).
            if self?.send(.jellyStrength(v)) == true { self?.previewController?.optics.jellyStrength = v }
        }
        slider.controlSize = .small
        slider.widthAnchor.constraint(equalToConstant: 150).isActive = true
        let clear = NSTextField(labelWithString: L10n.t("Klar")), rich = NSTextField(labelWithString: L10n.t("Satt"))
        for l in [clear, rich] { l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor }
        let sliderBox = NSStackView.horizontal([clear, slider, rich], spacing: 6)
        let densityRow = SettingsRow(title: L10n.t("Gel-Dichte"),
                                     detail: L10n.t("Klar lässt mehr Licht durch, Satt wird dick, tief gefärbt und samtig. Wirkt sofort in Vorschau und Figur."),
                                     symbol: "circle.lefthalf.filled", accessory: sliderBox)

        // 2b. Bildschirmaufnahme (nur bei eingeschaltetem Effekt)
        let capDot = StatusDot(), capLabel = WrappingLabel("", size: 11.5)
        capLabel.textColor = .labelColor
        let capAllow = button(L10n.t("Zugriff erlauben …")) { [weak self] in self?.send(.requestScreenCapture) }
        capAllow.controlSize = .small
        let capRow = SettingsRow(title: L10n.t("Bildschirmaufnahme"),
                                 detail: L10n.t("Für die echte Lichtbrechung liest Superbubble nur den Bereich direkt hinter der Figur in Retina-Auflösung mit, solange sie zu sehen ist. Nichts wird gespeichert oder gesendet. Ohne Freigabe bleibt die Figur das deckende klassische Gel. Nach dem Aktivieren in den Systemeinstellungen muss Superbubble ggf. einmal neu gestartet werden, damit macOS die Freigabe übernimmt."),
                                 symbol: "rectangle.dashed.badge.record", accessory: capAllow, extra: statusLine(capDot, capLabel))
        let capSettings = smallButton(L10n.t("Systemeinstellungen öffnen …")) { [weak self] in self?.send(.openScreenCaptureSettings) }
        let capReveal = smallButton(L10n.t("Superbubble im Finder zeigen")) { [weak self] in self?.revealApp() }
        let capActionButtons = NSStackView.horizontal([capSettings, capReveal], spacing: 8)
        let capManual = WrappingLabel(L10n.t("Fehlt Superbubble in der Liste, klicke auf „Superbubble im Finder zeigen“. Ziehe die App in die Liste oder füge sie mit „+“ hinzu."), size: 11)
        let capNotice = WrappingLabel("", size: 11, color: .systemOrange)
        let capHelp = NSStackView.vertical([capActionButtons, capManual, capNotice], spacing: 8)
        for label in [capManual, capNotice] {
            label.widthAnchor.constraint(equalTo: capHelp.widthAnchor).isActive = true
        }
        let capActionRow = PaddedView(capHelp, insetX: SettingsWindowController.actionRowInsetX, insetY: 10)

        // 3. Durchklick
        let clickSwitch = switchControl { [weak self] on in self?.send(.clickThrough(on)) }
        let clickRow = SettingsRow(title: L10n.t("Klicks durch die Figur durchlassen"),
                                   detail: L10n.t("Klicks, Ziehen und Markieren gehen auf das Fenster dahinter durch; ohne ⌥ Option lässt sich die Figur dann nicht mehr direkt ziehen. Mit gehaltener ⌥ Option kannst du sie weiter anfassen und umziehen."),
                                   symbol: "cursorarrow.click.2", accessory: clickSwitch)

        let hoverPeekSwitch = switchControl { [weak self] on in self?.send(.clickThroughHoverPeek(on)) }
        let hoverPeekRow = SettingsRow(title: L10n.t("Beim Drüberfahren leicht durchscheinen"),
                                       detail: L10n.t("Blendet die Figur unter dem Mauszeiger ohne ⌥ Option etwas ab, damit Text dahinter leichter lesbar bleibt. Standardmäßig aus, damit Farbe und Helligkeit unverändert bleiben."),
                                       symbol: "eye", accessory: hoverPeekSwitch)

        // Freie Stile (Etappe 2): Hinweis statt Rand-Optik; bei „Lichtbrechung“ ehrlicher Mac- und Aufnahme-Status.
        let freeHint = WrappingLabel("", size: 11.5)
        freeHint.setAccessibilityIdentifier("freeStyleHint")
        let freeHintRow = SettingsRow(title: L10n.t("Frei schwebende Bubble"), detail: nil, symbol: "info.circle", extra: freeHint)
        let refrDot = StatusDot(), refrTitle = NSTextField(wrappingLabelWithString: "")
        refrTitle.font = .systemFont(ofSize: 11.5, weight: .medium)
        let refrDetail = WrappingLabel("", size: 11)
        let refrBox = NSStackView.vertical([statusLine(refrDot, refrTitle), refrDetail], spacing: 3)
        let refrRow = SettingsRow(title: L10n.t("Lichtbrechung auf diesem Mac"),
                                  detail: L10n.t("Mit Live-Hintergrund scheint durch die Bubble gebrochen durch, was dahinter liegt. Ohne passenden Mac oder ohne Freigabe der Bildschirmaufnahme zeigt sie den deckenden Kristall-Look."),
                                  symbol: "sparkles", extra: refrBox)
        let capDetailClassic = capRow.detailLabel?.stringValue ?? ""
        let capDetailFree = L10n.t("Für die echte Lichtbrechung liest Superbubble nur den Bereich direkt hinter der Bubble in Retina-Auflösung mit, solange sie zu sehen ist. Nichts wird gespeichert oder gesendet. Ohne Freigabe zeigt die Bubble den deckenden Kristall-Look. Nach dem Aktivieren in den Systemeinstellungen muss Superbubble ggf. einmal neu gestartet werden, damit macOS die Freigabe übernimmt.")

        let card = SettingsCard(rows: [lightRow, shadows.row, jellyRow, clickRow])
        var shownRows: [NSView] = []
        let actionsLocked = locked
        let update: (SettingsSnapshot) -> Void = { s in
            shadows.update(s.bezelShadow)
            if let i = LightMode.allCases.firstIndex(of: s.lightMode) { lightPopup.selectItem(at: i) }
            // Apple Silicon ab 16 GiB: sonst Schalter gesperrt und aus (klassisches Gel bleibt aktiv).
            jellySwitch.isEnabled = s.jellySupported
            jellySwitch.state = s.jellySupported && s.jellyGlass ? .on : .off
            clickSwitch.state = s.clickThrough ? .on : .off
            hoverPeekSwitch.state = s.clickThroughHoverPeek ? .on : .off
            if !slider.isTracking { slider.doubleValue = s.jellyStrength }
            let free = s.figureStyle.isFreeFloating
            let refraction = s.figureStyle == .refraction
            var rows: [NSView]
            if free {
                // Keine Rand-Optik (Licht, Rahmen-Schatten, Götterspeise, Durchscheinen): nur Hinweis, ggf. Lichtbrechungs-Status, Durchklick.
                var hint = L10n.t("Bauch-Ablage und Rahmen-Schatten sind nur bei der klassischen Rand-Bubble verfügbar.")
                if s.bellyCount == 1 {
                    hint += " " + L10n.t("1 Datei wartet sicher in der Bauch-Ablage und erscheint wieder, sobald du zu „Klassisch“ zurückwechselst.")
                } else if s.bellyCount > 1 {
                    hint += " " + L10n.f("%d Dateien warten sicher in der Bauch-Ablage und erscheinen wieder, sobald du zu „Klassisch“ zurückwechselst.", s.bellyCount)
                }
                freeHint.stringValue = hint
                rows = [freeHintRow]
                if refraction {
                    rows += [refrRow, capRow]
                    if s.jellySupported {
                        if !s.screenCaptureGranted { rows.append(capActionRow) }
                        else if case .failed = s.captureLiveState { rows.append(capActionRow) }
                    }
                }
                rows.append(clickRow)
            } else {
                rows = [lightRow, shadows.row, jellyRow]
                if s.jellyGlass {
                    rows += [densityRow, capRow]
                    if !s.screenCaptureGranted { rows.append(capActionRow) }
                    else if case .failed = s.captureLiveState { rows.append(capActionRow) }
                }
                rows.append(clickRow)
                if s.clickThrough { rows.append(hoverPeekRow) }
            }
            capRow.detailLabel?.stringValue = refraction ? capDetailFree : capDetailClassic
            if let a = s.macAssessment, s.jellySupported {
                refrDot.color = a.tier == .recommended ? .systemGreen : .systemBlue
                refrTitle.stringValue = L10n.t("Live-Lichtbrechung möglich")
                refrDetail.stringValue = a.hardwareLine + ". " + (s.screenCaptureGranted ? L10n.t("Die Bubble bricht live, was hinter ihr liegt.")
                    : L10n.t("Ohne Freigabe der Bildschirmaufnahme zeigt sie den deckenden Kristall-Look."))
            } else {
                refrDot.color = .systemGray
                refrTitle.stringValue = L10n.t("Kristall-Look ohne Live-Hintergrund")
                refrDetail.stringValue = (s.macAssessment.map { $0.hardwareLine + ". " } ?? "")
                    + L10n.t("Live-Lichtbrechung braucht Apple Silicon mit 16 GB Arbeitsspeicher. Die Bubble zeigt hier den deckenden Kristall-Look.")
            }
            if rows != shownRows {
                card.setRows(rows)
                shownRows = rows
            }
            if let a = s.macAssessment {
                switch s.jellySupported ? a.tier : .limited {
                case .recommended: macDot.color = .systemGreen
                case .capable: macDot.color = .systemBlue
                case .limited: macDot.color = .systemGray
                }
                macTitle.stringValue = a.title
                macDetail.stringValue = a.hardwareLine + ". " + a.detail
            } else {
                macDot.color = .systemGray
                macTitle.stringValue = L10n.t("Leistung dieses Macs unbekannt")
                macDetail.stringValue = ""
            }
            let restartHint = L10n.t("Nach dem Aktivieren in den Systemeinstellungen muss Superbubble ggf. einmal neu gestartet werden, damit macOS die Freigabe übernimmt.")
            if s.screenCaptureLocked {
                capDot.color = .systemGray
                capLabel.stringValue = L10n.t("Im Testlauf gesperrt (keine Abfrage)")
            } else if refraction && !s.jellySupported {
                capDot.color = .systemGray
                capLabel.stringValue = L10n.t("Nicht genutzt · Dieser Mac zeigt den deckenden Kristall-Look")
            } else if !s.screenCaptureGranted {
                capDot.color = .systemOrange
                capLabel.stringValue = (refraction ? L10n.t("Erforderlich · Ohne Freigabe zeigt die Bubble den deckenden Kristall-Look")
                                        : L10n.t("Erforderlich · Ohne Freigabe bleibt das klassische Gel aktiv"))
                    + (s.screenCaptureRequested ? "\n" + restartHint : "")
            } else {
                switch s.captureLiveState {
                case .live(let fps, _):
                    capDot.color = .systemGreen
                    capLabel.stringValue = L10n.f("Live-Hintergrund aktiv (%d Bilder/s)", fps)
                case .starting:
                    capDot.color = .systemBlue
                    capLabel.stringValue = L10n.t("Erteilt · Live-Hintergrund startet …")
                case .failed(let msg):
                    capDot.color = .systemOrange
                    capLabel.stringValue = L10n.t("Freigabe erteilt, aber Aufnahme nicht gestartet: bitte Superbubble einmal neu starten.")
                        + "\n" + L10n.f("Ursache: %@", String(msg.prefix(160)))
                case .idle:
                    capDot.color = .systemGreen
                    capLabel.stringValue = L10n.t("Erteilt · Bereit (startet erst, wenn die Figur sichtbar ist)")
                }
            }
            capAllow.isHidden = (s.screenCaptureGranted && !s.screenCaptureLocked) || (refraction && !s.jellySupported)
            let canAct = !actionsLocked && !s.screenCaptureLocked
            capAllow.isEnabled = canAct && !s.screenCaptureRequestPending
            capSettings.isEnabled = canAct
            capReveal.isEnabled = canAct
            capNotice.stringValue = s.screenCaptureNotice?.text ?? ""
            capNotice.isHidden = s.screenCaptureNotice == nil
        }
        return OpticsCard(card: card, update: update)
    }

    // MARK: Bereich „Sprachmodell“

    private struct ModelCardViews {
        let model: ModelStore.WhisperModel
        let statusIcon: NSImageView
        let statusLabel: NSTextField
        let progress: NSProgressIndicator
        let progressLabel: NSTextField
        let progressRow: NSView
        let selectButton: ClosureButton
        let loadButton: ClosureButton
        let cancelButton: ClosureButton
        let deleteButton: ClosureButton
        let badge: BadgeView
    }

    private func buildModel(_ b: PageBuilder) -> (SettingsSnapshot) -> Void {
        let gb = Double(models.physicalMemoryBytes) / 1_073_741_824
        let header = SettingsRow(title: L10n.f("Dieser Mac hat %.0f GB Arbeitsspeicher", gb),
                                 detail: L10n.f("Empfohlen: %@. Das Modell wird einmalig von huggingface.co geladen und per SHA-256 geprüft. Danach bleibt alles auf diesem Mac.", models.recommendedModel.displayName),
                                 symbol: "memorychip", symbolColor: .systemBlue, titleWeight: .semibold)
        b.add(SettingsCard(rows: [header]), after: 10)
        let hint = WrappingLabel("", size: 12, color: .labelColor)
        let hintCard = SettingsCard(rows: [PaddedView(hint, insetY: 10)], tint: .systemOrange)
        b.add(hintCard, after: 10)

        var cards: [ModelCardViews] = []
        let catalog = ModelStore.WhisperModel.allCases
        for model in [.cohere] + catalog.filter({ $0 != .cohere }) {
            let title = NSTextField(labelWithString: model.displayName)
            title.font = .systemFont(ofSize: 13.5, weight: .semibold)
            let size = NSTextField(labelWithString: model.sizeLabel)
            size.font = .systemFont(ofSize: 12)
            size.textColor = .secondaryLabelColor
            let badge = BadgeView(L10n.t("Empfohlen für diesen Mac"))
            let titleLine = NSStackView(views: [title, size, badge])
            titleLine.spacing = 8
            titleLine.alignment = .centerY
            let desc = WrappingLabel(model.shortDescription.prefix(1).uppercased() + model.shortDescription.dropFirst() + ".", size: 12, color: .labelColor)
            let ram = NSTextField(labelWithString: L10n.f("Arbeitsspeicher: %@", model.ramHint))
            ram.font = .systemFont(ofSize: 11)
            ram.textColor = .secondaryLabelColor
            let statusIcon = NSImageView()
            statusIcon.translatesAutoresizingMaskIntoConstraints = false
            let statusLabel = NSTextField(labelWithString: "")
            statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
            let statusLine = NSStackView(views: [statusIcon, statusLabel])
            statusLine.spacing = 4
            let left = NSStackView.vertical([titleLine, desc, ram, statusLine], spacing: 4)
            left.setCustomSpacing(8, after: ram)

            let selectB = button(L10n.t("Auswählen")) { [weak self] in self?.send(.selectModel(model)) }
            let loadB = button(L10n.f("Laden (%@)", model.sizeLabel)) { [weak self] in self?.send(.downloadModel(model)) }
            let cancelB = button(L10n.t("Abbrechen")) { [weak self] in self?.send(.cancelDownload) }
            let deleteB = button(L10n.t("Löschen …")) { [weak self] in self?.confirmDelete(model) }
            let buttons = NSStackView(views: [selectB, loadB, cancelB, deleteB])
            buttons.orientation = .vertical
            buttons.alignment = .trailing
            buttons.spacing = 6

            let top = NSStackView(views: [left, buttons])
            top.orientation = .horizontal
            top.alignment = .top
            top.distribution = .fill
            top.spacing = 14
            left.setContentHuggingPriority(.defaultLow, for: .horizontal)
            desc.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let progress = NSProgressIndicator()
            progress.isIndeterminate = false
            progress.minValue = 0
            progress.maxValue = 100
            progress.controlSize = .small
            progress.style = .bar
            let progressLabel = NSTextField(labelWithString: "")
            progressLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            progressLabel.textColor = .secondaryLabelColor
            let progressRow = NSStackView(views: [progress, progressLabel])
            progressRow.spacing = 10
            progress.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
            let body = NSStackView.vertical([top, progressRow], spacing: 10)
            top.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
            progressRow.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
            b.add(SettingsCard(rows: [PaddedView(body, insetY: 12)]), after: 10)
            cards.append(ModelCardViews(model: model, statusIcon: statusIcon, statusLabel: statusLabel, progress: progress, progressLabel: progressLabel,
                                        progressRow: progressRow, selectButton: selectB, loadButton: loadB, cancelButton: cancelB,
                                        deleteButton: deleteB, badge: badge))
        }

        return { [weak self] s in
            guard let self = self else { return }
            let m = self.models
            var hints: [String] = []
            if m.selectedModel == .cohere && (s.dictationLanguage == .tr || s.dictationLanguage == .uk) {
                hints.append(L10n.t("Bitte wähle für Türkisch oder Ukrainisch ein Whisper-Modell."))
            }
            if m.usesDevOverride { hints.append(L10n.t("Testlauf mit eigenem Modellpfad (--modell): Auswahl, Download und Löschen sind gesperrt.")) }
            if !s.engineAvailable { hints.append(L10n.t("Die Sprach-Engine fehlt in diesem Entwicklungsbuild. Diktieren geht erst mit dem Release-Paket.")) }
            if self.locked { hints.append(L10n.t("Testlauf: Auswahl, Download und Löschen ändern hier nichts.")) }
            if let p = m.lastDownloadProblem { hints.insert(L10n.display(p), at: 0) }
            hintCard.isHidden = hints.isEmpty
            hint.stringValue = hints.joined(separator: "\n")
            let busy = m.isDownloading || m.state == .verifying
            let canChange = s.dictationIdle && !busy && !m.usesDevOverride
            for c in cards {
                let model = c.model
                let selected = model == m.selectedModel
                let installed = m.isInstalled(model)
                c.badge.isHidden = model != m.recommendedModel
                var status = L10n.t("Nicht geladen"), icon = "circle.dashed", tint: NSColor = .secondaryLabelColor
                c.progressRow.isHidden = true
                c.selectButton.isHidden = true; c.loadButton.isHidden = true; c.cancelButton.isHidden = true
                if selected, case .downloading(let r, let t) = m.state {
                    let pct = t > 0 ? Double(r) / Double(t) * 100 : 0
                    status = L10n.t("Wird geladen …"); icon = "arrow.down.circle.fill"; tint = .controlAccentColor
                    c.progressRow.isHidden = false
                    c.progress.isIndeterminate = false
                    c.progress.doubleValue = pct
                    c.progressLabel.stringValue = L10n.f("%.0f %% · %.0f / %.0f MB", pct, Double(r) / 1_048_576, Double(t) / 1_048_576)
                    c.cancelButton.isHidden = false
                    c.cancelButton.isEnabled = true
                } else if selected && m.state == .verifying {
                    let vp = m.verifyProgress ?? (0, model.expectedSize)
                    let pct = vp.total > 0 ? Double(vp.done) / Double(vp.total) * 100 : 0
                    status = L10n.f("Prüfe SHA-256 (%@) …", model.sizeLabel); icon = "checkmark.shield"; tint = .controlAccentColor
                    c.progressRow.isHidden = false
                    c.progress.isIndeterminate = false
                    c.progress.doubleValue = pct
                    c.progressLabel.stringValue = L10n.f("Prüfsumme %.0f %% · %.0f / %.0f MB", pct, Double(vp.done) / 1_048_576, Double(vp.total) / 1_048_576)
                } else if selected && m.state == .ready {
                    status = m.usesDevOverride ? L10n.t("Aktiv (Test-Pfad)") : L10n.t("Aktiv"); icon = "checkmark.circle.fill"; tint = .systemGreen
                } else if selected, case .failed(let why) = m.state {
                    status = L10n.f("Fehler: %@", L10n.display(why)); icon = "exclamationmark.triangle.fill"; tint = .systemOrange
                    c.loadButton.isHidden = false
                } else if installed {
                    status = L10n.t("Geladen"); icon = "internaldrive"; tint = .labelColor
                    c.selectButton.isHidden = false
                } else {
                    c.loadButton.isHidden = false
                }
                c.statusLabel.stringValue = status
                c.statusLabel.textColor = tint == .labelColor ? .labelColor : tint
                c.statusIcon.image = SettingsStyle.symbol(icon, size: 12, weight: .semibold)
                c.statusIcon.contentTintColor = tint
                c.selectButton.isEnabled = canChange
                c.loadButton.isEnabled = canChange
                c.deleteButton.isHidden = !(installed || m.canDelete(model))
                c.deleteButton.isEnabled = m.canDelete(model)
            }
        }
    }

    private func confirmDelete(_ model: ModelStore.WhisperModel) {
        guard !locked else { blockedActions += 1; return }
        let alert = NSAlert()
        alert.messageText = L10n.f("%@ löschen?", model.displayName)
        let current = model == models.selectedModel
        alert.informativeText = L10n.f("Gibt %@ frei. Es kann jederzeit neu geladen werden.", model.sizeLabel)
            + (current ? " " + L10n.t("Es ist gerade aktiv: Die Sprach-Engine wird beendet und, falls vorhanden, auf ein anderes geladenes Modell umgeschaltet.") : "")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.t("Löschen"))
        alert.addButton(withTitle: L10n.t("Abbrechen"))
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            if r == .alertFirstButtonReturn { self?.send(.deleteModel(model)) }
            self?.refresh()
        }
        if let w = window, w.isVisible { alert.beginSheetModal(for: w, completionHandler: finish) } else { finish(alert.runModal()) }
    }

    // MARK: Bereich „Wörterbuch“

    private let promptView = NSTextView()
    private let rulesStack = NSStackView()
    private let dictStatus = NSTextField(labelWithString: "")
    private var ruleRows: [(container: NSView, original: NSTextField, with: NSTextField)] = []
    /// Ungespeicherte Änderungen im Wörterbuch (Text, Regelfelder, + / − Regel). Zurückgesetzt nur nach echtem Schreiberfolg.
    private(set) var dictionaryDirty = false

    private func markDictionaryDirty() {
        dictionaryDirty = true
        dictStatus.stringValue = ""
        dictStatus.textColor = .secondaryLabelColor
    }

    private func buildDictionary(_ b: PageBuilder) -> (SettingsSnapshot) -> Void {
        promptView.font = .systemFont(ofSize: 13)
        promptView.isRichText = false
        promptView.allowsUndo = true
        promptView.isAutomaticQuoteSubstitutionEnabled = false
        promptView.isAutomaticDashSubstitutionEnabled = false
        promptView.isAutomaticSpellingCorrectionEnabled = false
        promptView.isVerticallyResizable = true
        promptView.isHorizontallyResizable = false
        promptView.autoresizingMask = [.width]
        promptView.textContainer?.widthTracksTextView = true
        promptView.textContainerInset = NSSize(width: 4, height: 6)
        promptView.drawsBackground = true
        promptView.backgroundColor = .textBackgroundColor
        promptView.textColor = .textColor
        promptView.delegate = self
        let promptScroll = NSScrollView()
        promptScroll.hasVerticalScroller = true
        promptScroll.borderType = .bezelBorder
        promptScroll.documentView = promptView
        promptScroll.translatesAutoresizingMaskIntoConstraints = false
        promptScroll.heightAnchor.constraint(equalToConstant: 76).isActive = true
        let whisperHint = L10n.t("Namen oder Fachbegriffe als Kommaliste oder kurzen Beispielsatz. Whisper orientiert sich beim Erkennen daran.")
        let promptExpl = WrappingLabel(whisperHint, size: 11.5)
        let promptBody = NSStackView.vertical([promptExpl, promptScroll], spacing: 8)
        promptScroll.widthAnchor.constraint(equalTo: promptBody.widthAnchor).isActive = true
        b.heading(L10n.t("Eigene Begriffe"))
        b.add(SettingsCard(rows: [PaddedView(promptBody, insetY: 12)]), after: 14)

        rulesStack.orientation = .vertical
        rulesStack.alignment = .leading
        rulesStack.spacing = 6
        let rulesExpl = WrappingLabel(L10n.t("Ersetzt falsch erkannte Wörter nach der Transkription (ganze Wörter, Groß-/Kleinschreibung egal).") + " " + L10n.t("Für mehrzeilige Textbausteine Zeilenumbruch mit ⌥⏎."), size: 11.5)
        let add = button(L10n.t("+ Regel hinzufügen")) { [weak self] in self?.appendRuleRow(original: "", with: "", focus: true); self?.markDictionaryDirty() }
        add.controlSize = .small
        let rulesBody = NSStackView.vertical([rulesExpl, rulesStack, add], spacing: 8)
        rulesStack.widthAnchor.constraint(equalTo: rulesBody.widthAnchor).isActive = true
        b.heading(L10n.t("Feste Ersetzungen (nach der Erkennung)"))
        b.add(SettingsCard(rows: [PaddedView(rulesBody, insetY: 12)]), after: 14)

        let save = button(L10n.t("Speichern")) { [weak self] in self?.saveDictionary() }
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = [.command]
        dictStatus.font = .systemFont(ofSize: 12)
        dictStatus.textColor = .secondaryLabelColor
        let reveal = button(L10n.t("Datei im Finder zeigen")) { [weak self] in
            guard let self = self else { return }
            if !self.locked { self.dictionary.ensureFileExists() }
            if FileManager.default.fileExists(atPath: self.dictionary.fileURL.path) {
                NSWorkspace.shared.activateFileViewerSelecting([self.dictionary.fileURL])
            }
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [save, dictStatus, spacer, reveal])
        footer.orientation = .horizontal
        footer.spacing = 10
        b.add(footer)
        return { [weak self] _ in
            promptExpl.stringValue = self?.models.selectedModel == .cohere
                ? L10n.t("Cohere nutzt die Wortliste nicht. Feste Ersetzungen gelten weiterhin.") : whisperHint
        }
    }

    /// Füllt den Bereich mit dem gespeicherten Stand, nie über einen ungespeicherten Entwurf (außer `force` nach dem Speichern).
    func populateDictionary(force: Bool = false) {
        guard pages[.dictionary] != nil, force || !dictionaryDirty else { return }
        dictionaryDirty = false
        promptView.string = dictionary.prompt
        ruleRows.forEach { $0.container.removeFromSuperview() }
        ruleRows.removeAll()
        if dictionary.replacements.isEmpty {
            appendRuleRow(original: "", with: "", focus: false)
        } else {
            for r in dictionary.replacements { appendRuleRow(original: r.original, with: r.with, focus: false) }
        }
        dictStatus.stringValue = ""
    }

    private func appendRuleRow(original: String, with: String, focus: Bool) {
        let o = NSTextField(string: original)
        o.placeholderString = L10n.t("Erkannt")
        let arrow = NSTextField(labelWithString: "→")
        arrow.textColor = .secondaryLabelColor
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        let w = SnippetField(string: with)
        w.cell?.usesSingleLineMode = false
        w.cell?.wraps = true
        w.cell?.isScrollable = false
        w.maximumNumberOfLines = 0
        w.placeholderString = L10n.t("Ersetzen durch")
        for f in [o, w] { f.target = self; f.action = #selector(ruleEdited); f.delegate = self; f.bezelStyle = .roundedBezel }
        let remove = ClosureButton(title: "", handler: {})
        remove.image = SettingsStyle.symbol("minus.circle.fill", size: 14)
        remove.contentTintColor = .secondaryLabelColor
        remove.isBordered = false
        remove.toolTip = L10n.t("Regel entfernen")
        let row = NSStackView(views: [o, arrow, w, remove])
        row.orientation = .horizontal
        row.spacing = 8
        o.widthAnchor.constraint(equalTo: w.widthAnchor).isActive = true
        remove.handler = { [weak self, weak row] in
            guard let self = self, let row = row, let i = self.ruleRows.firstIndex(where: { $0.container === row }) else { return }
            self.ruleRows.remove(at: i).container.removeFromSuperview()
            self.markDictionaryDirty()
        }
        rulesStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rulesStack.widthAnchor).isActive = true
        ruleRows.append((row, o, w))
        if focus { window?.makeFirstResponder(o) }
    }

    @objc private func ruleEdited() { markDictionaryDirty() }
    func controlTextDidChange(_ obj: Notification) {
        (obj.object as? SnippetField)?.invalidateIntrinsicContentSize()
        markDictionaryDirty()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard control is SnippetField else { return false }
        let modifiedReturn = command == #selector(NSResponder.insertNewline(_:))
            && !(NSApp.currentEvent?.modifierFlags.intersection([.option, .shift]).isEmpty ?? true)
        guard modifiedReturn || command == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
                || command == #selector(NSResponder.insertLineBreak(_:)) else { return false }
        textView.insertText("\n", replacementRange: textView.selectedRange())
        return true
    }
    func textDidChange(_ notification: Notification) { markDictionaryDirty() }

    private func saveDictionary() {
        let rules = ruleRows.map { ReplacementRule(original: $0.original.stringValue, with: $0.with.stringValue) }
        guard send(.saveDictionary(prompt: promptView.string, rules: rules)) else {
            dictStatus.stringValue = L10n.t("Testlauf, nicht gespeichert")
            dictStatus.textColor = .secondaryLabelColor
            return
        }
        if let e = lastActionError {
            // Nicht geschrieben: Entwurf bleibt stehen und gilt weiter als ungespeichert.
            dictStatus.stringValue = SettingsWindowController.saveFailureText(e)
            dictStatus.textColor = .systemRed
            dictionaryDirty = true
            return
        }
        populateDictionary(force: true)
        dictStatus.stringValue = L10n.t("Gespeichert")
        dictStatus.textColor = .secondaryLabelColor
    }

    /// Genau ein lokalisierter Satz „Speichern fehlgeschlagen: <Ursache>“. Bringt der Host schon einen eigenen Präfix mit
    /// (Deutsch oder Englisch, z. B. ältere Hosts/Prüfungen), wird er nicht verdoppelt; die Ursache bleibt unverändert.
    static func saveFailureText(_ error: String) -> String {
        var cause = error
        for lang in L10n.Language.allCases {
            let prefix = L10n.t("Speichern fehlgeschlagen", in: lang)
            for p in [prefix + ": ", prefix] where cause.hasPrefix(p) { cause = String(cause.dropFirst(p.count)); break }
        }
        cause = cause.trimmingCharacters(in: .whitespaces)
        return cause.isEmpty ? L10n.t("Speichern fehlgeschlagen") : L10n.f("Speichern fehlgeschlagen: %@", L10n.display(cause))
    }

    // Nur Prüfungen: Wörterbuch-Bereich von außen bedienen und lesen.
    var dictionaryRuleCountForTest: Int { ruleRows.count }
    var dictionaryStatusForTest: String { dictStatus.stringValue }
    var dictionaryPromptForTest: String { promptView.string }
    var dictionaryRulesForTest: [(String, String)] { ruleRows.map { ($0.original.stringValue, $0.with.stringValue) } }
    func testOnlyEditPrompt(_ text: String) { promptView.string = text; textDidChange(Notification(name: NSText.didChangeNotification)) }
    func testOnlyEditRule(_ index: Int, original: String, with: String) {
        guard ruleRows.indices.contains(index) else { return }
        ruleRows[index].original.stringValue = original
        ruleRows[index].with.stringValue = with
        markDictionaryDirty()
    }
    func testOnlyAddRule() { appendRuleRow(original: "", with: "", focus: false); markDictionaryDirty() }
    func testOnlySaveDictionary() { saveDictionary() }

    // MARK: Bereich „Erweitert & Diagnose“

    private func buildDiagnostics(_ b: PageBuilder) -> (SettingsSnapshot) -> Void {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        func kv(_ k: String, _ v: String, symbol: String) -> (SettingsRow, NSTextField) {
            let l = NSTextField(labelWithString: v)
            l.font = .systemFont(ofSize: 12)
            l.textColor = .secondaryLabelColor
            l.isSelectable = true
            l.lineBreakMode = .byTruncatingMiddle
            return (SettingsRow(title: k, symbol: symbol, accessory: l), l)
        }
        let appRows = [
            kv(L10n.t("App"), LabIdentity.appName, symbol: "app.badge").0,
            kv(L10n.t("Version"), version, symbol: "number").0,
            kv(L10n.t("Bundle-ID"), Bundle.main.bundleIdentifier ?? LabIdentity.bundleID, symbol: "shippingbox").0,
            SettingsRow(title: L10n.t("100 % lokale Verarbeitung auf diesem Mac"), detail: L10n.t("Aufnahme, Erkennung und History verlassen den Rechner nicht."),
                        symbol: "lock.shield.fill", symbolColor: .systemGreen)
        ]
        b.heading(L10n.t("App"))
        b.add(SettingsCard(rows: appRows), after: 14)

        let (engineRow, engineValue) = kv(L10n.t("Sprach-Engine"), "", symbol: "waveform.circle")
        let portRow = kv(L10n.t("Port (nur lokal, 127.0.0.1)"), "\(WhisperService.port)", symbol: "network").0
        let threadRow = kv(L10n.t("Threads"), "\(WhisperService.threadCount)", symbol: "cpu").0
        let vadRow = kv(L10n.t("Sprachaktivität (VAD)"), "Silero VAD v6.2.0", symbol: "waveform.path.ecg").0
        let (langRow, langValue) = kv(L10n.t("Diktier-Sprache"), "", symbol: "globe")
        b.heading(L10n.t("Sprach-Engine"))
        b.add(SettingsCard(rows: [engineRow, portRow, threadRow, vadRow, langRow]), after: 14)

        let pathLabel = NSTextField(labelWithString: "")
        pathLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.isSelectable = true
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let reveal = button(L10n.t("Im Finder zeigen")) { [weak self] in self?.send(.revealDataDir) }
        let diag = button(L10n.t("Laufzeitdiagnose speichern")) { [weak self] in self?.send(.writeDiagnostics) }
        let buttons = NSStackView(views: [reveal, diag])
        buttons.spacing = 8
        let dataBody = NSStackView.vertical([pathLabel, buttons], spacing: 10)
        pathLabel.widthAnchor.constraint(equalTo: dataBody.widthAnchor).isActive = true
        let dataRow = SettingsRow(title: L10n.t("Datenordner"), detail: L10n.t("History, Aufnahmen, Wörterbuch, Modelle und Diagnose."), symbol: "folder", extra: dataBody)
        b.heading(L10n.t("Daten"))
        b.add(SettingsCard(rows: [dataRow]))

        return { [weak self] s in
            guard let self = self else { return }
            engineRow.titleLabel.stringValue = self.models.selectedModel == .cohere ? "cohere-server" : "whisper-server"
            engineValue.stringValue = s.engineAvailable ? L10n.f("enthalten · %@", s.engineStateText) : L10n.t("fehlt (Entwicklungsbuild)")
            langValue.stringValue = "\(s.dictationLanguage.menuTitle) (language=\(s.dictationLanguage.whisperCode))"
            pathLabel.stringValue = (s.dataDir.path as NSString).abbreviatingWithTildeInPath
            diag.isEnabled = !self.locked
        }
    }
}

// MARK: Hilfen

/// Baut eine Bereichsseite: Überschriften und volle Breite für Karten.
private struct PageBuilder {
    let page: NSStackView
    func heading(_ text: String) {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 13, weight: .semibold)
        l.textColor = .labelColor
        page.addArrangedSubview(l)
        page.setCustomSpacing(7, after: l)
    }
    func add(_ v: NSView, after spacing: CGFloat? = nil) {
        page.addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true
        if let s = spacing { page.setCustomSpacing(s, after: v) }
    }
}

/// Fläche in einer dynamischen Farbe (in draw(_:), damit Hell/Dunkel stimmt).
final class FillView: NSView {
    let color: NSColor
    init(color: NSColor) { self.color = color; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) { color.setFill(); dirtyRect.fill() }
}

class ClosureButton: NSButton {
    var handler: () -> Void
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        target = self
        action = #selector(fire)
        setButtonType(.momentaryPushIn)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}

final class ClosureSwitch: NSSwitch {
    let handler: (Bool) -> Void
    init(handler: @escaping (Bool) -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        target = self
        action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler(state == .on) }
}

private final class SnippetField: NSTextField {
    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        if bounds.width > 0, let cell {
            size.height = max(size.height, cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: bounds.width, height: .greatestFiniteMagnitude)).height)
        }
        return size
    }
}

final class ClosurePopUp: NSPopUpButton {
    let handler: (Int) -> Void
    var onSelectItem: ((NSMenuItem) -> Void)?
    init(handler: @escaping (Int) -> Void) {
        self.handler = handler
        super.init(frame: .zero, pullsDown: false)
        target = self
        action = #selector(fire)
        autoenablesItems = false
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() {
        if let item = selectedItem { onSelectItem?(item) }
        handler(selectedTag())
    }
}

/// Regler mit Rückruf (laufend während des Ziehens).
final class ClosureSlider: NSSlider {
    let handler: (Double) -> Void
    private(set) var isTracking = false
    init(value: Double, handler: @escaping (Double) -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        minValue = 0
        maxValue = 1
        doubleValue = value
        isContinuous = true
        target = self
        action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) {
        isTracking = true
        super.mouseDown(with: event)   // läuft bis zum Loslassen
        isTracking = false
        handler(doubleValue)
    }
    @objc private func fire() { handler(doubleValue) }
}

extension NSStackView {
    static func vertical(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = spacing
        // Mehrzeilige Texte nehmen die volle Breite des Stapels (sonst bleiben sie bei ihrer Startbreite).
        for v in views where v is WrappingLabel { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
        return s
    }
    static func horizontal(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = spacing
        return s
    }
}
