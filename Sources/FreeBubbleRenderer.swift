import Foundation
import Metal
import MetalKit
import CoreGraphics

// Freie 3D-Stile (Etappe 1): Metal-Pfad des BubbleRenderer.
//   1. Szene (free_scene_fs, RGBA16F, vormultipliziert; nur innerhalb der projizierten Grenzkugel gezeichnet)
//   2. Bloom-Pyramide (5 Stufen hinab, 4 hinauf; nur Neon-Gel und Lichtbrechung)
//   3. Abschluss (free_final_fs: ACES + Gamma bzw. Anzeigewerte) in das Drawable bzw. eine Offscreen-Textur
// Eigene Kompilationseinheit (SUPERBUBBLE_EMPTY_PASS + SUPERBUBBLE_FREE_PASS), erst beim ersten freien Stil auf einer eigenen
// Queue übersetzt; der Renderpfad wartet nie darauf (bis dahin transparente Frames). Render-Ziele entstehen erst beim ersten
// freien Frame. `.classic` berührt nichts davon: dessen Pipelines, Ziele und Uniforms bleiben unverändert.
// Liegt bewusst in einer eigenen Datei: mehrere Prüfwerkzeuge übersetzen BubbleRenderer.swift mit fester Dateiliste.

final class FreeBubbleRenderPath: FreePathResourceHolder {
    struct Pipelines {
        let scene: MTLRenderPipelineState, down: MTLRenderPipelineState, up: MTLRenderPipelineState, final: MTLRenderPipelineState
        /// Größe von `FreeBubbleUniforms` laut Metal-Reflexion (Abgleich mit MemoryLayout in Prüfläufen).
        let reflectedUniformBytes: Int?
        /// Flache 2D-Stile: je Stil ein einziger Pass, direkt ins Ziel.
        let flat: [FigureStyle: MTLRenderPipelineState]
        let reflectedFlatUniformBytes: Int?
    }
    enum State { case idle, compiling, ready(Pipelines), failed(String) }
    struct Targets {
        let width: Int, height: Int
        let scene: MTLTexture
        let down: [MTLTexture], up: [MTLTexture]
    }
    struct Stats {
        var frames = 0, offscreenFrames = 0, clearFrames = 0, notReadyFrames = 0, idleFrames = 0
        /// Synchrone Offscreen-Frames auf dem Hauptthread (Fenstertest/Prüfläufe). Die laufende App-Oberfläche hält 0.
        var offscreenFramesOnMain = 0
        var targetAllocations = 0, targetReleases = 0
        var compileMs = 0.0, lastGPUms = 0.0, maxGPUms = 0.0
        var lastError: String?
    }

    static let bloomLevels = 5
    let queue = DispatchQueue(label: "com.m01n.superbubble.freie-stile", qos: .userInitiated)
    private let lock = NSLock()
    private var state = State.idle
    private var waiters: [() -> Void] = []
    private var targets: Targets?
    private var _stats = Stats()
    let dummyBackdrop: MTLTexture?

