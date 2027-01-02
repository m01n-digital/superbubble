import Cocoa
import AVFoundation

/// Systemzugriffe des Einrichtungsassistenten und der Berechtigungen im Einstellungsfenster.
/// `live`: echte Abfragen. `inert`: tut nichts (jeder Testlauf; Prüfungen setzen eigene Zähler ein).
/// Gesperrte Fenster (`locked`) rufen keinen dieser Wege überhaupt auf.
struct SetupSystemActions {
    var requestMicrophone: (@escaping (Bool) -> Void) -> Void
    var requestAccessibility: () -> Void
    var openURL: (URL) -> Bool
    var revealApp: () -> Void
    var activateApp: () -> Void
    var orderFront: (NSWindow) -> Void

    static let live = SetupSystemActions(
        requestMicrophone: { done in AVCaptureDevice.requestAccess(for: .audio) { granted in done(granted) } },
        requestAccessibility: { PasteService.requestTrust() },
        openURL: { NSWorkspace.shared.open($0) },
        revealApp: { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) },
        activateApp: { NSApp.activate(ignoringOtherApps: true) },
        orderFront: { window in
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.orderFrontRegardless()
            window.makeKeyAndOrderFront(nil)
        })

    static let inert = SetupSystemActions(requestMicrophone: { _ in }, requestAccessibility: {}, openURL: { _ in false },
                                          revealApp: {}, activateApp: {}, orderFront: { _ in })

    /// „Datenschutz & Sicherheit → Bedienungshilfen“ (mehrere Adressen, in dieser Reihenfolge versucht).
    func openAccessibilitySettings() -> Bool {
        SettingsWindowController.accessibilitySettingsURLs.contains { s in URL(string: s).map { openURL($0) } ?? false }
    }

    func openMicrophoneSettings() -> Bool {
        URL(string: SettingsWindowController.microphoneSettingsURL).map { openURL($0) } ?? false
    }
}

