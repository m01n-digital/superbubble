import Cocoa
import CryptoKit
import ImageIO
import Metal
import AVFoundation
import CoreText

/// Kommandozeilen-Optionen der Lab-App.
struct LaunchOptions {
    var grafikTest = false
    var outputDir: URL?
    var talkSeconds = 4.0
    var thinkSeconds = 2.5
    var quietSeconds = 6.0
    var colorOverride: Int?
    /// Nur Grafiktest: Wunschfarbe für Farb-ID 6 (`--eigene-farbe #RRGGBB`); `customColorRaw` = Eingabe wie angegeben.
    var customColorOverride: CustomBubbleColor?
    var customColorRaw: String?
    /// Nur Grafiktest: Bildschirm-Position (`--position <id>`, Standard unten-rechts). `positionRaw` = Eingabe wie angegeben.
    var positionOverride: OverlayPosition?
    var positionRaw: String?
    var stay = false
    var scriptedPointer = true
    /// Nur Grafiktest: statt der Ausdrucks-Läufe das Umziehen per Weiterziehen prüfen und belegen (`--umziehtest`).
    var moveTest = false
    /// Nur Grafiktest: MacBook-Notch oben mittig nachstellen (`--notch [BxH]`, Standard 186x38 pt), auch ohne Notch-Display.
    var notchSimulation: CGSize?
    /// Ungültige Angabe hinter `--notch` (z. B. `186xfoo`): Grafiktest bricht mit Meldung ab statt still 186x38 zu nehmen.
    var notchInvalid: String?
    /// Nur Entwicklung/Test: Engine und Modell von einem ausdrücklich genannten Pfad (im Paket nie gesetzt).
    var enginePath: String?
    var modelPath: String?
    /// Nur Entwicklung/Test: vorhandene 16-kHz-WAV durch den echten Diktier-Ablauf schicken.
    var transcribeFile: String?
    /// Nur Entwicklung/Test: echte Mikrofon-Aufnahme dieser Länge über denselben Weg wie der Menüpunkt, danach beenden.
    var testRecordSeconds: Double?
    /// Nur Test: Einfügen ausschließlich in die App mit dieser Bundle-ID zulassen (Schutz vor Einfügen in fremde Fenster).
    var testOnlyTargetBundleID: String?
    /// Nur Test: Modell-Download über denselben Weg wie der Knopf in der Einrichtung starten; Wert = Abbruch nach so vielen
    /// Sekunden (0 = bis zum Ende laufen lassen). Danach beenden.
    var modelTestCancelAfter: Double?
    /// Nur Test: Einrichtungs- und History-Fenster öffnen, als PNG in `--ausgabe` schreiben, beenden.
    var windowTest = false
    /// Nur Test: eigener Datenordner (History, Aufnahmen, Modell, Diagnose) statt des echten Lab-Ordners.
    var dataDir: URL?
    /// Einrichtungsfenster beim Start nicht automatisch öffnen.
    var noSetup = false
    /// Nur Test: freie 3D-Stile offscreen mit dem echten Metal-Renderer rendern, maschinell prüfen und Belegbögen nach
    /// `--ausgabe` schreiben (`--freistiltest`). Kein Fenster, keine Engine, keine Einstellungen.
    var freeStyleTest = false
    /// Nur Test: Mikrofon-Warnung (rotes Kreuz + Label) offscreen mit dem echten Renderer als Retina-PNGs nach `--ausgabe`
    /// (`--mikrotest`). Kein Fenster, kein Fokus, kein Mikrofon, keine Engine, keine Einstellungen.
    var microphoneWarningTest = false

    var isDictationTest: Bool { transcribeFile != nil || testRecordSeconds != nil }

    /// Gesetzte Testmodi, die sich gegenseitig ausschließen (genau einer darf laufen; sonst hätte einer stillschweigend Vorrang).
    var exclusiveTestModes: [String] {
        var m: [String] = []
        if grafikTest { m.append("--grafiktest") }
        if windowTest { m.append("--fenstertest") }
        if freeStyleTest { m.append("--freistiltest") }
        if microphoneWarningTest { m.append("--mikrotest") }
        if modelTestCancelAfter != nil { m.append("--modelltest") }
        if transcribeFile != nil { m.append("--transkribiere") }
        if testRecordSeconds != nil { m.append("--testaufnahme") }
        return m
    }

    /// Darf neben einer laufenden Superbubble starten: GENAU ein reiner Grafik- oder Fenstertest (kein weiterer Testmodus)
    /// mit eigenem, getrenntem Datenordner. Keine Diktier-Taste, kein Mikrofon, keine Engine, kein Download.
    var isIsolatedParallelTest: Bool {
        (exclusiveTestModes == ["--grafiktest"] || exclusiveTestModes == ["--fenstertest"] || exclusiveTestModes == ["--freistiltest"]
            || exclusiveTestModes == ["--mikrotest"])
            && LabIdentity.isSeparateDataDir(dataDir)
    }
    /// Jeder Testlauf des Bundles (siehe `TestRunIsolation`): eigene Zwischenablage, keine echten Einstellungen/Autostart.
    var isTestRun: Bool {
        TestRunIsolation.isTestRun(grafikTest: grafikTest, dictationTest: isDictationTest, windowTest: windowTest,
                                   modelTest: modelTestCancelAfter != nil, onlyTarget: testOnlyTargetBundleID != nil, dataDir: dataDir != nil)
            || freeStyleTest || microphoneWarningTest
    }

    /// Ordner-Isolation, geprüft in main.swift VOR jedem Lese-/Schreibzugriff und vor dem Anlegen der Stores:
    /// `--daten` und `--ausgabe` dürfen keinen geschützten Ordner (Superbubble, Bubblehead Lab, Bubblehead) treffen,
    /// und ein Testlauf braucht immer einen eigenen `--daten`-Ordner (öffnet nie den echten Superbubble-Ordner).
    /// nil = in Ordnung. `protected`/`alsoProtected` nur für Prüfwerkzeuge austauschbar.
    func isolationProblem(protected: URL = LabIdentity.realSupportDir, alsoProtected: [URL] = LabIdentity.otherProtectedDirs) -> String? {
        if exclusiveTestModes.count > 1 {
            return "Diese Testmodi schließen sich aus: \(exclusiveTestModes.joined(separator: " + ")). Bitte genau einen angeben"
        }
        if let d = dataDir, !LabIdentity.isSeparateDataDir(d, protected: protected, alsoProtected: alsoProtected) {
            return "--daten muss ein eigener, getrennter Ordner sein (nicht der Superbubble-, Lab- oder Original-Ordner, nicht darin oder darüber)"
        }
        if let o = outputDir, !LabIdentity.isSeparateDataDir(o, protected: protected, alsoProtected: alsoProtected) {
            return "--ausgabe muss außerhalb der App-Datenordner liegen (nicht im, auf oder über dem Superbubble-, Lab- oder Original-Ordner)"
        }
        if isTestRun && dataDir == nil {
            return "Testläufe brauchen einen eigenen Datenordner: --daten <ordner>"
        }
        // Keine symbolischen Links INNERHALB der übergebenen Ordner: sonst könnten History, Wörterbuch, Modell-Platzhalter oder
        // PNGs die geprüfte Wurzel über einen inneren Link verlassen.
        for (flag, dir) in [("--daten", dataDir), ("--ausgabe", outputDir)] {
            if let d = dir, let link = TestRunIsolation.firstSymlink(inside: d) {
                return "\(flag) enthält einen symbolischen Link (\(link.lastPathComponent)). Testläufe brauchen einen Ordner ohne Links"
            }
        }
        return nil
    }

    static func parse(_ args: [String]) -> LaunchOptions {
        var o = LaunchOptions()
        var i = 1
        func value() -> String? { i + 1 < args.count ? args[i + 1] : nil }
        while i < args.count {
            switch args[i] {
            case "--grafiktest": o.grafikTest = true
            case "--ausgabe": if let v = value() { o.outputDir = URL(fileURLWithPath: v, isDirectory: true); i += 1 }
            case "--plappern": if let v = value(), let d = Double(v) { o.talkSeconds = min(30, max(0.5, d)); i += 1 }
            case "--nachdenken": if let v = value(), let d = Double(v) { o.thinkSeconds = min(30, max(0, d)); i += 1 }
            case "--ruhe": if let v = value(), let d = Double(v) { o.quietSeconds = min(120, max(1, d)); i += 1 }
            case "--farbe": if let v = value(), let c = Int(v) { o.colorOverride = min(CustomBubbleColor.colorId, max(0, c)); i += 1 }
            case "--eigene-farbe":
                // Wunschfarbe "#RRGGBB" (nur dieser Lauf, nie gespeichert); wählt zugleich Farb-ID 6. Ungültig: Exit 64.
                if let v = value() { o.customColorRaw = v; o.customColorOverride = CustomBubbleColor(hex: v); o.colorOverride = CustomBubbleColor.colorId; i += 1 }
            case "--position": if let v = value() { o.positionRaw = v; o.positionOverride = OverlayPosition.parse(v); i += 1 }
            case "--bleiben": o.stay = true
            case "--engine": if let v = value() { o.enginePath = v; i += 1 }
            case "--modell": if let v = value() { o.modelPath = v; i += 1 }
            case "--transkribiere": if let v = value() { o.transcribeFile = v; i += 1 }
            case "--testaufnahme": if let v = value(), let d = Double(v) { o.testRecordSeconds = min(20, max(0.5, d)); i += 1 }
            case "--nur-ziel": if let v = value() { o.testOnlyTargetBundleID = v; i += 1 }
            case "--fenstertest": o.windowTest = true
            case "--freistiltest": o.freeStyleTest = true
            case "--mikrotest": o.microphoneWarningTest = true
            case "--modelltest": if let v = value(), let d = Double(v) { o.modelTestCancelAfter = max(0, d); i += 1 }
            case "--daten": if let v = value() { o.dataDir = URL(fileURLWithPath: v, isDirectory: true); i += 1 }
            case "--kein-setup": o.noSetup = true
            case "--ohne-zeiger": o.scriptedPointer = false
            case "--umziehtest": o.moveTest = true
            case "--notch":
                o.notchSimulation = CGSize(width: 186, height: 38)
                if let v = value(), !v.hasPrefix("--") {
                    i += 1
                    if let x = v.firstIndex(of: "x"), let w = Double(v[..<x]), let h = Double(v[v.index(after: x)...]),
                       w >= 40, w <= 600, h >= 10, h <= 80 {
                        o.notchSimulation = CGSize(width: w, height: h)
                    } else { o.notchInvalid = v }
                }
            default: break
            }
            i += 1
        }
        return o
    }
}

/// Stummer Grafiktest der ECHTEN App: treibt das echte Overlay/MTKView mit synthetischen Pegeln,
/// schreibt echte Frames des Renderers als PNG und prüft per Laufzeitzählern, dass nach dem Abtauchen nichts mehr läuft.
/// Berührt weder Mikrofon noch whisper-server, Hotkeys, Zwischenablage oder die Original-App.
final class GrafikTest {
    private unowned let app: AppDelegate
    private let overlay: OverlayController
    private let options: LaunchOptions
    private let outDir: URL
    private var checks: [[String: Any]] = []
    private var snapshots: [[String: Any]] = []
    private var frames: [String] = []
    /// Ausdrucks-Frames, deren Kopf/Symbole nicht am Overlay-Rand abgeschnitten sein dürfen.
    private var edgeFrames: [String] = []
    private var hideHandler: (() -> Void)?
    private var pointer: OverlayController.ScriptedPointer?
    private var frameIndex = 0
    private let t0 = CACurrentMediaTime()

    init(app: AppDelegate, overlay: OverlayController, options: LaunchOptions) {
        self.app = app
        self.overlay = overlay
        self.options = options
        outDir = options.outputDir ?? LabIdentity.supportDir.appendingPathComponent("grafiktest", isDirectory: true)
    }

    /// Fehlerbeschreibung, wenn das ausdrücklich genannte Ausgabeziel (`--ausgabe`) im, auf oder über dem echten
    /// Lab-Ordner (oder `/`) liegt – gleiche kanonische Prüfung wie für `--daten`. nil = in Ordnung oder kein Grafiktest.
    /// Zusätzliche Absicherung beim Schreiben (die eigentliche Prüfung macht main.swift vor dem Anlegen der Stores).
    static func outputDirProblem(_ options: LaunchOptions) -> String? {
        guard let out = options.outputDir else { return nil }
        if LabIdentity.isSeparateDataDir(out) { return nil }
        return "Ausgabeziel liegt in, auf oder über einem App-Datenordner: \(out.path)"
    }

