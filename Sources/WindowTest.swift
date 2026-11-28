import Cocoa
import AVFoundation

/// `--fenstertest`: zeichnet Einstellungs- und History-Fenster komplett offscreen (kein Anzeigen, kein Fokus-Klau, keine
/// Bildschirmaufnahme) im Hell- UND Dunkelmodus als scharfe 2x-PNGs und baut zwei beschriftete Kontaktbögen daraus.
enum WindowTest {
    static let appearances: [(name: String, appearance: NSAppearance.Name)] = [("hell", .aqua), ("dunkel", .darkAqua)]

    /// Ein Durchlauf: Sprache × Darstellung. Deutsch ohne Sprach-Zusatz im Dateinamen (wie bisher), Englisch mit „-en“.
    struct Pass {
        let language: AppLanguage
        let name: String
        let appearance: NSAppearance.Name
        var fileSuffix: String { language == .en ? "en-\(name)" : name }
    }
    static let passes: [Pass] = [AppLanguage.de, .en].flatMap { l in appearances.map { Pass(language: l, name: $0.name, appearance: $0.appearance) } }

    /// Beispiel-Update für die Update-Ansichten (nur Abbildung, wird nie geladen).
    static let sampleUpdate = UpdateManifest(
        schemaVersion: 1, bundleId: LabIdentity.bundleID, version: "0.3.0", build: 3, minOS: "14.0", publishedAt: "2026-11-27T16:00:00Z",
        url: "https://superbubble.m01n.com/updates/Superbubble-0.3.0-build3-arm64.zip", sha256: String(repeating: "0", count: 64), size: 5_400_000,
        notes: .init(de: "Updates kommen jetzt mit einem Klick. Dazu ruhigere Einstellungen und kleinere Korrekturen.",
                     en: "Updates now install with one click, plus calmer settings and small fixes."))

    static func sheetTitle(dark: Bool) -> String {
        L10n.t("Superbubble · Einstellungen & History") + " · " + (dark ? L10n.t("Dunkelmodus") : L10n.t("Hellmodus"))
    }

    static func setupSheetTitle(dark: Bool) -> String {
        L10n.t("Superbubble · Einrichtung") + " · " + (dark ? L10n.t("Dunkelmodus") : L10n.t("Hellmodus"))
    }

    /// Zustände des Einrichtungsassistenten im Fenstertest (eingespeist, keine echten Abfragen):
    /// Modell fehlt / Mikrofon offen / Bedienungshilfen offen / alles erteilt.
    static let setupStates: [(step: OnboardingWindowController.Step, hasModel: Bool, microphone: AVAuthorizationStatus, trusted: Bool)] = [
        (.model, false, .notDetermined, false),
        (.microphone, true, .notDetermined, false),
        (.accessibility, true, .authorized, false),
        (.done, true, .authorized, true)
    ]

    // MARK: Beispieldaten (nur im eigenen `--daten`-Ordner, nie im echten)

