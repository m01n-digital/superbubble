import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Prüfung und Bilder der flachen 2D-Stile (Teil von `--freistiltest`): jede Lage entsteht aus der echten freien Simulation
// mit den Stimm-Signalen der Sprach-Simulation und wird vom echten Renderer gezeichnet. Die PNGs haben transparenten Grund.

enum FlatStyleTest {
    typealias Check = (_ name: String, _ ok: Bool, _ detail: String) -> Void

    enum Pose: String, CaseIterable {
        case rest = "ruhe", whisper = "fluestern", speak = "sprechen", loud = "laut", shout = "schreien"
        case think = "nachdenken", warning = "mikrofon-warnung", aha = "aha", confused = "hae", surfacing = "auftauchen", drag = "ziehen"

        var voice: FreeVoiceScript.Kind? {
            switch self {
            case .whisper: return .whisper
            case .speak: return .speak
            case .loud: return .loudSpeak
            case .shout: return .shout
            default: return nil
            }
        }
    }

    /// Simulation in der gewünschten Lage. Beim Sprechen: der kräftigste Augenblick zwischen 1,6 und 3,4 s.
    static func pose(_ style: FigureStyle, _ pose: Pose, hz: Double = 60) -> FreeBubbleSim {
        let dt = 1 / hz
        func fresh(_ s: FreeBubbleSim.State) -> FreeBubbleSim {
            let sim = FreeBubbleSim(style: style)
            sim.setState(s)
            return sim
        }
        func run(_ sim: FreeBubbleSim, _ seconds: Double) { for _ in 0..<Int((seconds * hz).rounded()) { sim.step(dt) } }
        if let kind = pose.voice {
            func speak(steps: Int, each: (Int, FreeBubbleSim) -> Void) -> FreeBubbleSim {
                let sim = fresh(.speaking)
                var script = FreeVoiceScript(kind: kind, seed: 11, held: true)
                for i in 0..<steps { sim.setVoice(script.signals(dt)); sim.step(dt); each(i, sim) }
                return sim
            }
            var best = 0, top = -1.0
            _ = speak(steps: Int(3.4 * hz)) { i, s in
                let v = (s.flat?.level ?? 0) + (s.flat?.fast ?? 0)
                if Double(i) > 1.6 * hz && v > top { top = v; best = i }
            }
            return speak(steps: best + 1) { _, _ in }
        }
        switch pose {
        case .think: let s = fresh(.thinking); run(s, 2.9); return s
        case .warning: let s = fresh(.idle); s.startMicWarning(duration: 3.1); run(s, 1.4); return s
        case .aha: let s = fresh(.speaking); run(s, 1); s.setState(.idle); s.startReaction(.aha); run(s, 0.16); return s
        case .confused: let s = fresh(.speaking); run(s, 1); s.setState(.idle); s.startReaction(.confused); run(s, 0.50); return s
        case .surfacing: let s = fresh(.speaking); run(s, 0.10); return s
        case .drag: let s = Self.pose(style, .speak, hz: hz); s.setDragVelocity(x: 900, y: 0); run(s, 0.2); return s
        default: let s = fresh(.speaking); run(s, 2.5); return s
        }
    }

