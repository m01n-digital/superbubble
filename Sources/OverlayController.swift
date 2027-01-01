import Cocoa
import MetalKit

/// LAB: Gemerkter Bildschirm der Figur (Menü „Bildschirm“ und Umziehen per Ziehen), stabil über die Display-UUID
/// (`CGDisplayCreateUUIDFromDisplayID`, bleibt über Neustarts und Umstecken gleich). nil = Automatisch (Fokus-Bildschirm wie
/// bisher). Gesperrte Instanzen (Grafiktest) speichern nie.
struct DisplaySetting {
    static let key = "displayUUID"
    let defaults: UserDefaults
    let restricted: Bool

    /// Gemerkte UUID, nil = Automatisch. Leere/ungültige Werte gelten als Automatisch.
    /// Gesperrte Instanz (Grafiktest): immer Automatisch, ohne die Defaults überhaupt zu lesen.
    var stored: String? {
        guard !restricted else { return nil }
        guard let raw = defaults.string(forKey: DisplaySetting.key)?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        return raw
    }

    /// nil löscht (Automatisch). false = nicht gespeichert (gesperrte Grafiktest-Instanz).
    @discardableResult
    func set(_ uuid: String?) -> Bool {
        guard !restricted else { return false }
        if let u = uuid?.trimmingCharacters(in: .whitespaces), !u.isEmpty {
            defaults.set(u, forKey: DisplaySetting.key)
        } else {
            defaults.removeObject(forKey: DisplaySetting.key)
        }
        return true
    }
}

/// LAB: Einträge des Menüs „Bildschirm“ (rein rechnerisch, prüfbar ohne Bildschirme).
enum DisplayMenu {
    struct Entry: Equatable {
        let name: String
        let width: Int
        let height: Int
        let notch: Bool
    }

    /// Menütexte in derselben Reihenfolge. Doppelte Namen werden durchnummeriert und bekommen die Auflösung (Punkte),
    /// Bildschirme mit Notch einen dezenten Hinweis.
    static func titles(_ entries: [Entry]) -> [String] {
        var seen: [String: Int] = [:]
        let counts = Dictionary(entries.map { ($0.name, 1) }, uniquingKeysWith: +)
        return entries.map { e in
            var t = e.name.isEmpty ? L10n.t("Bildschirm") : e.name
            if (counts[e.name] ?? 0) > 1 {
                seen[e.name, default: 0] += 1
                t += " \(seen[e.name]!) · \(e.width) × \(e.height)"
            }
            if e.notch { t += " (Notch)" }
            return t
        }
    }
}

/// LAB: Kamera-Aussparung (Notch) eines MacBook-Bildschirms in globalen Bildschirm-Koordinaten (Punkte, y nach oben).
/// Rein rechnerisch aus `NSScreen.frame`, `safeAreaInsets.top` und den Menüleisten-Bereichen links/rechts der Notch
/// (`auxiliaryTopLeftArea`/`auxiliaryTopRightArea`), damit Prüfungen ein Notch-Display deterministisch nachstellen können.
struct NotchGeometry: Equatable {
    var minX: CGFloat
    var maxX: CGFloat
    /// Unterkante der Notch = Oberkante des nutzbaren Bildschirms (`frame.maxY - safeAreaInsets.top`).
    var bottomY: CGFloat
    var height: CGFloat

    var width: CGFloat { maxX - minX }
    var midX: CGFloat { (minX + maxX) / 2 }

    /// Menüleisten-Bereiche links und rechts der Notch (dort darf von der Figur nichts erscheinen).
    func leftArea(in screen: NSRect) -> NSRect {
        NSRect(x: screen.minX, y: bottomY, width: max(0, minX - screen.minX), height: max(0, screen.maxY - bottomY))
    }
    func rightArea(in screen: NSRect) -> NSRect {
        NSRect(x: maxX, y: bottomY, width: max(0, screen.maxX - maxX), height: max(0, screen.maxY - bottomY))
    }

    /// Oberkante des Panel-FENSTERS: AppKit rundet Fensterrahmen auf ganze Punkte (Ursprung abgerundet), deshalb liegt
    /// sie ganzzahlig auf oder knapp über der Notch-Unterkante; den Rest deckt `contentInset` ab.
    var panelTop: CGFloat { ceil(bottomY) }

    /// Abstand des sichtbaren Inhalts (MTKView, Marken-Clip) unter der Fenster-Oberkante, auf ganze Pixel aufgerundet:
    /// der Inhalt endet genau an der Notch-Unterkante (bei nicht pixelgenauer Kante höchstens ein Pixel darunter), nie darüber.
    /// 0 bei ganzzahliger Kante (z. B. 38 pt), 0,5 pt bei 38,5 pt auf 2×.
    func contentInset(scale: CGFloat) -> CGFloat {
        let s = max(1, scale)
        return ceil((panelTop - bottomY) * s - 1e-6) / s
    }

    /// Notch aus den Bildschirmwerten; nil = keine Notch (externer Monitor, Mac ohne Notch, unplausible Werte).
    /// Verlangt: Inset oben > 0, beide Menüleisten-Bereiche mit positiver Fläche, beide im oberen Streifen des Bildschirms
    /// (zwischen Notch-Unterkante und Bildschirm-Oberkante, ±1 pt) und eine echte, positive Lücke von links nach rechts
    /// (kein Tauschen überlappender Kanten). AppKit liefert die `auxiliary*`-Bereiche im Koordinatenraum des Bildschirms:
    /// erst global gelesen, passt das nicht, bildschirm-lokal (um den Ursprung verschoben, versetzte Zweitbildschirme).
    static func detect(frame: NSRect, safeAreaTop: CGFloat, auxLeft: NSRect?, auxRight: NSRect?) -> NotchGeometry? {
        guard safeAreaTop > 0, safeAreaTop < frame.height / 4, let l = auxLeft, let r = auxRight,
              l.width > 0, l.height > 0, r.width > 0, r.height > 0 else { return nil }
        let bottom = frame.maxY - safeAreaTop
        func valid(_ l: NSRect, _ r: NSRect) -> NotchGeometry? {
            let slack = frame.insetBy(dx: -0.5, dy: -0.5)
            guard slack.contains(l), slack.contains(r) else { return nil }
            for a in [l, r] where a.minY < bottom - 1 || a.maxY > frame.maxY + 1 { return nil }
            guard l.maxX < r.minX else { return nil }
            let w = r.minX - l.maxX
            guard w >= 20, w < frame.width / 2 else { return nil }
            return NotchGeometry(minX: l.maxX, maxX: r.minX, bottomY: bottom, height: safeAreaTop)
        }
        return valid(l, r) ?? valid(l.offsetBy(dx: frame.minX, dy: frame.minY), r.offsetBy(dx: frame.minX, dy: frame.minY))
    }

    /// Notch des echten Bildschirms (nil ohne Notch).
    static func of(_ screen: NSScreen?) -> NotchGeometry? {
        guard let s = screen else { return nil }
        return detect(frame: s.frame, safeAreaTop: s.safeAreaInsets.top, auxLeft: s.auxiliaryTopLeftArea, auxRight: s.auxiliaryTopRightArea)
    }

    /// Nachgestellte MacBook-Notch oben mittig (nur Prüfungen/Belege; Standard wie MacBook Pro 14": 186 × 38 pt).
    static func simulated(in frame: NSRect, width: CGFloat = 186, height: CGFloat = 38) -> NotchGeometry {
        let minX = (frame.midX - width / 2).rounded()
        return NotchGeometry(minX: minX, maxX: minX + width, bottomY: frame.maxY - height, height: height)
    }
}

/// Snapshot of the last displayed gel tile, in client points (origin at top left).
struct BellyDragPreview {
    let url: URL
    let image: NSImage
    let clientFrame: CGRect
}

protocol OverlayBelly: AnyObject {
    var count: Int { get }
    var draggingItemID: UUID? { get }
    var pulledID: UUID? { get }
    func hit(_ point: SIMD2<Double>) -> UUID?
    func beginPull(_ point: SIMD2<Double>, sim: BubbleSim) -> Bool
    func pull(to point: SIMD2<Double>) -> BellyDragPreview?
    func endPull()
    func finishDrag(success: Bool)
    func receive(_ board: NSPasteboard) -> Bool
    func update(sim: BubbleSim, renderer: BubbleRenderer, dt: Double)
}

enum BellyEdgeWake {
    static let types: [NSPasteboard.PasteboardType] = [.fileURL, .tiff, .png]
    static func operation(for offered: NSDragOperation) -> NSDragOperation {
        for operation in [NSDragOperation.copy, .link, .generic] where offered.contains(operation) { return operation }
        return []
    }
    static func accepts(_ offered: [NSPasteboard.PasteboardType]) -> Bool {
        types.contains(where: offered.contains)
    }
    static func hitRect(for p: OverlayPosition, screenFrame f: NSRect, notch: NotchGeometry?) -> NSRect {
        let a = OverlayController.anchorPoint(of: p, in: f, notch: notch)
        if p == .obenMitte, let n = notch {
            return NSRect(x: n.minX, y: n.bottomY - 18, width: n.width, height: 18)
        }
        let w: CGFloat = p.edgeX == 0 ? 144 : (p.edgeY == 0 ? 36 : 96)
        let h: CGFloat = p.edgeY == 0 ? 144 : (p.edgeX == 0 ? 36 : 96)
        return f.intersection(NSRect(x: a.x-w/2, y: a.y-h/2, width: w, height: h))
    }
}

/// Rahmenloses, nicht aktivierendes Overlay (stiehlt keinen Fokus, auch nicht beim Anfassen der Figur).
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Auf jedem Schreibtisch (Space) seines Bildschirms und neben Vollbild-Apps, unbewegt in Mission Control, nicht im
    /// Fensterzyklus. Nie zusammen mit `.moveToActiveSpace` (AppKit wirft dann eine Ausnahme).
    static let allSpacesBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

    /// Gemeinsame Grundeinstellung für Figur und Ziel-Marke. `defer: false`: Fensternummer sofort (Aufnahme-Ausschluss).
    static func make(size: NSSize) -> OverlayPanel {
        let p = OverlayPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true
        p.applySpaceConfiguration()
        return p
    }

    /// Ebene und Space-Verhalten (erneut) setzen, nur bei Abweichung.
    func applySpaceConfiguration() {
        if level != .statusBar { level = .statusBar }
        if hidesOnDeactivate { hidesOnDeactivate = false }
        if collectionBehavior != OverlayPanel.allSpacesBehavior { collectionBehavior = OverlayPanel.allSpacesBehavior }
    }

    /// Der WindowServer kann einem `.canJoinAllSpaces`-Fenster nach längerer Laufzeit Spaces entziehen (live belegt 28.11.2026:
    /// Figur trotz Sticky-Tag nur noch auf Schreibtisch 1, auf Schreibtisch 2 unsichtbar). `isOnActiveSpace` meldet das auch am
    /// verborgenen Fenster. orderOut/orderFront und erneutes Setzen von collectionBehavior oder Ebene heilen es nicht (verborgen
    /// entzogen: in keiner gemessenen Variante); ein frisch angelegtes Fenster ist sofort wieder allen Spaces zugeordnet.
    /// Ersetzt `old` durch ein neues Panel gleicher Lage mit demselben Inhalt; sichtbar wird es dabei nicht neu geordnet.
    static func renewed(_ old: OverlayPanel) -> OverlayPanel {
        let fresh = OverlayPanel.make(size: old.frame.size)
        fresh.setFrame(old.frame, display: false)
        fresh.ignoresMouseEvents = old.ignoresMouseEvents
        let content = old.contentView
        old.contentView = NSView(frame: .zero)
        fresh.contentView = content
        return fresh
    }
}

/// Besitzt Fenster, MTKView, Renderer und Simulation und setzt den verbindlichen Lifecycle um:
///   hidden  -> (expliziter Aktivitätsbeginn) -> visible -> (Aktivität endet) -> diving -> hidden
/// Im Zustand `hidden` ist die MTKView pausiert (kein Display-Link), das Fenster per `orderOut` vom WindowServer
/// genommen, es gibt kein Hit-Testing, keine Render-Ziele und keinen Timer.
final class OverlayController: NSObject, MTKViewDelegate {
    enum Presence: String { case hidden, visible, diving }

    struct Stats {
        var drawCallbacks = 0            // Aufrufe von draw(in:) – steht still, solange verborgen
        var inputTicks = 0               // Eingabe-/Hit-Test-Ticks (60 Hz, nur sichtbar)
        var physicsSteps = 0
        var wakeCount = 0
        var hideCount = 0
        var drawCallbacksWhileHidden = 0 // muss 0 bleiben
        /// Nachzügler: draw()-Aufruf, den der Display-Link schon VOR dem Pausieren in die Main-Queue gestellt hatte und der
        /// unmittelbar (< inFlightWindow) nach dem Verbergen ankommt. Höchstens einer je Verbergen; er zeichnet nichts,
        /// erzeugt keinen Command-Buffer und kehrt sofort zurück. Alles später zählt hart als drawCallbacksWhileHidden.
        var inFlightCallbacksAtHide = 0
        var inFlightCountedForHide = false
        var lastHiddenDrawDelayMs = -1.0  // Diagnose: Abstand des letzten Aufrufs im verborgenen Zustand zum Verbergen
        var lastDrawUptime = 0.0
        var lastHideUptime = 0.0
        var physicsCalls = 0             // Aufrufe von sim.physics(): bei langen Frames mehrere je Frame (höchstens maxStepsPerFrame)
        var maxPhysicsCallsPerFrame = 0
        var frameRateUpdates = 0         // tatsächliche Änderungen von preferredFramesPerSecond
        var screenParameterEvents = 0    // NSApplication.didChangeScreenParameters (empfangen, verborgen ignoriert)
        var screenChangeEvents = 0       // NSWindow.didChangeScreen des Panels (empfangen, verborgen ignoriert)
        var backingChangeEvents = 0      // NSWindow.didChangeBackingProperties des Panels (empfangen, verborgen ignoriert)
        var screenRelocations = 0        // sichtbares Panel nach Bildschirmwechsel an Kante/Ecke des neuen Bildschirms gesetzt
        var moveStarts = 0               // LAB Umziehen: Figur gelöst (mit ⌥ über die Zuggrenze gezogen)
        var optionDragSignals = 0        // Griffe mit ⌥ bzw. begonnenes Umziehen (an onOptionDrag gemeldet, je Griff einmal)
        var moveCommits = 0              // eingerastet an neuer Position/neuem Bildschirm
        var moveReturns = 0              // losgelassen über der Ausgangsposition (bleibt)
        var moveCancels = 0              // Esc
        var moveTargetChanges = 0        // Ziel-Vorschau gewechselt (nur bei echtem Wechsel, kein Flackern)
        var pinnedRelocations = 0        // sichtbares Panel nach Wahl im Menü „Bildschirm“ auf den neuen Bildschirm gesetzt
        var contextMenuOpens = 0         // Rechtsklick (oder ⌃-Klick) auf die Figur: Kontextmenü geliefert
        var contextMenuMisses = 0        // Rechtsklick neben die Figur, während sie verborgen/abtauchend war oder beim Umziehen: kein Menü
        var spaceChangeEvents = 0        // NSWorkspace.activeSpaceDidChange (empfangen, verborgen nur gezählt)
        var spaceReasserts = 0           // Figuren-Panel nicht auf dem aktiven Space (beim Aufwachen/Wechsel): frisch angelegt
        var markerSpaceReasserts = 0     // dasselbe für die Ziel-Marke
        var spaceDucks = 0               // Space-Duck begonnen (sichtbare Figur, Schreibtischwechsel)
        var spaceDuckRestarts = 0        // weiterer Wechsel während des laufenden Duck (bleibt unten bis der neueste frisch ist)
        var spaceDuckSkips = 0           // Wechsel bei angefasster Figur/Bauch, Datei-Drag oder Umziehen: kein Duck
        var spaceDuckPopsFresh = 0       // wieder aufgetaucht mit frischem Götterspeise-Frame nach dem Wechsel
        var spaceDuckPopsTimeout = 0     // wieder aufgetaucht nach Maximal-Wartezeit (statischer Schreibtisch / Aufnahme-Pause)
        var spaceDuckPopsDirect = 0      // wieder aufgetaucht ohne Götterspeise bzw. ohne laufende Aufnahme
        var spaceDuckPopsInteraction = 0 // abgebrochen und aufgetaucht, weil die Figur während des Abtauchens angefasst wurde
        var spaceDuckAborts = 0          // abgebrochen ohne Auftauchen (Aktivitätsende, forceHide, Positions-/Bildschirmwechsel)
        var spaceDuckReactionsSuppressed = 0 // nachgereichte Abschluss-Reaktion nach Aktivitätsende im Duck verworfen
        var spaceDuckLastBottomMs = -1.0 // Dauer unten vor dem letzten Wiederauftauchen
        // Freie 3D-Stile (Etappe 2)
        var styleSwitches = 0            // Live-Stilwechsel
        var freeFrames = 0               // draw()-Aufrufe über den freien Pfad
        var freeDragStarts = 0           // freies Ziehen begonnen (über die 3-pt-Schwelle)
        var freeDragCommits = 0          // freies Ziehen losgelassen: neue freie Position gemeldet
        var freeDisplayChanges = 0       // dabei auf einen anderen Bildschirm gezogen (Ziel-Display gemerkt)
        var freePokes = 0                // kurzer Klick ohne Ziehen: Antippen
        var freeOptionGrips = 0          // Griff mit gehaltener ⌥ (Durchklick-Modus)
        var freeGripsRefused = 0         // Druck auf die Figur im Durchklick-Modus ohne ⌥: geht durch
        var freePlacements = 0           // Panel an der freien Position platziert (Aufwachen, Größe, Bildschirm, Position)
        var freeDropRejects = 0          // Datei-Drag/Drop bei freiem Stil abgelehnt (keine Bauch-Ablage)
    }