    init(device: MTLDevice) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        let t = device.makeTexture(descriptor: d)
        var px: [UInt8] = [0, 0, 0, 255]
        t?.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
        t?.label = "Hintergrund (Platzhalter, freie Stile)"
        dummyBackdrop = t
    }

    var stats: Stats { lock.lock(); defer { lock.unlock() }; return _stats }
    func mutate(_ body: (inout Stats) -> Void) { lock.lock(); body(&_stats); lock.unlock() }
    var hasTargets: Bool { lock.lock(); defer { lock.unlock() }; return targets != nil }

    var readyPipelines: Pipelines? {
        lock.lock(); defer { lock.unlock() }
        if case .ready(let p) = state { return p }
        return nil
    }
    var failed: Bool {
        lock.lock(); defer { lock.unlock() }
        if case .failed = state { return true }
        return false
    }

    func releaseTargets() {
        lock.lock()
        if targets != nil { targets = nil; _stats.targetReleases += 1 }
        lock.unlock()
    }

    /// Startet das Übersetzen einmalig im Hintergrund; `then` läuft auf dem Hauptthread, sobald fertig (oder gescheitert).
    func prepare(device: MTLDevice, source: String, then: (() -> Void)?) {
        lock.lock()
        switch state {
        case .ready, .failed:
            lock.unlock()
            if let then { DispatchQueue.main.async(execute: then) }
            return
        case .compiling:
            if let then { waiters.append(then) }
            lock.unlock()
            return
        case .idle:
            state = .compiling
            if let then { waiters.append(then) }
            lock.unlock()
        }
        queue.async { [weak self] in
            guard let self else { return }
            let t0 = CFAbsoluteTimeGetCurrent()
            let result = FreeBubbleRenderPath.build(device: device, source: source)
            self.lock.lock()
            switch result {
            case .success(let p): self.state = .ready(p)
            case .failure(let e): self.state = .failed("\(e)"); self._stats.lastError = "\(e)"
            }
            self._stats.compileMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let w = self.waiters
            self.waiters = []
            self.lock.unlock()
            if case .failure(let e) = result { NSLog("Superbubble: Shader der freien Stile nicht verfügbar: \(e)") }
            DispatchQueue.main.async { w.forEach { $0() } }
        }
    }

    private static func build(device: MTLDevice, source: String) -> Result<Pipelines, Error> {
        do {
            let options = MTLCompileOptions()
            options.preprocessorMacros = ["SUPERBUBBLE_EMPTY_PASS": NSNumber(value: 1), "SUPERBUBBLE_FREE_PASS": NSNumber(value: 1)]
            let lib = try device.makeLibrary(source: source, options: options)
            func fn(_ n: String) throws -> MTLFunction {
                guard let f = lib.makeFunction(name: n) else { throw RendererError.shaderCompile(L10n.f("Funktion %@ fehlt", n)) }
                return f
            }
            // Flache Stile: eigene Einheit, damit die 3D-Shader Zeichen für Zeichen dieselbe Übersetzung behalten
            let flatOptions = MTLCompileOptions()
            flatOptions.preprocessorMacros = ["SUPERBUBBLE_EMPTY_PASS": NSNumber(value: 1), "SUPERBUBBLE_FLAT_PASS": NSNumber(value: 1)]
            let flatLib = try device.makeLibrary(source: source, options: flatOptions)
            func flatFn(_ n: String) throws -> MTLFunction {
                guard let f = flatLib.makeFunction(name: n) else { throw RendererError.shaderCompile(L10n.f("Funktion %@ fehlt", n)) }
                return f
            }
            let vs = try fn("free_quad_vs"), flatVS = try flatFn("flat_quad_vs")
            func pipe(_ fs: String, _ format: MTLPixelFormat, reflect: Bool = false, flat: Bool = false) throws -> (MTLRenderPipelineState, Int?) {
                let d = MTLRenderPipelineDescriptor()
                d.label = fs
                d.vertexFunction = flat ? flatVS : vs
                d.fragmentFunction = flat ? try flatFn(fs) : try fn(fs)
                d.colorAttachments[0].pixelFormat = format
                if reflect {
                    let (state, refl) = try device.makeRenderPipelineState(descriptor: d, options: [.bindingInfo, .bufferTypeInfo])
                    let size = refl?.fragmentBindings.compactMap { $0 as? MTLBufferBinding }.first { $0.index == 0 }?.bufferDataSize
                    return (state, size)
                }
                return (try device.makeRenderPipelineState(descriptor: d), nil)
            }
            let (scene, bytes) = try pipe("free_scene_fs", .rgba16Float, reflect: true)
            let (down, _) = try pipe("free_bloom_down_fs", .rgba16Float)
            let (up, _) = try pipe("free_bloom_up_fs", .rgba16Float)
            let (final, _) = try pipe("free_final_fs", BubbleRenderer.drawableFormat)
            var flat: [FigureStyle: MTLRenderPipelineState] = [:], flatBytes: Int?
            for style in FigureStyle.flatStyles {
                let (state, size) = try pipe("flat_\(style.rawValue)_fs", BubbleRenderer.drawableFormat, reflect: true, flat: true)
                flat[style] = state
                flatBytes = size
            }
            return .success(Pipelines(scene: scene, down: down, up: up, final: final, reflectedUniformBytes: bytes,
                                      flat: flat, reflectedFlatUniformBytes: flatBytes))
        } catch {
            return .failure(error)
        }
    }

    /// Ziele für genau diese Größe (bei laufender Ansicht behalten, Offscreen: temporär).
    func ensureTargets(device: MTLDevice, width: Int, height: Int, keep: Bool) -> Targets? {
        lock.lock()
        if keep, let t = targets, t.width == width, t.height == height { lock.unlock(); return t }
        lock.unlock()
        func tex(_ w: Int, _ h: Int, _ label: String) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(1, w), height: max(1, h), mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            let t = device.makeTexture(descriptor: d)
            t?.label = label
            return t
        }
        guard let scene = tex(width, height, "Freie Stile: Szene (HDR)") else { return nil }
        var down: [MTLTexture] = [], up: [MTLTexture] = []
        var w = width, h = height
        for i in 0..<Self.bloomLevels {
            w = max(1, w / 2); h = max(1, h / 2)
            guard let d = tex(w, h, "Freie Stile: Bloom ↓\(i)") else { return nil }
            down.append(d)
            if i < Self.bloomLevels - 1 {
                guard let u = tex(w, h, "Freie Stile: Bloom ↑\(i)") else { return nil }
                up.append(u)
            }
        }
        let t = Targets(width: width, height: height, scene: scene, down: down, up: up)
        lock.lock()
        if keep { targets = t }
        _stats.targetAllocations += 1
        lock.unlock()
        return t
    }
}