    static func writeFailure(options: LaunchOptions, message: String) {
        // Nie in ein nicht getrenntes Ausgabeziel schreiben (Absicherung zusätzlich zur Startprüfung).
        if outputDirProblem(options) != nil { return }
        let dir = options.outputDir ?? LabIdentity.supportDir.appendingPathComponent("grafiktest", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let report: [String: Any] = ["ok": false, "error": message, "time": ISO8601DateFormatter().string(from: Date())]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("grafiktest-bericht.json"))
        }
        FileHandle.standardError.write("Grafiktest fehlgeschlagen: \(message)\n".data(using: .utf8)!)
    }

    func overlayDidHide() {
        let h = hideHandler
        hideHandler = nil
        h?()
    }

    // MARK: Hilfen

    private var timers: [DispatchSourceTimer] = []

    /// Strikte Einmal-Timer: `asyncAfter` darf um bis zu 10 % der Wartezeit streuen und würde nahe beieinander
    /// liegende Testschritte zusammenlegen.
    private func after(_ seconds: Double, _ block: @escaping () -> Void) {
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        t.schedule(deadline: .now() + seconds, repeating: .never, leeway: .milliseconds(1))
        t.setEventHandler { [weak self, weak t] in
            block()
            if let t = t { self?.timers.removeAll { $0 === t } }
        }
        timers.append(t)
        t.resume()
    }

    private func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        checks.append(["name": name, "ok": ok, "detail": detail])
        print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
    }

    @discardableResult
    private func snapshot(_ tag: String) -> [String: Any] {
        var s = app.diagnosticsSnapshot(tag: tag)
        s["testSeconds"] = CACurrentMediaTime() - t0
        snapshots.append(s)
        return s
    }

    private func capture(_ name: String, edge: Bool = false) {
        frameIndex += 1
        let file = String(format: "%02d-%@.png", frameIndex, name)
        frames.append(file)
        if edge { edgeFrames.append(file) }
        overlay.pendingCaptures.append(outDir.appendingPathComponent(file))
    }

    private func simValue(_ s: [String: Any], _ key: String) -> Any? { (ov(s, "sim") as? [String: Any])?[key] }
    private func simDouble(_ s: [String: Any], _ key: String) -> Double { simValue(s, key) as? Double ?? -1 }

    /// Randabschnitt, der transparent bleiben muss: Kante (o/u/l/r) und Bereich in Prozent entlang der Kante
    /// (oben/unten: von links, links/rechts: von oben).
    private struct EdgeSpan { let edge: Character; let from: Int; let to: Int; let label: String }

    /// Je Position: alle Ränder, an denen der Körper NICHT klebt, komplett frei; bei Ecken zusätzlich die von der Ecke
    /// abgewandte Hälfte der Anlege-Kanten (wie bisher unten rechts: rechter Rand oben 55 %).
    private static func edgeSpans(_ p: OverlayPosition) -> [EdgeSpan] {
        let full = { (e: Character, l: String) in EdgeSpan(edge: e, from: 0, to: 100, label: l) }
        switch p {
        case .untenRechts: return [full("o", "oben"), full("l", "links"), EdgeSpan(edge: "r", from: 0, to: 55, label: "rechts-oben")]
        case .untenLinks: return [full("o", "oben"), full("r", "rechts"), EdgeSpan(edge: "l", from: 0, to: 55, label: "links-oben")]
        case .obenRechts: return [full("u", "unten"), full("l", "links"), EdgeSpan(edge: "r", from: 45, to: 100, label: "rechts-unten")]
        case .obenLinks: return [full("u", "unten"), full("r", "rechts"), EdgeSpan(edge: "l", from: 45, to: 100, label: "links-unten")]
        case .untenMitte: return [full("o", "oben"), full("l", "links"), full("r", "rechts")]
        case .obenMitte: return [full("u", "unten"), full("l", "links"), full("r", "rechts")]
        case .rechtsMitte: return [full("o", "oben"), full("u", "unten"), full("l", "links")]
        case .linksMitte: return [full("o", "oben"), full("u", "unten"), full("r", "rechts")]
        }
    }

    /// Deckende Pixel (Alpha > 0) eines Bildes, das den Rahmen `frame` abdeckt, oberhalb der globalen Höhe `y`.
    static func opaquePixelsAbove(_ img: CGImage, frame: NSRect, y: CGFloat) -> Int {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return -1 }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let s = CGFloat(h) / max(1, frame.height)
        let rows = Int(((frame.maxY - y) * s).rounded(.up))   // Zeilen von oben, deren Unterkante über y liegt (teilweise zählt mit)
        var n = 0
        for row in 0..<min(h, max(0, rows)) { for x in 0..<w where px[(row * w + x) * 4 + 3] > 0 { n += 1 } }
        return n
    }

    /// Notch des Bildschirms mit diesem Rahmen (echt oder per `--notch` nachgestellt), nil = keine.
    private func notchOf(_ screenFrame: NSRect) -> NotchGeometry? {
        overlay.notch(for: NSScreen.screens.first { $0.frame == screenFrame })
    }

    /// LAB Notch: deckende Spalten der obersten Bildzeile (Körperansatz an der Notch-Kante) in globalen Punkten.
    /// nil = Bild nicht lesbar; leeres Intervall (min > max) = oberste Zeile ganz frei.
    private func topRowSpan(_ file: String, panel: NSRect) -> (minX: CGFloat, maxX: CGFloat, count: Int)? {
        let url = outDir.appendingPathComponent(file)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let scale = CGFloat(w) / max(1, panel.width)
        var lo = Int.max, hi = Int.min, n = 0
        for x in 0..<w where px[x * 4 + 3] > 2 { lo = min(lo, x); hi = max(hi, x); n += 1 }
        if n == 0 { return (1, 0, 0) }
        return (panel.minX + CGFloat(lo) / scale, panel.minX + CGFloat(hi + 1) / scale, n)
    }

    /// Prüft ein geschriebenes PNG: alle freien Ränder der Position transparent (dort sitzen Kopf und Symbole; an der
    /// Anlege-Kante/-Ecke kommt der Körper bewusst aus dem Bildrand). Unten rechts: oben und links komplett, rechts oben 55 %.
    private func edgeClear(_ file: String) -> (ok: Bool, detail: String) {
        let url = outDir.appendingPathComponent(file)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return (false, "nicht lesbar") }
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (false, "kein Kontext") }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        // CGContext-Zeile 0 ist hier die oberste Bildzeile (Speicher von oben nach unten).
        func alpha(_ x: Int, _ y: Int) -> UInt8 { px[(y * w + x) * 4 + 3] }
        var parts: [String] = []
        var allClear = true
        for span in GrafikTest.edgeSpans(overlay.position) {
            var n = 0
            switch span.edge {
            case "o": for x in (w * span.from / 100)..<(w * span.to / 100) where alpha(x, 0) > 2 { n += 1 }
            case "u": for x in (w * span.from / 100)..<(w * span.to / 100) where alpha(x, h - 1) > 2 { n += 1 }
            case "l": for y in (h * span.from / 100)..<(h * span.to / 100) where alpha(0, y) > 2 { n += 1 }
            default: for y in (h * span.from / 100)..<(h * span.to / 100) where alpha(w - 1, y) > 2 { n += 1 }
            }
            if n != 0 { allClear = false }
            parts.append("\(span.label) \(n)")
        }
        // LAB Notch: an der Anlege-Kante (oben) muss der Körperansatz vollständig innerhalb der Notch-Breite liegen.
        if overlay.position == .obenMitte, let nt = overlay.currentNotch {
            if let t = topRowSpan(file, panel: overlay.contentFrame) {
                let inside = t.count == 0 || (t.minX >= nt.minX && t.maxX <= nt.maxX)
                if !inside { allClear = false }
                parts.append(t.count == 0 ? "Ansatz frei" : String(format: "Ansatz %.1f…%.1f in Notch %.0f…%.0f%@", t.minX, t.maxX, nt.minX, nt.maxX, inside ? "" : " NEIN"))
            } else { allClear = false; parts.append("Ansatz nicht lesbar") }
        }
        return (allClear, "Randpixel " + parts.joined(separator: ", "))
    }

    private func ov(_ s: [String: Any], _ key: String) -> Any? { (s["overlay"] as? [String: Any])?[key] }
    private func int(_ s: [String: Any], _ key: String) -> Int { ov(s, key) as? Int ?? -1 }
    private func bool(_ s: [String: Any], _ key: String) -> Bool? { ov(s, key) as? Bool }

    /// Wartet auf das vollständige Abtauchen (Callback aus dem Overlay), höchstens `timeout` Sekunden.
    private func waitHidden(timeout: Double, _ name: String, then: @escaping () -> Void) {
        var done = false
        let start = CACurrentMediaTime()
        hideHandler = { [weak self] in
            guard !done else { return }
            done = true
            self?.check("\(name): Abtauchen abgeschlossen", true, String(format: "%.2f s nach Aktivitätsende", CACurrentMediaTime() - start))
            then()
        }
        after(timeout) { [weak self] in
            guard !done else { return }
            done = true
            self?.hideHandler = nil
            self?.check("\(name): Abtauchen abgeschlossen", false, "nach \(timeout) s noch nicht verborgen")
            then()
        }
    }

    /// Vergleicht zwei Schnappschüsse der verborgenen Phase: nichts darf sich bewegt haben.
    private func checkQuiet(_ name: String, _ a: [String: Any], _ b: [String: Any], seconds: Double) {
        check("\(name): Fenster nicht sichtbar", bool(b, "windowVisible") == false)
        check("\(name): MTKView pausiert", bool(b, "viewPaused") == true)
        check("\(name): Zustand hidden", (ov(b, "presence") as? String) == "hidden" && (b["phase"] as? String) == "hidden")
        for key in ["drawCallbacks", "renderedFrames", "clearFrames", "commandBuffersCommitted", "inputTicks", "physicsSteps"] {
            let va = int(a, key), vb = int(b, key)
            check("\(name): \(key) unverändert über \(String(format: "%.1f", seconds)) s", va == vb && va >= 0, "\(va) -> \(vb)")
        }
        check("\(name): keine draw()-Aufrufe im verborgenen Zustand", int(b, "drawCallbacksWhileHidden") == 0,
              "drawCallbacksWhileHidden = \(int(b, "drawCallbacksWhileHidden")), Nachzügler direkt beim Verbergen = \(int(b, "inFlightCallbacksAtHide"))")
        check("\(name): höchstens ein eingereihter Nachzügler je Verbergen (zeichnet nichts)",
              int(b, "inFlightCallbacksAtHide") >= 0 && int(b, "inFlightCallbacksAtHide") <= int(b, "hideCount"),
              "inFlightCallbacksAtHide = \(int(b, "inFlightCallbacksAtHide")), hideCount = \(int(b, "hideCount"))")
        check("\(name): Render-Ziele freigegeben", bool(b, "renderTargetsAllocated") == false)
        check("\(name): keine Demo-/Audio-Timer aktiv", (b["demoTimersPending"] as? Int) == 0 && (b["audioWatchdogTimerActive"] as? Bool) == false)
        check("\(name): Audio-Engine aus, kein eigener whisper-server", (b["audioEngineRunning"] as? Bool) == false && (b["whisperOwnProcessRunning"] as? Bool) == false)
    }

    // Fenster-Koordinaten (Punkte, Ursprung oben links) des Kopfes, wenn die Figur ganz oben ist (je Position).
    private var headClient: (x: Double, y: Double) {
        let h = overlay.sim.restHeadWorld
        return overlay.sim.toClient(h.x, h.y)
    }

    /// Zieh-Weg in Fenster-Punkten: vom Kopf Richtung Bildmitte (unten rechts wie bisher 150 nach links, 130 nach oben;
    /// Kantenmitten oben/unten senkrecht).
    private var dragVector: (x: Double, y: Double) {
        switch overlay.position {
        case .untenRechts: return (-150, -130)
        case .untenLinks: return (150, -130)
        case .obenRechts: return (-150, 130)
        case .obenLinks: return (150, 130)
        case .untenMitte: return (0, -195)     // gerade zur Bildmitte (Figur steht senkrecht und mittig)
        case .obenMitte: return (0, 195)       // gerade nach unten (hängt senkrecht und mittig)
        case .rechtsMitte: return (-195, -40)
        case .linksMitte: return (195, -40)
        }
    }

    /// Panel liegt exakt an der gewählten Kante/Ecke seines Bildschirms.
    private func checkPlacement(_ s: [String: Any]) {
        let pos = overlay.position
        let f = overlay.windowFrame, e = overlay.expectedFrame
        let scr = NSScreen.screens.first { $0.frame.intersects(f) }?.frame ?? .zero
        var touch: [String] = []
        if pos == .obenMitte, let n = notchOf(scr) {
            // LAB Notch: Oberkante bündig an der Notch-Unterkante, waagrecht auf die Notch-Mitte; nichts in der Menüleiste.
            // Fenster ganzzahlig (AppKit), sichtbarer Inhalt (MTKView) endet exakt an der Notch-Unterkante, auch bei halben Punkten.
            let c = overlay.contentFrame, px = 1 / max(1, NSScreen.screens.first { $0.frame == scr }?.backingScaleFactor ?? 2)
            touch.append(c.maxY <= n.bottomY + 1e-6 && n.bottomY - c.maxY < px ? String(format: "Inhalt bündig unter der Notch (%.2f)", c.maxY) : String(format: "INHALT NICHT BÜNDIG (%.2f)", c.maxY))
            touch.append(f.maxY == n.panelTop ? "Fenster ganzzahlig darüber" : "FENSTER NICHT AN PANELTOP")
            touch.append(abs(f.midX - n.midX) < 1 ? "auf Notch-Mitte" : "NICHT MITTIG ZUR NOTCH")
            let aux = n.leftArea(in: scr).intersection(c).isEmpty && n.rightArea(in: scr).intersection(c).isEmpty
            touch.append(aux ? "nichts neben der Notch" : "NICHT FREI NEBEN DER NOTCH")
            let ok = f == e && !touch.contains { $0.contains("NICHT") } && (ov(s, "position") as? String) == pos.rawValue
                && (ov(s, "notchWidthPoints") as? Double ?? 0) > 0
            check("Position \(pos.rawValue): Panel unter der Notch", ok,
                  String(format: "Panel %.0f,%.0f %.0f×%.0f, Notch %.1f…%.1f unten %.2f (%.1f pt hoch) – %@", f.minX, f.minY, f.width, f.height,
                         n.minX, n.maxX, n.bottomY, n.height, touch.joined(separator: ", ")))
            return
        }
        if pos.edgeX == 1 { touch.append(abs(f.maxX - scr.maxX) < 0.5 ? "rechts" : "RECHTS FEHLT") }
        if pos.edgeX == -1 { touch.append(abs(f.minX - scr.minX) < 0.5 ? "links" : "LINKS FEHLT") }
        if pos.edgeY == 1 { touch.append(abs(f.maxY - scr.maxY) < 0.5 ? "oben" : "OBEN FEHLT") }
        if pos.edgeY == -1 { touch.append(abs(f.minY - scr.minY) < 0.5 ? "unten" : "UNTEN FEHLT") }
        if pos.edgeX == 0 { touch.append(abs(f.midX - scr.midX) < 1 ? "waagrecht mittig" : "NICHT MITTIG") }
        if pos.edgeY == 0 { touch.append(abs(f.midY - scr.midY) < 1 ? "senkrecht mittig" : "NICHT MITTIG") }
        let ok = f == e && !touch.contains { $0.contains("FEHLT") || $0.contains("NICHT") } && (ov(s, "position") as? String) == pos.rawValue
        check("Position \(pos.rawValue): Panel an Kante/Ecke des Bildschirms", ok,
              String(format: "Panel %.0f,%.0f %.0f×%.0f, Bildschirm %.0f,%.0f %.0f×%.0f – %@", f.minX, f.minY, f.width, f.height,
                     scr.minX, scr.minY, scr.width, scr.height, touch.joined(separator: ", ")))
    }

    /// Hüllrechteck aller Symbole liegt vollständig im Panel (freie Seite, nichts abgeschnitten).
    private func checkSymbolsInside(_ name: String) {
        let sim = overlay.sim, b = sim.symbolBox, hw = sim.halfWidth, hh = sim.halfHeight
        let ok = b.minX >= -hw && b.maxX <= hw && b.minY >= -hh && b.maxY <= hh
        check("Position \(overlay.position.rawValue): \(name) – Symbolbereich vollständig im Panel", ok,
              String(format: "Symbole x %.2f…%.2f, y %.2f…%.2f, Panel ±%.2f × ±%.2f", b.minX, b.maxX, b.minY, b.maxY, hw, hh))
    }

    // MARK: Ablauf

    func start() {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        if options.scriptedPointer {
            // Der Test ersetzt die echte Maus durch einen geskripteten Zeiger (Standard: weit außerhalb).
            overlay.scriptedPointer = { [weak self] in self?.pointer ?? OverlayController.ScriptedPointer(x: -500, y: -500, down: false) }
        }
        after(0.8) { [weak self] in self?.phaseStart() }
    }

    private func phaseStart() {
        let s = snapshot("start-verborgen")
        check("Start: Fenster nicht sichtbar", bool(s, "windowVisible") == false)
        check("Start: MTKView pausiert", bool(s, "viewPaused") == true)
        check("Start: noch kein draw()-Aufruf", int(s, "drawCallbacks") == 0, "drawCallbacks = \(int(s, "drawCallbacks"))")
        check("Start: kein Command-Buffer", int(s, "commandBuffersCommitted") == 0)
        check("Start: Audio-Engine aus", (s["audioEngineRunning"] as? Bool) == false)
        check("Start: kein eigener whisper-server", (s["whisperOwnProcessRunning"] as? Bool) == false)
        check("Start: keine globalen Hotkey-Monitore", (s["globalHotkeyMonitorsInstalled"] as? Bool) == false)
        if options.moveTest && options.scriptedPointer { runMove() } else { runMain() }
    }

    // MARK: Umziehen (nur `--umziehtest`)

    /// Gegenüberliegende Position (Ecke -> diagonal gegenüber, Kantenmitte -> gegenüberliegende Kantenmitte).
    private static func opposite(_ p: OverlayPosition) -> OverlayPosition {
        OverlayPosition.allCases.first { $0.edgeX == -p.edgeX && $0.edgeY == -p.edgeY }!
    }
    private var moveInfo: [String: Any] = [:]
    private func rectArray(_ r: NSRect) -> [Double] { [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)] }

    /// Lauf U: erst weit OHNE ⌥ ziehen (bleibt elastisch, kein Lösen), dann Kopf mit gehaltener ⌥-Taste greifen und zur
    /// gegenüberliegenden Kante/Ecke ziehen (Ziel-Marke), ⌥ vor der Maustaste loslassen (Umziehen bleibt), absetzen (Einrasten,
    /// kein Speichern im Grafiktest), zweiter Zug mit ⌥ erst mitten im Ziehen und Abbruch (Esc-Weg), Abtauchen + Ruhe.
    private func runMove() {
        // Nur die Einstellungen DIESER Instanz (im Testlauf rein im Speicher) – nie die echten Defaults.
        let storedBefore = app.settingsDefaultsForTest.string(forKey: PositionSetting.key)
        let start = overlay.position, goalPos = GrafikTest.opposite(start)
        app.startDemo(talk: 60, think: 0)
        var goal = NSPoint.zero, head = (x: 0.0, y: 0.0), origin = NSRect.zero, screen = NSRect.zero
        func client(_ g: NSPoint) -> (x: Double, y: Double) { (Double(g.x - origin.minX), Double(origin.maxY - g.y)) }
        let n = 30
        // Vorlauf: weit (420 pt) Richtung Bildmitte ziehen OHNE ⌥ -> bleibt elastisches Dehnen, löst sich nie.
        var head0 = (x: 0.0, y: 0.0)
        let far = 420.0, dir0: (x: Double, y: Double) = {
            let v = (x: -Double(start.edgeX), y: Double(start.edgeY))   // Fenster-y nach unten
            let l = hypot(v.x, v.y)
            return l > 0 ? (v.x / l, v.y / l) : (0, 1)
        }()
        after(0.9) { [weak self] in
            guard let self = self else { return }
            head0 = self.headClient
            self.pointer = .init(x: head0.x, y: head0.y, down: false)
        }
        after(1.0) { [weak self] in self?.pointer?.down = true }
        for k in 1...n {
            after(1.0 + 0.03 * Double(k)) { [weak self] in
                let a = far * Double(k) / Double(n)
                self?.pointer = .init(x: head0.x + dir0.x * a, y: head0.y + dir0.y * a, down: true)
            }
        }
        after(1.0 + 0.03 * Double(n) + 0.3) { [weak self] in
            guard let self = self else { return }
            let s = self.snapshot("umziehen-ohne-option")
            self.capture("umziehen-0-ohne-option")
            self.check("Umziehen: weites Ziehen (\(Int(far)) pt) OHNE ⌥ bleibt elastisch, löst nichts",
                       self.bool(s, "moving") == false && self.int(s, "moveStarts") == 0 && self.overlay.sim.pointerDown
                       && self.overlay.position == start && self.bool(s, "moveMarkerVisible") == false && self.int(s, "optionDragSignals") == 0,
                       "moveStarts = \(self.int(s, "moveStarts")), gegriffen \(self.overlay.sim.pointerDown)")
            self.pointer?.down = false
        }
        after(1.0 + 0.03 * Double(n) + 0.5) { [weak self] in self?.pointer = nil }
        let T = 2.6   // danach: Umziehen mit ⌥
        after(T + 0.9) { [weak self] in
            guard let self = self else { return }
            origin = self.overlay.contentFrame
            screen = NSScreen.screens.first { $0.frame.intersects(origin) }?.frame ?? origin
            head = self.headClient
            goal = NSPoint(x: goalPos.edgeX == 1 ? screen.maxX - screen.width * 0.1 : (goalPos.edgeX == -1 ? screen.minX + screen.width * 0.1 : screen.midX + 30),
                           y: goalPos.edgeY == 1 ? screen.maxY - screen.height * 0.1 : (goalPos.edgeY == -1 ? screen.minY + screen.height * 0.1 : screen.midY - 30))
            self.pointer = .init(x: head.x, y: head.y, down: false, optionDown: true)   // ⌥ schon beim Anfassen gehalten
            self.moveInfo["bildschirm"] = self.rectArray(screen)
            self.moveInfo["panelVorher"] = self.rectArray(origin)
        }
        after(T + 1.0) { [weak self] in self?.pointer?.down = true }
        var capturedStretch = false, capturedPlopp = false
        for k in 1...n {
            after(T + 1.0 + 0.04 * Double(k)) { [weak self] in
                guard let self = self else { return }
                let g = client(goal), a = Double(k) / Double(n)
                let x = head.x + (g.x - head.x) * a, y = head.y + (g.y - head.y) * a
                self.pointer = .init(x: x, y: y, down: true, optionDown: true)
                let pulled = hypot(x - head.x, y - head.y)
                if !capturedStretch && pulled > BubbleSim.moveThreshold * 520 / 6 - 20 { capturedStretch = true; self.capture("umziehen-1-gedehnt") }
                if !capturedPlopp && pulled > BubbleSim.moveThreshold * 520 / 6 + 25 { capturedPlopp = true; self.capture("umziehen-2-geloest") }
            }
        }
        after(T + 1.0 + 0.04 * Double(n) + 0.45) { [weak self] in
            guard let self = self else { return }
            let s = self.snapshot("umziehen-ziel")
            let target = self.ov(s, "moveTarget") as? String ?? "?"
            self.check("Umziehen: mit ⌥ gezogen -> gelöst, Umzieh-Modus aktiv", self.bool(s, "moving") == true && self.int(s, "moveStarts") == 1
                       && self.int(s, "optionDragSignals") == 1, "moveStarts = \(self.int(s, "moveStarts")), optionDragSignals = \(self.int(s, "optionDragSignals"))")
            self.check("Umziehen: Ziel-Vorschau zeigt \(goalPos.rawValue) (Zeiger \(Int(goal.x)),\(Int(goal.y)))",
                       target.hasPrefix(goalPos.rawValue + "@") && self.bool(s, "moveMarkerVisible") == true, "moveTarget = \(target)")
            self.check("Umziehen: Figur abgetaucht, Overlay bleibt bis zum Loslassen wach",
                       self.simDouble(s, "showAmount") < 0.2 && self.bool(s, "viewPaused") == false && self.bool(s, "windowVisible") == true,
                       String(format: "showAmount = %.3f", self.simDouble(s, "showAmount")))
            if let img = self.overlay.debugMarkerSnapshot(), let mf = self.overlay.moveMarkerFrame {
                let url = self.outDir.appendingPathComponent("umziehen-marke.png")
                if let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, img, nil)
                    CGImageDestinationFinalize(dest)
                }
                self.moveInfo["marke"] = self.rectArray(mf)
                self.moveInfo["zeiger"] = [Double(goal.x), Double(goal.y)]
                let nt = goalPos == .obenMitte ? self.notchOf(screen) : nil
                // Mit Notch: Marke mittig an der Notch-Unterkante, oben hart beschnitten (nichts in der Menüleiste).
                // Sichtbarer Clip endet exakt an der Notch-Unterkante; im Marken-Bild (2×) kein deckendes Pixel darüber.
                let mc = self.overlay.moveMarkerContentFrame ?? mf
                let above = nt.map { GrafikTest.opaquePixelsAbove(img, frame: mf, y: $0.bottomY) } ?? 0
                let notchOK = nt.map { mc.maxY <= $0.bottomY + 1e-6 && $0.bottomY - mc.maxY < 0.5 && abs(mc.midX - $0.midX) < 1 && above == 0 } ?? true
                self.check("Umziehen: Ziel-Marke an der Ziel-Kante/-Ecke", notchOK && mf.intersects(OverlayController.targetFrame(in: screen, position: goalPos, notch: nt)),
                           "Marke \(Int(mf.minX)),\(Int(mf.minY)) \(Int(mf.width))×\(Int(mf.height))" + (nt.map { String(format: ", sichtbar bis %.2f, Notch-Unterkante %.2f, Notch-Mitte %.0f, Pixel darüber %d", mc.maxY, $0.bottomY, $0.midX, above) } ?? ""))
            }
            self.pointer = .init(x: self.pointer?.x ?? 0, y: self.pointer?.y ?? 0, down: true, optionDown: false)   // ⌥ vor der Maustaste los
        }
        after(T + 1.0 + 0.04 * Double(n) + 0.55) { [weak self] in
            guard let self = self else { return }
            self.check("Umziehen: ⌥ vor der Maustaste losgelassen -> Umzieh-Modus bleibt bis zum Absetzen", self.overlay.isMoving && self.overlay.moveMarkerVisible)
            self.pointer?.down = false   // loslassen
        }
        let rel = T + 1.0 + 0.04 * Double(n) + 0.55
        after(rel + 0.25) { [weak self] in self?.capture("umziehen-3-eingerastet") }
        after(rel + 0.9) { [weak self] in
            guard let self = self else { return }
            self.capture("umziehen-4-angekommen")
            let s = self.snapshot("umziehen-eingerastet")
            let want = OverlayController.targetFrame(in: screen, position: goalPos, notch: self.notchOf(screen))
            self.moveInfo["panelNachher"] = self.rectArray(self.overlay.windowFrame)
            self.moveInfo["von"] = start.rawValue
            self.moveInfo["nach"] = goalPos.rawValue
            self.check("Umziehen: Loslassen rastet \(goalPos.rawValue) ein (Panel an Kante/Ecke)",
                       self.overlay.position == goalPos && self.overlay.windowFrame == want && self.int(s, "moveCommits") == 1,
                       "Panel \(self.overlay.windowFrame), Ziel \(want)")
            self.check("Umziehen: Figur wächst dort heraus, Marke und Esc-Monitore weg",
                       self.simDouble(s, "showAmount") > 0.8 && self.bool(s, "moveMarkerVisible") == false && self.bool(s, "escMonitorsInstalled") == false)
            self.check("Umziehen: Grafiktest speichert nichts (Position in den Einstellungen der Instanz unverändert, Speicher-Defaults)",
                       self.app.settingsDefaultsForTest.string(forKey: PositionSetting.key) == storedBefore
                       && self.app.settingsDefaultsForTest is MemoryDefaults,
                       "gespeichert: \(storedBefore ?? "nichts (Standard)")")
            // Zweiter Zug zurück zur Ausgangsstelle, dann Abbruch (gleicher Weg wie die Esc-Taste): Position bleibt.
            origin = self.overlay.contentFrame
            head = self.headClient
            goal = NSPoint(x: start.edgeX == 1 ? screen.maxX - 40 : (start.edgeX == -1 ? screen.minX + 40 : screen.midX),
                           y: start.edgeY == 1 ? screen.maxY - 40 : (start.edgeY == -1 ? screen.minY + 40 : screen.midY))
            self.pointer = .init(x: head.x, y: head.y, down: false)
        }
        after(rel + 1.0) { [weak self] in self?.pointer?.down = true }
        // Zweiter Zug: ⌥ erst während des Ziehens dazu (ab dem 10. Schritt) – löst ab da aus.
        var movedBeforeOption = false
        for k in 1...n {
            after(rel + 1.0 + 0.04 * Double(k)) { [weak self] in
                guard let self = self else { return }
                let g = client(goal), a = Double(k) / Double(n)
                if k == 10 { movedBeforeOption = self.overlay.isMoving }
                self.pointer = .init(x: head.x + (g.x - head.x) * a, y: head.y + (g.y - head.y) * a, down: true, optionDown: k >= 10)
            }
        }
        after(rel + 1.0 + 0.04 * 9.5) { [weak self] in
            guard let self = self else { return }
            self.check("Umziehen: zweiter Zug ohne ⌥ (erste Schritte) löst noch nicht", !self.overlay.isMoving && self.overlay.sim.pointerDown)
        }
        let esc = rel + 1.0 + 0.04 * Double(n) + 0.3
        after(esc) { [weak self] in
            guard let self = self else { return }
            let was = self.overlay.isMoving
            let consumed = self.overlay.consumeEscapeForMove()
            self.check("Umziehen: ⌥ erst während des Ziehens gedrückt -> löst aus", was && !movedBeforeOption && self.int(self.snapshot("umziehen-option-spaet"), "moveStarts") == 2)
            self.check("Umziehen: Esc bricht ab (Position bleibt \(goalPos.rawValue))", was && consumed && !self.overlay.isMoving && self.overlay.position == goalPos
                       && !self.overlay.moveMarkerVisible, "moveCancels = \(self.int(self.snapshot("umziehen-esc"), "moveCancels"))")
        }
        after(esc + 0.2) { [weak self] in self?.pointer?.down = false }
        after(esc + 0.4) { [weak self] in self?.pointer = nil }
        after(esc + 0.8) { [weak self] in
            guard let self = self else { return }
            self.app.cancelDemo()
            self.waitHidden(timeout: 4, "Lauf U") {
                self.after(0.3) {
                    let a = self.snapshot("verborgen-ua")
                    self.after(2.0) {
                        let b = self.snapshot("verborgen-ub")
                        self.checkQuiet("Ruhe U", a, b, seconds: 2.0)
                        self.check("Ruhe U: keine Ziel-Marke, keine Esc-Monitore", self.bool(b, "moveMarkerVisible") == false && self.bool(b, "escMonitorsInstalled") == false)
                        self.finish()
                    }
                }
            }
        }
    }

    /// Lauf 1: Plappern -> Nachdenken -> Abtauchen -> Ruhephase mit Zählervergleich.
    private func runMain() {
        let P = options.talkSeconds, N = options.thinkSeconds
        app.startDemo(talk: P, think: N)
        after(0.12) { [weak self] in self?.capture("auftauchen") }
        for (i, f) in [0.28, 0.45, 0.62, 0.80].enumerated() {
            after(P * f) { [weak self] in self?.capture("plappern-\(i + 1)") }
        }
        after(P * 0.9) { [weak self] in
            guard let self = self else { return }
            let s = self.snapshot("plappern")
            self.check("Plappern: Zustand recording, Fenster sichtbar, View läuft",
                       (s["phase"] as? String) == "recording" && self.bool(s, "windowVisible") == true && self.bool(s, "viewPaused") == false)
            self.check("Plappern: Frames werden gerendert", self.int(s, "renderedFrames") > 30, "renderedFrames = \(self.int(s, "renderedFrames"))")
            self.checkPlacement(s)
        }
        if N > 0 {
            after(P + min(0.25, N * 0.3)) { [weak self] in self?.capture("nachdenken-uebergang") }
            after(P + N * 0.55) { [weak self] in self?.capture("nachdenken-1") }
            after(P + N * 0.9) { [weak self] in
                guard let self = self else { return }
                self.capture("nachdenken-2")
                let s = self.snapshot("nachdenken")
                let sim = self.ov(s, "sim") as? [String: Any]
                self.check("Nachdenken: Zustand transcribing, Figur sichtbar",
                           (s["phase"] as? String) == "transcribing" && self.bool(s, "windowVisible") == true)
                self.check("Nachdenken: Denk-Ausdruck aktiv, kein Lip-Sync",
                           ((sim?["think"] as? Double) ?? 0) > 0.8 && ((sim?["talk"] as? Double) ?? 1) < 0.02,
                           "think = \(sim?["think"] ?? "?"), talk = \(sim?["talk"] ?? "?")")
            }
        }
        after(P + N + 0.10) { [weak self] in self?.capture("abtauchen-1") }
        after(P + N + 0.22) { [weak self] in self?.capture("abtauchen-2") }
        after(P + N) { [weak self] in
            guard let self = self else { return }
            self.waitHidden(timeout: 4, "Lauf 1") {
                // Einen Moment warten, damit zuletzt eingereichte Command-Buffer sicher gezählt sind.
                self.after(0.3) {
                    let a = self.snapshot("verborgen-1a")
                    self.after(self.options.quietSeconds) {
                        let b = self.snapshot("verborgen-1b")
                        self.checkQuiet("Ruhe 1", a, b, seconds: self.options.quietSeconds)
                        self.runEdgeCases()
                    }
                }
            }
        }
    }

    /// Lauf 2: schnelles Start/Stopp, erneute Aktivierung während des Abtauchens, elastisches Ziehen, Abbruch.
    private func runEdgeCases() {
        app.startDemo(talk: 60, think: 0)
        after(0.15) { [weak self] in self?.app.cancelDemo() }                      // Stopp fast sofort
        after(0.30) { [weak self] in self?.app.startDemo(talk: 60, think: 0) }     // wieder an
        after(0.40) { [weak self] in self?.app.cancelDemo() }
        after(0.45) { [weak self] in self?.app.startDemo(talk: 60, think: 0) }
        after(0.50) { [weak self] in self?.app.cancelDemo() }
        after(0.55) { [weak self] in self?.app.startDemo(talk: 60, think: 0) }     // bleibt jetzt an

        // Gezielte Reaktivierung mitten im Abtauchen: darf weder verbergen noch hängen bleiben.
        var hidesBefore = -1
        after(1.30) { [weak self] in
            guard let self = self else { return }
            let s = self.snapshot("vor-reaktivierung")
            hidesBefore = self.int(s, "hideCount")
            self.check("Randfälle: nach schnellem Start/Stopp sichtbar und aktiv",
                       (s["phase"] as? String) == "recording" && (self.ov(s, "presence") as? String) == "visible" && self.bool(s, "viewPaused") == false,
                       "wakeCount = \(self.int(s, "wakeCount")), hideCount = \(hidesBefore)")
            self.app.cancelDemo()
        }
        after(1.45) { [weak self] in
            guard let self = self else { return }
            let s = self.snapshot("im-abtauchen")
            self.check("Randfälle: Abtauchen läuft (presence = diving)", (self.ov(s, "presence") as? String) == "diving")
            self.capture("im-abtauchen")
            self.app.startDemo(talk: 60, think: 0)
        }
        after(1.75) { [weak self] in
            guard let self = self else { return }
            let s = self.snapshot("nach-reaktivierung")
            self.check("Randfälle: Reaktivierung während des Abtauchens ohne Verbergen",
                       self.int(s, "hideCount") == hidesBefore && (self.ov(s, "presence") as? String) == "visible" && self.bool(s, "windowVisible") == true,
                       "hideCount \(hidesBefore) -> \(self.int(s, "hideCount"))")
        }

        let head = headClient, drag = dragVector
        if options.scriptedPointer {
            // Zeiger auf den Kopf, greifen, Richtung Bildmitte ziehen (unten rechts: nach oben links), halten, loslassen.
            after(2.4) { [weak self] in self?.pointer = .init(x: head.x, y: head.y, down: false) }
            after(2.6) { [weak self] in self?.pointer = .init(x: head.x, y: head.y, down: true) }
            for step in 1...10 {
                after(2.6 + 0.04 * Double(step)) { [weak self] in
                    let k = Double(step) / 10
                    self?.pointer = .init(x: head.x + drag.x * k, y: head.y + drag.y * k, down: true)
                }
            }
            after(3.5) { [weak self] in
                guard let self = self else { return }
                self.capture("ziehen-gehalten")
                let s = self.snapshot("ziehen")
                let sim = self.ov(s, "sim") as? [String: Any]
                self.check("Ziehen: Griff aktiv, Fenster nimmt Maus an",
                           (sim?["pointerDown"] as? Bool) == true && self.bool(s, "windowIgnoresMouse") == false)
            }
            after(3.7) { [weak self] in self?.pointer = .init(x: head.x + drag.x, y: head.y + drag.y, down: false) }
            after(3.82) { [weak self] in self?.capture("ziehen-losgelassen") }
            after(4.1) { [weak self] in self?.pointer = nil }
        }
        after(4.4) { [weak self] in
            guard let self = self else { return }
            self.app.cancelDemo()   // Abbruch
            self.waitHidden(timeout: 4, "Lauf 2") {
                self.after(0.3) {
                    let a = self.snapshot("verborgen-2a")
                    self.after(2.0) {
                        let b = self.snapshot("verborgen-2b")
                        self.checkQuiet("Ruhe 2", a, b, seconds: 2.0)
                        self.check("Lauf 2: jedes Aufwachen endet verborgen", self.int(b, "wakeCount") == self.int(b, "hideCount"),
                                   "wakeCount = \(self.int(b, "wakeCount")), hideCount = \(self.int(b, "hideCount"))")
                        self.check("Lauf 2: Render-Ziele je Aufwachen höchstens einmal angelegt",
                                   self.int(b, "targetAllocations") <= self.int(b, "wakeCount") && self.int(b, "targetAllocations") > 0,
                                   "targetAllocations = \(self.int(b, "targetAllocations")), wakeCount = \(self.int(b, "wakeCount"))")
                        self.check("Lauf 2: kein Frame ohne Drawable verworfen", self.int(b, "skippedNoDrawable") == 0,
                                   "skippedNoDrawable = \(self.int(b, "skippedNoDrawable"))")
                        self.runExpressions()
                    }
                }
            }
        }
    }

    /// Lauf 3: Schreien -> Flüstern -> Grübeln (Grübelkringel) -> "Aha!" -> Abtauchen + Ruhe.
    private func runExpressions() {
        let tour = AppDelegate.expressionTour
        let tS = tour[0].seconds, tW = tour[1].seconds, tT = tour[2].seconds
        app.startDemo(steps: tour, outcome: .aha)
        for (i, f) in [0.35, 0.62, 0.88].enumerated() {
            after(tS * f) { [weak self] in self?.capture("schreien-\(i + 1)", edge: true) }
        }
        after(tS * 0.9) { [weak self] in
            guard let self = self else { return }
            let s = self.snapshot("schreien")
            let anger = self.simDouble(s, "anger"), radius = self.simDouble(s, "headRadius")
            self.check("Schreien: Wut-Ausdruck aktiv (anger > 0,85)", anger > 0.85, String(format: "anger = %.3f", anger))
            self.check("Schreien: Kopf deutlich größer (+25…32 %)", radius > 0.78 * 1.24 && radius < 0.78 * 1.33,
                       String(format: "Kopfradius %.3f (Basis 0,780, +%.0f %%)", radius, (radius / 0.78 - 1) * 100))
            self.checkSymbolsInside("Schreien")
            self.check("Schreien: Symbol-Pass läuft (Wut-Dampf/Ader)", (self.simValue(s, "symbolsActive") as? Bool) == true && self.int(s, "symbolFrames") > 0,
                       "symbolFrames = \(self.int(s, "symbolFrames"))")
        }
        after(tS + tW * 0.82) { [weak self] in
            guard let self = self else { return }
            self.capture("fluestern", edge: true)
            let s = self.snapshot("fluestern")
            let w = self.simDouble(s, "whisper"), a = self.simDouble(s, "anger")
            self.check("Flüstern: Flüster-Ausdruck aktiv, Wut abgeklungen", w > 0.7 && a < 0.12, String(format: "whisper = %.3f, anger = %.3f", w, a))
        }
        after(tS + tW + tT * 0.45) { [weak self] in self?.capture("gruebeln-1", edge: true) }
        after(tS + tW + tT * 0.92) { [weak self] in
            guard let self = self else { return }
            self.capture("gruebeln-2", edge: true)
            let s = self.snapshot("gruebeln")
            self.checkSymbolsInside("Grübeln")
            self.check("Grübeln: Denk-Ausdruck + Grübelkringel, kein Lip-Sync",
                       self.simDouble(s, "think") > 0.85 && self.simDouble(s, "talk") < 0.02 && (self.simValue(s, "symbolsActive") as? Bool) == true,
                       String(format: "think = %.3f, talk = %.3f", self.simDouble(s, "think"), self.simDouble(s, "talk")))
        }
        let end = tS + tW + tT
        after(end + 0.09) { [weak self] in self?.capture("aha-1", edge: true) }
        after(end + 0.20) { [weak self] in
            guard let self = self else { return }
            self.capture("aha-2", edge: true)
            let s = self.snapshot("aha")
            self.check("Aha: Reaktion läuft, Figur noch oben", (self.simValue(s, "reaction") as? String) == "aha" && self.simDouble(s, "aha") > 0.5 && self.bool(s, "windowVisible") == true,
                       String(format: "aha = %.3f, phase = %@", self.simDouble(s, "aha"), (s["phase"] as? String) ?? "?"))
        }
        after(end + 0.42) { [weak self] in self?.capture("aha-abtauchen") }
        after(end) { [weak self] in
            guard let self = self else { return }
            self.waitHidden(timeout: 4, "Lauf 3 (Aha)") {
                self.after(0.3) {
                    let a = self.snapshot("verborgen-3a")
                    self.after(1.5) {
                        let b = self.snapshot("verborgen-3b")
                        self.checkQuiet("Ruhe 3", a, b, seconds: 1.5)
                        self.check("Ruhe 3: Ausdruck zurückgesetzt", self.simDouble(b, "anger") == 0 && self.simDouble(b, "aha") == 0 && abs(self.simDouble(b, "headRadius") - 0.78) < 1e-9)
                        self.runConfused()
                    }
                }
            }
        }
    }

    /// Lauf 4: Plappern -> Grübeln -> "Hä?" (leeres Ergebnis); ein neues Diktat bricht die Reaktion sofort ab.
    private func runConfused() {
        let tour = AppDelegate.confusedTour
        let end = tour.reduce(0) { $0 + $1.seconds }
        app.startDemo(steps: tour, outcome: .confused)
        after(end + 0.14) { [weak self] in self?.capture("hae-1", edge: true) }
        after(end + 0.34) { [weak self] in
            guard let self = self else { return }
            self.capture("hae-2", edge: true)
            let s = self.snapshot("hae")
            self.checkSymbolsInside("Hä?")
            self.check("Hä?: Reaktion läuft, Figur noch oben", (self.simValue(s, "reaction") as? String) == "confused" && self.simDouble(s, "confused") > 0.5 && self.bool(s, "windowVisible") == true,
                       String(format: "confused = %.3f", self.simDouble(s, "confused")))
        }
        after(end + 0.48) { [weak self] in
            guard let self = self else { return }
            // Neues "Diktat" mitten in der Reaktion: muss sie sofort beenden (gleicher Weg wie setDrive(.speaking)).
            self.app.startDemo(talk: 1.0, think: 0)
            let s = self.snapshot("hae-abbruch")
            self.check("Hä?: neues Diktat bricht die Reaktion sofort ab",
                       (self.simValue(s, "reaction") as? String) == "keine" && (s["phase"] as? String) == "recording" && (self.ov(s, "presence") as? String) == "visible",
                       "reaction = \(self.simValue(s, "reaction") ?? "?")")
            // Schon der erste Frame des neuen Diktats: kein altes Fragezeichen, kein Funke, keine Reaktions-Mimik.
            self.check("Hä?: Reaktions-Gewichte sofort 0, keine Reaktions-Symbole",
                       self.simDouble(s, "confused") == 0 && self.simDouble(s, "aha") == 0 && (self.simValue(s, "symbolsActive") as? Bool) == false,
                       String(format: "confused = %.4f, aha = %.4f, symbolsActive = %@", self.simDouble(s, "confused"), self.simDouble(s, "aha"),
                              "\(self.simValue(s, "symbolsActive") ?? "?")"))
            self.capture("hae-abbruch-neues-diktat")
            self.waitHidden(timeout: 5, "Lauf 4 (Hä?)") {
                self.after(0.3) {
                    let a = self.snapshot("verborgen-4a")
                    self.after(1.5) {
                        let b = self.snapshot("verborgen-4b")
                        self.checkQuiet("Ruhe 4", a, b, seconds: 1.5)
                        self.check("Gesamt: jedes Aufwachen endet verborgen", self.int(b, "wakeCount") == self.int(b, "hideCount"),
                                   "wakeCount = \(self.int(b, "wakeCount")), hideCount = \(self.int(b, "hideCount"))")
                        self.runEdgePreview()
                    }
                }
            }
        }
    }

    /// Lauf 5: Dauer-Vorschau am echten Bildschirmrand (Umschalter in „Figur & Aussehen“). Bleibt sichtbar (kein Abtauchen nach
    /// Sekunden), Ausdrücke kehren ins ruhige Plappern zurück; Fenster zu, Ruhezustand und Umschalter aus beenden sofort.
    private func runEdgePreview() {
        func state(_ s: [String: Any]) -> String {
            "Phase \(s["phase"] ?? "?"), \(ov(s, "presence") ?? "?"), Dauer-Vorschau \(s["edgePreviewActive"] ?? "?"), Demo-Timer \(s["demoTimersPending"] ?? "?")"
        }
        func showing(_ s: [String: Any]) -> Bool {
            (s["phase"] as? String) == "recording" && (ov(s, "presence") as? String) == "visible" && bool(s, "windowVisible") == true
                && (s["edgePreviewActive"] as? Bool) == true
        }
        app.setEdgePreview(true)
        after(0.4) { [weak self] in self?.capture("dauervorschau-an") }
        after(6.0) { [weak self] in
            guard let self = self else { return }
            let s = self.snapshot("dauervorschau-6s")
            self.check("Dauer-Vorschau: nach 6 s (länger als jede Kurz-Demo) noch sichtbar, kein Abtauchen, keine Demo-Timer",
                       showing(s) && (s["demoTimersPending"] as? Int) == 0, state(s))
            self.app.playEdgeExpression(.schreien)
        }
        after(7.2) { [weak self] in
            guard let self = self else { return }
            let s = self.snapshot("dauervorschau-schreien")
            self.capture("dauervorschau-schreien")
            self.check("Dauer-Vorschau: Ausdruck „Schreien“ spielt an der echten Figur", showing(s) && self.simDouble(s, "anger") > 0.5,
                       String(format: "anger = %.2f", self.simDouble(s, "anger")))
        }
        after(10.4) { [weak self] in
            guard let self = self else { return }
            let s = self.snapshot("dauervorschau-nach-ausdruck")
            self.check("Dauer-Vorschau: nach dem Ausdruck zurück ins ruhige Plappern, Figur bleibt sichtbar", showing(s)
                       && (s["demoTimersPending"] as? Int) == 0 && self.simDouble(s, "anger") < 0.2, state(s))
            // Einstellungsfenster schließen (gleicher Rückruf wie windowWillClose -> onClose)
            self.app.settingsWindowDidClose()
            let c = self.snapshot("dauervorschau-fenster-zu")
            self.check("Dauer-Vorschau: Schließen des Einstellungsfensters beendet sofort", (c["edgePreviewActive"] as? Bool) == false
                       && (c["phase"] as? String) == "hidden", state(c))
            self.waitHidden(timeout: 4, "Lauf 5 (Fenster zu)") {
                self.app.setEdgePreview(true)
                self.after(1.0) {
                    let on = self.snapshot("dauervorschau-wieder-an")
                    self.check("Dauer-Vorschau: erneut eingeschaltet sichtbar", showing(on), state(on))
                    // Ruhezustand (gleiche Mitteilung wie macOS, nur an diesen Prozess)
                    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
                    let sl = self.snapshot("dauervorschau-ruhezustand")
                    self.check("Dauer-Vorschau: Ruhezustand beendet sofort", (sl["edgePreviewActive"] as? Bool) == false
                               && (sl["phase"] as? String) == "hidden", state(sl))
                    self.after(0.6) {
                        self.app.setEdgePreview(true)
                        self.after(1.0) {
                            let on2 = self.snapshot("dauervorschau-dritter-start")
                            self.check("Dauer-Vorschau: nach dem Ruhezustand wieder einschaltbar", showing(on2), state(on2))
                            self.app.setEdgePreview(false)
                            let off = self.snapshot("dauervorschau-aus")
                            self.check("Dauer-Vorschau: Umschalter aus beendet sofort", (off["edgePreviewActive"] as? Bool) == false
                                       && (off["phase"] as? String) == "hidden", state(off))
                            self.waitHidden(timeout: 4, "Lauf 5 (Umschalter aus)") {
                                self.after(0.3) {
                                    let a = self.snapshot("verborgen-5a")
                                    self.after(1.5) {
                                        let b = self.snapshot("verborgen-5b")
                                        self.checkQuiet("Ruhe 5 (nach Dauer-Vorschau)", a, b, seconds: 1.5)
                                        self.check("Gesamt nach Dauer-Vorschau: jedes Aufwachen endet verborgen", self.int(b, "wakeCount") == self.int(b, "hideCount"),
                                                   "wakeCount = \(self.int(b, "wakeCount")), hideCount = \(self.int(b, "hideCount"))")
                                        self.finish()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func finish() {
        overlay.renderer.flushCaptures()
        overlay.scriptedPointer = nil
        let fm = FileManager.default
        let missing = frames.filter { !fm.fileExists(atPath: outDir.appendingPathComponent($0).path) }
        check("Frame-Ausgaben geschrieben", missing.isEmpty, missing.isEmpty ? "\(frames.count) PNG" : "fehlen: \(missing.joined(separator: ", "))")
        for f in edgeFrames where !missing.contains(f) {
            let r = edgeClear(f)
            check("Nicht abgeschnitten: \(f)", r.ok, r.detail)
        }
        // LAB Notch (nur `--notch` bzw. echtes Notch-Display bei oben-mitte): Körperansatz in ALLEN Figur-Frames
        // (Auftauchen, Plappern, Nachdenken, Ziehen, Schreien, Abtauchen …) innerhalb der Notch-Breite.
        if overlay.position == .obenMitte, let nt = overlay.currentNotch {
            var widest: (String, CGFloat, CGFloat) = ("", 0, 0), bad: [String] = []
            // Umziehtest: nur die Frames nach dem Einrasten (davor saß das Panel woanders).
            let measured = frames.filter { !options.moveTest || $0.contains("eingerastet") || $0.contains("angekommen") }
            for f in measured where !missing.contains(f) {
                guard let t = topRowSpan(f, panel: overlay.contentFrame) else { bad.append(f); continue }
                if t.count == 0 { continue }
                if t.minX < nt.minX || t.maxX > nt.maxX { bad.append(f) }
                if t.maxX - t.minX > widest.2 - widest.1 { widest = (f, t.minX, t.maxX) }
            }
            check("Notch: Körperansatz in allen \(measured.count) Frames innerhalb der Notch", bad.isEmpty,
                  String(format: "breitester Ansatz %.1f pt (%@) bei Notch-Breite %.0f pt%@", widest.2 - widest.1, widest.0, nt.width,
                         bad.isEmpty ? "" : "; außerhalb: " + bad.joined(separator: ", ")))
        }
        let ok = !checks.contains { ($0["ok"] as? Bool) != true }
        let report: [String: Any] = [
            "ok": ok,
            "time": ISO8601DateFormatter().string(from: Date()),
            "pid": Int(getpid()),
            "options": ["plappern": options.talkSeconds, "nachdenken": options.thinkSeconds, "ruhe": options.quietSeconds, "geskripteterZeiger": options.scriptedPointer,
                        "position": overlay.position.rawValue],
            "position": overlay.position.rawValue,
            "notch": overlay.currentNotch.map { ["minX": Double($0.minX), "maxX": Double($0.maxX), "bottomY": Double($0.bottomY), "height": Double($0.height)] } ?? [:],
            "checks": checks,
            "frames": frames,
            "randgepruefteFrames": edgeFrames,
            "umziehen": moveInfo,
            "snapshots": snapshots
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: outDir.appendingPathComponent("grafiktest-bericht.json"))
        }
        print("Grafiktest [\(overlay.position.rawValue)] \(ok ? "BESTANDEN" : "NICHT BESTANDEN") (\(checks.filter { ($0["ok"] as? Bool) == true }.count)/\(checks.count)) – Bericht: \(outDir.appendingPathComponent("grafiktest-bericht.json").path)")
        if !options.stay {
            fflush(stdout)
            app.cleanup()
            exit(ok ? 0 : 1)
        }
    }
}

// MARK: - Freie 3D-Stile: maschinelle Prüfung und Retina-Belegbögen (`--freistiltest --daten <tmp> --ausgabe <tmp>`)

/// Rendert die sieben freien Stile offscreen mit dem echten BubbleRenderer (Metal, Retina 2×), prüft jedes Frame maschinell
/// (0 NaN/Inf, vormultipliziert, 0 gedeckte Randpixel, nichtleer, Unterschied Stille → Sprechen → Schreien) und schreibt
/// 5 Belegbögen plus `freistiltest-bericht.json` nach `--ausgabe`. Exit 0 = alles grün.
enum FreeStyleTest {
    private struct Metrics {
        var width = 0, height = 0, covered = 0, edge = 0, rgbOverAlpha = 0, hdrNonFinite = 0, ms = 0.0
        /// Abstand (Pixel) zwischen äußerstem gedecktem Pixel und der projizierten Grenzkugel (< 2 = Anschnitt).
        var boundMargin = 0.0
        var topo = Topology()
        var image: CGImage?
        var bytes: [UInt8] = []
    }
    /// Pixel-Topologie einer Silhouette (Alpha-Schwelle 13 von 255): Innenlöcher = transparente Pixel (Alpha < 13), die von
    /// keinem der 4 Bildränder aus erreichbar sind (4-Nachbarschaft); Komponenten = zusammenhängende gedeckte Gebiete (Alpha ≥ 13,
    /// 8-Nachbarschaft); Hauptanteil = Fläche der größten Komponente / gedeckte Fläche; Kern = gedeckter Anteil einer Scheibe
    /// (Radius 4 % der Feldseite) um die Figurmitte (Bildmitte): reißt die Mitte auf, fällt er ab.
    struct Topology {
        var holes = 0, holeRegions = 0, components = 0, mainShare = 1.0, core = 1.0
        var json: [String: Any] { ["holes": holes, "holeRegions": holeRegions, "components": components,
                                   "mainShare": (mainShare * 10000).rounded() / 10000, "core": (core * 10000).rounded() / 10000] }
    }
    static let topoAlpha: UInt8 = 13
    /// Topologie aus RGBA-Bytes (Zeilen oben -> unten, 4 Byte je Pixel, Alpha an Stelle 3).
    static func topology(_ bytes: [UInt8], w: Int, h: Int) -> Topology {
        var t = Topology()
        guard w > 2, h > 2, bytes.count == w * h * 4 else { return t }
        let n = w * h
        var solid = [Bool](repeating: false, count: n)
        for i in 0..<n { solid[i] = bytes[i * 4 + 3] >= topoAlpha }
        // 1. Außenraum: Flutfüllung transparenter Pixel von allen Bildrändern (4-Nachbarschaft)
        var outside = [Bool](repeating: false, count: n)
        var stack: [Int] = []
        stack.reserveCapacity(n / 4)
        func seed(_ i: Int) { if !solid[i] && !outside[i] { outside[i] = true; stack.append(i) } }
        for x in 0..<w { seed(x); seed((h - 1) * w + x) }
        for y in 0..<h { seed(y * w); seed(y * w + w - 1) }
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            if x > 0 { seed(i - 1) }
            if x < w - 1 { seed(i + 1) }
            if y > 0 { seed(i - w) }
            if y < h - 1 { seed(i + w) }
        }
        // 2. Innenlöcher (Pixel und zusammenhängende Loch-Gebiete)
        var seen = [Bool](repeating: false, count: n)
        for i in 0..<n where !solid[i] && !outside[i] && !seen[i] {
            t.holeRegions += 1
            seen[i] = true; stack.append(i)
            while let j = stack.popLast() {
                t.holes += 1
                let x = j % w, y = j / w
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                    let xx = x + dx, yy = y + dy
                    guard xx >= 0, yy >= 0, xx < w, yy < h else { continue }
                    let k = yy * w + xx
                    if !solid[k] && !outside[k] && !seen[k] { seen[k] = true; stack.append(k) }
                }
            }
        }
        // 3. Gedeckte Komponenten (8-Nachbarschaft)
        var total = 0, biggest = 0
        for i in 0..<n where solid[i] && !seen[i] {
            t.components += 1
            var size = 0
            seen[i] = true; stack.append(i)
            while let j = stack.popLast() {
                size += 1
                let x = j % w, y = j / w
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let xx = x + dx, yy = y + dy
                        guard xx >= 0, yy >= 0, xx < w, yy < h else { continue }
                        let k = yy * w + xx
                        if solid[k] && !seen[k] { seen[k] = true; stack.append(k) }
                    }
                }
            }
            total += size; biggest = max(biggest, size)
        }
        t.mainShare = total > 0 ? Double(biggest) / Double(total) : 0
        // 4. Kern-Scheibe um die Bildmitte
        let cr = Double(w) * 0.04, cx = Double(w) / 2, cy = Double(h) / 2
        var inDisc = 0, cov = 0
        for y in max(0, Int(cy - cr))...min(h - 1, Int(cy + cr)) {
            for x in max(0, Int(cx - cr))...min(w - 1, Int(cx + cr)) {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                guard dx * dx + dy * dy <= cr * cr else { continue }
                inDisc += 1
                if solid[y * w + x] { cov += 1 }
            }
        }
        t.core = inDisc > 0 ? Double(cov) / Double(inDisc) : 0
        return t
    }
    /// Topologie aller gerenderten Frames je Stil (Bögen 01–05, Stufen 06, Sequenzen 07).
    private static var topoFrames: [FigureStyle: [(tag: String, topo: Topology)]] = [:]
    private static var checks: [[String: Any]] = []
    private static var growthReport: [[String: Any]] = []
    private static var frames: [[String: Any]] = []
    private static var failed = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        checks.append(["name": name, "ok": ok, "detail": detail])
        if !ok { failed += 1 }
        print("\(ok ? "OK  " : "FEHLER") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }

    static func run(_ options: LaunchOptions) -> Int32 {
        guard let out = options.outputDir else {
            FileHandle.standardError.write("--freistiltest braucht --ausgabe <ordner>\n".data(using: .utf8)!)
            return 64
        }
        do { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) } catch {
            FileHandle.standardError.write("Ausgabeordner nicht anlegbar: \(error)\n".data(using: .utf8)!)
            return 66
        }
        // `--daten` gehört dem Aufrufer: vorher vorhandene Einträge (auch gleichnamige wie „bauch-datei.txt“) bleiben bytegleich.
        // Eigene Testobjekte entstehen ausschließlich in einem frisch erzeugten, eindeutigen Unterordner, der am Ende als
        // einziges wieder entfernt wird (Inventar mit SHA-256 vorher/nachher als eigene Prüfung).
        let dataRoot = options.dataDir ?? out.appendingPathComponent("daten", isDirectory: true)
        let dataBefore = dataInventory(dataRoot, excluding: nil)
        guard let device = MTLCreateSystemDefaultDevice(),
              let url = Bundle.main.url(forResource: "Shaders", withExtension: "metal"),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let renderer = try? BubbleRenderer(device: device, shaderSource: source) else {
            FileHandle.standardError.write("Kein Metal-Gerät oder Renderer nicht anlegbar\n".data(using: .utf8)!)
            return 69
        }
        print("FREISTILTEST: \(device.name), Panel \(Int(FreeBubbleSim.panelSide(for: .medium))) pt (Mittel), Retina 2×")
        checkModel()
        checkPalettes()
        checkSimRobustness()
        let compiled = renderer.waitForFreeStyles()
        let path = renderer.freeRenderPath
        check("Shader der freien Stile übersetzt (eigene Einheit, lazy)", compiled, String(format: "%.0f ms, Fehler: %@", path.stats.compileMs, path.stats.lastError ?? "keiner"))
        check("Klassischer Pfad ohne freie Ziele: vor dem ersten freien Frame keine Szene/Bloom-Ziele", !path.hasTargets && path.stats.targetAllocations == 0)
        let reflected = path.readyPipelines?.reflectedUniformBytes
        check("FreeBubbleUniforms: Swift-MemoryLayout = Metal-Reflexion = \(FreeBubbleUniforms.vec4Count) × float4",
              MemoryLayout<FreeBubbleUniforms>.size == FreeBubbleUniforms.byteSize && MemoryLayout<FreeBubbleUniforms>.stride == FreeBubbleUniforms.byteSize
                && MemoryLayout<FreeBubbleUniforms>.alignment == 16 && reflected == FreeBubbleUniforms.byteSize,
              "Swift \(MemoryLayout<FreeBubbleUniforms>.size) B (Ausrichtung \(MemoryLayout<FreeBubbleUniforms>.alignment)), Metal \(reflected.map(String.init) ?? "?") B")
        check("FreeFinalUniforms: 32 Byte", MemoryLayout<FreeFinalUniforms>.size == 32)
        guard compiled else { return finish(out) }

        FlatStyleTest.run(renderer, out) { check($0, $1, $2) }
        sheetStyles(renderer, out)
        sheetMoods(renderer, out)
        sheetColors(renderer, out)
        sheetRefraction(renderer, out)
        sheetFlower(renderer, out)
        checkVoiceChannel()
        checkTimbreChannel()
        growthPhases(renderer, out)
        growthSequences(renderer, out)
        let pegel = audioToImage(renderer, out)
        checkGrowthCurve(renderer, pegel: pegel)
        checkPreviewDemo(renderer)
        phoneSheet(renderer, out)
        plosiveControl(renderer, out)
        speechFilmstrip(renderer, out)
        checkTopology()
        for style in [FigureStyle.velvetFlower, .berryCluster] { checkAttachment(renderer, style: style) }
        checkStyleThumbnails(renderer)
        checkZeroIdle(renderer)
        let s = path.stats
        check("Offscreen-Ziele sind temporär (keine gehaltenen Ziele nach den Bögen)", !path.hasTargets, "Allokationen \(s.targetAllocations), Offscreen-Frames \(s.offscreenFrames)")
        if let scratch = makeScratchDir(in: dataRoot) {
            checkAppIntegration(renderer, data: scratch)
            let removed = removeScratchDir(scratch, in: dataRoot)
            let dataAfter = dataInventory(dataRoot, excluding: nil)
            let changed = Set(dataBefore.keys).union(dataAfter.keys).filter { dataBefore[$0] != dataAfter[$0] }.sorted()
            check("--daten: \(dataBefore.count) vorhandene Einträge bytegleich (SHA-256), nur der eigene Testordner angelegt und wieder entfernt",
                  removed && changed.isEmpty, "Testordner \(scratch.lastPathComponent) entfernt \(removed)"
                    + (changed.isEmpty ? "" : ", verändert: \(changed.prefix(6))"))
        } else {
            check("--daten: eigener, frischer Testordner anlegbar", false, dataRoot.path)
        }
        return finish(out)
    }

    // MARK: Datenordner des Aufrufers schützen

    /// Frischer, eindeutiger Unterordner `freistiltest-<UUID>` (nie ein vorhandener: Anlegen ohne Zwischenordner scheitert,
    /// falls es ihn schon gibt). Der `--daten`-Ordner selbst wird höchstens angelegt, nie geleert.
    static func makeScratchDir(in root: URL) -> URL? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let dir = root.appendingPathComponent("freistiltest-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            return dir
        } catch {
            FileHandle.standardError.write("Testordner in --daten nicht anlegbar: \(error)\n".data(using: .utf8)!)
            return nil
        }
    }

    /// Entfernt ausschließlich den selbst angelegten Testordner (direktes Kind von `root`, Name `freistiltest-<UUID>`).
    static func removeScratchDir(_ dir: URL, in root: URL) -> Bool {
        let name = dir.lastPathComponent
        guard dir.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
              name.hasPrefix("freistiltest-"), UUID(uuidString: String(name.dropFirst("freistiltest-".count))) != nil else { return false }
        do { try FileManager.default.removeItem(at: dir) } catch { return false }
        return !FileManager.default.fileExists(atPath: dir.path)
    }

    /// Inventar eines Ordners: relativer Pfad -> SHA-256 (Dateien), „Ordner“ bzw. „Link -> Ziel“. Folgt keinen Links.
    static func dataInventory(_ root: URL, excluding skip: URL?) -> [String: String] {
        let fm = FileManager.default
        var result: [String: String] = [:]
        let base = root.standardizedFileURL.path
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []) else { return result }
        for case let u as URL in e {
            let path = u.standardizedFileURL.path
            if let skip, path == skip.standardizedFileURL.path { e.skipDescendants(); continue }
            let rel = path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if v?.isSymbolicLink == true {
                result[rel] = "Link -> " + ((try? fm.destinationOfSymbolicLink(atPath: u.path)) ?? "?")
            } else if v?.isDirectory == true {
                result[rel] = "Ordner"
            } else if let d = try? Data(contentsOf: u) {
                result[rel] = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
            } else {
                result[rel] = "unlesbar"
            }
        }
        return result
    }

    private static func finish(_ out: URL) -> Int32 {
        let report: [String: Any] = ["ok": failed == 0, "failed": failed, "checks": checks, "frames": frames, "growth": growthReport, "timbre": timbreReport,
                                     "time": ISO8601DateFormatter().string(from: Date())]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appendingPathComponent("freistiltest-bericht.json"))
        }
        print("freistiltest: \(failed == 0 ? "OK" : "FEHLGESCHLAGEN") (\(checks.count - failed)/\(checks.count))")
        return failed == 0 ? 0 : 1
    }

    // MARK: Modell, Farben, Robustheit

    private static func checkModel() {
        let flags = FigureStyle.allCases.map { s in
            "\(s.rawValue):\(s.isFreeFloating ? "F" : "-")\(s.usesBackdropCapture ? "B" : "-")\(s.supportsBellyTray ? "T" : "-")\(s.supportsBezelShadow ? "S" : "-")\(s.hasFace ? "G" : "-")\(s.shaderVariantIndex)"
        }.joined(separator: " ")
        let ok = FigureStyle.allCases.filter(\.isFreeFloating) == FigureStyle.freeStyles
            && FigureStyle.allCases.filter(\.hasOwnColors) == FigureStyle.flatStyles
            && FigureStyle.freeStyles.map(\.shaderVariantIndex) == Array(0...4) + [6, 8] && FigureStyle.classic.shaderVariantIndex == -1
            && FigureStyle.allCases.filter(\.usesBackdropCapture) == [.refraction] && FigureStyle.allCases.filter(\.supportsBellyTray) == [.classic]
            && FigureStyle.allCases.filter(\.supportsBezelShadow) == [.classic] && FigureStyle.allCases.filter(\.hasFace) == [.classic, .velvetFlower]
        check("FigureStyle: 8 Stile, Eigenschaften und Shader-Varianten", ok, flags)
        let d = MemoryDefaults()
        let st = FigureStyleSetting(defaults: d, restricted: false)
        var styleOK = st.stored == .classic
        for style in FigureStyle.freeStyles + [.classic] {
            styleOK = styleOK && st.set(style) && st.stored == style
        }
        for removed in ["unknown-style", "retired-style"] {
            d.set(removed, forKey: FigureStyleSetting.key)
            check("FigureStyleSetting: gespeicherter Stil „\(removed)“ fällt auf Klassisch zurück",
                  FigureStyle.parse(removed) == nil && st.stored == .classic
                      && d.object(forKey: FigureStyleSetting.key) as? String == removed)
        }
        d.set("quatsch", forKey: FigureStyleSetting.key); styleOK = styleOK && st.stored == .classic
        d.set(3, forKey: FigureStyleSetting.key); styleOK = styleOK && st.stored == .classic
        let locked = FigureStyleSetting(defaults: d, restricted: true)
        styleOK = styleOK && !locked.set(.neonGel) && locked.stored == .classic
        check("FigureStyleSetting: Standard klassisch, Speichern, Ungültiges -> klassisch, gesperrt speichert nie", styleOK)
        let ps = FreePositionSetting(defaults: d, restricted: false)
        var posOK = ps.stored == .standard && FreePosition.standard == FreePosition(x: 0.84, y: 0.22)
        posOK = posOK && ps.set(FreePosition(x: 0.3, y: 0.7)) && ps.stored == FreePosition(x: 0.3, y: 0.7)
        posOK = posOK && FreePosition(x: .nan, y: .infinity) == .standard && FreePosition(x: 2, y: -1) == FreePosition(x: 1, y: 0)
        d.set(Double.nan, forKey: FreePositionSetting.keyX); posOK = posOK && ps.stored == .standard
        d.set("x", forKey: FreePositionSetting.keyX); posOK = posOK && ps.stored == .standard
        posOK = posOK && ps.reset() && ps.stored == .standard && d.object(forKey: FreePositionSetting.keyX) == nil
        let vis = CGRect(x: 0, y: 25, width: 1512, height: 920), panel = CGSize(width: 471, height: 471)
        let c = FreePosition(x: 0.84, y: 0.22).center(in: vis, panelSize: panel)
        let back = FreePosition.from(center: c, in: vis, panelSize: panel)
        posOK = posOK && abs(back.x - 0.84) < 1e-9 && abs(back.y - 0.22) < 1e-9
            && c.x - panel.width / 2 >= vis.minX && c.x + panel.width / 2 <= vis.maxX && c.y - panel.height / 2 >= vis.minY
        check("FreePosition/-Setting: Standard (0,84 | 0,22), Klemmen, NaN/Inf, Zurücksetzen, Panel bleibt im visibleFrame", posOK,
              String(format: "Mitte (%.0f, %.0f) pt", c.x, c.y))
        let sides = FigureSize.allCases.map { Int(FreeBubbleSim.panelSide(for: $0)) }
        check("Panelgröße skaliert mit FigureSize (0,78 / 1,00 / 1,22)", sides[0] < sides[1] && sides[1] < sides[2], "\(sides) pt")
    }

    private static let customs = [CustomBubbleColor(hex: "#8B5CF6")!, CustomBubbleColor(hex: "#7A4A2A")!]

    private static func checkPalettes() {
        var bad = 0, hueMiss: [String] = []
        let extra = [CustomBubbleColor(hex: "#808080")!, CustomBubbleColor(hex: "#000000")!, CustomBubbleColor(hex: "#FFFFFF")!]
        for style in FigureStyle.sculptedStyles {
            for id in 0...6 {
                for custom in (id == 6 ? customs + extra : [nil]) {
                    let p = FreeBubblePalette.colors(colorIndex: id, customColor: custom, style: style)
                    if p.count != 5 || p.contains(where: { v in (0..<4).contains { !v[$0].isFinite || v[$0] < 0 || v[$0] > 1 } }) { bad += 1 }
                    let base = FreeBubblePalette.oklch(fromSRGB: FreeBubblePalette.baseColor(colorIndex: id, customColor: custom))
                    guard base.y > 0.06, p.count == 5 else { continue }
                    let lead = p[style == .neonGel || style == .refraction ? 0 : 1]
                    let lab = FreeBubblePalette.oklab(fromLinear: SIMD3(Double(lead.x), Double(lead.y), Double(lead.z)))
                    var h = atan2(lab.z, lab.y) * 180 / .pi; if h < 0 { h += 360 }
                    let dh = abs((h - base.z + 540).truncatingRemainder(dividingBy: 360) - 180)
                    if dh > 30 { hueMiss.append("\(style.rawValue)/\(id)\(custom.map { " " + $0.hex } ?? ""): \(Int(dh))°") }
                }
            }
        }
        check("Farb-Harmonien: 5 Slots, endlich, in [0, 1] für 5 freie 3D-Stile × 6 feste + 5 Wunschfarben", bad == 0, "\(bad) fehlerhaft")
        check("Farb-Harmonien tragen die Wunschfarbe (Leitfarbe ≤ 30° vom Grundton)", hueMiss.isEmpty, hueMiss.joined(separator: ", "))
    }

    private static func checkSimRobustness() {
        var ok = true
        for style in FigureStyle.freeStyles {
            let sim = FreeBubbleSim(style: style, seed: 3)
            sim.setState(.speaking)
            for i in 0..<240 {
                let v = [Double.nan, .infinity, -.infinity, 1e9, -5][i % 5]
                if i % 2 == 0 {
                    sim.setInput(level: v, syllable: v, bass: v, mid: v, high: v, anger: v, whisper: v, loudness: v)
                } else {
                    sim.setVoice(FreeVoiceInput(loudness: v, bass: v, mid: v, high: v, whisper: v, syllable: v, phrase: v, rms: v, anger: v))
                }
                sim.setDragVelocity(x: v, y: -v)
                sim.step(i % 7 == 0 ? .nan : 1.0 / 60)
                if i % 40 == 0 { sim.poke() }
            }
            if style.isFlat {
                let uniforms = sim.flatUniforms(pixelScale: .nan, center: (100, 100))
                let finite = withUnsafeBytes(of: uniforms) { $0.bindMemory(to: Float.self).allSatisfy(\.isFinite) }
                ok = ok && finite && sim.visibleExtentPoints < FreeBubbleSim.panelSide(for: sim.size) / 2
                continue
            }
            let u = sim.uniforms(colorIndex: 3, customColor: nil, pixelScale: .nan, center: (100, 100), targetSize: (200, 200), backdrop: nil)
            ok = ok && u.allFinite && sim.bound <= sim.boundLimit + 1e-9
        }
        check("Simulation NaN/Inf-sicher (Eingänge, dt, Zug, Antippen) und Grenzkugel im Limit", ok)
    }

    // MARK: Simulation & Rendern

    private static func kind(_ m: FreeBubbleSim.Mood) -> FreeVoiceScript.Kind {
        switch m { case .speak: return .speak; case .whisper: return .whisper; case .shout: return .shout; case .think: return .think; case .silent: return .silent }
    }

    /// Deterministischer Zustand: Vorlauf, danach das Frame mit der stärksten Bewegung (Sprechen/Schreien) im Fenster.
    private static func simulate(_ style: FigureStyle, _ mood: FreeBubbleSim.Mood, size: FigureSize = .medium) -> FreeBubbleSim {
        func make() -> (FreeBubbleSim, FreeVoiceScript) {
            let s = FreeBubbleSim(style: style, seed: 7)
            s.size = size
            s.setState(mood == .think ? .thinking : mood == .silent ? .listening : .speaking)
            return (s, FreeVoiceScript(kind: kind(mood), seed: 11))
        }
        func advance(_ s: FreeBubbleSim, _ v: inout FreeVoiceScript) {
            let x = v.signals(1.0 / 60)
            if mood != .think { s.setVoice(x) }
            s.step(1.0 / 60)
        }
        let warm = 150, window = (mood == .speak || mood == .shout || mood == .whisper) ? 90 : 0
        var (s, v) = make()
        for _ in 0..<warm { advance(s, &v) }
        guard window > 0 else { return s }
        var best = 0, bestScore = -1.0
        for i in 0..<window {
            advance(s, &v)
            let d = s.debugSummary
            let score = (d["voice"] as? Double ?? 0) + (d["growth"] as? Double ?? 0) + (d["bound"] as? Double ?? 0) * 0.3
            if score > bestScore { bestScore = score; best = i }
        }
        (s, v) = make()
        for _ in 0..<(warm + best + 1) { advance(s, &v) }
        return s
    }

    private static func render(_ r: BubbleRenderer, _ sim: FreeBubbleSim, color: Int = 3, custom: CustomBubbleColor? = nil,
                               size: FigureSize = .medium, backdrop: RenderBackdrop? = nil, scale: Double = 2, tag: String) -> Metrics {
        var m = Metrics()
        let t0 = CFAbsoluteTimeGetCurrent()
        let img = r.renderFreeOffscreen(sim: sim, style: sim.style, colorIndex: color, customColor: custom, size: size, backdrop: backdrop,
                                        pixelScale: scale) { rgba, _, _ in m.hdrNonFinite = rgba.reduce(0) { $0 + ($1.isFinite ? 0 : 1) } }
        m.ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        guard let img, let data = img.dataProvider?.data else {
            check("Frame \(tag) gerendert", false)
            return m
        }
        m.image = img
        m.width = img.width; m.height = img.height
        let p = CFDataGetBytePtr(data)!, row = img.bytesPerRow
        m.bytes = [UInt8](repeating: 0, count: m.width * m.height * 4)
        var maxR2 = 0.0
        let half = (Double(m.width) / 2, Double(m.height) / 2)
        for y in 0..<m.height {
            for x in 0..<m.width {
                let o = y * row + x * 4, b = p[o], g = p[o + 1], rr = p[o + 2], a = p[o + 3]
                let k = (y * m.width + x) * 4
                m.bytes[k] = rr; m.bytes[k + 1] = g; m.bytes[k + 2] = b; m.bytes[k + 3] = a
                if a > 0 {
                    m.covered += 1
                    if x == 0 || y == 0 || x == m.width - 1 || y == m.height - 1 { m.edge += 1 }
                    let dx = Double(x) + 0.5 - half.0, dy = Double(y) + 0.5 - half.1
                    maxR2 = max(maxR2, dx * dx + dy * dy)
                }
                if rr > a || g > a || b > a { m.rgbOverAlpha += 1 }
            }
        }
        // 0.4.1: Stille ist bewusst klein (~¼ der Fläche von 0.4.0) – „nichtleer“ heißt jetzt ≥ 1 % des Panels.
        let minCover = Int(Double(m.width * m.height) * 0.01)
        let R = sim.bound, z = FreeBubbleSim.camZ
        let boundPx = R > 0 && R < z ? R * z / (z * z - R * R).squareRoot() * sim.pointsPerUnit * scale : 0
        // 2D hat keine projizierte Grenzkugel. Hier begrenzt der ins Panel einbeschriebene Kreis das Motiv.
        let radius = sim.style.isFlat ? min(half.0, half.1) : boundPx
        m.boundMargin = radius - maxR2.squareRoot()
        m.topo = topology(m.bytes, w: m.width, h: m.height)
        topoFrames[sim.style, default: []].append((tag, m.topo))
        let ok = m.hdrNonFinite == 0 && m.rgbOverAlpha == 0 && m.edge == 0 && m.covered > minCover && m.boundMargin >= 2
        frames.append(["frame": tag, "size": "\(m.width)x\(m.height)", "covered": m.covered, "edge": m.edge, "rgbOverAlpha": m.rgbOverAlpha,
                       "hdrNonFinite": m.hdrNonFinite, "boundMargin": (m.boundMargin * 10).rounded() / 10, "ms": (m.ms * 10).rounded() / 10, "ok": ok,
                       "topology": m.topo.json, "sim": sim.debugSummary])
        if !ok {
            check("Frame \(tag)", false, "NaN/Inf \(m.hdrNonFinite), RGB>A \(m.rgbOverAlpha), Randpixel \(m.edge), gedeckt \(m.covered) (min \(minCover)), Abstand Grenzkugel \(String(format: "%.1f", m.boundMargin)) px")
        }
        return m
    }

    private static func meanDiff(_ a: Metrics, _ b: Metrics) -> Double {
        guard a.bytes.count == b.bytes.count, !a.bytes.isEmpty else { return 0 }
        var s = 0
        for i in 0..<a.bytes.count { s += abs(Int(a.bytes[i]) - Int(b.bytes[i])) }
        return Double(s) / Double(a.bytes.count)
    }

    // MARK: Hintergründe

    fileprivate enum Backdrop { case studioDark, studioLight, codeDark, windowLight, splitContrast, neutralLight }

    fileprivate static func drawBackdrop(_ ctx: CGContext, _ kind: Backdrop, _ rect: CGRect) {
        ctx.saveGState()
        ctx.clip(to: rect)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        func grad(_ a: [CGFloat], _ b: [CGFloat]) {
            let g = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: a[0], green: a[1], blue: a[2], alpha: 1),
                                                         CGColor(srgbRed: b[0], green: b[1], blue: b[2], alpha: 1)] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(g, startCenter: CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.1), startRadius: 0,
                                   endCenter: CGPoint(x: rect.midX, y: rect.midY), endRadius: max(rect.width, rect.height) * 0.75, options: .drawsAfterEndLocation)
        }
        switch kind {
        case .studioDark: grad([0.16, 0.18, 0.22], [0.07, 0.08, 0.10])
        case .studioLight: grad([1.0, 0.996, 0.98], [0.93, 0.92, 0.90])
        case .neutralLight: grad([0.97, 0.965, 0.955], [0.90, 0.895, 0.88])
        case .splitContrast:
            let halves = rect.divided(atDistance: rect.width / 2, from: .minXEdge)
            for (area, background) in [(halves.slice, Backdrop.codeDark), (halves.remainder, .windowLight)] {
                ctx.saveGState()
                ctx.clip(to: area)
                drawBackdrop(ctx, background, rect)
                ctx.restoreGState()
            }
        case .codeDark, .windowLight:
            let dark = kind == .codeDark
            ctx.setFillColor(dark ? CGColor(srgbRed: 0.09, green: 0.105, blue: 0.137, alpha: 1) : CGColor(srgbRed: 0.97, green: 0.97, blue: 0.965, alpha: 1))
            ctx.fill(rect)
            let lineH = 26.0, colors: [CGColor] = dark
                ? [CGColor(srgbRed: 0.97, green: 0.45, blue: 0.62, alpha: 1), CGColor(srgbRed: 0.42, green: 0.85, blue: 0.95, alpha: 1),
                   CGColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: 1), CGColor(srgbRed: 0.98, green: 0.82, blue: 0.40, alpha: 1)]
                : [CGColor(srgbRed: 0.16, green: 0.17, blue: 0.20, alpha: 1), CGColor(srgbRed: 0.15, green: 0.42, blue: 0.85, alpha: 1),
                   CGColor(srgbRed: 0.45, green: 0.46, blue: 0.50, alpha: 1)]
            var y = rect.maxY - 30, i = 0
            while y > rect.minY {
                var x = rect.minX + 24 + Double(i % 4) * 20
                for j in 0..<(3 + i % 4) {
                    let w = 40.0 + Double((i * 37 + j * 53) % 120)
                    ctx.setFillColor(colors[(i + j) % colors.count])
                    ctx.fill(CGRect(x: x, y: y, width: w, height: 9))
                    x += w + 14
                    if x > rect.maxX { break }
                }
                if !dark && i % 7 == 3 {   // UI-Leiste mit Knopf
                    ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.86, blue: 0.88, alpha: 1))
                    ctx.fill(CGRect(x: rect.minX, y: y - 8, width: rect.width, height: 2))
                    ctx.setFillColor(CGColor(srgbRed: 0.18, green: 0.48, blue: 0.95, alpha: 1))
                    ctx.fill(CGRect(x: rect.maxX - 150, y: y - 4, width: 110, height: 22))
                }
                y -= lineH; i += 1
            }
        }
        ctx.restoreGState()
    }

    private static func backdropImage(_ kind: Backdrop, side: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        drawBackdrop(ctx, kind, CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()
    }

    // MARK: Bögen

    private struct Cell { let image: CGImage?; let backdrop: Backdrop; let label: String; var crop: Double = 1; var box: CGRect? = nil }

    /// Raster aus Zellen (Zeilen × Spalten), je Zelle Hintergrund + Figur (+ dünner Panelrahmen bei voller Zelle), Beschriftung.
    private static func writeSheet(_ cells: [[Cell]], title: String, cellPx: Int, to url: URL) {
        let pad = 28, labelH = 54, titleH = 92
        let cols = cells.map(\.count).max() ?? 1, rows = cells.count
        let W = pad + cols * (cellPx + pad), H = titleH + rows * (cellPx + labelH + pad) + pad
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.setFillColor(CGColor(srgbRed: 0.965, green: 0.96, blue: 0.95, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        text(ctx, title, at: CGPoint(x: pad, y: H - 60), size: 38, bold: true)
        for (ri, row) in cells.enumerated() {
            for (ci, cell) in row.enumerated() {
                let x = pad + ci * (cellPx + pad), y = H - titleH - (ri + 1) * (cellPx + labelH + pad) + labelH
                let rect = CGRect(x: x, y: y, width: cellPx, height: cellPx)
                drawBackdrop(ctx, cell.backdrop, rect)
                if let img = cell.image {
                    let full = Double(cellPx) * cell.crop   // Ausschnitt: Bild in Originalgröße, mittig beschnitten
                    ctx.saveGState(); ctx.clip(to: rect)
                    ctx.interpolationQuality = .high
                    ctx.draw(img, in: CGRect(x: Double(x) + (Double(cellPx) - full) / 2, y: Double(y) + (Double(cellPx) - full) / 2, width: full, height: full))
                    ctx.restoreGState()
                }
                if cell.crop == 1 {
                    ctx.setStrokeColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.55, alpha: 0.45)); ctx.setLineWidth(2)
                    ctx.stroke(rect.insetBy(dx: 1, dy: 1))
                }
                if let b = cell.box, let img = cell.image, img.width > 0 {   // Ausdehnung (Bildpixel, oben links) -> Zelle
                    let k = Double(cellPx) / Double(img.width)
                    let r = CGRect(x: Double(x) + b.minX * k, y: Double(y) + Double(cellPx) - b.maxY * k, width: b.width * k, height: b.height * k)
                    ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 0.82, blue: 0.25, alpha: 0.85)); ctx.setLineWidth(2)
                    ctx.setLineDash(phase: 0, lengths: [10, 7]); ctx.stroke(r); ctx.setLineDash(phase: 0, lengths: [])
                }
                text(ctx, cell.label, at: CGPoint(x: x + 4, y: y - 38), size: 26, bold: false)
            }
        }
        guard let img = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil)
        let ok = CGImageDestinationFinalize(dest)
        check("Belegbogen \(url.lastPathComponent) geschrieben", ok, "\(W)×\(H) px")
    }

    private static func text(_ ctx: CGContext, _ s: String, at p: CGPoint, size: CGFloat, bold: Bool) {
        let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
        let attr = NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                               NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0.17, green: 0.17, blue: 0.19, alpha: 1)])
        let line = CTLineCreateWithAttributedString(attr)
        ctx.textPosition = p
        CTLineDraw(line, ctx)
    }

    private static func name(_ s: FigureStyle) -> String { s.names.de }

    private static func sheetStyles(_ r: BubbleRenderer, _ out: URL) {
        var dark: [Cell] = [], light: [Cell] = []
        for style in FigureStyle.freeStyles {
            let sim = simulate(style, .speak)
            let side = Int((FreeBubbleSim.panelSide(for: .medium) * 2).rounded())
            let bdD = style == .refraction ? backdropImage(.studioDark, side: side).flatMap { RenderBackdrop.fromImage($0, queue: r.queue) } : nil
            let bdL = style == .refraction ? backdropImage(.studioLight, side: side).flatMap { RenderBackdrop.fromImage($0, queue: r.queue) } : nil
            let d = render(r, sim, backdrop: bdD, tag: "01 \(style.rawValue) dunkel sprechen")
            let l = render(r, sim, backdrop: bdL, tag: "01 \(style.rawValue) hell sprechen")
            dark.append(Cell(image: d.image, backdrop: .studioDark, label: "\(name(style)) · dunkel · \(String(format: "%.0f ms", d.ms))"))
            light.append(Cell(image: l.image, backdrop: .studioLight, label: "\(name(style)) · hell"))
        }
        writeSheet([dark, light], title: "Freie Stile · Sprechen · Metal Retina 2× · Panel \(Int(FreeBubbleSim.panelSide(for: .medium))) pt",
                   cellPx: Int((FreeBubbleSim.panelSide(for: .medium) * 2).rounded()), to: out.appendingPathComponent("01-alle-7-stile-sprechen.png"))
    }

    private static func sheetMoods(_ r: BubbleRenderer, _ out: URL) {
        var rows: [[Cell]] = [[], [], []]
        let side = Int((FreeBubbleSim.panelSide(for: .medium) * 2).rounded())
        for style in FigureStyle.freeStyles {
            let bd = style == .refraction ? backdropImage(.studioDark, side: side).flatMap { RenderBackdrop.fromImage($0, queue: r.queue) } : nil
            let ms = [FreeBubbleSim.Mood.silent, .speak, .shout].map { mood in render(r, simulate(style, mood), backdrop: bd, tag: "02 \(style.rawValue) \(mood.rawValue)") }
            let d1 = meanDiff(ms[0], ms[1]), d2 = meanDiff(ms[1], ms[2])
            check("\(name(style)): Stille → Sprechen → Schreien sichtbar verschieden, 0 Randpixel",
                  d1 > 0.4 && d2 > 0.4 && ms.allSatisfy { $0.edge == 0 },
                  String(format: "Ø|Δ| %.2f / %.2f, Randpixel %d", d1, d2, ms.map(\.edge).reduce(0, +)))
            // 3D: Wachstum der Silhouette. Bei 2D zählt stattdessen die integrierte Deckkraft (FlatStyleTest),
            // da selbst fast transparente Lichtausläufer als volle Silhouettenpixel zählen würden.
            if !style.isFlat {
                let ratio = Double(ms[2].covered) / Double(max(1, ms[0].covered))
                let shoutSpeak = Double(ms[2].covered) / Double(max(1, ms[1].covered))
                check("\(name(style)): Schreien bläht auf", ratio >= 1.5 && shoutSpeak >= 1.3,
                      String(format: "Fläche Schreien/Stille %.2f×, Schreien/Sprechen %.2f×", ratio, shoutSpeak))
            }
            for (i, m) in ms.enumerated() {
                let label = ["Stille", "Sprechen", "Schreien"][i]
                rows[i].append(Cell(image: m.image, backdrop: .studioDark, label: "\(name(style)) · \(label) · \(String(format: "%.1f%%", Double(m.covered) * 100 / Double(max(1, m.width * m.height))))"))
            }
        }
        writeSheet(rows, title: "Stille · Sprechen · Schreien (Fläche in % des Panels, Rahmen = Panelrand: 0 gedeckte Randpixel)",
                   cellPx: side, to: out.appendingPathComponent("02-schreien-und-stille.png"))
    }

    private static func sheetColors(_ r: BubbleRenderer, _ out: URL) {
        let ids: [(Int, CustomBubbleColor?, String)] = [(3, nil, "Lava"), (1, nil, "Kobalt"), (2, nil, "Sonnengelb"), (0, nil, "Mint"),
                                                        (4, nil, "SlimeGrün"), (5, nil, "Himbeere"), (6, customs[0], customs[0].hex), (6, customs[1], customs[1].hex)]
        let side = Int((FreeBubbleSim.panelSide(for: .medium) * 2).rounded())
        let crop = 1.7, cellPx = Int(Double(side) / crop)
        var rows: [[Cell]] = []
        for style in FigureStyle.sculptedStyles {
            let sim = simulate(style, .speak)
            let bd = style == .refraction ? backdropImage(.neutralLight, side: side).flatMap { RenderBackdrop.fromImage($0, queue: r.queue) } : nil
            rows.append(ids.map { id, custom, label in
                let m = render(r, sim, color: id, custom: custom, backdrop: bd, tag: "03 \(style.rawValue) \(label)")
                return Cell(image: m.image, backdrop: .neutralLight, label: "\(name(style)) · \(label)", crop: crop)
            })
        }
        writeSheet(rows, title: "6 feste Farben + 2 Wunschfarben über alle 5 freien 3D-Stile (Sprechen, Ausschnitt)", cellPx: cellPx,
                   to: out.appendingPathComponent("03-farben-und-wunschfarbe.png"))
    }

    private static func sheetRefraction(_ r: BubbleRenderer, _ out: URL) {
        let side = Int((FreeBubbleSim.panelSide(for: .medium) * 2).rounded())
        var rows: [[Cell]] = []
        for kind in [Backdrop.codeDark, .windowLight] {
            guard let img = backdropImage(kind, side: side), let bd = RenderBackdrop.fromImage(img, queue: r.queue) else { continue }
            var row: [Cell] = []
            for mood in [FreeBubbleSim.Mood.silent, .speak, .shout] {
                let m = render(r, simulate(.refraction, mood), color: 1, backdrop: bd, tag: "04 lichtbrechung \(kind) \(mood.rawValue)")
                row.append(Cell(image: m.image, backdrop: kind, label: "\(kind == .codeDark ? "Code dunkel" : "Fenster hell") · \(["silent": "Stille", "speak": "Sprechen", "shout": "Schreien"][mood.rawValue]!)"))
            }
            rows.append(row)
        }
        let none = render(r, simulate(.refraction, .speak), color: 1, backdrop: nil, tag: "04 lichtbrechung ohne Live-Hintergrund")
        rows.append([Cell(image: none.image, backdrop: .studioDark, label: "ohne Live-Pixel: deckender Kristall")])
        writeSheet(rows, title: "Lichtbrechung über Text-/UI-Hintergrund (Kobalt): Brechung, Dispersion, ohne Live-Pixel deckend",
                   cellPx: side, to: out.appendingPathComponent("04-lichtbrechung-hintergrund.png"))
    }

    private static func sheetFlower(_ r: BubbleRenderer, _ out: URL) {
        let moods: [(FreeBubbleSim.Mood, String)] = [(.silent, "Stille"), (.speak, "Sprechen"), (.whisper, "Flüstern"), (.shout, "Schreien"), (.think, "Denken")]
        let side = Int((FreeBubbleSim.panelSide(for: .large) * 4).rounded())
        let crop = 1.55
        var row: [Cell] = []
        var faceMs: [Metrics] = []
        for (mood, label) in moods {
            let m = render(r, simulate(.velvetFlower, mood, size: .large), color: 2, size: .large, scale: 4, tag: "05 samt-blume \(mood.rawValue)")
            faceMs.append(m)
            row.append(Cell(image: m.image, backdrop: .studioLight, label: "Samt-Blume · \(label)", crop: crop))
        }
        // Gesicht: Mitte des Bildes muss zwischen den Ausdrücken sichtbar verschieden sein (Mund, Augen, Brauen).
        func faceDiff(_ a: Metrics, _ b: Metrics) -> Double {
            guard a.width == b.width, a.width > 0 else { return 0 }
            let c = a.width / 2, rr = a.width / 14
            var s = 0, n = 0
            for y in (c - rr)..<(c + rr) { for x in (c - rr)..<(c + rr) { let k = (y * a.width + x) * 4; for j in 0..<3 { s += abs(Int(a.bytes[k + j]) - Int(b.bytes[k + j])) }; n += 3 } }
            return Double(s) / Double(max(1, n))
        }
        let pairs = (1..<faceMs.count).map { faceDiff(faceMs[0], faceMs[$0]) }
        check("Samt-Blume: Gesicht reagiert sichtbar (Stille vs. Sprechen/Flüstern/Schreien/Denken)", pairs.allSatisfy { $0 > 1.0 },
              pairs.map { String(format: "%.1f", $0) }.joined(separator: " / "))
        check("Samt-Blume Großaufnahme (05): 0 Innenlöcher und 0 abgelöste Teile in allen 5 Ausdrücken",
              faceMs.allSatisfy { $0.topo.holes == 0 && $0.topo.components == 1 },
              zip(moods, faceMs).map { "\($0.1): Löcher \($1.topo.holes), Teile \($1.topo.components)" }.joined(separator: ", "))
        writeSheet([row], title: "Samt-Blume (Groß, Sonnengelb, Großaufnahme Retina 4×): Stille · Sprechen · Flüstern · Schreien · Denken",
                   cellPx: Int(Double(side) / crop), to: out.appendingPathComponent("05-samt-blume-ausdruecke.png"))
    }

    private static func checkZeroIdle(_ r: BubbleRenderer) {
        var ok = true, detail: [String] = []
        for style in FigureStyle.freeStyles {
            let sim = simulate(style, .speak)
            sim.setState(.idle)
            var steps = 0
            while !sim.isIdle && steps < 600 { sim.step(1.0 / 60); steps += 1 }
            let u = sim.uniforms(colorIndex: 3, customColor: nil, pixelScale: 2, center: (10, 10), targetSize: (20, 20), backdrop: nil)
            ok = ok && sim.isIdle && u.shape.w == 0 && sim.presence == 0
            if style.isFlat {
                ok = ok && sim.flatUniforms(pixelScale: 2, center: (10, 10)).state.x == 0 && sim.bound == 0
            }
            detail.append("\(style.rawValue) \(String(format: "%.2f s", Double(steps) / 60))")
        }
        check("Zero-Idle: nach dem Ausblenden Präsenz 0, Grenzradius 0 (nichts zu zeichnen)", ok, detail.joined(separator: ", "))
    }
}