    /// Ungeklemmte Abstände zwischen draw()-Aufrufen der aktuellen bzw. letzten sichtbaren Phase (seit wake()).
    /// Das ist die Callback-Rate, nicht die Zahl tatsächlich präsentierter Bilder und nicht die FPS-Vorgabe.
    struct FrameGapStats {
        var count = 0
        var lastMs = 0.0
        var maxMs = 0.0
        var over40ms = 0                 // länger als ein Simulationsschritt (wird jetzt in Teilschritten nachgeführt)
        var over100ms = 0                // Hänger: Anteil über maxFrameGap wird bewusst nicht nachgeholt
        var droppedSimMs = 0.0           // insgesamt nicht nachgeholte Zeit (nur bei Hängern > maxFrameGap)
        var ring = [Double](repeating: 0, count: 120)   // letzte 120 Abstände in ms, feste Größe (keine Allokation je Frame)
        var ringIndex = 0
        var ringCount = 0
    }

    // MARK: Zeitschritt (Begründung: README, Abschnitt „Bildtakt und Simulationszeit“)

    /// Größter nachgeführter Abstand je Frame. Darüber (Schlaf, Hänger) wird nichts nachgeholt. Wert wie im Original
    /// (`visualizer.html`: `Math.min(100, now - last)`).
    static let maxFrameGap = 0.1
    /// Größter Einzelschritt für Uhr, Physik und Mimik, wie im Original (`Math.min(0.04, elapsed / 1000)`).
    static let maxSimStep = 0.04
    /// Obergrenze der physics()-Aufrufe je Frame: ceil(maxFrameGap / maxSimStep).
    static let maxStepsPerFrame = 3

    struct FrameTiming {
        let rawGap: Double    // ungeklemmter Abstand seit dem letzten Frame (s)
        let elapsed: Double   // nachgeführte Zeit, höchstens maxFrameGap
        let steps: Int        // gleich große Teilschritte, 1…maxStepsPerFrame
        let step: Double      // elapsed / steps, höchstens maxSimStep
    }

    /// Teilt den Frame-Abstand in gleich große Teilschritte ≤ maxSimStep. Bei 60/120/240 Hz genau ein Schritt mit
    /// dem vollen Abstand (wie bisher); bei 24 Hz zwei, bei 15 Hz zwei, bei 10 Hz drei. Nicht endliche oder negative
    /// Abstände zählen als 0.
    static func frameTiming(rawGap: Double) -> FrameTiming {
        let raw = rawGap.isFinite ? max(0, rawGap) : 0
        let elapsed = min(maxFrameGap, raw)
        let steps = min(maxStepsPerFrame, max(1, Int((elapsed / maxSimStep).rounded(.up))))
        return FrameTiming(rawGap: raw, elapsed: elapsed, steps: steps, step: elapsed / Double(steps))
    }

    /// Führt Uhr und Physik um einen Frame weiter. Stoppt, sobald die Figur vollständig abgetaucht ist.
    /// Rückgabe: abgetaucht? und tatsächliche Zahl der physics()-Aufrufe.
    static func advance(_ sim: BubbleSim, by timing: FrameTiming) -> (settledHidden: Bool, physicsCalls: Int) {
        for i in 0..<timing.steps {
            sim.advanceClock(by: timing.step)
            if sim.physics(timing.step) { return (true, i + 1) }
        }
        return (false, timing.steps)
    }

    /// Geskripteter Zeiger nur für den Grafiktest (ersetzt die echte Maus und die ⌥-Taste, solange gesetzt).
    /// `optionDown` steht für eine gehaltene ⌥-Taste (links oder rechts): nur damit löst Ziehen das Umziehen aus.
    struct ScriptedPointer { var x: Double; var y: Double; var down: Bool; var optionDown: Bool = false }

    static let windowSize = NSSize(width: 640, height: 520)   // wie im Original (Position unten rechts und alle Ecken)

    /// LAB: Panelgröße je Bildschirm-Position (Ecken wie das Original, Kantenmitten größer, gleicher Figur-Maßstab).
    static func windowSize(for position: OverlayPosition, figureSize: FigureSize = .medium) -> NSSize {
        let s = position.panelSize(for: figureSize)
        return NSSize(width: s.width, height: s.height)
    }
    /// Zeitfenster nach dem Verbergen, in dem ein bereits eingereihter Display-Link-Aufruf als Nachzügler gilt (2 Frames bei 60 Hz).
    static let inFlightWindow = 0.034

    private(set) var presence: Presence = .hidden
    private(set) var stats = Stats()
    let sim = BubbleSim()
    let renderer: BubbleRenderer
    private var window: OverlayPanel
    /// Inhalt des Fensters; die MTKView liegt darin unten und endet oben um `contentInset` tiefer (Notch mit halben Punkten).
    private let root: NSView
    private let view: OverlayMetalView
    /// Abstand der MTKView-Oberkante unter der Fenster-Oberkante (nur `oben-mitte` unter einer Notch mit gebrochener Kante).
    private(set) var contentInset: CGFloat = 0
    private var drive: BubbleSim.Drive = .none
    var belly: OverlayBelly? {
        didSet { if belly != nil { view.registerForDraggedTypes(BellyEdgeWake.types) } }
    }
    var onBellyWakeChanged: (() -> Void)?
    private(set) var bellyDragWake = false
    private var externalDrag: Bool { approachPoint != nil }
    private var panelDragPoint: NSPoint?
    private var approachPoint: NSPoint?  // screen coordinates, even as the panel wakes
    private var dropHover = false
    private var dragChange = -1
    private var validDrag = false
    private var leavingWakeZone = false
    var dragPasteboard: NSPasteboard? {
        didSet { consumeDragPasteboard() }
    }

    private func consumeDragPasteboard() {
        leavingWakeZone = false
        dragChange = dragPasteboard?.changeCount ?? -1
        validDrag = false
        approachPoint = nil
    }

    /// Only invoked for drag events. No pasteboard access or timers while idle.
    func externalDragEvent(at mouseLocation: @autoclosure () -> NSPoint, released: Bool) {
        if released {
            consumeDragPasteboard()
            // The source's mouse-up can arrive before AppKit delivers performDragOperation.
            // An accepted destination owns completion until drop, exit or draggingEnded.
            if !dropHover { panelDragPoint = nil; setBellyWake(false) }
            return
        }
        // Bauch-Ablage nur beim klassischen Rand-Stil: frei schwebend kein Kanten-Wecker.
        guard figureStyle.supportsBellyTray, belly != nil, belly?.draggingItemID == nil, let board = dragPasteboard else { return }
        let point = mouseLocation()
        if presence == .visible && !bellyDragWake && !contentFrame.insetBy(dx: -160, dy: -160).contains(point) {
            approachPoint = nil
            return
        }
        let change = board.changeCount
        if change != dragChange {
            dragChange = change
            validDrag = BellyEdgeWake.accepts(board.types ?? [])
        }
        guard validDrag else { approachPoint = nil; setBellyWake(false); return }
        if presence != .visible {
            guard let screen = wakeScreen(),
                  BellyEdgeWake.hitRect(for: position, screenFrame: screen.frame, notch: notch(for: screen)).contains(point)
            else { approachPoint = nil; return }
            approachPoint = point
            setBellyWake(true)
        } else if bellyDragWake && !contentFrame.contains(point) {
            approachPoint = nil
            // Keep this drag eligible across the dive, until re-entry or AppKit completion.
            leavingWakeZone = drive == .holding && belly?.count == 0
            setBellyWake(false)
        } else {
            approachPoint = point
        }
    }

    private func setBellyWake(_ active: Bool) {
        guard active != bellyDragWake else { return }
        bellyDragWake = active
        onBellyWakeChanged?()
        if active { window.ignoresMouseEvents = false }
    }

    func dropOperation(types: [NSPasteboard.PasteboardType], mask: NSDragOperation, at point: NSPoint) -> NSDragOperation {
        guard figureStyle.supportsBellyTray else {
            // Frei schwebend: kein Datei-Drop-Ziel (Bauch-Ablage nur beim klassischen Rand-Stil).
            approachPoint = nil
            panelDragPoint = nil
            dropHover = false
            stats.freeDropRejects += 1
            return []
        }
        let operation = BellyEdgeWake.operation(for: mask)
        // AppKit owns the drag inside the destination, including empty panel margins.
        approachPoint = nil
        panelDragPoint = !operation.isEmpty && belly != nil && belly?.draggingItemID == nil &&
            BellyEdgeWake.accepts(types) ? point : nil
        dropHover = panelDragPoint != nil && sim.hitsBody(clientX: point.x, clientY: point.y)
        return dropHover ? operation : []
    }

    func receiveBelly(_ board: NSPasteboard) -> Bool {
        guard figureStyle.supportsBellyTray else {
            consumeDragPasteboard()
            panelDragPoint = nil
            dropHover = false
            setBellyWake(false)
            stats.freeDropRejects += 1
            return false
        }
        let accepted = belly?.draggingItemID == nil && belly?.receive(board) == true
        consumeDragPasteboard()
        panelDragPoint = nil
        sim.incomingDragPoint = nil
        dropHover = false
        setBellyWake(false)
        if accepted { sim.bellyImpulse(strength: 1) }
        return accepted
    }

    fileprivate func dragLeftBody() {
        panelDragPoint = nil
        dropHover = false
        if !externalDrag {
            leavingWakeZone = bellyDragWake && drive == .holding && belly?.count == 0
            setBellyWake(false)
        }
    }
    fileprivate func dragEnded() {
        panelDragPoint = nil
        consumeDragPasteboard()
        dropHover = false
        setBellyWake(false)
    }

    func finishBellyDrag(success: Bool) {
        consumeDragPasteboard()
        let droppedLast = success && belly?.draggingItemID != nil && belly?.count == 1
        belly?.finishDrag(success: success)
        if droppedLast && presence == .hidden { sim.discardHiddenBellyRecoil() }
    }

    private var lastFrameTime: CFTimeInterval = 0
    private var hiddenSince: CFTimeInterval = CACurrentMediaTime()
    private var inputAccumulator = 0.0
    private var forceInputTick = false
    private var pendingClear = false
    private var observers: [NSObjectProtocol] = []
    private var panelObservers: [NSObjectProtocol] = []
    private var spaceObserver: NSObjectProtocol?
    /// Space-Duck: Zeitpunkt (`mach_absolute_time`) des letzten Schreibtischwechsels und Ankunft unten (0 = noch nicht unten).
    private var spaceDuckChangeMach: UInt64 = 0
    private var spaceDuckBottomSince: CFTimeInterval = 0
    /// Space-Duck durch Aktivitätsende abgebrochen: bis zum Verbergen bzw. nächsten Antrieb keine nachgereichte Abschluss-Reaktion
    /// (sie würde die Figur aus dem Rückzug wieder hochholen).
    private var spaceDuckEndedByIdle = false
    /// Space-Duck: Anzeigezeit des zuletzt veröffentlichten Götterspeise-Frames (`BackdropCapture.lastDeliveredDisplayTime`),
    /// nil = keine laufende Aufnahme (dann wird nicht auf einen Frame gewartet). Nur im laufenden draw()-Takt abgefragt.
    var backdropFrameClock: (() -> UInt64?)?
    /// Kurzer, lesbarer Boden-Moment, bevor die Figur wieder herauskommt.
    static let spaceDuckMinBottom = 0.03
    /// Höchstens so lange wartet die Figur unten auf den ersten frischen Frame nach dem Wechsel.
    static let spaceDuckFreshTimeout = 0.22
    private(set) var frameGaps = FrameGapStats()
    /// Beim Einblenden einmal ermittelter Zielbildschirm (Fallback, solange das Panel noch keinen Bildschirm meldet).
    private var targetDisplayID: CGDirectDisplayID?
    private var panelDisplayID: CGDirectDisplayID?
    private var frameRateSource = "none"     // panel | fallback | none
    private var screenMaximumFPS = 0

    var figureSize: FigureSize = .medium {
        didSet {
            guard figureSize != oldValue else { return }
            sim.figureScale = figureSize.scale
            freeSim?.size = figureSize
            if presence != .hidden { placeOnCurrentScreen(display: true) }
        }
    }

    // MARK: Freie 3D-Stile (Etappe 2)

    /// Darstellungsstil. `.classic`: unverändert am Bildschirmrand (8 Anker, Notch, Rahmen-Schatten, Götterspeise, Bauch-Ablage,
    /// Umziehen). Die 5 freien Stile schweben frei an `freePosition` im sichtbaren Bereich des Bildschirms (`visibleFrame`).
    /// Wirkt sofort, auch sichtbar (ohne Neustart).
    var figureStyle: FigureStyle = .classic {
        didSet { if figureStyle != oldValue { figureStyleChanged(from: oldValue) } }
    }
    var isFreeFloating: Bool { figureStyle.isFreeFloating }
    /// Freie Position (normiert im `visibleFrame`). Unabhängig von den 8 Rand-Positionen (`position`). Wirkt sofort.
    var freePosition: FreePosition = .standard {
        didSet { if freePosition != oldValue && !committingFreeDrag { freePositionChanged() } }
    }
    /// Freies Ziehen losgelassen: neue freie Position und (nur bei Wechsel des Bildschirms) dessen UUID. Speichern entscheidet
    /// der Besitzer (Testläufe: nie). Die 8 Rand-Positionen bleiben unberührt.
    var onFreeMoved: ((FreePosition, String?) -> Void)?
    /// Simulation des aktiven freien Stils (nil bei `.classic`, bis zum ersten Einblenden bzw. nach einem Stilwechsel).
    private(set) var freeSim: FreeBubbleSim?
    /// Geskripteter Zeiger in GLOBALEN Bildschirm-Koordinaten (nur Prüfungen; das freie Panel bewegt sich beim Ziehen mit).
    var scriptedGlobalPointer: (() -> ScriptedPointer?)?
    private struct FreeGrab {
        let start: NSPoint            // Zeiger beim Druck (global)
        let offset: NSPoint           // Zeiger minus Panelmitte beim Druck
        let startDisplayID: CGDirectDisplayID?
        var moved = false
        var lastPoint: NSPoint
        var lastTime: CFTimeInterval
        var velocity = (x: 0.0, y: 0.0)
    }
    private var freeGrab: FreeGrab?
    private var freePointerOver = false
    private var committingFreeDrag = false
    private var lastFreeGeometryPush: CFTimeInterval = 0
    /// Läuft gerade ein freies Ziehen (über die Schwelle)?
    var isFreeDragging: Bool { freeGrab?.moved == true }

