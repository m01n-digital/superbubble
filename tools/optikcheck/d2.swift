import Cocoa
import Metal

private func checkD2Defaults() {
    final class Prefs: MemoryDefaults {
        var reads = 0
        override func string(forKey key: String) -> String? { reads += 1; return super.string(forKey: key) }
        override func object(forKey key: String) -> Any? { reads += 1; return super.object(forKey: key) }
    }
    let prefs = Prefs()
    let size = FigureSizeSetting(defaults: prefs, restricted: false)
    let shadow = BezelShadowSetting(defaults: prefs, restricted: false)
    check("D2 Werkseinstellungen", size.stored == .medium && shadow.value.isStandard
          && BezelShadowConfig.standard == .init(strength: 0.75, softness: 0.46, depth: 1.25))
    check("D2 Größen persistieren", FigureSize.allCases.allSatisfy { size.set($0) && size.stored == $0 })
    prefs.set("unbekannt", forKey: "figureSize")
    check("D2 unbekannte Größe", size.stored == .medium)
    size.set(.large)
    let bounded = BezelShadowConfig(strength: -1, softness: 2, depth: 10)
    shadow.set(bounded)
    check("D2 gültige Grenzen, gespeicherter Rundlauf", bounded.strength == 0 && bounded.softness == 0.5 && bounded.depth == 1.8 && shadow.value == bounded)
    let other = BezelShadowConfig(strength: 2, softness: -1, depth: -1)
    check("D2 Gegenenden der drei Bereiche", other.strength == 1.5 && other.softness == 0.06 && other.depth == 0.4)
    let lockedSize = FigureSizeSetting(defaults: prefs, restricted: true)
    let lockedShadow = BezelShadowSetting(defaults: prefs, restricted: true)
    let reads = prefs.reads, before = prefs.contents as NSDictionary
    check("D2 Sperre: keine Lesezugriffe, keine Änderungen", lockedSize.stored == .medium && !lockedSize.set(.small)
          && lockedShadow.value.isStandard && !lockedShadow.set(.standard) && prefs.reads == reads && before == prefs.contents as NSDictionary)
    prefs.set(Double.nan, forKey: "bezelShadowStrength")
    prefs.set(-Double.infinity, forKey: "bezelShadowSoftness")
    prefs.set(Double.infinity, forKey: "bezelShadowDepth")
    check("D2 nicht-endliche Werte beim Lesen und Erstellen", shadow.value.isStandard
          && BezelShadowConfig(strength: .infinity, softness: .nan, depth: -.infinity).isStandard)
}

