import Foundation

// Prüft die Einfüge-Entscheidung (PasteService.decide) über ALLE 64 Kombinationen – ohne Fenster, Tasten oder Zwischenablage.
// Regel: eingefügt wird nur, wenn ein Ziel gemerkt wurde, die Freigabe da ist, das gemerkte Fenster bekannt war,
// dieselbe App vorn ist, das aktuelle Fenster bekannt ist UND beide Fenster dasselbe sind.
var failures = 0, pasteCases = 0
for bits in 0..<64 {
    let f = (0..<6).map { (bits >> $0) & 1 == 1 }
    let d = PasteService.decide(targetCaptured: f[0], trusted: f[1], storedWindowKnown: f[2], sameFrontApp: f[3], currentWindowKnown: f[4], sameWindow: f[5])
    let allTrue = f.allSatisfy { $0 }
    if d == .paste { pasteCases += 1 }
    if (d == .paste) != allTrue {
        failures += 1
        print("[FEHL] \(f) -> \(d)")
    }
}
func check(_ name: String, _ got: PasteService.Decision, _ want: PasteService.Decision) {
    let ok = got == want
    if !ok { failures += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name): \(got)")
}
print("Kombinationen mit Einfügen: \(pasteCases) von 64 (erwartet genau 1)")
check("Review-Fall: beim Aufnahme-Ende kein Fenster, später Fenster derselben App vorn",
      PasteService.decide(targetCaptured: true, trusted: true, storedWindowKnown: false, sameFrontApp: true, currentWindowKnown: true, sameWindow: false), .targetUnknown)
check("Gemerktes Fenster bekannt, aktuelles nicht bestimmbar",
      PasteService.decide(targetCaptured: true, trusted: true, storedWindowKnown: true, sameFrontApp: true, currentWindowKnown: false, sameWindow: false), .targetUnknown)
check("Anderes Fenster derselben App",
      PasteService.decide(targetCaptured: true, trusted: true, storedWindowKnown: true, sameFrontApp: true, currentWindowKnown: true, sameWindow: false), .targetChanged)
check("Andere App vorn",
      PasteService.decide(targetCaptured: true, trusted: true, storedWindowKnown: true, sameFrontApp: false, currentWindowKnown: false, sameWindow: false), .targetChanged)
check("Keine Bedienungshilfen",
      PasteService.decide(targetCaptured: true, trusted: false, storedWindowKnown: false, sameFrontApp: true, currentWindowKnown: false, sameWindow: false), .noPermission)
check("Kein Ziel gemerkt",
      PasteService.decide(targetCaptured: false, trusted: true, storedWindowKnown: false, sameFrontApp: false, currentWindowKnown: false, sameWindow: false), .noTarget)
check("Dasselbe Fenster",
      PasteService.decide(targetCaptured: true, trusted: true, storedWindowKnown: true, sameFrontApp: true, currentWindowKnown: true, sameWindow: true), .paste)
if pasteCases != 1 { failures += 1 }
print(failures == 0 ? "Einfüge-Entscheidung: alle Prüfungen bestanden" : "Einfüge-Entscheidung: \(failures) Fehler")

