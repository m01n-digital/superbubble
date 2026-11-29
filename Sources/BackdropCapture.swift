import Foundation
import AppKit
import Metal
import CoreMedia
import CoreVideo
import ScreenCaptureKit

/// LAB Götterspeise: Schleuse zwischen Aufnahme und Renderer. EIN Lock ordnet Stream-Identität, Sitzungs-Generation,
/// Freigabe der Geometrie und das Veröffentlichen der Hintergrund-Textur: Ein Frame wird nur veröffentlicht, wenn er im
/// selben geschützten Abschnitt noch zur aktuellen Generation gehört. `end()` erhöht die Generation und leert den
/// Hintergrund im selben Abschnitt. Danach kann kein Abschluss-Handler, kein verspäteter Sample-Callback und kein alter
/// Stream mehr etwas in den Renderer schreiben.
final class BackdropGate {
    private let lock = NSLock()
    private let publishTo: (RenderBackdrop?) -> Void
    /// B2: Ring-Slot atomar vom Schreiben ins Veröffentlichen übergeben (Renderer: `commitBackdropWrite`). Feste Lock-Reihenfolge
    /// immer `gate.lock` -> `renderer.backdropLock`; der Renderer nimmt nie `gate.lock`.
    private let commitTo: ((RenderBackdrop, BackdropLease) -> Void)?
    private var generation = 0
    /// B4: Geometrie-Epoche. +1 bei jeder Vorbereitung, jedem Zurückziehen (Umstellung beginnt) und jeder Freigabe der neuen
    /// Lage. Ein GPU-Abschluss veröffentlicht nur, wenn Sitzung UND Geometrie-Epoche seines Tickets noch gelten.
    private var geoGen = 0
    private var active: ObjectIdentifier?
    private var accepting = false
    private var acceptAfter: UInt64 = 0
    private var uv: (origin: CGPoint, size: CGSize) = (.zero, CGSize(width: 1, height: 1))
    private(set) var published = 0
    private(set) var rejected = 0

    init(publish: @escaping (RenderBackdrop?) -> Void, commit: ((RenderBackdrop, BackdropLease) -> Void)? = nil) {
        publishTo = publish
        commitTo = commit
    }

    /// Neue Sitzung vorbereiten (vor dem asynchronen Aufbau): alte Frames ab sofort ungültig, Hintergrund leer.
    func prepare() -> Int {
        lock.lock(); defer { lock.unlock() }
        generation += 1; geoGen += 1; active = nil; accepting = false
        publishTo(nil)
        return generation
    }
    /// Stream dieser Sitzung festlegen. false = inzwischen gestoppt oder neu gestartet (nichts übernommen).
    func activate(stream id: ObjectIdentifier, expectedGen: Int, uvOrigin: CGPoint, uvSize: CGSize) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard generation == expectedGen else { return false }
        active = id; accepting = true; acceptAfter = 0; uv = (uvOrigin, uvSize)
        return true
    }
    /// Sitzung beenden: Generation +1, kein Stream mehr gültig, Hintergrund leer (ein geschützter Abschnitt).
    func end() {
        lock.lock(); defer { lock.unlock() }
        generation += 1; active = nil; accepting = false
        publishTo(nil)
    }
    func isCurrent(_ gen: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return generation == gen }
    func isActive(stream id: ObjectIdentifier) -> Bool { lock.lock(); defer { lock.unlock() }; return active == id }

    typealias Ticket = (gen: Int, geoGen: Int, uvOrigin: CGPoint, uvSize: CGSize)

    /// Sample-Callback: gehört der Frame zum aktiven Stream, ist die Geometrie freigegeben und ist er nicht älter als die
    /// letzte Umstellung? Liefert Generation, Geometrie-Epoche und UV-Lage genau dieser Freigabe. Nach einer Umstellung
    /// (`acceptAfter > 0`) wird ein Frame ohne Anzeigezeit abgewiesen: sein Alter ist nicht belegbar.
    func ticket(stream id: ObjectIdentifier, displayTime: UInt64?) -> Ticket? {
        lock.lock(); defer { lock.unlock() }
        guard active == id, accepting else { rejected += 1; return nil }
        if acceptAfter > 0 {
            guard let t = displayTime, t >= acceptAfter else { rejected += 1; return nil }
        }
        return (generation, geoGen, uv.origin, uv.size)
    }

    /// Umstellung (Lage/Größe) beginnt: keine Frames mehr annehmen und den Hintergrund sofort zurückziehen, damit kein Bild
    /// der alten Lage an der neuen Position erscheint. Die Generation bleibt (gleicher Stream).
    func suspend() {
        lock.lock(); defer { lock.unlock() }
        accepting = false
        geoGen += 1
        publishTo(nil)
    }
    /// Umstellung erfolgreich: neue UV-Lage gilt für Frames, die nach `now` angezeigt wurden.
    func resume(expectedGen: Int, uvOrigin: CGPoint, uvSize: CGSize, now: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard generation == expectedGen, active != nil else { return false }
        uv = (uvOrigin, uvSize); acceptAfter = max(1, now); accepting = true
        geoGen += 1
        return true
    }

    /// Atomar prüfen und veröffentlichen: nur wenn Sitzung UND Geometrie-Epoche noch stimmen und Frames angenommen werden.
    /// Trägt der Hintergrund einen Ring-Slot, wird er im selben geschützten Abschnitt vom Schreiben ins Veröffentlichen
    /// übergeben (`commit`): zwischen Schreib-Ende und Veröffentlichung gibt es kein Fenster. false = verworfen; dann gibt
    /// der Aufrufer den Slot mit `finishBackdropWrite` frei.
    @discardableResult
    func publish(expectedGen: Int, expectedGeoGen: Int, _ make: () -> RenderBackdrop) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard generation == expectedGen, geoGen == expectedGeoGen, accepting else { rejected += 1; return false }
        let b = make()
        if let lease = b.lease, let commit = commitTo { commit(b, lease) } else { publishTo(b) }
        published += 1
        return true
    }
    func publish(ticket t: Ticket, _ make: () -> RenderBackdrop) -> Bool {
        publish(expectedGen: t.gen, expectedGeoGen: t.geoGen, make)
    }
    /// Prüfungen/Diagnose: aktuelle Geometrie-Epoche.
    var geometryEpoch: Int { lock.lock(); defer { lock.unlock() }; return geoGen }
}