/// Geführte, kompakte Einrichtung: Sprachmodell → Mikrofon → Bedienungshilfen → Fertig. Erledigte Schritte sind abgehakt und
/// werden übersprungen; erteilte Freigaben holen Superbubble sofort wieder nach vorn und springen zum nächsten offenen Schritt.
/// Abfragen laufen nur bei sichtbarem Fenster im offenen Schritt (Zero-Idle). `locked` (Testlauf): keine Systemdialoge,
/// keine Downloads, kein Finder, nichts wird verändert.
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    enum Step: Int, CaseIterable {
        case model, microphone, accessibility, done

        var title: String {
            switch self {
            case .model: return L10n.t("Sprachmodell")
            case .microphone: return L10n.t("Mikrofon")
            case .accessibility: return L10n.t("Bedienungshilfen")
            case .done: return L10n.t("Fertig")
            }
        }
        /// Dateiname-Teil der Fenstertest-PNGs.
        var slug: String {
            switch self {
            case .model: return "modell"
            case .microphone: return "mikrofon"
            case .accessibility: return "bedienungshilfen"
            case .done: return "fertig"
            }
        }
        /// Text in der Liste „Noch offen“.
        var missingText: String {
            switch self {
            case .model: return L10n.t("Sprachmodell laden")
            case .microphone: return L10n.t("Mikrofon erlauben")
            case .accessibility: return L10n.t("Bedienungshilfen freigeben")
            case .done: return ""
            }
        }
    }

    /// Feste Fenstergröße: hoch genug für den längsten Schritt (Bedienungshilfen nach dem Klick, mit Hinweis, auch Englisch).
    static let contentSize = NSSize(width: 560, height: 515)
    /// Abstand der Überschrift vom oberen Fensterrand (unter der transparenten Titelleiste).
    static let headerTopInset: CGFloat = 40

    enum AccessibilityNotice: Equatable {
        case none, promptRequested, settingsOpened, settingsFailed
        var text: String {
            switch self {
            case .none: return ""
            case .promptRequested: return L10n.t("macOS trägt Superbubble jetzt in die Liste ein. Dort den Schalter bei „Superbubble“ einschalten.")
            case .settingsOpened: return L10n.t("Systemeinstellungen geöffnet: „Superbubble“ einschalten. Superbubble geht danach von selbst weiter.")
            case .settingsFailed: return L10n.t("Die Systemeinstellungen ließen sich nicht öffnen. Bitte von Hand: Datenschutz & Sicherheit → Bedienungshilfen.")
            }
        }
    }

    // MARK: Schrittlogik (rein, ohne Fenster prüfbar)

    static func isSatisfied(_ step: Step, hasModel: Bool, microphone: AVAuthorizationStatus, trusted: Bool) -> Bool {
        switch step {
        case .model: return hasModel
        case .microphone: return microphone == .authorized
        case .accessibility: return trusted
        case .done: return true
        }
    }

    /// Noch offene Einrichtungsschritte (ohne „Fertig“). Leer = der Assistent hat nichts mehr zu tun.
    static func openSteps(hasModel: Bool, microphone: AVAuthorizationStatus, trusted: Bool) -> [Step] {
        Step.allCases.filter { $0 != .done && !isSatisfied($0, hasModel: hasModel, microphone: microphone, trusted: trusted) }
    }

    /// Erster offener, nicht übersprungener Schritt; sonst „Fertig“.
    static func firstOpenStep(hasModel: Bool, microphone: AVAuthorizationStatus, trusted: Bool, skipped: Set<Step> = []) -> Step {
        openSteps(hasModel: hasModel, microphone: microphone, trusted: trusted).first { !skipped.contains($0) } ?? .done
    }

    /// Nur bei sichtbarem Fenster im offenen Schritt: Bedienungshilfen immer, Mikrofon nur nach einer Ablehnung
    /// (vor der ersten Abfrage meldet sich macOS über den Rückruf).
    static func shouldPoll(step: Step, windowVisible: Bool, microphone: AVAuthorizationStatus) -> Bool {
        guard windowVisible else { return false }
        switch step {
        case .accessibility: return true
        case .microphone: return microphone == .denied || microphone == .restricted
        case .model, .done: return false
        }
    }

    // MARK: Abhängigkeiten

    private weak var host: SettingsHost?
    private let models: ModelStore
    let locked: Bool
    private let hasModel: () -> Bool
    private let microphoneStatus: () -> AVAuthorizationStatus
    private let accessibilityTrusted: () -> Bool
    private let engineAvailable: () -> Bool
    private let system: SetupSystemActions
    private let openSettings: (SettingsWindowController.Section?) -> Void

    /// Wie lange der grüne Haken nach einer Freigabe steht, bevor der nächste Schritt kommt.
    var advanceDelay: TimeInterval = 0.5
    /// Fenster-PNG: nie abfragen, nie verzögern, Bedienelemente wie im echten Fenster zeigen.
    var snapshotMode = false
    /// Nur Prüfungen: Abfrage-Timer auch im nie angezeigten Fenster starten.
    var pollingRequiresVisibleWindow = true
    /// Zählt Aktionen, die die Sperre abgefangen hat (Prüfungen).
    private(set) var blockedActions = 0
    private(set) var displayedStep: Step = .model
    private(set) var relocalizations = 0
    /// Schritt, dessen grüner Haken gerade kurz steht (nil = keiner).
    private(set) var grantedStep: Step?

    private var skipped: Set<Step> = []
    private var window: NSWindow?
    private var pollTimer: Timer?
    private var pendingAdvance: DispatchWorkItem?
    private var lastTrusted: Bool?
    private var axPromptRequested = false
    /// Hinweis unter den Bedienungshilfen-Knöpfen als Zustand (nicht als fertiger Text): wird bei jeder Anzeige und nach
    /// einem Sprachwechsel frisch übersetzt.
    private(set) var accessibilityNotice: AccessibilityNotice = .none
    private let header = NSStackView()
    private var isRefreshing = false

    private let indicator = SetupStepIndicator()
    private let bodyHost = NSView()
    private let footer = NSStackView()
    private var stepUpdater: (() -> Void)?

    init(host: SettingsHost, models: ModelStore, locked: Bool,
         hasModel: (() -> Bool)? = nil,
         microphoneStatus: @escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) },
         accessibilityTrusted: @escaping () -> Bool = { PasteService.isTrusted },
         engineAvailable: (() -> Bool)? = nil,
         system: SetupSystemActions = .live,
         openSettings: @escaping (SettingsWindowController.Section?) -> Void) {
        self.host = host
        self.models = models
        self.locked = locked
        self.hasModel = hasModel ?? { models.usablePath != nil }
        self.microphoneStatus = microphoneStatus
        self.accessibilityTrusted = accessibilityTrusted
        self.engineAvailable = engineAvailable ?? { [weak host] in host?.settingsSnapshot().engineAvailable ?? false }
        self.system = system
        self.openSettings = openSettings
        super.init()
    }

    var isVisible: Bool { window?.isVisible ?? false }
    var windowForTest: NSWindow? { window }
    var isPolling: Bool { pollTimer != nil }
    var hasPendingAdvance: Bool { pendingAdvance != nil }
    /// Nur Prüfungen: Lage von Kopf, Inhalt und Fuß im echten Fenster. `ok` = Kopf exakt `headerTopInset` unter dem oberen
    /// Rand, Fenstergröße unverändert, Inhalt endet vor dem Fuß, alles innerhalb von `contentView.bounds`.
    func layoutCheckForTest() -> (headerTop: CGFloat, ok: Bool, detail: String) {
        guard let win = window, let root = win.contentView else { return (0, false, "kein Fenster") }
        for _ in 0..<3 { root.layoutSubtreeIfNeeded() }
        let b = root.bounds
        func r(_ v: NSView) -> NSRect { v.convert(v.bounds, to: root) }
        let flipped = root.isFlipped
        let headerTop = flipped ? r(header).minY : b.maxY - r(header).maxY
        // tatsächlicher Inhalt des Schritts (nicht der Platzhalter-Rahmen)
        let content = bodyHost.subviews.first.map(r) ?? r(bodyHost)
        let footerR = r(footer)
        let gap = flipped ? footerR.minY - content.maxY : content.minY - footerR.maxY
        let inside = [r(header), r(indicator), content, footerR].allSatisfy { b.insetBy(dx: -0.5, dy: -0.5).contains($0) }
        let laterInside = footer.arrangedSubviews.compactMap { $0 as? NSButton }.allSatisfy { b.contains(r($0)) }
        let sizeOK = abs(b.height - OnboardingWindowController.contentSize.height) < 0.5 && abs(b.width - OnboardingWindowController.contentSize.width) < 0.5
        let ok = abs(headerTop - OnboardingWindowController.headerTopInset) < 0.5 && inside && laterInside && sizeOK && gap >= 13.5
        return (headerTop, ok, String(format: "Kopf %.1f pt, Lücke Inhalt→Fuß %.1f pt, Fenster %.0f×%.0f, innen %@", headerTop, gap, b.width, b.height, inside && laterInside ? "ja" : "nein"))
    }
    /// Nur Prüfungen: Zustände der Schritt-Anzeige (Sprachmodell, Mikrofon, Bedienungshilfen, Fertig).
    var indicatorStatesForTest: [SetupStepIndicator.ItemState] { indicator.items.map(\.state) }

    private var openSteps: [Step] {
        OnboardingWindowController.openSteps(hasModel: hasModel(), microphone: microphoneStatus(), trusted: accessibilityTrusted())
    }

    private var targetStep: Step {
        OnboardingWindowController.firstOpenStep(hasModel: hasModel(), microphone: microphoneStatus(), trusted: accessibilityTrusted(), skipped: skipped)
    }

    private func satisfied(_ step: Step) -> Bool {
        OnboardingWindowController.isSatisfied(step, hasModel: hasModel(), microphone: microphoneStatus(), trusted: accessibilityTrusted())
    }

    // MARK: Anzeigen

    /// Öffnet den Assistenten (oder holt ihn nach vorn). Ein neu geöffnetes Fenster beginnt beim ersten offenen Schritt,
    /// auch wenn vorher Schritte übersprungen wurden.
    func show() {
        let wasVisible = isVisible
        if !wasVisible { skipped.removeAll() }
        prepare(jump: !wasVisible)
        system.activateApp()
        if !wasVisible { window?.center() }
        if let w = window { system.orderFront(w) }
        updatePolling()
    }

    /// Aufbauen und auf den ersten offenen Schritt stellen, ohne das Fenster zu zeigen (auch für Prüfungen).
    func prepare(jump: Bool = true) {
        if window == nil { build() }
        if jump {
            cancelPendingAdvance()
            showStep(targetStep)
        }
        refresh()
    }

    /// Nur Fenster-PNGs/Prüfungen: aufbauen, direkt den aktuellen Zielschritt zeigen, nichts nach vorn holen.
    func prepareOffscreen() {
        prepare(jump: true)
        guard let win = window else { return }
        win.setContentSize(OnboardingWindowController.contentSize)
        for _ in 0..<3 { win.contentView?.layoutSubtreeIfNeeded() }
        refresh()
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        stopPolling()
        cancelPendingAdvance()
    }

    /// Anzeige an den echten Zustand anpassen. Ist der gezeigte Schritt gerade erledigt worden, steht kurz der grüne Haken,
    /// danach kommt automatisch der nächste offene Schritt.
    func refresh() {
        guard window != nil, !isRefreshing else { return }
        isRefreshing = true
        let trusted = accessibilityTrusted()
        let newlyTrusted = lastTrusted == false && trusted
        lastTrusted = trusted
        let target = targetStep
        if pendingAdvance == nil && target != displayedStep {
            let grantedNow = displayedStep != .done && satisfied(displayedStep)
            if grantedNow {
                // Freigabe kam von außen (Systemdialog, Systemeinstellungen): Superbubble wieder nach vorn holen.
                if displayedStep == .microphone || displayedStep == .accessibility { bringToFront() }
                if advanceDelay > 0 && !snapshotMode {
                    grantedStep = displayedStep
                    let work = DispatchWorkItem { [weak self] in
                        guard let self = self else { return }
                        self.pendingAdvance = nil
                        self.grantedStep = nil
                        self.showStep(self.targetStep)
                        self.refresh()
                    }
                    pendingAdvance = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + advanceDelay, execute: work)
                } else {
                    showStep(target)
                }
            } else {
                showStep(target)
            }
        }
        stepUpdater?()
        updateIndicator()
        isRefreshing = false
        if newlyTrusted { send(.accessibilityGranted) }   // Diktier-Taste mit den neuen Rechten neu setzen (genau einmal)
        updatePolling()
    }

    private func bringToFront() {
        guard let w = window, w.isVisible || !pollingRequiresVisibleWindow else { return }
        system.activateApp()
        system.orderFront(w)
    }

    private func cancelPendingAdvance() {
        pendingAdvance?.cancel()
        pendingAdvance = nil
        grantedStep = nil
    }

    // MARK: Abfragen (Zero-Idle)

    private func updatePolling() {
        let visible = !snapshotMode && (window.map { $0.isVisible || !pollingRequiresVisibleWindow } ?? false)
        let wanted = pendingAdvance == nil
            && OnboardingWindowController.shouldPoll(step: displayedStep, windowVisible: visible, microphone: microphoneStatus())
        if wanted && pollTimer == nil {
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
            t.tolerance = 0.1
            RunLoop.main.add(t, forMode: .common)
            pollTimer = t
        } else if !wanted {
            stopPolling()
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // MARK: Sprache

    /// Baut alles in der aktuellen Sprache neu auf; der gezeigte Schritt bleibt.
    func relocalize() {
        guard let win = window else { return }
        let keep = displayedStep
        buildContent(win)
        showStep(keep)
        relocalizations += 1
        refresh()
    }

    // MARK: Aktionen

    @discardableResult
    private func send(_ action: SettingsAction) -> Bool {
        if locked && !action.isReadOnly { blockedActions += 1; return false }
        host?.perform(action)
        return true
    }

    private func guardUnlocked() -> Bool {
        if locked { blockedActions += 1; return false }
        return true
    }

    private func loadRecommendedModel() {
        guard guardUnlocked() else { return }
        send(.downloadModel(models.recommendedModel))
        refresh()
    }

    private func chooseOtherModel() {
        guard guardUnlocked() else { return }
        openSettings(.model)
    }

    private func microphoneAction() {
        guard guardUnlocked() else { return }
        if microphoneStatus() == .notDetermined {
            system.requestMicrophone { [weak self] _ in
                DispatchQueue.main.async { self?.microphoneAnswered() }
            }
        } else {
            _ = system.openMicrophoneSettings()
        }
    }

    /// Rückruf der Mikrofon-Abfrage: Superbubble verliert dabei den Fokus, also sofort wieder nach vorn (auch bei Ablehnung).
    private func microphoneAnswered() {
        bringToFront()
        refresh()
    }

    private func accessibilityPrompt() {
        guard guardUnlocked() else { return }
        system.requestAccessibility()
        axPromptRequested = true
        accessibilityNotice = .promptRequested
        refresh()
    }

    private func accessibilityOpenSettings() {
        guard guardUnlocked() else { return }
        accessibilityNotice = system.openAccessibilitySettings() ? .settingsOpened : .settingsFailed
        refresh()
    }

    private func revealApp() {
        guard guardUnlocked() else { return }
        system.revealApp()
    }

    /// „Später“: diesen Schritt jetzt überspringen (bleibt offen und kommt beim nächsten Öffnen wieder).
    private func skipStep() {
        guard displayedStep != .done else { return }
        skipped.insert(displayedStep)
        cancelPendingAdvance()
        showStep(targetStep)
        refresh()
    }

    private func openSettingsFromDone() {
        guard guardUnlocked() else { return }
        close()
        openSettings(nil)
    }

    // MARK: Aufbau

    private func build() {
        let s = OnboardingWindowController.contentSize
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: s),
                           styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        win.titlebarAppearsTransparent = true
        win.collectionBehavior.insert(.moveToActiveSpace)
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.tabbingMode = .disallowed
        // Feste Größe: Inhalte dürfen das Fenster nie vergrößern oder den Kopf in die Titelleiste schieben.
        win.contentMinSize = s
        win.contentMaxSize = s
        window = win
        buildContent(win)
    }

    private func buildContent(_ win: NSWindow) {
        win.title = L10n.t("Superbubble · Einrichtung")
        let root = NSView()
        let appIcon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        appIcon.translatesAutoresizingMaskIntoConstraints = false
        appIcon.widthAnchor.constraint(equalToConstant: 46).isActive = true
        appIcon.heightAnchor.constraint(equalToConstant: 46).isActive = true
        let title = NSTextField(labelWithString: L10n.t("Superbubble einrichten"))
        title.font = .systemFont(ofSize: 19, weight: .bold)
        let sub = WrappingLabel(L10n.t("Drei kurze Schritte, dann diktierst du in jede App. Alles läuft lokal auf diesem Mac."), size: 12.5)
        let titles = NSStackView.vertical([title, sub], spacing: 2)
        header.setViews([appIcon, titles], in: .leading)
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12

        indicator.translatesAutoresizingMaskIntoConstraints = false
        bodyHost.translatesAutoresizingMaskIntoConstraints = false
        bodyHost.subviews.forEach { $0.removeFromSuperview() }
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 10
        footer.translatesAutoresizingMaskIntoConstraints = false

        header.removeFromSuperview()
        for v in [header, indicator, bodyHost, footer] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        win.contentView = root
        let inset: CGFloat = 28
        // Kopf fest oben verankert; der Schrittinhalt darf ihn nie nach oben drücken (wächst nur nach unten bis vor den Fuß).
        header.setContentCompressionResistancePriority(.required, for: .vertical)
        indicator.setContentCompressionResistancePriority(.required, for: .vertical)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: OnboardingWindowController.headerTopInset),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            indicator.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 20),
            indicator.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            indicator.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            indicator.heightAnchor.constraint(equalToConstant: SetupStepIndicator.height),
            bodyHost.topAnchor.constraint(equalTo: indicator.bottomAnchor, constant: 18),
            bodyHost.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            bodyHost.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            bodyHost.bottomAnchor.constraint(lessThanOrEqualTo: footer.topAnchor, constant: -14),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            footer.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            titles.widthAnchor.constraint(greaterThanOrEqualToConstant: 300)
        ])
    }

    private func updateIndicator() {
        let hm = hasModel(), mic = microphoneStatus(), tr = accessibilityTrusted()
        indicator.items = Step.allCases.map { step in
            let state: SetupStepIndicator.ItemState
            if step == .done {
                state = displayedStep == .done ? .current : .upcoming
            } else if OnboardingWindowController.isSatisfied(step, hasModel: hm, microphone: mic, trusted: tr) {
                state = .done
            } else if step == displayedStep {
                state = .current
            } else {
                state = skipped.contains(step) ? .skipped : .upcoming
            }
            return SetupStepIndicator.Item(number: step.rawValue + 1, title: step.title, state: state)
        }
    }

    /// Zeigt genau diesen Schritt (baut seinen Inhalt neu auf).
    private func showStep(_ step: Step) {
        displayedStep = step
        bodyHost.subviews.forEach { $0.removeFromSuperview() }
        footer.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let content: NSView
        switch step {
        case .model: (content, stepUpdater) = buildModelStep()
        case .microphone: (content, stepUpdater) = buildMicrophoneStep()
        case .accessibility: (content, stepUpdater) = buildAccessibilityStep()
        case .done: (content, stepUpdater) = buildDoneStep()
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        bodyHost.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: bodyHost.topAnchor),
            content.leadingAnchor.constraint(equalTo: bodyHost.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: bodyHost.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bodyHost.bottomAnchor)
        ])
        if step != .done {
            let later = ClosureButton(title: "", handler: { [weak self] in self?.skipStep() })
            later.isBordered = false
            later.attributedTitle = NSAttributedString(string: L10n.t("Später"), attributes: [
                .font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor.secondaryLabelColor])
            later.toolTip = L10n.t("Diesen Schritt jetzt überspringen. Er bleibt offen und lässt sich später nachholen.")
            footer.addArrangedSubview(later)
            footer.addArrangedSubview(spacer())
        }
        window?.contentView?.needsLayout = true
        updateIndicator()
    }

    // MARK: Bausteine

    private func spacer() -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.setContentHuggingPriority(.init(1), for: .horizontal)
        return v
    }

    private func primaryButton(_ title: String, _ action: @escaping () -> Void) -> ClosureButton {
        let b = ProminentButton(title: title, handler: action)
        b.keyEquivalent = "\r"
        b.isEnabled = !locked || snapshotMode
        return b
    }

    private func secondaryButton(_ title: String, _ action: @escaping () -> Void) -> ClosureButton {
        let b = ClosureButton(title: title, handler: action)
        b.bezelStyle = .rounded
        b.controlSize = .regular
        b.isEnabled = !locked || snapshotMode
        return b
    }

    /// Karte eines Schritts: farbige Symbolkachel, Titel, Erklärung und weitere Zeilen.
    private func stepCard(symbol: String, color: NSColor, title: String, text: String, extra: [NSView]) -> SettingsCard {
        let tile = SymbolTile(symbol: symbol, color: color, size: 38)
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        let textLabel = WrappingLabel(text, size: 12.5, color: .labelColor)
        let column = NSStackView.vertical([titleLabel, textLabel] + extra, spacing: 4)
        column.setCustomSpacing(10, after: textLabel)
        for v in extra { v.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true }
        // Feste Spalten statt horizontalem Stapel: der Text nimmt die volle Kartenbreite (sonst bricht er zu schmal um).
        let row = NSView()
        for v in [tile, column] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; row.addSubview(v) }
        NSLayoutConstraint.activate([
            tile.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            tile.topAnchor.constraint(equalTo: row.topAnchor),
            tile.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 14),
            column.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            column.topAnchor.constraint(equalTo: row.topAnchor),
            column.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ])
        return SettingsCard(rows: [PaddedView(row, insetX: 18, insetY: 16)])
    }

    private func statusRow() -> (NSStackView, NSImageView, NSTextField) {
        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [icon, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        return (row, icon, label)
    }

    private func setStatus(_ icon: NSImageView, _ label: NSTextField, symbol: String, color: NSColor, text: String) {
        icon.image = SettingsStyle.symbol(symbol, size: 13, weight: .semibold)
        icon.contentTintColor = color
        label.stringValue = text
        label.textColor = color == .secondaryLabelColor ? .secondaryLabelColor : color
    }

    private func body(_ views: [NSView]) -> NSStackView {
        let s = NSStackView.vertical(views, spacing: 14)
        for v in views where v is SettingsCard { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
        return s
    }

    // MARK: Schritt 1: Sprachmodell

    private func buildModelStep() -> (NSView, () -> Void) {
        let rec = models.recommendedModel
        let name = NSTextField(labelWithString: rec.displayName)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        let size = NSTextField(labelWithString: rec.sizeLabel)
        size.font = .systemFont(ofSize: 12)
        size.textColor = .secondaryLabelColor
        let badge = BadgeView(L10n.t("Empfohlen für diesen Mac"))
        let modelLine = NSStackView(views: [name, size, badge])
        modelLine.orientation = .horizontal
        modelLine.alignment = .centerY
        modelLine.spacing = 8
        let gb = Double(models.physicalMemoryBytes) / 1_073_741_824
        let desc = WrappingLabel(rec.shortDescription.prefix(1).uppercased() + rec.shortDescription.dropFirst() + ". "
                                 + L10n.f("Dieser Mac hat %.0f GB Arbeitsspeicher", gb) + ".", size: 11.5)
        let (status, statusIcon, statusLabel) = statusRow()
        let progress = NSProgressIndicator()
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 100
        progress.controlSize = .small
        progress.style = .bar
        progress.translatesAutoresizingMaskIntoConstraints = false
        let progressLabel = NSTextField(labelWithString: "")
        progressLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        progressLabel.textColor = .secondaryLabelColor
        let progressRow = NSStackView(views: [progress, progressLabel])
        progressRow.orientation = .horizontal
        progressRow.spacing = 10
        progress.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        let card = stepCard(symbol: "waveform", color: .systemBlue, title: L10n.t("Sprachmodell laden"),
                            text: L10n.t("Die Spracherkennung läuft auf diesem Mac. Superbubble lädt das gewählte Modell von huggingface.co und prüft die SHA-256-Prüfsumme."),
                            extra: [modelLine, desc, status, progressRow])
        let load = primaryButton(L10n.t("Empfohlenes Modell laden")) { [weak self] in self?.loadRecommendedModel() }
        let other = secondaryButton(L10n.t("Anderes Modell wählen …")) { [weak self] in self?.chooseOtherModel() }
        let cohere = secondaryButton("") { [weak self] in
            guard let self, self.guardUnlocked() else { return }
            self.send(self.models.isInstalled(.cohere) ? .selectModel(.cohere) : .downloadModel(.cohere))
            self.refresh()
        }
        let actions = NSStackView.vertical([NSStackView.horizontal([load, other], spacing: 10), cohere], spacing: 8)
        let problem = WrappingLabel("", size: 11.5, color: .systemOrange)
        let view = body([card, actions, problem])

        let update: () -> Void = { [weak self] in
            guard let self = self else { return }
            let m = self.models
            progressRow.isHidden = true
            load.title = L10n.t("Empfohlenes Modell laden")
            let busy = m.isDownloading || m.state == .verifying
            cohere.title = m.isInstalled(.cohere) ? L10n.t("Cohere Transcribe 2 auswählen")
                : L10n.f("%@ laden (%@) …", ModelStore.WhisperModel.cohere.displayName, ModelStore.WhisperModel.cohere.sizeLabel)
            cohere.isEnabled = (!self.locked || self.snapshotMode) && !busy
            cohere.isHidden = self.hasModel()
            let shown = self.hasModel() || busy ? m.selectedModel : rec
            name.stringValue = shown.displayName
            size.stringValue = shown.sizeLabel
            badge.isHidden = shown != rec
            desc.stringValue = shown.shortDescription.prefix(1).uppercased() + shown.shortDescription.dropFirst() + ". "
                + L10n.f("Dieser Mac hat %.0f GB Arbeitsspeicher", gb) + "."
            if self.hasModel() {
                self.setStatus(statusIcon, statusLabel, symbol: "checkmark.circle.fill", color: .systemGreen, text: L10n.t("Geladen und geprüft"))
                load.isHidden = true
            } else if case .downloading(let r, let t) = m.state {
                let pct = t > 0 ? Double(r) / Double(t) * 100 : 0
                self.setStatus(statusIcon, statusLabel, symbol: "arrow.down.circle.fill", color: .controlAccentColor,
                               text: L10n.f("%@ wird geladen …", m.selectedModel.displayName))
                progressRow.isHidden = false
                progress.doubleValue = pct
                progressLabel.stringValue = L10n.f("%.0f %% · %.0f / %.0f MB", pct, Double(r) / 1_048_576, Double(t) / 1_048_576)
            } else if m.state == .verifying {
                let vp = m.verifyProgress ?? (0, m.selectedModel.expectedSize)
                let pct = vp.total > 0 ? Double(vp.done) / Double(vp.total) * 100 : 0
                self.setStatus(statusIcon, statusLabel, symbol: "checkmark.shield", color: .controlAccentColor,
                               text: L10n.f("Prüfe SHA-256 (%@) …", m.selectedModel.sizeLabel))
                progressRow.isHidden = false
                progress.doubleValue = pct
                progressLabel.stringValue = L10n.f("Prüfsumme %.0f %% · %.0f / %.0f MB", pct, Double(vp.done) / 1_048_576, Double(vp.total) / 1_048_576)
            } else if case .failed(let why) = m.state {
                self.setStatus(statusIcon, statusLabel, symbol: "exclamationmark.triangle.fill", color: .systemOrange,
                               text: L10n.f("Fehler: %@", L10n.display(why)))
                load.title = L10n.t("Erneut versuchen")
            } else {
                self.setStatus(statusIcon, statusLabel, symbol: "circle.dashed", color: .secondaryLabelColor,
                               text: L10n.f("Noch nicht geladen (%@)", rec.sizeLabel))
            }
            if !self.hasModel() { load.isHidden = false }
            load.isEnabled = (!self.locked || self.snapshotMode) && !busy
            other.isEnabled = !self.locked || self.snapshotMode
            problem.stringValue = m.lastDownloadProblem.map { L10n.display($0) } ?? ""
            problem.isHidden = problem.stringValue.isEmpty
        }
        return (view, update)
    }

    // MARK: Schritt 2: Mikrofon

    private func buildMicrophoneStep() -> (NSView, () -> Void) {
        let (status, statusIcon, statusLabel) = statusRow()
        let card = stepCard(symbol: "mic.fill", color: .systemRed, title: L10n.t("Mikrofon erlauben"),
                            text: L10n.t("Superbubble nimmt nur auf, solange du diktierst: vom Start bis zum Ende eines Diktats. Die Aufnahme bleibt auf diesem Mac."),
                            extra: [status])
        let action = primaryButton(L10n.t("Mikrofon erlauben")) { [weak self] in self?.microphoneAction() }
        let hint = WrappingLabel("", size: 11.5)
        let view = body([card, action, hint])
        let update: () -> Void = { [weak self] in
            guard let self = self else { return }
            switch self.microphoneStatus() {
            case .authorized:
                self.setStatus(statusIcon, statusLabel, symbol: "checkmark.circle.fill", color: .systemGreen, text: L10n.t("Erteilt"))
                action.isHidden = true
                hint.stringValue = ""
            case .notDetermined:
                self.setStatus(statusIcon, statusLabel, symbol: "circle.dashed", color: .secondaryLabelColor, text: L10n.t("Noch nicht gefragt"))
                action.title = L10n.t("Mikrofon erlauben")
                action.isHidden = false
                hint.stringValue = L10n.t("macOS fragt einmal nach. Danach geht es hier automatisch weiter.")
            default:
                self.setStatus(statusIcon, statusLabel, symbol: "exclamationmark.triangle.fill", color: .systemOrange, text: L10n.t("Wurde abgelehnt"))
                action.title = L10n.t("Systemeinstellungen öffnen …")
                action.isHidden = false
                hint.stringValue = L10n.t("In Datenschutz & Sicherheit → Mikrofon den Schalter bei „Superbubble“ einschalten. Superbubble geht danach von selbst weiter.")
            }
            hint.isHidden = hint.stringValue.isEmpty
        }
        return (view, update)
    }

    // MARK: Schritt 3: Bedienungshilfen

    private func buildAccessibilityStep() -> (NSView, () -> Void) {
        let (status, statusIcon, statusLabel) = statusRow()
        let card = stepCard(symbol: "accessibility", color: .systemBlue, title: L10n.t("Bedienungshilfen freigeben"),
                            text: L10n.t("Damit die Diktier-Taste in jeder App funktioniert und der Text direkt an der Cursor-Position landet. Ohne Freigabe landet er nur in der Zwischenablage."),
                            extra: [status])
        let grant = primaryButton(L10n.t("Bedienungshilfen freigeben")) { [weak self] in self?.accessibilityPrompt() }
        let settings = secondaryButton(L10n.t("Systemeinstellungen öffnen …")) { [weak self] in self?.accessibilityOpenSettings() }
        let finder = secondaryButton(L10n.t("Superbubble im Finder zeigen")) { [weak self] in self?.revealApp() }
        let helpers = NSStackView.horizontal([settings, finder], spacing: 10)
        let notice = WrappingLabel("", size: 11.5, color: .labelColor)
        let drag = WrappingLabel(L10n.t("Fehlt Superbubble in der Liste? Die App aus dem Finder in die Liste ziehen."), size: 11.5)
        let actions = NSStackView.vertical([grant, helpers, notice, drag], spacing: 10)
        actions.setCustomSpacing(12, after: grant)
        let view = body([card, actions])
        let update: () -> Void = { [weak self] in
            guard let self = self else { return }
            if self.accessibilityTrusted() {
                self.setStatus(statusIcon, statusLabel, symbol: "checkmark.circle.fill", color: .systemGreen, text: L10n.t("Erteilt"))
                grant.isEnabled = false
            } else {
                self.setStatus(statusIcon, statusLabel, symbol: self.axPromptRequested ? "hourglass" : "circle.dashed", color: .secondaryLabelColor,
                               text: self.axPromptRequested ? L10n.t("Wartet auf die Freigabe in den Systemeinstellungen …") : L10n.t("Noch nicht freigegeben"))
                grant.isEnabled = !self.locked || self.snapshotMode
            }
            let noticeText = self.accessibilityNotice.text   // bei jeder Anzeige frisch in der aktuellen Sprache
            notice.stringValue = noticeText
            notice.isHidden = noticeText.isEmpty
        }
        return (view, update)
    }

    // MARK: Abschluss

    private func buildDoneStep() -> (NSView, () -> Void) {
        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 64).isActive = true
        let title = NSTextField(labelWithString: "")
        title.font = .systemFont(ofSize: 19, weight: .semibold)
        title.alignment = .center
        let text = WrappingLabel("", size: 13, color: .labelColor)
        text.alignment = .center
        let sub = WrappingLabel("", size: 11.5)
        sub.alignment = .center
        let stack = NSStackView(views: [icon, title, text, sub])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(14, after: icon)
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 30, bottom: 22, right: 30)
        for v in [text, sub] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -60).isActive = true }
        let card = SettingsCard(rows: [stack])
        let view = body([card])

        let settings = secondaryButton(L10n.t("Einstellungen öffnen …")) { [weak self] in self?.openSettingsFromDone() }
        let done = primaryButton(L10n.t("Fertig")) { [weak self] in self?.close() }
        done.isEnabled = true
        footer.addArrangedSubview(spacer())
        footer.addArrangedSubview(settings)
        footer.addArrangedSubview(done)

        let update: () -> Void = { [weak self] in
            guard let self = self else { return }
            var open = self.openSteps.map(\.missingText)
            if !self.engineAvailable() { open.append(L10n.t("Sprach-Engine fehlt (Entwicklungsbuild ohne whisper-server)")) }
            let settings = self.host?.settingsSnapshot()
            let key = settings?.hotkeyLabel ?? HotkeyMonitor.Key.rightCommand.label
            if open.isEmpty {
                icon.image = SettingsStyle.symbol("checkmark.circle.fill", size: 54, weight: .regular)
                icon.contentTintColor = .systemGreen
                title.stringValue = L10n.t("Alles bereit zum Diktieren")
                switch settings?.mode ?? .automatic {
                case .automatic:
                    text.stringValue = L10n.f("Drücke %@ in einer beliebigen App: kurz tippen startet und beendet das Diktat, gedrückt halten diktiert, solange du hältst.", key)
                case .holdOnly:
                    text.stringValue = L10n.f("Halte %@ zum Diktieren gedrückt. Lass die Taste zum Beenden los.", key)
                case .toggleOnly:
                    text.stringValue = L10n.f("Drücke %@ zum Starten des Diktats und erneut zum Beenden.", key)
                }
                sub.stringValue = L10n.t("Esc bricht ab. Der Text landet an der Cursor-Position.")
            } else {
                icon.image = SettingsStyle.symbol("exclamationmark.circle.fill", size: 54, weight: .regular)
                icon.contentTintColor = .systemOrange
                title.stringValue = L10n.t("Fast fertig")
                text.stringValue = L10n.f("Noch offen: %@.", open.joined(separator: " · "))
                sub.stringValue = L10n.t("Über „Einrichtung abschließen …“ in der Menüleiste geht es jederzeit weiter.")
            }
        }
        return (view, update)
    }
}

