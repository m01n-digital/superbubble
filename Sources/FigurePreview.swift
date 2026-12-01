import Cocoa
import Metal
import MetalKit

// Vorschau der Figur im Einstellungsfenster („Figur & Aussehen“): echte 3D-Metal-Figur in einem flachen Apple-Display.
// 100 % getrennt vom Desktop-Overlay: eigener BubbleRenderer, eigene BubbleSim-Instanzen, eigene MTKView. Das echte Overlay
// bleibt im Ruhezustand unberührt (kein Aufwachen, keine Render-Ziele).
//
// Zero-Idle: Die MTKView läuft nur, solange das Fenster sichtbar ist UND der Bereich „Figur & Aussehen“ gewählt ist.
// Sonst: `isPaused = true`, alle Vorschau-Timer gestoppt, `releaseTransientResources()` (keine Render-Ziele) und
// `releaseDrawables()`. Die Pipelines des Vorschau-Renderers bleiben nach der ersten Benutzung bestehen (keine Render-Ziele).

/// Eigener Metal-Renderer der Einstellungs-Vorschau (Farbporträts und Live-Figur), einmalig bei Bedarf angelegt.
final class FigurePreviewEngine {
    let renderer: BubbleRenderer
    private var portraits: [Int: CGImage] = [:]
    /// Eigene Farbe: nur das Porträt der zuletzt gewählten Wunschfarbe (beim Ziehen im Farbwähler wächst nichts an).
    private var customPortrait: (color: CustomBubbleColor, image: CGImage)?
    private(set) var portraitRenders = 0

    init(renderer: BubbleRenderer) { self.renderer = renderer }

    /// Legt den Vorschau-Renderer an (eigenes Metal-Gerät, Shader aus dem App-Bundle bzw. `shaderSource`).
    /// nil ohne Metal-Gerät oder bei Shader-Fehlern: die Oberfläche fällt dann ohne Absturz auf schlichte Flächen zurück.
    static func make(shaderSource: String? = nil) -> FigurePreviewEngine? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let source: String
        if let s = shaderSource { source = s } else {
            guard let url = Bundle.main.url(forResource: "Shaders", withExtension: "metal"),
                  let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            source = s
        }
        guard let r = try? BubbleRenderer(device: device, shaderSource: source) else { return nil }
        return FigurePreviewEngine(renderer: r)
    }

    // MARK: Farbporträts

    /// Seitenlänge eines Porträts in Pixeln (56 pt bei 2x).
    static let portraitPixels = 112

    /// Scharfes 2x-Porträt der Figur in einer Gel-Farbe (freundlicher Kopf, schwarzes Gesicht, Glanz, transparenter Grund).
    /// Einmalig gerendert und je Farbe gemerkt; Farb-ID 6 je Wunschfarbe (nur die letzte bleibt gemerkt).
    func portrait(colorId: Int, customColor: CustomBubbleColor = .standard) -> CGImage? {
        if colorId == CustomBubbleColor.colorId {
            if let c = customPortrait, c.color == customColor { return c.image }
            // Nie den Rückfall (nächste feste Farbe) als Porträt der eigenen Farbe merken: erst nach dem Übersetzen.
            guard renderer.ownColorReady else { renderer.prepareOwnColor(); return nil }
            guard let p = FigurePreviewEngine.renderPortrait(renderer: renderer, colorId: colorId, customColor: customColor) else { return nil }
            customPortrait = (customColor, p)
            portraitRenders += 1
            return p
        }
        if let p = portraits[colorId] { return p }
        guard let p = FigurePreviewEngine.renderPortrait(renderer: renderer, colorId: colorId) else { return nil }
        portraits[colorId] = p
        portraitRenders += 1
        return p
    }

    /// Kopf an der Kantenmitte unten (gerade, symmetrisch, Gesicht mittig), nah zugeschnitten.
    static func renderPortrait(renderer: BubbleRenderer, colorId: Int, customColor: CustomBubbleColor = .standard) -> CGImage? {
        let sim = BubbleSim()
        sim.position = .untenMitte
        sim.edgeContactShadow = false
        let panel = OverlayPosition.untenMitte.panelSize
        sim.layout(width: panel.width, height: panel.height)
        sim.setDrive(.speaking)
        FigurePreviewController.settle(sim, seconds: 2.2)
        let scale = 1.6
        let w = Int(panel.width * scale), h = Int(panel.height * scale)
        // Farbporträts immer im Standard-Look (unabhängig von Lichtquelle und Götterspeise der Vorschau).
        guard let full = renderer.renderOffscreen(sim: sim, colorId: colorId, customColor: customColor, width: w, height: h,
                                                  optics: .standard) else { return nil }
        // Ausschnitt um den Kopf (Client-Koordinaten der Simulation: Ursprung oben links, Punkte).
        let c = sim.toClient(sim.head.x, sim.head.y)
        let rPts = sim.r / (2 * sim.halfHeight / panel.height)
        let side = 2.3 * rPts
        let cx = c.x, cy = c.y + 0.30 * rPts
        let crop = CGRect(x: (cx - side / 2) * scale, y: (cy - side / 2) * scale, width: side * scale, height: side * scale).integral
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard let cut = full.cropping(to: crop) else { return nil }
        let n = portraitPixels
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cut, in: CGRect(x: 0, y: 0, width: n, height: n))
        return ctx.makeImage()
    }
}

/// MTKView der Vorschau: durchsichtig für Mausklicks (die Positionspunkte darunter bleiben immer erreichbar).
final class PreviewMetalView: MTKView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
}