// MARK: - Etappe 2: echtes Overlay (App-Integration)

extension FreeStyleTest {
    private static func spin(_ t: Double) { RunLoop.current.run(until: Date().addingTimeInterval(t)) }
    private static func waitUntil(_ timeout: Double, _ cond: () -> Bool) -> Bool {
        let t0 = Date()
        while !cond() { if Date().timeIntervalSince(t0) > timeout { return false }; spin(0.02) }
        return true
    }
    private static func di(_ ov: OverlayController, _ k: String) -> Int {
        let free = ov.diagnostics["free"] as? [String: Any] ?? [:]
        let v = free[k] ?? ov.diagnostics[k]
        return (v as? Int) ?? ((v as? Bool).map { $0 ? 1 : 0 } ?? -1)
    }
    private static func inside(_ r: NSRect, _ vis: NSRect) -> Bool {
        r.minX >= vis.minX - 0.5 && r.maxX <= vis.maxX + 0.5 && r.minY >= vis.minY - 0.5 && r.maxY <= vis.maxY + 0.5
    }
    private static func fmt(_ r: NSRect) -> String { String(format: "(%.0f, %.0f, %.0f×%.0f)", r.minX, r.minY, r.width, r.height) }

    /// Echtes `OverlayController`-Panel (nur eigenes Fenster, Zeiger nachgestellt, keine echten Defaults, keine echte Aufnahme:
    /// `BackdropCapture` im Probelauf, Bauch-Ablage im eigenen Testordner unter `--daten`, eigenes benanntes Pasteboard).
    static func checkAppIntegration(_ renderer: BubbleRenderer, data: URL) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        guard !NSScreen.screens.isEmpty else { check("App-Integration: Bildschirm vorhanden", false, "kein NSScreen"); return }
        let fm = FileManager.default
        // `data` ist der frisch angelegte, eigene Testordner (siehe `makeScratchDir`): hier wird nichts Fremdes überschrieben.
        let bellyRoot = data.appendingPathComponent("bauch-test", isDirectory: true)
        try? fm.createDirectory(at: bellyRoot, withIntermediateDirectories: false)