// MARK: Hauptknopf

/// Klarer blauer Hauptknopf (Akzentfarbe, weiße Schrift), selbst gezeichnet: bleibt auch im Fenster-PNG und in einem gerade
/// nicht aktiven Fenster eindeutig als Hauptaktion erkennbar. Return löst ihn aus, wenn `keyEquivalent` gesetzt ist.
final class ProminentButton: ClosureButton {
    var large = true { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    override init(title: String, handler: @escaping () -> Void) {
        super.init(title: title, handler: handler)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .default
    }
    required init?(coder: NSCoder) { fatalError() }

    private var labelFont: NSFont { .systemFont(ofSize: large ? 13.5 : 12, weight: .semibold) }
    override var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize {
        let w = (title as NSString).size(withAttributes: [.font: labelFont]).width
        return NSSize(width: ceil(w) + (large ? 36 : 24), height: large ? 32 : 24)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: large ? 8 : 6, yRadius: large ? 8 : 6)
        var fill = NSColor.controlAccentColor
        if isHighlighted { fill = fill.blended(withFraction: 0.18, of: .black) ?? fill }
        (isEnabled ? fill : fill.withAlphaComponent(0.35)).setFill()
        path.fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.8)]
        let s = NSAttributedString(string: title, attributes: attrs)
        let sz = s.size()
        s.draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2))
    }
}