/// Live-Figur der Vorschau: eigene Simulation, synthetische Pegel, Ausdrucks-Abläufe.
final class FigurePreviewController: NSObject, MTKViewDelegate {
    enum Expression: String, CaseIterable {
        case plappern, nachdenken, schreien, fluestern, aha, hae

        var title: String {
            switch self {
            case .plappern: return L10n.t("Plappern")
            case .nachdenken: return L10n.t("Nachdenken")
            case .schreien: return L10n.t("Schreien")
            case .fluestern: return L10n.t("Flüstern")
            case .aha: return L10n.t("Aha!")
            case .hae: return L10n.t("Hä?")
            }
        }
        /// Genau dieser Ausdruck als stumme Demo am echten Bildschirmrand.
        var realEdgeDemo: SettingsAction.Preview {
            switch self {
            case .plappern: return .plappern
            case .nachdenken: return .nachdenken
            case .schreien: return .schreien
            case .fluestern: return .fluestern
            case .aha: return .aha
            case .hae: return .hae
            }
        }
    }

    /// Bildschirm, den das Display darstellt (Punkte, MacBook-Seitenverhältnis) und seine Notch. Bewusst etwas kleiner als ein
    /// echtes 14-Zoll-Display, damit die Figur in der Vorschau gut sichtbar ist; Figur und Notch bleiben zueinander maßstabsgetreu.
    static let screenSize = NSSize(width: 1180, height: 766)
    static let notchSize = NSSize(width: 186, height: 32)

    let engine: FigurePreviewEngine
    let view: PreviewMetalView
    private(set) var sim = BubbleSim()
    var colorId: Int
    /// Wunschfarbe für Farb-ID 6 (wirkt sofort auf den nächsten Frame).
    var customColor = CustomBubbleColor.standard
    var figureSize: FigureSize = .medium {
        didSet {
            guard figureSize != oldValue else { return }
            prepareSim(sim, position: position)
            invalidateBackdrop()
        }
    }
    private(set) var position: OverlayPosition
    private(set) var isActive = false
    private(set) var expression: Expression?
    /// Diagnose/Prüfungen.
    private(set) var drawCallbacks = 0
    private(set) var drawCallbacksWhileInactive = 0
    /// Nachzügler: höchstens ein draw()-Aufruf, den der Display-Link schon VOR dem Anhalten eingereiht hatte und der binnen
    /// `OverlayController.inFlightWindow` danach ankommt. Er zeichnet nichts (kein Command-Buffer, keine Render-Ziele).
    /// Alles später zählt hart als `drawCallbacksWhileInactive` (muss 0 bleiben).
    private(set) var inFlightCallbacksAtDeactivate = 0
    private var deactivatedAt: CFTimeInterval = -1
    private var inFlightCounted = false
    private(set) var activations = 0
    private(set) var deactivations = 0

    private var lastFrameTime: CFTimeInterval = 0
    private var levelStart: CFTimeInterval = CACurrentMediaTime()
    private var steps: [(seconds: Double, action: () -> Void)] = []
    private var stepTimer: DispatchSourceTimer?

    // MARK: LAB Optik (Lichtquelle, Götterspeise mit lokalem Hintergrund)

    /// Lichtquelle, Götterspeise und Gel-Dichte der Vorschau (wirkt sofort auf den nächsten Frame).
    var optics = RenderOptics() {
        didSet {
            guard optics != oldValue else { return }
            engine.renderer.optics = optics
            if optics.jellyEnabled != oldValue.jellyEnabled { backdropValid = false }
            refreshBackdrop()
        }
    }
    /// Liefert das Display-Motiv hinter dem Panel einer Position (Pixel, Ursprung oben links). Setzt die Bühne.
    var backdropProvider: ((OverlayPosition) -> CGImage?)?
    private var backdropValid = false
    private(set) var backdropBuilds = 0
    /// Die Götterspeise der Vorschau bricht das Display-Motiv der Bühne (eigene Textur, keine Bildschirmaufnahme).
    var hasBackdrop: Bool { engine.renderer.backdrop != nil }

    /// Motiv neu aufbauen (Position, Hell/Dunkel oder Effekt geändert).
    func invalidateBackdrop() {
        backdropValid = false
        refreshBackdrop()
    }

    private func refreshBackdrop() {
        guard optics.jellyEnabled else { engine.renderer.backdrop = nil; return }
        guard isActive, !backdropValid else { return }
        backdropValid = true
        engine.renderer.backdrop = backdropProvider?(position).flatMap { RenderBackdrop.fromImage($0, queue: engine.renderer.queue) }
        if engine.renderer.backdrop != nil { backdropBuilds += 1 }
    }

    init(engine: FigurePreviewEngine, colorId: Int, position: OverlayPosition) {
        self.engine = engine
        self.colorId = colorId
        self.position = position
        view = PreviewMetalView(frame: NSRect(x: 0, y: 0, width: 160, height: 130), device: engine.renderer.device)
        super.init()
        view.colorPixelFormat = BubbleRenderer.drawableFormat
        view.depthStencilPixelFormat = .invalid
        view.sampleCount = 1
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.framebufferOnly = true
        view.autoResizeDrawable = true
        view.enableSetNeedsDisplay = false
        view.isPaused = true                    // Start: angehalten, kein Display-Link
        view.preferredFramesPerSecond = 60
        view.wantsLayer = true
        view.layer?.isOpaque = false
        if let ml = view.layer as? CAMetalLayer {
            ml.isOpaque = false
            ml.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        }
        view.delegate = self
        prepareSim(sim, position: position)
    }

