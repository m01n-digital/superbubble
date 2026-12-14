import Foundation
import Metal
import MetalKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Metal-Port der Render-Pipeline aus visualizer.html (`draw()`):
//   1. Schatten-Pass (Depth-only, 1024²)      2. Körper-Pass (4x MSAA, RGBA16F + Phase, Depth)
//      LAB: im selben Pass optional die Symbole über dem Kopf (nur wenn aktiv, Alpha-to-Coverage)
//   3. MSAA-Resolve + Mipmaps (Bloom-Quelle)  4. Abschluss-Pass in das Drawable (Bloom, ACES, Alpha)

enum RendererError: Error, CustomStringConvertible {
    case noDevice
    case noCommandQueue
    case shaderSourceMissing(String)
    case shaderCompile(String)
    case pipeline(String)
    case resource(String)

    var description: String {
        switch self {
        case .noDevice: return L10n.t("Kein Metal-Gerät verfügbar")
        case .noCommandQueue: return L10n.t("Metal-Command-Queue konnte nicht angelegt werden")
        case .shaderSourceMissing(let p): return L10n.f("Shader-Datei fehlt: %@", p)
        case .shaderCompile(let m): return L10n.f("Shader-Kompilierung fehlgeschlagen: %@", m)
        case .pipeline(let m): return L10n.f("Render-Pipeline fehlgeschlagen: %@", m)
        case .resource(let m): return L10n.f("Metal-Ressource fehlgeschlagen: %@", m)
        }
    }
}

/// Rotes Kreuz der Mikrofon-Warnung in Zielpixeln (Ursprung oben links). `half` = halbe Breite des X, `stroke` = halbe
/// Strichstärke als Anteil von `half`, `angle` = Drehung im Bild (rad, im Uhrzeigersinn positiv), `pixelScale` = Pixel je Punkt.
struct WarnCross: Equatable {
    var center: SIMD2<Float>
    var half: Float
    var angle: Float
    var alpha: Float
    var stroke: Float
    var pixelScale: Float
    /// Ausgrauen der Figur 0..1 (an die Warn-Deckkraft gekoppelt; 0 = Figur bleibt farbig).
    var gray: Float = 0
}

final class BubbleRenderer {
    struct Stats {
        var renderedFrames = 0          // vollständige Figur-Frames (Schatten + Körper + Abschluss)
        var symbolFrames = 0            // davon Frames mit Symbol-Pass (Grübelkringel, Wut, Funke, Fragezeichen)
        var clearFrames = 0             // reine Transparenz-Frames beim Abtauchen
        var commandBuffersCommitted = 0
        var skippedNoDrawable = 0
        var targetAllocations = 0
        var targetReleases = 0
        var capturesWritten = 0
        var offscreenFrames = 0         // synchrone Offscreen-Frames (Farbporträts, Fenstertest)
        var lastFrameCPUms = 0.0        // CPU-Zeit zum Kodieren des letzten Frames
        var lastGPUms = 0.0             // GPU-Laufzeit des letzten fertigen Command-Buffers
        var maxGPUms = 0.0
        var jellyFrames = 0             // LAB Götterspeise: Frames im Götterspeise-Pfad
        var backdropFrames = 0          // davon mit echtem Hintergrund (Lichtbrechung)
        var optikFinalFrames = 0        // Abschluss über final_optik_fs (Götterspeise oder Hover-Durchblick)
        var warnCrossFrames = 0         // Mikrofon-Warnung: Frames mit rotem Kreuz (klassisch und frei)
        var warnGrayFrames = 0          // Mikrofon-Warnung: Frames mit ausgegrauter Figur (klassisch und frei)
        var ownColorFrames = 0          // Frames in eigener Farbe (Farb-ID 6) über deren eigene Pipelines
        var ownColorCompileMs = 0.0     // einmaliges Übersetzen der Shader für die eigene Farbe
        var ownColorFallbackFrames = 0  // Farb-ID 6, während ihre Shader noch übersetzt werden (nächste feste Farbe)
    }

    private struct Targets {
        let width: Int, height: Int, levels: Int
        let msColor: MTLTexture, msPhase: MTLTexture, msDepth: MTLTexture
        let color: MTLTexture, phase: MTLTexture
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let shadowPipeline: MTLRenderPipelineState
    private var bellyPipelines = [String: MTLRenderPipelineState]()
    private var bellyAtlas: MTLTexture?
    var bellyUniforms = [SIMD4<Float>]()
    private(set) var bellyFrames = 0

    /// Rebuild only after membership changes. Each GPU command retains its original atlas.
    func setBellyTiles(_ images: [CGImage]) {
        bellyUniforms.removeAll()
        guard !images.isEmpty else { bellyAtlas = nil; return }
        let width = images.count * 128
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb,
            width: width, height: 128, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor),
              let ctx = CGContext(data: nil, width: width, height: 128, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { bellyAtlas = nil; return }
        for (index, image) in images.enumerated() {
            ctx.draw(image, in: CGRect(x: index*128, y: 0, width: 128, height: 128))
        }
        texture.replace(region: MTLRegionMake2D(0, 0, width, 128), mipmapLevel: 0, withBytes: data, bytesPerRow: width * 4)
        bellyAtlas = texture
    }

    private let bodyPipeline: MTLRenderPipelineState
    /// LAB Notch: dieselben Pässe mit Notch-Vertex-Funktionen (nur `oben-mitte` unter einer Notch, Uniform sym.w > 0).
    /// Getrennte Pipelines, damit der Weg ohne Notch exakt die bisherigen Shader-Funktionen benutzt (bitgleiche Bilder).
    /// Fehlen die Funktionen (ältere Shader-Quelle, nur Prüfwerkzeuge), gilt der normale Weg; `build.sh` prüft sie im Bundle.
    private let shadowNotchPipeline: MTLRenderPipelineState?
    private let bodyNotchPipeline: MTLRenderPipelineState?
    private let finalPipeline: MTLRenderPipelineState
    /// LAB Götterspeise: eigener Körper-Fragment-Shader (mit Hintergrund-Textur) und Abschluss mit Deckung/Durchblick.
    /// nil bei älteren Shader-Quellen (nur Prüfwerkzeuge): dann gilt immer der Standardweg.
    private let bodyJellyPipeline: MTLRenderPipelineState?
    private let bodyJellyNotchPipeline: MTLRenderPipelineState?
    private let standardJellyPipeline: MTLRenderPipelineState?
    private let standardJellyNotchPipeline: MTLRenderPipelineState?
    private let finalOptikPipeline: MTLRenderPipelineState?
    private let dummyBackdrop: MTLTexture?
    private let symbolPipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let symbolDepthState: MTLDepthStencilState
    private let vertexBuffer: MTLBuffer
    private let indexBuffer: MTLBuffer
    private let indexCount: Int
    private var shadowTexture: MTLTexture?
    private var targets: Targets?
    /// Mikrofon-Warnung: Pipeline des roten Kreuzes (eigene Mini-Einheit, erst bei der ersten Warnung übersetzt).
    private var warnCrossState: MTLRenderPipelineState?
    /// Mikrofon-Warnung: Pipeline des Ausgrauens (dieselbe Mini-Einheit, Framebuffer-Fetch).
    private var warnGrayState: MTLRenderPipelineState?
    private var warnPassBuilt = false
    private let warnCrossLock = NSLock()
    /// BodyUniforms: Simulation (BubbleSim.uniformVec4Count) + LAB Optik (Licht 5 + Götterspeise 2 + Rahmen 1 float4)
    /// + eigene Farbe (`BodyUniforms.own`, nur von den Einstiegen für Farb-ID 6 gelesen).
    static let opticsVec4Count = 8
    static let uniformFloatCount = (BubbleSim.uniformVec4Count + opticsVec4Count + CustomBubbleColor.shaderVec4Count) * 4
    /// `BodyUniforms.bezel.w` (1 = Rahmenschatten verstellbar, 0 = Variante B/F3-Standardpipelines).
    static let bezelAdjustableIndex = (BubbleSim.uniformVec4Count + opticsVec4Count) * 4 - 1
    /// Erster Float von `BodyUniforms.own`.
    static let ownColorOffset = (BubbleSim.uniformVec4Count + opticsVec4Count) * 4
    private var uniforms = [Float](repeating: 0, count: BubbleRenderer.uniformFloatCount)
    /// LAB Optik: Lichtquelle, Götterspeise, Hover-Durchblick (Standard = bisheriges Bild).
    var optics = RenderOptics()
    private var _backdrop: RenderBackdrop?
    private let backdropLock = NSLock()
    /// LAB Götterspeise: aktueller Hintergrund (Bildschirmaufnahme bzw. Vorschau-Motiv). Threadsicher (Aufnahme setzt ihn).
    var backdrop: RenderBackdrop? {
        get { backdropLock.lock(); defer { backdropLock.unlock() }; return _backdrop }
        set { backdropLock.lock(); _backdrop = newValue; backdropLock.unlock() }
    }