// MARK: Zwischenablage wiederherstellen (nur eigene, eindeutig benannte Zwischenablagen – die System-Zwischenablage bleibt unberührt)
import AppKit
func ok(_ name: String, _ cond: Bool, _ detail: String = "") {
    if !cond { failures += 1 }
    print("[\(cond ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
let initialPosts = PasteService.commandVPosts
var boards: [NSPasteboard] = []
func board() -> NSPasteboard { let b = NSPasteboard.withUniqueName(); boards.append(b); return b }
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
let rtfType = NSPasteboard.PasteboardType.rtf, pngType = NSPasteboard.PasteboardType.png
let customType = NSPasteboard.PasteboardType("com.example.bubblehead.test")
let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4])
/// Nutzer-Inhalt: zwei Einträge, mehrere Typen (Text, RTF, eigener Typ; Bild).
func fillUser(_ pb: NSPasteboard) {
    pb.clearContents()
    let a = NSPasteboardItem()
    a.setString("Nutzer-Text", forType: .string)
    a.setData("{\\rtf1 Nutzer}".data(using: .utf8)!, forType: rtfType)
    a.setData(Data([0, 1, 2, 255]), forType: customType)
    let b = NSPasteboardItem()
    b.setData(pngBytes, forType: pngType)
    pb.writeObjects([a, b])
}
func isUser(_ pb: NSPasteboard) -> Bool {
    let items = pb.pasteboardItems ?? []
    guard items.count == 2 else { return false }
    return items[0].string(forType: .string) == "Nutzer-Text" && items[0].data(forType: rtfType) == "{\\rtf1 Nutzer}".data(using: .utf8)
        && items[0].data(forType: customType) == Data([0, 1, 2, 255]) && items[1].data(forType: pngType) == pngBytes
}
func text(_ pb: NSPasteboard) -> String? { pb.string(forType: .string) }
/// Anbieter, der nie Daten liefert (steht für einen nicht mehr lieferbaren „lazy“ Typ).
final class EmptyProvider: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {}
}
let emptyProvider = EmptyProvider()
let lazyType = NSPasteboard.PasteboardType("com.example.bubblehead.lazy")