    /// Panelrahmen eines freien Stils: Quadrat `FreeBubbleSim.panelSide`, Mitte an `position` im `visible`-Bereich, auf ganze
    /// Punkte gerundet und vollständig im `visible`-Bereich (passt es nicht, mittig). Rein rechnerisch.
    static func freePanelFrame(visible: NSRect, position: FreePosition, figureSize: FigureSize) -> NSRect {
        let side = CGFloat(FreeBubbleSim.panelSide(for: figureSize))
        let c = position.center(in: visible, panelSize: NSSize(width: side, height: side))
        return clampFreeFrame(NSRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side), visible: visible)
    }

    /// Ganzzahlig und innerhalb von `visible` (je Achse; ist das Panel größer, mittig).
    static func clampFreeFrame(_ r: NSRect, visible v: NSRect) -> NSRect {
        func axis(_ lo: CGFloat, _ len: CGFloat, _ vLo: CGFloat, _ vLen: CGFloat) -> CGFloat {
            let minLo = vLo.rounded(.up), maxLo = (vLo + vLen - len).rounded(.down)
            guard minLo <= maxLo else { return (vLo + (vLen - len) / 2).rounded() }
            return min(maxLo, max(minLo, lo.rounded()))
        }
        return NSRect(x: axis(r.minX, r.width, v.minX, v.width), y: axis(r.minY, r.height, v.minY, v.height), width: r.width, height: r.height)
    }

    /// Erwarteter freier Panelrahmen auf dem aktuellen Panel-Bildschirm (Diagnose/Prüfungen).
    var expectedFreeFrame: NSRect {
        let screen = window.screen ?? fallbackScreen()
        return OverlayController.freePanelFrame(visible: screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900),
                                                position: freePosition, figureSize: figureSize)
    }

    /// Antrieb für die freie Simulation (Bauch-Halten gibt es frei schwebend nicht).
    private var freeDrive: BubbleSim.Drive { drive == .holding ? .none : drive }

    @discardableResult
    private func ensureFreeSim() -> FreeBubbleSim {
        if let f = freeSim, f.style == figureStyle { return f }
        let f = FreeBubbleSim(style: figureStyle)
        f.size = figureSize
        f.setDrive(freeDrive)
        freeSim = f
        return f
    }

    /// Freies Panel auf `screen` an `freePosition` setzen (Größe, Bildschirm, Position, Aufwachen).
    private func placeFree(on screen: NSScreen?, display: Bool) {
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rect = OverlayController.freePanelFrame(visible: vis, position: freePosition, figureSize: figureSize)
        applyPanelFrame(rect, notch: nil, display: display)
        freeSim?.size = figureSize
        stats.freePlacements += 1
    }

    private func freePositionChanged() {
        guard isFreeFloating, presence != .hidden, freeGrab == nil else { return }
        placeFree(on: window.screen ?? fallbackScreen(), display: true)
        forceInputTick = true
    }

    /// Live-Stilwechsel. Verborgen: gilt beim nächsten Einblenden. Sichtbar: Panel sofort an die Stelle des neuen Stils (Rand bzw.
    /// freie Position), der neue Stil taucht dort weich auf. Render-Ziele des alten Pfads werden freigegeben.
    private func figureStyleChanged(from old: FigureStyle) {
        stats.styleSwitches += 1
        if figureStyle.isFreeFloating { renderer.prepareFreeStyles() }
        freeGrab = nil
        freePointerOver = false
        freeSim = nil
        if !figureStyle.supportsBellyTray {
            // Bauch-Ablage aus: laufende Griffe/Drops lösen. Abgelegte Dateien bleiben unangetastet in der Ablage.
            belly?.endPull()
            panelDragPoint = nil
            dropHover = false
            approachPoint = nil
            sim.incomingDragPoint = nil
            setBellyWake(false)
        }
        guard presence != .hidden else { return }
        if sim.moving { cancelMove() }
        cancelSpaceDuck()
        renderer.releaseTransientResources()
        let screen = window.screen ?? fallbackScreen()
        if figureStyle.isFreeFloating {
            ensureFreeSim()
            placeFree(on: screen, display: false)
            hoverPeek = 0
            hoverPeekTarget = 0
            renderer.optics.hoverPeek = 0
        } else {
            let rect = frame(on: screen, position: position)
            applyPanelFrame(rect, notch: notch(for: screen), display: false)
            applyNotchMode(screen)
            sim.layout(width: Double(view.bounds.width), height: Double(view.bounds.height))
            sim.restartEmergence()
        }
        lastFrameTime = CACurrentMediaTime()
        forceInputTick = true
        updateFrameRate()
        onPanelGeometryChanged?()
    }

    /// Zeiger über der sichtbaren freien Figur? Flache Stile: ihre sichtbare Gestalt. 3D-Stile: Kreis um die Panelmitte, Radius
    /// aus der projizierten Grenzkugel.
    func freeHits(globalPoint g: NSPoint) -> Bool {
        guard isFreeFloating, presence == .visible, let fs = freeSim, fs.presence > 0.25 else { return false }
        let f = contentFrame
        if fs.flat != nil { return fs.flatHits(x: Double(g.x - f.midX), y: Double(f.midY - g.y)) }
        let R = fs.bound, z = FreeBubbleSim.camZ
        guard R > 0, R < z * 0.9 else { return false }
        let projected = R * z / (z * z - R * R).squareRoot() * fs.pointsPerUnit
        let radius = max(28, projected * 0.78)
        return hypot(Double(g.x - f.midX), Double(g.y - f.midY)) <= radius
    }
    var colorId: Int
    /// Wunschfarbe für Farb-ID 6 („Eigene Farbe“); bei den festen Farben ohne Wirkung.
    var customColor = CustomBubbleColor.standard
    /// LAB: Bildschirm-Position (Ecke/Kantenmitte). Wirkt sofort: sichtbar wird das Panel an die neue Kante/Ecke
    /// desselben Bildschirms gesetzt und die Figur taucht dort neu auf; verborgen gilt sie beim nächsten Einblenden.
    var position: OverlayPosition = .standard {
        didSet { if position != oldValue && !relocatingByMove { positionChanged() } }
    }
    /// LAB Umziehen: vom Nutzer per Ziehen gewählte Stelle: Position und UUID des Bildschirms (nil = UUID nicht lesbar).
    /// Kommt bei jedem Absetzen außerhalb der Ausgangsstelle, auch bei gleicher Position auf einem anderen Bildschirm.
    /// Speichern entscheidet der Besitzer (Grafiktest: nie).
    var onUserMoved: ((OverlayPosition, String?) -> Void)?
    /// LAB: gemerkter Bildschirm (Display-UUID), nil = Automatisch (Fokus-Bildschirm beim Aufwachen, wie bisher).
    /// Ist er angeschlossen, taucht die Figur immer dort auf; fehlt er gerade, weicht sie auf den Fokus-Bildschirm aus,
    /// ohne die Angabe zu verwerfen. Wirkt sofort: sichtbar zieht das Panel direkt auf den neuen Bildschirm.
    var pinnedDisplayUUID: String? {
        didSet { if pinnedDisplayUUID != oldValue && !relocatingByMove { pinnedDisplayChanged() } }
    }
    /// Display-UUID eines Bildschirms. Standard: `displayUUID(of:)`; Prüfungen können eine Zuordnung nachstellen.
    var displayUUIDProvider: (NSScreen) -> String? = { OverlayController.displayUUID(of: $0) }
    /// Ist der gemerkte Bildschirm gerade angeschlossen? (nil gemerkt = true)
    var pinnedDisplayAvailable: Bool { pinnedDisplayUUID == nil || pinnedScreen() != nil }
    private var relocatingByMove = false
    private var moveMarker: MoveMarker?
    /// Ausgangsstelle (Position + Bildschirm) beim Lösen und aktuelles Ziel der Vorschau.
    private var moveOrigin: (position: OverlayPosition, displayID: CGDirectDisplayID?)?
    private(set) var moveTarget: MoveTarget?
    private var escMonitors: [Any] = []
    private var lastEscConsumedUptime = -1.0
    /// LAB Notch: Notch je Bildschirm. Standard: echte Erkennung; Grafiktest/Prüfungen können eine MacBook-Notch nachstellen.
    var notchProvider: (NSScreen) -> NotchGeometry? = { NotchGeometry.of($0) } {
        didSet { if presence != .hidden { placeOnCurrentScreen(display: true) } }
    }
    func notch(for screen: NSScreen?) -> NotchGeometry? { screen.flatMap { notchProvider($0) } }
    /// Notch des Bildschirms, auf dem das Panel gerade sitzt (nil = keine Notch).
    var currentNotch: NotchGeometry? { notch(for: window.screen ?? fallbackScreen()) }
    /// Panelrahmen auf einem Bildschirm, Notch berücksichtigt (nur `oben-mitte` sitzt dann unter der Notch).
    func frame(on screen: NSScreen?, position p: OverlayPosition) -> NSRect {
        OverlayController.targetFrame(in: screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900), position: p, notch: notch(for: screen), figureSize: figureSize)
    }
    /// Notch-Modus der Figur (Taille in die Notch, Kontaktschatten) nur bei `oben-mitte` auf einem Notch-Bildschirm.
    private func applyNotchMode(_ screen: NSScreen?) {
        let n = position == .obenMitte ? notch(for: screen) : nil
        sim.notchWidthPoints = n.map { Double($0.width) } ?? 0
    }

    /// Liefert Pegel/Silbe/Tilt sowie Wut/Flüstern (Audio oder synthetische Demo). Wird nur während sichtbarer Frames aufgerufen.
    var levelProvider: () -> (level: Double, syllable: Double, tilt: Double, anger: Double, whisper: Double) = { (0, 0, 0, 0, 0) }
    /// Freie 3D-Stile: eigener Stimm-Kanal (ungeklemmte Lautheit, 3 Bänder, flinkes Flüstern). nil -> `levelProvider` wie bisher.
    /// Der klassische Pfad nutzt ausschließlich `levelProvider`.
    var freeVoiceProvider: (() -> FreeVoiceInput?)?
    var scriptedPointer: (() -> ScriptedPointer?)?
    /// PNG-Ausgaben für die nächsten Figur-Frames, je Frame eine (Grafiktest).
    var pendingCaptures: [URL] = []
    var onHidden: (() -> Void)?

    // MARK: LAB Optik & Durchklick

    /// Durchklick-Modus: Klicks, Ziehen und Markieren gehen durch die Figur auf das Fenster dahinter. Mit gehaltener ⌥-Taste
    /// über der Figur (oder während eines ⌥-Griffs/Umziehens) nimmt das Panel die Maus wie bisher an. `false` = unverändert.
    var clickThrough = false {
        didSet { if !clickThrough { clickGripArmed = false } }
    }
    var clickThroughHoverPeek = false
    /// Griff im Durchklick-Modus erlaubt: Druck begann mit ⌥ über der Figur (gilt bis zum Loslassen).
    private var clickGripArmed = false
    private var lastRawMouseDown = false
    /// Weicher Hover-Durchblick 0…1 (Durchklick-Modus, Zeiger über der Figur ohne ⌥).
    private(set) var hoverPeek = 0.0
    private var hoverPeekTarget = 0.0
    /// Sichtbarkeit wechselt (wake/verborgen): Besitzer startet/stoppt die Bildschirmaufnahme für die Götterspeise.
    var onPresenceChanged: ((Presence) -> Void)?
    /// Panelrahmen oder Bildschirm hat sich im sichtbaren Zustand geändert (Aufnahme-Ausschnitt nachziehen).
    var onPanelGeometryChanged: (() -> Void)?
    /// Die Menge eigener Fenster hat sich geändert (Ziel-Marke angelegt): Aufnahme-Filter nachziehen, BEVOR sie sichtbar wird.
    var onOwnWindowsChanged: (() -> Void)?

    /// Ziel-Marke anlegen (unsichtbar, mit Fensternummer), damit sie schon im ersten Aufnahme-Filter ausgeschlossen ist.
    /// Meldet eine neue Fenstermenge sofort, noch bevor die Marke je gezeigt wird.
    private func ensureMoveMarker() {
        guard moveMarker == nil else { return }
        moveMarker = MoveMarker()
        onOwnWindowsChanged?()
    }

    /// Lichtquelle, Götterspeise-Effekt und Gel-Dichte (wirken sofort auf den nächsten Frame).
    func applyOptics(lightMode: LightMode, jellyEnabled: Bool, jellyStrength: Double, bezelShadow: BezelShadowConfig = .standard) {
        renderer.optics.bezelShadow = bezelShadow
        renderer.optics.lightMode = lightMode
        renderer.optics.jellyEnabled = jellyEnabled
        renderer.optics.jellyStrength = jellyStrength
        // Freie Lichtbrechung liest denselben Live-Hintergrund unabhängig vom klassischen Götterspeise-Schalter.
        if !jellyEnabled && !figureStyle.usesBackdropCapture { renderer.backdrop = nil }
    }

    /// Eigene Fenster (Overlay-Panel, Ziel-Marke), die eine Bildschirmaufnahme ausschließen muss.
    var ownWindowIDs: [CGWindowID] {
        var ids: [CGWindowID] = []
        if window.windowNumber > 0 { ids.append(CGWindowID(window.windowNumber)) }
        if let m = moveMarker?.windowNumber, m > 0 { ids.append(CGWindowID(m)) }
        if let l = micLabel?.windowNumber, l > 0 { ids.append(CGWindowID(l)) }   // Mikrofon-Warnung: Label nie mitbrechen
        return ids
    }
    /// Bildschirm, auf dem das Panel gerade sitzt (Aufnahme-Quelle).
    var panelScreen: NSScreen? { window.screen ?? fallbackScreen() }

    /// Durchklick-Modus, Teil 1 (vor `applyInput`): welcher Tastenzustand bei der Figur ankommt. Ein Griff braucht einen
    /// Druck, der mit ⌥ über der Figur beginnt; ein laufender Griff oder ein Umziehen behält die Maus bis zum Loslassen.
    /// Aus: unverändert der echte Zustand. Rein rechnerisch (prüfbar ohne Fenster).
    static func clickThroughInput(enabled: Bool, mouseDown: Bool, wasMouseDown: Bool, optionDown: Bool, overBody: Bool,
                                  gripActive: Bool, moving: Bool, armed: Bool) -> (simMouseDown: Bool, armed: Bool) {
        guard enabled else { return (mouseDown, false) }
        var a = armed
        if !mouseDown { a = false } else if !wasMouseDown { a = optionDown && overBody }
        return (mouseDown && (a || gripActive || moving), a)
    }

    /// Durchklick-Modus, Teil 2 (nach `applyInput`): nimmt das Panel die Maus an, und soll die Figur durchscheinen?
    /// Aus: wie bisher (`ignoresMouseEvents = !interactive`, kein Durchblick).
    static func clickThroughWindow(enabled: Bool, hoverPeekEnabled: Bool = false, interactive: Bool, optionDown: Bool, overBody: Bool, pointerDown: Bool,
                                   moving: Bool) -> (ignoresMouse: Bool, peekTarget: Double) {
        guard enabled else { return (!interactive, 0) }
        let engaged = moving || pointerDown || (optionDown && overBody)
        return (!engaged, hoverPeekEnabled && overBody && !engaged ? 1 : 0)
    }

    init(renderer: BubbleRenderer, colorId: Int) {
        self.renderer = renderer
        self.colorId = colorId
        let size = OverlayController.windowSize
        window = OverlayPanel.make(size: size)
        root = NSView(frame: NSRect(origin: .zero, size: size))
        view = OverlayMetalView(frame: NSRect(origin: .zero, size: size), device: renderer.device)
        super.init()

        view.colorPixelFormat = BubbleRenderer.drawableFormat
        view.depthStencilPixelFormat = .invalid
        view.sampleCount = 1
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.framebufferOnly = true
        view.autoResizeDrawable = true
        view.enableSetNeedsDisplay = false
        view.isPaused = true                      // Start: verborgen, kein Display-Link
        view.wantsLayer = true
        view.delegate = self
        view.controller = self
        root.wantsLayer = true
        root.addSubview(view)
        window.contentView = root
        configureLayer()

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screenParametersChanged()
        })
        observePanel()
        // Schreibtisch-Wechsel: verborgen nur gezählt (Zero-Idle), sichtbar Space-Zuordnung prüfen und heilen.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in
            self?.activeSpaceChanged()
        }
    }

    deinit {
        for o in observers + panelObservers { NotificationCenter.default.removeObserver(o) }
        if let o = spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
    }

    /// Nur das eigene Panel. Der Bildschirmwechsel setzt das sichtbare Panel an dieselbe Kante/Ecke des neuen Bildschirms,
    /// aber nur, wenn der Rahmen abweicht (der Zielrahmen liegt auf demselben Bildschirm -> keine Rückkopplung).
    private func observePanel() {
        let nc = NotificationCenter.default
        for o in panelObservers { nc.removeObserver(o) }
        panelObservers = [
            nc.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                self?.panelScreenChanged()
            },
            nc.addObserver(forName: NSWindow.didChangeBackingPropertiesNotification, object: window, queue: .main) { [weak self] _ in
                self?.panelBackingChanged()
            }
        ]
    }

    private func configureLayer() {
        view.layer?.isOpaque = false
        if let ml = view.layer as? CAMetalLayer {
            ml.isOpaque = false
            ml.colorspace = CGColorSpace(name: CGColorSpace.sRGB)   // wie der sRGB-Canvas des Originals
        }
    }

    // MARK: Steuerung

    /// Einziger Weg, die Figur zu zeigen: expliziter Aktivitätsbeginn (`speaking`/`thinking`). `.none` lässt sie abtauchen.
    func setDrive(_ requested: BubbleSim.Drive) {
        // Frei schwebend gibt es kein Bauch-Halten: die Figur bleibt im Zero-Idle, auch wenn noch Dateien in der Ablage liegen.
        let newDrive: BubbleSim.Drive = requested == .holding && !figureStyle.supportsBellyTray ? .none : requested
        guard newDrive != drive else { return }
        if newDrive != .none {
            leavingWakeZone = false
            spaceDuckEndedByIdle = false
        } else if drive == .holding && !leavingWakeZone {
            consumeDragPasteboard()
        }
        drive = newDrive
        if micWarningRunning && OverlayController.driveEndsMicWarning(newDrive) { cancelMicrophoneWarning() }
        if newDrive != .none {
            if presence == .hidden {
                wake()
            } else {
                presence = .visible
            }
            sim.setDrive(newDrive)
            if isFreeFloating { ensureFreeSim().setDrive(newDrive) }
        } else {
            // Aktivität endet während des Space-Duck: kein Wiederauftauchen (auch nicht für eine Abschluss-Reaktion),
            // normales Abtauchen in den Ruhezustand.
            if sim.spaceDucking { stats.spaceDuckAborts += 1; sim.cancelReaction(); spaceDuckEndedByIdle = true }
            if let fs = freeSim, fs.ducking { stats.spaceDuckAborts += 1; fs.ducking = false; fs.cancelReaction(); spaceDuckEndedByIdle = true }
            spaceDuckBottomSince = 0
            sim.setDrive(.none)
            freeSim?.setDrive(.none)
            if presence == .visible { presence = .diving }
        }
        forceInputTick = true
    }

    /// LAB: kurze Abschluss-Reaktion ("Aha!" / "Hä?") vor dem Abtauchen. Nur wenn die Figur gerade zu sehen ist;
    /// verzögert nichts außerhalb der Figur. Ein neuer Antrieb (`setDrive(.speaking)`) bricht sie sofort ab.
    func playReaction(_ reaction: BubbleSim.Reaction) {
        guard presence != .hidden else { return }
        // Aktivität endete mitten im Space-Duck: kein Hochploppen für eine nachgereichte Reaktion, weiter in den Ruhezustand.
        if spaceDuckEndedByIdle { stats.spaceDuckReactionsSuppressed += 1; return }
        if isFreeFloating {
            // 3D-Stile haben kein Gesichts-Repertoire für „Aha!“/„Hä?“: ein kurzes Ausbubbeln beim „Aha!“, sonst nichts.
            // Flache Stile: heller Impuls bzw. zwei zögernde Impulse, erst danach tauchen sie ab.
            freeSim?.startReaction(reaction)
            forceInputTick = true
            return
        }
        sim.startReaction(reaction)
        forceInputTick = true
    }

    /// LAB: laufende Reaktion sofort beenden (z. B. sobald ein neues Diktat das Mikrofon anfordert).
    func cancelReaction() {
        sim.cancelReaction()
        freeSim?.cancelReaction()
    }

    // MARK: Mikrofon-Warnung

    private var micLabel: MicrophoneWarningOverlay?
    /// Label für die laufende Warnung schon gesetzt (einmal je Warnung, an die Zielpose der Figur).
    private var micLabelPlaced = false
    private var micWarningRunning = false
    private(set) var micWarningCount = 0
    private(set) var micWarningCancels = 0
    /// Nur Prüfungen: das Label-Panel der Warnung (nil, solange nie gewarnt wurde).
    var testOnlyMicLabel: MicrophoneWarningOverlay? { micLabel }

    /// Welcher neue Antrieb eine laufende Mikrofon-Warnung beendet: nur ein neues Diktat (`speaking`). `thinking` (gerettete
    /// Sprache wird transkribiert), `holding` und `none` (Diktat vorbei, blockierter Start) lassen sie bis zum Ablauf stehen;
    /// die Warnung hält die Figur dafür selbst oben und lässt sie danach normal abtauchen.
    static func driveEndsMicWarning(_ drive: BubbleSim.Drive) -> Bool { drive == .speaking }

    /// Läuft gerade eine Mikrofon-Warnung (Kreuz bzw. Label noch zu sehen)?
    var microphoneWarningActive: Bool { micWarningRunning }

    /// Zeigt kurz (`duration`, Standard ≈ 3,1 s) die Mikrofon-Warnung: großes rotes Kreuz auf dem Gesicht (Klassisch, Samt-Blume)
    /// bzw. mittig auf der Figur (übrige freie Stile) und ein kleines, nicht klickbares Label mit `text` direkt an der Bubble.
    /// Verborgen taucht die Figur dafür auf, danach taucht sie wie gewohnt ab (Zero-Idle: pausierte Ansicht, Label per orderOut,
    /// kein Timer). Kein Fokus-Klau. Ein neues Diktat (`setDrive(.speaking)`) bricht die Warnung sofort ab.
    func showMicrophoneWarning(text: String, duration: TimeInterval = BubbleSim.micWarningDuration) {
        let label = micLabel ?? MicrophoneWarningOverlay()
        micLabel = label
        if label.prepare() { onOwnWindowsChanged?() }   // neue Fensternummer: vor dem Aufwachen in den Aufnahme-Ausschluss
        label.hide()
        label.setText(text)
        micLabelPlaced = false
        micWarningRunning = true
        micWarningCount += 1
        if presence == .hidden {
            wake()
        } else {
            presence = .visible
        }
        sim.startMicWarning(duration: duration)
        if isFreeFloating { ensureFreeSim().startMicWarning(duration: duration) }
        forceInputTick = true
    }

    /// Warnung sofort beenden (neues Diktat): Kreuz weg, Label per orderOut weg; die Figur folgt dem aktuellen Antrieb.
    func cancelMicrophoneWarning() {
        guard micWarningRunning else { return }
        micWarningCancels += 1
        endMicWarning()
        sim.cancelMicWarning()
        freeSim?.cancelMicWarning()
    }

    private func endMicWarning() {
        micWarningRunning = false
        micLabelPlaced = false
        micLabel?.hide()
    }

    /// Ab dieser Kreuz-Deckkraft wird das Label gesetzt. Die Figur taucht dann noch auf (Klassisch) bzw. wächst noch aus
    /// der Mitte (freie Stile); die Lage richtet sich deshalb nach der Zielpose, nie nach dem Stand dieses Frames.
    static let micLabelPlaceAlpha = 0.02

    /// Kopf der klassischen Figur in ihrer voll aufgetauchten Zielpose als Hüllrechteck in Bildschirm-Punkten
    /// (`panel` = Rahmen der Ansicht). Das Label bleibt dort stehen, wo der Kopf nach dem Auftauchen ist.
    static func micWarningFigureRect(classic sim: BubbleSim, panel f: NSRect) -> NSRect {
        let h = sim.surfacedHeadClient
        let r = CGFloat(h.radius * 1.02)
        let cx = f.minX + CGFloat(h.x), cy = f.maxY - CGFloat(h.y)
        return NSRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)
    }

    /// Voll eingeblendete freie Figur als Hüllrechteck in Bildschirm-Punkten (`panel` = Rahmen der Ansicht).
    static func micWarningFigureRect(free fs: FreeBubbleSim, panel f: NSRect) -> NSRect {
        let r = CGFloat(max(24, fs.visibleExtentPoints))
        return NSRect(x: f.midX - r, y: f.midY - r, width: 2 * r, height: 2 * r)
    }

    /// Im draw()-Takt (kein eigener Timer): Label einmal an die Zielpose der Figur setzen, Deckkraft mit dem Kreuz führen,
    /// nach dem Ausblenden per orderOut verbergen.
    private func updateMicWarningLabel(crossAlpha: Double, active: Bool) {
        guard micWarningRunning, let label = micLabel else { return }
        if !active {
            endMicWarning()
            return
        }
        if !micLabelPlaced {
            guard crossAlpha > OverlayController.micLabelPlaceAlpha else { return }
            let visible = (window.screen ?? panelScreen)?.visibleFrame ?? contentFrame
            let figure: NSRect, sides: [MicrophoneWarningPlacement.Side]
            if isFreeFloating, let fs = freeSim {
                figure = OverlayController.micWarningFigureRect(free: fs, panel: contentFrame)
                sides = MicrophoneWarningPlacement.freeSides
            } else {
                figure = OverlayController.micWarningFigureRect(classic: sim, panel: contentFrame)
                sides = MicrophoneWarningPlacement.sides(for: position)
            }
            label.place(figure: figure, sides: sides, visible: visible, alpha: CGFloat(crossAlpha))
            micLabelPlaced = true
            return
        }
        label.setAlpha(CGFloat(crossAlpha))
    }

    /// Panelrahmen an der gewählten Kante/Ecke des Bildschirms (ganzer Bildschirmrahmen, wie bisher für unten rechts).
    static func targetFrame(on screen: NSScreen?, position: OverlayPosition = .standard) -> NSRect {
        targetFrame(in: screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900), position: position, notch: NotchGeometry.of(screen))
    }

    /// `notch`: auf einem Notch-Bildschirm sitzt `oben-mitte` bündig unter der Notch (waagrecht auf die Notch-Mitte).
    /// Der Rahmen ist das ganzzahlige FENSTER (Oberkante `panelTop`); die MTKView darin endet genau an der Notch-Unterkante
    /// (`contentInset`), so ragt nichts in die Menüleiste links/rechts der Notch und es bleibt kein Spalt. Alle anderen Positionen
    /// und Bildschirme ohne Notch: unverändert.
    static func targetFrame(in screenFrame: NSRect, position: OverlayPosition, notch: NotchGeometry? = nil, figureSize: FigureSize = .medium) -> NSRect {
        let size = OverlayController.windowSize(for: position, figureSize: figureSize)
        if position == .obenMitte, let n = notch {
            let left = n.midX - size.width / 2
            return NSRect(x: figureSize == .medium ? left.rounded() : left, y: n.panelTop - size.height, width: size.width, height: size.height)
        }
        let x: CGFloat, y: CGFloat
        switch position.edgeX {
        case 1: x = screenFrame.maxX - size.width
        case -1: x = screenFrame.minX
        default: x = (screenFrame.midX - size.width / 2).rounded()
        }
        switch position.edgeY {
        case -1: y = screenFrame.minY
        case 1: y = screenFrame.maxY - size.height
        default: y = (screenFrame.midY - size.height / 2).rounded()
        }
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Erwarteter Rahmen auf dem aktuellen Panel-Bildschirm (Diagnose/Grafiktest).
    var expectedFrame: NSRect {
        let target = frame(on: window.screen ?? fallbackScreen(), position: position)
        return figureSize == .medium ? target : target.integral
    }
    var windowFrame: NSRect { window.frame }
    /// Sichtbarer Inhalt (MTKView) in globalen Koordinaten: das Fenster ohne den oberen `contentInset`.
    var contentFrame: NSRect {
        view.frame.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
    }

    /// Setzt Fensterrahmen und MTKView-Rahmen. Mit Notch und gebrochener Notch-Kante endet die MTKView exakt an der
    /// Notch-Unterkante (das Fenster selbst kann AppKit nur ganzzahlig platzieren). true = Größe der MTKView geändert.
    @discardableResult
    private func applyPanelFrame(_ rect: NSRect, notch: NotchGeometry?, display: Bool) -> Bool {
        // AppKit platziert Fenster ganzzahlig. Die MTKView behält ihren exakten Maßstab im umschließenden Fenster.
        let outer = figureSize == .medium ? rect : rect.integral
        if window.frame != outer {
            window.setFrame(outer, display: display)
            if presence != .hidden { DispatchQueue.main.async { [weak self] in self?.onPanelGeometryChanged?() } }
        }
        let scale = NSScreen.screens.first { $0.frame.intersects(rect) }?.backingScaleFactor ?? window.backingScaleFactor
        let inset = position == .obenMitte ? (notch?.contentInset(scale: scale) ?? 0) : 0
        contentInset = inset
        let vf = NSRect(x: rect.minX - outer.minX, y: rect.minY - outer.minY, width: rect.width, height: rect.height - inset)
        guard view.frame != vf else { return false }
        view.frame = vf
        return true
    }

    private func positionChanged() {
        if sim.moving { cancelMove() }
        sim.position = position
        guard presence != .hidden else { return }   // verborgen: beim nächsten Einblenden frisch platziert
        guard !isFreeFloating else { return }       // frei schwebend: die Rand-Position gilt erst wieder bei „Klassisch“
        cancelSpaceDuck()                           // die Figur wächst an der neuen Stelle ohnehin frisch heraus
        // Auf demselben Bildschirm bleiben, nur Kante/Ecke wechseln; die Figur taucht an der neuen Stelle neu auf.
        let screen = window.screen ?? fallbackScreen()
        let rect = frame(on: screen, position: position)
        applyPanelFrame(rect, notch: notch(for: screen), display: false)
        applyNotchMode(screen)
        sim.layout(width: Double(view.bounds.width), height: Double(view.bounds.height))
        sim.restartEmergence()
        forceInputTick = true
        updateFrameRate()
    }

    // MARK: LAB: Umziehen per Weiterziehen

    /// Ziel beim Umziehen: eine der 8 Positionen auf einem Bildschirm (Index in der übergebenen Liste).
    struct MoveTarget: Equatable {
        let position: OverlayPosition
        let screenIndex: Int
        let screenFrame: NSRect
        /// Notch dieses Bildschirms (nil = keine): `oben-mitte` rastet dann unter der Notch ein.
        var notch: NotchGeometry? = nil
    }

    /// Bildschirm unter dem Punkt (globale Koordinaten, Ursprung unten links des Hauptbildschirms, auch negativ), sonst der
    /// nächstgelegene (Punkt in einer Lücke zwischen Bildschirmen). Rein rechnerisch.
    static func screenIndex(for point: NSPoint, in screens: [NSRect]) -> Int? {
        if let i = screens.firstIndex(where: { NSPointInRect(point, $0) }) { return i }
        func dist(_ r: NSRect) -> CGFloat {
            let dx = max(r.minX - point.x, 0, point.x - r.maxX), dy = max(r.minY - point.y, 0, point.y - r.maxY)
            return dx * dx + dy * dy
        }
        return screens.indices.min { dist(screens[$0]) < dist(screens[$1]) }
    }

    /// Nächstgelegene der 8 Positionen zum Punkt: Bildschirm im Drittel-Raster, die äußeren 8 Felder sind die 8 Positionen
    /// (Eckfeld -> Ecke, Kantenfeld -> Kantenmitte). Im Mittelfeld (keine Bildschirmmitte) gewinnt die nächste Kante.
    static func nearestPosition(to point: NSPoint, in screen: NSRect) -> OverlayPosition {
        let u = (point.x - screen.minX) / max(1, screen.width), v = (point.y - screen.minY) / max(1, screen.height)
        var col = u < 1.0 / 3 ? -1 : (u > 2.0 / 3 ? 1 : 0)
        var row = v < 1.0 / 3 ? -1 : (v > 2.0 / 3 ? 1 : 0)
        if col == 0 && row == 0 {
            let d = [(point.x - screen.minX, -1, 0), (screen.maxX - point.x, 1, 0), (point.y - screen.minY, 0, -1), (screen.maxY - point.y, 0, 1)]
            let e = d.min { $0.0 < $1.0 }!
            col = e.1; row = e.2
        }
        return OverlayPosition.allCases.first { $0.edgeX == col && $0.edgeY == row }!
    }

    static func moveTarget(for point: NSPoint, screens: [NSRect], notches: [NotchGeometry?] = []) -> MoveTarget? {
        guard let i = screenIndex(for: point, in: screens) else { return nil }
        return MoveTarget(position: nearestPosition(to: point, in: screens[i]), screenIndex: i, screenFrame: screens[i],
                          notch: i < notches.count ? notches[i] : nil)
    }

    /// Ankerpunkt einer Position an Kante/Ecke des Bildschirms (Mitte der Ziel-Leuchtmarke).
    /// Mit Notch sitzt der Anker von `oben-mitte` mittig an der Notch-Unterkante.
    static func anchorPoint(of position: OverlayPosition, in screen: NSRect, notch: NotchGeometry? = nil) -> NSPoint {
        if position == .obenMitte, let n = notch { return NSPoint(x: n.midX, y: n.bottomY) }
        return NSPoint(x: position.edgeX == 1 ? screen.maxX : (position.edgeX == -1 ? screen.minX : screen.midX),
                y: position.edgeY == 1 ? screen.maxY : (position.edgeY == -1 ? screen.minY : screen.midY))
    }

    /// Läuft gerade ein Umzieh-Vorgang (Figur gelöst, Taste noch gedrückt)?
    var isMoving: Bool { sim.moving }

    // MARK: Kontextmenü (Rechtsklick / ⌃-Klick auf die sichtbare Figur)

    /// Liefert das Kontextmenü (AppDelegate). nil oder kein Provider = kein Menü. Wird nur bei einem Treffer auf die Figur gefragt.
    var contextMenuProvider: (() -> NSMenu?)?

    /// Greift die Maus? Nur die linke Taste, und nicht zusammen mit ⌃ (⌃-Klick = Kontextmenü wie in jeder Mac-App).
    static func primaryButtonDown(pressedMouseButtons: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        (pressedMouseButtons & 1) != 0 && !modifiers.contains(.control)
    }

    /// Kontextmenü für einen Klick an diesem Bildschirmpunkt – nur, wenn die Figur sichtbar ist, gerade weder gegriffen noch
    /// umgezogen wird und der Punkt in ihrer Hitbox liegt. Ändert keinen Zustand der Figur (kein Griff, kein Umziehen, kein
    /// `onOptionDrag`) und berührt das Diktat nicht.
    func contextMenu(atScreenPoint g: NSPoint) -> NSMenu? {
        if isFreeFloating {
            // Frei schwebend: dasselbe Menü, Treffer auf die sichtbare Bubble, nie während eines freien Ziehens.
            guard !isFreeDragging, freeHits(globalPoint: g) else { stats.contextMenuMisses += 1; return nil }
            guard let menu = contextMenuProvider?() else { return nil }
            stats.contextMenuOpens += 1
            return menu
        }
        let f = contentFrame
        guard presence == .visible, !sim.moving, !sim.pointerDown,
              sim.hitsBody(clientX: Double(g.x - f.minX), clientY: Double(f.maxY - g.y)) else {
            stats.contextMenuMisses += 1
            return nil
        }
        guard let menu = contextMenuProvider?() else { return nil }
        stats.contextMenuOpens += 1
        return menu
    }
    /// LAB Umziehen + Diktier-Taste ⌥ Rechts: Zeiger liegt gerade über der sichtbaren Figur, greift sie oder zieht sie um.
    /// Ein ⌥-Druck in dieser Lage gehört dem Umziehen, nicht dem Diktat (AppDelegate: `HotkeyMonitor.shouldSwallowPress`).
    var pointerEngagedWithFigure: Bool {
        guard presence != .hidden else { return false }
        if isFreeFloating { return freePointerOver || freeGrab != nil }
        return sim.pointerOverBody || sim.pointerDown || sim.moving
    }
    /// LAB Umziehen: einmal je Griff gemeldet, sobald ⌥ als Umzieh-Taste dient (Griff mit gehaltener ⌥-Taste – auch wenn ⌥
    /// erst während des Ziehens dazukommt – oder Umziehen begonnen). AppDelegate entzieht dann einen gerade gehaltenen
    /// ⌥-Rechts-Diktierdruck dem Diktat (`HotkeyMonitor.absorbCurrentPress`).
    var onMovingChanged: ((Bool) -> Void)?
    var hotkeyHandlesEscape: (() -> Bool)?
    var onOptionDrag: (() -> Void)?
    private var optionDragSignalled = false
    var moveMarkerVisible: Bool { moveMarker?.isVisible ?? false }
    var moveMarkerFrame: NSRect? { moveMarker?.isVisible == true ? moveMarker?.frame : nil }
    /// Sichtbarer (beschnittener) Bereich der Marke in globalen Koordinaten.
    var moveMarkerContentFrame: NSRect? { moveMarker?.isVisible == true ? moveMarker?.contentFrame : nil }

    /// Esc während des Umziehens: Abbruch, Position bleibt. true = Esc gehörte dem Umziehen (auch wenn der eigene
    /// Tasten-Monitor es eben schon verarbeitet hat) – dann bricht Esc kein laufendes Diktat ab.
    @discardableResult
    func consumeEscapeForMove() -> Bool {
        if cancelMove(byEscape: true) { return true }
        return lastEscConsumedUptime > 0 && CACurrentMediaTime() - lastEscConsumedUptime < 0.3
    }

    /// Nur Belege/Prüfung: aktuelle Ziel-Marke als Bild (aus den eigenen Layern, keine Bildschirmaufnahme).
    func debugMarkerSnapshot() -> CGImage? { moveMarker?.isVisible == true ? moveMarker?.snapshot() : nil }

    /// Umziehen abbrechen (Esc oder Positionswechsel im Menü): Position bleibt. true = war aktiv.
    @discardableResult
    func cancelMove(byEscape: Bool = false) -> Bool {
        guard sim.cancelMove() else { return false }
        stats.moveCancels += 1
        if byEscape { lastEscConsumedUptime = CACurrentMediaTime() }
        endMoveFeedback()
        forceInputTick = true
        return true
    }

    private var screenFrames: [NSRect] { NSScreen.screens.map(\.frame) }
    private var screenNotches: [NotchGeometry?] { NSScreen.screens.map { notch(for: $0) } }

    private func beginMoveFeedback(at global: NSPoint) {
        stats.moveStarts += 1
        let current = window.screen ?? fallbackScreen()
        moveOrigin = (position, OverlayController.displayID(of: current))
        moveTarget = nil
        ensureMoveMarker()
        onMovingChanged?(true)
        installEscMonitors()
        updateMoveTarget(at: global)
    }

    private func isOrigin(_ t: MoveTarget) -> Bool {
        guard let o = moveOrigin, t.position == o.position else { return false }
        let screens = NSScreen.screens
        let id = t.screenIndex < screens.count ? OverlayController.displayID(of: screens[t.screenIndex]) : nil
        return id == o.displayID
    }

    private func updateMoveTarget(at global: NSPoint) {
        guard let t = OverlayController.moveTarget(for: global, screens: screenFrames, notches: screenNotches) else { return }
        guard t != moveTarget else { return }          // nur bei echtem Wechsel neu setzen: kein Flackern
        moveTarget = t
        stats.moveTargetChanges += 1
        if moveMarker?.show(position: t.position, screenFrame: t.screenFrame, notch: t.notch, colorId: colorId, customColor: customColor,
                            isOrigin: isOrigin(t), below: window.windowNumber) == true {
            stats.markerSpaceReasserts += 1
            onOwnWindowsChanged?()
        }
    }

    private func finishMove(at global: NSPoint) {
        let target = OverlayController.moveTarget(for: global, screens: screenFrames, notches: screenNotches) ?? moveTarget
        let backHome = target.map(isOrigin) ?? true   // vor endMoveFeedback (setzt die Ausgangsstelle zurück)
        endMoveFeedback()
        guard let t = target, !backHome else {
            // Zurück über der Ausgangsstelle losgelassen: alles bleibt, die Figur kommt dort wieder heraus.
            stats.moveReturns += 1
            sim.arrive(relocated: false)
            return
        }
        let screens = NSScreen.screens
        let screen = t.screenIndex < screens.count ? screens[t.screenIndex] : nil
        targetDisplayID = OverlayController.displayID(of: screen)
        let uuid = screen.flatMap { displayUUIDProvider($0) }
        relocatingByMove = true
        position = t.position
        // Abgesetzt auf diesem Bildschirm: ab jetzt dort (auch bei gleicher Position auf einem anderen Bildschirm).
        if let u = uuid { pinnedDisplayUUID = u }
        relocatingByMove = false
        sim.position = t.position
        let rect = OverlayController.targetFrame(in: t.screenFrame, position: t.position, notch: t.notch, figureSize: figureSize)
        applyPanelFrame(rect, notch: t.notch, display: false)
        applyNotchMode(screen)
        sim.layout(width: Double(view.bounds.width), height: Double(view.bounds.height))
        sim.arrive(relocated: true)
        stats.moveCommits += 1
        updateFrameRate()
        forceInputTick = true
        onUserMoved?(t.position, uuid)
    }

    private func endMoveFeedback() {
        let wasMoving = moveOrigin != nil
        moveMarker?.hide()
        moveOrigin = nil
        moveTarget = nil
        removeEscMonitors()
        if wasMoving { onMovingChanged?(false) }
    }

    private func installEscMonitors() {
        guard escMonitors.isEmpty else { return }
        // Bei installiertem Hotkey gehört das Ereignis genau dessen Monitor (auch bei fehlender AX-Freigabe).
        let consume: (NSEvent) -> Bool = { [weak self] event in
            guard let self, self.hotkeyHandlesEscape?() != true, event.keyCode == 53, !event.isARepeat,
                  event.modifierFlags.intersection([.command, .control]).isEmpty else { return false }
            return self.cancelMove(byEscape: true)
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { _ = consume($0) }) { escMonitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { consume($0) ? nil : $0 }) { escMonitors.append(l) }
    }

    private func removeEscMonitors() {
        for m in escMonitors { NSEvent.removeMonitor(m) }
        escMonitors.removeAll()
    }

    static func displayID(of screen: NSScreen?) -> CGDirectDisplayID? {
        (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }

    /// Stabile Kennung eines Bildschirms (UUID-Text), nil wenn nicht ermittelbar.
    static func displayUUID(of screen: NSScreen?) -> String? {
        guard let id = displayID(of: screen) else { return nil }
        return displayUUID(ofDisplayID: id)
    }
    static func displayUUID(ofDisplayID id: CGDirectDisplayID) -> String? {
        guard let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, u) as String?
    }

    /// Bildschirm beim Aufwachen (rein rechnerisch): gemerkter Bildschirm, wenn angeschlossen, sonst der Fokus-Bildschirm.
    static func resolveScreen<S>(pinned: String?, screens: [S], uuidOf: (S) -> String?, focus: S?) -> S? {
        if let p = pinned, let s = screens.first(where: { uuidOf($0) == p }) { return s }
        return focus
    }

    /// Bildschirm mit Tastaturfokus (wie bisher), sonst der erste.
    private func focusScreen() -> NSScreen? { NSScreen.main ?? NSScreen.screens.first }

    /// Gemerkter Bildschirm, falls gerade angeschlossen.
    private func pinnedScreen() -> NSScreen? {
        guard let p = pinnedDisplayUUID else { return nil }
        return NSScreen.screens.first { displayUUIDProvider($0) == p }
    }

    /// Bildschirm für das nächste Einblenden: gemerkter (wenn angeschlossen), sonst Fokus-Bildschirm.
    private func wakeScreen() -> NSScreen? {
        OverlayController.resolveScreen(pinned: pinnedDisplayUUID, screens: NSScreen.screens, uuidOf: displayUUIDProvider, focus: focusScreen())
    }
    /// Diagnose/Prüfungen: Bildschirm, auf dem die Figur beim nächsten Aufwachen erscheint.
    var nextWakeScreen: NSScreen? { wakeScreen() }
    /// Display-UUID des Bildschirms, auf dem das Panel gerade sitzt.
    var currentDisplayUUID: String? { (window.screen ?? fallbackScreen()).flatMap { displayUUIDProvider($0) } }

    /// Menü „Bildschirm“ (oder Prüfung) hat den gemerkten Bildschirm geändert. Verborgen: gilt beim nächsten Aufwachen.
    /// Sichtbar: Panel sofort an dieselbe Position auf den neuen Bildschirm (inkl. Notch), Figur taucht dort neu auf.
    private func pinnedDisplayChanged() {
        guard presence != .hidden, let screen = wakeScreen() else { return }
        if sim.moving { cancelMove() }
        let current = window.screen ?? fallbackScreen()
        guard OverlayController.displayID(of: screen) != OverlayController.displayID(of: current) else { return }
        cancelSpaceDuck()
        targetDisplayID = OverlayController.displayID(of: screen)
        stats.pinnedRelocations += 1
        if isFreeFloating {
            guard freeGrab == nil else { return }
            placeFree(on: screen, display: false)
            forceInputTick = true
            updateFrameRate()
            onPanelGeometryChanged?()
            return
        }
        let rect = frame(on: screen, position: position)
        applyPanelFrame(rect, notch: notch(for: screen), display: false)
        applyNotchMode(screen)
        sim.layout(width: Double(view.bounds.width), height: Double(view.bounds.height))
        sim.restartEmergence()
        forceInputTick = true
        updateFrameRate()
    }

    /// Beim Einblenden ermittelter Zielbildschirm, falls noch angeschlossen, sonst der Fokus-Bildschirm.
    private func fallbackScreen() -> NSScreen? {
        if let id = targetDisplayID, let s = NSScreen.screens.first(where: { OverlayController.displayID(of: $0) == id }) { return s }
        return focusScreen()
    }

    /// Zielbildrate aus dem tatsächlichen Panel-Bildschirm (Fallback: Zielbildschirm). Verschiebt nichts.
    private func updateFrameRate() {
        let panel = window.screen
        let screen = panel ?? fallbackScreen()
        panelDisplayID = OverlayController.displayID(of: panel)
        frameRateSource = panel != nil ? "panel" : (screen != nil ? "fallback" : "none")
        screenMaximumFPS = screen?.maximumFramesPerSecond ?? 0
        let fps = max(60, screen?.maximumFramesPerSecond ?? 60)
        if view.preferredFramesPerSecond != fps {
            view.preferredFramesPerSecond = fps
            stats.frameRateUpdates += 1
        }
    }

    private func wake() {
        let now = CACurrentMediaTime()
        // Vor allem anderen: verlorene Space-Zuordnung (z. B. Schreibtisch 2) vor dem Zeigen ersetzen.
        if renewPanelIfOffActiveSpace() { onOwnWindowsChanged?() }
        // Zielbildschirm genau einmal je Einblenden ermitteln; danach zählt der tatsächliche Panel-Bildschirm.
        // LAB: gemerkter Bildschirm gewinnt (wenn angeschlossen), sonst wie bisher der Fokus-Bildschirm.
        let screen = wakeScreen()
        targetDisplayID = OverlayController.displayID(of: screen)
        if isFreeFloating {
            // Frei schwebend: an der freien Position im sichtbaren Bereich, weich einblenden (Präsenz 0 -> 1).
            renderer.prepareFreeStyles()
            ensureFreeSim().setDrive(freeDrive)
            placeFree(on: screen, display: false)
            freeGrab = nil
            freePointerOver = false
        } else {
            let rect = frame(on: screen, position: position)
            applyPanelFrame(rect, notch: notch(for: screen), display: false)
            applyNotchMode(screen)
            sim.layout(width: Double(view.bounds.width), height: Double(view.bounds.height))
        }
        // Im Original läuft die Uhr verborgen weiter; hier wird die verborgene Zeit beim Aufwachen nachgetragen.
        sim.advanceClock(by: now - hiddenSince)
        lastFrameTime = now
        inputAccumulator = 0
        forceInputTick = true
        frameGaps = FrameGapStats()
        presence = .visible
        stats.wakeCount += 1
        configureLayer()
        window.applySpaceConfiguration()
        window.orderFrontRegardless()
        updateFrameRate()      // erst jetzt meldet das Panel sicher seinen Bildschirm
        view.isPaused = false
        ensureMoveMarker()     // vor der ersten Aufnahme-Entscheidung: beide eigenen Fenster sind bekannt
        onPresenceChanged?(presence)
    }

    private func enterHidden() {
        endMicWarning()
        if !leavingWakeZone { consumeDragPasteboard() }
        if belly?.count == 0 { renderer.setBellyTiles([]) }
        endMoveFeedback()
        presence = .hidden
        view.isPaused = true
        window.ignoresMouseEvents = true
        window.orderOut(nil)
        renderer.releaseTransientResources()
        // Drawables erst nach dem laufenden draw()-Aufruf freigeben; nur wenn bis dahin nicht wieder aufgeweckt wurde.
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.presence == .hidden else { return }
            self.view.releaseDrawables()
        }
        sim.resetPointer()
        sim.incomingDragPoint = nil
        panelDragPoint = nil
        dropHover = false
        freeGrab = nil
        freePointerOver = false
        freeSim?.ducking = false
        freeSim?.setDragVelocity(x: 0, y: 0)
        optionDragSignalled = false
        clickGripArmed = false
        lastRawMouseDown = false
        hoverPeek = 0
        hoverPeekTarget = 0
        renderer.optics.hoverPeek = 0
        renderer.backdrop = nil
        pendingCaptures.removeAll()
        spaceDuckBottomSince = 0
        spaceDuckEndedByIdle = false
        hiddenSince = CACurrentMediaTime()
        stats.hideCount += 1
        stats.lastHideUptime = hiddenSince
        stats.inFlightCountedForHide = false
        onPresenceChanged?(.hidden)
        onHidden?()
    }

    /// Sofort verbergen ohne Animation (Ruhezustand, Beenden, Fehler). Hinterlässt keinen rendernden Zustand.
    func forceHide() {
        leavingWakeZone = false
        bellyDragWake = false
        approachPoint = nil
        panelDragPoint = nil
        sim.incomingDragPoint = nil
        dropHover = false
        belly?.endPull()
        if belly?.count == 0 { renderer.setBellyTiles([]) }
        drive = .none
        if sim.spaceDucking { stats.spaceDuckAborts += 1 }
        spaceDuckBottomSince = 0
        spaceDuckEndedByIdle = false
        sim.forceHidden()
        freeSim?.forceHidden()
        freeGrab = nil
        guard presence != .hidden else { consumeDragPasteboard(); return }
        pendingClear = true
        view.draw()          // ein einzelner Transparenz-Frame, dann Stopp
        pendingClear = false
        enterHidden()
    }

    // MARK: Schreibtische (Spaces)

    /// Schreibtisch gewechselt. Verborgen: nur zählen – kein Aufwachen, kein draw(), keine Aufnahme, kein Timer.
    /// Sichtbar/abtauchend: Panel und Ziel-Marke müssen auf dem neuen Space liegen; Aufnahme-Zustand idempotent nachziehen
    /// (die Götterspeise nimmt den ganzen Bildschirm auf und zeigt damit von selbst den neuen Schreibtisch).
    private func activeSpaceChanged() {
        stats.spaceChangeEvents += 1
        guard presence != .hidden else { return }
        // Space-Duck nur bei sichtbarer, aktiver und nicht angefasster Figur. Vor der Erneuerung gelesen: die entspannt einen
        // begonnenen Bauchgriff, der danach nicht mehr als Anfassen zählte.
        let active = presence == .visible && drive != .none
        let handling = isFreeFloating ? freeGrab != nil : userHandlingFigure
        let duck = active && !handling
        // Erst beide Fenster erneuern (Figur, dann Marke unter der neuen Figur), dann genau EINE Meldung mit der
        // vollständigen neuen Fensterliste (ein Filter-Nachzug statt zwei konkurrierender).
        var renewed = renewPanelIfOffActiveSpace()
        if moveMarker?.ensureOnActiveSpace(below: window.windowNumber) == true {
            stats.markerSpaceReasserts += 1
            renewed = true
        }
        if renewed { onOwnWindowsChanged?() }
        onPanelGeometryChanged?()
        if duck {
            beginSpaceDuck()
        } else if active {
            stats.spaceDuckSkips += 1
            if handling, let fs = freeSim, fs.ducking {
                stats.spaceDuckPopsInteraction += 1
                spaceDuckBottomSince = 0
                fs.ducking = false
            }
            // Griff/Drag während eines schon laufenden Duck: die Erneuerung oben hat den Griff evtl. schon gelöst, die Absicht
            // galt aber der Figur -> sofort abbrechen und wieder auftauchen, nicht weiter zum Boden.
            if handling && sim.spaceDucking {
                stats.spaceDuckPopsInteraction += 1
                spaceDuckBottomSince = 0
                sim.endSpaceDuck(pop: true)
            }
        }
    }

    // MARK: Space-Duck-and-Pop

    /// Figur oder Bauch werden gerade angefasst/bewegt, oder ein Datei-Drag läuft: dann nie aus der Hand abtauchen.
    private var userHandlingFigure: Bool {
        sim.pointerDown || sim.moving || belly?.pulledID != nil || belly?.draggingItemID != nil ||
            bellyDragWake || dropHover || externalDrag || panelDragPoint != nil
    }

    /// Läuft ein Space-Duck (abtauchend oder unten wartend)?
    var spaceDuckActive: Bool { isFreeFloating ? freeSim?.ducking == true : sim.spaceDucking }

    /// Schneller Rückzug in die Kante; Antrieb, Ausdruck, Bauch und Vorschau bleiben, der Display-Link läuft weiter.
    /// Ein weiterer Wechsel setzt Zeitpunkt und Boden-Zeit zurück: sie bleibt unten, bis der NEUESTE Schreibtisch frisch ist.
    private func beginSpaceDuck() {
        if spaceDuckActive { stats.spaceDuckRestarts += 1 } else { stats.spaceDucks += 1 }
        spaceDuckChangeMach = mach_absolute_time()
        spaceDuckBottomSince = 0
        if isFreeFloating { ensureFreeSim().ducking = true } else { sim.beginSpaceDuck() }
        forceInputTick = true
    }

    /// Ohne Wiederauftauch-Impuls beenden (Positions-/Bildschirmwechsel: dort wächst die Figur normal neu heraus).
    private func cancelSpaceDuck() {
        if let fs = freeSim, fs.ducking {
            stats.spaceDuckAborts += 1
            spaceDuckBottomSince = 0
            fs.ducking = false
        }
        guard sim.spaceDucking else { return }
        stats.spaceDuckAborts += 1
        spaceDuckBottomSince = 0
        sim.endSpaceDuck(pop: false)
    }

    /// Im draw()-Takt (kein eigener Timer): unten angekommen auf einen frischen Götterspeise-Frame warten (höchstens
    /// `spaceDuckFreshTimeout`), ohne Götterspeise/Aufnahme nach dem kurzen Boden-Moment direkt wieder auftauchen.
    private func updateSpaceDuck(now: CFTimeInterval) {
        guard sim.spaceDucking else { return }
        if userHandlingFigure {
            stats.spaceDuckPopsInteraction += 1
            spaceDuckBottomSince = 0
            sim.endSpaceDuck(pop: true)
            return
        }
        guard sim.spaceDuckAtBottom else { return }
        if spaceDuckBottomSince == 0 { spaceDuckBottomSince = now }
        let down = now - spaceDuckBottomSince
        guard down >= OverlayController.spaceDuckMinBottom else { return }
        let clock = renderer.optics.jellyEnabled ? backdropFrameClock?() : nil
        if let t = clock {
            if t >= spaceDuckChangeMach { stats.spaceDuckPopsFresh += 1 }
            else if down >= OverlayController.spaceDuckFreshTimeout { stats.spaceDuckPopsTimeout += 1 }
            else { return }
        } else {
            stats.spaceDuckPopsDirect += 1
        }
        stats.spaceDuckLastBottomMs = down * 1000
        spaceDuckBottomSince = 0
        sim.endSpaceDuck(pop: true)
    }

    /// Freier Stil: wie `updateSpaceDuck`, über die Präsenz der freien Simulation (ganz ausgeblendet = unten). Lichtbrechung wartet
    /// auf einen frischen Live-Hintergrund (höchstens `spaceDuckFreshTimeout`), die anderen Stile tauchen direkt wieder auf.
    private func updateFreeSpaceDuck(_ fs: FreeBubbleSim, now: CFTimeInterval) {
        guard fs.ducking else { return }
        if freeGrab != nil {
            stats.spaceDuckPopsInteraction += 1
            spaceDuckBottomSince = 0
            fs.ducking = false
            return
        }
        guard fs.duckAtBottom else { return }
        if spaceDuckBottomSince == 0 { spaceDuckBottomSince = now }
        let down = now - spaceDuckBottomSince
        guard down >= OverlayController.spaceDuckMinBottom else { return }
        let clock = figureStyle.usesBackdropCapture ? backdropFrameClock?() : nil
        if let t = clock {
            if t >= spaceDuckChangeMach { stats.spaceDuckPopsFresh += 1 }
            else if down >= OverlayController.spaceDuckFreshTimeout { stats.spaceDuckPopsTimeout += 1 }
            else { return }
        } else {
            stats.spaceDuckPopsDirect += 1
        }
        stats.spaceDuckLastBottomMs = down * 1000
        spaceDuckBottomSince = 0
        fs.ducking = false
    }

    /// Figuren-Panel nicht (mehr) auf dem aktiven Space: durch ein frisches Panel ersetzen (`OverlayPanel.renewed`).
    /// Sichtbar wird es sofort an derselben Stelle gezeigt. true = ersetzt; der Aufrufer meldet die neue Fensterliste
    /// (Aufnahme-Ausschluss). Synchron, ohne Timer; gesund (der Normalfall) nur eine Abfrage.
    private func renewPanelIfOffActiveSpace() -> Bool {
        guard !window.isOnActiveSpace else { return false }
        // Das alte Fenster schließt mitten in einer Mausgeste: dessen mouseUp/draggingExited kommen nie an. Einen begonnenen
        // Bauchgriff (vor der Auslöseschwelle) entspannt zurücklegen und Drop-Zustand lösen, sonst blieben sie hängen und
        // jeder nächste Griff würde abgelehnt. Ein laufender Datei-Drag (draggingItemID) bleibt unberührt.
        belly?.endPull()
        panelDragPoint = nil
        dropHover = false
        let old = window
        let wasVisible = old.isVisible
        window = OverlayPanel.renewed(old)
        observePanel()
        if wasVisible { window.orderFrontRegardless() }
        old.orderOut(nil)
        old.close()
        stats.spaceReasserts += 1
        return true
    }

    private func screenParametersChanged() {
        stats.screenParameterEvents += 1
        // Verborgen: nichts tun – Position und Bildrate werden beim nächsten Aufwachen frisch berechnet.
        guard presence != .hidden else { return }
        placeOnCurrentScreen(display: true)
    }

    /// Das Panel bleibt auf seinem Bildschirm (folgt nicht dem Tastaturfokus); übernommen werden dessen aktueller Rahmen
    /// und eine auftauchende/verschwindende Notch (z. B. Auflösung, Zuklappen).
    private func placeOnCurrentScreen(display: Bool) {
        let screen = window.screen ?? fallbackScreen()
        if isFreeFloating {
            if freeGrab == nil { placeFree(on: screen, display: display) }
            updateFrameRate()
            return
        }
        let rect = frame(on: screen, position: position)
        applyPanelFrame(rect, notch: notch(for: screen), display: display)
        applyNotchMode(screen)
        sim.layout(width: Double(view.bounds.width), height: Double(view.bounds.height))
        updateFrameRate()
    }

    /// Panel ist auf einen anderen Bildschirm gewechselt (z. B. durch das Verschieben oben oder Abstecken eines Displays).
    private func panelScreenChanged() {
        stats.screenChangeEvents += 1
        guard presence != .hidden else { return }
        if isFreeFloating {
            // Frei schwebend: beim Ziehen setzt das Ziehen selbst den Rahmen; sonst (z. B. Bildschirm abgesteckt) an der freien
            // Position im sichtbaren Bereich des neuen Bildschirms.
            if freeGrab == nil, let screen = window.screen { placeFree(on: screen, display: true) }
            updateFrameRate()
            onPanelGeometryChanged?()
            return
        }
        if let screen = window.screen {
            let n = notch(for: screen)
            if let rect = OverlayController.relocatedFrame(current: window.frame, screenFrame: screen.frame, position: position, notch: n, figureSize: figureSize) {
                applyPanelFrame(rect, notch: n, display: true)
                sim.layout(width: Double(view.bounds.width), height: Double(view.bounds.height))
                stats.screenRelocations += 1
            } else if applyPanelFrame(frame(on: screen, position: position), notch: n, display: true) {
                // Rahmen schon richtig, nur der Inhalts-Abstand unter der Notch hat sich geändert (andere Skalierung).
                sim.layout(width: Double(view.bounds.width), height: Double(view.bounds.height))
            }
        }
        // Notch-Modus folgt dem Bildschirm (MacBook-Display mit Notch <-> externer Monitor ohne).
        applyNotchMode(window.screen ?? fallbackScreen())
        updateFrameRate()
        onPanelGeometryChanged?()   // LAB Götterspeise: Aufnahme auf den neuen Bildschirm umsetzen
    }

    /// Zielrahmen an der gewählten Kante/Ecke des (neuen) Bildschirms oder nil, wenn das Panel schon exakt dort sitzt.
    /// Rein rechnerisch (prüfbar ohne Fenster); nil verhindert ein erneutes setFrame und damit jede Rückkopplung.
    static func relocatedFrame(current: NSRect, screenFrame: NSRect, position: OverlayPosition, notch: NotchGeometry? = nil, figureSize: FigureSize = .medium) -> NSRect? {
        let rect = targetFrame(in: screenFrame, position: position, notch: notch, figureSize: figureSize)
        let outer = figureSize == .medium ? rect : rect.integral
        return outer == current ? nil : rect
    }

    /// Nur Prüfwerkzeuge: das Figuren-Panel (Space-Konfiguration und WindowServer-Zuordnung lesen).
    var testOnlyPanel: OverlayPanel { window }

    /// Nur Prüfwerkzeuge: sichtbares Panel programmatisch versetzen (wie ein Verschieben auf einen anderen Bildschirm).
    func testOnlyMovePanel(to rect: NSRect) {
        guard presence != .hidden else { return }
        window.setFrame(rect, display: true)
    }

    /// Skalierung/Farbraum des Panel-Bildschirms geändert. Die Drawable-Größe passt MTKView selbst an
    /// (`autoResizeDrawable`, Layout dann über `drawableSizeWillChange`); hier nur die Zielbildrate nachziehen.
    private func panelBackingChanged() {
        stats.backingChangeEvents += 1
        guard presence != .hidden else { return }
        updateFrameRate()
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        sim.layout(width: Double(view.bounds.width), height: Double(view.bounds.height))
    }

    func draw(in view: MTKView) {
        stats.drawCallbacks += 1
        let now = CACurrentMediaTime()
        stats.lastDrawUptime = now

        if pendingClear {
            renderer.renderClear(in: view)
            return
        }
        guard presence != .hidden else {
            // Darf nicht vorkommen; falls doch, sofort wieder anhalten statt weiterzuzeichnen.
            let sinceHide = now - stats.lastHideUptime
            if stats.lastHideUptime > 0 && sinceHide >= 0 && sinceHide < OverlayController.inFlightWindow && !stats.inFlightCountedForHide {
                stats.inFlightCallbacksAtHide += 1
                stats.inFlightCountedForHide = true
            } else {
                stats.drawCallbacksWhileHidden += 1
            }
            stats.lastHiddenDrawDelayMs = sinceHide * 1000
            view.isPaused = true
            return
        }
        if isFreeFloating {
            drawFree(in: view, now: now)
            return
        }

        let timing = OverlayController.frameTiming(rawGap: now - lastFrameTime)
        lastFrameTime = now
        recordFrameGap(timing)
        let elapsed = timing.elapsed

        // Eingabe im 60-Hz-Raster des Originals (dort: 60-Hz-Timer), unabhängig von der Bildrate des Displays.
        inputAccumulator += elapsed
        if forceInputTick || inputAccumulator >= (1.0 / 60.0) - 0.002 {
            inputAccumulator = 0
            forceInputTick = false
            stats.inputTicks += 1
            let lv = levelProvider()
            var mouse: (x: Double, y: Double)
            var down: Bool
            var option: Bool
            let f = contentFrame   // Client-Koordinaten beziehen sich auf die MTKView (Oberkante = Notch-Unterkante)
            if let sp = scriptedPointer?() {
                mouse = (sp.x, sp.y)
                down = sp.down
                option = sp.optionDown
            } else {
                let m = NSEvent.mouseLocation
                mouse = (Double(m.x - f.minX), Double(f.maxY - m.y))
                // Nur die linke Taste ohne ⌃ greift: Rechtsklick und ⌃-Klick gehören dem Kontextmenü, nie dem Greifen/Umziehen.
                down = OverlayController.primaryButtonDown(pressedMouseButtons: NSEvent.pressedMouseButtons, modifiers: NSEvent.modifierFlags)
                // ⌥ links oder rechts (Hardware-Zustand, gilt auch, solange eine andere App vorn ist).
                option = NSEvent.modifierFlags.contains(.option)
            }
            // LAB Durchklick: ohne ⌥ gehen Klicks durch – die Figur sieht dann keinen Griff.
            // Treffer für den AKTUELLEN Ort (nicht den des vorigen Takts): Eintritt und ⌥-Druck im selben Takt greifen sofort.
            let world = sim.toWorld(mouse.x, mouse.y)
            let onItem = belly?.hit(SIMD2(world.x, world.y)) != nil
            let usingBelly = belly?.pulledID != nil || belly?.draggingItemID != nil
            let fileDrag = externalDrag || panelDragPoint != nil || dropHover || bellyDragWake
            let target = panelDragPoint ?? approachPoint.map { NSPoint(x: $0.x - f.minX, y: f.maxY - $0.y) }
            sim.incomingDragPoint = target.map { let w = sim.toWorld($0.x, $0.y); return SIMD2(w.x, w.y) }
            let rawDown = down
            if fileDrag || usingBelly || (!option && onItem && !sim.pointerDown) ||
                (lastRawMouseDown && !sim.pointerDown && !sim.moving) { down = false }
            let overNow = sim.hitsBody(clientX: mouse.x, clientY: mouse.y)
            let ct = OverlayController.clickThroughInput(enabled: clickThrough, mouseDown: down, wasMouseDown: lastRawMouseDown, optionDown: option,
                                                         overBody: overNow, gripActive: sim.pointerDown, moving: sim.moving,
                                                         armed: clickGripArmed)
            lastRawMouseDown = rawDown
            clickGripArmed = ct.armed
            let interactive = sim.applyInput(level: lv.level, syllable: lv.syllable, pitchTilt: lv.tilt,
                                             anger: lv.anger, whisper: lv.whisper,
                                             mouse: mouse, mouseDown: ct.simMouseDown, optionDown: option,
                                             calmHover: fileDrag || (belly?.count ?? 0) > 0, nowMs: now * 1000)
            // LAB Umziehen: ⌥ dient diesem Griff als Umzieh-Taste -> einmal melden (Schutz der Diktier-Taste ⌥ Rechts).
            if (sim.pointerDown && option) || sim.moving {
                if !optionDragSignalled {
                    optionDragSignalled = true
                    stats.optionDragSignals += 1
                    onOptionDrag?()
                }
            } else if !sim.pointerDown {
                optionDragSignalled = false
            }
            // LAB Umziehen: Zeiger in globalen Bildschirm-Koordinaten (gleicher Weg für echte und geskriptete Maus).
            let global = NSPoint(x: f.minX + CGFloat(mouse.x), y: f.maxY - CGFloat(mouse.y))
            switch sim.takeMoveEvent() {
            case .started: beginMoveFeedback(at: global)
            case .released: finishMove(at: global)
            case .none: if sim.moving { updateMoveTarget(at: global) }
            }
            let cw = OverlayController.clickThroughWindow(enabled: clickThrough, hoverPeekEnabled: clickThroughHoverPeek, interactive: interactive, optionDown: option,
                                                          overBody: sim.pointerOverBody, pointerDown: sim.pointerDown, moving: sim.moving)
            hoverPeekTarget = cw.peekTarget
            let ignores = fileDrag ? !(overNow || dropHover || bellyDragWake) : (cw.ignoresMouse && !onItem && !usingBelly)
            if window.ignoresMouseEvents != ignores {
                window.ignoresMouseEvents = ignores
            }
        }
        // LAB Hover-Durchblick: weich (≈ 0,15 s) zum Ziel, steht bei 0 still.
        if hoverPeek != hoverPeekTarget {
            hoverPeek += (hoverPeekTarget - hoverPeek) * min(1, elapsed * 9)
            if abs(hoverPeek - hoverPeekTarget) < 0.002 { hoverPeek = hoverPeekTarget }
        }
        renderer.optics.hoverPeek = hoverPeek

        updateSpaceDuck(now: now)
        // Volle Frame-Zeit in gleich großen Teilschritten ≤ 40 ms (vorher: Rest über 40 ms verworfen → Zeitlupe).
        let step = OverlayController.advance(sim, by: timing)
        stats.physicsSteps += 1
        stats.physicsCalls += step.physicsCalls
        stats.maxPhysicsCallsPerFrame = max(stats.maxPhysicsCallsPerFrame, step.physicsCalls)

        if step.settledHidden && sim.moving {
            // LAB Umziehen: Figur hat sich gelöst und ist abgetaucht; das Overlay bleibt bis zum Loslassen wach (Eingabe-Tick),
            // zeichnet aber nur Transparenz.
            renderer.renderClear(in: view)
            return
        }
        if step.settledHidden && drive == .none {
            // Abtauch-Animation fertig: letzter transparenter Frame, dann Render-Stopp und orderOut.
            renderer.renderClear(in: view)
            enterHidden()
            return
        }
        belly?.update(sim: sim, renderer: renderer, dt: elapsed)
        if sim.spaceDuckAtBottom {
            // Space-Duck unten: sauberer transparenter Frame (wie beim Umziehen); Simulation und Bauch laufen unsichtbar weiter.
            renderer.renderClear(in: view)
            return
        }
        let capture = pendingCaptures.isEmpty ? nil : pendingCaptures.removeFirst()
        if micWarningRunning { updateMicWarningLabel(crossAlpha: sim.micWarningCrossAlpha, active: sim.micWarningActive) }
        renderer.render(in: view, sim: sim, colorId: colorId, customColor: customColor, captureURL: capture)
    }

    // MARK: Freier Pfad (Etappe 2)

    /// Ein Frame eines freien Stils: Eingang (60-Hz-Raster), Zeiger/Ziehen, Space-Duck, Simulation, Rendern (nicht blockierend).
    /// Ausgeblendet und kein Diktat: letzter klarer Frame, Ziele frei, dann `enterHidden()` (MTKView pausiert, Zero-Idle).
    private func drawFree(in view: MTKView, now: CFTimeInterval) {
        stats.freeFrames += 1
        let fs = ensureFreeSim()
        let timing = OverlayController.frameTiming(rawGap: now - lastFrameTime)
        lastFrameTime = now
        recordFrameGap(timing)
        inputAccumulator += timing.elapsed
        if forceInputTick || inputAccumulator >= (1.0 / 60.0) - 0.002 {
            inputAccumulator = 0
            forceInputTick = false
            stats.inputTicks += 1
            if let v = freeVoiceProvider?() {
                fs.setVoice(v)
            } else {
                let lv = levelProvider()
                fs.applyInput(level: lv.level, syllable: lv.syllable, pitchTilt: lv.tilt, anger: lv.anger, whisper: lv.whisper)
            }
            freePointerTick(fs, now: now)
        }
        updateFreeSpaceDuck(fs, now: now)
        fs.step(timing.elapsed)
        stats.physicsSteps += 1
        if fs.isIdle && drive == .none {
            // Abtauchen fertig: klarer Frame (gibt die Ziele des freien Pfads frei), dann Render-Stopp und orderOut.
            renderer.renderFreeBubble(in: view, sim: fs, style: figureStyle, colorIndex: colorId, customColor: customColor,
                                      size: figureSize, backdrop: nil)
            enterHidden()
            return
        }
        pendingCaptures.removeAll()   // Grafiktest-PNGs gibt es nur für den klassischen Pfad
        if micWarningRunning { updateMicWarningLabel(crossAlpha: fs.micWarningCrossAlpha, active: fs.micWarningActive) }
        let backdrop = figureStyle.usesBackdropCapture ? renderer.acquireBackdropForFrame() : nil
        renderer.renderFreeBubble(in: view, sim: fs, style: figureStyle, colorIndex: colorId, customColor: customColor,
                                  size: figureSize, backdrop: backdrop)
    }

    /// Zeiger der freien Figur: Hover, Griff (Durchklick nur mit ⌥), Ziehen mit Klemmen in den `visibleFrame` des Bildschirms unter
    /// dem Zeiger, Antippen bei Klick ohne Ziehen, Maus-Annahme des Panels.
    private func freePointerTick(_ fs: FreeBubbleSim, now: CFTimeInterval) {
        let f = contentFrame
        let global: NSPoint, down: Bool, option: Bool
        if let gp = scriptedGlobalPointer?() {
            global = NSPoint(x: gp.x, y: gp.y); down = gp.down; option = gp.optionDown
        } else if let sp = scriptedPointer?() {
            global = NSPoint(x: f.minX + CGFloat(sp.x), y: f.maxY - CGFloat(sp.y)); down = sp.down; option = sp.optionDown
        } else {
            global = NSEvent.mouseLocation
            down = OverlayController.primaryButtonDown(pressedMouseButtons: NSEvent.pressedMouseButtons, modifiers: NSEvent.modifierFlags)
            option = NSEvent.modifierFlags.contains(.option)
        }
        let over = freeHits(globalPoint: global)
        let pressStart = down && !lastRawMouseDown
        lastRawMouseDown = down
        if var g = freeGrab {
            if down {
                updateFreeGrab(&g, fs, at: global, now: now)
                freeGrab = g
            } else {
                freeGrab = nil
                finishFreeGrab(g, fs)
            }
        } else if pressStart && over && presence == .visible {
            if !clickThrough || option {
                let screens = NSScreen.screens
                let startScreen = OverlayController.screenIndex(for: global, in: screens.map(\.frame)).map { screens[$0] }
                freeGrab = FreeGrab(start: global, offset: NSPoint(x: global.x - f.midX, y: global.y - f.midY),
                                    startDisplayID: OverlayController.displayID(of: window.screen ?? startScreen),
                                    lastPoint: global, lastTime: now)
                if option {
                    stats.freeOptionGrips += 1
                    if !optionDragSignalled { optionDragSignalled = true; stats.optionDragSignals += 1; onOptionDrag?() }
                }
            } else {
                stats.freeGripsRefused += 1
            }
        }
        if freeGrab == nil && !down { optionDragSignalled = false }
        freePointerOver = over
        hoverPeek = 0
        hoverPeekTarget = 0
        // Maus annehmen nur über der Figur (Durchklick: nur mit ⌥) oder während eines Griffs; sonst klickdurchlässig.
        let engaged = freeGrab != nil || (over && (!clickThrough || option))
        if window.ignoresMouseEvents == engaged { window.ignoresMouseEvents = !engaged }
    }

    private func updateFreeGrab(_ g: inout FreeGrab, _ fs: FreeBubbleSim, at p: NSPoint, now: CFTimeInterval) {
        let dt = now - g.lastTime
        if dt > 1e-4 {
            let vx = Double(p.x - g.lastPoint.x) / dt, vy = Double(p.y - g.lastPoint.y) / dt
            g.velocity = (g.velocity.x + (vx - g.velocity.x) * 0.5, g.velocity.y + (vy - g.velocity.y) * 0.5)
        }
        g.lastPoint = p
        g.lastTime = now
        if !g.moved && hypot(Double(p.x - g.start.x), Double(p.y - g.start.y)) >= 3 {
            g.moved = true
            stats.freeDragStarts += 1
        }
        guard g.moved else { return }
        fs.setDragVelocity(x: g.velocity.x, y: g.velocity.y)
        // Bildschirm unter dem Zeiger (auch über mehrere Bildschirme), Panel ganz in dessen sichtbarem Bereich.
        let screens = NSScreen.screens
        guard let i = OverlayController.screenIndex(for: p, in: screens.map(\.frame)) else { return }
        let side = CGFloat(FreeBubbleSim.panelSide(for: figureSize))
        let raw = NSRect(x: p.x - g.offset.x - side / 2, y: p.y - g.offset.y - side / 2, width: side, height: side)
        let rect = OverlayController.clampFreeFrame(raw, visible: screens[i].visibleFrame)
        let id = OverlayController.displayID(of: screens[i])
        if id != targetDisplayID { targetDisplayID = id }
        if window.frame != rect {
            window.setFrame(rect, display: false)
            if view.frame != NSRect(origin: .zero, size: rect.size) { view.frame = NSRect(origin: .zero, size: rect.size) }
            contentInset = 0
            // Aufnahme-Ausschnitt (Lichtbrechung) gedrosselt nachziehen; beim Loslassen exakt.
            if now - lastFreeGeometryPush >= 0.12 {
                lastFreeGeometryPush = now
                onPanelGeometryChanged?()
            }
        }
    }

    private func finishFreeGrab(_ g: FreeGrab, _ fs: FreeBubbleSim) {
        fs.setDragVelocity(x: 0, y: 0)
        guard g.moved else {
            fs.poke()
            stats.freePokes += 1
            return
        }
        let screen = window.screen ?? fallbackScreen()
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let f = window.frame
        let p = FreePosition.from(center: NSPoint(x: f.midX, y: f.midY), in: vis, panelSize: f.size)
        committingFreeDrag = true
        freePosition = p
        committingFreeDrag = false
        let endID = OverlayController.displayID(of: screen)
        var uuid: String?
        if endID != g.startDisplayID, let sc = screen, let u = displayUUIDProvider(sc) {
            // Auf einen anderen Bildschirm gezogen: dort taucht die Figur ab jetzt auf (wie beim Umziehen).
            uuid = u
            stats.freeDisplayChanges += 1
            relocatingByMove = true
            pinnedDisplayUUID = u
            relocatingByMove = false
        }
        targetDisplayID = endID
        stats.freeDragCommits += 1
        // Exakt an die gespeicherte Position (Rundung wie beim nächsten Aufwachen).
        placeFree(on: screen, display: false)
        updateFrameRate()
        onPanelGeometryChanged?()
        onFreeMoved?(p, uuid)
    }

    /// Nur Prüfungen: Zustand des freien Pfads.
    var testOnlyFreeGrabActive: Bool { freeGrab != nil }
    var testOnlyDrive: BubbleSim.Drive { drive }
    var testOnlyViewPaused: Bool { view.isPaused }
    var testOnlyRegisteredDragTypes: [NSPasteboard.PasteboardType] { view.registeredDraggedTypes }

    // MARK: Diagnose

    private func recordFrameGap(_ t: FrameTiming) {
        let ms = t.rawGap * 1000
        frameGaps.count += 1
        frameGaps.lastMs = ms
        frameGaps.maxMs = max(frameGaps.maxMs, ms)
        if ms > OverlayController.maxSimStep * 1000 { frameGaps.over40ms += 1 }
        if t.rawGap > t.elapsed {
            frameGaps.over100ms += 1
            frameGaps.droppedSimMs += (t.rawGap - t.elapsed) * 1000
        }
        frameGaps.ring[frameGaps.ringIndex] = ms
        frameGaps.ringIndex = (frameGaps.ringIndex + 1) % frameGaps.ring.count
        frameGaps.ringCount = min(frameGaps.ringCount + 1, frameGaps.ring.count)
    }

    /// Nur technische Zahlen. Wird nur auf Anforderung berechnet (Menü, SIGUSR1, Grafiktest), kein Logging je Frame.
    private var frameTimingDiagnostics: [String: Any] {
        let g = frameGaps
        let recent = Array(g.ring.prefix(g.ringCount)).sorted()
        let mean = recent.isEmpty ? 0 : recent.reduce(0, +) / Double(recent.count)
        func pct(_ p: Double) -> Double { recent.isEmpty ? 0 : recent[min(recent.count - 1, Int((Double(recent.count - 1) * p).rounded()))] }
        return [
            "panelDisplayID": Int(panelDisplayID ?? 0),          // 0 = Panel meldet keinen Bildschirm
            "targetDisplayID": Int(targetDisplayID ?? 0),
            "frameRateSource": frameRateSource,
            "screenMaximumFPS": screenMaximumFPS,
            "windowBackingScale": Double(window.backingScaleFactor),
            "frameRateUpdates": stats.frameRateUpdates,
            "screenParameterEvents": stats.screenParameterEvents,
            "screenChangeEvents": stats.screenChangeEvents,
            "backingChangeEvents": stats.backingChangeEvents,
            "screenRelocations": stats.screenRelocations,
            "physicsCalls": stats.physicsCalls,
            "maxPhysicsCallsPerFrame": stats.maxPhysicsCallsPerFrame,
            // Ungeklemmte draw()-Abstände seit dem letzten Einblenden (Callback-Takt, nicht präsentierte Bilder).
            "gapsSinceWake": g.count,
            "gapLastMs": g.lastMs,
            "gapMaxSinceWakeMs": g.maxMs,
            "gapsOver40msSinceWake": g.over40ms,
            "gapsOver100msSinceWake": g.over100ms,
            "droppedSimMsSinceWake": g.droppedSimMs,
            "recentGapCount": recent.count,
            "recentGapMeanMs": mean,
            "recentGapMedianMs": pct(0.5),
            "recentGapP95Ms": pct(0.95),
            "recentGapMaxMs": recent.last ?? 0,
            "recentCallbackHz": mean > 0 ? 1000 / mean : 0
        ]
    }

    /// Freie Stile: Simulation, Ziehen und Renderpfad (nur auf Anforderung).
    private var freeDiagnostics: [String: Any] {
        var d: [String: Any] = [
            "active": isFreeFloating,
            "styleSwitches": stats.styleSwitches,
            "frames": stats.freeFrames,
            "dragging": isFreeDragging,
            "dragStarts": stats.freeDragStarts,
            "dragCommits": stats.freeDragCommits,
            "displayChanges": stats.freeDisplayChanges,
            "pokes": stats.freePokes,
            "optionGrips": stats.freeOptionGrips,
            "gripsRefused": stats.freeGripsRefused,
            "placements": stats.freePlacements,
            "dropRejects": stats.freeDropRejects,
            "expectedFrame": isFreeFloating ? [Double(expectedFreeFrame.minX), Double(expectedFreeFrame.minY),
                                               Double(expectedFreeFrame.width), Double(expectedFreeFrame.height)] : [],
            "shadersReady": renderer.freeStylesReady
        ]
        if let fs = freeSim { d["sim"] = fs.debugSummary }
        if let p = renderer.freePath as? FreeBubbleRenderPath {
            let st = p.stats
            d["renderFrames"] = st.frames
            d["clearFrames"] = st.clearFrames
            d["idleFrames"] = st.idleFrames
            d["notReadyFrames"] = st.notReadyFrames
            d["hasTargets"] = p.hasTargets
            d["targetAllocations"] = st.targetAllocations
            d["targetReleases"] = st.targetReleases
            d["lastGPUms"] = st.lastGPUms
        }
        return d
    }

    var diagnostics: [String: Any] {
        let rs = renderer.stats
        return [
            "frameTiming": frameTimingDiagnostics,
            "presence": presence.rawValue,
            "position": position.rawValue,
            "figureStyle": figureStyle.rawValue,
            "freePosition": [Double(freePosition.x), Double(freePosition.y)],
            "free": freeDiagnostics,
            "colorId": colorId,
            "customColorHex": customColor.hex,
            "ownColorFrames": rs.ownColorFrames,
            "ownColorCompileMs": rs.ownColorCompileMs,
            "ownColorFallbackFrames": rs.ownColorFallbackFrames,
            "notch": currentNotch.map { [Double($0.minX), Double($0.maxX), Double($0.bottomY), Double($0.height)] } ?? [],
            "notchWidthPoints": sim.notchWidthPoints,
            "pinnedDisplayUUID": pinnedDisplayUUID ?? "automatisch",
            "pinnedDisplayAvailable": pinnedDisplayAvailable,
            "currentDisplayUUID": currentDisplayUUID ?? "",
            "pinnedRelocations": stats.pinnedRelocations,
            "contextMenuOpens": stats.contextMenuOpens,
            "contextMenuMisses": stats.contextMenuMisses,
            "contentInset": Double(contentInset),
            "windowFrame": [Double(window.frame.minX), Double(window.frame.minY), Double(window.frame.width), Double(window.frame.height)],
            "viewPaused": view.isPaused,
            "windowVisible": window.isVisible,
            "onActiveSpace": window.isOnActiveSpace,
            "windowNumber": window.windowNumber,
            "windowLevel": window.level.rawValue,
            "collectionBehavior": window.collectionBehavior.rawValue,
            "hidesOnDeactivate": window.hidesOnDeactivate,
            "spaceChangeEvents": stats.spaceChangeEvents,
            "spaceReasserts": stats.spaceReasserts,
            "markerSpaceReasserts": stats.markerSpaceReasserts,
            "spaceDucks": stats.spaceDucks,
            "spaceDuckActive": spaceDuckActive,
            "spaceDuckAtBottom": isFreeFloating ? freeSim?.duckAtBottom == true : sim.spaceDuckAtBottom,
            "micWarningActive": micWarningRunning,
            "micWarnings": micWarningCount,
            "micWarningCancels": micWarningCancels,
            "micLabelVisible": micLabel?.isVisible == true,
            "spaceDuckRestarts": stats.spaceDuckRestarts,
            "spaceDuckSkips": stats.spaceDuckSkips,
            "spaceDuckPopsFresh": stats.spaceDuckPopsFresh,
            "spaceDuckPopsTimeout": stats.spaceDuckPopsTimeout,
            "spaceDuckPopsDirect": stats.spaceDuckPopsDirect,
            "spaceDuckPopsInteraction": stats.spaceDuckPopsInteraction,
            "spaceDuckAborts": stats.spaceDuckAborts,
            "spaceDuckReactionsSuppressed": stats.spaceDuckReactionsSuppressed,
            "spaceDuckLastBottomMs": stats.spaceDuckLastBottomMs,
            "moveMarkerOnActiveSpace": moveMarker?.isOnActiveSpace ?? false,
            "bellyCount": belly?.count ?? 0,
            "bellyDragWake": bellyDragWake,
            "bellyPullActive": belly?.pulledID != nil,
            "bellyFrames": renderer.bellyFrames,
            "windowIgnoresMouse": window.ignoresMouseEvents,
            "clickThrough": clickThrough,
            "clickThroughHoverPeek": clickThroughHoverPeek,
            "hoverPeek": hoverPeek,
            "lightMode": renderer.optics.lightMode.rawValue,
            "jellyEnabled": renderer.optics.jellyEnabled,
            "jellyStrength": renderer.optics.jellyStrength,
            "jellyBackdrop": renderer.backdrop != nil,
            "jellyFrames": rs.jellyFrames,
            "backdropFrames": rs.backdropFrames,
            "moving": sim.moving,
            "moveTarget": moveTarget.map { "\($0.position.rawValue)@\($0.screenIndex)" } ?? "keins",
            "moveMarkerVisible": moveMarkerVisible,
            "escMonitorsInstalled": !escMonitors.isEmpty,
            "moveStarts": stats.moveStarts,
            "optionDragSignals": stats.optionDragSignals,
            "pointerEngagedWithFigure": pointerEngagedWithFigure,
            "moveCommits": stats.moveCommits,
            "moveReturns": stats.moveReturns,
            "moveCancels": stats.moveCancels,
            "moveTargetChanges": stats.moveTargetChanges,
            "preferredFPS": view.preferredFramesPerSecond,
            "drawableSize": [Int(view.drawableSize.width), Int(view.drawableSize.height)],
            "drawCallbacks": stats.drawCallbacks,
            "drawCallbacksWhileHidden": stats.drawCallbacksWhileHidden,
            "lastHiddenDrawDelayMs": stats.lastHiddenDrawDelayMs,
            "inFlightCallbacksAtHide": stats.inFlightCallbacksAtHide,
            "inputTicks": stats.inputTicks,
            "physicsSteps": stats.physicsSteps,
            "wakeCount": stats.wakeCount,
            "hideCount": stats.hideCount,
            "secondsSinceLastDraw": stats.lastDrawUptime > 0 ? CACurrentMediaTime() - stats.lastDrawUptime : -1,
            "renderedFrames": rs.renderedFrames,
            "symbolFrames": rs.symbolFrames,
            "clearFrames": rs.clearFrames,
            "commandBuffersCommitted": rs.commandBuffersCommitted,
            "skippedNoDrawable": rs.skippedNoDrawable,
            "renderTargetsAllocated": renderer.hasTargets,
            "targetAllocations": rs.targetAllocations,
            "targetReleases": rs.targetReleases,
            "capturesWritten": rs.capturesWritten,
            "lastFrameCPUms": rs.lastFrameCPUms,
            "lastGPUms": rs.lastGPUms,
            "maxGPUms": rs.maxGPUms,
            "sim": sim.debugSummary
        ]
    }
}