    struct Pixels {
        let w: Int, h: Int, d: [UInt8]     // RGBA, vormultipliziert
        init?(_ img: CGImage) {
            w = img.width; h = img.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let ok = buf.withUnsafeMutableBytes { raw -> Bool in
                guard let ctx = CGContext(data: raw.baseAddress, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                          space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                ctx.setBlendMode(.copy)
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
                return true
            }
            guard ok else { return nil }
            d = buf
        }
        /// Summe der Deckkraft in Flächenanteilen des Panels.
        var coverage: Double { Double(stride(from: 3, to: d.count, by: 4).reduce(0) { $0 + Int(d[$1]) }) / 255 / Double(w * h) }
        var borderMax: UInt8 {
            var m: UInt8 = 0
            for x in 0..<w { for y in [0, h - 1] { for c in 0..<4 { m = max(m, d[(y * w + x) * 4 + c]) } } }
            for y in 0..<h { for x in [0, w - 1] { for c in 0..<4 { m = max(m, d[(y * w + x) * 4 + c]) } } }
            return m
        }
        /// Farbe über Weiß, so wie sie auf einem hellen Fenster steht (0…1).
        private func onWhite(_ x: Int, _ y: Int, _ c: Int) -> Double { let i = (y * w + x) * 4; return Double(255 + Int(d[i + c]) - Int(d[i + 3])) / 255 }
        /// Dunkelste Stelle über Weiß, gemessen am hellsten Farbkanal: leuchtende Farben bleiben hoch, Ruß und Schwarz fallen ab.
        var darkestOnWhite: Double {
            var m = 1.0
            for y in stride(from: 0, to: h, by: 2) { for x in stride(from: 0, to: w, by: 2) { m = min(m, max(onWhite(x, y, 0), onWhite(x, y, 1), onWhite(x, y, 2))) } }
            return m
        }
        /// Tiefste Kerbe des Umrisses in Pixeln, unabhängig von Lage, Neigung und Biegung der Gestalt. Die Gestalt ist alles, was vom
        /// Bildrand aus nicht über schwache Pixel (unter 40 %) erreichbar ist: gemessen an der Deckkraft oder, mit `onWhite`, an der
        /// Farbe, die über Weiß übrig bleibt. Eine helle Linse mitten im Motiv zählt dort dazu, ein heller Spalt vom Rand hinein nicht. Eine Kreisscheibe von 48 Pixeln rollt außen am Umriss entlang: wo sie nicht
        /// hineinpasst, liegt eine Kerbe, gemessen wird deren Tiefe. Der sanfte Innenbogen des Schweifs ist weiter und bleibt frei.
        func outlineNotch(onWhite: Bool) -> Double {
            var mark = [Int](repeating: 0, count: w * h)                  // 5 × 5 Pixel gemittelt (gegen das Korn)
            let raw = (0..<w * h).map { i in Int(d[i * 4 + 3]) - (onWhite ? Int(min(d[i * 4], d[i * 4 + 1], d[i * 4 + 2])) : 0) }
            for y in 2..<h - 2 { for x in 2..<w - 2 {
                var sum = 0
                for j in -2...2 { for i in -2...2 { sum += raw[(y + j) * w + x + i] } }
                mark[y * w + x] = sum
            } }
            var body = [Bool](repeating: true, count: w * h), open = [0]
            body[0] = false
            while let i = open.popLast() {
                let x = i % w
                for (k, inside) in [(i - 1, x > 0), (i + 1, x < w - 1), (i - w, i >= w), (i + w, i < w * (h - 1))] where inside && body[k] && mark[k] < 2550 {   // 0,4
                    body[k] = false; open.append(k)
                }
            }
            let ball = 48.0, toBody = distance(to: body), toOutside = distance(to: toBody.map { $0 > ball }), closed = toOutside.map { $0 > ball }
            let depth = distance(to: closed.map { !$0 })
            return body.indices.reduce(0.0) { closed[$1] && !body[$1] ? max($0, depth[$1]) : $0 }
        }
        /// Abstand jedes Pixels zum nächsten markierten (exakt, spalten- und zeilenweise untere Hülle der Parabeln).
        private func distance(to marked: [Bool]) -> [Double] {
            var f = marked.map { $0 ? 0.0 : 1e9 }
            func pass(_ start: Int, _ stride: Int, _ n: Int) {
                let g = (0..<n).map { f[start + $0 * stride] }
                var v = [Int](repeating: 0, count: n), z = [Double](repeating: 0, count: n + 1), k = 0
                z[0] = -.infinity; z[1] = .infinity
                for q in 1..<n {
                    func cut() -> Double { (g[q] + Double(q * q) - g[v[k]] - Double(v[k] * v[k])) / Double(2 * (q - v[k])) }
                    var c = cut()
                    while c <= z[k] { k -= 1; c = cut() }
                    k += 1; v[k] = q; z[k] = c; z[k + 1] = .infinity
                }
                k = 0
                for q in 0..<n { while z[k + 1] < Double(q) { k += 1 }; f[start + q * stride] = Double((q - v[k]) * (q - v[k])) + g[v[k]] }
            }
            for x in 0..<w { pass(x, w, h) }
            for y in 0..<h { pass(y * w, 1, w) }
            return f.map { $0.squareRoot() }
        }
        /// Stärkster schmaler dunkler Saum über Weiß (0…1): so viel heller ist es in höchstens 16 Pixeln Abstand auf beiden Seiten
        /// zugleich, in einer von vier Richtungen. Findet auch blassen Ruß, der weit über dem Schwarzwert bleibt.
        var darkSeam: Double {
            let v = (0..<w * h).map { i in 255 + Int(max(d[i * 4], d[i * 4 + 1], d[i * 4 + 2])) - Int(d[i * 4 + 3]) }
            var top = 0
            for y in stride(from: 16, to: h - 16, by: 2) { for x in stride(from: 16, to: w - 16, by: 2) where d[(y * w + x) * 4 + 3] > 12 {
                let i = y * w + x
                for step in [1, w, w + 1, w - 1] {
                    var a = 0, b = 0
                    for k in stride(from: 2, through: 16, by: 2) { a = max(a, v[i + k * step]); b = max(b, v[i - k * step]) }
                    top = max(top, min(a, b) - v[i])
                }
            } }
            return Double(top) / 255
        }
        var overbright: Int { stride(from: 0, to: d.count, by: 4).filter { max(d[$0], d[$0 + 1], d[$0 + 2]) > d[$0 + 3] }.count }
    }