        let ov = OverlayController(renderer: renderer, colorId: 3)
        var gp = OverlayController.ScriptedPointer(x: -9000, y: -9000, down: false)
        ov.scriptedGlobalPointer = { gp }
        ov.scriptedPointer = { .init(x: -9000, y: -9000, down: false) }
        ov.applyOptics(lightMode: .standard, jellyEnabled: false, jellyStrength: 0.79)
        // Wie AppDelegate: klassisch hier ohne Götterspeise (aus), frei nur „Lichtbrechung“ mit Aufnahme. Probelauf, keine echte Aufnahme.
        let cap = BackdropCapture(renderer: renderer, testRun: false, permission: { true }, fps: { 30 }, dryRun: true)
        let updateCap: () -> Void = { [weak ov] in cap.update(enabled: ov?.figureStyle.usesBackdropCapture == true, overlay: ov) }
        ov.onPresenceChanged = { _ in updateCap() }
        ov.onPanelGeometryChanged = { updateCap() }
        ov.onOwnWindowsChanged = { updateCap() }
        ov.backdropFrameClock = { cap.isRunning ? cap.lastDeliveredDisplayTime : nil }
        var moved: [(FreePosition, String?)] = []
        ov.onFreeMoved = { p, u in moved.append((p, u)) }
        var optionSignals = 0
        ov.onOptionDrag = { optionSignals += 1 }
        // Echte Bauch-Ablage mit einer Datei (nur im Testordner)
        let tray = BellyTray(restricted: false, tempRoot: bellyRoot)
        let file = data.appendingPathComponent("bauch-datei.txt")
        try? "Bubble".write(to: file, atomically: true, encoding: .utf8)
        tray.add(file: file)
        ov.belly = tray
        let settingsStore = MemoryDefaults()
        let positionSetting = PositionSetting(defaults: settingsStore, restricted: false)
        let freeSetting = FreePositionSetting(defaults: settingsStore, restricted: false)
        positionSetting.set(.untenRechts)
        ov.position = .untenRechts
        defer { ov.forceHide(); cap.update(enabled: false, overlay: nil); try? fm.removeItem(at: bellyRoot) }

        // 1. Live-Wechsel klassisch <-> alle 9 (sichtbar, mitten im Sprechen)
        ov.setDrive(.speaking)
        let up = waitUntil(3) { ov.presence == .visible }
        let classicFrame = ov.testOnlyPanel.frame
        var switchLog: [String] = [], switchOK = up
        for st in FigureStyle.allCases where st.isFreeFloating {
            let frames0 = di(ov, "frames")
            ov.figureStyle = st
            spin(0.35)
            let f = ov.testOnlyPanel.frame, vis = ov.panelScreen?.visibleFrame ?? .zero
            let side = CGFloat(FreeBubbleSim.panelSide(for: ov.figureSize))
            let ok = ov.presence == .visible && abs(f.width - side) < 1 && abs(f.height - side) < 1 && inside(f, vis)
                && di(ov, "frames") > frames0 + 5 && cap.isRunning == (st == .refraction) && ov.testOnlyPanel.isVisible
            switchOK = switchOK && ok
            switchLog.append("\(st.rawValue) \(fmt(f)) Aufnahme \(cap.isRunning ? "an" : "aus")")
            ov.figureStyle = .classic
            spin(0.25)
            let back = ov.testOnlyPanel.frame == classicFrame && !cap.isRunning && ov.presence == .visible
            switchOK = switchOK && back
            if !back { switchLog.append("zurück klassisch \(fmt(ov.testOnlyPanel.frame)) statt \(fmt(classicFrame))") }
        }
        check("Live-Wechsel klassisch <-> alle 7 freien Stile (sichtbar beim Sprechen, quadratisches Panel im visibleFrame, Aufnahme nur Lichtbrechung)",
              switchOK, switchLog.joined(separator: "; ") + ", Wechsel \(di(ov, "styleSwitches"))")

        // 2. Freies Ziehen mit Klemmen, Position merken, Rand-Position unberührt
        ov.figureStyle = .velvetFlower
        spin(0.3)
        var f0 = ov.testOnlyPanel.frame
        let vis = ov.panelScreen?.visibleFrame ?? .zero
        gp = .init(x: Double(f0.midX), y: Double(f0.midY), down: false); spin(0.08)
        gp.down = true; spin(0.08)
        // in Schritten an den unteren rechten Rand des sichtbaren Bereichs (Panel würde ohne Klemmen hinausragen)
        let target = NSPoint(x: vis.maxX - 6, y: vis.minY + 6)
        for i in 1...12 {
            let t = Double(i) / 12
            gp.x = Double(f0.midX) + (Double(target.x) - Double(f0.midX)) * t
            gp.y = Double(f0.midY) + (Double(target.y) - Double(f0.midY)) * t
            spin(0.04)
        }
        let dragging = ov.isFreeDragging, during = ov.testOnlyPanel.frame
        gp.down = false; spin(0.1)
        let after = ov.testOnlyPanel.frame
        let committed = moved.last?.0
        var stored = false
        if let p = committed { stored = freeSetting.set(p) }
        let storeKeys = Set(settingsStore.contents.keys)
        check("Freies Ziehen: folgt dem Zeiger und klemmt im visibleFrame (unten rechts bündig)",
              dragging && inside(during, vis) && inside(after, vis) && abs(after.maxX - vis.maxX) < 1.5 && abs(after.minY - vis.minY) < 1.5,
              "während \(fmt(during)), danach \(fmt(after)), sichtbar \(fmt(vis))")
        check("Loslassen speichert FreePosition, PositionSetting und Rand-Anker unberührt",
              committed != nil && stored && ov.freePosition == committed && ov.position == .untenRechts
                && positionSetting.stored == .untenRechts && freeSetting.stored == committed
                && storeKeys == [PositionSetting.key, FreePositionSetting.keyX, FreePositionSetting.keyY],
              "FreePosition \(committed.map { String(format: "(%.3f, %.3f)", $0.x, $0.y) } ?? "–"), Schlüssel \(storeKeys.sorted()), Rand \(positionSetting.stored.rawValue)")
        // Größe ändern: bleibt im sichtbaren Bereich
        ov.figureSize = .large; spin(0.2)
        let big = ov.testOnlyPanel.frame
        ov.figureSize = .small; spin(0.2)
        let small = ov.testOnlyPanel.frame
        ov.figureSize = .medium; spin(0.2)
        check("Größenwechsel an der freien Position: Panel bleibt ganz im visibleFrame",
              inside(big, vis) && inside(small, vis) && big.width > small.width,
              "groß \(fmt(big)), klein \(fmt(small))")
        // Kurzer Klick = Antippen (kein Verschieben)
        f0 = ov.testOnlyPanel.frame
        let pokes0 = di(ov, "pokes"), commits0 = di(ov, "dragCommits")
        gp = .init(x: Double(f0.midX), y: Double(f0.midY), down: false); spin(0.06)
        gp.down = true; spin(0.06); gp.down = false; spin(0.08)
        check("Kurzer Klick tippt die Bubble an (poke), ohne sie zu verschieben",
              di(ov, "pokes") == pokes0 + 1 && di(ov, "dragCommits") == commits0 && ov.testOnlyPanel.frame == f0)

        // 3. Durchklick: ohne ⌥ kein Griff (Maus geht durch), mit ⌥ greifen und ziehen
        ov.clickThrough = true
        gp = .init(x: Double(f0.midX), y: Double(f0.midY), down: false); spin(0.08)
        let ignoresHover = ov.testOnlyPanel.ignoresMouseEvents
        let refused0 = di(ov, "gripsRefused")
        gp.down = true; spin(0.06)
        for _ in 0..<4 { gp.x -= 20; spin(0.03) }
        let noGrab = !ov.testOnlyFreeGrabActive && ov.testOnlyPanel.frame == f0 && di(ov, "gripsRefused") == refused0 + 1
        gp.down = false; spin(0.06)
        gp = .init(x: Double(f0.midX), y: Double(f0.midY), down: false, optionDown: true); spin(0.06)
        let acceptsOption = !ov.testOnlyPanel.ignoresMouseEvents
        gp.down = true; spin(0.06)
        for _ in 0..<6 { gp.x -= 25; gp.y += 15; spin(0.03) }
        let optMoved = ov.testOnlyPanel.frame != f0 && ov.testOnlyFreeGrabActive
        gp.down = false; gp.optionDown = false; spin(0.1)
        check("Durchklick: ohne ⌥ klickdurchlässig und kein Griff, mit ⌥ Option greifen und frei ziehen",
              ignoresHover && noGrab && acceptsOption && optMoved && optionSignals >= 1 && di(ov, "optionGrips") >= 1 && moved.count >= 2,
              "Hover ignoriert \(ignoresHover), abgelehnt \(di(ov, "gripsRefused")), ⌥-Griffe \(di(ov, "optionGrips")), Signal \(optionSignals)")
        ov.clickThrough = false
        gp = .init(x: -9000, y: -9000, down: false)

        // 4. Bauch-Ablage nur klassisch: frei kein Drop, kein Halten, kein Kanten-Wecker; Dateien bleiben
        let board = NSPasteboard(name: NSPasteboard.Name("superbubble-freistiltest-\(getpid())"))
        board.clearContents()
        board.writeObjects([file as NSURL])
        let dropOp = ov.dropOperation(types: [.fileURL], mask: [.copy, .generic], at: NSPoint(x: f0.midX, y: f0.midY))
        let received = ov.receiveBelly(board)
        ov.dragPasteboard = board
        ov.externalDragEvent(at: NSPoint(x: f0.midX, y: f0.midY), released: false)
        let wake = ov.bellyDragWake
        ov.dragPasteboard = nil
        ov.setDrive(.none)
        let gone = waitUntil(3) { ov.presence == .hidden }
        ov.setDrive(.holding)
        spin(0.2)
        let heldFree = ov.presence != .hidden
        check("Frei schwebend: Datei-Drop abgelehnt, kein Bauch-Wecker, Halten ohne Figur, Bauch-Datei bleibt erhalten",
              dropOp.isEmpty && !received && !wake && gone && !heldFree && tray.count == 1 && fm.fileExists(atPath: tray.items.first?.source.url.path ?? "/-"),
              "Drop \(dropOp.rawValue), angenommen \(received), Wecker \(wake), sichtbar beim Halten \(heldFree), Dateien \(tray.count), Ablehnungen \(di(ov, "dropRejects"))")
        ov.figureStyle = .classic
        ov.setDrive(.holding)
        let heldClassic = waitUntil(3) { ov.presence == .visible }
        check("Zurück auf „Klassisch“: Bauch-Ablage sofort wieder da (Halten sichtbar, 1 Datei)", heldClassic && tray.count == 1)
        ov.setDrive(.none)
        _ = waitUntil(3) { ov.presence == .hidden }

        // 5. Zero-Idle frei (Lichtbrechung mit Aufnahme und ohne)
        for st in FigureStyle.freeStyles {
            ov.figureStyle = st
            ov.setDrive(.speaking)
            _ = waitUntil(3) { ov.presence == .visible }
            spin(0.3)
            if st.isFlat {
                let frame = ov.testOnlyPanel.frame
                let clicks = di(ov, "pokes"), drags = di(ov, "dragCommits")
                gp = .init(x: Double(frame.midX), y: Double(frame.midY), down: false); spin(0.06)
                gp.down = true; spin(0.08); gp.down = false
                let tapped = waitUntil(1) { di(ov, "pokes") == clicks + 1 }
                spin(0.05)
                let flash = ov.freeSim?.flatUniforms(pixelScale: 2, center: (10, 10)).extra.w ?? 0
                check("\(name(st)): Klick löst Lichtimpuls ohne Verschieben aus",
                      tapped && flash > 0 && ov.testOnlyPanel.frame == frame && di(ov, "dragCommits") == drags)
                gp.down = true; spin(0.08)
                gp.x += frame.midX > (ov.panelScreen?.visibleFrame.midX ?? 0) ? -50 : 50
                let dragged = waitUntil(1) { ov.isFreeDragging && abs(ov.testOnlyPanel.frame.midX - frame.midX) > 40 }
                gp.down = false
                let saved = waitUntil(1) { di(ov, "dragCommits") == drags + 1 }
                check("\(name(st)): Ziehen verschiebt das Panel und speichert genau einmal",
                      dragged && saved && ov.freePosition == moved.last?.0 && di(ov, "pokes") == clicks + 1)
                gp = .init(x: -9000, y: -9000, down: false)
                ov.setDrive(.none)
                ov.playReaction(.confused); spin(0.1)
                let confused = ov.freeSim?.flat?.reacting == true
                ov.cancelReaction()
                let cancelled = ov.freeSim?.flat?.reacting == false
                ov.playReaction(.aha); spin(0.1)
                let aha = ov.freeSim?.flat?.reacting == true
                ov.setDrive(.speaking)
                check("\(name(st)): Hä und Aha brechen bei Abbruch bzw. neuem Diktat sofort ab",
                      confused && cancelled && aha && ov.freeSim?.flat?.reacting == false)
            }
            let capOn = cap.isRunning
            ov.setDrive(.none)
            let hidden = waitUntil(4) { ov.presence == .hidden }
            spin(0.2)
            let draws = di(ov, "drawCallbacks")
            spin(0.5)
            let freePath = renderer.freePath as? FreeBubbleRenderPath
            check("Zero-Idle \(st.rawValue): abgetaucht -> MTKView pausiert, Panel weg, Aufnahme gestoppt, keine Render-Ziele, 0 draw()",
                  hidden && ov.testOnlyViewPaused && !ov.testOnlyPanel.isVisible && !cap.isRunning && capOn == (st == .refraction)
                    && freePath?.hasTargets == false && di(ov, "drawCallbacks") == draws,
                  "Aufnahme vorher \(capOn), pausiert \(ov.testOnlyViewPaused), Ziele \(freePath?.hasTargets == true), draw +\(di(ov, "drawCallbacks") - draws)")
        }

        // 6. Space-Duck frei: Space-Wechsel taucht kurz ab und wieder auf (ohne Diktat-Zustand zu verlieren)
        ov.figureStyle = .velvetStar
        ov.setDrive(.speaking)
        _ = waitUntil(3) { ov.presence == .visible }
        spin(0.3)
        let ducks0 = di(ov, "spaceDucks")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        spin(0.03)
        let ducking = ov.spaceDuckActive
        let popped = waitUntil(3) { !ov.spaceDuckActive }
        spin(0.2)
        check("Space-Duck frei schwebend: abtauchen und wieder auftauchen, sichtbar und weiter sprechend",
              ov.diagnostics["spaceDucks"] as? Int == ducks0 + 1 && ducking && popped && ov.presence == .visible && ov.testOnlyDrive == .speaking,
              "Ducks \(di(ov, "spaceDucks")), direkt \(di(ov, "spaceDuckPopsDirect"))")
        ov.setDrive(.none)
        _ = waitUntil(4) { ov.presence == .hidden }
        try? fm.removeItem(at: file)
    }
}

// MARK: - 0.4.1: Echtes Metaball-Wachstum durch Bewegung (5 Stufen, Form-Varianz, Sequenzen, Stimm-Kanal)

extension FreeStyleTest {
    enum Stage: Int, CaseIterable {
        case silent, whisper, speak, loud, shout
        var label: String { ["Stille", "Flüstern", "Sprechen", "Lautes Sprechen", "Schreien"][rawValue] }
        var kind: FreeVoiceScript.Kind { [.silent, .whisper, .speak, .loudSpeak, .shout][rawValue] }
        /// Zielband des Median-Durchmessers (Anteil der Feldseite) = Gestaltungsvorgabe (0.4.1-Nachbesserung: eng, ohne Zugabe).
        var band: ClosedRange<Double> { [0.17...0.21, 0.16...0.21, 0.46...0.56, 0.62...0.74, 0.82...0.88][rawValue] }
    }

    /// Silhouette eines Frames (Alpha ≥ 50 %): Durchmesser = größte Ausdehnung über alle Richtungen (Feret, 180 Winkel) / Feldseite,
    /// dazu Rahmen-Ausdehnung (größere Rahmenseite / Feldseite), Fläche, Schwerpunkt, radiale Unregelmäßigkeit (Variationskoeffizient
    /// des Randradius über 120 Winkel).
    struct Silhouette {
        var w = 0, h = 0
        var mask: [Bool] = []
        var diameter = 0.0, boxDiameter = 0.0, area = 0.0, cx = 0.0, cy = 0.0, radialCV = 0.0
        var box = CGRect.zero
    }