/// LAB: Ziel-Leuchtmarke beim Umziehen: weicher Gel-Schein mit pulsierendem Ring genau an der Kante/Ecke, an der die Figur
/// beim Loslassen einrastet. Eigenes, durchklickbares Panel; Core Animation, kein eigener Bildtakt. Existiert sichtbar nur
/// während des Ziehens, danach `orderOut` und alle Animationen entfernt (Zero-Idle).
final class MoveMarker {
    static let radius: CGFloat = 200
    /// Nur lesend für Prüfungen (Space-Konfiguration); ersetzt wird es ausschließlich hier.
    private(set) var panel: OverlayPanel
    /// Beschneidet die Marke exakt (auch auf halben Punkten) – das Panel selbst kann AppKit nur ganzzahlig platzieren.
    private let clip = CALayer()
    private let container = CALayer()
    private let glow = CAGradientLayer()
    private let ring = CAShapeLayer()
    private let ring2 = CAShapeLayer()
    private(set) var isVisible = false
    var frame: NSRect { panel.frame }
    /// Fensternummer des Marken-Panels (0 = noch nie gezeigt).
    var windowNumber: Int { panel.windowNumber }
    /// Sichtbarer Bereich (Clip) in globalen Koordinaten.
    private(set) var contentFrame: NSRect = .zero