    /// Mittlerer Unterschied zweier Bilder (alle Kanäle, 0…1).
    static func difference(_ a: Pixels?, _ b: Pixels?) -> Double {
        guard let a, let b, a.d.count == b.d.count, !a.d.isEmpty else { return 0 }
        return zip(a.d, b.d).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / 255 / Double(a.d.count)
    }

    static func write(_ img: CGImage, _ url: URL) {
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dst, img, nil)
        CGImageDestinationFinalize(dst)
    }

    /// Nachlicht über Weiß: kein dunkler Saum, keine Kerbe im Umriss, kein heller Spalt in der Farbe, bei jedem Pegel und in jedem Bild
    /// eines schnellen Wechsels von leise zu Schreien und zurück. Toleranz wie in der zweiten Fassung 12 Pixel, Istwerte separat ausgeben. Schreibt zehn Bilder des Wechsels im Abstand von 100 ms.
    static func checkAfterglowOnWhite(_ r: BubbleRenderer, _ out: URL, check: Check) {
        func shoot(_ sim: FreeBubbleSim) -> CGImage? {
            r.renderFreeOffscreen(sim: sim, style: .afterglow, colorIndex: 0, customColor: nil, size: .medium, backdrop: nil)
        }
        func measure(_ name: String, _ shots: [(String, CGImage?)]) {
            var missing = 0, dark = (1.0, ""), seam = (0.0, ""), notch = (0.0, ""), gap = (0.0, "")
            for (at, img) in shots {
                guard let img, let px = Pixels(img) else { missing += 1; continue }
                let d = px.darkestOnWhite, s = px.darkSeam, k = px.outlineNotch(onWhite: false), g = px.outlineNotch(onWhite: true)
                if d < dark.0 { dark = (d, at) }
                if s > seam.0 { seam = (s, at) }
                if k > notch.0 { notch = (k, at) }
                if g > gap.0 { gap = (g, at) }
            }
            check("Nachlicht über Weiß, \(name): kein dunkler Saum, Umriss ohne Kerbe", missing == 0 && dark.0 >= 0.52 && seam.0 <= 0.14 && notch.0 <= 12,
                  String(format: "\(shots.count) Bilder, dunkelste Stelle %.2f (\(dark.1)), Saum %.3f (\(seam.1)), tiefste Kerbe %.1f px (\(notch.1))", dark.0, seam.0, notch.0))
            check("Nachlicht über Weiß, \(name): kein heller Spalt zwischen den Farben am Umriss", missing == 0 && gap.0 <= 12,
                  String(format: "reicht höchstens %.1f px hinein (\(gap.1))", gap.0))
        }
        measure("jeder Pegel", stride(from: 0.0, through: 1.0, by: 0.05).map { loud in
            let sim = FreeBubbleSim(style: .afterglow)
            sim.setState(.speaking)
            for _ in 0..<120 { sim.setInput(level: loud, syllable: 0.5, loudness: loud); sim.step(1.0 / 60) }
            return (String(format: "Lautheit %.2f", loud), shoot(sim))
        })
        let sim = FreeBubbleSim(style: .afterglow)
        sim.setState(.speaking)
        var frames: [(String, CGImage?)] = []
        for i in -90..<60 {
            let loud = (6..<30).contains(i) ? 0.96 : 0.20        // 0,4 s Schreien
            sim.setInput(level: loud, syllable: loud > 0.5 ? 0.9 : 0.4, loudness: loud)
            sim.step(1.0 / 60)
            guard i >= 0 else { continue }
            let img = shoot(sim)
            frames.append(("Bild \(i)", img))
            if i % 6 == 0, let img { write(img, out.appendingPathComponent("flach-nachlicht-wechsel-\(i / 6).png")) }
        }
        measure("schneller Pegelwechsel", frames)
    }