    // MARK: LAB Götterspeise: Slot-Leases (Lesen vor erneutem Schreiben)
    //
    // Die Aufnahme beschreibt ihre Ring-Texturen auf einer eigenen Queue. Damit sie einen Slot nie überschreibt, solange ein
    // Render-Command-Buffer ihn (samt Mipmaps) noch liest, zählt jeder Frame beim Übernehmen des Hintergrunds einen Lesezugriff
    // hoch (unter demselben Lock wie die Veröffentlichung) und gibt ihn erst in `addCompletedHandler` frei, also nach dem
    // GPU-Ende des Lesens. Ein Slot ist nur beschreibbar, wenn er weder veröffentlicht ist noch gelesen oder beschrieben wird.

    /// Übernimmt den aktuellen Hintergrund für genau einen Frame (Lesezugriff +1). Freigabe mit `releaseBackdropRead`.
    func acquireBackdropForFrame() -> RenderBackdrop? {
        backdropLock.lock(); defer { backdropLock.unlock() }
        _backdrop?.lease?.reads += 1
        return _backdrop
    }
    func releaseBackdropRead(_ lease: BackdropLease) {
        backdropLock.lock(); lease.reads -= 1; backdropLock.unlock()
    }
    /// Aufnahme: Slot zum Beschreiben reservieren. false = gerade veröffentlicht, gelesen oder schon in Arbeit (Frame auslassen).
    func claimBackdropSlot(_ lease: BackdropLease) -> Bool {
        backdropLock.lock(); defer { backdropLock.unlock() }
        guard lease.reads == 0, !lease.writing, _backdrop?.lease !== lease else { return false }
        lease.writing = true
        return true
    }
    /// Aufnahme: Schreiben verworfen (Tor hat abgelehnt oder GPU-Fehler): Slot wieder frei, ohne veröffentlicht zu werden.
    func finishBackdropWrite(_ lease: BackdropLease) {
        backdropLock.lock(); lease.writing = false; backdropLock.unlock()
    }
    /// B2: Schreiben abgeschlossen UND Veröffentlichung in EINEM geschützten Abschnitt: `writing = false` und `_backdrop = Slot`
    /// zugleich. Ab hier sperrt `claimBackdropSlot` den Slot über `_backdrop?.lease === lease`; es gibt kein Fenster, in dem ein
    /// zweiter Schreiber ihn zwischen Schreib-Ende und Veröffentlichung reservieren könnte. Aufruf nur unter `gate.lock`.
    func commitBackdropWrite(_ lease: BackdropLease, backdrop: RenderBackdrop) {
        backdropLock.lock()
        lease.writing = false
        _backdrop = backdrop
        backdropLock.unlock()
    }
    /// Prüfungen: Zustand eines Slots in EINEM geschützten Abschnitt (Lesezugriffe, wird beschrieben, ist veröffentlicht).
    func backdropSlotState(_ lease: BackdropLease) -> (reads: Int, writing: Bool, published: Bool) {
        backdropLock.lock(); defer { backdropLock.unlock() }
        return (lease.reads, lease.writing, _backdrop?.lease === lease)
    }
    /// Prüfungen/Diagnose: wird der Slot gerade beschrieben?
    func backdropWriting(_ lease: BackdropLease) -> Bool {
        backdropLock.lock(); defer { backdropLock.unlock() }
        return lease.writing
    }
    /// Prüfungen/Diagnose: offene Lesezugriffe eines Slots.
    func backdropReads(_ lease: BackdropLease) -> Int {
        backdropLock.lock(); defer { backdropLock.unlock() }
        return lease.reads
    }
    var supportsJelly: Bool { bodyJellyPipeline != nil && finalOptikPipeline != nil }
    private let statsLock = NSLock()
    private var _stats = Stats()
    private let captureQueue = DispatchQueue(label: "com.m01n.superbubble.capture", qos: .utility)

    static let shadowSize = 1024
    static let sampleCount = 4
    static let colorFormat: MTLPixelFormat = .rgba16Float
    static let phaseFormat: MTLPixelFormat = .r8Unorm
    static let depthFormat: MTLPixelFormat = .depth32Float
    static let drawableFormat: MTLPixelFormat = .bgra8Unorm
    // Mesh wie im aktuellen Original (visualizer.html: rings = 144, sides = 88)
    static let rings = 144, sides = 88

    var stats: Stats {
        statsLock.lock(); defer { statsLock.unlock() }
        return _stats
    }
    var hasTargets: Bool { targets != nil }

    private func mutateStats(_ body: (inout Stats) -> Void) {
        statsLock.lock(); body(&_stats); statsLock.unlock()
    }

    // MARK: Eigene Farbe (Farb-ID 6)
    //
    // Eigene Metal-Kompilationseinheit (Makro SUPERBUBBLE_CUSTOM_PASS), erst bei Bedarf übersetzt (einmalig ~0,3–0,8 s kalt)
    // auf einer eigenen seriellen Queue. Zustand und fertige Pipelines liegen getrennt davon unter einem kurzen Lock: Abfrage
    // und Renderpfad warten NIE auf die Übersetzung. Bis sie fertig ist, zeichnet Farb-ID 6 die farblich nächste feste Farbe;
    // danach hängen die Pipelines atomar ein und die Warteliste (Vorschau, Porträt, Overlay) läuft auf dem Hauptthread.
    // Die Pipelines der 6 festen Farben bleiben unverändert (bitgleich), und ohne eigene Farbe kostet das nichts.

    private struct OwnColorPipelines {
        let body: MTLRenderPipelineState, bodyNotch: MTLRenderPipelineState
        let jelly: MTLRenderPipelineState?, jellyNotch: MTLRenderPipelineState?
        let symbol: MTLRenderPipelineState
        /// Bauch-Ablage: Vertex-Name + Fragment-Name wie `bellyPipelines`.
        let belly: [String: MTLRenderPipelineState]
    }
    private enum OwnColorState { case idle, compiling, ready(OwnColorPipelines), failed }
    /// Shader-Quelle (auch für die bei Bedarf übersetzten Einheiten: eigene Farbe, freie 3D-Stile).
    let shaderSource: String

    // MARK: Freie 3D-Stile (Etappe 1)
    //
    // Pipelines, Render-Ziele (Szene + Bloom-Pyramide) und Übersetzung liegen in FreeBubbleRenderer.swift. Hier nur der Halter:
    // nil, solange kein freier Stil gezeichnet wurde. `.classic` liest ihn nie (Render-Pfad und Pipelines unverändert).
    var freePath: FreePathResourceHolder?
    /// Nur Übersetzen (seriell, Hintergrund). Niemand wartet darauf außer `waitForOwnColor` (Prüfläufe, Grafiktest).
    private let ownColorQueue = DispatchQueue(label: "com.m01n.superbubble.eigene-farbe", qos: .userInitiated)
    /// Kurzer Lock nur für Zustand, fertige Pipelines und Warteliste (nie während des Übersetzens gehalten).
    private let ownColorLock = NSLock()
    private var ownColorState = OwnColorState.idle
    private var ownColorWaiters: [() -> Void] = []
    /// Zuletzt abgeleitete Palette (die Wunschfarbe ändert sich selten, Frames kommen mit 60 Hz).
    private var ownColorCache: (color: CustomBubbleColor, uniforms: [Float])?

    /// Pipelines der eigenen Farbe fertig (nicht blockierend: während des Übersetzens sofort false).
    var ownColorReady: Bool { readyOwnColor() != nil }

    private func readyOwnColor() -> OwnColorPipelines? {
        ownColorLock.lock(); defer { ownColorLock.unlock() }
        if case .ready(let p) = ownColorState { return p }
        return nil
    }

    /// Übersetzt die Shader der eigenen Farbe im Hintergrund (einmalig). `then` läuft auf dem Hauptthread, sobald sie fertig
    /// (oder endgültig nicht verfügbar) sind – sofort, falls das schon so ist.
    func prepareOwnColor(then: (() -> Void)? = nil) {
        ownColorLock.lock()
        switch ownColorState {
        case .ready, .failed:
            ownColorLock.unlock()
            if let then { DispatchQueue.main.async(execute: then) }
            return
        case .compiling:
            if let then { ownColorWaiters.append(then) }
            ownColorLock.unlock()
            return
        case .idle:
            ownColorState = .compiling
            if let then { ownColorWaiters.append(then) }
            ownColorLock.unlock()
        }
        ownColorQueue.async { [weak self] in
            guard let self else { return }
            let built = self.buildOwnColorPipelines()
            self.ownColorLock.lock()
            self.ownColorState = built.map { .ready($0) } ?? .failed
            let waiters = self.ownColorWaiters
            self.ownColorWaiters = []
            self.ownColorLock.unlock()
            DispatchQueue.main.async { waiters.forEach { $0() } }
        }
    }

    /// Nur Prüfläufe und `--grafiktest`: startet das Übersetzen und wartet, bis es fertig ist. true = Pipelines bereit.
    @discardableResult
    func waitForOwnColor() -> Bool {
        prepareOwnColor()
        ownColorQueue.sync {}
        return ownColorReady
    }