    /// (Mittelton, heller Rand) je Farb-ID 0...5 wie das Menüleisten-Icon: Mint, Kobalt, Sonnengelb, Lava, SlimeGrün, Himbeere.
    /// Farb-ID 6 (eigene Farbe): aus `CustomBubbleColor.iconPalette`.
    private static let colors: [(CGColor, CGColor)] = {
        func c(_ r: Int, _ g: Int, _ b: Int) -> CGColor { CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }
        return [(c(15, 215, 180), c(170, 255, 235)), (c(60, 125, 250), c(170, 205, 255)), (c(255, 205, 30), c(255, 245, 160)),
                (c(255, 125, 15), c(255, 200, 90)), (c(115, 215, 40), c(215, 255, 130)), (c(240, 55, 135), c(255, 175, 215))]
    }()

    /// (Mittelton, heller Rand) der Marke; ungültige IDs wie Lava.
    static func colors(colorId: Int, customColor: CustomBubbleColor) -> (CGColor, CGColor) {
        if colorId == CustomBubbleColor.colorId {
            let p = customColor.iconPalette
            return (CGColor(srgbRed: p.mid.0, green: p.mid.1, blue: p.mid.2, alpha: 1), CGColor(srgbRed: p.light.0, green: p.light.1, blue: p.light.2, alpha: 1))
        }
        return colors[(0...5).contains(colorId) ? colorId : CustomBubbleColor.defaultColorId]
    }