extension BubbleRenderer {
    /// Ressourcen der freien Stile (beim ersten Zugriff angelegt, ohne Pipelines oder Ziele). Nur Hauptthread.
    var freeRenderPath: FreeBubbleRenderPath {
        if let p = freePath as? FreeBubbleRenderPath { return p }
        let p = FreeBubbleRenderPath(device: device)
        freePath = p
        return p
    }

    /// Shader der freien Stile fertig übersetzt (nicht blockierend).
    var freeStylesReady: Bool { (freePath as? FreeBubbleRenderPath)?.readyPipelines != nil }
    /// Übersetzen der freien Stile endgültig gescheitert (nicht blockierend; dann gibt es nie freie Bilder).
    var freeStylesFailed: Bool { (freePath as? FreeBubbleRenderPath)?.failed == true }

    /// Übersetzt die Shader der freien Stile im Hintergrund (einmalig), z. B. sobald ein freier Stil gewählt wird.
    func prepareFreeStyles(then: (() -> Void)? = nil) {
        freeRenderPath.prepare(device: device, source: shaderSource, then: then)
    }

    /// Nur Vorschau/Prüfläufe: startet das Übersetzen und wartet darauf. true = Pipelines bereit.
    @discardableResult
    func waitForFreeStyles() -> Bool {
        let path = freeRenderPath
        path.prepare(device: device, source: shaderSource, then: nil)
        path.queue.sync {}
        return path.readyPipelines != nil
    }