    private static func vertexDescriptor() -> MTLVertexDescriptor {
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float2
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        vd.layouts[0].stride = MemoryLayout<Float>.stride * 2
        vd.layouts[0].stepFunction = .perVertex
        return vd
    }

    /// Einmaliger Versuch (nur auf `ownColorQueue`); schlägt er fehl (z. B. ältere Shader-Quelle in Prüfwerkzeugen), zeichnet
    /// Farb-ID 6 dauerhaft in der farblich nächsten festen Farbe statt gar nicht.
    private func buildOwnColorPipelines() -> OwnColorPipelines? {
        dispatchPrecondition(condition: .onQueue(ownColorQueue))
        let t0 = CFAbsoluteTimeGetCurrent()
        do {
            let options = MTLCompileOptions()
            options.preprocessorMacros = ["SUPERBUBBLE_EMPTY_PASS": NSNumber(value: 1), "SUPERBUBBLE_CUSTOM_PASS": NSNumber(value: 1)]
            let lib = try device.makeLibrary(source: shaderSource, options: options)
            guard let bodyFS = lib.makeFunction(name: "body_custom_fs"), let symbolFS = lib.makeFunction(name: "symbol_custom_fs"),
                  let bodyVS = lib.makeFunction(name: "body_vs"), let symbolVS = lib.makeFunction(name: "symbol_vs") else { return nil }
            let bd = MTLRenderPipelineDescriptor()
            bd.vertexDescriptor = BubbleRenderer.vertexDescriptor()
            bd.rasterSampleCount = BubbleRenderer.sampleCount
            bd.colorAttachments[0].pixelFormat = BubbleRenderer.colorFormat
            bd.colorAttachments[1].pixelFormat = BubbleRenderer.phaseFormat
            bd.depthAttachmentPixelFormat = BubbleRenderer.depthFormat
            func pipeline(_ vs: MTLFunction?, _ fs: MTLFunction?, _ label: String) throws -> MTLRenderPipelineState? {
                guard let vs, let fs else { return nil }
                bd.label = label; bd.vertexFunction = vs; bd.fragmentFunction = fs
                return try device.makeRenderPipelineState(descriptor: bd)
            }
            let notchVS = lib.makeFunction(name: "body_notch_vs") ?? bodyVS
            guard let body = try pipeline(bodyVS, bodyFS, "Körper (eigene Farbe)"),
                  let bodyNotch = try pipeline(notchVS, bodyFS, "Körper (eigene Farbe, Notch)") else { return nil }
            let jellyFS = lib.makeFunction(name: "body_jelly_custom_fs")
            let jellyVS = lib.makeFunction(name: "body_jelly_vs"), jellyNotchVS = lib.makeFunction(name: "body_jelly_notch_vs")
            let jelly = try pipeline(jellyVS, jellyFS, "Götterspeise (eigene Farbe)")
            let jellyNotch = try pipeline(jellyNotchVS, jellyFS, "Götterspeise (eigene Farbe, Notch)")
            var belly: [String: MTLRenderPipelineState] = [:]
            for (fs, vs, nvs) in [("body_custom_belly_fs", "body_vs", "body_notch_vs"),
                                  ("body_jelly_custom_belly_fs", "body_jelly_vs", "body_jelly_notch_vs")] {
                for v in [vs, nvs] {
                    if let p = try pipeline(lib.makeFunction(name: v), lib.makeFunction(name: fs), fs) { belly[v + fs] = p }
                }
            }
            let yd = MTLRenderPipelineDescriptor()
            yd.label = "Symbole (eigene Farbe)"
            yd.vertexFunction = symbolVS
            yd.fragmentFunction = symbolFS
            yd.rasterSampleCount = BubbleRenderer.sampleCount
            yd.isAlphaToCoverageEnabled = true
            yd.colorAttachments[0].pixelFormat = BubbleRenderer.colorFormat
            yd.colorAttachments[1].pixelFormat = BubbleRenderer.phaseFormat
            yd.depthAttachmentPixelFormat = BubbleRenderer.depthFormat
            let symbol = try device.makeRenderPipelineState(descriptor: yd)
            mutateStats { $0.ownColorCompileMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000 }
            return OwnColorPipelines(body: body, bodyNotch: bodyNotch, jelly: jelly, jellyNotch: jellyNotch, symbol: symbol, belly: belly)
        } catch {
            NSLog("Superbubble: Shader für die eigene Farbe nicht verfügbar: \(error)")
            return nil
        }
    }