    /// Simulation für eine Position im Maßstab des echten Panels (die MTKView ist nur kleiner, die Figur gleich gebaut).
    private func prepareSim(_ s: BubbleSim, position p: OverlayPosition) {
        s.position = p
        s.notchWidthPoints = p == .obenMitte ? Double(FigurePreviewController.notchSize.width) : 0
        s.figureScale = figureSize.scale
        let panel = p.panelSize(for: figureSize)
        s.layout(width: panel.width, height: panel.height)
    }

    /// Führt eine Simulation ohne Bild um `seconds` weiter (feste 60-Hz-Schritte, deterministisch).
    static func settle(_ s: BubbleSim, seconds: Double, levels: ((Double) -> (Double, Double, Double, Double, Double))? = nil) {
        let dt = 1.0 / 60.0
        var t = 0.0
        while t < seconds {
            if let lv = levels?(t) {
                s.applyInput(level: lv.0, syllable: lv.1, pitchTilt: lv.2, anger: lv.3, whisper: lv.4, mouse: nil, mouseDown: false, nowMs: t * 1000)
            }
            s.advanceClock(by: dt)
            _ = s.physics(dt)
            t += dt
        }
    }

    // MARK: Aktivierung (Zero-Idle)

    /// Startet die Live-Figur (Display-Link an). Ruft nur der Fensterbesitzer, wenn Fenster sichtbar und Bereich gewählt.
    func activate() {
        guard !isActive else { return }
        isActive = true
        activations += 1
        lastFrameTime = CACurrentMediaTime()
        if sim.drive == .none || sim.showAmount < 0.05 {
            sim.setDrive(.speaking)
            levelStart = CACurrentMediaTime()
        }
        engine.renderer.optics = optics
        backdropValid = false
        refreshBackdrop()
        view.isPaused = false
    }

    /// Sofort anhalten: kein Display-Link, keine Timer, keine Render-Ziele, keine Drawables.
    func deactivate() {
        let was = isActive
        isActive = false
        view.isPaused = true
        cancelSteps()
        expression = nil
        engine.renderer.backdrop = nil     // Zero-Idle: auch die Hintergrund-Textur freigeben
        backdropValid = false
        engine.renderer.releaseTransientResources()
        view.releaseDrawables()
        if was { deactivations += 1; deactivatedAt = CACurrentMediaTime(); inFlightCounted = false }
        // Nächstes Öffnen beginnt frisch (Figur taucht neu auf).
        sim.forceHidden()
    }

    var hasRenderTargets: Bool { engine.renderer.hasTargets }
    var pendingTimers: Int { stepTimer == nil ? 0 : 1 }

    // MARK: Steuerung

    func setPosition(_ p: OverlayPosition) {
        guard p != position else { return }
        position = p
        prepareSim(sim, position: p)
        sim.restartEmergence()
        if isActive { sim.arrive(relocated: false) }
        invalidateBackdrop()
    }

    /// Spielt einen Ausdruck live in der Vorschau; danach wieder ruhiges, freundliches Plappern.
    func play(_ e: Expression) {
        cancelSteps()
        expression = e
        sim.cancelReaction()
        switch e {
        case .plappern:
            run([(0, { self.drive(.speaking) }), (4.0, { self.finish() })])
        case .nachdenken:
            run([(0, { self.drive(.thinking) }), (3.0, { self.finish() })])
        case .schreien:
            run([(0, { self.drive(.speaking) }), (2.8, { self.finish() })])
        case .fluestern:
            run([(0, { self.drive(.speaking) }), (2.8, { self.finish() })])
        case .aha:
            run([(0, { self.drive(.thinking) }), (1.1, { self.drive(.speaking); self.sim.startReaction(.aha) }), (1.4, { self.finish() })])
        case .hae:
            run([(0, { self.drive(.thinking) }), (0.9, { self.drive(.speaking); self.sim.startReaction(.confused) }), (1.6, { self.finish() })])
        }
    }

    private func drive(_ d: BubbleSim.Drive) {
        if sim.drive != d { sim.setDrive(d) }
        levelStart = CACurrentMediaTime()
    }

    private func finish() {
        expression = nil
        drive(.speaking)
    }

    private func run(_ list: [(Double, () -> Void)]) {
        steps = list.map { (seconds: $0.0, action: $0.1) }
        nextStep()
    }

    private func nextStep() {
        stepTimer?.cancel()
        stepTimer = nil
        guard !steps.isEmpty else { return }
        let s = steps.removeFirst()
        if s.seconds <= 0 { s.action(); nextStep(); return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + s.seconds, leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in
            guard let self = self, self.isActive else { return }
            s.action()
            self.nextStep()
        }
        stepTimer = t
        t.resume()
    }

    private func cancelSteps() {
        steps.removeAll()
        stepTimer?.cancel()
        stepTimer = nil
    }

    // MARK: Synthetische Pegel