    init() {
        // defer: false: das Fenster hat sofort eine Fensternummer (Ausschluss aus der Götterspeise-Aufnahme, bevor es erscheint).
        panel = OverlayPanel.make(size: NSSize(width: 10, height: 10))
        let v = NSView(frame: panel.contentLayoutRect)
        v.wantsLayer = true
        v.layer?.masksToBounds = true
        panel.contentView = v
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        glow.locations = [0, 0.42, 0.72, 1]
        ring.fillColor = nil
        ring.lineWidth = 5
        ring2.fillColor = nil
        ring2.lineWidth = 3
        ring2.lineDashPattern = [9, 8]
        container.addSublayer(glow)
        container.addSublayer(ring2)
        container.addSublayer(ring)
        clip.masksToBounds = true
        clip.addSublayer(container)
        v.layer?.addSublayer(clip)
    }

    /// Zeigt die Marke an der Kante/Ecke (ganzer Kreis um den Ankerpunkt, auf den Bildschirm beschnitten).
    /// `isOrigin` = Ausgangsstelle: neutral-weiß und schwächer („bleibt hier“).
    /// Mit Notch sitzt die Marke für `oben-mitte` an der Notch-Unterkante und wird dort hart beschnitten
    /// (nichts in der Menüleiste links/rechts der Notch).
    /// true = Panel wurde frisch angelegt (neue Fensternummer für den Aufnahme-Ausschluss).
    @discardableResult
    func show(position: OverlayPosition, screenFrame: NSRect, notch: NotchGeometry? = nil, colorId: Int,
              customColor: CustomBubbleColor = .standard, isOrigin: Bool, below windowNumber: Int) -> Bool {
        let renewed = !isVisible && !panel.isOnActiveSpace
        if renewed { renewPanel() }
        let R = MoveMarker.radius
        let a = OverlayController.anchorPoint(of: position, in: screenFrame, notch: notch)
        let square = NSRect(x: a.x - R, y: a.y - R, width: 2 * R, height: 2 * R)
        // Sichtbar exakt bis zur Clip-Kante (oben auf ganze Pixel ABgerundet, nie darüber); das Panel (ganze Punkte) umschließt das.
        let scale = NSScreen.screens.first { $0.frame == screenFrame }?.backingScaleFactor ?? 2
        var visible = square.intersection(MoveMarker.clipFrame(position: position, screenFrame: screenFrame, notch: notch))
        visible.size.height = max(0, floor(visible.maxY * scale + 1e-6) / scale - visible.minY)
        let rect = visible.integral
        let (mid, hi) = MoveMarker.colors(colorId: colorId, customColor: customColor)
        let base = isOrigin ? CGColor(gray: 1, alpha: 1) : mid
        let rim = isOrigin ? CGColor(gray: 1, alpha: 1) : hi
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(rect, display: false)
        let pf = panel.frame   // tatsächlicher (ganzzahliger) Panelrahmen
        clip.frame = CGRect(x: visible.minX - pf.minX, y: visible.minY - pf.minY, width: visible.width, height: visible.height)
        contentFrame = visible
        container.frame = CGRect(x: square.minX - visible.minX, y: square.minY - visible.minY, width: 2 * R, height: 2 * R)
        glow.frame = container.bounds
        glow.colors = [base.copy(alpha: isOrigin ? 0.32 : 0.80)!, base.copy(alpha: isOrigin ? 0.18 : 0.50)!,
                       base.copy(alpha: isOrigin ? 0.06 : 0.18)!, base.copy(alpha: 0)!]
        for (l, rr) in [(ring, 0.50 * R), (ring2, 0.74 * R)] {
            l.frame = container.bounds
            l.path = CGPath(ellipseIn: CGRect(x: R - rr, y: R - rr, width: 2 * rr, height: 2 * rr), transform: nil)
        }
        ring.strokeColor = rim.copy(alpha: isOrigin ? 0.55 : 1.0)
        ring2.strokeColor = rim.copy(alpha: isOrigin ? 0.30 : 0.75)
        container.removeAllAnimations()
        ring.removeAllAnimations()
        CATransaction.commit()

        // Kurzes Aufploppen bei jedem Zielwechsel, danach ruhiges Pulsieren des Rings (nur solange sichtbar).
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.55
        pop.toValue = 1.0
        pop.damping = 11
        pop.stiffness = 260
        pop.duration = pop.settlingDuration
        container.add(pop, forKey: "pop")
        let pulse = CABasicAnimation(keyPath: "transform.scale")
        pulse.fromValue = 0.92
        pulse.toValue = 1.06
        pulse.duration = 0.75
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        ring.add(pulse, forKey: "pulse")
        if !isVisible {
            panel.applySpaceConfiguration()
            panel.order(.below, relativeTo: windowNumber)
            isVisible = true
        }
        return renewed
    }