    /// Legt neutrale Beispieldaten an: 4 Diktate, 3 Wörterbuch-Regeln und zwei Platzhalter-Modelldateien in genau der
    /// erwarteten Größe (APFS-„sparse“, belegen praktisch keinen Platz), damit die Modellkarten „Aktiv“ und „Geladen“ zeigen.
    /// Die Platzhalter sind KEINE Modelle und werden nie geladen (der Fenstertest startet keine Engine).
    /// Jede Datei wird EINZELN und nur angelegt, wenn sie noch nicht existiert (`withoutOverwriting` bzw. `O_CREAT|O_EXCL`):
    /// Vorhandenes im übergebenen Ordner bleibt immer unberührt. Rückgabe: übersprungene (schon vorhandene) Dateien.
    @discardableResult
    static func seedSampleData(into dir: URL) -> [String] {
        let fm = FileManager.default
        guard LabIdentity.isSeparateDataDir(dir) else { return ["Ordner nicht getrennt – nichts angelegt"] }
        var skipped: [String] = []
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        func writeNew(_ name: String, _ data: Data?) {
            guard let data = data else { return }
            let url = dir.appendingPathComponent(name)
            guard TestRunIsolation.isInsideWithoutLinks(url, root: dir) else { skipped.append(name + " (Link)"); return }
            do { try data.write(to: url, options: .withoutOverwriting) } catch { skipped.append(name) }
        }
        let now = Date()
        func entry(_ minutesAgo: Double, _ dur: Double, _ ms: Int, _ text: String, ok: Bool = true, note: String? = nil) -> HistoryEntry {
            HistoryEntry(id: UUID().uuidString, timestamp: now.addingTimeInterval(-minutesAgo * 60), durationSeconds: dur, processingMs: ms,
                         text: text, wavFile: nil, status: ok ? .ok : .failed, note: note)
        }
        let entries = [
            entry(3, 6.4, 820, "Bitte das Kubernetes-Cluster vor dem Update einmal sauber neu starten und danach die Logs prüfen."),
            entry(18, 4.1, 610, "Die neue macOS-Version bringt ein deutlich ruhigeres Einstellungsfenster mit."),
            entry(42, 9.8, 1240, "Superbubble diktiert komplett lokal auf diesem Mac. Aufnahme und Text verlassen den Rechner nicht."),
            // Echte App-Meldung (so speichert DictationController sie); erscheint im englischen Fenster übersetzt.
            entry(65, 2.2, 0, "", ok: false, note: "Die Sprach-Engine fehlt in dieser App")
        ]
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601   // wie HistoryStore
        writeNew("history.json", try? enc.encode(entries))
        let dict = DictionaryData(prompt: "Superbubble, Kubernetes, macOS, Whisper, Metal",
                                  replacements: [ReplacementRule(original: "kubernetis", with: "Kubernetes"),
                                                 ReplacementRule(original: "mac os", with: "macOS"),
                                                 ReplacementRule(original: "meine Anschrift", with: "Musterweg 4\n12345 Musterstadt")])
        writeNew("dictionary.json", try? enc.encode(dict))
        let models = dir.appendingPathComponent("models", isDirectory: true)
        // Modell-Ordner nie über einen Link anlegen oder betreten (Platzhalter landen sonst außerhalb von `--daten`).
        guard TestRunIsolation.isInsideWithoutLinks(models, root: dir) else { return skipped + ["models (Link)"] }
        try? fm.createDirectory(at: models, withIntermediateDirectories: true)
        for m in [ModelStore.WhisperModel.largeV3Turbo, .largeV3TurboQ5] {
            let url = models.appendingPathComponent(m.fileName)
            guard TestRunIsolation.isInsideWithoutLinks(url, root: dir) else { skipped.append("models/" + m.fileName + " (Link)"); continue }
            let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)   // nie eine vorhandene Datei/Link anfassen
            guard fd >= 0 else { skipped.append("models/" + m.fileName); continue }
            _ = ftruncate(fd, off_t(m.expectedSize))   // sparse: richtige Größe, keine Daten
            close(fd)
        }
        writeNew("BEISPIELDATEN.txt", ("Beispieldaten des Superbubble-Fenstertests (--fenstertest). Neutral, ohne echte Diktate.\n"
            + "models/*.bin sind leere Platzhalter in Sollgröße (sparse) – keine Whisper-Modelle, nur für die Anzeige.\n").data(using: .utf8))
        return skipped
    }

    // MARK: Rendern

    /// Zeichnet das ganze Fenster (inkl. Titelleiste) bei 2x in ein Bitmap – ohne es anzuzeigen.
    static func render(_ window: NSWindow, scale: CGFloat = 2) -> NSBitmapImageRep? {
        guard let frameView = window.contentView?.superview ?? window.contentView else { return nil }
        // Mehrere Layout-Durchgänge: mehrzeilige Labels übernehmen ihre Breite erst nach dem ersten Durchgang.
        for _ in 0..<4 { frameView.layoutSubtreeIfNeeded(); window.contentView?.needsLayout = true }
        frameView.layoutSubtreeIfNeeded()
        let size = frameView.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        // Auf einen deckenden Fensterhintergrund in der jeweiligen Darstellung legen (transparente Bereiche, abgerundete Ecken).
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return rep }
        out.size = size   // vor dem Kontext setzen: dann zeichnet er in Punkten (2x-Pixel)
        guard let ctx = NSGraphicsContext(bitmapImageRep: out) else { return rep }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: size).fill()
        }
        rep.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return out
    }

    /// Schreibt das PNG. Mit `root` (Fenstertest-Ausgabe) nur, wenn Ziel und alle Zwischenordner innerhalb dieser Wurzel
    /// liegen und kein symbolischer Link sind (sonst kein Schreibzugriff, Rückgabe false).
    static func writePNG(_ rep: NSBitmapImageRep, to url: URL, root: URL? = nil) -> Bool {
        if let r = root, !TestRunIsolation.isInsideWithoutLinks(url, root: r) { return false }
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }

    // MARK: Kontaktbogen

    /// Beschrifteter Übersichtsbogen (Standard 3 Spalten) aus den Einzelbildern einer Darstellung.
    static func contactSheet(_ tiles: [(label: String, image: NSBitmapImageRep)], title: String, appearance: NSAppearance,
                             columns: Int = 3, tileWidth: CGFloat = 760) -> NSBitmapImageRep? {
        guard !tiles.isEmpty else { return nil }
        let cols = max(1, columns)
        let tileW = tileWidth, gap: CGFloat = 36, labelH: CGFloat = 30, headerH: CGFloat = 70
        let tileHs = tiles.map { tileW * $0.image.size.height / max(1, $0.image.size.width) }
        let rows = Int(ceil(Double(tiles.count) / Double(cols)))
        var rowH: [CGFloat] = []
        for r in 0..<rows { rowH.append((r * cols..<min(tiles.count, (r + 1) * cols)).map { tileHs[$0] }.max() ?? 0) }
        let width = CGFloat(cols) * tileW + CGFloat(cols + 1) * gap
        let height = headerH + rowH.reduce(0, +) + CGFloat(rows) * (labelH + gap) + gap
        let scale: CGFloat = 1.5
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: width, height: height)
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        appearance.performAsCurrentDrawingAppearance {
            NSColor.underPageBackgroundColor.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            let titleAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 24, weight: .bold), .foregroundColor: NSColor.labelColor]
            NSAttributedString(string: title, attributes: titleAttrs).draw(at: NSPoint(x: gap, y: height - 46))
            let labelAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
            var y = height - headerH
            for r in 0..<rows {
                y -= labelH
                for c in 0..<cols {
                    let i = r * cols + c
                    guard i < tiles.count else { continue }
                    let x = gap + CGFloat(c) * (tileW + gap)
                    NSAttributedString(string: tiles[i].label, attributes: labelAttrs).draw(at: NSPoint(x: x, y: y + 6))
                    let h = tileHs[i]
                    let rect = NSRect(x: x, y: y - h, width: tileW, height: h)
                    NSGraphicsContext.saveGraphicsState()
                    let sh = NSShadow()
                    sh.shadowColor = NSColor.black.withAlphaComponent(0.25)
                    sh.shadowBlurRadius = 14
                    sh.shadowOffset = NSSize(width: 0, height: -4)
                    sh.set()
                    NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).addClip()
                    tiles[i].image.draw(in: rect)
                    NSGraphicsContext.restoreGraphicsState()
                    NSColor.separatorColor.setStroke()
                    let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
                    border.lineWidth = 1
                    border.stroke()
                }
                y -= rowH[r] + gap
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}