    /// Overlay ohne Zeichentakt: Antrieb und Trefferprüfung laufen durch den echten Controller, die Simulation schrittweise von Hand.
    private static func overlay(_ r: BubbleRenderer, _ style: FigureStyle, _ size: FigureSize = .medium) -> OverlayController {
        let c = OverlayController(renderer: r, colorId: 0)
        c.scriptedGlobalPointer = { .init(x: -9000, y: -9000, down: false) }
        c.figureSize = size
        c.figureStyle = style
        return c
    }

    /// Neue Aufnahme: ohne Pegel, Verlauf und Nachdenken der vorigen, das noch sichtbare Bild blendet weich über.
    static func checkRestart(_ r: BubbleRenderer, check: Check) {
        let dt = 1.0 / 60
        func shoot(_ sim: FreeBubbleSim, _ style: FigureStyle) -> Pixels? {
            r.renderFreeOffscreen(sim: sim, style: style, colorIndex: 0, customColor: nil, size: .medium, backdrop: nil, pixelScale: 1).flatMap(Pixels.init)
        }
        for style in FigureStyle.flatStyles {
            let c = overlay(r, style)
            func steps(_ n: Int, loud: Double = 0) {
                guard let sim = c.freeSim else { return }
                for _ in 0..<n { sim.setInput(level: loud, syllable: loud, loudness: loud); sim.step(dt) }
            }
            func shout() { c.setDrive(.speaking); steps(60, loud: 0.95) }
            func rest() -> Double {
                guard let f = c.freeSim?.flat else { return 1 }
                return max(f.level, f.fast, (0..<FlatMotif.pastSteps).map { f.past(Double($0) * FlatMotif.pastSpacing) }.max() ?? 1)
            }
            // Größter Bildsprung zwischen zwei Bildern: hier beim normalen Losschreien, das ist der Maßstab für den Neustart
            // Das erste Vergleichsbild entsteht vor dem Neustart, sonst fiele genau der Sprung aus der Messung
            func jump(_ n: Int, loud: Double = 0) -> Double {
                guard let sim = c.freeSim else { return 1 }
                var last = shoot(sim, style), top = 0.0
                c.setDrive(.speaking)
                for _ in 0..<n { steps(1, loud: loud); let now = shoot(sim, style); top = max(top, difference(last, now)); last = now }
                return top
            }
            c.setDrive(.speaking); steps(60)
            let normal = jump(12, loud: 0.95)
            var found: [(String, Double)] = [], jumps: [Double] = []
            for (name, dive, wait) in [("sofort", 0, 10), ("im Abtauchen", 10, 7), ("nach dem Ausblenden", 90, 1)] {
                shout(); c.setDrive(.none); steps(dive)
                jumps.append(jump(wait)); found.append((name, rest()))
                c.setDrive(.none); steps(90)
            }
            shout(); c.setDrive(.thinking); steps(60)
            jumps.append(jump(10)); found.append(("aus dem Nachdenken", rest()))
            c.setDrive(.thinking); steps(60); c.forceHide()
            c.setDrive(.speaking); steps(1); var peak = rest(); for _ in 0..<13 { steps(1); peak = max(peak, rest()) }
            found.append(("nach erzwungenem Ausblenden", peak))
            c.forceHide()
            check("\(style.names.de): neue Aufnahme beginnt ohne Rest der vorigen (nach höchstens 170 ms, im Abtauchen 120 ms)", found.allSatisfy { $0.1 < 1e-6 },
                  found.map { String(format: "\($0.0) %.3f", $0.1) }.joined(separator: ", "))
            check("\(style.names.de): Neustart ohne sichtbaren Sprung", normal > 0 && (jumps.max() ?? 1) <= normal * 1.25,
                  String(format: "größte Bildänderung je Bild %.2f %%, beim Losschreien %.2f %%", (jumps.max() ?? 1) * 100, normal * 100))
        }
    }