// MARK: Schritt-Anzeige

/// Schritt-Anzeige oben im Assistenten: nummerierte Kreise mit Verbindungslinien, erledigte Schritte mit grünem Haken.
/// Alles in draw(_:) mit dynamischen Systemfarben (Hell/Dunkel stimmt auch im Fenstertest).
final class SetupStepIndicator: NSView {
    enum ItemState { case done, current, upcoming, skipped }
    struct Item: Equatable {
        let number: Int
        let title: String
        let state: ItemState
    }
    static let height: CGFloat = 46
    var items: [Item] = [] { didSet { if items != oldValue { needsDisplay = true; updateAccessibility() } } }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: SetupStepIndicator.height) }

    private func updateAccessibility() {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(items.map { "\($0.number). \($0.title)" + ($0.state == .done ? " ✓" : "") }.joined(separator: ", "))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !items.isEmpty else { return }
        let d: CGFloat = 22
        let slot = bounds.width / CGFloat(items.count)
        let centers = items.indices.map { CGFloat($0) * slot + slot / 2 }
        // Verbindungslinien
        for i in 0..<(items.count - 1) {
            let from = centers[i] + d / 2 + 6, to = centers[i + 1] - d / 2 - 6
            (items[i].state == .done ? NSColor.systemGreen.withAlphaComponent(0.6) : NSColor.separatorColor).setFill()
            NSRect(x: from, y: d / 2 - 1, width: max(0, to - from), height: 2).fill()
        }
        for (i, item) in items.enumerated() {
            let circle = NSRect(x: centers[i] - d / 2, y: 0, width: d, height: d)
            let path = NSBezierPath(ovalIn: circle.insetBy(dx: 0.75, dy: 0.75))
            var glyphColor = NSColor.white
            switch item.state {
            case .done: NSColor.systemGreen.setFill(); path.fill()
            case .current: NSColor.controlAccentColor.setFill(); path.fill()
            case .upcoming:
                path.lineWidth = 1.5; NSColor.tertiaryLabelColor.setStroke(); path.stroke(); glyphColor = .secondaryLabelColor
            case .skipped:
                path.lineWidth = 1.5; NSColor.systemOrange.setStroke(); path.stroke(); glyphColor = .systemOrange
            }
            if item.state == .done, let img = SettingsStyle.symbol("checkmark", size: 11, weight: .bold) {
                let tinted = NSImage(size: img.size, flipped: false) { r in
                    img.draw(in: r); NSColor.white.set(); r.fill(using: .sourceAtop); return true
                }
                let sz = img.size
                tinted.draw(in: NSRect(x: circle.midX - sz.width / 2, y: circle.midY - sz.height / 2, width: sz.width, height: sz.height),
                            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                let num = NSAttributedString(string: "\(item.number)", attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .bold), .foregroundColor: glyphColor])
                let sz = num.size()
                num.draw(at: NSPoint(x: circle.midX - sz.width / 2, y: circle.midY - sz.height / 2))
            }
            let label = NSAttributedString(string: item.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: item.state == .current ? .semibold : .regular),
                .foregroundColor: item.state == .current ? NSColor.labelColor : NSColor.secondaryLabelColor])
            let lsz = label.size()
            label.draw(at: NSPoint(x: centers[i] - min(lsz.width, slot - 4) / 2, y: d + 6))
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