// 1. Sichern und Zurücklegen: alle Einträge und Typen bitgleich, Leerzustand bleibt leer
do {
    let pb = board(); fillUser(pb)
    let snap = ClipboardSnapshot.capture(pb)
    pb.clearContents(); pb.setString("Diktat", forType: .string)
    snap?.restore(to: pb)
    ok("Sichern/Zurücklegen: 2 Einträge, Text + RTF + eigener Typ + Bild bitgleich", snap != nil && snap!.wasEmpty == false && isUser(pb),
       "Typen je Eintrag \(snap?.items.map { $0.count } ?? [])")
    let empty = board(); empty.clearContents()
    let es = ClipboardSnapshot.capture(empty)
    empty.setString("Diktat", forType: .string)
    es?.restore(to: empty)
    ok("Leere Zwischenablage: Leerzustand gemerkt und wiederhergestellt", es?.wasEmpty == true && (empty.pasteboardItems ?? []).isEmpty && text(empty) == nil)
}
// 2. Nicht lesbare (lazy) Typen werden sicher übersprungen
do {
    let pb = board(); pb.clearContents()
    let a = NSPasteboardItem()
    a.setString("bleibt", forType: .string)
    a.setDataProvider(emptyProvider, forTypes: [lazyType])
    pb.writeObjects([a])
    let snap = ClipboardSnapshot.capture(pb)
    pb.clearContents(); pb.setString("Diktat", forType: .string)
    snap?.restore(to: pb)
    ok("Lazy-Typ ohne Daten übersprungen, lesbarer Rest wiederhergestellt", snap?.items.first?.count == 1 && text(pb) == "bleibt"
       && !(pb.pasteboardItems?.first?.types.contains(lazyType) ?? true))
    let only = board(); only.clearContents()
    let b = NSPasteboardItem(); b.setDataProvider(emptyProvider, forTypes: [lazyType]); only.writeObjects([b])
    ok("Nur unlesbare Typen: keine Sicherung (nichts Sicheres zurückzulegen, Diktat bleibt)", ClipboardSnapshot.capture(only) == nil)
}
// 3. Eingefügt (.pasted): nach ~250 ms zurückgelegt, aber nicht vorher
do {
    let pb = board(); fillUser(pb)
    let r = ClipboardRestorer()
    let prep = PasteService.prepareClipboard("Diktat A", restoreClipboard: true, pasteboard: pb, restorer: r)
    let afterCopy = text(pb)
    PasteService.finishClipboard(.pasted(app: "Test"), snapshot: prep.snapshot, changeCount: prep.changeCount, pasteboard: pb, restorer: r)
    spin(0.12)
    let early = text(pb)
    spin(0.30)
    ok("Eingefügt: Diktat liegt zum Einfügen bereit, nach ~250 ms ist der Nutzer-Inhalt zurück", afterCopy == "Diktat A" && early == "Diktat A" && isUser(pb) && r.restoredCount == 1,
       "nach 120 ms: \(early ?? "nil")")
}
// 4. changeCount-Wächter: inzwischen etwas anderes kopiert -> nichts zurücklegen
do {
    let pb = board(); fillUser(pb)
    let r = ClipboardRestorer()
    let prep = PasteService.prepareClipboard("Diktat B", restoreClipboard: true, pasteboard: pb, restorer: r)
    PasteService.finishClipboard(.pasted(app: "Test"), snapshot: prep.snapshot, changeCount: prep.changeCount, pasteboard: pb, restorer: r)
    spin(0.05)
    pb.clearContents(); pb.setString("Nutzer kopiert neu", forType: .string)
    spin(0.40)
    ok("changeCount geändert (Nutzer kopiert in der Zwischenzeit): nichts überschrieben", text(pb) == "Nutzer kopiert neu" && r.restoredCount == 0 && r.skippedChangedCount == 1)
}
// 5. Alle „kopiert“-Fälle und Einstellung aus: Diktat bleibt in der Zwischenablage, nie Restore
do {
    let outcomes: [PasteService.Outcome] = [.copiedNoPermission, .copiedTargetChanged(app: "X"), .copiedTargetUnknown(app: "X"), .copiedNoTarget]
    var allKept = true
    for o in outcomes {
        let pb = board(); fillUser(pb)
        let r = ClipboardRestorer()
        let prep = PasteService.prepareClipboard("Diktat C", restoreClipboard: true, pasteboard: pb, restorer: r)
        PasteService.finishClipboard(o, snapshot: prep.snapshot, changeCount: prep.changeCount, pasteboard: pb, restorer: r)
        spin(0.32)
        if text(pb) != "Diktat C" || r.hasPending || r.restoredCount != 0 { allKept = false }
    }
    ok("Blockiert/kopiert (keine Freigabe, Ziel gewechselt/unbekannt, kein Ziel): Diktat bleibt für ⌘V, kein Restore", allKept)
    // Echter Weg über deliver ohne Ziel (wie „Erneut transkribieren“ aus der History: target nil) – sendet kein ⌘V.
    let pb = board(); fillUser(pb)
    let out = PasteService.deliver("Diktat Retry", to: nil, restoreClipboard: true, pasteboard: pb)
    spin(0.32)
    ok("deliver ohne Ziel (History-Retry): .copiedNoTarget, Diktat bleibt, kein Restore", out == .copiedNoTarget && text(pb) == "Diktat Retry" && !ClipboardRestorer.shared.hasPending)
    let off = board(); fillUser(off)
    let r = ClipboardRestorer()
    let prep = PasteService.prepareClipboard("Diktat D", restoreClipboard: false, pasteboard: off, restorer: r)
    PasteService.finishClipboard(.pasted(app: "Test"), snapshot: prep.snapshot, changeCount: prep.changeCount, pasteboard: off, restorer: r)
    spin(0.32)
    ok("Einstellung aus: keine Sicherung, Diktat bleibt nach dem Einfügen liegen (wie bisher)", prep.snapshot == nil && text(off) == "Diktat D" && r.restoredCount == 0)
}
// 6. Schnelles Folge-Diktat: ausstehender Restore wird abgebrochen, alter Inhalt überschreibt nie das neue Diktat
do {
    let pb = board(); fillUser(pb)
    let r = ClipboardRestorer()
    let p1 = PasteService.prepareClipboard("Diktat 1", restoreClipboard: true, pasteboard: pb, restorer: r)
    PasteService.finishClipboard(.pasted(app: "Test"), snapshot: p1.snapshot, changeCount: p1.changeCount, pasteboard: pb, restorer: r)
    spin(0.10)
    let p2 = PasteService.prepareClipboard("Diktat 2", restoreClipboard: true, pasteboard: pb, restorer: r)
    let pendingAfter2 = r.hasPending
    spin(0.25)   // der Termin von Diktat 1 wäre jetzt fällig gewesen
    let between = text(pb)
    PasteService.finishClipboard(.pasted(app: "Test"), snapshot: p2.snapshot, changeCount: p2.changeCount, pasteboard: pb, restorer: r)
    spin(0.12)
    let beforeRestore2 = text(pb)
    spin(0.25)
    ok("Folge-Diktat eingefügt: Restore 1 abgebrochen, Diktat 2 nie überschrieben, danach der ursprüngliche Nutzer-Inhalt zurück",
       !pendingAfter2 && between == "Diktat 2" && beforeRestore2 == "Diktat 2" && isUser(pb) && r.cancelledCount >= 1 && r.restoredCount == 1,
       "zwischendurch \(between ?? "nil"), vor Restore \(beforeRestore2 ?? "nil")")
    // Folge-Diktat blockiert: Restore 1 abgebrochen, Diktat 2 bleibt dauerhaft für ⌘V liegen
    let pb2 = board(); fillUser(pb2)
    let r2 = ClipboardRestorer()
    let q1 = PasteService.prepareClipboard("Diktat 1", restoreClipboard: true, pasteboard: pb2, restorer: r2)
    PasteService.finishClipboard(.pasted(app: "Test"), snapshot: q1.snapshot, changeCount: q1.changeCount, pasteboard: pb2, restorer: r2)
    spin(0.10)
    let q2 = PasteService.prepareClipboard("Diktat 2", restoreClipboard: true, pasteboard: pb2, restorer: r2)
    PasteService.finishClipboard(.copiedTargetChanged(app: "X"), snapshot: q2.snapshot, changeCount: q2.changeCount, pasteboard: pb2, restorer: r2)
    spin(0.45)
    ok("Folge-Diktat blockiert: Restore 1 abgebrochen, Diktat 2 bleibt (weder alter Inhalt noch Diktat 1)", text(pb2) == "Diktat 2" && r2.restoredCount == 0 && !r2.hasPending)
}
// 7. Einstellung: Standard aus, gemerkt; gesperrte Instanz (Grafiktest) liest und schreibt nie
do {
    final class CountingDefaults: MemoryDefaults {
        var reads = 0, writes = 0
        override func object(forKey k: String) -> Any? { reads += 1; return super.object(forKey: k) }
        override func bool(forKey k: String) -> Bool { reads += 1; return super.bool(forKey: k) }
        override func set(_ v: Any?, forKey k: String) { writes += 1; super.set(v, forKey: k) }
        override func set(_ v: Bool, forKey k: String) { writes += 1; super.set(v, forKey: k) }
    }
    let d = CountingDefaults()
    let open = RestoreClipboardSetting(defaults: d, restricted: false)
    let s0 = open.isEnabled
    let w1 = open.set(true), v1 = open.isEnabled
    d.reads = 0; d.writes = 0
    let locked = RestoreClipboardSetting(defaults: d, restricted: true)
    let lv = locked.isEnabled, lw = locked.set(false)
    let lockedReads = d.reads, lockedWrites = d.writes
    let v2 = open.isEnabled
    ok("Einstellung „restoreClipboard“: Standard aus, ungesperrt gemerkt", RestoreClipboardSetting.key == "restoreClipboard" && !s0 && w1 && v1 && v2)
    ok("Einstellung gesperrt (Grafiktest): immer aus, 0 Lese- und 0 Schreibzugriffe", !lv && !lw && lockedReads == 0 && lockedWrites == 0,
       "Lesen \(lockedReads), Schreiben \(lockedWrites)")
}
// 8. Nachbesserung Mangel 2: Testläufe des Bundles – eigene Zwischenablage, Einstellung gesperrt, echter DictationController
do {
    var wrong: [String] = []
    for bits in 0..<64 {
        let f = (0..<6).map { (bits >> $0) & 1 == 1 }
        let t = TestRunIsolation.isTestRun(grafikTest: f[0], dictationTest: f[1], windowTest: f[2], modelTest: f[3], onlyTarget: f[4], dataDir: f[5])
        if t != f.contains(true) { wrong.append("\(f)") }
    }
    ok("Testlauf-Erkennung: jede der 5 Testarten und --daten allein zählt, alle 64 Kombinationen",
       wrong.isEmpty, wrong.joined(separator: "; "))
    let t1 = TestRunIsolation.pasteboard(testRun: true), t2 = TestRunIsolation.pasteboard(testRun: true)
    boards += [t1, t2]
    ok("Testlauf-Zwischenablage: eigene, eindeutig benannte (nie .general), je Instanz verschieden",
       t1.name != .general && t2.name != .general && t1.name != t2.name, "\(t1.name.rawValue)")
    // Einstellung in jeder einzelnen Testart gesperrt: liest nicht, schreibt nicht, auch wenn sie „an“ gespeichert ist.
    final class CountingDefaults2: MemoryDefaults {
        var reads = 0, writes = 0
        override func object(forKey k: String) -> Any? { reads += 1; return super.object(forKey: k) }
        override func bool(forKey k: String) -> Bool { reads += 1; return super.bool(forKey: k) }
        override func set(_ v: Any?, forKey k: String) { writes += 1; super.set(v, forKey: k) }
        override func set(_ v: Bool, forKey k: String) { writes += 1; super.set(v, forKey: k) }
    }
    let d = CountingDefaults2()
    d.set(true, forKey: RestoreClipboardSetting.key)
    var allLocked = true
    for k in 0..<6 {
        let f = (0..<6).map { $0 == k }
        d.reads = 0; d.writes = 0
        let st = RestoreClipboardSetting(defaults: d, restricted: TestRunIsolation.isTestRun(grafikTest: f[0], dictationTest: f[1], windowTest: f[2], modelTest: f[3], onlyTarget: f[4], dataDir: f[5]))
        if st.isEnabled || st.set(true) || d.reads != 0 || d.writes != 0 { allLocked = false }
    }
    let normal = RestoreClipboardSetting(defaults: d, restricted: TestRunIsolation.isTestRun(grafikTest: false, dictationTest: false, windowTest: false, modelTest: false, onlyTarget: false))
    let normalOn = normal.isEnabled
    ok("Einstellung in jeder Testart gesperrt (aus, 0 Lese-/Schreibzugriffe trotz gespeichertem „an“), im Normalbetrieb wirksam", allLocked && normalOn)
}
do {
    // Echter DictationController (unveränderter App-Code) mit eigener Zwischenablage: Auslieferung landet nur dort.
    let tmp = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("pastecheck-\(getpid())", isDirectory: true)
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let md = MemoryDefaults()
    let models = ModelStore(labSupportDir: tmp, devOverridePath: nil, defaults: md)
    let history = HistoryStore(supportDir: tmp)
    let whisper = WhisperService(modelPathProvider: { nil }, engineOverride: nil)
    let own = TestRunIsolation.pasteboard(testRun: true)
    boards.append(own)
    fillUser(own)
    let dc = DictationController(whisper: whisper, models: models, history: history, restricted: true, pasteboard: own)
    dc.restoreClipboardEnabled = { true }
    let out = dc.deliver("Diktat Testlauf", to: nil, existingEntry: false)
    spin(0.35)
    ok("DictationController mit eigener Zwischenablage: Diktat landet dort (kein Ziel -> kopiert, kein Restore)",
       dc.pasteboard === own && out == .copiedNoTarget && text(own) == "Diktat Testlauf" && !ClipboardRestorer.shared.hasPending)
    history.add(HistoryEntry(id: "ok", timestamp: Date(), durationSeconds: 1, processingMs: 100, text: "Letzter Text",
                             wavFile: nil, status: .ok, note: nil))
    history.add(HistoryEntry(id: "failed", timestamp: Date(), durationSeconds: 1, processingMs: 100, text: "",
                             wavFile: nil, status: .failed, note: "Test"))
    ok("Erneut einfügen verwendet das letzte erfolgreiche Diktat und die isolierte Zwischenablage",
       dc.repasteLast() == .copiedNoTarget && text(own) == "Letzter Text" && !ClipboardRestorer.shared.hasPending)
    let retryOut = dc.deliver("Retry Testlauf", to: nil, existingEntry: true)
    spin(0.35)
    ok("DictationController History-Retry: ebenfalls nur die eigene Zwischenablage, Text bleibt", retryOut == .copiedNoTarget && text(own) == "Retry Testlauf")
    try? FileManager.default.removeItem(at: tmp)
}
// Abschluss-Fix: isolierte Test-Zwischenablage + gültiges Ziel (vorderste App) -> nie ⌘V, nie .pasted, kein Restore.
do {
    let iso = TestRunIsolation.pasteboard(testRun: true)
    boards.append(iso)
    let front = NSWorkspace.shared.frontmostApplication
    // Echtes Ziel wie bei Aufnahme-Ende (mit Fenster, wenn Bedienungshilfen freigegeben); sonst die vorderste App ohne Fenster.
    let target = PasteService.captureTarget()
        ?? front.map { PasteService.Target(pid: $0.processIdentifier, appName: $0.localizedName ?? "App", window: nil) }
    let postsBefore = PasteService.commandVPosts
    let out = PasteService.deliver("Test", to: target, restoreClipboard: true, pasteboard: iso)
    let pendingNow = ClipboardRestorer.shared.hasPending
    spin(0.35)
    ok("Isolierte Zwischenablage + gültiges Ziel (\(target?.appName ?? "kein Ziel"), Fenster \(target?.window != nil ? "bekannt" : "unbekannt")): .copiedNoTarget, kein ⌘V, kein Restore, Text bleibt",
       target != nil && out == .copiedNoTarget && PasteService.commandVPosts == postsBefore && !pendingNow && !ClipboardRestorer.shared.hasPending
       && text(iso) == "Test", "Ergebnis \(out), ⌘V gesendet \(PasteService.commandVPosts - postsBefore)×")
}
// Verdrahtung im App-Code (Quelltext): alle Testarten -> isTestRun, eigene Zwischenablage, Einstellung und Autostart gesperrt,
// kein direkter Zugriff auf NSPasteboard.general außerhalb von PasteService.
if CommandLine.arguments.count > 1 {
    let src = CommandLine.arguments[1]
    func read(_ f: String) -> String { (try? String(contentsOfFile: src + "/" + f, encoding: .utf8)) ?? "" }
    func code(_ f: String) -> String { read(f).split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("///") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n") }
    let app = code("AppDelegate.swift"), launch = read("GrafikTest.swift")
    let isTestRunDef = launch.range(of: "var isTestRun: Bool {").map { String(launch[$0.lowerBound...].prefix(400)) } ?? ""
    ok("LaunchOptions.isTestRun umfasst Grafiktest, Diktat-Test (--transkribiere/--testaufnahme), --fenstertest, --modelltest, --nur-ziel, --daten",
       ["grafikTest: grafikTest", "dictationTest: isDictationTest", "windowTest: windowTest", "modelTest: modelTestCancelAfter != nil", "onlyTarget: testOnlyTargetBundleID != nil", "dataDir: dataDir != nil"].allSatisfy { isTestRunDef.contains($0) })
    ok("AppDelegate: Einstellung, Autostart und Zwischenablage hängen an isTestRun; DictationController und History bekommen sie",
       app.contains("RestoreClipboardSetting(defaults: settingsDefaults, restricted: launchOptions.isTestRun)")
       && app.contains("let defaults = TestRunIsolation.defaults(testRun: options.isTestRun)") && !app.contains("UserDefaults.standard")
       && app.contains("LaunchAtLogin(restricted: launchOptions.isTestRun)")
       && app.contains("TestRunIsolation.pasteboard(testRun: options.isTestRun)")
       && app.contains("pasteboard: pb)") && app.contains("HistoryWindowController(history: history, pasteboard: pasteboard"))
    let direct = ["AppDelegate.swift", "DictationController.swift", "HistoryWindowController.swift", "AppMenus.swift", "SettingsWindowController.swift",
                  "SettingsUI.swift", "OverlayController.swift", "WindowTest.swift", "SuperbubbleMigration.swift"].filter { code($0).contains("NSPasteboard.general") }
    ok("Kein direkter Zugriff auf NSPasteboard.general in AppDelegate, DictationController, History, Menüs, Einstellungen, Overlay, Fenstertest, Migration",
       direct.isEmpty, direct.joined(separator: ", "))
} else { ok("Quellordner als Argument übergeben", false) }

for b in boards { b.releaseGlobally() }
ok("Kein echtes ⌘V im gesamten Prüflauf", initialPosts == PasteService.commandVPosts)
print(failures == 0 ? "Einfügen & Zwischenablage: alle Prüfungen bestanden" : "Einfügen & Zwischenablage: \(failures) Fehler")
exit(failures == 0 ? 0 : 1)