    private static func silhouette(_ m: Metrics) -> Silhouette {
        var s = Silhouette()
        s.w = m.width; s.h = m.height
        guard s.w > 0, s.h > 0, m.bytes.count == s.w * s.h * 4 else { return s }
        s.mask = [Bool](repeating: false, count: s.w * s.h)
        var n = 0, sx = 0.0, sy = 0.0, x0 = s.w, y0 = s.h, x1 = -1, y1 = -1
        for y in 0..<s.h {
            for x in 0..<s.w where m.bytes[(y * s.w + x) * 4 + 3] >= 128 {
                s.mask[y * s.w + x] = true
                n += 1; sx += Double(x); sy += Double(y)
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        guard n > 0 else { return s }
        s.cx = sx / Double(n); s.cy = sy / Double(n)
        s.box = CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
        s.boxDiameter = Double(max(x1 - x0 + 1, y1 - y0 + 1)) / Double(s.w)
        var edge: [(Double, Double)] = []
        for y in y0...y1 {
            for x in x0...x1 where s.mask[y * s.w + x] {
                if x == 0 || y == 0 || x == s.w - 1 || y == s.h - 1 || !s.mask[y * s.w + x - 1] || !s.mask[y * s.w + x + 1]
                    || !s.mask[(y - 1) * s.w + x] || !s.mask[(y + 1) * s.w + x] { edge.append((Double(x), Double(y))) }
            }
        }
        var feret = 0.0
        for k in 0..<180 {
            let a = Double(k) * .pi / 180, dx = cos(a), dy = sin(a)
            var lo = Double.infinity, hi = -Double.infinity
            for e in edge { let p = e.0 * dx + e.1 * dy; lo = min(lo, p); hi = max(hi, p) }
            feret = max(feret, hi - lo + 1)
        }
        s.diameter = feret / Double(s.w)
        s.area = Double(n) / Double(s.w * s.h)
        var radii: [Double] = []
        for k in 0..<120 {
            let a = Double(k) * 2 * .pi / 120, dx = cos(a), dy = sin(a)
            var last = 0.0, r = 0.0
            while r < Double(max(s.w, s.h)) {
                let x = Int(s.cx + dx * r), y = Int(s.cy + dy * r)
                if x < 0 || y < 0 || x >= s.w || y >= s.h { break }
                if s.mask[y * s.w + x] { last = r }
                r += 1
            }
            radii.append(last)
        }
        let mean = radii.reduce(0, +) / Double(radii.count)
        let sd = (radii.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(radii.count)).squareRoot()
        s.radialCV = mean > 0 ? sd / mean : 0
        return s
    }

    /// Form-Übereinstimmung ohne Größe: `a` gleichmäßig (um den Schwerpunkt) auf die Fläche von `b` gezoomt, dann IoU.
    /// Wäre das Wachstum bloßes Skalieren, läge der Wert nahe 1.
    static func zoomIoU(_ a: Silhouette, _ b: Silhouette) -> Double {
        guard a.area > 0, b.area > 0, a.w == b.w, a.h == b.h else { return 0 }
        let f = (b.area / a.area).squareRoot()
        var inter = 0, uni = 0
        for y in 0..<b.h {
            for x in 0..<b.w {
                let ax = Int((a.cx + (Double(x) - b.cx) / f).rounded()), ay = Int((a.cy + (Double(y) - b.cy) / f).rounded())
                let inA = ax >= 0 && ay >= 0 && ax < a.w && ay < a.h && a.mask[ay * a.w + ax]
                let inB = b.mask[y * b.w + x]
                if inA && inB { inter += 1 }
                if inA || inB { uni += 1 }
            }
        }
        return uni > 0 ? Double(inter) / Double(uni) : 0
    }

    private struct StageSample { let m: Metrics; let s: Silhouette; let sim: [String: Any] }

    /// Eine Stufe: Vorlauf 2,5 s, dann 1,6 s Fenster, alle 8 Frames (133 ms) ein echter Metal-Frame.
    private static func runStage(_ r: BubbleRenderer, _ style: FigureStyle, _ stage: Stage, backdrop: RenderBackdrop?) -> [StageSample] {
        let sim = FreeBubbleSim(style: style, seed: 7)
        sim.setState(stage == .silent ? .listening : .speaking)
        // Sprechen / lautes Sprechen: gehaltenes Sprechen (Fenster ohne Zögerpause). Schreien hält die Wut-Hüllkurve, Stille und
        // Flüstern brauchen kein Halten: dort der unveränderte, abgenommene Ablauf.
        var v = FreeVoiceScript(kind: stage.kind, seed: 11, held: stage == .speak || stage == .loud)
        func adv() { sim.setVoice(v.signals(1.0 / 60)); sim.step(1.0 / 60) }
        for _ in 0..<150 { adv() }
        var out: [StageSample] = []
        for i in 0..<96 {
            adv()
            if i % 8 == 7 {
                let m = render(r, sim, backdrop: backdrop, tag: "06 \(style.rawValue) \(stage.label) +\(i + 1)")
                out.append(StageSample(m: m, s: silhouette(m), sim: sim.debugSummary))
            }
        }
        return out
    }

    private static func fileKey(_ s: FigureStyle) -> String {
        switch s {
        case .berryCluster: return "beeren"
        case .neonGel: return "neon"
        case .refraction: return "lichtbrechung"
        case .velvetStar: return "stern"
        case .velvetFlower: return "blume"
        default: return s.rawValue
        }
    }
    private static func pct(_ v: Double) -> String { String(format: "%.1f %%", v * 100).replacingOccurrences(of: ".", with: ",") }

    /// Kennzahlen einer Stufe: kleinster Grenzkugel-Abstand und Pixel-Topologie über alle 12 Frames.
    private static func stageTopology(_ samples: [StageSample]) -> [String: Any] {
        let margin: Double = samples.map(\.m.boundMargin).min() ?? -1
        let holes: Int = samples.map(\.m.topo.holes).max() ?? -1
        let comps: Int = samples.map(\.m.topo.components).max() ?? -1
        let share: Double = samples.map(\.m.topo.mainShare).min() ?? 0
        let core: Double = samples.map(\.m.topo.core).min() ?? 0
        return ["boundMarginMin": margin, "holesMax": holes, "componentsMax": comps, "mainShareMin": share, "coreMin": core]
    }

    /// Je Stil 5 echte Stufen (Stille | Flüstern | Sprechen | Lautes Sprechen | Schreien), maschinelle Prüfung und Phasen-Bogen.
    static func growthPhases(_ r: BubbleRenderer, _ out: URL) {
        let side = Int((FreeBubbleSim.panelSide(for: .medium) * 2).rounded())
        for style in FigureStyle.sculptedStyles {
            let bd = style == .refraction ? backdropImage(.studioDark, side: side).flatMap { RenderBackdrop.fromImage($0, queue: r.queue) } : nil
            var med: [StageSample] = [], rows: [String: Any] = ["style": style.rawValue]
            var cells: [Cell] = []
            var allSamples: [[StageSample]] = []
            for stage in Stage.allCases {
                let samples = runStage(r, style, stage, backdrop: bd)
                allSamples.append(samples)
                let sorted = samples.sorted { $0.s.diameter < $1.s.diameter }
                let m = sorted[sorted.count / 2]
                med.append(m)
                let shapeIoUs = zip(samples.dropLast(), samples.dropFirst()).map { zoomIoU($0.s, $1.s) }
                let meanShapeIoU = shapeIoUs.isEmpty ? 1 : shapeIoUs.reduce(0, +) / Double(shapeIoUs.count)
                rows[stage.label] = ["diameterMedian": m.s.diameter, "boxDiameterMedian": m.s.boxDiameter, "diameterMin": sorted.first!.s.diameter, "diameterMax": sorted.last!.s.diameter,
                                     "areaMedian": m.s.area, "radialCV": m.s.radialCV, "edgeMax": samples.map(\.m.edge).max() ?? -1,
                                     "shapeIoUConsecutive": meanShapeIoU, "visibleBalls": m.sim["visibleBalls"] ?? 0,
                                     "spread": m.sim["spread"] ?? 0, "meanRadius": m.sim["meanRadius"] ?? 0, "growth": m.sim["growth"] ?? 0,
                                     "loudness": m.sim["loudness"] ?? 0, "kneeBalls": m.sim["kneeBalls"] ?? 0, "squeezed": m.sim["squeezed"] ?? false,
                                     "topology": stageTopology(samples)]
                cells.append(Cell(image: m.m.image, backdrop: .studioDark,
                                  label: "\(stage.label) · Ø \(pct(m.s.diameter)) (\(pct(sorted.first!.s.diameter))–\(pct(sorted.last!.s.diameter))) · Fläche \(pct(m.s.area))",
                                  box: m.s.box))
            }
            growthReport.append(rows)
            let d = med.map(\.s.diameter)
            let n = name(style)
            check("\(n): 5 Stufen in den Zielbändern (Median-Ausdehnung der Feldseite)",
                  zip(Stage.allCases, d).allSatisfy { $0.band.contains($1) },
                  zip(Stage.allCases, d).map { "\($0.label) \(pct($1))" }.joined(separator: ", "))
            check("\(n): Stille < Sprechen < Lautes Sprechen < Schreien (je ≥ 10 Prozentpunkte), Flüstern klein wie Stille",
                  d[0] < d[2] && d[3] - d[2] >= 0.10 && d[4] - d[3] >= 0.10 && d[1] <= d[0] * 1.15 && d[1] >= d[0] * 0.7,
                  String(format: "Sprechen → laut +%.1f, laut → Schreien +%.1f Prozentpunkte", (d[3] - d[2]) * 100, (d[4] - d[3]) * 100))
            let edges = allSamples.flatMap { $0.map(\.m.edge) }
            let maxD = allSamples.flatMap { $0.map(\.s.diameter) }.max() ?? 0
            check("\(n): 0 gedeckte Randpixel über alle Stufen und Frames, größte Ausdehnung ≤ 92 %",
                  edges.allSatisfy { $0 == 0 } && maxD <= 0.92, "\(edges.count) Frames, Randpixel \(edges.reduce(0, +)), max. Ø \(pct(maxD))")
            // Nachweis: Wachstum aus Bewegung, nicht aus Zoom
            let s0 = med[0].sim, s4 = med[4].sim
            let spreadF = (s4["spread"] as? Double ?? 0) / max(1e-6, s0["spread"] as? Double ?? 0)
            let radiusF = (s4["meanRadius"] as? Double ?? 0) / max(1e-6, s0["meanRadius"] as? Double ?? 0)
            let ballsUp = (s4["visibleBalls"] as? Int ?? 0) - (s0["visibleBalls"] as? Int ?? 0)
            let zoomShout = zoomIoU(med[0].s, med[4].s), zoomLoud = zoomIoU(med[2].s, med[3].s)
            check("\(n): Wachstum durch Bewegung statt Zoom (Abstände wachsen viel stärker als Kugeln, neue Kugeln, Form ≠ gezoomte Stille)",
                  spreadF >= 1.5 * radiusF && zoomShout <= 0.88 && (ballsUp >= 2 || style == .velvetStar),
                  String(format: "Kugelabstand ×%.2f vs. Kugelradius ×%.2f, sichtbare Kugeln +%d, Form-IoU Stille→Schreien %.2f, Sprechen→laut %.2f",
                         spreadF, radiusF, ballsUp, zoomShout, zoomLoud))
            let cv0 = med[0].s.radialCV, cv4 = med[4].s.radialCV
            check("\(n): Schreien unregelmäßig-organisch (Randradius-Variation), keine glatte Ballon-Kugel",
                  cv4 >= max(0.06, cv0 * 1.2), String(format: "Variationskoeffizient Stille %.3f, Schreien %.3f", cv0, cv4))
            let silentRange = (allSamples[0].map(\.s.diameter).max() ?? 0) - (allSamples[0].map(\.s.diameter).min() ?? 0)
            let ious = (2...4).map { st -> Double in
                let sm = allSamples[st]
                let v = zip(sm.dropLast(), sm.dropFirst()).map { zoomIoU($0.s, $1.s) }
                return v.reduce(0, +) / Double(max(1, v.count))
            }
            check("\(n): Stille ruhig (Ausdehnung schwankt ≤ 2 %), Sprechen/laut/Schreien lebendig (Form ändert sich von Frame zu Frame)",
                  silentRange <= 0.02 && ious.allSatisfy { $0 < 0.975 },
                  String(format: "Stille ±%.1f %%, Form-IoU je 133 ms: %.3f / %.3f / %.3f", silentRange * 100, ious[0], ious[1], ious[2]))
            writeSheet([cells], title: "\(n) · Stille | Flüstern | Sprechen | Lautes Sprechen | Schreien · Ø = Ausdehnung in % der Feldseite (Panel \(Int(FreeBubbleSim.panelSide(for: .medium))) pt, Retina 2×)",
                       cellPx: side, to: out.appendingPathComponent("phasen-\(fileKey(style)).png"))
        }
    }

    /// Pixel-Topologie über alle Prüf-Frames je Stil (Bögen 01–05, 5 Stufen × 12 Frames, Sequenzen):
    /// Samt-Blume, Samt-Stern und Beeren-Cluster: strikt 0 Innenlöcher und genau 1 zusammenhängendes Teil.
    /// Neon-Gel, Lichtbrechung: strikt genau 1 zusammenhängendes Teil in jedem Frame (keine abgelösten Tropfen), Mitte bleibt
    /// geschlossen (Kern-Scheibe zu 100 % gedeckt in jedem Frame, auch beim Schreien kein Aufreißen in der Mitte).
    static func checkTopology() {
        for style in FigureStyle.sculptedStyles {
            let all = topoFrames[style] ?? []
            let n = name(style)
            let holes = all.map(\.topo.holes), comps = all.map(\.topo.components)
            let share = all.map(\.topo.mainShare).min() ?? 0, core = all.map(\.topo.core).min() ?? 0
            let shout = all.filter { $0.tag.contains("Schreien") || $0.tag.contains("shout") }
            let shoutCore = shout.map(\.topo.core).min() ?? 0, shoutShare = shout.map(\.topo.mainShare).min() ?? 0
            let worstHole = all.max { $0.topo.holes < $1.topo.holes }, worstComp = all.max { $0.topo.components < $1.topo.components }
            let worstShare = all.min { $0.topo.mainShare < $1.topo.mainShare }
            let detail = String(format: "%d Frames, Innenlöcher max %d px (%@), Teile max %d (%@), Hauptanteil min %.1f %% (%@), Kern min %.1f %%, Schreien: Kern min %.1f %%, Hauptanteil min %.1f %%",
                                all.count, holes.max() ?? -1, worstHole?.tag ?? "–", comps.max() ?? -1, worstComp?.tag ?? "–",
                                share * 100, worstShare?.tag ?? "–", core * 100, shoutCore * 100, shoutShare * 100)
            growthReport.append(["topology": style.rawValue, "frames": all.count, "holesMax": holes.max() ?? -1,
                                 "framesWithHoles": holes.filter { $0 > 0 }.count, "componentsMax": comps.max() ?? -1,
                                 "framesWithDetached": comps.filter { $0 > 1 }.count, "mainShareMin": share, "coreMin": core,
                                 "shoutCoreMin": shoutCore, "shoutMainShareMin": shoutShare])
            switch style {
            case .neonGel, .refraction:
                check("\(n): Topologie — 1 zusammenhängendes Teil und 100 % Kern in allen Frames (auch beim Schreien)",
                      !all.isEmpty && comps.allSatisfy { $0 == 1 } && core == 1 && shoutCore == 1, detail)
            default:
                check("\(n): Topologie — 0 Innenlöcher und 1 zusammenhängendes Teil in allen Frames",
                      !all.isEmpty && holes.allSatisfy { $0 == 0 } && comps.allSatisfy { $0 == 1 }, detail)
            }
        }
    }

    /// Laufende Sprech- und Steigerungs-Sequenz: 0,9 s normales Sprechen, dann bis ~2 s stufenlos lauter bis Schreien.
    static func sequenceVoice(_ t: Double) -> FreeVoiceInput {
        let s = sin(2 * .pi * 4.4 * t + 0.8 * sin(2 * .pi * 0.7 * t)), syl = max(0, s)
        let gap = (t / 0.73).truncatingRemainder(dividingBy: 1) > 0.85
        let ramp = min(1, max(0, (t - 0.9) / 1.0))
        let base = 0.045 * pow(0.26 / 0.045, ramp)
        let rms = base * (gap ? 0 : 0.40 + 0.60 * pow(syl, 0.7))
        let l = FreeVoiceInput.loudness(rms: rms)
        return FreeVoiceInput(loudness: l, bass: l * 0.92, mid: l, high: l * 0.35, whisper: 0, syllable: gap ? 0 : syl, phrase: 1, rms: rms,
                              anger: t > 1.70 ? min(1, (t - 1.70) / 0.25) : 0)
    }

    /// 2 Bewegungs-Sequenzbögen (Beeren-Cluster, Neon-Gel): 8 echte Metal-Frames im 150-ms-Abstand.
    static func growthSequences(_ r: BubbleRenderer, _ out: URL) {
        let side = Int((FreeBubbleSim.panelSide(for: .medium) * 2).rounded())
        for style in [FigureStyle.berryCluster, .neonGel] {
            let sim = FreeBubbleSim(style: style, seed: 7)
            sim.setState(.speaking)
            var t = 0.0
            func adv() { sim.setVoice(sequenceVoice(t)); sim.step(1.0 / 60); t += 1.0 / 60 }
            for _ in 0..<54 { adv() }   // 0,9 s Vorlauf (normales Sprechen)
            var cells: [Cell] = [], sils: [Silhouette] = []
            for k in 0..<8 {
                if k > 0 { for _ in 0..<9 { adv() } }   // 150 ms
                let m = render(r, sim, tag: "07 \(style.rawValue) t=\(String(format: "%.2f", t))")
                let si = silhouette(m)
                sils.append(si)
                let d = sim.debugSummary
                cells.append(Cell(image: m.image, backdrop: .studioDark,
                                  label: String(format: "t = %.2f s · Lautheit %.2f · Ø %@", t, d["loudness"] as? Double ?? 0, pct(si.diameter)),
                                  box: si.box))
            }
            let ious = zip(sils.dropLast(), sils.dropFirst()).map { zoomIoU($0, $1) }
            growthReport.append(["sequence": style.rawValue, "diameters": sils.map(\.diameter), "shapeIoU": ious])
            check("\(name(style)): Sequenz wächst durch Bewegung (Ausdehnung steigt, Form ändert sich je 150 ms)",
                  (sils.last?.diameter ?? 0) > (sils.first?.diameter ?? 1) * 1.25 && (ious.min() ?? 1) < 0.95,
                  "Ø " + sils.map { pct($0.diameter) }.joined(separator: " → ") + ", Form-IoU min " + String(format: "%.2f", ious.min() ?? 1))
            writeSheet([cells], title: "\(name(style)) · laufende Sprech- und Steigerungs-Sequenz · 8 echte Metal-Frames im 150-ms-Abstand (normal → laut → Schreien)",
                       cellPx: side / 2, to: out.appendingPathComponent("sequenz-\(fileKey(style)).png"))
        }
    }

    // MARK: 0.4.1-Nachbesserung: echte Stimmpegel -> Bildgröße

    /// Ein Pegel des Audio-zu-Bild-Tests: stimmhafter Klang (bzw. weißes Rauschen für Flüstern) mit Ziel-RMS und Zielband.
    struct AudioLevel { let label: String; let rms: Double; let noise: Bool; let band: ClosedRange<Double> }
    static let audioLevels: [AudioLevel] = [
        AudioLevel(label: "Stille", rms: 0, noise: false, band: 0.17...0.21),
        AudioLevel(label: "Flüstern", rms: 0.010, noise: true, band: 0.16...0.21),
        AudioLevel(label: "Normal", rms: 0.045, noise: false, band: 0.46...0.56),
        AudioLevel(label: "Laut", rms: 0.120, noise: false, band: 0.62...0.74),
        AudioLevel(label: "Schreien", rms: 0.250, noise: false, band: 0.82...0.88)]

    /// Echter Audio-zu-Bild-Stufentest (Vorlage: Messprogramm des Cross-Model-Reviews 0.4.1): Grundton 140 Hz + 5 Obertöne
    /// (bzw. weißes Rauschen RMS 0,010 mit Silbenhülle für Flüstern; gleichmäßiges Rauschen gälte als Lüfter) ->
    /// `AudioCapture.processForTest` (48 kHz, 1.024 Samples je Puffer) ->
    /// `FreeVoiceInput(freeVoiceSignals())` -> `FreeBubbleSim` (60 Hz) -> `renderFreeOffscreen` (Retina 2×). Je Pegel 2,5 s
    /// Vorlauf, dann 12 Frames über 1,6 s; Ø = Feret-Durchmesser (Alpha ≥ 50 %) / Feldseite, oberer Median (`sorted[count / 2]`).
    /// Liefert je Stil die Mediane [Stille, Flüstern, Normal, Laut, Schreien] und schreibt `pegel-vergleich.png`.
    static func audioToImage(_ r: BubbleRenderer, _ out: URL) -> [FigureStyle: [Double]] {
        let rate = 48_000.0
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1024), let ch = buf.floatChannelData?[0] else {
            check("Audio-zu-Bild: Testformat", false); return [:]
        }
        buf.frameLength = 1024
        let amps = [1.0, 0.6, 0.4, 0.3, 0.22, 0.17], norm = (0.5 * (1 + 0.36 + 0.16 + 0.09 + 0.05 + 0.03)).squareRoot()
        let styles = FigureStyle.sculptedStyles
        let side = Int((FreeBubbleSim.panelSide(for: .medium) * 2).rounded())
        let bd = backdropImage(.studioDark, side: side).flatMap { RenderBackdrop.fromImage($0, queue: r.queue) }
        var diam = [FigureStyle: [Double]](), cells = [[Cell]](repeating: [], count: styles.count)
        var rows = [[String: Any]](repeating: [:], count: styles.count)
        var inputs: [String] = [], inputsOK = true
        for level in audioLevels {
            let cap = AudioCapture()
            let sims = styles.map { FreeBubbleSim(style: $0, seed: 7) }
            for s in sims { s.setState(.speaking) }
            var sampleIndex = 0, noise: UInt32 = 12345
            var samples = [[(d: Double, image: CGImage?, box: CGRect)]](repeating: [], count: styles.count)
            var louds: [Double] = [], whispers: [Double] = [], angers: [Double] = []
            for i in 1...246 {
                while sampleIndex + 1024 <= i * 800 {
                    for j in 0..<1024 {
                        if level.noise {
                            noise = noise &* 1_664_525 &+ 1_013_904_223
                            // Sanfte Silbenhülle ~4 Hz, 0,6…1, Effektivwert 0,834 -> Gesamtpegel bleibt `level.rms`
                            let env = (0.6 + 0.4 * pow(abs(sin(Double(sampleIndex + j) / rate * 2 * .pi * 2.1)), 1.5)) / 0.834
                            ch[j] = Float((Double(noise) / 4_294_967_296 * 2 - 1) * level.rms * 3.0.squareRoot() * env)
                        } else {
                            let t = Double(sampleIndex + j) / rate
                            var v = 0.0
                            for (k, a) in amps.enumerated() { v += a * sin(2 * .pi * 140 * Double(k + 1) * t) }
                            ch[j] = Float(v / norm * level.rms)
                        }
                    }
                    cap.processForTest(buf)
                    sampleIndex += 1024
                }
                let v = FreeVoiceInput(cap.freeVoiceSignals())
                let frame = i > 150 && (i - 150) % 8 == 0
                for (k, sim) in sims.enumerated() {
                    sim.setVoice(v); sim.step(1.0 / 60)
                    if frame {
                        let m = render(r, sim, backdrop: sim.style == .refraction ? bd : nil, tag: "08 \(sim.style.rawValue) Pegel \(level.label) +\(i - 150)")
                        let s = silhouette(m)
                        samples[k].append((s.diameter, m.image, s.box))
                    }
                }
                if frame { louds.append(v.loudness); whispers.append(v.whisper); angers.append(v.anger) }
            }
            func med(_ a: [Double]) -> Double { a.sorted()[a.count / 2] }
            let l = med(louds), w = med(whispers), a = med(angers)
            inputs.append(String(format: "%@ l %.3f (Flüstern %.2f, Wut %.2f)", level.label, l, w, a))
            switch level.label {
            case "Stille": inputsOK = inputsOK && l == 0
            case "Flüstern": inputsOK = inputsOK && w >= 0.8
            case "Normal": inputsOK = inputsOK && (0.48...0.53).contains(l) && w < 0.1
            case "Laut": inputsOK = inputsOK && (0.75...0.80).contains(l) && w < 0.1
            default: inputsOK = inputsOK && (0.94...0.97).contains(l) && a >= 0.5
            }
            for (k, style) in styles.enumerated() {
                let sorted = samples[k].sorted { $0.d < $1.d }, m = sorted[sorted.count / 2]
                diam[style, default: []].append(m.d)
                rows[k][level.label] = ["diameterMedian": m.d, "diameterMin": sorted.first!.d, "diameterMax": sorted.last!.d,
                                        "loudness": l, "whisper": w, "anger": a, "rms": level.rms, "growth": sims[k].growth]
                if ["Normal", "Laut", "Schreien"].contains(level.label) {
                    cells[k].append(Cell(image: m.image, backdrop: .studioDark,
                                         label: "\(name(style)) · \(level.label) · " + String(format: "RMS %.3f · Lautheit %.3f", level.rms, l)
                                            .replacingOccurrences(of: ".", with: ",") + " · Ø \(pct(m.d))",
                                         box: m.box))
                }
            }
        }
        check("Audio-zu-Bild: AudioCapture trennt die Eingangspegel (Normal ~0,50 · Laut ~0,78 · Schreien ~0,96 mit Wut, Flüstern erkannt)",
              inputsOK, inputs.joined(separator: ", "))
        for (k, style) in styles.enumerated() {
            let d = diam[style] ?? []
            let n = name(style)
            rows[k]["pegelStyle"] = style.rawValue
            growthReport.append(rows[k])
            guard d.count == audioLevels.count else { check("\(n): Audio-zu-Bild vollständig", false); continue }
            check("\(n): Audio-zu-Bild (echter AudioCapture-Pfad) in den Zielbändern: Stille 17–21 %, Flüstern 16–21 %, Normal 46–56 %, Laut 62–74 %, Schreien 82–88 %",
                  zip(audioLevels, d).allSatisfy { $0.band.contains($1) },
                  zip(audioLevels, d).map { "\($0.label) \(pct($1))" }.joined(separator: ", "))
            check("\(n): Audio-zu-Bild deutlich getrennt (Normal → Laut ≥ 10, Laut → Schreien ≥ 10 Prozentpunkte)",
                  d[3] - d[2] >= 0.10 && d[4] - d[3] >= 0.10,
                  String(format: "Normal → Laut +%.1f, Laut → Schreien +%.1f Prozentpunkte", (d[3] - d[2]) * 100, (d[4] - d[3]) * 100))
        }
        writeSheet(cells, title: "Pegel-Vergleich · AudioCapture → Simulation → Metal · Normal | Laut | Schreien · gleicher Maßstab (Panel \(Int(FreeBubbleSim.panelSide(for: .medium))) pt, 2×)",
                   cellPx: side, to: out.appendingPathComponent("pegel-vergleich.png"))
        return diam
    }

    /// Wachstumskurve glatt und monoton (rein mathematisch) und am Bild ohne Sprung oder frühes Plateau: echte
    /// Stützstellen (Lautheit 0,56 = P50, 0,72 = P75, 0,87 = P90, synthetisch gehalten, ohne Aufnahmen) liegen der Größe nach
    /// zwischen den Audio-Pegeln Normal (0,504), Laut (0,777) und Schreien (0,957).
    static func checkGrowthCurve(_ r: BubbleRenderer, pegel: [FigureStyle: [Double]]) {
        for style in FigureStyle.sculptedStyles {
            let k = FreeBubbleSim.growthKnots(for: style)
            func g(_ l: Double) -> Double { FreeBubbleSim.growthTarget(loudness: l, knots: k) }
            var mono = true, maxStep = 0.0, prev = g(0)
            for i in 1...1000 { let v = g(Double(i) / 1000); mono = mono && v >= prev; maxStep = max(maxStep, v - prev); prev = v }
            // C¹: Steigung links/rechts jeder Stützstelle gleich (Hermite), keine Knicke
            var kink = 0.0
            for x in [0.504, 0.777, 0.87, 0.957] {
                let h = 1e-5, left = (g(x) - g(x - h)) / h, right = (g(x + h) - g(x)) / h
                kink = max(kink, abs(left - right) / max(1e-6, max(left, right)))
            }
            let edges = g(0.08) == 0 && abs(g(0.957) - 1.04) < 1e-9 && g(1.0) == 1.05 && g(.nan) == 0
            check("\(name(style)): Wachstumskurve glatt (C¹) und streng monoton, Schreien 1,04 wie bisher",
                  mono && maxStep <= 0.008 && kink < 0.01 && edges && g(0.56) > g(0.504) && g(0.72) > g(0.56) && g(0.87) > g(0.777),
                  String(format: "max. Schritt je 0,001: %.4f, größter Knick %.4f %%, g(0,504/0,56/0,72/0,777/0,87/0,957) = %.3f/%.3f/%.3f/%.3f/%.3f/%.3f",
                         maxStep, kink * 100, g(0.504), g(0.56), g(0.72), g(0.777), g(0.87), g(0.957)))
            guard let p = pegel[style], p.count == audioLevels.count else { check("\(name(style)): Stützstellen P50/P75/P90", false); continue }
            var mid: [Double] = []
            for l in [0.56, 0.72, 0.87] {
                let sim = FreeBubbleSim(style: style, seed: 7)
                sim.setState(.speaking)
                let v = FreeVoiceInput(loudness: l, bass: l * 0.92, mid: l, high: l * 0.35, whisper: 0, syllable: 0, phrase: 1, rms: 0.1, anger: 0)
                var d: [Double] = []
                for i in 1...246 {
                    sim.setVoice(v); sim.step(1.0 / 60)
                    if i > 150 && (i - 150) % 8 == 0 { d.append(silhouette(render(r, sim, tag: "09 \(style.rawValue) Stütze \(l) +\(i - 150)")).diameter) }
                }
                mid.append(d.sorted()[d.count / 2])
            }
            let ls = [0.504, 0.56, 0.72, 0.777, 0.87, 0.957]
            let ds = [p[2], mid[0], mid[1], p[3], mid[2], p[4]]
            let slopes = zip(zip(ls.dropLast(), ls.dropFirst()), zip(ds.dropLast(), ds.dropFirst())).map { ($1.1 - $1.0) / ($0.1 - $0.0) }
            growthReport.append(["curveStyle": style.rawValue, "loudness": ls, "diameters": ds, "slopes": slopes,
                                 "knots": ["normal": k.normal, "loud": k.loud, "veryLoud": k.veryLoud]])
            check("\(name(style)): Stützstellen P50/P75/P90 dazwischen — Größe steigt glatt (≤ 1,6 Prozentpunkte je 0,01 Lautheit), P90 klar unter Schreien",
                  slopes.allSatisfy { $0 > 0 && $0 <= 1.6 } && ds[4] <= ds[5] - 0.03,
                  zip(ls, ds).map { String(format: "%.3f → %@", $0, pct($1)) }.joined(separator: ", "))
        }
    }

    /// Bewegte Dauervorschau (`FreeVoiceInput.demo(.talk)`, 2 Zyklen à 5,2 s): Normal-Abschnitt (0,5–2,3 s) im Normal-Band,
    /// Laut-Abschnitt (3,4–4,7 s) im Laut-Band (Median 60–74 %), deutlicher Sprung normal -> laut (≥ 8 Prozentpunkte).
    static func checkPreviewDemo(_ r: BubbleRenderer) {
        for style in FigureStyle.sculptedStyles {
            let sim = FreeBubbleSim(style: style, seed: 7)
            sim.setState(.speaking)
            var normal: [Double] = [], loud: [Double] = [], heldN: [Double] = [], heldL: [Double] = []
            for i in 1...624 {
                let t = Double(i) / 60
                sim.setVoice(FreeVoiceInput.demo(.talk, t: t)); sim.step(1.0 / 60)
                let c = t.truncatingRemainder(dividingBy: 5.2)
                guard i % 8 == 0, (0.5...2.3).contains(c) || (3.4...4.7).contains(c) else { continue }
                let d = silhouette(render(r, sim, tag: "10 \(style.rawValue) Vorschau t=\(String(format: "%.2f", t))")).diameter
                if c < 3 { normal.append(d); heldN.append(sim.loudness) } else { loud.append(d); heldL.append(sim.loudness) }
            }
            func med(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.sorted()[a.count / 2] }
            let n = med(normal), l = med(loud)
            growthReport.append(["previewStyle": style.rawValue, "normal": normal, "loud": loud, "normalMedian": n, "loudMedian": l,
                                 "heldNormalMedian": med(heldN), "heldLoudMedian": med(heldL)])
            check("\(name(style)): Dauervorschau — Normal-Abschnitt 44–58 %, Laut-Abschnitt 60–74 % (Median), Sprung normal → laut ≥ 8 Prozentpunkte",
                  normal.count >= 20 && loud.count >= 16 && (0.44...0.58).contains(n) && (0.60...0.74).contains(l) && l - n >= 0.08,
                  String(format: "Normal %@ (%@–%@, %d Frames, Lautheit %.2f), Laut %@ (%@–%@, %d Frames, Lautheit %.2f), Sprung +%.1f",
                         pct(n), pct(normal.min() ?? 0), pct(normal.max() ?? 0), normal.count, med(heldN),
                         pct(l), pct(loud.min() ?? 0), pct(loud.max() ?? 0), loud.count, med(heldL), (l - n) * 100))
        }
    }

    /// Stil-Miniaturen der Einstellungen (stilspezifischer Ausschnitt um die sprechende Figur): die gewachsene Sprech-Figur darf den
    /// Ausschnitt nicht anschneiden (Randpixel mit Deckkraft) und muss ihn sichtbar füllen.
    static func checkStyleThumbnails(_ r: BubbleRenderer) {
        let engine = FigurePreviewEngine(renderer: r)
        for style in FigureStyle.flatStyles {
            let first = engine.requestStyleThumbnail(style, colorId: 1, customColor: .standard) { _ in }
            engine.beginStyleThumbnailBatch()
            let jobs = engine.styleThumbJobsStarted
            let second = engine.requestStyleThumbnail(style, colorId: 6, customColor: customs[0]) { _ in }
            let ready = waitUntil(3) { engine.styleThumbsPending == 0 }
            let fixed = engine.cachedStyleThumbnail(style, colorId: 1, customColor: .standard)
            let custom = engine.cachedStyleThumbnail(style, colorId: 6, customColor: customs[1])
            check("\(name(style)): Farbwechsel während und nach dem Rendern nutzt dieselbe Miniatur",
                  first.scheduled && second.scheduled && ready && fixed != nil && fixed === custom && engine.styleThumbJobsStarted == jobs)
        }
        for style in FigureStyle.allCases where style.isFreeFloating {
            guard let img = FigurePreviewEngine.renderFreeThumbnail(renderer: r, style: style, colorId: 0, customColor: .standard),
                  let data = img.dataProvider?.data, let p = CFDataGetBytePtr(data) else {
                check("\(name(style)): Stil-Miniatur rendert", false); continue
            }
            let w = img.width, h = img.height, bpr = img.bytesPerRow
            var edge = 0, covered = 0
            for y in 0..<h {
                for x in 0..<w where p[y * bpr + x * 4 + 3] > 8 {
                    covered += 1
                    if x == 0 || y == 0 || x == w - 1 || y == h - 1 { edge += 1 }
                }
            }
            let fill = Double(covered) / Double(w * h)
            check("\(name(style)): Stil-Miniatur ohne angeschnittene Kante, Figur füllt sie", edge == 0 && fill > 0.10,
                  "Randpixel \(edge), gedeckt \(pct(fill)) von \(w)×\(h)")
        }
    }

    /// Freier Stimm-Kanal (`AudioCapture.freeVoiceSignals`): dB-Kennlinie, 3 Bänder, flinkes Flüstern, NaN-Sicherheit, Nullung.
    static func checkVoiceChannel() {
        // 1. Kennlinie: Audio und Simulation identisch, Stützstellen, monoton
        var maxDiff = 0.0, mono = true, prev = -1.0
        var r = 0.0
        while r <= 0.5 {
            let a = FreeVoiceSignals.loudness(rms: r), b = FreeVoiceInput.loudness(rms: r)
            maxDiff = max(maxDiff, abs(a - b)); mono = mono && a >= prev - 1e-12; prev = a
            r += 0.0005
        }
        let pts: [(Double, Double)] = [(0.003, 0), (0.005, 0.08), (0.018, 0.25), (0.025, 0.35), (0.070, 0.62), (0.080, 0.66), (0.160, 0.86), (0.180, 0.88), (0.30, 1.0)]
        let ptsOK = pts.allSatisfy { abs(FreeVoiceSignals.loudness(rms: $0.0) - $0.1) < 1e-9 }
        check("Lautheit: dB-Kennlinie (Stille 0 · Flüstern 0,08–0,25 · normal 0,35–0,62 · laut 0,66–0,86 · Schreien ≥ 0,88), monoton, Audio = Simulation",
              maxDiff == 0 && mono && ptsOK && FreeVoiceSignals.loudness(rms: .nan) == 0 && FreeVoiceSignals.loudness(rms: 1) == 1,
              String(format: "max. Abweichung %.1e", maxDiff))

        // 2. Echte Puffer durch die Aufnahme-Verarbeitung (ohne Engine/Gerät)
        let rate = 48_000.0
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else {
            check("Stimm-Kanal: Testformat", false); return
        }
        var phase = 0.0, noise: UInt32 = 12345
        func feed(_ cap: AudioCapture, seconds: Double, _ gen: (Double) -> Float) {
            var n = Int(seconds * rate / 1024)
            while n > 0 {
                guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1024), let ch = buf.floatChannelData?[0] else { return }
                buf.frameLength = 1024
                for i in 0..<1024 { ch[i] = gen(phase); phase += 1 / rate; _ = i }
                cap.processForTest(buf)
                n -= 1
            }
        }
        func white() -> Float { noise = noise &* 1_664_525 &+ 1_013_904_223; return Float(Double(noise) / 4_294_967_296 * 2 - 1) }
        // Stimmhafter Klang: Grundton 140 Hz + abfallende Obertöne, auf Ziel-RMS normiert
        func voiced(_ rms: Double) -> (Double) -> Float {
            let norm = (0.5 * (1 + 0.36 + 0.16 + 0.09 + 0.05 + 0.03)).squareRoot()
            return { t in
                var v = 0.0
                for (k, a) in [1.0, 0.6, 0.4, 0.3, 0.22, 0.17].enumerated() { v += a * sin(2 * .pi * 140 * Double(k + 1) * t) }
                return Float(v / norm * rms)
            }
        }
        var rows: [String] = [], ok = true
        func level(_ label: String, _ rms: Double, _ want: ClosedRange<Double>) {
            let cap = AudioCapture()
            feed(cap, seconds: 0.6, voiced(rms))
            let v = cap.freeVoiceSignals()
            let good = want.contains(v.loudness) && v.whisper < 0.08
            ok = ok && good
            rows.append(String(format: "%@ RMS %.3f -> %.2f", label, rms, v.loudness))
        }
        let silentCap = AudioCapture()
        feed(silentCap, seconds: 0.4) { _ in 0 }
        ok = ok && silentCap.freeVoiceSignals() == FreeVoiceSignals.silent
        level("normal", 0.045, 0.45...0.56)
        level("laut", 0.12, 0.72...0.82)
        level("Schreien", 0.25, 0.92...0.98)
        check("Stimm-Kanal: Stille 0, normales < lautes Sprechen < Schreien ohne frühes Deckeln", ok, rows.joined(separator: ", "))

        // 3. Bänder
        func tone(_ f: Double) -> FreeVoiceSignals {
            let cap = AudioCapture()
            feed(cap, seconds: 0.4) { t in Float(0.05 * 1.41421356 * sin(2 * .pi * f * t)) }
            return cap.freeVoiceSignals()
        }
        let lo = tone(150), mi = tone(1000), hi = tone(5000)
        check("Stimm-Kanal: 3 Bänder trennen (150 Hz Bass, 1 kHz Mitte, 5 kHz Höhen)",
              lo.bass > lo.mid + 0.1 && lo.bass > lo.high + 0.1 && mi.mid > mi.bass + 0.1 && mi.mid > mi.high + 0.05 && hi.high > hi.mid + 0.1 && hi.high > hi.bass + 0.1,
              String(format: "150 Hz %.2f/%.2f/%.2f · 1 kHz %.2f/%.2f/%.2f · 5 kHz %.2f/%.2f/%.2f",
                     lo.bass, lo.mid, lo.high, mi.bass, mi.mid, mi.high, hi.bass, hi.mid, hi.high))

        // 4. Flinkes Flüstern: Rauschen knapp über dem Noise-Gate -> an; normale Stimme -> sofort aus
        let wc = AudioCapture()
        feed(wc, seconds: 0.30) { _ in white() * 0.0173 }   // RMS ≈ 0,010
        let wOn = wc.freeVoiceSignals().whisper
        feed(wc, seconds: 0.25) { _ in 0 }                  // Pause hält
        let wHold = wc.freeVoiceSignals().whisper
        feed(wc, seconds: 0.11, voiced(0.05))
        let wOff = wc.freeVoiceSignals().whisper
        check("Stimm-Kanal: Flüstern in ≤ 0,3 s erkannt, trägt durch Pausen, bricht bei normaler Stimme in ≤ 0,11 s ab",
              wOn > 0.6 && wHold > 0.45 && wOff < 0.12, String(format: "an %.2f, Pause %.2f, normal %.2f", wOn, wHold, wOff))

        // 5. NaN/Inf-Puffer, Nullung bei stop()
        let nc = AudioCapture()
        feed(nc, seconds: 0.2) { t in Int(t * rate) % 7 == 0 ? .nan : (Int(t * rate) % 11 == 0 ? .infinity : Float(0.05 * sin(2 * .pi * 300 * t))) }
        let nv = nc.freeVoiceSignals()
        let finite = [nv.loudness, nv.bass, nv.mid, nv.high, nv.whisper, nv.syllable, nv.phrase, nv.rms, nv.anger].allSatisfy { $0.isFinite }
        _ = nc.stop()
        check("Stimm-Kanal: NaN/Inf-Puffer bleiben endlich, stop() nullt den Kanal",
              finite && nv.loudness > 0.2 && nc.freeVoiceSignals() == FreeVoiceSignals.silent)
    }
}

// MARK: - 0.4.2: Klangfarbe -> Form (Laute bei gleichem Pegel, Sprachfluss, Allokationen)

/// Zählt Heap-Allokationen eines Threads über den Hook `malloc_logger` von libmalloc (nur Prüfläufe).
private typealias FreeTestMallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
private var freeTestAllocThread: UInt64 = 0
private var freeTestAllocCount: Int = 0
private let freeTestAllocLogger: FreeTestMallocLogger = { type, _, _, _, _, _ in
    guard type & 2 != 0 else { return }   // MALLOC_LOG_TYPE_ALLOCATE
    var tid: UInt64 = 0
    pthread_threadid_np(nil, &tid)
    if tid == freeTestAllocThread { freeTestAllocCount += 1 }
}

extension FreeStyleTest {
    /// Laut-Synthese bei exakt gleichem RMS (Formant-Obertöne bzw. Band-Rauschen), deterministisch.
    enum TestPhone: String, CaseIterable {
        case silence = "Stille", uu = "Uuu", aa = "Aaa", ii = "Iii", ss = "Sss", sch = "Sch", ptk = "P/T/K", shout = "Schreien"
    }

    static func phoneSamples(_ p: TestPhone, rate: Double, seconds: Double, rms: Double = 0.060, f0Override: Double? = nil) -> [Float] {
        let n = Int(seconds * rate)
        var out = [Float](repeating: 0, count: n)
        var seed: UInt32 = 0x1234_5678 &+ UInt32(p.rawValue.unicodeScalars.reduce(0) { $0 &* 31 &+ $1.value })
        func rnd() -> Double { seed = seed &* 1_664_525 &+ 1_013_904_223; return Double(seed) / 4_294_967_296 }
        let nyq = rate / 2
        func vowel(_ f0: Double, _ f1: Double, _ f2: Double, from: Int, to: Int) {
            var ph = [Double](repeating: 0, count: 64)
            for i in from..<to {
                let t = Double(i) / rate
                let f = f0 * (1 + 0.006 * sin(2 * .pi * 4.6 * t))
                var v = 0.0
                for k in 1...60 {
                    let fk = f * Double(k)
                    if fk > min(5200, nyq * 0.9) { break }
                    func res(_ F: Double, _ B: Double) -> Double { 1 / (1 + ((fk - F) / B) * ((fk - F) / B)) }
                    let a = (f0 / fk) * (res(f1, 90) + 0.8 * res(f2, 130) + 0.04)
                    ph[k] += 2 * .pi * fk / rate
                    v += a * sin(ph[k])
                }
                out[i] = Float(v)
            }
        }
        func noise(_ lo: Double, _ hi0: Double, from: Int, to: Int) {
            let hi = min(hi0, nyq * 0.95)
            let parts = (0..<240).map { _ in (lo + (hi - lo) * rnd(), 2 * .pi * rnd()) }
            for i in from..<to {
                let t = Double(i) / rate
                var v = 0.0
                for (f, ph) in parts { v += sin(2 * .pi * f * t + ph) }
                out[i] = Float(v)
            }
        }
        func normalize(_ from: Int, _ to: Int, _ target: Double) {
            guard to > from else { return }
            var e = 0.0
            for i in from..<to { e += Double(out[i]) * Double(out[i]) }
            let r = (e / Double(to - from)).squareRoot()
            guard r > 0 else { return }
            for i in from..<to { out[i] = Float(Double(out[i]) / r * target) }
        }
        switch p {
        case .silence: break
        case .uu: vowel(f0Override ?? 130, 320, 750, from: 0, to: n); normalize(0, n, rms)
        case .aa: vowel(f0Override ?? 140, 750, 1200, from: 0, to: n); normalize(0, n, rms)
        case .ii: vowel(f0Override ?? 160, 300, 2350, from: 0, to: n); normalize(0, n, rms)
        case .ss: noise(5500, 9500, from: 0, to: n); normalize(0, n, rms)
        case .sch: noise(2400, 4500, from: 0, to: n); normalize(0, n, rms)
        case .shout: vowel(f0Override ?? 180, 800, 1300, from: 0, to: n); normalize(0, n, 0.25)
        case .ptk:
            // „a … pa · ta · ka“: Vokal-Vorlauf, dann je 18-ms-Plosiv (P tief, T hoch, K mittel) mit kurzer Verschlusspause und Vokal.
            // Jeder Burst liegt ehrlich auf demselben Pegel wie die Vokale (RMS im 18-ms-Fenster = `rms`, ohne Anhebung).
            vowel(140, 750, 1200, from: 0, to: n); normalize(0, n, rms)
            for (k, band) in ptkBands.enumerated() {
                let at = Int((ptkTimes[k] * rate).rounded()), clo = Int(0.045 * rate), burst = Int(0.018 * rate)
                guard at + burst < n else { break }
                for i in max(0, at - clo)..<at { out[i] = 0 }
                noise(band.0, band.1, from: at, to: at + burst); normalize(at, at + burst, rms)
            }
        }
        return out
    }

    /// Zeitpunkte der Plosive im P/T/K-Signal (s) und ihre Rausch-Bänder (Hz): P tief, T hoch, K mittel.
    static let ptkTimes = [0.60, 0.87, 1.14]
    static let ptkBands: [(Double, Double)] = [(200, 1200), (3500, 8000), (1500, 3000)]

    /// RMS eines Ausschnitts (Rohpegel-Prüfung der Testsignale).
    static func rmsOf(_ s: [Float], _ from: Int, _ to: Int) -> Double {
        guard to > from, from >= 0, to <= s.count else { return 0 }
        var e = 0.0
        for i in from..<to { e += Double(s[i]) * Double(s[i]) }
        return (e / Double(to - from)).squareRoot()
    }