    var isOnActiveSpace: Bool { panel.isOnActiveSpace }

    /// Sichtbare Marke nicht auf dem aktiven Space: frisches Panel an derselben Stelle unter der Figur. true = ersetzt.
    func ensureOnActiveSpace(below windowNumber: Int) -> Bool {
        guard isVisible, !panel.isOnActiveSpace else { return false }
        renewPanel()
        panel.order(.below, relativeTo: windowNumber)
        return true
    }

    private func renewPanel() {
        let old = panel
        panel = OverlayPanel.renewed(old)
        old.orderOut(nil)
        old.close()
    }

    /// Sichtbarer Bereich der Marke: der Bildschirm, bei `oben-mitte` mit Notch nur unterhalb der Notch-Unterkante.
    static func clipFrame(position: OverlayPosition, screenFrame: NSRect, notch: NotchGeometry?) -> NSRect {
        guard position == .obenMitte, let n = notch else { return screenFrame }
        return NSRect(x: screenFrame.minX, y: screenFrame.minY, width: screenFrame.width, height: max(0, n.bottomY - screenFrame.minY))
    }

    func hide() {
        guard isVisible else { return }
        container.removeAllAnimations()
        ring.removeAllAnimations()
        panel.orderOut(nil)
        isVisible = false
    }