    /// Pegel/Silbe/Tilt/Wut/Flüstern für den aktuellen Ausdruck, `t` Sekunden nach seinem Beginn.
    static func levels(_ e: Expression?, t: Double) -> (Double, Double, Double, Double, Double) {
        switch e {
        case .schreien?:
            let phrase = max(0.0, sin(t * 2.6))
            let lvl = 0.90 + 0.10 * abs(sin(t * 11.0))
            let syl = phrase > 0.10 ? (0.55 + 0.45 * abs(sin(t * 8.5))) : 0.35
            let anger = min(1, t / 0.25) * (0.93 + 0.07 * sin(t * 5.0))
            return (lvl, syl, sin(t * 4.0) * 0.7, anger, 0)
        case .fluestern?:
            let phrase = max(0.0, sin(t * 3.2))
            let lvl = phrase > 0.15 ? (0.13 + 0.07 * abs(sin(t * 12.0))) : 0.07
            let syl = phrase > 0.15 ? (0.10 + 0.16 * abs(sin(t * 15.0))) : 0.05
            return (lvl, syl, sin(t * 3.0) * 0.3, 0, min(1, t / 0.4))
        case .plappern?:
            let phrase = max(0.0, sin(t * 3.8))
            let lvl = phrase > 0.15 ? (0.45 + 0.42 * abs(sin(t * 14.0))) : 0.0
            let syl = phrase > 0.15 ? (0.35 + 0.65 * abs(sin(t * 19.5))) : 0.0
            return (lvl, syl, sin(t * 5.0) * 0.6, 0, 0)
        case .nachdenken?, .aha?, .hae?:
            return (0, 0, 0, 0, 0)
        case nil:
            // Grundzustand: ruhiges, freundliches Plappern mit langen Pausen (lächelt dazwischen).
            let phrase = sin(t * 1.25)
            guard phrase > 0.45 else { return (0, 0, 0, 0, 0) }
            let lvl = 0.20 + 0.16 * abs(sin(t * 9.0))
            let syl = 0.22 + 0.30 * abs(sin(t * 12.5))
            return (lvl, syl, sin(t * 2.0) * 0.3, 0, 0)
        }
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // Layout bleibt im Maßstab des echten Panels (siehe prepareSim); nur die Pixelzahl ändert sich.
    }

    func draw(in view: MTKView) {
        drawCallbacks += 1
        guard isActive else {
            let since = CACurrentMediaTime() - deactivatedAt
            if deactivatedAt > 0 && since >= 0 && since < OverlayController.inFlightWindow && !inFlightCounted {
                inFlightCallbacksAtDeactivate += 1
                inFlightCounted = true
            } else {
                drawCallbacksWhileInactive += 1
            }
            view.isPaused = true
            return
        }
        let now = CACurrentMediaTime()
        let timing = OverlayController.frameTiming(rawGap: now - lastFrameTime)
        lastFrameTime = now
        let lv = FigurePreviewController.levels(expression, t: now - levelStart)
        sim.applyInput(level: lv.0, syllable: lv.1, pitchTilt: lv.2, anger: lv.3, whisper: lv.4, mouse: nil, mouseDown: false, nowMs: now * 1000)
        _ = OverlayController.advance(sim, by: timing)
        engine.renderer.render(in: view, sim: sim, colorId: colorId, customColor: customColor)
    }

    /// Nur Prüfungen: einen Frame sofort zeichnen (ohne Display-Link).
    func testOnlyDrawFrame() { if isActive { view.draw() } }

    // MARK: Offscreen-Bild (Fenstertest)

    /// Ein echter, synchroner 3D-Frame der Figur an `position` (aufgetaucht, freundlich plappernd) in Pixelgröße des Panels × `scale`.
    /// `backdrop`: Display-Motiv hinter dem Panel (Götterspeise-Brechung im Fenstertest), nil = ohne.
    func snapshotFrame(scale: CGFloat, backdrop: CGImage? = nil) -> CGImage? {
        let s = BubbleSim()
        prepareSim(s, position: position)
        s.setDrive(.speaking)
        FigurePreviewController.settle(s, seconds: 1.75) { t in FigurePreviewController.levels(.plappern, t: t) }
        let panel = position.panelSize(for: figureSize)
        let keep = engine.renderer.backdrop
        engine.renderer.optics = optics
        engine.renderer.backdrop = optics.jellyEnabled ? backdrop.flatMap { RenderBackdrop.fromImage($0, queue: engine.renderer.queue) } : nil
        defer { engine.renderer.backdrop = keep }
        return engine.renderer.renderOffscreen(sim: s, colorId: colorId, customColor: customColor, width: Int((CGFloat(panel.width) * scale).rounded()),
                                               height: Int((CGFloat(panel.height) * scale).rounded()))
    }
}

// MARK: Apple-Display-Bühne

/// Flaches, modernes Apple-Display (wie in den Systemeinstellungen): dünner dunkler Rahmen, macOS-Hintergrundverlauf,
/// durchscheinende Menüleiste mit Notch, angedeutetes Dock, kein Standfuß. Darin die Live-Figur an der gewählten Ecke/Kante
/// und 8 klickbare Positionspunkte (4 Ecken, 4 Kantenmitten).
final class DisplayStageView: NSView {
    var figureSize: FigureSize = .medium {
        didSet {
            guard figureSize != oldValue else { return }
            preview?.figureSize = figureSize
            layoutFigure()
            needsDisplay = true
        }
    }
    var selected: OverlayPosition = .standard { didSet { if selected != oldValue { layoutFigure(); needsDisplay = true; dots.needsDisplay = true } } }
    var isEnabled = true
    var onPick: ((OverlayPosition) -> Void)?
    /// Live-Figur (nil = kein Metal: nur das Display mit Punkten).
    private(set) var preview: FigurePreviewController?
    /// Fenstertest: statt der MTKView ein synchron gerenderter Frame (cacheDisplay bildet eine MTKView offscreen nicht ab).
    var snapshotImage: CGImage? { didSet { layoutFigure(); needsDisplay = true } }
    /// LAB Götterspeise an: hinter der Figur liegt zusätzlich eine bunte App-Karte (macht die Lichtbrechung sichtbar), und die
    /// Vorschau bekommt genau dieses Motiv als eigene Hintergrund-Textur. Aus: Bühne unverändert.
    var jellyBackdrop = false {
        didSet { if jellyBackdrop != oldValue { needsDisplay = true; preview?.invalidateBackdrop() } }
    }