    /// Trefferfläche gegen das gezeichnete Bild: kein Treffer, wo ringsum nichts zu sehen ist, keine Lücke auf der deckenden
    /// Gestalt, die Mitte immer greifbar.
    static func checkHitArea(_ r: BubbleRenderer, check: Check) {
        let dt = 1.0 / 60, step = 4, near = 4
        for style in FigureStyle.flatStyles {
            var empty = 0, missed = 0, center = 0, hits = 0, solid = 0, worst = (0, ""), hole = (0, ""), shots = 0
            for size in FigureSize.allCases {
                let c = overlay(r, style, size)
                c.setDrive(.speaking)
                guard let sim = c.freeSim else { continue }
                func compare(_ name: String) {
                    guard let img = r.renderFreeOffscreen(sim: sim, style: style, colorIndex: 0, customColor: nil, size: size, backdrop: nil, pixelScale: 1),
                          let px = Pixels(img) else { return }
                    shots += 1
                    let f = c.contentFrame
                    func alpha(_ x: Int, _ y: Int) -> Int { Int(px.d[(y * px.w + x) * 4 + 3]) }
                    var e = 0, m = 0
                    for y in stride(from: near, to: px.h - near, by: step) {
                        for x in stride(from: near, to: px.w - near, by: step) {
                            let hit = c.freeHits(globalPoint: NSPoint(x: Double(f.midX) + Double(x) + 0.5 - Double(px.w) / 2, y: Double(f.midY) - Double(y) - 0.5 + Double(px.h) / 2))
                            if hit {
                                hits += 1
                                var top = 0
                                for j in -near...near { for i in -near...near { top = max(top, alpha(x + i, y + j)) } }
                                if top < 13 { e += 1 }   // ringsum unter 5 % Deckkraft
                            }
                            if alpha(x, y) > 127 { solid += 1; if !hit { m += 1 } }
                        }
                    }
                    empty += e; missed += m
                    if e > worst.0 { worst = (e, name) }
                    if m > hole.0 { hole = (m, name) }
                }
                func talk(_ n: Int, _ loud: Double, _ syllable: Double) {
                    for _ in 0..<n {
                        sim.setInput(level: loud, syllable: syllable, loudness: loud); sim.step(dt)
                        if sim.presence > 0.3 && !c.freeHits(globalPoint: NSPoint(x: c.contentFrame.midX, y: c.contentFrame.midY)) { center += 1 }
                    }
                }
                for l in [0.45, 0.7, 0.95] { talk(60, 0, 0); talk(20, l, 0.75) }      // Einsetzen aus der Ruhe: Mitte bleibt greifbar
                talk(90, 0, 0); compare("\(size.rawValue) Ruhe")
                for l in [0.08, 0.15, 0.3, 0.45, 0.6, 0.8, 0.95] { talk(45, l, 0.75); compare("\(size.rawValue) Lautheit \(l)") }
                talk(5, 0.2, 0.1); compare("\(size.rawValue) Silbenlücke")
                sim.setDragVelocity(x: 900, y: 300); talk(12, 0.6, 0.7); compare("\(size.rawValue) Ziehen"); sim.setDragVelocity(x: 0, y: 0)
                c.setDrive(.thinking); talk(100, 0, 0); compare("\(size.rawValue) Nachdenken")
                c.setDrive(.none); c.forceHide()
            }
            check("\(style.names.de): Trefferfläche folgt der sichtbaren Form (alle Größen und Pegel)", shots == 33 && hits > 0 && empty == 0 && missed == 0 && center == 0,
                  "\(shots) Bilder, \(empty) von \(hits) Treffern im Leeren (\(worst.1) \(worst.0)), \(missed) von \(solid) deckenden Punkten nicht greifbar (\(hole.1) \(hole.0)), Mitte \(center)-mal verfehlt")
        }
    }