    /// Ein Frame eines freien Stils in die MTKView (Panel zentriert auf die Figur). Nicht blockierend: solange die Shader
    /// übersetzt werden, ein transparenter Frame. `sim.isIdle` (Zero-Idle): transparenter Frame und Ziele freigeben; der
    /// Aufrufer stoppt danach seinen Takt.
    /// `backdrop`: nur `.refraction` liest ihn (z. B. `acquireBackdropForFrame()`); ein Lesezugriff (Lease) wird nach dem
    /// GPU-Ende dieses Frames freigegeben.
    /// `panelPoints`: Kantenlänge des dargestellten Panels in echten Bildschirm-Punkten, wenn die Ansicht verkleinert ist
    /// (Monitor-Vorschau der Einstellungen). nil = die Ansicht IST das Panel (Overlay).
    func renderFreeBubble(in view: MTKView, sim: FreeBubbleSim, style: FigureStyle, colorIndex: Int, customColor: CustomBubbleColor?,
                          size: FigureSize, backdrop: RenderBackdrop?, panelPoints: Double? = nil) {
        let path = freeRenderPath
        let ds = view.drawableSize
        let w = max(2, Int(ds.width)), h = max(2, Int(ds.height))
        let pointWidth = panelPoints ?? Double(view.bounds.width)
        let pixelScale = pointWidth > 0 ? Double(w) / pointWidth : 2
        let pipes = path.readyPipelines
        if pipes == nil && !path.failed { prepareFreeStyles() }
        let drawable = style.isFreeFloating && style == sim.style && !sim.isIdle ? pipes : nil
        // Lease-Besitz: bis zur Übergabe an den Completion-Handler des Command-Buffers gibt dieser Aufruf sie selbst frei
        // (jeder frühe Ausstieg). Danach gibt der Handler sie nach dem GPU-Ende frei, auch bei transparentem Frame oder GPU-Fehler.
        var leasePendingRelease = backdrop?.lease != nil
        defer { if leasePendingRelease { releaseLease(backdrop) } }
        guard let rpd = view.currentRenderPassDescriptor, let target = view.currentDrawable, let cb = queue.makeCommandBuffer() else { return }
        if let p = drawable, let flat = p.flat[style] {
            sim.size = size
            encodeFlat(cb, pipeline: flat, sim: sim, width: w, height: h, pixelScale: pixelScale, output: rpd)
            path.mutate { $0.frames += 1 }
        } else if let p = drawable, let tg = path.ensureTargets(device: device, width: w, height: h, keep: true) {
            sim.size = size
            let bd = style.usesBackdropCapture ? backdrop : nil
            encodeFree(cb, pipelines: p, path: path, targets: tg, sim: sim, colorIndex: colorIndex, customColor: customColor,
                       pixelScale: pixelScale, backdrop: bd, output: rpd)
            path.mutate { $0.frames += 1 }
        } else {
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            rpd.colorAttachments[0].storeAction = .store
            cb.makeRenderCommandEncoder(descriptor: rpd)?.endEncoding()
            path.mutate {
                $0.clearFrames += 1
                if sim.isIdle { $0.idleFrames += 1 } else if pipes == nil { $0.notReadyFrames += 1 }
            }
            if sim.isIdle { path.releaseTargets() }
        }
        if let lease = backdrop?.lease {
            cb.addCompletedHandler { [weak self] _ in self?.releaseBackdropRead(lease) }
            leasePendingRelease = false   // ab hier gehört die Lease dem Command-Buffer (Commit folgt unbedingt)
        }
        cb.addCompletedHandler { [weak path] buf in
            let gpu = (buf.gpuEndTime - buf.gpuStartTime) * 1000
            path?.mutate { $0.lastGPUms = gpu; $0.maxGPUms = max($0.maxGPUms, gpu) }
        }
        cb.present(target)
        cb.commit()
    }

    private func releaseLease(_ backdrop: RenderBackdrop?) {
        if let lease = backdrop?.lease { releaseBackdropRead(lease) }
    }