    static let size = NSSize(width: 470, height: 312)
    static let bezel: CGFloat = 3.5
    private let clip = FlippedClipView()
    private let dots = StageDotsView()

    init(preview: FigurePreviewController?) {
        self.preview = preview
        figureSize = preview?.figureSize ?? .medium
        super.init(frame: NSRect(origin: .zero, size: DisplayStageView.size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: DisplayStageView.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: DisplayStageView.size.height).isActive = true
        clip.wantsLayer = true
        clip.layer?.cornerRadius = DisplayStageView.screenRadius
        clip.layer?.masksToBounds = true
        addSubview(clip)
        if let p = preview { clip.addSubview(p.view) }
        preview?.backdropProvider = { [weak self] p in self?.backdropImage(for: p, scale: 2) }
        dots.stage = self
        addSubview(dots)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(L10n.t("Position am Bildschirmrand"))
        layoutStage()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func layout() { super.layout(); layoutStage() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if jellyBackdrop { preview?.invalidateBackdrop() }
    }

    /// Display-Motiv hinter dem Figur-Panel einer Position als Bild (Pixel = Punkte × scale, Ursprung oben links).
    func backdropImage(for p: OverlayPosition, scale: CGFloat) -> CGImage? {
        let r = panelRect(p)
        let pw = max(2, Int((r.width * scale).rounded())), ph = max(2, Int((r.height * scale).rounded()))
        // Eigener sRGB-CGContext mit ausdrücklicher Skalierung: NSGraphicsContext(bitmapImageRep:) übernimmt `rep.size` NICHT als
        // Skalierung (gemessen: bei scale 2 landete das Motiv halb so groß unten links, der Rest blieb transparent = schwarz).
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        cg.scaleBy(x: CGFloat(pw) / r.width, y: CGFloat(ph) / r.height)
        cg.translateBy(x: -r.minX, y: -r.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            drawScreenContent(dark: SettingsStyle.isDark(effectiveAppearance))
        }
        NSGraphicsContext.restoreGraphicsState()
        return cg.makeImage()
    }

    // MARK: Geometrie (y nach oben)

    static let screenRadius: CGFloat = 8.5
    /// Bildfläche ohne Rahmen; unten bleibt Platz für den Schatten.
    var screenRect: NSRect {
        let b = DisplayStageView.bezel
        let outer = NSRect(x: 6, y: 10, width: bounds.width - 12, height: bounds.height - 14)
        return outer.insetBy(dx: b, dy: b)
    }
    var outerRect: NSRect { screenRect.insetBy(dx: -DisplayStageView.bezel, dy: -DisplayStageView.bezel) }
    /// Punkte je Punkt des dargestellten Bildschirms.
    var scale: CGFloat { screenRect.width / FigurePreviewController.screenSize.width }
    var menuBarHeight: CGFloat { FigurePreviewController.notchSize.height * scale }
    var notchRect: NSRect {
        let s = screenRect, w = FigurePreviewController.notchSize.width * scale
        return NSRect(x: s.midX - w / 2, y: s.maxY - menuBarHeight, width: w, height: menuBarHeight)
    }

    /// Rahmen des Figur-Panels (wie `OverlayController.targetFrame`, verkleinert) in Ansichts-Koordinaten.
    func panelRect(_ p: OverlayPosition) -> NSRect {
        let s = screenRect, k = scale
        let size = p.panelSize(for: figureSize)
        let w = CGFloat(size.width) * k, h = CGFloat(size.height) * k
        let x: CGFloat
        switch p.edgeX { case 1: x = s.maxX - w; case -1: x = s.minX; default: x = s.midX - w / 2 }
        let y: CGFloat
        if p == .obenMitte {
            y = notchRect.minY - h          // bündig unter der Notch
        } else {
            switch p.edgeY { case 1: y = s.maxY - h; case -1: y = s.minY; default: y = s.midY - h / 2 }
        }
        return NSRect(x: x, y: y, width: w, height: h)
    }

    /// Mittelpunkt eines Positionspunkts, nah an der jeweiligen Ecke/Kante (oben unter Menüleiste bzw. Notch).
    func dotCenter(_ p: OverlayPosition) -> NSPoint {
        let s = screenRect, inset: CGFloat = 13
        let x: CGFloat = p.edgeX < 0 ? s.minX + inset : (p.edgeX > 0 ? s.maxX - inset : s.midX)
        let top = (p == .obenMitte ? notchRect.minY : s.maxY - menuBarHeight) - inset + 2
        let bottom = p == .untenMitte ? dockRect.maxY + 8 : s.minY + inset   // unten Mitte: über dem Dock
        let y: CGFloat = p.edgeY < 0 ? bottom : (p.edgeY > 0 ? top : s.midY)
        return NSPoint(x: x, y: y)
    }

    static let dockIcons: [NSColor] = [.systemBlue, .systemGreen, .systemOrange, .systemPink, .systemTeal, .systemIndigo, .systemYellow, .systemGray]
    static let dockIconSize: CGFloat = 9.5, dockGap: CGFloat = 3.5
    var dockRect: NSRect {
        let s = screenRect, n = CGFloat(DisplayStageView.dockIcons.count)
        let w = n * DisplayStageView.dockIconSize + (n - 1) * DisplayStageView.dockGap + 9
        return NSRect(x: s.midX - w / 2, y: s.minY + 3.5, width: w, height: DisplayStageView.dockIconSize + 6)
    }

    /// Nächste Position zu einem Klick (höchstens 30 pt entfernt), sonst nil.
    func position(at point: NSPoint) -> OverlayPosition? {
        let d = { (p: OverlayPosition) in hypot(self.dotCenter(p).x - point.x, self.dotCenter(p).y - point.y) }
        guard let best = OverlayPosition.allCases.min(by: { d($0) < d($1) }), d(best) <= 30 else { return nil }
        return best
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let p = position(at: convert(event.locationInWindow, from: nil)) else { return }
        onPick?(p)
    }

    private func layoutStage() {
        clip.frame = screenRect
        dots.frame = bounds
        layoutFigure()
    }

    private func layoutFigure() {
        guard let p = preview else { return }
        p.setPosition(selected)
        let r = panelRect(selected)
        // In Clip-Koordinaten (gekippt: Ursprung oben links).
        let s = screenRect
        p.view.frame = NSRect(x: r.minX - s.minX, y: s.maxY - r.maxY, width: r.width, height: r.height)
        p.view.isHidden = snapshotImage != nil
    }

    // MARK: Zeichnen

    override func draw(_ dirtyRect: NSRect) {
        let dark = SettingsStyle.isDark(effectiveAppearance)
        let s = screenRect, outer = outerRect
        // Rahmen mit sanftem Schatten
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.55 : 0.22)
        sh.shadowBlurRadius = 9
        sh.shadowOffset = NSSize(width: 0, height: -3)
        sh.set()
        let bezelPath = NSBezierPath(roundedRect: outer, xRadius: DisplayStageView.screenRadius + 3, yRadius: DisplayStageView.screenRadius + 3)
        NSColor(srgbRed: 0.075, green: 0.075, blue: 0.085, alpha: 1).setFill()
        bezelPath.fill()
        NSGraphicsContext.restoreGraphicsState()
        // feine Außenkante
        (dark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.35)).setStroke()
        let edge = NSBezierPath(roundedRect: outer.insetBy(dx: 0.25, dy: 0.25), xRadius: DisplayStageView.screenRadius + 3, yRadius: DisplayStageView.screenRadius + 3)
        edge.lineWidth = 0.5
        edge.stroke()

        // Bildfläche: dezenter macOS-Hintergrundverlauf
        let screenPath = NSBezierPath(roundedRect: s, xRadius: DisplayStageView.screenRadius, yRadius: DisplayStageView.screenRadius)
        NSGraphicsContext.saveGraphicsState()
        screenPath.addClip()
        drawScreenContent(dark: dark)

        // Fenstertest: echter Metal-Frame der Figur an der gewählten Stelle
        if let img = snapshotImage {
            NSGraphicsContext.current?.cgContext.interpolationQuality = .high
            NSImage(cgImage: img, size: panelRect(selected).size).draw(in: panelRect(selected))
        }
        NSGraphicsContext.restoreGraphicsState()
        drawNotch()
    }