    /// „Hä?“ und „Aha!“ in der Vorschau der Einstellungen: die flachen Stile zeigen beide.
    static func checkPreviewReactions(_ r: BubbleRenderer, check: Check) {
        let previews = FigureStyle.flatStyles.flatMap { style in
            [FigurePreviewController.Expression.hae, .aha].map { e -> (FigureStyle, FigurePreviewController.Expression, FigurePreviewController) in
                let p = FigurePreviewController(engine: FigurePreviewEngine(renderer: r), colorId: 0, position: .standard)
                p.figureStyle = style
                p.activate()
                p.play(e)
                return (style, e, p)
            }
        }
        var seen = Set<Int>()
        let end = Date().addingTimeInterval(1.5)
        while Date() < end && seen.count < previews.count {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            for (i, p) in previews.enumerated() where p.2.freeSim?.flat?.reacting == true { seen.insert(i) }
        }
        previews.forEach { $0.2.deactivate() }
        let missing = previews.indices.filter { !seen.contains($0) }.map { "\(previews[$0].0.names.de) \(previews[$0].1.title)" }
        check("Vorschau der Einstellungen: „Hä?“ und „Aha!“ bei allen 2D-Stilen", missing.isEmpty, missing.isEmpty ? "" : "fehlt: " + missing.joined(separator: ", "))
    }