/// LAB Götterspeise: echter Live-Hintergrund hinter dem Overlay-Panel per ScreenCaptureKit (für die Lichtbrechung).
///
/// Datenschutz & Zero-Idle (unverrückbar):
///   - Der Status wird rein lesend geprüft. Testläufe fragen weder den Status noch freigegebene Bildschirminhalte ab.
///   - Die Rechte-Anfrage kommt ausschließlich auf einen bewussten Klick in den Einstellungen (`requestAccess`).
///   - Genau ein `SCStream`, nur solange Effekt an, Recht erteilt UND Figur nicht verborgen. Ausschnitt = sichtbarer Inhalt
///     des Panels, eigene Fenster (Panel, Ziel-Marke) ausgeschlossen (keine Selbst-Spiegelung), ohne Mauszeiger.
///   - Beim Abtauchen/Verbergen, Ausschalten, Stream-Fehler oder Freigeben: Stream sofort gestoppt, alle Aufnahme-Texturen frei.
final class BackdropCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    static let screenCaptureSettingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    static let screenCaptureSettingsURLs = [
        screenCaptureSettingsURL,
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture",
        "x-apple.systempreferences:com.apple.preference.security"
    ]
    static let ringSize = 3

    /// Ehrlicher Live-Status der Aufnahme (für das Einstellungsfenster). Wechsel werden auf dem Hauptthread gemeldet, nie je Frame.
    enum LiveState: Equatable {
        case idle                         // gestoppt bzw. Figur verborgen
        case starting                     // Stream wird gestartet, noch kein Frame geliefert
        case live(fps: Int, retina: Bool) // mindestens ein Frame veröffentlicht: echte Live-Pixel
        case failed(String)               // Start/Umstellung/Stream fehlgeschlagen (z. B. Freigabe im laufenden Prozess noch nicht aktiv)

        var diagnosticName: String {
            switch self {
            case .idle: return "idle"
            case .starting: return "starting"
            case .live(let f, let r): return "live \(f) Hz\(r ? " retina" : "")"
            case .failed(let m): return "failed: \(m)"
            }
        }
    }

    struct Stats {
        var startAttempts = 0      // Starts, die SCShareableContent abgefragt hätten bzw. haben
        var streamsStarted = 0
        var streamsStopped = 0
        var reconfigurations = 0   // Umstellungen von Lage/Größe/Bildrate (updateConfiguration)
        var filterUpdates = 0      // neue Ausschlussliste eigener Fenster (updateContentFilter)
        var failedUpdates = 0
        var framesReceived = 0
        var framesDelivered = 0
        var framesSkippedBusy = 0  // kein freier Ring-Slot (alle gelesen/veröffentlicht): Frame ausgelassen
        var lastError: String?
    }

    /// Ausschnitt der Aufnahme: Bildschirm, Quellrechteck (Punkte, bildschirm-lokal, Ursprung oben links), Lage der Textur im Panel.
    struct Request: Equatable {
        var displayID: CGDirectDisplayID
        var sourceRect: CGRect
        var uvOrigin: CGPoint
        var uvSize: CGSize
        var fps: Int
        var excluded: [CGWindowID]
        /// Pixel je Punkt der Aufnahme (Retina = 2). Nur auf dem starken Mac läuft die Götterspeise: dort volle Retina-Schärfe.
        var scale: CGFloat = 1
    }

    /// Reine Entscheidung: soll gerade aufgenommen werden? (prüfbar ohne Bildschirm)
    static func shouldCapture(enabled: Bool, permissionGranted: Bool, presence: OverlayController.Presence, testRun: Bool) -> Bool {
        !testRun && enabled && permissionGranted && presence != .hidden
    }

    /// Quellrechteck für einen Panel-Inhalt (globale Koordinaten, y nach oben) auf einem Bildschirm: bildschirm-lokal mit
    /// Ursprung oben links, an die Bildschirmgrenzen geklemmt und auf ganze Punkte nach außen gerundet. Die UV-Lage wird aus
    /// GENAU diesem gerundeten Rechteck berechnet (Anteil am Panel, darf minimal über 0…1 hinausragen), damit Aufnahme und
    /// Brechung auch an Halbpunkt-Kanten (Notch 38,5 pt auf Retina) pixelgenau zusammenpassen. nil = kein Überlapp.
    static func sourceRect(contentFrame c: NSRect, screenFrame s: NSRect) -> (rect: CGRect, uvOrigin: CGPoint, uvSize: CGSize)? {
        let vis = c.intersection(s)
        guard !vis.isNull, vis.width >= 2, vis.height >= 2, c.width > 0, c.height > 0 else { return nil }
        // Bildschirm-lokal, oben links; nach außen auf ganze Punkte, innerhalb des Bildschirms.
        let x0 = max(0, floor(vis.minX - s.minX)), x1 = min(s.width, ceil(vis.maxX - s.minX))
        let y0 = max(0, floor(s.maxY - vis.maxY)), y1 = min(s.height, ceil(s.maxY - vis.minY))
        let rect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        // Dasselbe Rechteck global (y nach oben) und als Anteil am Panel (y nach unten).
        let gMinX = s.minX + x0, gMaxY = s.maxY - y0
        let origin = CGPoint(x: (gMinX - c.minX) / c.width, y: (c.maxY - gMaxY) / c.height)
        return (rect, origin, CGSize(width: rect.width / c.width, height: rect.height / c.height))
    }

    /// Rein lesende Rechte-Prüfung (löst nie einen Dialog aus). Testläufe fragen nicht einmal das ab.
    static func permissionGranted(testRun: Bool) -> Bool { testRun ? false : CGPreflightScreenCaptureAccess() }

    /// Nur auf ausdrücklichen Klick in den Einstellungen (nie im Testlauf): Systemabfrage für die Bildschirmaufnahme.
    static func requestAccess(testRun: Bool, query: (@escaping (Bool) -> Void) -> Void = { done in
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
            done(content != nil && error == nil)
        }
    }, completion: @escaping (Bool) -> Void) {
        func finish(_ granted: Bool) {
            if Thread.isMainThread { completion(granted) }
            else { DispatchQueue.main.async { completion(granted) } }
        }
        guard !testRun else { finish(false); return }
        query(finish)
    }

    private let renderer: BubbleRenderer
    private let testRun: Bool
    private let permission: () -> Bool
    /// Prüfungen: Starts/Umstellungen nur nachstellen, nie ScreenCaptureKit aufrufen.
    private let dryRun: Bool
    private let fpsProvider: () -> Int
    private(set) var stats = Stats()
    let gate: BackdropGate
    /// Hauptthread: Zustandswechsel der Aufnahme (nur bei echtem Wechsel, nie je Frame).
    var onLiveStateChanged: ((LiveState) -> Void)?
    private(set) var liveState: LiveState = .idle
    /// B4: Eine Geometrie-Umstellung hat das Tor geschlossen und wartet auf ihre (oder eine folgende) erfolgreiche Bestätigung.
    private(set) var geometrySuspended = false
    /// Hauptthread: Anzeigezeit (`mach_absolute_time`-Takt) des zuletzt veröffentlichten Frames dieser Sitzung, 0 = noch keiner.
    /// Frische-Signal für den Space-Duck (Frame von nach dem Schreibtischwechsel?); kein Neustart, kein Eingriff ins Tor.
    private(set) var lastDeliveredDisplayTime: UInt64 = 0

    // Hauptthread
    private var stream: SCStream?
    /// Bestätigter Ausschnitt (Stream läuft damit) bzw. angefragter, noch nicht bestätigter Ausschnitt.
    private(set) var current: Request?
    private(set) var pendingRequest: Request?
    private var sessionGen = 0
    private var dryActive = false
    /// Prüfungen: Ergebnis der nachgestellten Umstellung (nil = Erfolg).
    var dryRunConfigError: Error?
    /// Prüfungen (nur mit dryRun): hält den nachgestellten Filterabruf (Start und Filter-Nachzug) zurück, bis die Prüfung
    /// den übergebenen Block ausführt – bildet das asynchrone Zeitfenster von SCShareableContent nach, auch in beliebiger
    /// Reihenfolge. nil = sofort wie bisher.
    var dryRunFetchDeferral: ((@escaping () -> Void) -> Void)?
    /// Ausschlussliste, mit der der Stream zuletzt gestartet bzw. dessen Filter zuletzt gesetzt wurde (Diagnose/Prüfung).
    private(set) var streamFilterExcluded: [CGWindowID] = []

    // Aufnahme-Queue
    private let outputQueue = DispatchQueue(label: "com.m01n.superbubble.backdrop", qos: .userInteractive)
    // Überlebt bei Bedarf die Capture-Instanz. Auch der letzte Blit und deinit arbeiten
    // mit demselben Zustand, ausschließlich auf outputQueue.
    private final class OutputResources {
        var textureCache: CVMetalTextureCache?
        var ring: [(texture: MTLTexture, lease: BackdropLease)] = []
        var framesInFlight = 0
        var pendingTeardown = false

        func teardownOnOutputQueue() {
            pendingTeardown = framesInFlight > 0
            guard !pendingTeardown else { return }
            ring.removeAll()
            if let cache = textureCache { CVMetalTextureCacheFlush(cache, 0) }
            textureCache = nil
        }
    }

    private final class CVTextureHold {
        var texture: CVMetalTexture?
        var cache: CVMetalTextureCache?
        init(_ texture: CVMetalTexture, _ cache: CVMetalTextureCache) {
            self.texture = texture
            self.cache = cache
        }
    }

    private let resources = OutputResources()
    private var blitQueue: MTLCommandQueue?

    init(renderer: BubbleRenderer, testRun: Bool, permission: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
         fps: @escaping () -> Int = { MacCapability.current().recommendedCaptureFPS }, dryRun: Bool = false) {
        self.renderer = renderer
        self.testRun = testRun
        self.permission = permission
        self.fpsProvider = fps
        self.dryRun = dryRun
        gate = BackdropGate(publish: { [weak renderer] b in renderer?.backdrop = b },
                            commit: { [weak renderer] b, lease in renderer?.commitBackdropWrite(lease, backdrop: b) })
        super.init()
    }

    deinit {
        // Freigeben ohne Hauptthread-Annahmen: Tor schließen (kein Frame mehr), Stream anhalten, Ressourcen weg.
        gate.end()
        if let s = stream {
            try? s.removeStreamOutput(self, type: .screen)
            s.stopCapture { _ in }
        }
        outputQueue.async { [resources] in resources.teardownOnOutputQueue() }
    }

    var isRunning: Bool { stream != nil || pendingRequest != nil || dryActive }
    /// Ein Stream existiert (Probelauf: nachgestellt aktiv). Während des asynchronen Start-Abrufs noch nicht.
    private var hasStream: Bool { dryRun ? dryActive : stream != nil }

    /// Hauptthread: Zustand nachziehen (Effekt an/aus, Sichtbarkeit, Panel-Lage, Bildrate, eigene Fenster).
    func update(enabled: Bool, overlay: OverlayController?) {
        guard !testRun, let ov = overlay, enabled, ov.presence != .hidden else { stop(); return }
        guard BackdropCapture.shouldCapture(enabled: enabled, permissionGranted: permission(), presence: ov.presence, testRun: testRun),
              let screen = ov.panelScreen, let display = OverlayController.displayID(of: screen),
              let src = BackdropCapture.sourceRect(contentFrame: ov.contentFrame, screenFrame: screen.frame) else { stop(); return }
        let req = Request(displayID: display, sourceRect: src.rect, uvOrigin: src.uvOrigin, uvSize: src.uvSize,
                          fps: max(10, min(120, fpsProvider())), excluded: ov.ownWindowIDs,
                          scale: min(2, max(1, screen.backingScaleFactor)))
        apply(req)
    }

    /// Hauptthread: gewünschten Ausschnitt anwenden (öffentlich für Prüfungen mit nachgestelltem Ausschnitt).
    func apply(_ req: Request) {
        let target = pendingRequest ?? current
        if let t = target, t == req, isRunning { return }
        // Ohne Stream (auch während des ausstehenden Start-Abrufs) gibt es nichts umzustellen: mit der neuesten Anforderung
        // sauber neu starten, sonst verwürfe der Start-Rückruf seine überholte Anforderung und nichts liefe an.
        guard let base = target, hasStream, base.displayID == req.displayID else { start(req); return }
        // Filter nötig, wenn die Ausschlussliste vom Ziel ODER vom am Stream bestätigten Stand abweicht (ein noch offener
        // Filter-Nachzug zählt nicht als bestätigt). Nur ohne Filter-Unterschied darf `reconfigure` bestätigen (B4 unverändert).
        let filterNeeded = base.excluded != req.excluded || current?.excluded != req.excluded
        guard filterNeeded else { reconfigure(req, from: base); return }
        // Reiner Filter-Nachzug nur bei bestätigtem Stand ohne offene Geometrie-Umstellung, wenn sich bestätigter Stand und
        // Ziel ausschließlich in den eigenen Fenstern unterscheiden. Sonst sauber neu aufbauen: der neue Stream trägt dann
        // sicher die neueste Geometrie UND die neueste Ausschlussliste (keine Selbstaufnahme der Götterspeise).
        if let confirmed = current, !geometrySuspended,
           BackdropCapture.differsOnlyInExcluded(confirmed, req), BackdropCapture.differsOnlyInExcluded(base, req) {
            updateFilter(req)
        } else {
            start(req)
        }
    }

    /// Gleich bis auf die Ausschlussliste eigener Fenster?
    static func differsOnlyInExcluded(_ a: Request, _ b: Request) -> Bool {
        var x = a
        x.excluded = b.excluded
        return x == b
    }

    static func configuration(_ r: Request) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.sourceRect = r.sourceRect
        // Volle Retina-Auflösung (Götterspeise nur auf dem starken Mac): gestochen scharfe Pixel für die 3D-Brechung.
        let scale = min(2, max(1, r.scale.isFinite ? r.scale : 1))
        c.width = max(2, Int((r.sourceRect.width * scale).rounded()))
        c.height = max(2, Int((r.sourceRect.height * scale).rounded()))
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.sRGB
        c.showsCursor = false
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(r.fps))
        c.queueDepth = 4
        return c
    }

    // MARK: Start, Umstellung, Stopp (Hauptthread)

    private func setLiveState(_ st: LiveState) {
        guard st != liveState else { return }
        liveState = st
        onLiveStateChanged?(st)
    }

    /// Fehler: Ursache merken, vollständig stoppen, Status „fehlgeschlagen“.
    private func fail(_ message: String) {
        stats.lastError = message
        stop()
        setLiveState(.failed(message))
    }

    /// Hauptthread: ein Frame dieser Sitzung wurde veröffentlicht -> Status „live“ (nur beim Wechsel gemeldet).
    /// `displayTime` nil = undatierter Frame: wird gezeigt, schreibt die Frische-Marke aber nicht fort (Alter nicht belegbar).
    func frameDelivered(gen: Int, displayTime: UInt64? = nil) {
        stats.framesDelivered += 1
        guard gate.isCurrent(gen), let r = current ?? pendingRequest else { return }
        if let t = displayTime { lastDeliveredDisplayTime = max(lastDeliveredDisplayTime, t) }
        setLiveState(.live(fps: r.fps, retina: r.scale >= 2))
    }

    private func start(_ req: Request) {
        stop()
        setLiveState(.starting)
        stats.startAttempts += 1
        let gen = gate.prepare()
        sessionGen = gen
        pendingRequest = req
        fetchFilter(req) { [weak self] filter, error in
            guard let self = self, self.gate.isCurrent(gen), self.pendingRequest == req else { return }
            if self.dryRun {
                // Nachgestellter Start: Sitzung aktiv (eigene Identität als Stream-Ersatz).
                _ = self.gate.activate(stream: ObjectIdentifier(self), expectedGen: gen, uvOrigin: req.uvOrigin, uvSize: req.uvSize)
                self.dryActive = true
                self.streamFilterExcluded = req.excluded
                self.current = req
                self.pendingRequest = nil
                return
            }
            guard let filter = filter else {
                self.fail(error.map { "\($0)" } ?? "Bildschirm nicht gefunden")
                return
            }
            let s = SCStream(filter: filter, configuration: BackdropCapture.configuration(req), delegate: self)
            do {
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.outputQueue)
            } catch {
                self.fail("\(error)")
                return
            }
            guard self.gate.activate(stream: ObjectIdentifier(s), expectedGen: gen, uvOrigin: req.uvOrigin, uvSize: req.uvSize) else { return }
            self.stream = s
            self.streamFilterExcluded = req.excluded
            self.stats.streamsStarted += 1
            s.startCapture { [weak self] err in
                DispatchQueue.main.async {
                    guard let self = self, self.gate.isCurrent(gen) else { return }   // verspätet: nie eine neuere Sitzung stoppen
                    if let err = err {
                        self.fail("\(err)")
                    } else if self.pendingRequest == req {
                        self.current = req
                        self.pendingRequest = nil
                    }
                }
            }
        }
    }

    /// Lage/Größe/Bildrate des laufenden Streams umstellen. Bis zur Bestätigung gilt nichts davon; bei geänderter Geometrie
    /// wird der Hintergrund sofort zurückgezogen und erst mit Frames nach erfolgreicher Umstellung wieder freigegeben.
    private func reconfigure(_ req: Request, from base: Request) {
        let gen = sessionGen
        let geometryChanged = base.sourceRect != req.sourceRect || base.uvOrigin != req.uvOrigin || base.uvSize != req.uvSize
        stats.reconfigurations += 1
        pendingRequest = req
        if geometryChanged {
            // Tor zu (Geometrie-Epoche +1): kein GPU-Abschluss von vorher kann die alte Lage noch veröffentlichen.
            geometrySuspended = true
            gate.suspend()
        }
        let done: (Error?) -> Void = { [weak self] err in
            DispatchQueue.main.async {
                guard let self = self, self.gate.isCurrent(gen), self.pendingRequest == req else { return }
                if let err = err {
                    // Fehlgeschlagen: nichts bestätigen, sauber neu aufbauen (derselbe Ausschnitt bleibt wiederholbar).
                    self.stats.failedUpdates += 1
                    self.stats.lastError = "\(err)"
                    self.current = nil
                    self.pendingRequest = nil
                    self.start(req)
                    return
                }
                // B4: Die LETZTE erfolgreiche Bestätigung öffnet das Tor mit der tatsächlich gültigen Geometrie – auch wenn diese
                // Anforderung selbst nur die Bildrate ändert, eine vorherige Lageänderung aber noch ausstand.
                if self.geometrySuspended {
                    _ = self.gate.resume(expectedGen: gen, uvOrigin: req.uvOrigin, uvSize: req.uvSize, now: mach_absolute_time())
                    self.geometrySuspended = false
                }
                self.current = req
                self.pendingRequest = nil
                if case .live = self.liveState { self.setLiveState(.live(fps: req.fps, retina: req.scale >= 2)) }
            }
        }
        if dryRun { let e = dryRunConfigError; done(e); return }
        guard let s = stream else { start(req); return }
        s.updateConfiguration(BackdropCapture.configuration(req)) { done($0) }
    }

    /// Ausschlussliste eigener Fenster geändert (z. B. Ziel-Marke neu): Filter nachziehen, Geometrie bleibt.
    private func updateFilter(_ req: Request) {
        let gen = sessionGen
        stats.filterUpdates += 1
        pendingRequest = req
        let finish: (Error?) -> Void = { [weak self] err in
            DispatchQueue.main.async {
                guard let self = self, self.gate.isCurrent(gen), self.pendingRequest == req else { return }
                if let err = err {
                    self.stats.failedUpdates += 1
                    self.stats.lastError = "\(err)"
                    self.current = nil
                    self.pendingRequest = nil
                    self.start(req)
                    return
                }
                self.current = req
                self.pendingRequest = nil
            }
        }
        fetchFilter(req) { [weak self] filter, error in
            // Nur die neueste Anforderung setzt den Filter: ein verspäteter älterer Abruf überschreibt nie eine neuere Liste.
            guard let self = self, self.gate.isCurrent(gen), self.pendingRequest == req else { return }
            if self.dryRun {
                guard self.dryActive else { return }
                self.streamFilterExcluded = req.excluded
                finish(self.dryRunConfigError)
                return
            }
            guard let s = self.stream else { return }
            guard let filter = filter else { finish(error ?? NSError(domain: "Superbubble", code: 1)); return }
            self.streamFilterExcluded = req.excluded
            s.updateContentFilter(filter) { finish($0) }
        }
    }

    /// Filter für den Bildschirm des Ausschnitts, eigene Fenster ausgeschlossen (Hauptthread-Rückruf).
    private func fetchFilter(_ req: Request, _ done: @escaping (SCContentFilter?, Error?) -> Void) {
        if dryRun {
            // Probelauf: nie ScreenCaptureKit; Rückruf sofort oder, wenn die Prüfung es verlangt, zurückgehalten.
            if let defer_ = dryRunFetchDeferral { defer_ { done(nil, nil) } } else { done(nil, nil) }
            return
        }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
            DispatchQueue.main.async {
                guard let content = content, let display = content.displays.first(where: { $0.displayID == req.displayID }) else {
                    done(nil, error); return
                }
                let own = content.windows.filter { req.excluded.contains($0.windowID) }
                done(SCContentFilter(display: display, excludingWindows: own), nil)
            }
        }
    }

    /// Sofort stoppen und alle Aufnahme-Texturen freigeben (Abtauchen, Verbergen, Effekt aus, Fehler).
    func stop() {
        gate.end()   // zuerst: ab hier kann kein Frame mehr in den Renderer
        pendingRequest = nil
        dryActive = false
        current = nil
        geometrySuspended = false
        lastDeliveredDisplayTime = 0
        if case .failed = liveState {} else { setLiveState(.idle) }   // ein Fehler bleibt sichtbar bis zum nächsten Start
        if let s = stream {
            stream = nil
            stats.streamsStopped += 1
            try? s.removeStreamOutput(self, type: .screen)
            s.stopCapture { _ in }
        }
        outputQueue.async { [resources] in resources.teardownOnOutputQueue() }
    }

    // MARK: SCStreamDelegate / SCStreamOutput

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.stream === stream else { return }   // nur der eigene, aktive Stream
            self.fail("\(error)")
        }
    }

    /// Aufnahme-Thread: Bild zero-copy über den CVMetalTextureCache übernehmen, in einen freien Ring-Slot kopieren
    /// (Mipmaps = Tiefen-Diffusion im Gel) und nach Fertigstellung über das Tor veröffentlichen.
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        var displayTime: UInt64?
        if let infos = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let info = infos.first {
            if let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw), status != .complete { return }
            displayTime = (info[.displayTime] as? NSNumber)?.uint64Value
        }
        // Identität: nur Frames des aktiven Streams, mit der Generation und UV-Lage seiner aktuellen Freigabe.
        guard let ticket = gate.ticket(stream: ObjectIdentifier(stream), displayTime: displayTime),
              let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        DispatchQueue.main.async { [weak self] in self?.stats.framesReceived += 1 }
        // Ohne Anzeigezeit undatiert weiterreichen: gezeigt ja, als „frisch nach dem Schreibtischwechsel“ zählt er nie.
        deliver(pixelBuffer: pb, ticket: ticket, displayTime: displayTime)
    }

    private func deliver(pixelBuffer pb: CVPixelBuffer, ticket: BackdropGate.Ticket, waitFor event: MTLSharedEvent? = nil,
                         displayTime: UInt64? = nil) {
        guard gate.isCurrent(ticket.gen) else { return }
        let device = renderer.device
        if resources.textureCache == nil {
            var c: CVMetalTextureCache?
            CVMetalTextureCacheCreate(nil, nil, device, nil, &c)
            resources.textureCache = c
        }
        if blitQueue == nil { blitQueue = device.makeCommandQueue() }
        guard let cache = resources.textureCache, let queue = blitQueue, resources.framesInFlight < 2 else { return }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        var cvTex: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .bgra8Unorm_srgb, w, h, 0, &cvTex) == kCVReturnSuccess,
              let cv = cvTex, let src = CVMetalTextureGetTexture(cv) else { return }
        if resources.ring.count != BackdropCapture.ringSize || resources.ring[0].texture.width != w || resources.ring[0].texture.height != h {
            resources.ring = (0..<BackdropCapture.ringSize).compactMap { i in
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: true)
                d.usage = .shaderRead
                d.storageMode = .private
                guard let t = device.makeTexture(descriptor: d) else { return nil }
                t.label = "Götterspeise-Hintergrund \(i)"
                return (t, BackdropLease(slot: i))
            }
            guard resources.ring.count == BackdropCapture.ringSize else { resources.ring.removeAll(); return }
        }
        // Lesen vor erneutem Schreiben: nur ein Slot, der weder veröffentlicht ist noch von einem Render-Command-Buffer gelesen wird.
        guard let slot = resources.ring.first(where: { renderer.claimBackdropSlot($0.lease) }) else {
            DispatchQueue.main.async { [weak self] in self?.stats.framesSkippedBusy += 1 }
            return
        }
        guard let cb = queue.makeCommandBuffer() else {
            renderer.finishBackdropWrite(slot.lease)
            return
        }
        if let event { cb.encodeWaitForEvent(event, value: 1) }
        guard let blit = cb.makeBlitCommandEncoder() else {
            renderer.finishBackdropWrite(slot.lease)
            return
        }
        blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: slot.texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.generateMipmaps(for: slot.texture)
        blit.endEncoding()
        resources.pendingTeardown = false
        resources.framesInFlight += 1
        let renderer = self.renderer, gate = self.gate
        let hold = CVTextureHold(cv, cache)
        let q = outputQueue
        cb.addCompletedHandler { [weak self, resources] buffer in
            let completed = buffer.status == .completed
            q.async { [weak self] in
                hold.texture = nil
                // B2: Der Slot bleibt „wird beschrieben“, bis das Tor entschieden hat. Angenommen: im selben geschützten Abschnitt
                // veröffentlicht (writing = false + _backdrop = Slot). Abgewiesen oder GPU-Fehler: erst danach freigeben.
                let ok = completed && gate.publish(ticket: ticket) {
                    RenderBackdrop(texture: slot.texture, uvOrigin: (Double(ticket.uvOrigin.x), Double(ticket.uvOrigin.y)),
                                   uvSize: (Double(ticket.uvSize.width), Double(ticket.uvSize.height)), lease: slot.lease)
                }
                if !ok { renderer.finishBackdropWrite(slot.lease) }
                resources.framesInFlight -= 1
                if resources.pendingTeardown && resources.framesInFlight == 0 {
                    resources.teardownOnOutputQueue()
                }
                hold.cache = nil
                if ok { DispatchQueue.main.async { [weak self] in self?.frameDelivered(gen: ticket.gen, displayTime: displayTime) } }
            }
        }
        cb.commit()
    }

    // MARK: Prüfungen (in der App nie aufgerufen)

    /// Prüfungen: den echten Lieferweg (Zero-Copy-Übernahme, freier Ring-Slot, Blit + Mipmaps, Tor) mit einem eigenen
    /// Pixelpuffer durchlaufen, ohne ScreenCaptureKit. Läuft wie der Sample-Callback auf der Aufnahme-Queue.
    func deliverForTest(pixelBuffer pb: CVPixelBuffer, ticket: BackdropGate.Ticket, waitFor event: MTLSharedEvent? = nil,
                        displayTime: UInt64? = nil) {
        outputQueue.async { [weak self] in self?.deliver(pixelBuffer: pb, ticket: ticket, waitFor: event, displayTime: displayTime) }
    }
    /// Prüfungen: Ring-Slots und offene Kopien (auf der Aufnahme-Queue gelesen).
    var ringLeasesForTest: [BackdropLease] { outputQueue.sync { resources.ring.map(\.lease) } }
    var framesInFlightForTest: Int { outputQueue.sync { resources.framesInFlight } }

    var hasTextureCacheForTest: Bool { outputQueue.sync { resources.textureCache != nil } }
    /// Auch nach deinit abfragbar, ohne die Capture-Instanz am Leben zu halten.
    func drainProbeForTest() -> () -> Bool {
        { [outputQueue, resources] in outputQueue.sync {
            resources.framesInFlight == 0 && resources.textureCache == nil && resources.ring.isEmpty
        } }
    }

    var diagnostics: [String: Any] {
        [
            "running": isRunning,
            "startAttempts": stats.startAttempts,
            "streamFilterExcluded": streamFilterExcluded.map { Int($0) },
            "streamsStarted": stats.streamsStarted,
            "streamsStopped": stats.streamsStopped,
            "reconfigurations": stats.reconfigurations,
            "filterUpdates": stats.filterUpdates,
            "failedUpdates": stats.failedUpdates,
            "framesReceived": stats.framesReceived,
            "framesDelivered": stats.framesDelivered,
            "framesSkippedBusy": stats.framesSkippedBusy,
            "framesPublished": gate.published,
            "framesRejected": gate.rejected,
            "lastError": stats.lastError ?? "",
            "sourceRect": current.map { [Double($0.sourceRect.minX), Double($0.sourceRect.minY), Double($0.sourceRect.width), Double($0.sourceRect.height)] } ?? [],
            "fps": current?.fps ?? 0,
            "scale": Double(current?.scale ?? 0),
            "liveState": liveState.diagnosticName,
            "lastDeliveredDisplayTime": Int(truncatingIfNeeded: lastDeliveredDisplayTime),
            "geometrySuspended": geometrySuspended
        ]
    }
}