    /// Inhalt der Bildfläche (Verlauf, Lichtflecken, bei Götterspeise die App-Karte, Menüleiste, Dock). Ohne Figur und Notch.
    private func drawScreenContent(dark: Bool) {
        let s = screenRect
        let colors: [NSColor] = dark
            ? [NSColor(srgbRed: 0.07, green: 0.10, blue: 0.24, alpha: 1), NSColor(srgbRed: 0.17, green: 0.13, blue: 0.36, alpha: 1),
               NSColor(srgbRed: 0.32, green: 0.16, blue: 0.36, alpha: 1)]
            : [NSColor(srgbRed: 0.53, green: 0.72, blue: 0.96, alpha: 1), NSColor(srgbRed: 0.76, green: 0.70, blue: 0.95, alpha: 1),
               NSColor(srgbRed: 0.98, green: 0.80, blue: 0.74, alpha: 1)]
        NSGradient(colors: colors, atLocations: [0, 0.55, 1], colorSpace: .sRGB)?.draw(in: s, angle: -62)
        // weiche Lichtflecken für Tiefe
        func glow(_ c: NSColor, _ center: NSPoint, _ radius: CGFloat) {
            NSGradient(colors: [c, c.withAlphaComponent(0)])?.draw(fromCenter: center, radius: 0, toCenter: center, radius: radius, options: [])
        }
        glow(NSColor.white.withAlphaComponent(dark ? 0.06 : 0.28), NSPoint(x: s.minX + s.width * 0.28, y: s.minY + s.height * 0.62), s.width * 0.38)
        glow((dark ? NSColor.systemPurple : NSColor.systemPink).withAlphaComponent(dark ? 0.18 : 0.16),
             NSPoint(x: s.minX + s.width * 0.78, y: s.minY + s.height * 0.25), s.width * 0.34)
        if jellyBackdrop { drawAppCard(dark: dark) }

        // Menüleiste (durchscheinend) mit angedeuteten Menüs und Statussymbolen
        let mb = NSRect(x: s.minX, y: s.maxY - menuBarHeight, width: s.width, height: menuBarHeight)
        (dark ? NSColor.black.withAlphaComponent(0.28) : NSColor.white.withAlphaComponent(0.34)).setFill()
        mb.fill()
        let ink = dark ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.45)
        ink.setFill()
        let barY = mb.midY - 1.1
        NSBezierPath(ovalIn: NSRect(x: s.minX + 8, y: mb.midY - 2.4, width: 4.8, height: 4.8)).fill()
        var x = s.minX + 18
        for w in [16.0, 12.0, 14.0, 10.0] as [CGFloat] {
            NSBezierPath(roundedRect: NSRect(x: x, y: barY, width: w, height: 2.2), xRadius: 1.1, yRadius: 1.1).fill()
            x += w + 6
        }
        x = s.maxX - 8
        for w in [20.0, 5.0, 5.0, 5.0] as [CGFloat] {
            x -= w
            NSBezierPath(roundedRect: NSRect(x: x, y: barY - (w < 6 ? 1.2 : 0), width: w, height: w < 6 ? 4.6 : 2.2), xRadius: 1.2, yRadius: 1.2).fill()
            x -= 5
        }