    static func run(_ r: BubbleRenderer, _ out: URL, check: Check) {
        let path = r.freeRenderPath
        let bytes = path.readyPipelines?.reflectedFlatUniformBytes
        check("FlatUniforms: Swift-MemoryLayout = Metal-Reflexion = 128 Byte", MemoryLayout<FlatUniforms>.size == 128 && bytes == 128, "Metal \(bytes ?? -1) B")
        checkAfterglowOnWhite(r, out, check: check)
        checkRestart(r, check: check)
        checkHitArea(r, check: check)
        checkPreviewReactions(r, check: check)
        for style in FigureStyle.flatStyles {
            var shots: [Pose: Pixels] = [:]
            var cover: [Pose: Double] = [:], levels: [Pose: Double] = [:], border: UInt8 = 0, over = 0, missing = 0, gpu: [Double] = []
            for p in Pose.allCases {
                let sim = pose(style, p)
                for _ in 0..<3 { _ = r.renderFreeOffscreen(sim: sim, style: style, colorIndex: 0, customColor: nil, size: .medium, backdrop: nil); gpu.append(path.stats.lastGPUms) }
                guard let img = r.renderFreeOffscreen(sim: sim, style: style, colorIndex: 0, customColor: nil, size: .medium, backdrop: nil),
                      let px = Pixels(img) else { missing += 1; continue }
                write(img, out.appendingPathComponent("flach-\(style.rawValue)-\(p.rawValue).png"))
                shots[p] = px
                cover[p] = px.coverage; levels[p] = sim.flat?.level
                border = max(border, px.borderMax); over += px.overbright
            }
            let n = style.names.de
            func pct(_ p: Pose) -> String { String(format: "%.1f %%", (cover[p] ?? 0) * 100) }
            check("\(n): alle \(Pose.allCases.count) Lagen gezeichnet, Panelrand exakt 0, RGB nie über Deckkraft", missing == 0 && border == 0 && over == 0,
                  "fehlend \(missing), Rand \(border), zu hell \(over)")
            let steps: [Pose] = [.rest, .whisper, .speak, .shout]
            let c = steps.map { cover[$0] ?? 0 }, restDiff = difference(shots[.rest], shots[.whisper])
            check("\(n): Flüstern < Sprechen < Schreien, je Stufe mindestens 12 % mehr Fläche; Flüstern deutlich anders als Ruhe",
                  c[2] > c[1] * 1.12 && c[3] > c[2] * 1.12 && restDiff > 0.12 * c[0],
                  steps.map { "\($0.rawValue) \(pct($0)) (Pegel \(String(format: "%.2f", levels[$0] ?? -1)))" }.joined(separator: ", ")
                    + String(format: "; Ruhe zu Flüstern %.1f %%", restDiff * 100))
            // 60 und 120 Hz: gleicher Verlauf bei gleichem, stetigem Eingang
            var pasts: [[Double]] = []
            for hz in [60.0, 120.0] {
                let sim = FreeBubbleSim(style: style)
                sim.setState(.speaking)
                for i in 0..<Int(2 * hz) {
                    let t = Double(i) / hz
                    sim.setInput(level: 0.6, syllable: 0.5, loudness: t < 1 ? 0.5 : 0.8)
                    sim.step(1 / hz)
                }
                pasts.append((0..<FlatMotif.pastSteps).map { sim.flat?.past(Double($0) * FlatMotif.pastSpacing) ?? -1 })
            }
            let diff = zip(pasts[0], pasts[1]).map { abs($0 - $1) }.max() ?? 1
            check("\(n): Pegelverlauf bei 60 und 120 Hz gleich", diff < 0.03, String(format: "größte Abweichung %.4f", diff))
            // Sprechpause: das Motiv kommt zur Ruhe; Reaktion hält es kurz und endet im stillen Zustand
            let sim = pose(style, .shout)
            sim.setVoice(.silent)
            for _ in 0..<120 { sim.step(1.0 / 60) }
            let rest = max(sim.flat?.level ?? 1, sim.flat?.fast ?? 1)
            check("\(n): nach 2 s Sprechpause in Ruhe", rest < 0.03, String(format: "Pegel %.3f", rest))
            var idleAfter: [Double] = []
            for reaction in [BubbleSim.Reaction.aha, .confused] {
                sim.setState(.speaking)
                for _ in 0..<60 { sim.step(1.0 / 60) }
                sim.setState(.idle)
                sim.startReaction(reaction)
                var t = 0.0
                while !sim.isIdle && t < 5 { sim.step(1.0 / 60); t += 1.0 / 60 }
                idleAfter.append(t)
            }
            sim.startReaction(.aha)
            sim.setDrive(.speaking)
            check("\(n): „Aha!“ und „Hä?“ bleiben kurz sichtbar und enden ohne Rechenlast, neues Diktat bricht sie ab",
                  idleAfter.allSatisfy { $0 > 0.9 && $0 < 2.2 } && sim.flat?.reacting == false,
                  idleAfter.map { String(format: "%.2f s", $0) }.joined(separator: " / "))
            let sorted = gpu.sorted()
            check("\(n): GPU-Zeit je Bild unter 4 ms (Mittel, Retina 2×)", (sorted.isEmpty ? 99 : sorted[sorted.count / 2]) < 4,
                  String(format: "Median %.2f ms, höchstens %.2f ms", sorted.isEmpty ? -1 : sorted[sorted.count / 2], sorted.last ?? -1))
        }
    }
}