    /// Ein Signal in Tap-Puffern der echten Größe (`AudioCapture.tapBufferSize`) durch einen frischen `AudioCapture` schicken;
    /// `sample` bekommt nach jedem Puffer die Zeit des Pufferendes (s) und den Snapshot.
    static func feedTap(_ s: [Float], rate: Double, block: Int? = nil, sample: (Double, FreeVoiceSignals) -> Void) {
        let b = block ?? Int(AudioCapture.tapBufferSize(for: rate))
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(b)), let ch = buf.floatChannelData?[0] else { return }
        let cap = AudioCapture()
        var i = 0
        while i + b <= s.count {
            for j in 0..<b { ch[j] = s[i + j] }
            buf.frameLength = AVAudioFrameCount(b)
            cap.processForTest(buf)
            i += b
            sample(Double(i) / rate, cap.freeVoiceSignals())
        }
    }

    /// Pflicht-Test 1a: Klangfarben-Kanal bei 48 kHz und 16 kHz, alle Laute bei RMS 0,060.
    static func checkTimbreChannel() {
        for rate in [48_000.0, 16_000.0] {
            guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else {
                check("Klangfarbe \(Int(rate / 1000)) kHz: Testformat", false); continue
            }
            let block = Int(AudioCapture.tapBufferSize(for: rate))   // echte Tap-Puffergröße (48 kHz 1024, 16 kHz 341)
            func run(_ s: [Float], sample: (Double, FreeVoiceSignals) -> Void) {
                let cap = AudioCapture()
                var i = 0
                guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(block)), let ch = buf.floatChannelData?[0] else { return }
                while i + block <= s.count {
                    for j in 0..<block { ch[j] = s[i + j] }
                    buf.frameLength = AVAudioFrameCount(block)
                    cap.processForTest(buf)
                    i += block
                    sample(Double(i) / rate, cap.freeVoiceSignals())
                }
            }
            func steady(_ p: TestPhone) -> FreeVoiceSignals {
                var acc: [FreeVoiceSignals] = []
                run(phoneSamples(p, rate: rate, seconds: 0.7)) { t, v in if t > 0.35 { acc.append(v) } }
                guard !acc.isEmpty else { return .silent }
                var m = acc[0]
                func avg(_ k: KeyPath<FreeVoiceSignals, Double>) -> Double { acc.map { $0[keyPath: k] }.reduce(0, +) / Double(acc.count) }
                m.centroid = avg(\.centroid); m.sibilance = avg(\.sibilance); m.flatness = avg(\.flatness); m.flux = avg(\.flux)
                m.vowelOpen = avg(\.vowelOpen); m.vowelBright = avg(\.vowelBright); m.loudness = avg(\.loudness); m.chest = avg(\.chest)
                m.openMid = avg(\.openMid); m.upperMid = avg(\.upperMid); m.presence = avg(\.presence); m.voiced = avg(\.voiced)
                return m
            }
            let u = steady(.uu), a = steady(.aa), i = steady(.ii), s = steady(.ss), sch = steady(.sch), sil = steady(.silence)
            let tag = "\(Int(rate / 1000)) kHz"
            func f(_ v: FreeVoiceSignals) -> String {
                String(format: "L %.2f c %.2f sib %.2f flat %.2f open %.2f bright %.2f flx %.2f", v.loudness, v.centroid, v.sibilance, v.flatness,
                       v.vowelOpen, v.vowelBright, v.flux).replacingOccurrences(of: ".", with: ",")
            }
            timbreReport.append(["rate": rate, "U": f(u), "A": f(a), "I": f(i), "S": f(s), "Sch": f(sch), "Stille": f(sil)])
            let loud = [u, a, i, s, sch].map(\.loudness)
            check("Klangfarbe \(tag): gleicher Pegel (RMS 0,060) -> gleiche Lautheit für U/A/I/S/Sch (±0,03), Stille = 0",
                  (loud.max()! - loud.min()!) <= 0.06 && sil.loudness == 0 && sil.centroid == 0 && sil.flux == 0,
                  loud.map { String(format: "%.3f", $0) }.joined(separator: " / "))
            check("Klangfarbe \(tag): Schwerpunkt I > A > U (je ≥ 0,08), Zischlaute S/Sch ≥ 0,85",
                  i.centroid > a.centroid + 0.08 && a.centroid > u.centroid + 0.08 && s.centroid >= 0.85 && sch.centroid >= 0.85,
                  "U \(f(u)) · A \(f(a)) · I \(f(i)) · S \(f(s)) · Sch \(f(sch))")
            check("Klangfarbe \(tag): Zischen S ≫ U (Δ ≥ 0,7), Flachheit S/Sch ≫ A (Δ ≥ 0,7), Vokale stimmhaft",
                  s.sibilance - u.sibilance >= 0.7 && s.flatness - a.flatness >= 0.7 && sch.flatness - a.flatness >= 0.7 && min(u.voiced, a.voiced, i.voiced) > 0.8,
                  String(format: "sib S %.2f / U %.2f · flat S %.2f / Sch %.2f / A %.2f · stimmhaft U/A/I %.2f/%.2f/%.2f",
                         s.sibilance, u.sibilance, s.flatness, sch.flatness, a.flatness, u.voiced, a.voiced, i.voiced))
            check("Klangfarbe \(tag): Vokalform A offen (≥ 0,6, I ≤ 0,25), I hell (≥ 0,6, U ≤ 0,25)",
                  a.vowelOpen >= 0.6 && i.vowelOpen <= 0.25 && i.vowelBright >= 0.6 && u.vowelBright <= 0.25,
                  String(format: "offen A/U/I %.2f/%.2f/%.2f · hell I/A/U %.2f/%.2f/%.2f", a.vowelOpen, u.vowelOpen, i.vowelOpen, i.vowelBright, a.vowelBright, u.vowelBright))
            // Plosive: Flux-Spitzen ≤ 40 ms nach jedem Burst, ruhiger Vokal davor ≤ 0,15; T heller als P
            var flux: [(Double, Double, Double)] = []
            run(phoneSamples(.ptk, rate: rate, seconds: 1.45)) { t, v in flux.append((t, v.flux, v.fluxHigh)) }
            let quiet = flux.filter { $0.0 > 0.30 && $0.0 < 0.52 }.map(\.1).max() ?? 1
            let peaks = ptkTimes.map { b in flux.filter { $0.0 >= b && $0.0 <= b + 0.045 }.map(\.1).max() ?? 0 }
            // Höhenanteil im Moment des Auslösens (erste Messung ≥ 0,4 nach dem Burst – so liest ihn die Simulation)
            let hiP = flux.first { $0.0 >= ptkTimes[0] && $0.0 <= ptkTimes[0] + 0.045 && $0.1 >= 0.4 }?.2 ?? 0
            let hiT = flux.first { $0.0 >= ptkTimes[1] && $0.0 <= ptkTimes[1] + 0.045 && $0.1 >= 0.4 }?.2 ?? 0
            check("Klangfarbe \(tag): Flux-Spitze ≤ 45 ms nach P, T, K (≥ 0,6), ruhiger Vokal ≤ 0,15, T heller als P (beim Auslösen)",
                  peaks.allSatisfy { $0 >= 0.6 } && quiet <= 0.15 && hiT > hiP,
                  String(format: "P %.2f · T %.2f · K %.2f · Vokal max %.2f · Höhenanteil P %.2f / T %.2f", peaks[0], peaks[1], peaks[2], quiet, hiP, hiT))
            // Tonhöhe: A bei 110 Hz -> 220 Hz -> 110 Hz
            var pitch: [(Double, Double)] = []
            let p110 = phoneSamples(.aa, rate: rate, seconds: 0.6, f0Override: 110), p220 = phoneSamples(.aa, rate: rate, seconds: 0.6, f0Override: 220)
            run(p110 + p220 + p110) { t, v in pitch.append((t, v.pitch)) }
            func at(_ t: Double) -> Double { pitch.filter { abs($0.0 - t) < 0.03 }.map(\.1).reduce(0, +) / Double(max(1, pitch.filter { abs($0.0 - t) < 0.03 }.count)) }
            let a1 = at(0.55), b1 = at(1.15), c1 = at(1.75)
            check("Klangfarbe \(tag): Tonhöhe folgt 110 -> 220 -> 110 Hz (steigt ≥ 0,8, fällt wieder unter 0)",
                  b1 - a1 >= 0.8 && b1 >= 0.7 && c1 < -0.3, String(format: "110 Hz %+.2f · 220 Hz %+.2f · 110 Hz %+.2f", a1, b1, c1))
        }
        checkPlosiveLatency()
        checkPlosivePhaseSweep()
        checkPlosiveBurstHold()
        checkNyquistBands()
        checkFFTSetupSafety()
        checkTimbreAllocations()
    }

    /// Plosive kommen unabhängig von der Pufferphase schnell an (echte Tap-Puffergröße: 16 kHz 341, 48 kHz 1024 Samples).
    /// „a … pa · ta · ka“ bei RMS 0,060 (Bursts ehrlich 0,060) wird so zeitversetzt, dass jeder der drei Bursts einmal
    /// 1 Sample hinter einer Puffergrenze, einmal in der Puffermitte und einmal 2 Samples vor dem Pufferende beginnt.
    /// Gemessen am Snapshot (Pufferende, so liest ihn die Simulation): Burst-Beginn -> flux > 0,40 (≤ 38 ms) und Höhenanteil in
    /// diesem Moment (T ≥ 0,55, P ≤ 0,20).
    static func checkPlosiveLatency() {
        var rows: [[String: Any]] = []
        for rate in [16_000.0, 48_000.0] {
            let block = Int(AudioCapture.tapBufferSize(for: rate))
            let base = phoneSamples(.ptk, rate: rate, seconds: 1.45)
            let ats = ptkTimes.map { Int(($0 * rate).rounded()) }
            var lat = [[Double]](repeating: [], count: 3), hi = [[Double]](repeating: [], count: 3), missed = 0, phases = Set<Int>()
            for b in 0..<3 {
                for p in [1, block / 2, block - 2] {
                    let off = ((p - ats[b]) % block + block) % block
                    let sig = [Float](repeating: 0, count: off) + base
                    var hit = [Double?](repeating: nil, count: 3), hiAt = [Double](repeating: -1, count: 3)
                    feedTap(sig, rate: rate) { t, v in
                        for k in 0..<3 where hit[k] == nil {
                            let on = Double(ats[k] + off) / rate
                            if t >= on && t <= on + 0.120 && v.flux > 0.40 { hit[k] = t - on; hiAt[k] = v.fluxHigh }
                        }
                    }
                    phases.insert((ats[b] + off) % block)
                    for k in 0..<3 {
                        if let h = hit[k] { lat[k].append(h); hi[k].append(hiAt[k]) } else { missed += 1 }
                    }
                }
            }
            let tag = "\(Int(rate / 1000)) kHz (Tap \(block))"
            let maxLat = lat.map { $0.max() ?? 1 }
            let ok = missed == 0 && maxLat.allSatisfy { $0 <= 0.038 } && (hi[1].min() ?? 0) >= 0.55 && (hi[0].max() ?? 1) <= 0.20
            let detail = String(format: "max. Latenz P/T/K %.1f / %.1f / %.1f ms · Höhenanteil T min %.2f · P max %.2f · K %.2f–%.2f · %d Läufe, Phasen %@, verfehlt %d",
                                maxLat[0] * 1000, maxLat[1] * 1000, maxLat[2] * 1000, hi[1].min() ?? 0, hi[0].max() ?? 1,
                                hi[2].min() ?? 0, hi[2].max() ?? 0, lat[0].count, phases.sorted().map(String.init).joined(separator: "/"), missed)
                .replacingOccurrences(of: ".", with: ",")
            check("Plosiv-Latenz \(tag): P/T/K bei jeder Pufferphase (auch 1 Sample hinter der Grenze) ≤ 38 ms flux > 0,40, T hell (≥ 0,55), P dumpf (≤ 0,20)",
                  ok, detail)
            rows.append(["rate": rate, "tapBuffer": block, "maxLatencyMsPTK": maxLat.map { $0 * 1000 }, "latencyMs": lat.map { $0.map { $0 * 1000 } },
                         "fluxHighPTK": hi, "missed": missed])
        }
        check("Tap-Puffergröße hält ~21,3 ms über alle Raten (48 kHz 1024, 44,1 kHz 941, 16 kHz 341 = fileChunk16k, 8 kHz 256)",
              AudioCapture.tapBufferSize(for: 48_000) == 1024 && AudioCapture.tapBufferSize(for: 44_100) == 941
                && Int(AudioCapture.tapBufferSize(for: 16_000)) == AudioCapture.fileChunk16k && AudioCapture.tapBufferSize(for: 8_000) == 256
                && AudioCapture.tapBufferSize(for: 192_000) == 2048 && AudioCapture.tapBufferSize(for: .nan) == 1024,
              [8_000.0, 16_000, 22_050, 44_100, 48_000, 96_000, 192_000].map { "\(Int($0)): \(AudioCapture.tapBufferSize(for: $0))" }.joined(separator: " · "))
        timbreReport.append(["plosiveLatency": rows])
    }

    /// 0.4.2 (Mini-Fix): Voller Phasen-Sweep – der Plosiv-Anschlag fällt auf JEDE Position im Tap-Puffer (16 kHz alle 341, 48 kHz
    /// alle 1.024 Versätze). Pro Burst zählt der erste Snapshot mit flux > 0,40: ≤ 38 ms nach Burst-Beginn, P dumpf (≤ 0,20; vorher
    /// bei 48 kHz in 86/1.024 Phasen bis 0,71 durch ausklingenden Flux/Höhenanteil des Vorlauts), T hell (≥ 0,55). 0 Ausreißer.
    static func checkPlosivePhaseSweep() {
        var rows: [[String: Any]] = []
        for rate in [16_000.0, 48_000.0] {
            let block = Int(AudioCapture.tapBufferSize(for: rate))
            let base = phoneSamples(.ptk, rate: rate, seconds: 1.45)
            let ats = ptkTimes.map { Int(($0 * rate).rounded()) }
            var maxLat = [0.0, 0.0, 0.0], maxP = 0.0, minT = 1.0, bad = 0, missed = 0
            for off in 0..<block {
                let sig = [Float](repeating: 0, count: off) + base
                var seen = [Bool](repeating: false, count: 3)
                feedTap(sig, rate: rate) { t, v in
                    let end = Int((t * rate).rounded())
                    for k in 0..<3 where !seen[k] {
                        let el = Double(end - ats[k] - off) / rate
                        guard el >= 0 && el < 0.100 && v.flux > 0.40 else { continue }
                        seen[k] = true
                        maxLat[k] = max(maxLat[k], el)
                        if k == 0 { maxP = max(maxP, v.fluxHigh) }
                        if k == 1 { minT = min(minT, v.fluxHigh) }
                        if el > 0.038 || (k == 0 && v.fluxHigh > 0.20) || (k == 1 && v.fluxHigh < 0.55) { bad += 1 }
                    }
                }
                missed += seen.filter { !$0 }.count
            }
            let tag = "\(Int(rate / 1000)) kHz (Tap \(block))"
            check("Plosiv-Phasen-Sweep \(tag): alle \(block) Pufferphasen, P ≤ 0,20 · T ≥ 0,55 · ≤ 38 ms · 0 Ausreißer",
                  bad == 0 && missed == 0,
                  String(format: "max. Latenz P/T/K %.1f / %.1f / %.1f ms · P max %.3f · T min %.3f · Ausreißer %d/%d · verfehlt %d",
                         maxLat[0] * 1000, maxLat[1] * 1000, maxLat[2] * 1000, maxP, minT, bad, block * 3, missed).replacingOccurrences(of: ".", with: ","))
            rows.append(["rate": rate, "phases": block, "maxLatencyMsPTK": maxLat.map { $0 * 1000 }, "pMaxFluxHigh": maxP, "tMinFluxHigh": minT,
                         "violations": bad, "missed": missed])
        }
        timbreReport.append(["plosivePhaseSweep": rows])
    }

    /// 0.4.2 (Mini-Fix): T hält seinen hellen Höhenanteil auch beim direkt folgenden Vokal-Wiedereinsatz (ohne Pause). Gehaltenes A,
    /// 45 ms Verschluss, 18-ms-T-Burst (RMS 0,060), dann sofort wieder A (48 kHz, Tap 1024). Jeder Snapshot mit flux > 0,40 in den
    /// ersten 60 ms (u. a. +3 ms und +25 ms): T ≥ 0,55; die A-Gegenprobe bleibt dumpf (≤ 0,20).
    static func checkPlosiveBurstHold() {
        let rate = 48_000.0, renderFrame = 40
        let at = Int(((Double(renderFrame) / 60 - 0.030) * rate).rounded()), clo = Int(0.045 * rate), burst = Int(0.018 * rate)
        var base = phoneSamples(.aa, rate: rate, seconds: Double(renderFrame) / 60 + 0.05)
        for i in (at - clo)..<at { base[i] = 0 }
        let ptk = phoneSamples(.ptk, rate: rate, seconds: 1.45)
        let tAt = Int((ptkTimes[1] * rate).rounded())
        var sigA = base, sigT = base
        let ra = rmsOf(sigA, at, at + burst)
        for i in at..<(at + burst) { sigA[i] = Float(Double(sigA[i]) / ra * 0.060) }
        for i in 0..<burst { sigT[at + i] = ptk[tAt + i] }
        let rt = rmsOf(sigT, at, at + burst)
        for i in at..<(at + burst) { sigT[i] = Float(Double(sigT[i]) / rt * 0.060) }
        var tHigh: [Double] = [], aHigh: [Double] = []
        for (isT, sig) in [(false, sigA), (true, sigT)] {
            feedTap(sig, rate: rate) { t, v in
                let dt = t - Double(at) / rate
                guard dt >= 0 && dt <= 0.060 && v.flux > 0.40 else { return }
                if isT { tHigh.append(v.fluxHigh) } else { aHigh.append(v.fluxHigh) }
            }
        }
        check("T-Burst hält den Höhenanteil über den Vokal-Wiedereinsatz (T ≥ 0,55 in jedem Snapshot der ersten 60 ms, A-Gegenprobe ≤ 0,20)",
              tHigh.count >= 2 && (tHigh.min() ?? 0) >= 0.55 && !aHigh.isEmpty && (aHigh.max() ?? 1) <= 0.20,
              String(format: "T %@ · A max %.3f", tHigh.map { String(format: "%.3f", $0) }.joined(separator: "/"), aHigh.max() ?? 1)
                .replacingOccurrences(of: ".", with: ","))
        timbreReport.append(["plosiveBurstHold": ["tHigh": tHigh, "aHigh": aHigh]])
    }

    /// Beide Stile erhalten dieselben zwölf deterministischen Lautfolgen und dieselbe Retina-Auflösung.
    static func checkAttachment(_ r: BubbleRenderer, style: FigureStyle) {
        var seed: UInt64 = 12345
        func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        let phones: [FreeVoiceInput.Phone] = [.a, .a, .u, .o, .i, .e, .s, .sch, .plosiveLow, .plosiveHigh, .pause]
        var total = 0, broken = 0, holesMax = 0, componentsMax = 0, worstShare = 1.0
        for run in 0..<12 {
            let sim = FreeBubbleSim(style: style, seed: 7)
            sim.setState(.speaking)
            var left = 0, ph = FreeVoiceInput.Phone.a, rmsT = 0.05, flux = 0.0
            for f in 0..<720 {
                if left == 0 {
                    ph = phones[Int(rnd() * Double(phones.count))]
                    left = 5 + Int(rnd() * 14)
                    rmsT = pow(10, -2.0 + 1.2 * rnd() + (run % 3 == 2 ? 0.5 : 0))
                    if ph == .plosiveLow || ph == .plosiveHigh { flux = 1 }
                }
                left -= 1
                var w = FreeVoiceInput()
                w.applyPhone(ph, weight: 1)
                let syl = max(0, sin(Double(f) * 0.45 + Double(run)))
                let rms = ph == .pause ? 0 : rmsT * (0.5 + 0.5 * syl)
                w.rms = rms; w.loudness = FreeVoiceInput.loudness(rms: rms); w.bass = w.loudness * 0.9; w.mid = w.loudness; w.high = w.loudness * 0.4
                w.syllable = ph == .pause ? 0 : syl; w.phrase = 1
                flux *= 0.80
                w.flux = flux; w.fluxHigh = ph == .plosiveHigh ? 0.9 : 0.05; w.pitch = sin(Double(f) * 0.05) * 0.8
                sim.setVoice(w); sim.step(1.0 / 60)
                guard f % 3 == 0 else { continue }
                autoreleasepool {
                    guard let im = r.renderFreeOffscreen(sim: sim, style: sim.style, colorIndex: 3, customColor: nil, size: .medium, backdrop: nil, pixelScale: 2),
                          let d = im.dataProvider?.data else { return }
                    let p = CFDataGetBytePtr(d)!, row = im.width * 4
                    var raw = [UInt8](repeating: 0, count: row * im.height)
                    raw.withUnsafeMutableBufferPointer { dest in
                        for y in 0..<im.height { (dest.baseAddress! + row * y).update(from: p + im.bytesPerRow * y, count: row) }
                    }
                    let t = topology(raw, w: im.width, h: im.height)
                    total += 1
                    holesMax = max(holesMax, t.holes); componentsMax = max(componentsMax, t.components)
                    if t.components != 1 || t.holes != 0 { broken += 1; worstShare = min(worstShare, t.mainShare) }
                }
            }
        }
        check("\(name(style)): Stress-Lautfolgen (12 × 720 Frames, 2.880 Bilder) — 0 Innenlöcher, 1 zusammenhängendes Teil",
              total == 2880 && broken == 0, "\(total) Bilder, Brüche \(broken), Innenlöcher max \(holesMax) px, Teile max \(componentsMax)")
        growthReport.append([style == .velvetFlower ? "flowerPetalStress" : "berryClusterStress":
                                ["frames": total, "breaks": broken, "holesMax": holesMax, "componentsMax": componentsMax, "mainShareMin": worstShare]])
    }

    /// Bänder oberhalb der Nyquist-Frequenz bleiben leer: bei 8 kHz liegt das Zischband (ab 5200 Hz) außerhalb des Messbaren.
    /// Sinus 3984,375 Hz (letzter Bin unter 4000 Hz) und 3000 Hz bei RMS 0,060 durch den echten Kanal.
    static func checkNyquistBands() {
        func sine(_ f: Double, _ rate: Double) -> [Float] {
            let a = 0.060 * 2.0.squareRoot()
            return (0..<Int(0.7 * rate)).map { Float(a * sin(2 * .pi * f * Double($0) / rate)) }
        }
        func measure(_ f: Double, _ rate: Double) -> (sibMax: Double, pres: Double, cen: Double) {
            var sibMax = 0.0, pres: [Double] = [], cen: [Double] = []
            feedTap(sine(f, rate), rate: rate) { t, v in
                sibMax = max(sibMax, v.sibilance)
                if t > 0.35 { pres.append(v.presence); cen.append(v.centroid) }
            }
            return (sibMax, pres.reduce(0, +) / Double(max(1, pres.count)), cen.reduce(0, +) / Double(max(1, cen.count)))
        }
        let hiTone = measure(3984.375, 8_000), midTone = measure(3000, 8_000)
        let ch = FreeVoiceChannel()
        let x = [Float](repeating: 0, count: 256)
        x.withUnsafeBufferPointer { ch.process($0.baseAddress!, frameLength: 256, sampleRate: 8_000, rms: 0) }
        let b5 = ch.bandBins(5), b4 = ch.bandBins(4)
        let ch16 = FreeVoiceChannel()
        x.withUnsafeBufferPointer { ch16.process($0.baseAddress!, frameLength: 256, sampleRate: 16_000, rms: 0) }
        let s16 = ch16.bandBins(5)
        check("Klangfarbe 8 kHz: Zischband (≥ 5200 Hz) über Nyquist bleibt leer -> Sinus 3984,375 Hz: sibilance exakt 0, Präsenz nur bis < 4000 Hz",
              hiTone.sibMax == 0 && midTone.sibMax == 0 && b5.lo > b5.hi && Double(b4.hi) * b4.binHz < 4000 && hiTone.pres >= 0.5
                && s16.lo <= s16.hi && Double(s16.lo) * s16.binHz >= 5200 && Double(s16.hi) * s16.binHz <= 7800,
              String(format: "3984,375 Hz: sib max %.3f, Präsenz %.2f, Schwerpunkt %.2f · 3000 Hz: sib max %.3f, Präsenz %.2f · Zischband 8 kHz Bins %d…%d (leer) · Präsenz bis %.1f Hz · 16 kHz Zischband %.0f–%.0f Hz",
                     hiTone.sibMax, hiTone.pres, hiTone.cen, midTone.sibMax, midTone.pres, b5.lo, b5.hi, Double(b4.hi) * b4.binHz,
                     Double(s16.lo) * s16.binHz, Double(s16.hi) * s16.binHz).replacingOccurrences(of: ".", with: ","))
        timbreReport.append(["nyquist8k": ["sine3984SibMax": hiTone.sibMax, "sine3984Presence": hiTone.pres, "sine3000SibMax": midTone.sibMax,
                                           "sibBandBins": [b5.lo, b5.hi], "presenceTopHz": Double(b4.hi) * b4.binHz]])
    }

    /// FFT-Setups und Puffer: 64-Byte-Ausrichtung, unabhängige Setups, sicherer Rückfall ohne Setup (kein Absturz, kein Leck,
    /// Pegel-Pfad läuft weiter, Klangfarbe neutral).
    static func checkFFTSetupSafety() {
        var addrs: [Int] = [], sizesOK = true
        do {
            var chans: [FreeVoiceChannel] = []
            for _ in 0..<32 { let c = FreeVoiceChannel(); addrs += c.fftBufferAddresses; sizesOK = sizesOK && c.availableFFTSizes == [512, 1024, 2048]; chans.append(c) }
        }
        let bad = addrs.filter { $0 % FreeVoiceChannel.fftAlignment != 0 }.count
        check("Klangfarbe: FFT-Puffer inRe/inIm/outRe/outIm 64-Byte-ausgerichtet (32 Kanäle, \(addrs.count) Adressen), 3 unabhängige Setups",
              bad == 0 && addrs.count == 128 && sizesOK, "\(bad) nicht ausgerichtet")
        // Rückfall: Setup für 512 fehlt (16 kHz ohne Klangfarbe), 1024 vorhanden (48 kHz mit Klangfarbe)
        var seed: UInt32 = 0xBEEF
        func white(_ n: Int, _ rms: Double) -> [Float] {
            (0..<n).map { _ in seed = seed &* 1_664_525 &+ 1_013_904_223; return Float((Double(seed) / 4_294_967_296 * 2 - 1) * rms * 3.0.squareRoot()) }
        }
        func runDirect(_ c: FreeVoiceChannel, _ s: [Float], _ rate: Double) -> [FreeVoiceSignals] {
            let b = Int(AudioCapture.tapBufferSize(for: rate))
            var out: [FreeVoiceSignals] = [], i = 0
            s.withUnsafeBufferPointer { p in
                while i + b <= s.count {
                    var e: Float = 0
                    for j in 0..<b { e += p[i + j] * p[i + j] }
                    c.process(p.baseAddress! + i, frameLength: b, sampleRate: rate, rms: (e / Float(b)).squareRoot())
                    out.append(c.signals)
                    i += b
                }
            }
            return out
        }
        let fb = FreeVoiceChannel(unavailableFFTSizes: [512]), ref = FreeVoiceChannel()
        let vowel = phoneSamples(.aa, rate: 16_000, seconds: 0.8), hush = white(Int(0.9 * 16_000), 0.010)
        let fv = runDirect(fb, vowel, 16_000), rv = runDirect(ref, vowel, 16_000)
        let fw = runDirect(fb, hush, 16_000)
        let fbLast = fv.last ?? .silent, refLast = rv.last ?? .silent, fwLast = fw.last ?? .silent
        let neutral = (fv + fw).allSatisfy { $0.centroid == 0 && $0.flux == 0 && $0.sibilance == 0 && $0.openMid == 0 && $0.voiced == 0 && !$0.hasTimbre && $0.allFinite }
        let fb48 = runDirect(fb, phoneSamples(.aa, rate: 48_000, seconds: 0.6), 48_000).last ?? .silent
        // Simulation mit Rückfall-Signalen: Größe aus der Lautheit, Artikulation neutral, endlich
        let sim = FreeBubbleSim(style: .velvetFlower, seed: 7)
        sim.setState(.speaking)
        for v in fv { let inp = FreeVoiceInput(v); for _ in 0..<2 { sim.setVoice(inp); sim.step(1.0 / 60) } }
        let geo = sim.geometry
        let simOK = !FreeVoiceInput(fbLast).hasTimbre && sim.growth > 0.2 && sim.artOpen == 0 && sim.artDark == 0 && sim.artBright == 0 && sim.artHiss == 0
            && sim.plosiveCount == 0 && geo.centers.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
        check("Klangfarbe: fehlendes FFT-Setup -> sicherer Pegel-Pfad (hasTimbre false, Lautheit = Referenz, Bänder & Flüstern laufen, Klangfarbe 0, 0 Absturz)",
              neutral && abs(fbLast.loudness - refLast.loudness) <= 0.01 && fbLast.mid >= 0.2 && fbLast.bass > 0 && fbLast.whisper <= 0.05
                && fwLast.whisper >= 0.45 && fb48.hasTimbre && fb48.centroid > 0.1 && ref.availableFFTSizes == [512, 1024, 2048]
                && fb.availableFFTSizes == [1024, 2048] && simOK,
              String(format: "Lautheit Rückfall %.3f / Referenz %.3f · Bänder %.2f/%.2f/%.2f · Flüstern Vokal %.2f / Rauschen %.2f · 48 kHz Klangfarbe %@ (Schwerpunkt %.2f) · Simulation Wachstum %.2f, Plosive %d",
                     fbLast.loudness, refLast.loudness, fbLast.bass, fbLast.mid, fbLast.high, fbLast.whisper, fwLast.whisper,
                     fb48.hasTimbre ? "ja" : "nein", fb48.centroid, sim.growth, sim.plosiveCount).replacingOccurrences(of: ".", with: ","))
        // Teilerfolg/Totalausfall: anlegen, verwenden, freigeben ohne Leck
        var before = malloc_statistics_t(), after = malloc_statistics_t()
        malloc_zone_statistics(nil, &before)
        let x = [Float](repeating: 0.01, count: 1024)
        for k in 0..<300 {
            let c = FreeVoiceChannel(unavailableFFTSizes: k % 3 == 0 ? [512, 1024, 2048] : k % 3 == 1 ? [1024] : [2048])
            x.withUnsafeBufferPointer { c.process($0.baseAddress!, frameLength: 1024, sampleRate: 48_000, rms: 0.01) }
        }
        malloc_zone_statistics(nil, &after)
        let delta = Int(after.size_in_use) - Int(before.size_in_use)
        check("Klangfarbe: Kanäle mit fehlenden Setups geben alles frei (300 × Teil-/Totalausfall, Heap-Zuwachs < 256 KB)", delta < 262_144, "Δ \(delta / 1024) KB")
    }

    /// Pflicht: 0 Heap-Allokationen im Audio-Pfad (`FreeVoiceChannel.process`), Puffer werden mit dem Kanal freigegeben.
    static func checkTimbreAllocations() {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else {
            check("Klangfarbe: Allokations-Zähler verfügbar (malloc_logger)", false); return
        }
        let slot = sym.assumingMemoryBound(to: Optional<FreeTestMallocLogger>.self)
        var rows: [String] = [], ok = true
        for (rate, block) in [(48_000.0, 1024), (16_000.0, 512), (44_100.0, 512)] {
            let ch = FreeVoiceChannel()
            let sig = phoneSamples(.aa, rate: rate, seconds: 0.5) + phoneSamples(.ss, rate: rate, seconds: 0.5) + phoneSamples(.ptk, rate: rate, seconds: 1.45)
            let buf = UnsafeMutablePointer<Float>.allocate(capacity: sig.count)
            buf.initialize(from: sig, count: sig.count)
            defer { buf.deallocate() }
            func pass() {
                var i = 0
                while i + block <= sig.count {
                    var e: Float = 0
                    for j in 0..<block { e += buf[i + j] * buf[i + j] }
                    ch.process(buf + i, frameLength: block, sampleRate: rate, rms: (e / Float(block)).squareRoot())
                    i += block
                }
            }
            pass()   // Aufwärmen (Konfiguration der Rate)
            var tid: UInt64 = 0
            pthread_threadid_np(nil, &tid)
            freeTestAllocCount = 0
            freeTestAllocThread = tid
            let old = slot.pointee
            slot.pointee = freeTestAllocLogger
            pass(); ch.reset(); pass()
            slot.pointee = old
            freeTestAllocThread = 0
            let calls = sig.count / block * 2
            ok = ok && freeTestAllocCount == 0
            rows.append("\(Int(rate)) Hz × \(block): \(calls) Aufrufe, \(freeTestAllocCount) Allokationen")
        }
        check("Klangfarbe: 0 Heap-Allokationen in FreeVoiceChannel.process und reset() (48 / 16 / 44,1 kHz)", ok, rows.joined(separator: " · "))
        // Freigabe: 300 Kanäle anlegen/verwenden/freigeben -> belegter Heap wie vorher
        var before = malloc_statistics_t(), after = malloc_statistics_t()
        malloc_zone_statistics(nil, &before)
        let x = [Float](repeating: 0.01, count: 1024)
        for _ in 0..<300 { let c = FreeVoiceChannel(); x.withUnsafeBufferPointer { c.process($0.baseAddress!, frameLength: 1024, sampleRate: 48_000, rms: 0.01) } }
        malloc_zone_statistics(nil, &after)
        let delta = Int(after.size_in_use) - Int(before.size_in_use)
        check("Klangfarbe: Kanal gibt seine Puffer frei (300 × anlegen/verwenden/freigeben, Heap-Zuwachs < 256 KB)", delta < 262_144, "Δ \(delta / 1024) KB")
    }

    static var timbreReport: [[String: Any]] = []

    /// Pflicht-Test 1b: dieselben Laute (gleicher RMS) durch die echte Kette in 3D – Bogen `laute-vergleich.png`.
    static func phoneSheet(_ r: BubbleRenderer, _ out: URL) {
        let rate = 48_000.0
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1024), let ch = buf.floatChannelData?[0] else {
            check("Laute-Vergleich: Testformat", false); return
        }
        buf.frameLength = 1024
        let styles = FigureStyle.sculptedStyles
        let side = Int((FreeBubbleSim.panelSide(for: .medium) * 2).rounded())
        let bd = backdropImage(.studioDark, side: side).flatMap { RenderBackdrop.fromImage($0, queue: r.queue) }
        let detailStyles: [FigureStyle] = [.refraction, .velvetStar, .berryCluster, .velvetFlower]
        var details = [[Cell]](repeating: [], count: detailStyles.count)
        guard let split = backdropImage(.splitContrast, side: side).flatMap({ RenderBackdrop.fromImage($0, queue: r.queue) }) else {
            check("Detailbogen: strukturierter Hintergrund", false); return
        }
        let cols: [TestPhone] = [.silence, .uu, .aa, .ii, .ss, .ptk, .shout]
        var cells = [[Cell]](repeating: [], count: styles.count)
        var res = [[(m: Metrics, s: Silhouette, sig: FreeVoiceSignals, art: [String: Any])]](repeating: [], count: styles.count)
        var repeatDiff = -1.0
        var rawRMS: [(String, Double)] = []
        for (ci, phone) in cols.enumerated() {
            for rep in 0..<(phone == .uu ? 2 : 1) {
                let cap = AudioCapture()
                let sims = styles.map { FreeBubbleSim(style: $0, seed: 7) }
                for s in sims { s.setState(.speaking) }
                let secs = phone == .ptk ? 1.45 : 1.0
                let sig = phoneSamples(phone, rate: rate, seconds: secs + 0.05)
                if rep == 0 {   // Rohpegel der Eingabe (Burst-Fenster je 18 ms) – nicht aus der Analyse geschätzt
                    switch phone {
                    case .uu, .aa, .ii, .ss: rawRMS.append((phone.rawValue, rmsOf(sig, 0, sig.count)))
                    case .ptk:
                        for (k, nm) in ["P", "T", "K"].enumerated() {
                            let at = Int((ptkTimes[k] * rate).rounded())
                            rawRMS.append((nm, rmsOf(sig, at, at + Int(0.018 * rate))))
                        }
                    default: break
                    }
                }
                // Render-Zeitpunkt: Ende (stehender Laut) bzw. 35 ms nach dem T (Plosiv-Stoß)
                let renderFrame = phone == .ptk ? Int(((ptkTimes[1] + 0.035) * 60).rounded()) : Int(secs * 60)
                var si = 0
                for i in 1...renderFrame {
                    while si + 1024 <= i * 800 && si + 1024 <= sig.count {
                        for j in 0..<1024 { ch[j] = sig[si + j] }
                        cap.processForTest(buf)
                        si += 1024
                    }
                    let v = FreeVoiceInput(cap.freeVoiceSignals())
                    for sim in sims { sim.setVoice(v); sim.step(1.0 / 60) }
                }
                let sv = cap.freeVoiceSignals()
                for (k, sim) in sims.enumerated() {
                    let m = render(r, sim, backdrop: sim.style == .refraction ? bd : nil, tag: "11 \(sim.style.rawValue) Laut \(phone.rawValue)\(rep > 0 ? " Wdh." : "")")
                    if rep > 0 { repeatDiff = max(repeatDiff, meanDiff(m, res[k][1].m)); continue }
                    if phone != .silence, let row = detailStyles.firstIndex(of: sim.style), phone != .aa || sim.style == .berryCluster {
                        let glass = sim.style == .refraction
                        let label = phone == .ptk ? "T (+35 ms)" : phone.rawValue
                        let image = glass ? render(r, sim, backdrop: split, tag: "Detail Lichtbrechung \(label)").image : m.image
                        details[row].append(Cell(image: image, backdrop: glass ? .splitContrast : .studioDark, label: "\(name(sim.style)) · \(label)"))
                    }
                    let s = silhouette(m)
                    let d = sim.debugSummary
                    res[k].append((m, s, sv, d))
                    let lbl = String(format: "%@ · c %.2f · sib %.2f · flx %.2f · Ø %@", phone.rawValue, sv.centroid, sv.sibilance, sv.flux, pct(s.diameter))
                        .replacingOccurrences(of: "0.", with: "0,")
                    cells[k].append(Cell(image: m.image, backdrop: .studioDark, label: (ci == 0 ? name(sim.style) + " · " : "") + lbl, box: s.box))
                }
            }
        }
        check("Laute-Vergleich: reproduzierbar (gleiche Eingabe -> bytegleiches Bild)", repeatDiff == 0, String(format: "mittlere Abweichung %.4f", repeatDiff))
        check("Laute-Vergleich: Rohpegel der 5 mittleren Laute gleich (U/A/I/S gesamt, P/T/K je 18-ms-Burst: RMS 0,060 ± 0,0005)",
              rawRMS.count == 7 && rawRMS.allSatisfy { abs($0.1 - 0.060) <= 0.0005 },
              rawRMS.map { String(format: "%@ %.4f", $0.0, $0.1) }.joined(separator: " · ").replacingOccurrences(of: ".", with: ","))
        timbreReport.append(["phoneSheetRawRMS": Dictionary(uniqueKeysWithValues: rawRMS.map { ($0.0, $0.1) })])
        func iou(_ a: Silhouette, _ b: Silhouette) -> Double {
            guard a.mask.count == b.mask.count, !a.mask.isEmpty else { return 1 }
            var i = 0, u = 0
            for k in 0..<a.mask.count { if a.mask[k] && b.mask[k] { i += 1 }; if a.mask[k] || b.mask[k] { u += 1 } }
            return u == 0 ? 1 : Double(i) / Double(u)
        }
        func aspect(_ s: Silhouette) -> Double { s.box.height > 0 ? s.box.width / s.box.height : 0 }
        for (k, style) in styles.enumerated() {
            let r = res[k]
            guard r.count == cols.count else { check("\(name(style)): Laute-Vergleich vollständig", false); continue }
            let U = r[1], A = r[2], I = r[3], S = r[4], P = r[5]
            let pairs = [("U↔A", U, A), ("U↔I", U, I), ("A↔I", A, I), ("U↔S", U, S), ("A↔S", A, S), ("A↔P", A, P)]
            let ious = pairs.map { iou($0.1.s, $0.2.s) }
            let diffs = pairs.map { meanDiff($0.1.m, $0.2.m) }
            let asp = [U, A, I, S].map { aspect($0.s) }
            let cy = [U, A, I, S].map { $0.s.cy / Double(max(1, $0.s.h)) }
            let rough = [U, A, I, S].map(\.s.radialCV)
            var row: [String: Any] = ["style": style.rawValue]
            for (j, ph) in cols.enumerated() {
                row[ph.rawValue] = ["diameter": r[j].s.diameter, "aspect": aspect(r[j].s), "area": r[j].s.area, "centerY": r[j].s.cy / Double(max(1, r[j].s.h)),
                                    "radialCV": r[j].s.radialCV, "centroid": r[j].sig.centroid, "sibilance": r[j].sig.sibilance, "flux": r[j].sig.flux,
                                    "loudness": r[j].sig.loudness, "sim": r[j].art]
            }
            row["pairs"] = zip(pairs.map(\.0), zip(ious, diffs)).map { ["pair": $0.0, "iou": $0.1.0, "pixelDiff": $0.1.1] }
            timbreReport.append(row)
            let detail = zip(pairs.map(\.0), zip(ious, diffs)).map { String(format: "%@ IoU %.2f Δ %.1f", $0.0, $0.1.0, $0.1.1) }.joined(separator: ", ")
                + String(format: " · Seitenverhältnis U/A/I/S %.2f/%.2f/%.2f/%.2f · Höhe U/I %.3f/%.3f · Rauheit U/S %.3f/%.3f",
                         asp[0], asp[1], asp[2], asp[3], cy[0], cy[2], rough[0], rough[3])
            check("\(name(style)): gleicher Pegel, anderer Laut -> deutlich andere 3D-Form (jedes Paar IoU ≤ 0,92 und Pixel-Δ ≥ 3)",
                  ious.allSatisfy { $0 <= 0.92 } && diffs.allSatisfy { $0 >= 3 }, detail)
            check("\(name(style)): Plosiv-Stoß bei echtem Pegel (Bursts RMS 0,060) klar anders als gehaltenes A (A↔P IoU ≤ 0,90, Pixel-Δ ≥ 3)",
                  ious[5] <= 0.90 && diffs[5] >= 3, String(format: "A↔P IoU %.3f Δ %.1f", ious[5], diffs[5]).replacingOccurrences(of: ".", with: ","))
            check("\(name(style)): Laut-Signatur — A breiter als U, I schlanker als A, Zischen rauer als U",
                  asp[1] > asp[0] + 0.03 && asp[2] < asp[1] - 0.03 && rough[3] > rough[0], String(format: "Seitenverhältnis U %.2f · A %.2f · I %.2f · Rauheit U %.3f · S %.3f", asp[0], asp[1], asp[2], rough[0], rough[3]))
        }
        writeSheet(details, title: "Lautdetails · Retina 2× · Lichtbrechung über dunklem Code und hellem Fenster",
                   cellPx: side, to: out.appendingPathComponent("krissel-und-beeren-detail.png"))
        writeSheet(cells, title: "Laute-Vergleich · gleicher Pegel (RMS 0,060 je Laut, P/T/K je 18-ms-Burst RMS 0,060; Schreien 0,25) · AudioCapture (FFT, Tap 1024 @ 48 kHz) → Simulation → Metal · Spalten: Stille | Uuu | Aaa | Iii | Sss | P/T/K (35 ms nach T) | Schreien",
                   cellPx: side, to: out.appendingPathComponent("laute-vergleich.png"))
    }

    /// Pegelgleiche Plosiv-Gegenkontrolle (48 kHz, Tap 1024): gleiche Vorgeschichte (gehaltenes A), identische Verschlusspause
    /// (45 ms), danach im selben 18-ms-Fenster entweder der Vokal-Wiedereinsatz A oder ein T-Burst, beide exakt RMS 0,060.
    /// Bild 30 ms nach Burst-Beginn. Bogen `plosiv-kontrolle.png`.
    static func plosiveControl(_ r: BubbleRenderer, _ out: URL) {
        let rate = 48_000.0
        let renderFrame = 40
        let at = Int(((Double(renderFrame) / 60 - 0.030) * rate).rounded()), clo = Int(0.045 * rate), burst = Int(0.018 * rate)
        var base = phoneSamples(.aa, rate: rate, seconds: Double(renderFrame) / 60 + 0.05)
        for i in (at - clo)..<at { base[i] = 0 }
        let ptk = phoneSamples(.ptk, rate: rate, seconds: 1.45)
        let tAt = Int((ptkTimes[1] * rate).rounded())
        var sigA = base, sigT = base
        // A: Vokal-Fenster exakt auf RMS 0,060; T: echter T-Burst (3,5–8 kHz) aus dem P/T/K-Signal, ebenfalls RMS 0,060
        let ra = rmsOf(sigA, at, at + burst)
        for i in at..<(at + burst) { sigA[i] = Float(Double(sigA[i]) / ra * 0.060) }
        for i in 0..<burst { sigT[at + i] = ptk[tAt + i] }
        let rt = rmsOf(sigT, at, at + burst)
        for i in at..<(at + burst) { sigT[i] = Float(Double(sigT[i]) / rt * 0.060) }
        let rmsA = rmsOf(sigA, at, at + burst), rmsT = rmsOf(sigT, at, at + burst)
        let sameHistory = sigA[0..<at] == sigT[0..<at]
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1024), let ch = buf.floatChannelData?[0] else {
            check("Plosiv-Gegenkontrolle: Testformat", false); return
        }
        buf.frameLength = 1024
        let styles = FigureStyle.sculptedStyles
        let side = Int((FreeBubbleSim.panelSide(for: .medium) * 2).rounded())
        let bd = backdropImage(.studioDark, side: side).flatMap { RenderBackdrop.fromImage($0, queue: r.queue) }
        var res = [[(m: Metrics, s: Silhouette, sig: FreeVoiceSignals, kicks: Int)]](repeating: [], count: styles.count)
        for sig in [sigA, sigT] {
            let cap = AudioCapture()
            let sims = styles.map { FreeBubbleSim(style: $0, seed: 7) }
            for s in sims { s.setState(.speaking) }
            var si = 0
            for i in 1...renderFrame {
                while si + 1024 <= i * 800 && si + 1024 <= sig.count {
                    for j in 0..<1024 { ch[j] = sig[si + j] }
                    cap.processForTest(buf)
                    si += 1024
                }
                let v = FreeVoiceInput(cap.freeVoiceSignals())
                for sim in sims { sim.setVoice(v); sim.step(1.0 / 60) }
            }
            let sv = cap.freeVoiceSignals()
            for (k, sim) in sims.enumerated() {
                let m = render(r, sim, backdrop: sim.style == .refraction ? bd : nil, tag: "11b \(sim.style.rawValue) Plosiv-Kontrolle")
                res[k].append((m, silhouette(m), sv, sim.plosiveCount))
            }
        }
        var cells: [[Cell]] = [], rows: [[String: Any]] = []
        func iou(_ a: Silhouette, _ b: Silhouette) -> Double {
            guard a.mask.count == b.mask.count, !a.mask.isEmpty else { return 1 }
            var i = 0, u = 0
            for k in 0..<a.mask.count { if a.mask[k] && b.mask[k] { i += 1 }; if a.mask[k] || b.mask[k] { u += 1 } }
            return u == 0 ? 1 : Double(i) / Double(u)
        }
        for (k, style) in styles.enumerated() where res[k].count == 2 {
            let a = res[k][0], t = res[k][1]
            let io = iou(a.s, t.s), d = meanDiff(a.m, t.m)
            let ok = sameHistory && abs(rmsA - 0.060) <= 0.0005 && abs(rmsT - 0.060) <= 0.0005 && io <= 0.90 && d >= 3 && a.m.topo.components == 1 && t.m.topo.components == 1
            check("\(name(style)): pegelgleiche Gegenkontrolle A gegen T (gleiche Vorgeschichte & Verschlusspause, je RMS 0,060 im 18-ms-Fenster, Bild 30 ms nach Burst): IoU ≤ 0,90, Pixel-Δ ≥ 3",
                  ok, String(format: "IoU %.3f · Pixel-Δ %.2f · RMS A %.4f / T %.4f · flux A %.2f / T %.2f · Höhenanteil A %.2f / T %.2f · Komponenten %d/%d",
                             io, d, rmsA, rmsT, a.sig.flux, t.sig.flux, a.sig.fluxHigh, t.sig.fluxHigh, a.m.topo.components, t.m.topo.components)
                    .replacingOccurrences(of: ".", with: ","))
            rows.append(["style": style.rawValue, "iou": io, "pixelDiff": d, "rmsA": rmsA, "rmsT": rmsT, "fluxA": a.sig.flux, "fluxT": t.sig.flux,
                         "fluxHighA": a.sig.fluxHigh, "fluxHighT": t.sig.fluxHigh])
            func lbl(_ x: String, _ v: FreeVoiceSignals) -> String {
                String(format: "%@ · flx %.2f · hoch %.2f", x, v.flux, v.fluxHigh).replacingOccurrences(of: ".", with: ",")
            }
            cells.append([Cell(image: a.m.image, backdrop: .studioDark, label: name(style) + " · " + lbl("A-Einsatz", a.sig), box: a.s.box),
                          Cell(image: t.m.image, backdrop: .studioDark, label: lbl(String(format: "T · IoU %.2f", io), t.sig), box: t.s.box)])
        }
        timbreReport.append(["plosiveControl": rows])
        writeSheet(cells, title: "Plosiv-Gegenkontrolle · gleiche Vorgeschichte (A) + 45 ms Verschluss, dann 18 ms A-Einsatz bzw. T-Burst, je RMS 0,060 · 48 kHz, Tap 1024 · Bild 30 ms nach Burst-Beginn",
                   cellPx: side, to: out.appendingPathComponent("plosiv-kontrolle.png"))
    }

    /// Pflicht-Test 2: echte Sprachaufnahmen (Pfade in `SUPERBUBBLE_FREISTIL_WAV`, durch `:` getrennt) durch die echte Kette.
    /// Bogen `sprachfluss-filmstreifen.png`; Beschriftung ohne Dateinamen (Aufnahme A, B, …).
    static func speechFilmstrip(_ r: BubbleRenderer, _ out: URL) {
        guard let env = ProcessInfo.processInfo.environment["SUPERBUBBLE_FREISTIL_WAV"], !env.isEmpty else {
            print("INFO Sprachfluss-Filmstreifen übersprungen (SUPERBUBBLE_FREISTIL_WAV nicht gesetzt)")
            return
        }
        let paths = env.split(separator: ":").map(String.init)
        let styles = FigureStyle.sculptedStyles, stripStyles: [FigureStyle] = [.neonGel, .berryCluster, .velvetFlower]
        let cellPx = 440
        var cells: [[Cell]] = [], rowNames: [String] = []
        for (fi, path) in paths.enumerated() {
            let label = "Aufnahme \(Character(UnicodeScalar(65 + fi)!))"
            guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
                  let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
                  (try? file.read(into: pcm)) != nil, let src = pcm.floatChannelData?[0] else {
                check("\(label): lesbar", false); continue
            }
            let rate = file.processingFormat.sampleRate, total = Int(pcm.frameLength)
            let block = Int(AudioCapture.tapBufferSize(for: rate))   // echte Tap-Puffergröße (16-kHz-Aufnahmen: 341)
            guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
                  let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(block)), let ch = buf.floatChannelData?[0] else { continue }
            buf.frameLength = AVAudioFrameCount(block)
            let frames = Int(Double(total) / rate * 60) - 1
            // Durchlauf 1: Signale + Geometrie je Frame (alle 5 Stile), NaN/Inf
            func runSims(renderAt: Set<Int>, onRender: (Int, FreeBubbleSim, FreeVoiceSignals) -> Void) -> (sig: [FreeVoiceSignals], move: [[Double]], nonFinite: Int) {
                let cap = AudioCapture()
                let sims = styles.map { FreeBubbleSim(style: $0, seed: 7) }
                for s in sims { s.setState(.speaking) }
                var si = 0, sig: [FreeVoiceSignals] = [], move = [[Double]](repeating: [], count: styles.count), bad = 0
                var prev = [[SIMD3<Double>]](repeating: [], count: styles.count)
                for i in 1...max(1, frames) {
                    while si + block <= Int(Double(i) * rate / 60) && si + block <= total {
                        for j in 0..<block { ch[j] = src[si + j] }
                        cap.processForTest(buf)
                        si += block
                    }
                    let s = cap.freeVoiceSignals()
                    if !s.allFinite { bad += 1 }
                    sig.append(s)
                    let v = FreeVoiceInput(s)
                    for (k, sim) in sims.enumerated() {
                        sim.setVoice(v); sim.step(1.0 / 60)
                        let g = sim.geometry
                        if g.centers.contains(where: { !($0.x.isFinite && $0.y.isFinite && $0.z.isFinite) }) || g.radii.contains(where: { !$0.isFinite }) { bad += 1 }
                        var mv = 0.0
                        if prev[k].count == g.centers.count && !g.centers.isEmpty {
                            mv = zip(prev[k], g.centers).map { simd_length($0.1 - $0.0) }.reduce(0, +) / Double(g.centers.count)
                        }
                        move[k].append(mv)
                        prev[k] = g.centers
                        if renderAt.contains(i) { onRender(i, sim, s) }
                    }
                }
                return (sig, move, bad)
            }
            let pass1 = runSims(renderAt: []) { _, _, _ in }
            let sig = pass1.sig
            guard sig.count > 90 else { check("\(label): lang genug", false); continue }
            // Klangfarben-Änderung je Frame vs. 3D-Bewegung je Frame (Korrelation, beste Verzögerung 0–3 Frames)
            var tch = [Double](repeating: 0, count: sig.count), lch = [Double](repeating: 0, count: sig.count)
            for i in 1..<sig.count {
                let a = sig[i - 1], b = sig[i]
                tch[i] = abs(b.centroid - a.centroid) + abs(b.vowelOpen - a.vowelOpen) + abs(b.vowelBright - a.vowelBright)
                    + abs(b.sibilance - a.sibilance) + abs(b.flatness - a.flatness) + 0.5 * max(0, b.flux - a.flux)
                lch[i] = abs(b.loudness - a.loudness)
            }
            func pearson(_ x: [Double], _ y: [Double]) -> Double {
                let n = Double(min(x.count, y.count)); guard n > 2 else { return 0 }
                let mx = x.prefix(Int(n)).reduce(0, +) / n, my = y.prefix(Int(n)).reduce(0, +) / n
                var sxy = 0.0, sxx = 0.0, syy = 0.0
                for i in 0..<Int(n) { sxy += (x[i] - mx) * (y[i] - my); sxx += (x[i] - mx) * (x[i] - mx); syy += (y[i] - my) * (y[i] - my) }
                return sxx > 0 && syy > 0 ? sxy / (sxx * syy).squareRoot() : 0
            }
            var corrRows: [String] = [], corrOK = true, corrJSON: [[String: Any]] = []
            for (k, style) in styles.enumerated() {
                let mv = pass1.move[k]
                var best = (r: -2.0, lag: 0)
                for lag in 0...3 { let c = pearson(Array(tch.dropLast(lag)), Array(mv.dropFirst(lag))); if c > best.r { best = (c, lag) } }
                var bestL = -2.0
                for lag in 0...3 { bestL = max(bestL, pearson(Array(lch.dropLast(lag)), Array(mv.dropFirst(lag)))) }
                corrOK = corrOK && best.r >= 0.30
                corrRows.append(String(format: "%@ r %.2f (Verzögerung %d Frames, Lautheit allein r %.2f)", name(style), best.r, best.lag, bestL))
                corrJSON.append(["style": style.rawValue, "rTimbre": best.r, "lagFrames": best.lag, "rLoudness": bestL,
                                 "meanMove": mv.reduce(0, +) / Double(mv.count)])
            }
            let flx = sig.map(\.flux), cen = sig.map(\.centroid), sib = sig.map(\.sibilance)
            func pctl(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s[min(s.count - 1, Int(Double(s.count) * p))] }
            timbreReport.append(["recording": label, "seconds": Double(total) / rate, "sampleRate": rate, "frames": sig.count,
                                 "nonFinite": pass1.nonFinite, "correlation": corrJSON,
                                 "centroidP10P50P90": [pctl(cen, 0.1), pctl(cen, 0.5), pctl(cen, 0.9)], "sibilanceP90": pctl(sib, 0.9),
                                 "fluxP90": pctl(flx, 0.9), "fluxMax": flx.max() ?? 0, "vowelOpenP90": pctl(sig.map(\.vowelOpen), 0.9),
                                 "vowelBrightP90": pctl(sig.map(\.vowelBright), 0.9), "pitchP10P90": [pctl(sig.map(\.pitch), 0.1), pctl(sig.map(\.pitch), 0.9)]])
            check("\(label): 0 NaN/Inf in Signalen und Geometrie (\(sig.count) Frames × 5 Stile)", pass1.nonFinite == 0, "\(pass1.nonFinite)")
            check("\(label): Klangfarben-Wechsel treiben die 3D-Bewegung (Korrelation je Stil ≥ 0,30)", corrOK, corrRows.joined(separator: " · "))
            // Fenster: 1,2 s mit der stärksten Klangfarben-Aktivität (Stimme an), 15 Frames im Abstand von 5 Schritten (~83 ms)
            let win = 72
            var bestStart = 0, bestSum = -1.0
            var i0 = 0
            while i0 + win < sig.count {
                let sum = (i0..<(i0 + win)).map { sig[$0].loudness > 0.2 ? tch[$0] : 0 }.reduce(0, +)
                if sum > bestSum { bestSum = sum; bestStart = i0 }
                i0 += 6
            }
            let marks = (0..<15).map { bestStart + 1 + $0 * 5 }
            var rows = [[Cell]](repeating: [], count: stripStyles.count)
            var prevM = [FigureStyle: Metrics](), stepDiff = [Double](), topoBad = 0
            _ = runSims(renderAt: Set(marks)) { i, sim, s in
                guard let row = stripStyles.firstIndex(of: sim.style) else { return }
                let m = render(r, sim, tag: "12 \(sim.style.rawValue) \(label) t=\(String(format: "%.2f", Double(i) / 60))")
                if let p = prevM[sim.style] { stepDiff.append(meanDiff(p, m)) }
                prevM[sim.style] = m
                if m.topo.components != 1 || ((sim.style == .berryCluster || sim.style == .velvetFlower) && m.topo.holes != 0) { topoBad += 1 }
                let lbl = String(format: "t=%.2fs c=%.2f sib=%.2f flx=%.2f", Double(i) / 60, s.centroid, s.sibilance, s.flux)
                rows[row].append(Cell(image: m.image, backdrop: .studioDark, label: lbl))
            }
            cells.append(contentsOf: rows)
            rowNames.append(contentsOf: stripStyles.map { "\(label.replacingOccurrences(of: "Aufnahme ", with: "")) \(name($0))" })
            let meanStep = stepDiff.isEmpty ? 0 : stepDiff.reduce(0, +) / Double(stepDiff.count)
            timbreReport.append(["recording": label, "filmstripStart": Double(bestStart) / 60, "frameToFramePixelDiffMean": meanStep,
                                 "frameToFramePixelDiffMin": stepDiff.min() ?? 0, "topologyBreaks": topoBad])
            check("\(label): Filmstreifen — jedes Bild anders als das vorige (Pixel-Δ ≥ 1,5), 0 Topologie-Brüche",
                  (stepDiff.min() ?? 0) >= 1.5 && topoBad == 0, String(format: "Pixel-Δ Mittel %.1f · Min %.1f · Brüche %d", meanStep, stepDiff.min() ?? 0, topoBad))
        }
        if !cells.isEmpty {
            writeSheet(cells, title: "Sprachfluss-Filmstreifen · echte Aufnahmen → AudioCapture (FFT) → Simulation → Metal · alle ~83 ms · c = Schwerpunkt, sib = Zischen, flx = Anschlag · Zeilen: " + rowNames.joined(separator: " | "),
                       cellPx: cellPx, to: out.appendingPathComponent("sprachfluss-filmstreifen.png"))
        }
    }
}