    /// Nur Belege/Prüfung: aktuelle Marke als Bild (Punkte × scale), ohne Bildschirmaufnahme.
    func snapshot(scale: CGFloat = 2) -> CGImage? {
        guard let root = panel.contentView?.layer else { return nil }
        let w = Int(panel.frame.width * scale), h = Int(panel.frame.height * scale)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        root.render(in: ctx)
        return ctx.makeImage()
    }
}

/// MTKView des Overlays mit Kontextmenü: Rechtsklick und ⌃-Klick fragen den Controller (Hitbox-Prüfung) und zeigen das native
/// Menü an der Mausposition. Linksklicks laufen unverändert weiter (Greifen/Umziehen liest den Tastenzustand selbst).
final class OverlayMetalView: MTKView, NSDraggingSource {
    weak var controller: OverlayController?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let w = window else { return nil }
        return controller?.contextMenu(atScreenPoint: w.convertPoint(toScreen: event.locationInWindow))
    }

    override func rightMouseDown(with event: NSEvent) {
        if let m = menu(for: event) { NSMenu.popUpContextMenu(m, with: event, for: self) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        if !event.modifierFlags.contains(.option), let c = controller, c.figureStyle.supportsBellyTray, let world = worldPoint(event),
           c.belly?.beginPull(world, sim: c.sim) == true { return }
        super.mouseDown(with: event)
    }

    private func clientPoint(_ location: NSPoint) -> NSPoint {
        let p = convert(location, from: nil)
        return NSPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)
    }

    private func worldPoint(_ event: NSEvent) -> SIMD2<Double>? {
        let p = clientPoint(event.locationInWindow)
        guard let w = controller?.sim.toWorld(p.x, p.y) else { return nil }
        return SIMD2(w.x, w.y)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let c = controller, let tray = c.belly, tray.pulledID != nil, let world = worldPoint(event) else {
            super.mouseDragged(with: event)
            return
        }
        guard let preview = tray.pull(to: world) else { return }
        let item = NSDraggingItem(pasteboardWriter: preview.url as NSURL)
        var frame = preview.clientFrame
        if !isFlipped { frame.origin.y = bounds.height - frame.maxY }
        item.setDraggingFrame(frame, contents: preview.image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        controller?.belly?.endPull()
        super.mouseUp(with: event)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        Self.outgoingOperations
    }
    static let outgoingOperations: NSDragOperation = [.copy, .generic, .link]

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        controller?.finishBellyDrag(success: !operation.isEmpty)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        controller?.dropOperation(types: sender.draggingPasteboard.types ?? [], mask: sender.draggingSourceOperationMask,
                                  at: clientPoint(sender.draggingLocation)) ?? []
    }
    override func draggingEnded(_ sender: NSDraggingInfo) { controller?.dragEnded() }
    override func draggingExited(_ sender: NSDraggingInfo?) { controller?.dragLeftBody() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !draggingUpdated(sender).isEmpty }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        controller?.receiveBelly(sender.draggingPasteboard) == true
    }
}
