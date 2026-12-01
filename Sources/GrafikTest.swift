import Cocoa
import ImageIO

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

    var isDictationTest: Bool { transcribeFile != nil || testRecordSeconds != nil }

    /// Gesetzte Testmodi, die sich gegenseitig ausschließen (genau einer darf laufen; sonst hätte einer stillschweigend Vorrang).
    var exclusiveTestModes: [String] {
        var m: [String] = []
        if grafikTest { m.append("--grafiktest") }
        if windowTest { m.append("--fenstertest") }
        if modelTestCancelAfter != nil { m.append("--modelltest") }
        if transcribeFile != nil { m.append("--transkribiere") }
        if testRecordSeconds != nil { m.append("--testaufnahme") }
        return m
    }

    /// Darf neben einer laufenden Superbubble starten: GENAU ein reiner Grafik- oder Fenstertest (kein weiterer Testmodus)
    /// mit eigenem, getrenntem Datenordner. Keine Diktier-Taste, kein Mikrofon, keine Engine, kein Download.
    var isIsolatedParallelTest: Bool {
        (exclusiveTestModes == ["--grafiktest"] || exclusiveTestModes == ["--fenstertest"]) && LabIdentity.isSeparateDataDir(dataDir)
    }
    /// Jeder Testlauf des Bundles (siehe `TestRunIsolation`): eigene Zwischenablage, keine echten Einstellungen/Autostart.
    var isTestRun: Bool {
        TestRunIsolation.isTestRun(grafikTest: grafikTest, dictationTest: isDictationTest, windowTest: windowTest,
                                   modelTest: modelTestCancelAfter != nil, onlyTarget: testOnlyTargetBundleID != nil, dataDir: dataDir != nil)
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