// MARK: - Mikrofon-Warnung: stumme Offscreen-Vorschau (`--mikrotest`)

/// Rendert die Mikrofon-Warnung mit dem ECHTEN Metal-Renderer (Kreuz im Abschluss-Pass) und dem echten Label-Zeichencode
/// offscreen, setzt beides mit der echten Positionslogik auf einen nachgestellten Bildschirm und schreibt Retina-PNGs nach
/// `--ausgabe`. Kein Fenster, kein Fokus, kein Mikrofon, keine Engine, keine Einstellungen; prüft dabei Lage, Kontrast,
/// Lebenszyklus und dass der normale Abschluss ohne Warnung bitgleich bleibt.
enum MicrophoneWarningTest {
    private static var checks: [[String: Any]] = []
    private static var failed = 0
    private static var images: [String] = []
    private typealias Backdrop = FreeStyleTest.Backdrop

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        checks.append(["name": name, "ok": ok, "detail": detail])
        if !ok { failed += 1 }
        print("\(ok ? "OK  " : "FEHLER") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }

    /// Nachgestellter Bildschirm (MacBook Pro 14", Standardauflösung): Menüleiste oben, Dock unten.
    static let screen = NSRect(x: 0, y: 0, width: 1512, height: 982)
    static let visible = NSRect(x: 0, y: 64, width: 1512, height: 982 - 64 - 33)
    static let scale: CGFloat = 2
    static let lidText = "Kein Mikrofon · MacBook zugeklappt"

    static func run(_ options: LaunchOptions) -> Int32 {
        guard let out = options.outputDir else {
            FileHandle.standardError.write("--mikrotest braucht --ausgabe <ordner>\n".data(using: .utf8)!)
            return 64
        }
        do { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) } catch {
            FileHandle.standardError.write("Ausgabeordner nicht anlegbar: \(error)\n".data(using: .utf8)!)
            return 66
        }
        guard let device = MTLCreateSystemDefaultDevice(),
              let url = Bundle.main.url(forResource: "Shaders", withExtension: "metal"),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let renderer = try? BubbleRenderer(device: device, shaderSource: source) else {
            FileHandle.standardError.write("Kein Metal-Gerät oder Renderer nicht anlegbar\n".data(using: .utf8)!)
            return 69
        }
        print("MIKROTEST: \(device.name), Retina \(Int(scale))×, nachgestellter Bildschirm \(Int(screen.width))×\(Int(screen.height)) pt")
        checkNullRegression(renderer)
        let t0 = CFAbsoluteTimeGetCurrent()
        check("Kreuz- und Grau-Pipeline übersetzt (eigene Mini-Einheit, nur bei Warnung)",
              renderer.warnCrossPipeline() != nil && renderer.warnGrayPipeline() != nil,
              String(format: "%.0f ms", (CFAbsoluteTimeGetCurrent() - t0) * 1000))
        checkLocalization()
        checkPlacement()
        checkPlacementWhileSurfacing()
        checkLifecycle()
        sheetClassic(renderer, out)
        _ = renderer.waitForFreeStyles()
        sheetStyles(renderer, out)
        sheetLabels(out)
        let report: [String: Any] = ["ok": failed == 0, "failed": failed, "checks": checks, "images": images,
                                     "time": ISO8601DateFormatter().string(from: Date())]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appendingPathComponent("mikrotest-bericht.json"))
        }
        print("mikrotest: \(failed == 0 ? "OK" : "FEHLGESCHLAGEN") (\(checks.count - failed)/\(checks.count))")
        return failed == 0 ? 0 : 1
    }

    // MARK: Simulationen

    /// Klassische Figur an `position`, verborgen gestartet, dann Warnung: nach `seconds` voll aufgetaucht mit Kreuz.
    private static func classicSim(_ position: OverlayPosition, seconds: Double = 1.4, warn: Bool = true) -> BubbleSim {
        let s = BubbleSim()
        s.position = position
        let panel = position.panelSize
        s.layout(width: panel.width, height: panel.height)
        if warn { s.startMicWarning() } else { s.setDrive(.speaking) }
        FigurePreviewController.settle(s, seconds: seconds)
        return s
    }

    private static func freeSim(_ style: FigureStyle, seconds: Double = 1.2) -> FreeBubbleSim {
        let s = FreeBubbleSim(style: style, seed: 7)
        s.startMicWarning(duration: BubbleSim.micWarningDuration)
        var t = 0.0
        while t < seconds { s.step(1.0 / 60); t += 1.0 / 60 }
        return s
    }

    // MARK: Prüfungen

    private static func bytes(_ img: CGImage?) -> [UInt8] {
        guard let img, let d = img.dataProvider?.data else { return [] }
        return [UInt8](UnsafeBufferPointer(start: CFDataGetBytePtr(d), count: CFDataGetLength(d)))
    }

    /// Ohne Warnung exakt dieselben Bytes wie vor dem Übersetzen der Kreuz-Pipeline (Klassisch und alle 7 freien Stile).
    private static func checkNullRegression(_ r: BubbleRenderer) {
        let s = classicSim(.untenRechts, warn: false)
        let panel = OverlayPosition.untenRechts.panelSize
        let a = bytes(r.renderOffscreen(sim: s, colorId: 3, width: Int(panel.width * 2), height: Int(panel.height * 2), optics: .standard))
        _ = r.waitForFreeStyles()
        var freeA: [FigureStyle: [UInt8]] = [:], sims: [FigureStyle: FreeBubbleSim] = [:]
        for st in FigureStyle.freeStyles {
            let f = FreeBubbleSim(style: st, seed: 7)
            f.setState(.speaking)
            for _ in 0..<90 { f.setInput(level: 0.5, syllable: 0.4); f.step(1.0 / 60) }
            sims[st] = f
            freeA[st] = bytes(r.renderFreeOffscreen(sim: f, style: st, colorIndex: 3, customColor: nil, size: .medium, backdrop: nil))
        }
        _ = r.warnCrossPipeline()
        _ = r.warnGrayPipeline()
        let before = r.stats.warnCrossFrames, grayBefore = r.stats.warnGrayFrames
        let b = bytes(r.renderOffscreen(sim: s, colorId: 3, width: Int(panel.width * 2), height: Int(panel.height * 2), optics: .standard))
        var same = 0
        for st in FigureStyle.freeStyles {
            let img = bytes(r.renderFreeOffscreen(sim: sims[st]!, style: st, colorIndex: 3, customColor: nil, size: .medium, backdrop: nil))
            if !img.isEmpty && img == freeA[st] { same += 1 }
        }
        check("Null-Regression: ohne Warnung bitgleicher Abschluss (Klassisch + 7 freie Stile, vor/nach Kreuz- und Grau-Pipeline), kein Kreuz- und kein Grau-Draw",
              !a.isEmpty && a == b && same == FigureStyle.freeStyles.count && r.stats.warnCrossFrames == before
                && r.stats.warnGrayFrames == grayBefore && s.micWarningCrossAlpha == 0,
              "Klassisch \(a == b ? "gleich" : "VERSCHIEDEN") (\(a.count) B), frei gleich \(same)/\(FigureStyle.freeStyles.count)")
    }

    private static func checkLocalization() {
        let keys = ["Kein Mikrofon angeschlossen", lidText, "Mikrofon stumm", "Kein Signal vom Mikrofon", "Mikrofon getrennt",
                    "Kein Mikrofon gefunden. Bitte ein Mikrofon anschließen.",
                    "Das MacBook ist zugeklappt, das eingebaute Mikrofon ist aus. Bitte ein externes Mikrofon anschließen oder das MacBook aufklappen.",
                    "„%@“ ist stumm geschaltet.",
                    "Das Mikrofon liefert kein Signal. Bitte das Mikrofon prüfen oder in den Einstellungen ein anderes wählen.",
                    "Mikrofon getrennt. Die Aufnahme wurde beendet.", "Mikrofon getrennt. Bereits Gesprochenes wird eingefügt.",
                    "Anderes Mikrofon aktiv: „%@“ ist nicht verfügbar."]
        var missing: [String] = []
        for k in keys {
            let de = L10n.t(k, in: .de), en = L10n.t(k, in: .en)
            if de != k || en == k || en.isEmpty || (k.contains("%@") != en.contains("%@")) { missing.append(k) }
            if de.contains("—") || de.contains("–") || en.contains("—") || en.contains("–") { missing.append("Gedankenstrich: " + k) }
        }
        check("Lokalisierung: 12 neue Schlüssel in DE und EN (übersetzt, Platzhalter erhalten, ohne Gedankenstriche)", missing.isEmpty,
              missing.isEmpty ? "EN Label: \(L10n.t(lidText, in: .en))" : "\(missing)")
    }

    /// Tatsächliches Kopf-Hüllrechteck der klassischen Figur in ihrer AKTUELLEN Pose (Bildschirm-Punkte). Die App setzt das
    /// Label nicht danach, sondern nach der Zielpose (`OverlayController.micWarningFigureRect`); hieran wird gemessen, ob
    /// der wirklich gezeichnete Kopf frei bleibt.
    private static func headRect(_ s: BubbleSim, panel: NSRect) -> NSRect {
        let c = s.toClient(s.symbolAnchor.x, s.symbolAnchor.y)
        let ptsPerWorld = s.viewPoints.height / (2 * s.halfHeight)
        let r = CGFloat(max(0.2, s.symbolRadius) * ptsPerWorld * 1.02)
        let cx = panel.minX + CGFloat(c.x), cy = panel.maxY - CGFloat(c.y)
        return NSRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)
    }

    private static func checkPlacement() {
        let size = MicrophoneWarningLabel.size(for: lidText)
        let inner = visible.insetBy(dx: MicrophoneWarningPlacement.screenMargin - 0.5, dy: MicrophoneWarningPlacement.screenMargin - 0.5)
        var bad: [String] = [], sides: [String] = []
        for p in OverlayPosition.allCases {
            let s = classicSim(p)
            let panel = OverlayController.targetFrame(in: screen, position: p)
            let head = headRect(s, panel: panel)
            let r = MicrophoneWarningPlacement.frame(labelSize: size, figure: OverlayController.micWarningFigureRect(classic: s, panel: panel),
                                                     sides: MicrophoneWarningPlacement.sides(for: p), visible: visible)
            let pill = r.frame.insetBy(dx: MicrophoneWarningLabel.shadowMargin, dy: MicrophoneWarningLabel.shadowMargin)
            sides.append("\(p.rawValue):\(r.side.rawValue)")
            if !inner.contains(r.frame) { bad.append("\(p.rawValue) außerhalb") }
            if pill.intersects(head.insetBy(dx: 2, dy: 2)) { bad.append("\(p.rawValue) überdeckt den Kopf") }
        }
        check("Label Klassisch: alle 8 Randpositionen innerhalb des sichtbaren Bereichs (12 pt Rand), Kopf frei", bad.isEmpty,
              bad.isEmpty ? sides.joined(separator: " ") : bad.joined(separator: ", "))
        var badFree: [String] = []
        let positions: [FreePosition] = [.standard, FreePosition(x: 0, y: 0), FreePosition(x: 1, y: 0), FreePosition(x: 0, y: 1),
                                         FreePosition(x: 1, y: 1), FreePosition(x: 0.5, y: 0.5), FreePosition(x: 0.5, y: 0.02)]
        for st in FigureStyle.freeStyles {
            let f = freeSim(st)
            for fp in positions {
                let panel = OverlayController.freePanelFrame(visible: visible, position: fp, figureSize: .medium)
                let fig = OverlayController.micWarningFigureRect(free: f, panel: panel)
                let r = MicrophoneWarningPlacement.frame(labelSize: size, figure: fig, sides: MicrophoneWarningPlacement.freeSides, visible: visible)
                if !inner.contains(r.frame) { badFree.append("\(st.rawValue)@\(fp.x),\(fp.y)") }
            }
        }
        check("Label freie Stile: 7 Stile × 7 freie Positionen (Ecken, Mitte, Rand) innerhalb des sichtbaren Bereichs", badFree.isEmpty,
              badFree.isEmpty ? "unten, sonst oben" : badFree.joined(separator: ", "))
    }

    /// Der echte Ablauf ab Frame 0, wie ihn die App im Zeichentakt durchläuft: Figur verborgen, Warnung startet, je Frame
    /// erst die Simulation, dann die Label-Regel aus `OverlayController.updateMicWarningLabel` (einmal setzen, sobald das
    /// Kreuz sichtbar wird, mit `micWarningFigureRect` und `MicrophoneWarningPlacement.frame`; danach nur noch Deckkraft).
    /// Das Label wird also gesetzt, während die Figur noch auftaucht. Gemessen wird am tatsächlich gezeichneten Kopf.
    private static func checkPlacementWhileSurfacing() {
        let size = MicrophoneWarningLabel.size(for: lidText), m = MicrophoneWarningLabel.shadowMargin
        let inner = visible.insetBy(dx: MicrophoneWarningPlacement.screenMargin - 0.5, dy: MicrophoneWarningPlacement.screenMargin - 0.5)
        /// Wie tief ragt die Kapsel in ein Rechteck (Punkte, 0 = berührt nicht).
        func depth(_ pill: NSRect, _ figure: NSRect) -> CGFloat {
            let i = pill.intersection(figure)
            return i.isNull || i.isEmpty ? 0 : min(i.width, i.height)
        }
        var bad: [String] = [], notes: [String] = [], oldOverlaps: [String] = [], poseOff: CGFloat = 0, transient: CGFloat = 0
        var placedEarly = true
        for hz in [60.0, 120.0] {
            let dt = 1 / hz, at14 = Int((1.4 * hz).rounded()), frames = Int((BubbleSim.micWarningDuration * hz).rounded())
            for p in OverlayPosition.allCases {
                let s = BubbleSim()
                s.position = p
                let ps = p.panelSize
                s.layout(width: ps.width, height: ps.height)
                let panel = OverlayController.targetFrame(in: screen, position: p), sides = MicrophoneWarningPlacement.sides(for: p)
                s.startMicWarning()
                var label: NSRect?, before: NSRect?, placedAt = -1, showAtPlace = 0.0
                for frame in 1...frames {
                    s.advanceClock(by: dt)
                    _ = s.physics(dt)
                    if label == nil, s.micWarningCrossAlpha > OverlayController.micLabelPlaceAlpha {
                        label = MicrophoneWarningPlacement.frame(labelSize: size, figure: OverlayController.micWarningFigureRect(classic: s, panel: panel),
                                                                 sides: sides, visible: visible).frame
                        // Gegenprobe: die Regel vor der Korrektur nahm den Kopf in der Pose dieses Frames.
                        before = MicrophoneWarningPlacement.frame(labelSize: size, figure: headRect(s, panel: panel), sides: sides, visible: visible).frame
                        placedAt = frame; showAtPlace = s.showAmount
                    }
                    guard let label, s.micWarningCrossAlpha > 0 else { continue }
                    let head = headRect(s, panel: panel), pill = label.insetBy(dx: m, dy: m)
                    transient = max(transient, depth(pill, head))
                    if frame == at14 {
                        let tag = "\(p.rawValue)@\(Int(hz))Hz"
                        if !inner.contains(label) { bad.append("\(tag) außerhalb") }
                        if pill.intersects(head.insetBy(dx: 2, dy: 2)) { bad.append("\(tag) überdeckt den Kopf um \(Int(depth(pill, head))) pt") }
                        if let before, before.insetBy(dx: m, dy: m).intersects(head.insetBy(dx: 2, dy: 2)) {
                            oldOverlaps.append("\(tag) \(Int(depth(before.insetBy(dx: m, dy: m), head))) pt")
                        }
                        let goal = OverlayController.micWarningFigureRect(classic: s, panel: panel)
                        poseOff = max(poseOff, hypot(goal.midX - head.midX, goal.midY - head.midY), abs(goal.width - head.width) / 2)
                    }
                }
                if label == nil { bad.append("\(p.rawValue)@\(Int(hz))Hz nie gesetzt") }
                if showAtPlace > 0.6 { placedEarly = false }
                if p == .untenMitte || p == .untenRechts {
                    notes.append(String(format: "%@@%dHz gesetzt in Frame %d (%.2f s, aufgetaucht %.2f)", p.rawValue, Int(hz), placedAt, Double(placedAt) * dt, showAtPlace))
                }
            }
        }
        check("Label Klassisch im echten Ablauf ab Frame 0 (8 Randpositionen, 60 und 120 Hz): gesetzt, während die Figur noch auftaucht; bei 1,4 s im sichtbaren Bereich und der voll aufgetauchte Kopf frei",
              bad.isEmpty && placedEarly, bad.isEmpty ? notes.joined(separator: "; ") : bad.joined(separator: ", "))
        check("Label Klassisch: Zielpose der Platzierung trifft den tatsächlich aufgetauchten Kopf bei 1,4 s (Abweichung höchstens 4 pt: Atmung)",
              poseOff <= 4, String(format: "größte Abweichung %.1f pt", poseOff))
        check("Label Klassisch: über die ganze Warnung (Auftauchen samt Überschwingen bis zum Ausblenden) ragt die Kapsel nie mehr als 2 pt in die Kopf-Hülle",
              transient <= 2, String(format: "größte Überlappung %.1f pt", transient))
        let proof = [OverlayPosition.untenMitte, .untenRechts].flatMap { p in [60, 120].map { "\(p.rawValue)@\($0)Hz " } }
        check("Gegenprobe: mit der Lage aus der Pose des Platzierungs-Frames (Stand vor der Korrektur) läge das Label unten Mitte und unten rechts auf dem aufgetauchten Kopf",
              proof.allSatisfy { tag in oldOverlaps.contains { $0.hasPrefix(tag) } },
              oldOverlaps.isEmpty ? "keine Überdeckung gefunden" : oldOverlaps.joined(separator: ", "))

        // Freie Stile: dieselbe Regel, die Figur wächst beim Setzen noch aus der Mitte.
        var badFree: [String] = [], freeEarly = true, freeNotes: [String] = []
        let positions: [FreePosition] = [.standard, FreePosition(x: 0.5, y: 0.02), FreePosition(x: 1, y: 0), FreePosition(x: 0.5, y: 0.5)]
        for hz in [60.0, 120.0] {
            let dt = 1 / hz, at14 = Int((1.4 * hz).rounded())
            for st in FigureStyle.freeStyles {
                let f = FreeBubbleSim(style: st, seed: 7)
                f.startMicWarning(duration: BubbleSim.micWarningDuration)
                var placedExtent: NSRect?, placedAt = -1, presenceAtPlace = 0.0
                let unit = NSRect(x: -1, y: -1, width: 2, height: 2)   // Panel-Mitte im Ursprung: die Hülle gilt für jede Position
                for frame in 1...at14 {
                    f.step(dt)
                    if placedExtent == nil, f.micWarningCrossAlpha > OverlayController.micLabelPlaceAlpha {
                        placedExtent = OverlayController.micWarningFigureRect(free: f, panel: unit)
                        placedAt = frame; presenceAtPlace = f.presence
                    }
                }
                guard let placedExtent else { badFree.append("\(st.rawValue)@\(Int(hz))Hz nie gesetzt"); continue }
                if presenceAtPlace > 0.6 { freeEarly = false }
                let full = OverlayController.micWarningFigureRect(free: f, panel: unit)   // tatsächliche Hülle bei 1,4 s
                if hz == 60 { freeNotes.append(String(format: "%@ Frame %d (eingeblendet %.2f, Hülle %.0f statt %.0f pt)", st.rawValue, placedAt, presenceAtPlace, placedExtent.width / 2, full.width / 2)) }
                for fp in positions {
                    let panel = OverlayController.freePanelFrame(visible: visible, position: fp, figureSize: .medium)
                    let placed = placedExtent.offsetBy(dx: panel.midX, dy: panel.midY), actual = full.offsetBy(dx: panel.midX, dy: panel.midY)
                    let label = MicrophoneWarningPlacement.frame(labelSize: size, figure: placed, sides: MicrophoneWarningPlacement.freeSides, visible: visible).frame
                    let tag = "\(st.rawValue)@\(fp.x),\(fp.y)@\(Int(hz))Hz"
                    if !inner.contains(label) { badFree.append("\(tag) außerhalb") }
                    if label.insetBy(dx: m, dy: m).intersects(actual.insetBy(dx: 2, dy: 2)) { badFree.append("\(tag) überdeckt die Figur") }
                }
            }
        }
        check("Label freie Stile im echten Ablauf ab Frame 0 (7 Stile × 4 Positionen, 60 und 120 Hz): gesetzt, während die Figur noch wächst; bei 1,4 s im sichtbaren Bereich und die voll eingeblendete Figur frei",
              badFree.isEmpty && freeEarly, badFree.isEmpty ? freeNotes.joined(separator: "; ") : badFree.joined(separator: ", "))
    }

    private static func checkLifecycle() {
        // Klassisch: verborgen -> Warnung -> oben mit Kreuz -> nach der Dauer abgetaucht (physics meldet Ruhe)
        let s = BubbleSim()
        s.position = .untenRechts
        s.layout(width: 640, height: 520)
        s.startMicWarning()
        FigurePreviewController.settle(s, seconds: 1.2)
        let up = s.showAmount, a = s.micWarningCrossAlpha
        var settled = false, t = 1.2
        while t < 8 && !settled { s.advanceClock(by: 1.0 / 60); settled = s.physics(1.0 / 60); t += 1.0 / 60 }
        check("Lebenszyklus Klassisch: taucht auf (Kreuz voll), nach ≈3,1 s ab in den Ruhezustand", up > 0.9 && a > 0.95 && settled && !s.micWarningActive,
              String(format: "oben %.2f, Kreuz %.2f, abgetaucht nach %.2f s", up, a, t))
        let c = BubbleSim()
        c.layout(width: 640, height: 520)
        c.startMicWarning()
        FigurePreviewController.settle(c, seconds: 1.0)
        c.setDrive(.speaking)
        check("Neues Diktat bricht die Warnung sofort ab (Klassisch)", c.micWarningCrossAlpha == 0 && !c.micWarningActive)
        // Frei: Präsenz hoch, danach Zero-Idle
        let f = FreeBubbleSim(style: .neonGel, seed: 7)
        f.startMicWarning(duration: BubbleSim.micWarningDuration)
        var idleAt = -1.0, peak = 0.0
        for i in 1...600 {
            f.step(1.0 / 60)
            peak = max(peak, f.micWarningCrossAlpha)
            if f.isIdle { idleAt = Double(i) / 60; break }
        }
        let g = FreeBubbleSim(style: .velvetFlower, seed: 7)
        g.startMicWarning(duration: 3.1)
        for _ in 0..<60 { g.step(1.0 / 60) }
        g.setDrive(.speaking)
        check("Lebenszyklus frei: Kreuz voll, danach Zero-Idle; neues Diktat bricht ab", peak > 0.95 && idleAt > 3.0 && idleAt < 4.6 && g.micWarningCrossAlpha == 0,
              String(format: "Kreuz max %.2f, Zero-Idle nach %.2f s", peak, idleAt))
        checkAppSequences()
    }

    /// Reihenfolge wie in der App (AppDelegate + DictationController): welche Antriebe nach dem Warnaufruf kommen.
    /// Fall A (ohne Rettung): Diktat endet -> `setDrive(.none)`, DANACH Warnung. Fall B (Rettung): Warnung während `speaking`,
    /// direkt danach `setDrive(.thinking)`, später `setDrive(.none)` (Transkription fertig, auch noch während der Warnung).
    private static func checkAppSequences() {
        let ends = [BubbleSim.Drive.none, .speaking, .thinking, .holding].filter { OverlayController.driveEndsMicWarning($0) }
        check("Overlay: nur ein neues Diktat (speaking) beendet die Warnung; thinking/holding/none lassen sie stehen", ends == [.speaking])

        func classicSettled(_ s: BubbleSim, from t0: Double) -> Double {
            var t = t0
            while t < t0 + 8 { s.advanceClock(by: 1.0 / 60); t += 1.0 / 60; if s.physics(1.0 / 60) { return t } }
            return -1
        }
        // Fall A, Klassisch: Figur war oben (Diktat), Diktat endet ohne Rettung, dann Warnung.
        let a = BubbleSim()
        a.layout(width: 640, height: 520)
        a.setDrive(.speaking)
        FigurePreviewController.settle(a, seconds: 1.0)
        a.setDrive(.none)
        a.startMicWarning()
        a.setDrive(.none)   // weiteres applyPhase() mit gleichem Antrieb
        FigurePreviewController.settle(a, seconds: 1.2)
        let aUp = a.showAmount, aAlpha = a.micWarningCrossAlpha
        let aDown = classicSettled(a, from: 1.2)
        check("Fall A Klassisch: Ende ohne Rettung, dann Warnung: bleibt oben mit Kreuz, taucht nach Ablauf ab",
              aUp > 0.9 && aAlpha > 0.95 && aDown > 2.5 && aDown < 5.0 && !a.micWarningActive,
              String(format: "oben %.2f, Kreuz %.2f, abgetaucht nach %.2f s", aUp, aAlpha, aDown))

        // Fall B, Klassisch: Warnung während speaking, dann thinking (Rettung), Transkription endet nach 1,5 s (none).
        let b = BubbleSim()
        b.layout(width: 640, height: 520)
        b.setDrive(.speaking)
        FigurePreviewController.settle(b, seconds: 1.0)
        b.startMicWarning()
        b.setDrive(.thinking)
        FigurePreviewController.settle(b, seconds: 1.0)
        let bThinkAlpha = b.micWarningCrossAlpha, bThinkActive = b.micWarningActive
        FigurePreviewController.settle(b, seconds: 0.5)
        b.setDrive(.none)
        FigurePreviewController.settle(b, seconds: 1.0)
        let bAfterIdleAlpha = b.micWarningCrossAlpha, bAfterIdleUp = b.showAmount
        let bDown = classicSettled(b, from: 2.5)
        check("Fall B Klassisch: thinking nach der Warnung bricht sie nicht ab, Kreuz bleibt auch nach Ende der Transkription bis zum Ablauf",
              bThinkActive && bThinkAlpha > 0.95 && bAfterIdleAlpha > 0.5 && bAfterIdleUp > 0.9 && bDown > 2.5 && !b.micWarningActive,
              String(format: "Kreuz bei thinking %.2f, nach Ende %.2f (oben %.2f), abgetaucht nach %.2f s", bThinkAlpha, bAfterIdleAlpha, bAfterIdleUp, bDown))
        let b2 = BubbleSim()
        b2.layout(width: 640, height: 520)
        b2.setDrive(.speaking)
        FigurePreviewController.settle(b2, seconds: 0.5)
        b2.startMicWarning()
        b2.setDrive(.thinking)
        FigurePreviewController.settle(b2, seconds: 0.5)
        b2.setDrive(.none)
        b2.setDrive(.speaking)
        check("Fall B Klassisch: erst ein neues Diktat (speaking) beendet die Warnung", b2.micWarningCrossAlpha == 0 && !b2.micWarningActive)

        // Fall A und B, frei (alle 7 Stile).
        var badFree: [String] = []
        for st in FigureStyle.freeStyles {
            let fa = FreeBubbleSim(style: st, seed: 7)
            fa.setDrive(.speaking)
            for _ in 0..<60 { fa.step(1.0 / 60) }
            fa.setDrive(.none)
            fa.startMicWarning(duration: BubbleSim.micWarningDuration)
            fa.setDrive(.none)
            var aPeak = 0.0, aIdle = -1.0
            for i in 1...600 { fa.step(1.0 / 60); aPeak = max(aPeak, fa.micWarningCrossAlpha); if fa.isIdle { aIdle = Double(i) / 60; break } }
            if !(aPeak > 0.95 && aIdle > 3.0 && aIdle < 4.6) { badFree.append(String(format: "%@ A: Kreuz %.2f, Zero-Idle %.2f s", st.rawValue, aPeak, aIdle)) }

            let fb = FreeBubbleSim(style: st, seed: 7)
            fb.setDrive(.speaking)
            for _ in 0..<60 { fb.step(1.0 / 60) }
            fb.startMicWarning(duration: BubbleSim.micWarningDuration)
            fb.setDrive(.thinking)
            for _ in 0..<60 { fb.step(1.0 / 60) }
            let think = fb.micWarningCrossAlpha
            for _ in 0..<30 { fb.step(1.0 / 60) }
            fb.setDrive(.none)
            for _ in 0..<30 { fb.step(1.0 / 60) }
            let afterIdle = fb.micWarningCrossAlpha, notIdle = !fb.isIdle
            var bIdle = -1.0
            for i in 1...600 { fb.step(1.0 / 60); if fb.isIdle { bIdle = 2.0 + Double(i) / 60; break } }
            if !(think > 0.95 && afterIdle > 0.5 && notIdle && bIdle > 3.0 && bIdle < 4.6) {
                badFree.append(String(format: "%@ B: thinking %.2f, nach Ende %.2f, Zero-Idle %.2f s", st.rawValue, think, afterIdle, bIdle))
            }
        }
        check("Fall A/B frei (7 Stile): Warnung übersteht none bzw. thinking und Transkriptionsende, danach Zero-Idle", badFree.isEmpty,
              badFree.joined(separator: "; "))
    }

    // MARK: Bilder

    /// Rote Pixel (Signalrot des Kreuzes) im Umkreis `radius` um `center` (Bildpixel, Ursprung oben links) und deren Schwerpunkt.
    private static func redStats(_ img: CGImage, center: CGPoint, radius: CGFloat) -> (count: Int, centroid: CGPoint) {
        let b = bytes(img), w = img.width, h = img.height, row = img.bytesPerRow
        var n = 0, sx = 0.0, sy = 0.0
        let x0 = max(0, Int(center.x - radius)), x1 = min(w - 1, Int(center.x + radius))
        let y0 = max(0, Int(center.y - radius)), y1 = min(h - 1, Int(center.y + radius))
        guard x1 > x0, y1 > y0, !b.isEmpty else { return (0, .zero) }
        for y in y0...y1 {
            for x in x0...x1 {
                let o = y * row + x * 4
                let bb = Int(b[o]), g = Int(b[o + 1]), r = Int(b[o + 2]), a = Int(b[o + 3])
                if a > 240 && r > 175 && g < 85 && bb < 85 && r - g > 120 { n += 1; sx += Double(x); sy += Double(y) }
            }
        }
        return (n, n > 0 ? CGPoint(x: sx / Double(n), y: sy / Double(n)) : .zero)
    }

    /// Wie viele der 4 Kreuzspitzen liegen auf der Figur: direkt hinter dem runden Strichende (samt Antialiasing-Pixel) muss
    /// die Figur selbst deckend sein (Alpha > 240), sonst ragt das Kreuz über die Silhouette.
    private static func tipsOnFigure(_ img: CGImage, _ wc: WarnCross) -> Int {
        let b = bytes(img), row = img.bytesPerRow
        let h = Double(wc.half), reach = h * 1.4142 + h * Double(wc.stroke) + Double(wc.pixelScale) + 1
        var n = 0
        for k in 0..<4 {
            let a = Double(wc.angle) + Double.pi / 4 + Double(k) * Double.pi / 2
            let x = Int((Double(wc.center.x) + cos(a) * reach).rounded()), y = Int((Double(wc.center.y) + sin(a) * reach).rounded())
            guard x >= 0, y >= 0, x < img.width, y < img.height, !b.isEmpty else { continue }
            if b[y * row + x * 4 + 3] > 240 { n += 1 }
        }
        return n
    }

    /// Breite der gedeckten Silhouette (Alpha > 128) in einer Bildzeile.
    private static func coveredWidth(_ img: CGImage, row y: Int) -> Int {
        let b = bytes(img), row = img.bytesPerRow
        guard y >= 0, y < img.height, !b.isEmpty else { return 0 }
        var lo = Int.max, hi = -1
        for x in 0..<img.width where b[y * row + x * 4 + 3] > 128 { lo = min(lo, x); hi = max(hi, x) }
        return hi >= lo ? hi - lo + 1 : 0
    }

    /// Farbwirkung der Figur: deckende Pixel (Alpha > 250) außerhalb des Kreuzes (Abstand zum Strich > 3 Gerätepixel),
    /// in Anzeigewerten 0..1. `chroma` = mittlere Buntheit (max − min der Kanäle), `spread` = Luminanz-Spanne p5..p95
    /// (Schattierung/Plastizität), `lab` = CIELAB der mittleren Farbe.
    private struct BodyTone { var n = 0; var chroma = 0.0; var luma = 0.0; var spread = 0.0; var lab = SIMD3<Double>(0, 0, 0) }

    private static func bodyTone(_ img: CGImage, cross wc: WarnCross?) -> BodyTone {
        let b = bytes(img), row = img.bytesPerRow
        guard !b.isEmpty else { return BodyTone() }
        var t = BodyTone(), sr = 0.0, sg = 0.0, sb = 0.0
        var hist = [Int](repeating: 0, count: 256)
        let c = Double(cos(wc?.angle ?? 0)), s = Double(sin(wc?.angle ?? 0))
        let h = Double(wc?.half ?? 0), keep = h * Double(wc?.stroke ?? 0) + 3 * Double(wc?.pixelScale ?? 1)
        func seg(_ px: Double, _ py: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Double {
            let pax = px - ax, pay = py - ay, bax = bx - ax, bay = by - ay
            let k = min(1, max(0, (pax * bax + pay * bay) / (bax * bax + bay * bay)))
            return hypot(pax - bax * k, pay - bay * k)
        }
        for y in 0..<img.height {
            for x in 0..<img.width {
                let o = y * row + x * 4
                guard b[o + 3] > 250 else { continue }
                if let wc {
                    let dx = Double(x) + 0.5 - Double(wc.center.x), dy = Double(y) + 0.5 - Double(wc.center.y)
                    let px = dx * c + dy * s, py = -dx * s + dy * c
                    if min(seg(px, py, -h, -h, h, h), seg(px, py, -h, h, h, -h)) < keep { continue }
                }
                let a = Double(b[o + 3]) / 255
                let bl = Double(b[o]) / 255 / a, gr = Double(b[o + 1]) / 255 / a, rd = Double(b[o + 2]) / 255 / a
                let l = 0.2126 * rd + 0.7152 * gr + 0.0722 * bl
                t.n += 1; sr += rd; sg += gr; sb += bl
                // Buntheit ohne den gewollten kühlen Silberhauch des Ausgrauens (Tönung 0,975/0,99/1,02 herausgerechnet)
                let tr = rd / 0.975, tg = gr / 0.99, tb = bl / 1.02
                t.chroma += max(tr, tg, tb) - min(tr, tg, tb)
                t.luma += l
                hist[min(255, max(0, Int(l * 255)))] += 1
            }
        }
        guard t.n > 0 else { return t }
        let n = Double(t.n)
        t.chroma /= n; t.luma /= n
        func pct(_ q: Double) -> Double {
            var acc = 0
            for (i, v) in hist.enumerated() { acc += v; if Double(acc) >= q * n { return Double(i) / 255 } }
            return 1
        }
        t.spread = pct(0.95) - pct(0.05)
        t.lab = lab(sr / n, sg / n, sb / n)
        return t
    }

    /// sRGB (Anzeigewerte 0..1) nach CIELAB (D65).
    private static func lab(_ r: Double, _ g: Double, _ b: Double) -> SIMD3<Double> {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let R = lin(r), G = lin(g), B = lin(b)
        let X = (0.4124 * R + 0.3576 * G + 0.1805 * B) / 0.95047
        let Y = 0.2126 * R + 0.7152 * G + 0.0722 * B
        let Z = (0.0193 * R + 0.1192 * G + 0.9505 * B) / 1.08883
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116 }
        return SIMD3(116 * f(Y) - 16, 500 * (f(X) - f(Y)), 200 * (f(Y) - f(Z)))
    }

    /// Farbe des flachen Kreuzes (warn_cross_fs) in CIELAB.
    private static let crossLab = lab(0.96, 0.14, 0.14)

    /// Ausgrauen messen: Figur mit Warnung gegen dieselbe Figur ohne Warnung (gleiche Farbe, gleicher Hintergrund).
    /// Gefordert: kein Rest der Bubble-Farbe (Buntheit ohne Silberhauch ≤ 0,02 und ≤ ein Viertel des Normalzustands),
    /// ruhiges Silbergrau (mittlere Luminanz 0,45..0,88: weder abgesoffen noch kreideweiß), Schattierung erhalten
    /// (Luminanz-Spanne ≥ 35 % des Normalzustands und ≥ 0,05) und klarer Abstand zum Rot des Kreuzes (ΔE ≥ 70).
    private static func checkGray(_ tag: String, warn: CGImage, cross wc: WarnCross, plain: CGImage?) {
        let g = bodyTone(warn, cross: wc)
        let p = plain.map { bodyTone($0, cross: nil) } ?? BodyTone()
        let dE = simd_length(g.lab - crossLab), dE0 = simd_length(p.lab - crossLab)
        check("Ausgrauen \(tag): entsättigt, Silbergrau, plastisch, Kreuz hebt sich ab",
              g.n > 500 && p.n > 500 && g.chroma <= 0.02 && g.chroma <= p.chroma * 0.25 && g.luma >= 0.45 && g.luma <= 0.88
                && g.spread >= max(0.05, p.spread * 0.35) && dE >= 70,
              String(format: "Buntheit %.3f (ohne Warnung %.3f), Luminanz %.2f, Spanne %.2f (ohne Warnung %.2f), ΔE zum Kreuz %.0f (ohne Warnung %.0f)",
                     g.chroma, p.chroma, g.luma, g.spread, p.spread, dE, dE0))
    }

    private struct Scene {
        var figure: CGImage
        var figureRect: NSRect        // Bildschirm-Punkte
        var labelFrame: NSRect
        var focus: NSRect             // Kopf bzw. Figur
        var backdrop: Backdrop
    }

    /// Ausschnitt `crop` (Bildschirm-Punkte) des nachgestellten Bildschirms mit Hintergrund, Figur und Label, Retina 2×.
    private static func compose(_ sc: Scene, crop: NSRect, label: CGImage?) -> CGImage? {
        let w = Int(crop.width * scale), h = Int(crop.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -crop.minX, y: -crop.minY)
        FreeStyleTest.drawBackdrop(ctx, sc.backdrop, screen)
        // Menüleiste und Dock andeuten (zeigt, wo der sichtbare Bereich endet)
        ctx.setFillColor(CGColor(gray: sc.backdrop == .codeDark || sc.backdrop == .studioDark ? 0.0 : 1.0, alpha: 0.55))
        ctx.fill(CGRect(x: screen.minX, y: visible.maxY, width: screen.width, height: screen.maxY - visible.maxY))
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 0.28))
        ctx.fill(CGRect(x: screen.midX - 330, y: 6, width: 660, height: visible.minY - 12))
        ctx.interpolationQuality = .none
        ctx.draw(sc.figure, in: sc.figureRect)
        if let label { ctx.draw(label, in: sc.labelFrame) }
        return ctx.makeImage()
    }

    private static func cropAround(_ r: NSRect, size: NSSize) -> NSRect {
        var c = NSRect(x: (r.midX - size.width / 2).rounded(), y: (r.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        c.origin.x = min(max(c.minX, screen.minX), screen.maxX - c.width)
        c.origin.y = min(max(c.minY, screen.minY), screen.maxY - c.height)
        return c
    }

    private static func classicScene(_ r: BubbleRenderer, _ p: OverlayPosition, color: Int, custom: CustomBubbleColor = .standard,
                                     backdrop: Backdrop, text: String, tag: String, gray: Bool = true) -> (Scene, CGImage?)? {
        let s = classicSim(p)
        let ps = p.panelSize
        guard let fig = r.renderOffscreen(sim: s, colorId: color, customColor: custom, width: Int(ps.width * scale), height: Int(ps.height * scale),
                                          optics: .standard) else {
            check("Klassisch \(tag) gerendert", false)
            return nil
        }
        let panel = OverlayController.targetFrame(in: screen, position: p)
        let head = headRect(s, panel: panel)
        let size = MicrophoneWarningLabel.size(for: text)
        // Lage wie in der App: nach der Zielpose des Kopfes (das Label steht schon, während die Figur auftaucht).
        let lf = MicrophoneWarningPlacement.frame(labelSize: size, figure: OverlayController.micWarningFigureRect(classic: s, panel: panel),
                                                  sides: MicrophoneWarningPlacement.sides(for: p), visible: visible).frame
        // Kreuz exakt auf der Gesichtsmitte: Schwerpunkt der roten Pixel gegen die erwartete Mitte
        let wc = BubbleRenderer.warnCross(for: s, width: fig.width, height: fig.height)
        let st = redStats(fig, center: CGPoint(x: CGFloat(wc.center.x), y: CGFloat(wc.center.y)), radius: CGFloat(wc.half) * 1.6)
        let off = hypot(st.centroid.x - CGFloat(wc.center.x), st.centroid.y - CGFloat(wc.center.y))
        let headPx = CGFloat(s.symbolRadius * Double(fig.height) / (2 * s.halfHeight))
        let tips = tipsOnFigure(fig, wc)
        // Die Figur ist bei Warnung grau: auch auf Signalrot zählen nur die Pixel des Kreuzes als rot (Schwerpunkt messbar).
        check("Kreuz Klassisch \(tag): sichtbar, zentriert auf dem Gesicht, Spitzen auf der Figur",
              st.count > Int(CGFloat(wc.half * wc.half) * 0.25) && off < max(3, CGFloat(wc.half) * 0.06) && tips == 4,
              String(format: "rote Pixel %d, Abweichung %.1f px, Kreuzbreite %.0f%% des Kopfdurchmessers, Spitzen auf der Figur %d/4",
                     st.count, off, Double(2 * CGFloat(wc.half) / (2 * headPx) * 100), tips))
        if gray {
            let plain = r.renderOffscreen(sim: classicSim(p, warn: false), colorId: color, customColor: custom, width: fig.width, height: fig.height,
                                          optics: .standard)
            checkGray("Klassisch \(tag)", warn: fig, cross: wc, plain: plain)
        }
        return (Scene(figure: fig, figureRect: panel, labelFrame: lf, focus: head, backdrop: backdrop), MicrophoneWarningLabel.render(text: text, scale: scale))
    }

    private static func freeScene(_ r: BubbleRenderer, _ style: FigureStyle, backdrop: Backdrop, text: String) -> (Scene, CGImage?)? {
        let f = freeSim(style)
        var bd: RenderBackdrop?
        let panel = OverlayController.freePanelFrame(visible: visible, position: .standard, figureSize: .medium)
        if style.usesBackdropCapture {
            // Lichtbrechung: der echte Hintergrund hinter dem Panel (aus dem nachgestellten Bildschirm, ohne Label: Ausschluss)
            let side = Int(panel.width * scale)
            if let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -panel.minX, y: -panel.minY)
                FreeStyleTest.drawBackdrop(ctx, backdrop, screen)
                bd = ctx.makeImage().flatMap { RenderBackdrop.fromImage($0, queue: r.queue) }
            }
        }
        guard let fig = r.renderFreeOffscreen(sim: f, style: style, colorIndex: 3, customColor: nil, size: .medium, backdrop: bd, pixelScale: Double(scale)) else {
            check("Frei \(style.rawValue) gerendert", false)
            return nil
        }
        let figRect = OverlayController.micWarningFigureRect(free: f, panel: panel)
        let size = MicrophoneWarningLabel.size(for: text)
        let lf = MicrophoneWarningPlacement.frame(labelSize: size, figure: figRect, sides: MicrophoneWarningPlacement.freeSides, visible: visible).frame
        let g = f.warnCrossGeometry(center: (Double(fig.width) / 2, Double(fig.height) / 2), pixelScale: Double(scale))
        let st = redStats(fig, center: CGPoint(x: g.x, y: g.y), radius: CGFloat(g.half) * 1.6)
        let off = hypot(st.centroid.x - g.x, st.centroid.y - g.y)
        let wc = WarnCross(center: SIMD2(Float(g.x), Float(g.y)), half: Float(g.half), angle: 0, alpha: 1, stroke: Float(FreeBubbleSim.warnCrossStroke), pixelScale: Float(scale))
        let tips = tipsOnFigure(fig, wc)
        let width = Double(coveredWidth(fig, row: Int(g.y)))
        check("Kreuz \(style.rawValue) (\(backdrop)): sichtbar, zentriert, Spitzen auf der Figur",
              st.count > Int(g.half * g.half * 0.25) && off < max(3, g.half * 0.06) && tips == 4,
              String(format: "rote Pixel %d, Abweichung %.1f px, Kreuzbreite %.0f%% der Figurbreite (Mittelzeile %.0f px), Spitzen auf der Figur %d/4",
                     st.count, off, 2 * g.half / max(width, 1) * 100, width, tips))
        let calm = FreeBubbleSim(style: style, seed: 7)
        calm.setState(.speaking)
        for _ in 0..<72 { calm.setInput(level: 0.3, syllable: 0.2); calm.step(1.0 / 60) }
        let plain = r.renderFreeOffscreen(sim: calm, style: style, colorIndex: 3, customColor: nil, size: .medium, backdrop: bd, pixelScale: Double(scale))
        checkGray("\(style.rawValue) (\(backdrop))", warn: fig, cross: wc, plain: plain)
        return (Scene(figure: fig, figureRect: panel, labelFrame: lf, focus: figRect, backdrop: backdrop), MicrophoneWarningLabel.render(text: text, scale: scale))
    }

    // MARK: Bögen

    private static func writeSheet(_ cells: [[(CGImage?, String)]], title: String, subtitle: String, to url: URL) {
        let pad = 32, labelH = 52, titleH = 120
        let cw = cells.flatMap { $0 }.compactMap { $0.0?.width }.max() ?? 400
        let ch = cells.flatMap { $0 }.compactMap { $0.0?.height }.max() ?? 400
        let cols = cells.map(\.count).max() ?? 1, rows = cells.count
        let W = pad + cols * (cw + pad), H = titleH + rows * (ch + labelH + pad) + pad
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.setFillColor(CGColor(srgbRed: 0.965, green: 0.96, blue: 0.95, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        text(ctx, title, at: CGPoint(x: pad, y: H - 62), size: 40, bold: true)
        text(ctx, subtitle, at: CGPoint(x: pad, y: H - 104), size: 26, bold: false)
        for (ri, row) in cells.enumerated() {
            for (ci, cell) in row.enumerated() {
                let x = pad + ci * (cw + pad), y = H - titleH - (ri + 1) * (ch + labelH + pad) + labelH
                if let img = cell.0 {
                    ctx.draw(img, in: CGRect(x: x + (cw - img.width) / 2, y: y + (ch - img.height) / 2, width: img.width, height: img.height))
                    ctx.setStrokeColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.55, alpha: 0.5)); ctx.setLineWidth(2)
                    ctx.stroke(CGRect(x: x + (cw - img.width) / 2, y: y + (ch - img.height) / 2, width: img.width, height: img.height).insetBy(dx: 1, dy: 1))
                }
                text(ctx, cell.1, at: CGPoint(x: x + 4, y: y - 38), size: 26, bold: false)
            }
        }
        guard let img = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil)
        let ok = CGImageDestinationFinalize(dest)
        if ok { images.append(url.lastPathComponent) }
        check("Vorschau \(url.lastPathComponent) geschrieben", ok, "\(W)×\(H) px")
    }

    private static func text(_ ctx: CGContext, _ s: String, at p: CGPoint, size: CGFloat, bold: Bool) {
        let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
        let attr = NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                               NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0.17, green: 0.17, blue: 0.19, alpha: 1)])
        ctx.textPosition = p
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
    }

    private static func sheetClassic(_ r: BubbleRenderer, _ out: URL) {
        let signal = CustomBubbleColor(hex: "#E8322B") ?? .standard
        r.prepareOwnColor()
        check("Pipelines der eigenen Farbe übersetzt (Signalrot-Kontrastprobe)", r.waitForOwnColor())
        let specs: [(OverlayPosition, Int, CustomBubbleColor, Backdrop, String)] = [
            (.untenRechts, 3, .standard, .windowLight, "Unten rechts · Lava · heller Schreibtisch"),
            (.untenRechts, 3, .standard, .codeDark, "Unten rechts · Lava · dunkler Schreibtisch"),
            (.untenRechts, CustomBubbleColor.colorId, signal, .studioLight, "Unten rechts · Signalrot #E8322B (Kontrast)"),
            (.obenMitte, 1, .standard, .windowLight, "Oben Mitte · Kobalt · hell"),
            (.linksMitte, 2, .standard, .codeDark, "Links Mitte · Sonnengelb · dunkel"),
            (.obenRechts, 5, .standard, .studioDark, "Oben rechts · Himbeere · dunkel")
        ]
        var cells: [(CGImage?, String)] = []
        for (p, c, custom, bd, caption) in specs {
            guard let (sc, label) = classicScene(r, p, color: c, custom: custom, backdrop: bd, text: lidText, tag: caption) else { continue }
            let crop = cropAround(sc.focus.union(sc.labelFrame).insetBy(dx: -40, dy: -40), size: NSSize(width: 600, height: 400))
            cells.append((compose(sc, crop: crop, label: label), caption))
        }
        writeSheet([Array(cells.prefix(3)), Array(cells.dropFirst(3))], title: "Mikrofon-Warnung · Klassisch · Kreuz auf dem Gesicht + Label",
                   subtitle: "Echter Metal-Renderer, Retina 2×, Ausschnitt 600×400 pt eines nachgestellten 1512×982-pt-Bildschirms (Menüleiste und Dock angedeutet)",
                   to: out.appendingPathComponent("01-klassisch-kreuz-label.png"))
    }

    private static func sheetStyles(_ r: BubbleRenderer, _ out: URL) {
        var rows: [[(CGImage?, String)]] = []
        for bd in [Backdrop.codeDark, .windowLight] {
            var row: [(CGImage?, String)] = []
            if let (sc, label) = classicScene(r, .untenRechts, color: 3, backdrop: bd, text: lidText, tag: "Stilbogen \(bd)", gray: false) {
                let crop = cropAround(sc.focus.union(sc.labelFrame).insetBy(dx: -24, dy: -24), size: NSSize(width: 440, height: 440))
                row.append((compose(sc, crop: crop, label: label), "Klassisch"))
            }
            for st in FigureStyle.freeStyles {
                guard let (sc, label) = freeScene(r, st, backdrop: bd, text: lidText) else { continue }
                let crop = cropAround(sc.focus.union(sc.labelFrame).insetBy(dx: -24, dy: -24), size: NSSize(width: 440, height: 440))
                row.append((compose(sc, crop: crop, label: label), st.names.de))
            }
            rows.append(row)
        }
        writeSheet(rows, title: "Mikrofon-Warnung · alle 8 Stile · großes rotes Kreuz + Label",
                   subtitle: "Oben dunkler, unten heller Schreibtisch · Klassisch und Samt-Blume auf dem Gesicht, übrige Stile mittig auf der Figur",
                   to: out.appendingPathComponent("02-alle-8-stile-kreuz.png"))
    }

    private static func sheetLabels(_ out: URL) {
        let keys = ["Kein Mikrofon angeschlossen", lidText, "Mikrofon stumm", "Kein Signal vom Mikrofon", "Mikrofon getrennt"]
        let colW: CGFloat = 330, rowH: CGFloat = 52, top: CGFloat = 70
        let size = NSSize(width: 4 * colW + 40, height: top + CGFloat(keys.count) * rowH + 30)
        let w = Int(size.width * 2), h = Int(size.height * 2)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.scaleBy(x: 2, y: 2)
        let columns: [(L10n.Language, Backdrop, String)] = [(.de, .windowLight, "DE · hell"), (.de, .codeDark, "DE · dunkel"),
                                                             (.en, .windowLight, "EN · hell"), (.en, .codeDark, "EN · dunkel")]
        for (ci, col) in columns.enumerated() {
            let x = 20 + CGFloat(ci) * colW
            let area = CGRect(x: x, y: 20, width: colW - 10, height: size.height - 40)
            FreeStyleTest.drawBackdrop(ctx, col.1, area)
            let dark = col.1 == .codeDark
            let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 15, nil)
            let attr = NSAttributedString(string: col.2, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                                      NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: dark ? 1 : 0.1, alpha: 1)])
            ctx.setFillColor(CGColor(gray: dark ? 0 : 1, alpha: 0.6))
            ctx.fill(CGRect(x: x, y: size.height - 20 - 34, width: colW - 10, height: 34))
            ctx.textPosition = CGPoint(x: x + 10, y: size.height - 20 - 23)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            for (ri, k) in keys.enumerated() {
                let t = L10n.t(k, in: col.0)
                guard let img = MicrophoneWarningLabel.render(text: t, scale: 2) else { continue }
                let s = MicrophoneWarningLabel.size(for: t)
                ctx.draw(img, in: CGRect(x: x + 6, y: size.height - top - CGFloat(ri + 1) * rowH, width: s.width, height: s.height))
            }
        }
        guard let img = ctx.makeImage() else { return }
        let url = out.appendingPathComponent("03-label-de-en.png")
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil)
        let ok = CGImageDestinationFinalize(dest)
        if ok { images.append(url.lastPathComponent) }
        check("Vorschau 03-label-de-en.png geschrieben (5 Kurztexte × DE/EN × hell/dunkel)", ok, "\(w)×\(h) px")
    }
}