    init(device: MTLDevice, shaderSource: String) throws {
        self.device = device
        self.shaderSource = shaderSource
        guard let q = device.makeCommandQueue() else { throw RendererError.noCommandQueue }
        queue = q

        let library: MTLLibrary
        let bellyLibrary: MTLLibrary?
        do {
            let full = try device.makeLibrary(source: shaderSource, options: nil)
            if full.functionNames.contains("body_belly_fs") {
                // Metal can share arithmetic across entry points. Keep the original
                // pipelines in their own compilation unit to preserve F3 rounding.
                let options = MTLCompileOptions()
                options.preprocessorMacros = ["SUPERBUBBLE_EMPTY_PASS": NSNumber(value: 1)]
                library = try device.makeLibrary(source: shaderSource, options: options)
                bellyLibrary = full
            } else {
                library = full
                bellyLibrary = nil
            }
        } catch {
            throw RendererError.shaderCompile("\(error)")
        }
        func fn(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else { throw RendererError.shaderCompile(L10n.f("Funktion %@ fehlt", name)) }
            return f
        }

        let vd = BubbleRenderer.vertexDescriptor()

        do {
            let sd = MTLRenderPipelineDescriptor()
            sd.label = "Schatten"
            sd.vertexFunction = try fn("shadow_vs")
            sd.fragmentFunction = nil
            sd.vertexDescriptor = vd
            sd.depthAttachmentPixelFormat = BubbleRenderer.depthFormat
            shadowPipeline = try device.makeRenderPipelineState(descriptor: sd)
            if let f = library.makeFunction(name: "shadow_notch_vs") {
                sd.label = "Schatten (Notch)"
                sd.vertexFunction = f
                shadowNotchPipeline = try device.makeRenderPipelineState(descriptor: sd)
            } else { shadowNotchPipeline = nil }

            let bd = MTLRenderPipelineDescriptor()
            bd.label = "Körper"
            bd.vertexFunction = try fn("body_vs")
            bd.fragmentFunction = try fn("body_fs")
            bd.vertexDescriptor = vd
            bd.rasterSampleCount = BubbleRenderer.sampleCount
            bd.colorAttachments[0].pixelFormat = BubbleRenderer.colorFormat
            bd.colorAttachments[1].pixelFormat = BubbleRenderer.phaseFormat
            bd.depthAttachmentPixelFormat = BubbleRenderer.depthFormat
            bodyPipeline = try device.makeRenderPipelineState(descriptor: bd)
            if let f = library.makeFunction(name: "body_notch_vs") {
                bd.label = "Körper (Notch)"
                bd.vertexFunction = f
                bodyNotchPipeline = try device.makeRenderPipelineState(descriptor: bd)
            } else { bodyNotchPipeline = nil }

            // LAB: Symbole über dem Kopf – gleiche Ziele wie der Körper, Kanten per Alpha-to-Coverage (4x MSAA).
            let yd = MTLRenderPipelineDescriptor()
            yd.label = "Symbole"
            yd.vertexFunction = try fn("symbol_vs")
            yd.fragmentFunction = try fn("symbol_fs")
            yd.rasterSampleCount = BubbleRenderer.sampleCount
            yd.isAlphaToCoverageEnabled = true
            yd.colorAttachments[0].pixelFormat = BubbleRenderer.colorFormat
            yd.colorAttachments[1].pixelFormat = BubbleRenderer.phaseFormat
            yd.depthAttachmentPixelFormat = BubbleRenderer.depthFormat
            symbolPipeline = try device.makeRenderPipelineState(descriptor: yd)

            // LAB Götterspeise: eigene Oberflächennormale. Ältere Prüfshader nutzen die klassischen Vertices.
            if let jf = library.makeFunction(name: "body_jelly_fs") {
                func jellyPipelines(_ fragment: MTLFunction) throws -> (MTLRenderPipelineState, MTLRenderPipelineState?) {
                    bd.label = fragment.name
                    bd.vertexFunction = try library.makeFunction(name: "body_jelly_vs") ?? fn("body_vs")
                    bd.fragmentFunction = fragment
                    let regular = try device.makeRenderPipelineState(descriptor: bd)
                    guard let notch = library.makeFunction(name: "body_notch_vs") else { return (regular, nil) }
                    bd.vertexFunction = library.makeFunction(name: "body_jelly_notch_vs") ?? notch
                    return (regular, try device.makeRenderPipelineState(descriptor: bd))
                }
                (bodyJellyPipeline, bodyJellyNotchPipeline) = try jellyPipelines(jf)
                if let standard = library.makeFunction(name: "body_jelly_standard_fs") {
                    (standardJellyPipeline, standardJellyNotchPipeline) = try jellyPipelines(standard)
                } else { standardJellyPipeline = nil; standardJellyNotchPipeline = nil }
            } else {
                bodyJellyPipeline = nil; bodyJellyNotchPipeline = nil
                standardJellyPipeline = nil; standardJellyNotchPipeline = nil
            }

            for (fs, vs, notchVS) in [
                ("body_belly_fs", "body_vs", "body_notch_vs"),
                ("body_jelly_belly_fs", "body_jelly_vs", "body_jelly_notch_vs"),
                ("body_jelly_standard_belly_fs", "body_jelly_vs", "body_jelly_notch_vs")
            ] {
                guard let fragment = bellyLibrary?.makeFunction(name: fs) else { continue } // historical reference shaders
                bd.fragmentFunction = fragment
                for vertex in [vs, notchVS] {
                    bd.vertexFunction = try fn(vertex)
                    bellyPipelines[vertex + fs] = try device.makeRenderPipelineState(descriptor: bd)
                }
            }

            let fd = MTLRenderPipelineDescriptor()
            fd.label = "Abschluss"
            fd.vertexFunction = try fn("quad_vs")
            fd.fragmentFunction = try fn("final_fs")
            fd.colorAttachments[0].pixelFormat = BubbleRenderer.drawableFormat
            finalPipeline = try device.makeRenderPipelineState(descriptor: fd)
            if let of = library.makeFunction(name: "final_optik_fs") {
                fd.label = "Abschluss (Optik)"
                fd.fragmentFunction = of
                finalOptikPipeline = try device.makeRenderPipelineState(descriptor: fd)
            } else { finalOptikPipeline = nil }
        } catch let e as RendererError {
            throw e
        } catch {
            throw RendererError.pipeline("\(error)")
        }

        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .less
        dd.isDepthWriteEnabled = true
        guard let ds = device.makeDepthStencilState(descriptor: dd) else { throw RendererError.resource("DepthStencilState") }
        depthState = ds
        // Symbole liegen immer vor der Figur und schreiben keine Tiefe.
        let sd2 = MTLDepthStencilDescriptor()
        sd2.depthCompareFunction = .always
        sd2.isDepthWriteEnabled = false
        guard let sds = device.makeDepthStencilState(descriptor: sd2) else { throw RendererError.resource("DepthStencilState Symbole") }
        symbolDepthState = sds

        // Mesh: identisch zum Original (aUV = (y/rings, x/sides*2π), Dreiecke a,b,a+1 / a+1,b,b+1)
        let rings = BubbleRenderer.rings, sides = BubbleRenderer.sides
        var positions = [Float]()
        positions.reserveCapacity((rings + 1) * (sides + 1) * 2)
        for y in 0...rings {
            for x in 0...sides {
                positions.append(Float(y) / Float(rings))
                positions.append(Float(x) / Float(sides) * Float.pi * 2)
            }
        }
        var indices = [UInt16]()
        indices.reserveCapacity(rings * sides * 6)
        for y in 0..<rings {
            for x in 0..<sides {
                let a = UInt16(y * (sides + 1) + x), b = a + UInt16(sides + 1)
                indices.append(contentsOf: [a, b, a + 1, a + 1, b, b + 1])
            }
        }
        guard let vb = device.makeBuffer(bytes: positions, length: positions.count * MemoryLayout<Float>.stride, options: .storageModeShared),
              let ib = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt16>.stride, options: .storageModeShared) else {
            throw RendererError.resource("Mesh-Buffer")
        }
        vertexBuffer = vb
        indexBuffer = ib
        indexCount = indices.count
        // 1×1-Platzhalter für die Hintergrund-Textur (Götterspeise ohne Bildschirmaufnahme: der Shader liest sie dann nicht).
        let dd1 = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: 1, height: 1, mipmapped: false)
        dd1.usage = .shaderRead
        dd1.storageMode = device.hasUnifiedMemory ? .shared : .managed
        let dummy = device.makeTexture(descriptor: dd1)
        var px: [UInt8] = [0, 0, 0, 255]
        dummy?.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
        dummy?.label = "Hintergrund (Platzhalter)"
        dummyBackdrop = dummy
    }

    // MARK: LAB Optik

    /// Zustand eines Frames: Uniforms (Simulation + Optik), Götterspeise-Pfad, Hintergrund, Abschluss-Variante.
    private struct FramePlan {
        var uniforms: [Float]
        /// Farb-ID 6 mit verfügbaren Pipelines der eigenen Farbe.
        var ownColor: OwnColorPipelines?
        var jelly: Bool
        var backdrop: RenderBackdrop?
        var optikFinal: Bool
        var peek: Float
        /// Mikrofon-Warnung: rotes Kreuz auf dem Gesicht (nil = keine Warnung, der Abschluss bleibt exakt wie bisher).
        var warnCross: WarnCross? = nil
    }

    /// Gibt den Lesezugriff des Frames auf den Hintergrund erst frei, wenn die GPU den Command-Buffer abgeschlossen hat.
    private func holdBackdrop(_ plan: FramePlan, until cb: MTLCommandBuffer) {
        guard let lease = plan.backdrop?.lease else { return }
        cb.addCompletedHandler { [weak self] _ in self?.releaseBackdropRead(lease) }
    }

    /// Füllt die Uniforms für einen Frame: Simulation, dann Licht und Götterspeise, dann (nur Prüfwerkzeuge) der Patch.
    private func planFrame(sim: BubbleSim, colorId: Int, customColor: CustomBubbleColor, width: Int, height: Int, optics o: RenderOptics) -> FramePlan {
        var own: OwnColorPipelines?
        var drawnId = colorId
        if colorId == CustomBubbleColor.colorId {
            own = readyOwnColor()
            if own == nil {
                prepareOwnColor()                           // nicht blockierend; der nächste Frame nach dem Einhängen zeigt sie
                drawnId = customColor.nearestPresetId       // bis dahin farblich nächste feste Farbe (kein Lava-Aufblitzen)
                mutateStats { $0.ownColorFallbackFrames += 1 }
            }
        }
        sim.fillUniforms(&uniforms, colorId: drawnId)
        let oc = BubbleRenderer.ownColorOffset
        if own != nil {
            if ownColorCache?.color != customColor { ownColorCache = (customColor, customColor.shaderUniforms()) }
            for (i, v) in ownColorCache!.uniforms.enumerated() { uniforms[oc + i] = v }
        } else {
            for i in oc..<BubbleRenderer.uniformFloatCount { uniforms[i] = 0 }   // feste Farben lesen `own` nie
        }
        let base = BubbleSim.uniformVec4Count * 4
        let rig = LightRig.uniforms(direction: o.lightMode.direction(for: sim.position))
        for i in 0..<LightRig.floatCount { uniforms[base + i] = rig[i] }
        // Götterspeise-Shader NUR mit echten Live-Pixeln (Bildschirmaufnahme bzw. Vorschau-Motiv). Ohne Hintergrund bleibt die
        // Figur das deckende 3D-Gel (body_fs): nie eine blasse Transparenzscheibe über unverzerrtem Grund.
        let bd = o.jellyEnabled && supportsJelly ? acquireBackdropForFrame() : nil   // Lesezugriff bis zum Ende dieses Command-Buffers
        let jelly = bd != nil
        let j = base + LightRig.floatCount
        uniforms[j] = Float(min(1, max(0, o.jellyStrength.isFinite ? o.jellyStrength : JellyStrengthSetting.standard)))
        uniforms[j + 1] = bd != nil ? 1 : 0
        uniforms[j + 2] = Float(width)
        uniforms[j + 3] = Float(height)
        uniforms[j + 4] = Float(bd?.uvOrigin.x ?? 0)
        uniforms[j + 5] = Float(bd?.uvOrigin.y ?? 0)
        uniforms[j + 6] = Float(bd?.uvSize.w ?? 1)
        uniforms[j + 7] = Float(bd?.uvSize.h ?? 1)
        let shadow = o.bezelShadow
        uniforms[j + 8] = Float(shadow.strength)
        uniforms[j + 9] = Float(shadow.softness)
        uniforms[j + 10] = Float(shadow.depth)
        uniforms[j + 11] = shadow == .legacyVariantB ? 0 : 1
        var u = uniforms
        if let patch = debugUniformPatch {
            patch(&u)
            // Ältere Prüf-Patches kennen nur die Simulations-Uniforms: fehlende Optik-Werte wieder anhängen.
            if u.count < uniforms.count { u += uniforms[u.count...] }
        }
        let peek = Float(min(1, max(0, o.hoverPeek.isFinite ? o.hoverPeek : 0)))
        return FramePlan(uniforms: u, ownColor: own, jelly: jelly, backdrop: bd, optikFinal: finalOptikPipeline != nil && (jelly || peek > 0.0005), peek: peek,
                         warnCross: sim.micWarningCrossAlpha > 0.001 ? BubbleRenderer.warnCross(for: sim, width: width, height: height) : nil)
    }

    // MARK: Ressourcen

    private func makeShadowTexture() -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: BubbleRenderer.depthFormat, width: BubbleRenderer.shadowSize, height: BubbleRenderer.shadowSize, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let t = device.makeTexture(descriptor: d)
        t?.label = "Shadowmap"
        return t
    }

    private func ensureShadowTexture() -> MTLTexture? {
        if let t = shadowTexture { return t }
        shadowTexture = makeShadowTexture()
        return shadowTexture
    }

    private func ensureTargets(width: Int, height: Int) -> Targets? {
        if let t = targets, t.width == width, t.height == height { return t }
        targets = nil
        guard let t = makeTargets(width: width, height: height) else { return nil }
        targets = t
        mutateStats { $0.targetAllocations += 1 }
        return t
    }

    /// Größenabhängige Render-Ziele (ohne sie zu behalten).
    private func makeTargets(width: Int, height: Int) -> Targets? {
        let levels = Int(floor(log2(Double(max(width, height))))) + 1

        func ms(_ format: MTLPixelFormat, _ label: String) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.textureType = .type2DMultisample
            d.sampleCount = BubbleRenderer.sampleCount
            d.usage = .renderTarget
            // Auf Apple-GPUs brauchen die MSAA-Ebenen keinen Speicher außerhalb des Tile-Speichers.
            d.storageMode = device.hasUnifiedMemory ? .memoryless : .private
            let t = device.makeTexture(descriptor: d)
            t?.label = label
            return t
        }
        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: BubbleRenderer.colorFormat, width: width, height: height, mipmapped: true)
        cd.mipmapLevelCount = levels
        cd.usage = [.renderTarget, .shaderRead]
        cd.storageMode = .private
        let pd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: BubbleRenderer.phaseFormat, width: width, height: height, mipmapped: false)
        pd.usage = [.renderTarget, .shaderRead]
        pd.storageMode = .private

        guard let msColor = ms(BubbleRenderer.colorFormat, "MSAA Farbe"),
              let msPhase = ms(BubbleRenderer.phaseFormat, "MSAA Phase"),
              let msDepth = ms(BubbleRenderer.depthFormat, "MSAA Tiefe"),
              let color = device.makeTexture(descriptor: cd),
              let phase = device.makeTexture(descriptor: pd) else { return nil }
        color.label = "Farbe (HDR, Mips)"
        phase.label = "Phase"
        return Targets(width: width, height: height, levels: levels, msColor: msColor, msPhase: msPhase, msDepth: msDepth, color: color, phase: phase)
    }

    /// Gibt alle größenabhängigen Texturen frei (im verborgenen Zustand hält das Lab keine Render-Ziele).
    func releaseTransientResources() {
        freePath?.releaseTargets()
        if targets != nil || shadowTexture != nil {
            targets = nil
            shadowTexture = nil
            mutateStats { $0.targetReleases += 1 }
        }
    }

    // MARK: Zeichnen

    private func commit(_ cb: MTLCommandBuffer) {
        cb.addCompletedHandler { [weak self] buf in
            let gpu = (buf.gpuEndTime - buf.gpuStartTime) * 1000
            self?.mutateStats {
                $0.lastGPUms = gpu
                if gpu > $0.maxGPUms { $0.maxGPUms = gpu }
            }
        }
        cb.commit()
        mutateStats { $0.commandBuffersCommitted += 1 }
    }

    /// Ein einzelner transparenter Frame (letzter Frame vor `orderOut`, damit beim nächsten Auftauchen kein altes Bild aufblitzt).
    func renderClear(in view: MTKView) {
        guard let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cb = queue.makeCommandBuffer() else {
            mutateStats { $0.skippedNoDrawable += 1 }
            return
        }
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        rpd.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: rpd) {
            enc.label = "Transparenz"
            enc.endEncoding()
        }
        cb.present(drawable)
        commit(cb)
        mutateStats { $0.clearFrames += 1 }
    }

    /// Vollständiger Figur-Frame. `captureURL` schreibt zusätzlich exakt diesen Frame als PNG (nur Diagnose/Grafiktest).
    /// Nur Prüfwerkzeuge/Belege (in der App immer nil): verändert die Uniforms eines Frames nach `fillUniforms`,
    /// z. B. Ripples ausblenden, um deren Beitrag als Differenzbild zu zeigen.
    var debugUniformPatch: ((inout [Float]) -> Void)?

    /// `customColor`: Wunschfarbe, gilt nur bei `colorId == CustomBubbleColor.colorId` (6).
    func render(in view: MTKView, sim: BubbleSim, colorId: Int, customColor: CustomBubbleColor = .standard, captureURL: URL? = nil) {
        let t0 = CFAbsoluteTimeGetCurrent()
        let size = view.drawableSize
        let w = max(2, Int(size.width)), h = max(2, Int(size.height))
        guard let shadowTex = ensureShadowTexture(), let tg = ensureTargets(width: w, height: h) else {
            mutateStats { $0.skippedNoDrawable += 1 }
            return
        }
        guard let finalRPD = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cb = queue.makeCommandBuffer() else {
            mutateStats { $0.skippedNoDrawable += 1 }
            return
        }
        let plan = planFrame(sim: sim, colorId: colorId, customColor: customColor, width: w, height: h, optics: optics)
        holdBackdrop(plan, until: cb)
        let drawSymbols = sim.symbolsActive
        encodeScene(cb, shadowTex: shadowTex, targets: tg, drawSymbols: drawSymbols, plan: plan)
        func encodeFinal(_ rpd: MTLRenderPassDescriptor) {
            encodeFinalPass(cb, rpd, targets: tg, width: w, height: h, clock: sim.clockTime, plan: plan)
        }
        encodeFinal(finalRPD)

        // Optional: derselbe Abschluss-Pass noch einmal in eine auslesbare Textur (nur Diagnose, nur Apple-GPU).
        if let url = captureURL, device.hasUnifiedMemory {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: BubbleRenderer.drawableFormat, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .shared
            if let tex = device.makeTexture(descriptor: d) {
                let rpd = MTLRenderPassDescriptor()
                rpd.colorAttachments[0].texture = tex
                encodeFinal(rpd)
                cb.addCompletedHandler { [weak self] _ in
                    self?.captureQueue.async {
                        if BubbleRenderer.writePNG(texture: tex, to: url) {
                            self?.mutateStats { $0.capturesWritten += 1 }
                        } else {
                            NSLog("Superbubble: Frame-Ausgabe fehlgeschlagen: \(url.lastPathComponent)")
                        }
                    }
                }
            }
        }

        cb.present(drawable)
        commit(cb)
        let cpu = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        mutateStats {
            $0.renderedFrames += 1
            if drawSymbols { $0.symbolFrames += 1 }
            if plan.jelly { $0.jellyFrames += 1 }
            if plan.backdrop != nil { $0.backdropFrames += 1 }
            if plan.optikFinal { $0.optikFinalFrames += 1 }
            if plan.ownColor != nil { $0.ownColorFrames += 1 }
            $0.lastFrameCPUms = cpu
        }
    }

    // MARK: Pässe (gemeinsam für Bildschirm und Offscreen)

    /// Pässe 1–3: Schatten, Körper (4x MSAA, optional Symbole) mit Resolve, Mipmaps. Nutzt die zuvor gefüllten `uniforms`.
    private func encodeScene(_ cb: MTLCommandBuffer, shadowTex: MTLTexture, targets tg: Targets, drawSymbols: Bool, plan: FramePlan) {
        let uniforms = plan.uniforms
        // LAB Notch: sym.w (Index 99) > 0 nur bei `oben-mitte` direkt unter einer Notch.
        let notchMode = uniforms[99] > 0
        let uniformLength = uniforms.count * MemoryLayout<Float>.stride

        // 1. Schatten
        let srp = MTLRenderPassDescriptor()
        srp.depthAttachment.texture = shadowTex
        srp.depthAttachment.loadAction = .clear
        srp.depthAttachment.clearDepth = 1
        srp.depthAttachment.storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: srp) {
            enc.label = "Schatten"
            enc.setRenderPipelineState(notchMode ? (shadowNotchPipeline ?? shadowPipeline) : shadowPipeline)
            enc.setDepthStencilState(depthState)
            enc.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(uniforms, length: uniformLength, index: 1)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: indexBuffer, indexBufferOffset: 0)
            enc.endEncoding()
        }

        // 2. Körper (MSAA) mit Resolve in die Einzelsample-Ziele
        let brp = MTLRenderPassDescriptor()
        brp.colorAttachments[0].texture = tg.msColor
        brp.colorAttachments[0].resolveTexture = tg.color
        brp.colorAttachments[0].loadAction = .clear
        brp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        brp.colorAttachments[0].storeAction = .multisampleResolve
        brp.colorAttachments[1].texture = tg.msPhase
        brp.colorAttachments[1].resolveTexture = tg.phase
        brp.colorAttachments[1].loadAction = .clear
        brp.colorAttachments[1].clearColor = MTLClearColorMake(0, 0, 0, 0)
        brp.colorAttachments[1].storeAction = .multisampleResolve
        brp.depthAttachment.texture = tg.msDepth
        brp.depthAttachment.loadAction = .clear
        brp.depthAttachment.clearDepth = 1
        brp.depthAttachment.storeAction = .dontCare
        if let enc = cb.makeRenderCommandEncoder(descriptor: brp) {
            enc.label = "Körper"
            if let own = plan.ownColor, !plan.jelly || own.jelly != nil {
                if plan.jelly, let jp = own.jelly {
                    enc.setRenderPipelineState(notchMode ? (own.jellyNotch ?? jp) : jp)
                    enc.setFragmentTexture(plan.backdrop?.texture ?? dummyBackdrop, index: 1)
                } else {
                    enc.setRenderPipelineState(notchMode ? own.bodyNotch : own.body)
                }
            } else if plan.jelly, let jp = bodyJellyPipeline {
                let standard = uniforms[BubbleRenderer.bezelAdjustableIndex] <= 0
                let regular = standard ? (standardJellyPipeline ?? jp) : jp
                let notch = standard ? (standardJellyNotchPipeline ?? bodyJellyNotchPipeline) : bodyJellyNotchPipeline
                enc.setRenderPipelineState(notchMode ? (notch ?? regular) : regular)
                enc.setFragmentTexture(plan.backdrop?.texture ?? dummyBackdrop, index: 1)
            } else {
                enc.setRenderPipelineState(notchMode ? (bodyNotchPipeline ?? bodyPipeline) : bodyPipeline)
            }
            if !bellyUniforms.isEmpty, let atlas = bellyAtlas {
                let standard = uniforms[BubbleRenderer.bezelAdjustableIndex] <= 0
                let own = plan.ownColor
                let fs = own != nil ? (plan.jelly ? "body_jelly_custom_belly_fs" : "body_custom_belly_fs")
                    : plan.jelly ? (standard ? "body_jelly_standard_belly_fs" : "body_jelly_belly_fs") : "body_belly_fs"
                let vs = plan.jelly ? (notchMode ? "body_jelly_notch_vs" : "body_jelly_vs") : (notchMode ? "body_notch_vs" : "body_vs")
                if let pipeline = own != nil ? own?.belly[vs + fs] : bellyPipelines[vs + fs] {
                    enc.setRenderPipelineState(pipeline)
                    enc.setFragmentBytes(bellyUniforms, length: bellyUniforms.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
                    enc.setFragmentTexture(atlas, index: 2)
                    bellyFrames += 1
                }
            }
            enc.setDepthStencilState(depthState)
            enc.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(uniforms, length: uniformLength, index: 1)
            enc.setFragmentBytes(uniforms, length: uniformLength, index: 1)
            enc.setFragmentTexture(shadowTex, index: 0)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: indexBuffer, indexBufferOffset: 0)
            if drawSymbols {
                enc.setRenderPipelineState(plan.ownColor?.symbol ?? symbolPipeline)
                enc.setDepthStencilState(symbolDepthState)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            enc.endEncoding()
        }

        // 3. Mipmaps für den Bloom
        if let blit = cb.makeBlitCommandEncoder() {
            blit.label = "Mipmaps"
            blit.generateMipmaps(for: tg.color)
            blit.endEncoding()
        }
    }

    /// Pass 4: Abschluss (Bloom, ACES, Alpha) in das übergebene Ziel.
    private func encodeFinalPass(_ cb: MTLCommandBuffer, _ rpd: MTLRenderPassDescriptor, targets tg: Targets, width w: Int, height h: Int, clock: Double,
                                 plan: FramePlan) {
        var fin: [Float] = [
            Float(w), Float(h), Float(tg.width), Float(tg.height),
            1.0, Float(clock), 1.0, plan.optikFinal ? plan.peek : 0,
            Float(min(3, tg.levels - 1)), Float(min(5, tg.levels - 1)), Float(min(7, tg.levels - 1)), 0
        ]
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        rpd.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else { return }
        enc.label = "Abschluss"
        enc.setRenderPipelineState(plan.optikFinal ? (finalOptikPipeline ?? finalPipeline) : finalPipeline)
        enc.setFragmentBytes(&fin, length: fin.count * MemoryLayout<Float>.stride, index: 0)
        enc.setFragmentTexture(tg.color, index: 0)
        enc.setFragmentTexture(tg.phase, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if let wc = plan.warnCross { encodeMicWarning(enc, wc) }
        enc.endEncoding()
    }

    // MARK: Mikrofon-Warnung (rotes Kreuz)

    /// Kreuz auf dem Gesicht der klassischen Figur, in Zielpixeln (Ursprung oben links). Mitte = echte Gesichtsmitte
    /// (Kopfmitte + gedrehter `faceOff`, wie im Shader), Größe aus dem sichtbaren Kopfradius, Drehung = Kopfneigung.
    static func warnCross(for sim: BubbleSim, width: Int, height: Int) -> WarnCross {
        let f = sim.warnFace
        let hw = max(sim.halfWidth, 1e-6), hh = max(sim.halfHeight, 1e-6)
        let px = (f.x / hw + 1) / 2 * Double(width), py = (0.5 - f.y / (2 * hh)) * Double(height)
        let pxPerWorld = Double(height) / (2 * hh)
        let pixelScale = Double(width) / max(sim.viewPoints.width, 1)
        return WarnCross(center: SIMD2(Float(px), Float(py)), half: Float(BubbleSim.warnCrossHalf * f.radius * pxPerWorld),
                         angle: Float(-f.tilt), alpha: Float(sim.micWarningCrossAlpha), stroke: Float(BubbleSim.warnCrossStroke),
                         pixelScale: Float(pixelScale), gray: Float(sim.micWarningCrossAlpha))
    }

    /// Pipeline des Kreuzes: nur der markierte Block aus Shaders.metal (wenige Millisekunden), einmalig und threadsicher.
    /// Fehlt der Block oder scheitert das Übersetzen, bleibt die Warnung ohne Kreuz (Label und Ton wirken weiter).
    func warnCrossPipeline() -> MTLRenderPipelineState? { warnPipelines().cross }

    /// Pipeline des Ausgrauens (Framebuffer-Fetch, ohne Mischen). Scheitert sie (GPU ohne Framebuffer-Fetch), bleibt die
    /// Figur farbig und das Kreuz wird trotzdem gezeichnet.
    func warnGrayPipeline() -> MTLRenderPipelineState? { warnPipelines().gray }

    /// Übersetzt den Block SUPERBUBBLE_WARN einmal und baut daraus beide Pipelines (je mit eigenem Fehlerfall).
    private func warnPipelines() -> (cross: MTLRenderPipelineState?, gray: MTLRenderPipelineState?) {
        warnCrossLock.lock(); defer { warnCrossLock.unlock() }
        if warnPassBuilt { return (warnCrossState, warnGrayState) }
        warnPassBuilt = true
        let lib: MTLLibrary
        do {
            guard let a = shaderSource.range(of: "\n// SUPERBUBBLE_WARN_BEGIN\n"),
                  let b = shaderSource.range(of: "\n// SUPERBUBBLE_WARN_END", range: a.upperBound..<shaderSource.endIndex) else {
                throw RendererError.shaderCompile("Block SUPERBUBBLE_WARN fehlt")
            }
            let src = "#include <metal_stdlib>\nusing namespace metal;\n" + shaderSource[a.upperBound..<b.lowerBound]
            let options = MTLCompileOptions()
            options.preprocessorMacros = ["SUPERBUBBLE_WARN_PASS": NSNumber(value: 1)]
            lib = try device.makeLibrary(source: src, options: options)
        } catch {
            NSLog("Superbubble: Shader der Mikrofon-Warnung nicht verfügbar: \(error)")
            return (nil, nil)
        }
        func pipeline(_ fragment: String, _ label: String, blend: Bool) -> MTLRenderPipelineState? {
            do {
                guard let vs = lib.makeFunction(name: "warn_quad_vs"), let fs = lib.makeFunction(name: fragment) else {
                    throw RendererError.shaderCompile("warn_quad_vs/\(fragment) fehlen")
                }
                let d = MTLRenderPipelineDescriptor()
                d.label = label
                d.vertexFunction = vs
                d.fragmentFunction = fs
                let c = d.colorAttachments[0]!
                c.pixelFormat = BubbleRenderer.drawableFormat
                if blend {
                    c.isBlendingEnabled = true
                    c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
                    c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
                    c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                return try device.makeRenderPipelineState(descriptor: d)
            } catch {
                NSLog("Superbubble: \(label) nicht verfügbar: \(error)")
                return nil
            }
        }
        warnCrossState = pipeline("warn_cross_fs", "Mikrofon-Warnung: Kreuz", blend: true)
        warnGrayState = pipeline("warn_gray_fs", "Mikrofon-Warnung: Ausgrauen", blend: false)
        return (warnCrossState, warnGrayState)
    }

    /// Mikrofon-Warnung im laufenden Abschluss-Encoder (Ziel: Drawable-Format, vormultipliziert): erst die fertige Figur
    /// ausgrauen (`wc.gray`), dann das flache Kreuz darüber. Ohne Warnung ruft niemand diese Funktion auf.
    func encodeMicWarning(_ enc: MTLRenderCommandEncoder, _ wc: WarnCross) {
        if wc.gray > 0.001, let g = warnGrayPipeline() {
            var u: [Float] = [min(1, wc.gray), 0, 0, 0]
            enc.setRenderPipelineState(g)
            enc.setFragmentBytes(&u, length: u.count * MemoryLayout<Float>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            mutateStats { $0.warnGrayFrames += 1 }
        }
        guard wc.alpha > 0.001, let p = warnCrossPipeline() else { return }
        var u: [Float] = [wc.center.x, wc.center.y, wc.half, wc.angle, wc.alpha, wc.stroke, wc.pixelScale, 0]
        enc.setRenderPipelineState(p)
        enc.setFragmentBytes(&u, length: u.count * MemoryLayout<Float>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        mutateStats { $0.warnCrossFrames += 1 }
    }

    // MARK: Offscreen (Einstellungsfenster: Farbporträts, Fenstertest-Vorschau)

    /// Rendert einen vollständigen Figur-Frame synchron (dieselben 4 Pässe) in eine auslesbare BGRA8-Textur und liefert ihn
    /// als CGImage (sRGB, vormultipliziertes Alpha, transparenter Grund). Braucht kein MTKView-Drawable. Alle Ziele sind
    /// temporär: danach hält der Renderer dafür nichts (die Ziele einer laufenden MTKView bleiben unberührt).
    /// Die Projektion hängt nur vom Layout der Simulation ab; `width`/`height` bestimmen allein die Pixelauflösung.
    /// `optics`: nil = aktueller Optik-Zustand des Renderers (Vorschau), sonst genau dieser (Farbporträts: immer Standard).
    /// Nur Prüfwerkzeuge (in der App immer nil): liefert nach jedem Offscreen-Frame den aufgelösten HDR-Farbpuffer
    /// (RGBA16F, Ebene 0, Zeilen von oben) für NaN/Inf-Prüfungen.
    var debugHDRReadback: ((_ rgba: [Float16], _ width: Int, _ height: Int) -> Void)?

    func renderOffscreen(sim: BubbleSim, colorId: Int, customColor: CustomBubbleColor = .standard, width: Int, height: Int,
                         optics: RenderOptics? = nil) -> CGImage? {
        let w = max(2, width), h = max(2, height)
        guard let shadowTex = makeShadowTexture(), let tg = makeTargets(width: w, height: h),
              let cb = queue.makeCommandBuffer() else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: BubbleRenderer.drawableFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let out = device.makeTexture(descriptor: d) else { return nil }
        out.label = "Offscreen"
        let plan = planFrame(sim: sim, colorId: colorId, customColor: customColor, width: w, height: h, optics: optics ?? self.optics)
        holdBackdrop(plan, until: cb)
        encodeScene(cb, shadowTex: shadowTex, targets: tg, drawSymbols: sim.symbolsActive, plan: plan)
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = out
        encodeFinalPass(cb, rpd, targets: tg, width: w, height: h, clock: sim.clockTime, plan: plan)
        if out.storageMode == .managed, let blit = cb.makeBlitCommandEncoder() {
            blit.synchronize(resource: out)
            blit.endEncoding()
        }
        var hdrBuffer: MTLBuffer?
        if debugHDRReadback != nil, let buf = device.makeBuffer(length: w * h * 8, options: .storageModeShared), let blit = cb.makeBlitCommandEncoder() {
            blit.copy(from: tg.color, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1),
                      to: buf, destinationOffset: 0, destinationBytesPerRow: w * 8, destinationBytesPerImage: w * h * 8)
            blit.endEncoding()
            hdrBuffer = buf
        }
        cb.commit()
        cb.waitUntilCompleted()
        if let buf = hdrBuffer, let hook = debugHDRReadback {
            let p = buf.contents().bindMemory(to: Float16.self, capacity: w * h * 4)
            hook(Array(UnsafeBufferPointer(start: p, count: w * h * 4)), w, h)
        }
        mutateStats { $0.commandBuffersCommitted += 1; $0.offscreenFrames += 1 }
        guard cb.status == .completed else { return nil }
        return BubbleRenderer.cgImage(from: out)
    }

    /// BGRA8-Textur (vormultipliziert) -> CGImage in sRGB.
    static func cgImage(from texture: MTLTexture) -> CGImage? {
        let w = texture.width, h = texture.height, rowBytes = w * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * h)
        texture.getBytes(&bytes, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Wartet, bis alle bisher eingereichten Frames (inkl. PNG-Ausgaben) fertig sind. Nur für den Grafiktest.
    func flushCaptures() {
        captureQueue.sync {}
    }

    // MARK: PNG-Ausgabe (Diagnose)

    /// Schreibt den Frame (BGRA, vormultipliziertes Alpha) als PNG und daneben eine Fassung auf neutralem Grau.
    private static func writePNG(texture: MTLTexture, to url: URL) -> Bool {
        let w = texture.width, h = texture.height, rowBytes = w * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * h)
        texture.getBytes(&bytes, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: cs,
                                  bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return false }
        func save(_ img: CGImage, _ dst: URL) -> Bool {
            guard let dest = CGImageDestinationCreateWithURL(dst as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
            CGImageDestinationAddImage(dest, img, nil)
            return CGImageDestinationFinalize(dest)
        }
        var ok = save(image, url)
        // Zweite Fassung: auf Grau komponiert, damit die Transparenzkante ohne Bildbetrachter-Hintergrund beurteilbar ist.
        if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.setFillColor(CGColor(srgbRed: 0.42, green: 0.44, blue: 0.47, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            if let composed = ctx.makeImage() {
                let grey = url.deletingPathExtension().appendingPathExtension("grau.png")
                ok = save(composed, grey) && ok
            }
        }
        return ok
    }
}

// MARK: - LAB Optik: Lichtquelle, Götterspeise, Durchklick

/// LAB: Verstellbare Lichtquelle. `.standard` rechnet im Shader mit den bisherigen Literalen (bitgleich zu a3bdfb6).
enum LightMode: String, CaseIterable {
    case standard = "standard", autoEdge = "auto-kante", obenRechts = "oben-rechts", untenLinks = "unten-links"
    case unten = "unten", untenRechts = "unten-rechts"

    static let key = "lightMode"

    var label: String {
        switch self {
        case .standard: return L10n.t("Standard (oben links)")
        case .autoEdge: return L10n.t("Passend zur Position")
        case .obenRechts: return L10n.t("Oben rechts")
        case .untenLinks: return L10n.t("Unten links")
        case .unten: return L10n.t("Unten")
        case .untenRechts: return L10n.t("Unten rechts")
        }
    }

    /// Lichtrichtung (x, y im aufrechten Bildraum) für eine Position; nil = Standard (oben links, Literalpfad).
    func direction(for position: OverlayPosition) -> (x: Double, y: Double)? {
        switch self {
        case .standard: return nil
        case .obenRechts: return (0.320, 0.580)
        case .untenLinks: return (-0.320, -0.580)
        case .unten: return (0, -0.662)
        case .untenRechts: return (0.320, -0.580)
        case .autoEdge:
            switch position {
            case .untenRechts: return (0.320, -0.580)
            case .untenMitte: return (0, -0.662)
            case .untenLinks: return (-0.320, -0.580)
            case .rechtsMitte: return (0.580, 0.320)
            case .linksMitte: return (-0.580, 0.320)
            case .obenRechts: return (0.320, 0.580)
            case .obenMitte, .obenLinks: return nil
            }
        }
    }

    static func parse(_ raw: String?) -> LightMode? { raw.flatMap { LightMode(rawValue: $0) } }
}

/// LAB: Licht-Rig als Uniforms (`BodyUniforms.light[5]`, 20 Floats). Jede Lampe ist eine Drehung des bisherigen Rigs um die
/// Blickachse (gleiche Erhebung, z = 0,7495). LD (Schattenkarte, Rahmen-/Notch-Schatten, Formschattierung) dreht voll in die
/// gewünschte Richtung. Freundliches Kopf-Licht L3: Klarlack, Satin-Glanz und Rim-Licht bleiben oben-vorn auf der Seite der
/// Lampe: bei Licht von unten (LD.y < 0) an der Waagrechten gespiegelt, und nie schräger als heute (±28,9° neben der
/// Senkrechten, gemessen: bei Seitenlicht sonst bis 12 % dunklerer Kopf ohne Nassglanz). Das Himmelslicht folgt nur zu 30 %.
enum LightRig {
    static let ld = (x: -0.3197922, y: 0.5796234, z: 0.7495130)
    static let coat = (x: -0.2182179, y: 0.7201190, z: 0.6581805)
    static let rim = (x: -0.35, y: 0.94)
    static let floatCount = 20
    static let domeMix = 0.30

    /// Standardwerte (Literalpfad, Kennung light[3].w = 0). Die Werte entsprechen exakt den bisherigen Konstanten.
    static let standard: [Float] = {
        let s = (x: Float(ld.x) / Float(ld.z), y: Float(ld.y) / Float(ld.z))
        return [Float(ld.x), Float(ld.y), Float(ld.z), 0,
                Float(coat.x), Float(coat.y), Float(coat.z), 0,
                Float(rim.x), Float(rim.y), 0, 1,
                0, s.x, s.y, 0,
                Float(ld.x), Float(ld.y), Float(ld.z), 0]
    }()

    private static func rotate(_ v: (x: Double, y: Double), _ a: Double) -> (x: Double, y: Double) {
        (v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a))
    }

    /// Rig für eine Lichtrichtung (xy, wird auf die Standard-Erhebung gelegt); nil = Standard.
    static func uniforms(direction d: (x: Double, y: Double)?) -> [Float] {
        guard let d = d, d.x.isFinite, d.y.isFinite, hypot(d.x, d.y) > 1e-6 else { return standard }
        let base = atan2(ld.y, ld.x)
        let a = atan2(d.y, d.x) - base
        let l = rotate((ld.x, ld.y), a)
        let up = rotate((0, 1), a)
        // L3: Glanz-Rig an die Waagrechte gespiegelt (oben) und auf die heutige Schräge begrenzt (oben-vorn, Seite der Lampe).
        let tilt = base - .pi / 2
        let gl = .pi / 2 + min(max(atan2(abs(d.y), d.x) - .pi / 2, -tilt), tilt) - base
        let c = rotate((coat.x, coat.y), gl)
        let r = rotate((rim.x, rim.y), gl)
        let s = rotate((ld.x, ld.y), gl)
        let slope = (x: Float(l.x) / Float(ld.z), y: Float(l.y) / Float(ld.z))
        return [Float(l.x), Float(l.y), Float(ld.z), 0,
                Float(c.x), Float(c.y), Float(coat.z), 0,
                Float(r.x), Float(r.y), Float(up.x), Float(up.y),
                Float(domeMix), slope.x, slope.y, 1,
                Float(s.x), Float(s.y), Float(ld.z), 0]
    }
}

/// LAB: Einstellung Lichtquelle (UserDefaults-Key `lightMode`, Standard `.standard`). Gesperrte Instanzen speichern nie.
struct LightModeSetting {
    let defaults: UserDefaults
    let restricted: Bool
    var stored: LightMode { restricted ? .standard : (LightMode.parse(defaults.string(forKey: LightMode.key)) ?? .standard) }
    @discardableResult
    func set(_ m: LightMode) -> Bool {
        guard !restricted else { return false }
        defaults.set(m.rawValue, forKey: LightMode.key)
        return true
    }
}

/// LAB: Götterspeise-Effekt an/aus (Key `jellyGlassEnabled`, Standard aus). Gesperrte Instanzen lesen und speichern nie.
struct JellyGlassSetting {
    static let key = "jellyGlassEnabled"
    let defaults: UserDefaults
    let restricted: Bool
    var isEnabled: Bool { restricted ? false : (defaults.object(forKey: JellyGlassSetting.key) as? Bool ?? false) }
    @discardableResult
    func set(_ on: Bool) -> Bool {
        guard !restricted else { return false }
        defaults.set(on, forKey: JellyGlassSetting.key)
        return true
    }
}

/// LAB: Gel-Dichte der Götterspeise (Key `jellyStrength`, 0…1, Standard 0,79). Ungültige Werte -> Standard.
struct JellyStrengthSetting {
    static let key = "jellyStrength"
    static let standard = 0.79
    let defaults: UserDefaults
    let restricted: Bool
    var value: Double {
        guard !restricted, let v = (defaults.object(forKey: JellyStrengthSetting.key) as? NSNumber)?.doubleValue, v.isFinite else {
            return JellyStrengthSetting.standard
        }
        return min(1, max(0, v))
    }
    @discardableResult
    func set(_ v: Double) -> Bool {
        guard !restricted, v.isFinite else { return false }
        defaults.set(min(1, max(0, v)), forKey: JellyStrengthSetting.key)
        return true
    }
}

/// LAB: Durchklick-Modus (Key `clickThrough`, Standard aus). Gesperrte Instanzen lesen und speichern nie.
struct ClickThroughSetting {
    static let key = "clickThrough"
    let defaults: UserDefaults
    let restricted: Bool
    var isEnabled: Bool { restricted ? false : (defaults.object(forKey: ClickThroughSetting.key) as? Bool ?? false) }
    @discardableResult
    func set(_ on: Bool) -> Bool {
        guard !restricted else { return false }
        defaults.set(on, forKey: ClickThroughSetting.key)
        return true
    }
}

struct HoverPeekSetting {
    static let key = "clickThroughHoverPeek"
    let defaults: UserDefaults
    let restricted: Bool
    var isEnabled: Bool { restricted ? false : (defaults.object(forKey: HoverPeekSetting.key) as? Bool ?? false) }
    @discardableResult
    func set(_ on: Bool) -> Bool {
        guard !restricted else { return false }
        defaults.set(on, forKey: HoverPeekSetting.key)
        return true
    }
}

struct BezelShadowConfig: Equatable {
    let strength: Double, softness: Double, depth: Double
    static let strengthRange = 0.0...1.5, softnessRange = 0.06...0.50, depthRange = 0.40...1.80
    static let standard = BezelShadowConfig()
    static let legacyVariantB = BezelShadowConfig(strength: 1.0, softness: 0.21, depth: 1.02)
    var isStandard: Bool { self == Self.standard }

    init(strength: Double = 0.75, softness: Double = 0.46, depth: Double = 1.25) {
        func clamp(_ v: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            v.isFinite ? min(range.upperBound, max(range.lowerBound, v)) : fallback
        }
        self.strength = clamp(strength, Self.strengthRange, 0.75)
        self.softness = clamp(softness, Self.softnessRange, 0.46)
        self.depth = clamp(depth, Self.depthRange, 1.25)
    }
}

struct BezelShadowSetting {
    let defaults: UserDefaults
    let restricted: Bool

    var value: BezelShadowConfig {
        guard !restricted else { return .standard }
        func read(_ key: String, _ fallback: Double) -> Double {
            (defaults.object(forKey: key) as? NSNumber)?.doubleValue ?? fallback
        }
        let base = BezelShadowConfig.standard
        return BezelShadowConfig(strength: read("bezelShadowStrength", base.strength),
                                 softness: read("bezelShadowSoftness", base.softness),
                                 depth: read("bezelShadowDepth", base.depth))
    }
    @discardableResult func set(_ v: BezelShadowConfig) -> Bool {
        guard !restricted else { return false }
        defaults.set(v.strength, forKey: "bezelShadowStrength")
        defaults.set(v.softness, forKey: "bezelShadowSoftness")
        defaults.set(v.depth, forKey: "bezelShadowDepth")
        return true
    }
}

/// LAB: Optik-Zustand eines Renderers. Ab Werk = bisheriges Verhalten (Standardlicht, klassisches Gel, kein Durchblick).
struct RenderOptics: Equatable {
    var lightMode: LightMode = .standard
    var jellyEnabled = false
    var jellyStrength = JellyStrengthSetting.standard
    var bezelShadow = BezelShadowConfig.standard
    /// Hover-Durchblick 0…1 (nur Durchklick-Modus, Zeiger über der Figur ohne ⌥).
    var hoverPeek = 0.0
    static let standard = RenderOptics()
}

/// LAB: Hintergrund hinter dem Panel für die Götterspeise-Lichtbrechung (mipmapped, sRGB). `uvOrigin`/`uvSize`: Lage der
/// Textur relativ zum Panel (0…1; volle Deckung = (0, 0) / (1, 1)).
struct RenderBackdrop {
    /// Explizites Hardware-sRGB für Vorschau und optische Vergleiche.
    static func fromImage(_ image: CGImage, queue: MTLCommandQueue) -> RenderBackdrop? {
        let w = image.width, h = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: w, height: h, mipmapped: true)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = queue.device.makeTexture(descriptor: descriptor),
              let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: context.bytesPerRow)
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { return nil }
        return RenderBackdrop(texture: texture)
    }

    let texture: MTLTexture
    var uvOrigin = (x: 0.0, y: 0.0)
    var uvSize = (w: 1.0, h: 1.0)
    /// Ring-Slot der Bildschirmaufnahme (nil = feste Textur, z. B. Vorschau-Motiv: wird nie überschrieben).
    var lease: BackdropLease? = nil
}

/// Freie 3D-Stile: Ressourcen-Halter des Renderers (Umsetzung in FreeBubbleRenderer.swift).
protocol FreePathResourceHolder: AnyObject {
    /// Gibt die größenabhängigen Render-Ziele frei (Pipelines bleiben).
    func releaseTargets()
}

/// LAB Götterspeise: Belegung eines Ring-Slots (nur unter dem Hintergrund-Lock des Renderers verändert).
final class BackdropLease {
    let slot: Int
    fileprivate(set) var reads = 0       // offene Render-Command-Buffer, die den Slot lesen
    fileprivate(set) var writing = false // Aufnahme kopiert gerade in den Slot
    init(slot: Int) { self.slot = slot }
}