    /// Synchroner Offscreen-Frame (Belegbögen, Fenstertest, Stil-Kacheln auf ihrer Hintergrund-Queue): quadratisches Panel
    /// `FreeBubbleSim.panelSide(for: size)` mal `pixelScale` (Retina 2), Figur mittig. CGImage in sRGB, vormultipliziert,
    /// transparenter Grund. Wartet auf das Übersetzen und das GPU-Ende: in der App nie auf dem Hauptthread aufrufen (die
    /// Einstellungen rendern ihre Kacheln auf `FigurePreviewEngine`s eigener Queue; Zähler `offscreenFramesOnMain`).
    /// Darf von einer Hintergrund-Queue laufen, sobald `freeRenderPath` (Hauptthread) existiert: Pipelines/Ziele unter Lock,
    /// Command-Queue threadsicher, Simulation und Ausgabe lokal. `hdrReadback`: nur Prüfläufe (Szene RGBA16F, Zeilen von oben).
    /// Eine übergebene Lease wird auf JEDEM Weg genau einmal freigegeben: früher Ausstieg sofort, sonst nach dem GPU-Ende.
    func renderFreeOffscreen(sim: FreeBubbleSim, style: FigureStyle, colorIndex: Int, customColor: CustomBubbleColor?,
                             size: FigureSize, backdrop: RenderBackdrop?, pixelScale: Double = 2,
                             hdrReadback: ((_ rgba: [Float16], _ width: Int, _ height: Int) -> Void)? = nil) -> CGImage? {
        var leasePendingRelease = backdrop?.lease != nil
        defer { if leasePendingRelease { releaseLease(backdrop) } }
        guard style.isFreeFloating, style == sim.style, waitForFreeStyles(), let p = freeRenderPath.readyPipelines else { return nil }
        let path = freeRenderPath
        if Thread.isMainThread { path.mutate { $0.offscreenFramesOnMain += 1 } }
        let side = max(2, Int((FreeBubbleSim.panelSide(for: size) * pixelScale).rounded()))
        let flat = p.flat[style]
        let targets = flat == nil ? path.ensureTargets(device: device, width: side, height: side, keep: false) : nil
        guard flat != nil || targets != nil, let cb = queue.makeCommandBuffer() else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: BubbleRenderer.drawableFormat, width: side, height: side, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let out = device.makeTexture(descriptor: d) else { return nil }
        out.label = "Freie Stile: Offscreen"
        sim.size = size
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = out
        if let flat {
            encodeFlat(cb, pipeline: flat, sim: sim, width: side, height: side, pixelScale: pixelScale, output: rpd)
        } else if let tg = targets {
            encodeFree(cb, pipelines: p, path: path, targets: tg, sim: sim, colorIndex: colorIndex, customColor: customColor,
                       pixelScale: pixelScale, backdrop: style.usesBackdropCapture ? backdrop : nil, output: rpd)
        }
        if out.storageMode == .managed, let blit = cb.makeBlitCommandEncoder() { blit.synchronize(resource: out); blit.endEncoding() }
        var hdr: MTLBuffer?
        if hdrReadback != nil, let tg = targets, let buf = device.makeBuffer(length: side * side * 8, options: .storageModeShared), let blit = cb.makeBlitCommandEncoder() {
            blit.copy(from: tg.scene, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: side, height: side, depth: 1), to: buf, destinationOffset: 0,
                      destinationBytesPerRow: side * 8, destinationBytesPerImage: side * side * 8)
            blit.endEncoding()
            hdr = buf
        }
        if let lease = backdrop?.lease {
            cb.addCompletedHandler { [weak self] _ in self?.releaseBackdropRead(lease) }
            leasePendingRelease = false   // ab hier gibt der Completion-Handler frei (Commit folgt unbedingt)
        }
        cb.commit()
        cb.waitUntilCompleted()
        path.mutate { $0.offscreenFrames += 1 }
        if let buf = hdr, let hook = hdrReadback {
            let ptr = buf.contents().bindMemory(to: Float16.self, capacity: side * side * 4)
            hook(Array(UnsafeBufferPointer(start: ptr, count: side * side * 4)), side, side)
        }
        guard cb.status == .completed else { return nil }
        let gpu = (cb.gpuEndTime - cb.gpuStartTime) * 1000
        path.mutate { $0.lastGPUms = gpu; $0.maxGPUms = max($0.maxGPUms, gpu) }
        return BubbleRenderer.cgImage(from: out)
    }

    /// Flacher Stil: ein Pass direkt ins Ziel (Anzeigewerte, vormultipliziert), keine Zwischenziele, kein Bloom.
    private func encodeFlat(_ cb: MTLCommandBuffer, pipeline: MTLRenderPipelineState, sim: FreeBubbleSim, width: Int, height: Int,
                            pixelScale: Double, output: MTLRenderPassDescriptor) {
        output.colorAttachments[0].loadAction = .clear
        output.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        output.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: output) else { return }
        enc.label = "Flacher Stil"
        let center = (x: Double(width) / 2, y: Double(height) / 2)
        var u = sim.flatUniforms(pixelScale: pixelScale, center: center)
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<FlatUniforms>.size, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encodeFreeMicWarning(enc, sim: sim, center: center, pixelScale: pixelScale)
        enc.endEncoding()
    }

    /// Mikrofon-Warnung: Figur ausgrauen + rotes Kreuz im selben Encoder (ohne Warnung nichts davon).
    private func encodeFreeMicWarning(_ enc: MTLRenderCommandEncoder, sim: FreeBubbleSim, center: (x: Double, y: Double), pixelScale: Double) {
        let warnAlpha = sim.micWarningCrossAlpha
        guard warnAlpha > 0.001 else { return }
        let g = sim.warnCrossGeometry(center: center, pixelScale: pixelScale)
        encodeMicWarning(enc, WarnCross(center: SIMD2(Float(g.x), Float(g.y)), half: Float(g.half), angle: 0, alpha: Float(warnAlpha),
                                        stroke: Float(FreeBubbleSim.warnCrossStroke), pixelScale: Float(pixelScale),
                                        gray: Float(warnAlpha)))
    }

    private func encodeFree(_ cb: MTLCommandBuffer, pipelines p: FreeBubbleRenderPath.Pipelines, path: FreeBubbleRenderPath,
                            targets tg: FreeBubbleRenderPath.Targets, sim: FreeBubbleSim, colorIndex: Int, customColor: CustomBubbleColor?,
                            pixelScale: Double, backdrop: RenderBackdrop?, output: MTLRenderPassDescriptor) {
        let w = tg.width, h = tg.height
        var u = sim.uniforms(colorIndex: colorIndex, customColor: customColor, pixelScale: pixelScale,
                             center: (Double(w) / 2, Double(h) / 2), targetSize: (Double(w), Double(h)), backdrop: backdrop)
        // 1. Szene: nur das Rechteck um die projizierte Grenzkugel (Rest bleibt per Clear exakt 0)
        let sp = MTLRenderPassDescriptor()
        sp.colorAttachments[0].texture = tg.scene
        sp.colorAttachments[0].loadAction = .clear
        sp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        sp.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: sp) {
            enc.label = "Freie Stile: Szene"
            let R = Double(u.shape.w), z = FreeBubbleSim.camZ
            if R > 0 && R < z * 0.9 {
                let rad = R * z / (z * z - R * R).squareRoot() * Double(u.view.z) + 3
                let cx = Double(u.view.x), cy = Double(u.view.y)
                let x0 = max(0, Int(floor(cx - rad))), y0 = max(0, Int(floor(cy - rad)))
                let x1 = min(w, Int(ceil(cx + rad))), y1 = min(h, Int(ceil(cy + rad)))
                if x1 > x0 && y1 > y0 {
                    enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
                    enc.setRenderPipelineState(p.scene)
                    enc.setFragmentBytes(&u, length: MemoryLayout<FreeBubbleUniforms>.size, index: 0)
                    enc.setFragmentTexture(backdrop?.texture ?? path.dummyBackdrop, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                }
            }
            enc.endEncoding()
        }
        // 2. Bloom (HDR-Stile)
        let bloom = sim.usesBloom
        if bloom {
            func pass(_ dst: MTLTexture, _ pipeline: MTLRenderPipelineState, _ label: String, _ body: (MTLRenderCommandEncoder) -> Void) {
                let d = MTLRenderPassDescriptor()
                d.colorAttachments[0].texture = dst
                d.colorAttachments[0].loadAction = .dontCare
                d.colorAttachments[0].storeAction = .store
                guard let enc = cb.makeRenderCommandEncoder(descriptor: d) else { return }
                enc.label = label
                enc.setRenderPipelineState(pipeline)
                body(enc)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            var src: MTLTexture = tg.scene
            for (i, dst) in tg.down.enumerated() {
                var b = [Float(1) / Float(src.width), Float(1) / Float(src.height), Float(dst.width), Float(dst.height), 1.1, i == 0 ? 1 : 0, 0, 0]
                let s = src
                pass(dst, p.down, "Freie Stile: Bloom ↓\(i)") { enc in
                    enc.setFragmentBytes(&b, length: b.count * 4, index: 0)
                    enc.setFragmentTexture(s, index: 0)
                }
                src = dst
            }
            var low: MTLTexture = tg.down[tg.down.count - 1]
            for i in stride(from: tg.up.count - 1, through: 0, by: -1) {
                let dst = tg.up[i], l = low, cur = tg.down[i]
                var b = [Float(1) / Float(l.width), Float(1) / Float(l.height), Float(dst.width), Float(dst.height), 0, 0, 0, 0]
                pass(dst, p.up, "Freie Stile: Bloom ↑\(i)") { enc in
                    enc.setFragmentBytes(&b, length: b.count * 4, index: 0)
                    enc.setFragmentTexture(l, index: 0)
                    enc.setFragmentTexture(cur, index: 1)
                }
                low = dst
            }
        }
        // 3. Abschluss
        output.colorAttachments[0].loadAction = .clear
        output.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        output.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: output) else { return }
        enc.label = "Freie Stile: Abschluss"
        var f = FreeFinalUniforms(size: FreeVec4(Float(w), Float(h), 0, 0), params: sim.finalParams)
        enc.setRenderPipelineState(p.final)
        enc.setFragmentBytes(&f, length: MemoryLayout<FreeFinalUniforms>.size, index: 0)
        enc.setFragmentTexture(tg.scene, index: 0)
        enc.setFragmentTexture(bloom ? tg.up[0] : tg.scene, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encodeFreeMicWarning(enc, sim: sim, center: (Double(w) / 2, Double(h) / 2), pixelScale: pixelScale)
        enc.endEncoding()
    }
}