        // Dock (flach, unten mittig)
        let icons = DisplayStageView.dockIcons
        let iconSize = DisplayStageView.dockIconSize, gap = DisplayStageView.dockGap
        let dock = dockRect
        let dockPath = NSBezierPath(roundedRect: dock, xRadius: 4.5, yRadius: 4.5)
        (dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.white.withAlphaComponent(0.38)).setFill()
        dockPath.fill()
        (dark ? NSColor.white.withAlphaComponent(0.16) : NSColor.white.withAlphaComponent(0.55)).setStroke()
        dockPath.lineWidth = 0.5
        dockPath.stroke()
        for (i, c) in icons.enumerated() {
            let r = NSRect(x: dock.minX + 4.5 + CGFloat(i) * (iconSize + gap), y: dock.minY + 3, width: iconSize, height: iconSize)
            NSGradient(starting: c.blended(withFraction: 0.25, of: .white) ?? c, ending: c)?
                .draw(in: NSBezierPath(roundedRect: r, xRadius: 2.4, yRadius: 2.4), angle: -90)
        }

    }

    /// LAB Götterspeise: realistische App-Karte (Titelzeile „Superbubble“, blauer Button, Farbkacheln, Checkboxen mit echter
    /// lesbarer Schrift, Trennlinien) hinter dem Figur-Panel. Wird als 2×-Retina-Textur an die Vorschau gegeben: scharfe Kanten
    /// und Buchstaben machen die 3D-Linsenbrechung auch in der Miniatur sofort sichtbar.
    private func drawAppCard(dark: Bool) {
        let pr = panelRect(selected), k = scale
        let card = NSRect(x: pr.minX + pr.width * 0.06, y: pr.minY + pr.height * 0.06, width: pr.width * 0.88, height: pr.height * 0.86)
        let path = NSBezierPath(roundedRect: card, xRadius: 18 * k, yRadius: 18 * k)
        (dark ? NSColor(srgbRed: 0.11, green: 0.13, blue: 0.19, alpha: 1) : NSColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1)).setFill()
        path.fill()
        let fg = dark ? NSColor(srgbRed: 0.87, green: 0.90, blue: 0.97, alpha: 1) : NSColor(srgbRed: 0.13, green: 0.15, blue: 0.22, alpha: 1)
        let sub = dark ? NSColor(srgbRed: 0.60, green: 0.66, blue: 0.78, alpha: 1) : NSColor(srgbRed: 0.40, green: 0.44, blue: 0.53, alpha: 1)
        let line = dark ? NSColor(srgbRed: 0.24, green: 0.27, blue: 0.35, alpha: 1) : NSColor(srgbRed: 0.85, green: 0.86, blue: 0.90, alpha: 1)
        let fs = max(5.5, 13 * k)   // Schriftgröße in Bühnenpunkten (wie 13 pt am echten Bildschirm, nie unleserlich klein)
        func text(_ t: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ c: NSColor, _ w: NSFont.Weight = .regular) {
            (t as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: w), .foregroundColor: c])
        }
        // Titelzeile
        let headH = fs * 2.3
        let head = NSRect(x: card.minX, y: card.maxY - headH, width: card.width, height: headH)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        (dark ? NSColor(srgbRed: 0.17, green: 0.19, blue: 0.26, alpha: 1) : NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)).setFill()
        head.fill()
        line.setFill()
        NSRect(x: head.minX, y: head.minY, width: head.width, height: max(0.5, k)).fill()
        NSGraphicsContext.restoreGraphicsState()
        for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            c.setFill()
            NSBezierPath(ovalIn: NSRect(x: head.minX + fs * 0.7 + CGFloat(i) * fs * 0.95, y: head.midY - fs * 0.3, width: fs * 0.6, height: fs * 0.6)).fill()
        }
        text("Superbubble", head.minX + fs * 3.8, head.midY - fs * 0.62, fs * 1.0, fg, .semibold)
        // Blauer Button rechts in der Titelzeile
        let bw = fs * 5.6, bh = fs * 1.55
        let btn = NSRect(x: head.maxX - bw - fs * 0.7, y: head.midY - bh / 2, width: bw, height: bh)
        NSColor(srgbRed: 0.12, green: 0.44, blue: 0.88, alpha: 1).setFill()
        NSBezierPath(roundedRect: btn, xRadius: fs * 0.4, yRadius: fs * 0.4).fill()
        text(L10n.t("Speichern"), btn.minX + fs * 0.9, btn.midY - fs * 0.62, fs * 0.95, .white, .medium)
        // Farbkacheln (eine Reihe)
        let tiles: [NSColor] = [.systemBlue, .systemOrange, .systemPink, .systemTeal]
        let pad = fs * 0.8, gap = fs * 0.5
        let tw = (card.width - 2 * pad - CGFloat(tiles.count - 1) * gap) / CGFloat(tiles.count), th = fs * 2.6
        let tileY = head.minY - pad - th
        for (i, c) in tiles.enumerated() {
            let r = NSRect(x: card.minX + pad + CGFloat(i) * (tw + gap), y: tileY, width: tw, height: th)
            NSGradient(starting: c.blended(withFraction: 0.30, of: .white) ?? c, ending: c)?
                .draw(in: NSBezierPath(roundedRect: r, xRadius: fs * 0.35, yRadius: fs * 0.35), angle: -90)
        }
        // Checkbox-Zeilen mit echter Schrift und Trennlinien
        let rows = [L10n.t("Entwurf sichern"), L10n.t("Farbe abstimmen"), L10n.t("Vorschau zeigen"), L10n.t("Notiz anheften"),
                    L10n.t("Termin eintragen"), L10n.t("Dateien prüfen"), L10n.t("Mappe teilen")]
        var y = tileY - pad - fs * 1.2
        var i = 0
        while y > card.minY + fs * 0.4 {   // bis zum unteren Kartenrand füllen: dort sitzt die Figur meist
            let t = rows[i % rows.count]
            let box = NSRect(x: card.minX + pad, y: y, width: fs * 0.95, height: fs * 0.95)
            if i % 2 == 0 {
                NSColor(srgbRed: 0.16, green: 0.47, blue: 0.85, alpha: 1).setFill()
                NSBezierPath(roundedRect: box, xRadius: fs * 0.22, yRadius: fs * 0.22).fill()
                text("✓", box.minX + fs * 0.1, box.minY - fs * 0.12, fs * 0.85, .white, .bold)
            } else {
                sub.setStroke()
                let b = NSBezierPath(roundedRect: box.insetBy(dx: 0.4, dy: 0.4), xRadius: fs * 0.22, yRadius: fs * 0.22)
                b.lineWidth = max(0.5, fs * 0.08)
                b.stroke()
            }
            text(t, box.maxX + fs * 0.55, y - fs * 0.22, fs * 0.95, fg)
            let date = [L10n.t("Heute"), L10n.t("Morgen"), L10n.t("Fr")][i % 3] as NSString
            let dw = date.size(withAttributes: [.font: NSFont.systemFont(ofSize: fs * 0.8)]).width
            text(date as String, card.maxX - pad - dw, y - fs * 0.2, fs * 0.8, sub)
            line.setFill()
            NSRect(x: card.minX + pad, y: y - fs * 0.5, width: card.width - 2 * pad, height: max(0.4, fs * 0.06)).fill()
            y -= fs * 1.75
            i += 1
        }
    }

    /// Notch (schwarz, bündig am oberen Rand, unten abgerundet).
    private func drawNotch() {
        let n = notchRect
        let notch = NSBezierPath()
        let rr: CGFloat = min(3.2, n.height / 2)
        notch.move(to: NSPoint(x: n.minX - 1, y: n.maxY + 0.5))
        notch.line(to: NSPoint(x: n.maxX + 1, y: n.maxY + 0.5))
        notch.line(to: NSPoint(x: n.maxX, y: n.minY + rr))
        notch.appendArc(withCenter: NSPoint(x: n.maxX - rr, y: n.minY + rr), radius: rr, startAngle: 0, endAngle: 270, clockwise: true)
        notch.line(to: NSPoint(x: n.minX + rr, y: n.minY))
        notch.appendArc(withCenter: NSPoint(x: n.minX + rr, y: n.minY + rr), radius: rr, startAngle: 270, endAngle: 180, clockwise: true)
        notch.close()
        NSColor.black.setFill()
        notch.fill()
    }
}