func checkD2(referenceURL: URL) {
    checkD2Defaults()
    let source = try! String(contentsOf: referenceURL, encoding: .utf8)
    let base = try! BubbleRenderer(device: device, shaderSource: source)
    // Unabhängige Aus-Referenz: der D1-Shader liefert volle Lichtdurchlässigkeit an beiden Aufrufstellen.
    let neutral = source.replacingOccurrences(of: "return {visibility, 1.f - BEZEL_AO_GAIN * saturate(blocked)};", with: "return {1.f, 1.f};")
    precondition(neutral != source)
    let unshadowed = try! BubbleRenderer(device: device, shaderSource: neutral)
    let screen = NSRect(x: 0, y: 0, width: 1512, height: 982)
    let notch = NotchGeometry.simulated(in: screen, width: 186, height: 38.5)
    for size in FigureSize.allCases {
        for p in OverlayPosition.allCases {
            let sim = makeSim(p, notch: 186, size: size)
            let rect = OverlayController.targetFrame(in: screen, position: p, notch: notch, figureSize: size)
            let expected = p.panelSize
            let physicalScale = rect.height / (2 * sim.halfHeight)
            check("D2 \(size.rawValue) \(p.rawValue): Panel und Weltmaß", rect.width == expected.width * size.scale
                  && rect.height == expected.height * size.scale && abs(physicalScale - (520.0 / 6) * size.scale) < 1e-10)
            if p == .obenMitte {
                let f = render(rNew, sim, color: 2)
                let center = Double(f.w) / 2
                let contact = (0..<f.w).filter { f.raw[$0 * 4 + 3] != 0 }
                check("D2 \(size.rawValue): Notch-Einzug bei 2×, Anschluss innerhalb 186 pt",
                      abs(sim.notchHalfWidthWorld * physicalScale - 93) < 1e-9
                      && abs(rect.maxY - notch.contentInset(scale: 2) - notch.bottomY) < 1e-9
                      && !contact.isEmpty && contact.allSatisfy { abs(Double($0) + 0.5 - center) <= 186.5 })
            }
        }
    }
    let probe = makeSim(.obenMitte, notch: 186)
    let manual = RenderOptics(jellyStrength: 0.79, bezelShadow: .init(strength: 0.75, softness: 0.46, depth: 1.25))
    let factory = bitEqualPair("D2 Werkseinstellung = Regler", { render(rNew, probe, color: 3) }, { render(rNew, probe, color: 3, optics: manual) })
    let standard = factory.a
    let legacy = render(rNew, probe, color: 3, optics: RenderOptics(bezelShadow: .legacyVariantB))
    let different = stride(from: 0, to: standard.raw.count, by: 4).filter {
        standard.raw[$0..<($0 + 4)] != legacy.raw[$0..<($0 + 4)]
    }.count
    check("Werkseinstellung bitgleich zu manuellen Reglern, Schatten sichtbar geändert",
          factory.equal && different > 0 && standard.hdrBad == 0 && edgeStats(standard, ref: legacy).outside == 0,
          "\(different) abweichende Pixel gegenüber Variante B")
    for (config, flag) in [(BezelShadowConfig.standard, Float(1)), (.legacyVariantB, Float(0))] {
        var observed: Float?
        rNew.debugUniformPatch = { observed = $0[BubbleSim.uniformVec4Count * 4 + LightRig.floatCount + 11] }
        _ = rNew.renderOffscreen(sim: probe, colorId: 3, width: standard.w, height: standard.h, optics: RenderOptics(bezelShadow: config))
        rNew.debugUniformPatch = nil
        check("Metal-Uniform U.bezel.w = \(flag)", observed == flag)
    }
    let off = BezelShadowConfig(strength: 0), strong = BezelShadowConfig(strength: 1.5)
    let options: [BezelShadowConfig] = [off, .standard, strong, .init(softness: 0.06), .init(softness: 0.50),
                                         .init(depth: 0.4), .init(depth: 1.8)]
    for p in [OverlayPosition.obenLinks, .obenMitte] {
        let sim = makeSim(p, notch: 186)
        let surface = surfaceImage(.light, width: p.panelSize.width, height: p.panelSize.height, scale: 2)
        let bg = backdrop(surface, device: device)
        for jelly in [false, true] {
            let optics = RenderOptics(jellyEnabled: jelly, jellyStrength: 0.85, bezelShadow: .legacyVariantB)
            let active = RenderOptics(jellyEnabled: jelly)
            var manualActive = manual
            manualActive.jellyEnabled = jelly
            let standardPair = bitEqualPair("D2 \(p.rawValue) Standard = Regler", { render(rNew, sim, color: 2, optics: active, backdrop: bg) },
                                            { render(rNew, sim, color: 2, optics: manualActive, backdrop: bg) })
            let standardFrame = standardPair.a
            let baseline = render(base, sim, color: 2, optics: optics, backdrop: bg)
            let frames = options.map { config -> Frame in
                var o = optics
                o.bezelShadow = config
                return render(rNew, sim, color: 2, optics: o, backdrop: bg)
            }
            let name = "\(p.rawValue) \(jelly ? "F3" : "Gel")"
            check("D2 \(name): neuer Standard bitgleich zu Reglern, 0 NaN/Inf und 0 Außenpixel",
                  standardPair.equal && standardFrame.hdrBad == 0 && edgeStats(standardFrame, ref: baseline).outside == 0)
            check("D2 \(name): Variante B bitgleich zu D1", bitEqualPair("D2 \(name) Variante B", { render(rNew, sim, color: 2, optics: optics, backdrop: bg) },
                                                                      { render(base, sim, color: 2, optics: optics, backdrop: bg) }).equal)
            var offOptics = optics
            offOptics.bezelShadow = options[0]
            check("D2 \(name): Aus bitgleich zur schattenfreien D1-Referenz",
                  bitEqualPair("D2 \(name) Aus", { render(rNew, sim, color: 2, optics: offOptics, backdrop: bg) },
                               { render(unshadowed, sim, color: 2, optics: optics, backdrop: bg) }).equal)
            check("D2 \(name): 0 NaN/Inf, 0 Außenpixel", frames.allSatisfy { $0.hdrBad == 0 && edgeStats($0, ref: baseline).outside == 0 })
            let lum = frames.map { bandLuma($0, position: p, band: 50) }
            check("D2 \(name): Stärke 0/0,75/1,5 zunehmend dunkler", lum[0] > lum[1] && lum[1] > lum[2], lum.prefix(3).map(f3).joined(separator: " / "))
            // Ein weicherer Halbschatten kann einzelne Pixel aufhellen oder abdunkeln.
            // An den deutlich reagierenden Farbkanälen soll der mittlere Wert zwischen den Endwerten liegen.
            var changing = 0, ordered = 0
            for i in frames[3].raw.indices {
                let sharp = Int(frames[3].raw[i]), soft = Int(frames[4].raw[i])
                guard abs(sharp - soft) >= 4 else { continue }
                changing += 1
                if (min(sharp, soft) - 1...max(sharp, soft) + 1).contains(Int(frames[1].raw[i])) { ordered += 1 }
            }
            check("D2 \(name): Weichheit wirkt abgestuft im Halbschatten", changing > 100 && ordered * 100 >= 98 * changing,
                  "\(ordered)/\(changing) deutlich veränderte Farbkanäle in Reihenfolge")
            check("D2 \(name): zunehmende Tiefe verdunkelt den Rand", lum[5] > lum[1] && lum[1] > lum[6], [lum[5], lum[1], lum[6]].map(f3).joined(separator: " / "))
        }
    }
}