/// Gekippte Clip-Fläche der Bildfläche (abgerundete Ecken), trägt die MTKView.
final class FlippedClipView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Positionspunkte über der Figur (zeichnen nur; Klicks nimmt die Bühne).
final class StageDotsView: NSView {
    weak var stage: DisplayStageView?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let st = stage else { return }
        for p in OverlayPosition.allCases {
            let c = st.dotCenter(p)
            if p == st.selected {
                NSGraphicsContext.saveGraphicsState()
                let sh = NSShadow()
                sh.shadowColor = NSColor.black.withAlphaComponent(0.35)
                sh.shadowBlurRadius = 3
                sh.shadowOffset = NSSize(width: 0, height: -1)
                sh.set()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 8.5, y: c.y - 8.5, width: 17, height: 17)).fill()
                NSGraphicsContext.restoreGraphicsState()
                NSColor.controlAccentColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 6.5, y: c.y - 6.5, width: 13, height: 13)).fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 2.4, y: c.y - 2.4, width: 4.8, height: 4.8)).fill()
            } else {
                NSGraphicsContext.saveGraphicsState()
                let sh = NSShadow()
                sh.shadowColor = NSColor.black.withAlphaComponent(0.25)
                sh.shadowBlurRadius = 2
                sh.shadowOffset = NSSize(width: 0, height: -0.5)
                sh.set()
                NSColor.white.withAlphaComponent(0.92).setFill()
                let dot = NSBezierPath(ovalIn: NSRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10))
                dot.fill()
                NSGraphicsContext.restoreGraphicsState()
                NSColor.black.withAlphaComponent(0.28).setStroke()
                let ring = NSBezierPath(ovalIn: NSRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10))
                ring.lineWidth = 0.75
                ring.stroke()
            }
        }
    }
}
