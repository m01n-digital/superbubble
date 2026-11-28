import Foundation
import CryptoKit

// Prüft SuperbubbleMigration vollständig in einem eigenen Prüffeld (nie mit echten Ordnern oder echten Defaults):
// APFS-Klon, Quelle byte-identisch unverändert, zweiter Lauf überschreibt nichts, Symlinks/.part/fremde Dateien ignoriert,
// Autostart nie übernommen, Produktiv-Weiche (Testlauf/--daten führt die Migration nie aus).
// Aufruf: migrationcheck <arbeitsordner> <Quellordner>
let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let srcCode = CommandLine.arguments[2]
let fm = FileManager.default
try? fm.removeItem(at: work)
try! fm.createDirectory(at: work, withIntermediateDirectories: true)

var fails = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if !ok { fails += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}

// Sicherheitsnetz: Prüffeld darf nie ein echter App-Ordner sein.
guard LabIdentity.isSeparateDataDir(work) else { print("Prüffeld ungültig"); exit(2) }

func write(_ url: URL, _ data: Data) { try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true); try! data.write(to: url) }
func random(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8.random(in: 0...255) }) }
func sparse(_ url: URL, size: Int64, head: Data) {
    write(url, head)
    let h = try! FileHandle(forWritingTo: url); try! h.truncate(atOffset: UInt64(size)); try! h.close()
}
func sha(_ url: URL) -> String {
    guard let h = try? FileHandle(forReadingFrom: url) else { return "-" }
    defer { try? h.close() }
    var hasher = SHA256()
    while true { let c = autoreleasepool { h.readData(ofLength: 8 << 20) }; if c.isEmpty { break }; hasher.update(data: c) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}
/// Vollständiger Zustand eines Baums per lstat (Typ, Rechte, Größe, mtime, Inhalt bzw. Link-Ziel) – folgt keinem Link.
func snapshot(_ root: URL) -> [String: String] {
    var out: [String: String] = [:]
    func walk(_ u: URL, _ rel: String) {
        var st = stat()
        guard lstat(u.path, &st) == 0 else { return }
        let type = st.st_mode & S_IFMT
        var desc = "mode \(st.st_mode) size \(st.st_size) mtime \(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec) ino \(st.st_ino)"
        if type == S_IFREG { desc += " sha \(sha(u))" }
        if type == S_IFLNK { desc += " -> \((try? fm.destinationOfSymbolicLink(atPath: u.path)) ?? "?")" }
        out[rel] = desc
        if type == S_IFDIR { for n in ((try? fm.contentsOfDirectory(atPath: u.path)) ?? []).sorted() { walk(u.appendingPathComponent(n), rel + "/" + n) } }
    }
    walk(root, "")
    return out
}
/// Physischer Ort des ersten Blocks (F_LOG2PHYS): gleich = APFS-Klon (Copy-on-Write), verschieden = echte Kopie.
func physical(_ url: URL) -> Int64? {
    let fd = open(url.path, O_RDONLY)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var l = log2phys()
    guard fcntl(fd, F_LOG2PHYS, &l) != -1 else { return nil }
    return l.l2p_devoffset
}

// MARK: Prüffeld aufbauen
let outside = work.appendingPathComponent("aussen")
let src = work.appendingPathComponent("quelle/Bubblehead Lab", isDirectory: true)
let dst = work.appendingPathComponent("ziel/Superbubble", isDirectory: true)
let small = ModelStore.WhisperModel.small, q5 = ModelStore.WhisperModel.largeV3TurboQ5
sparse(src.appendingPathComponent("models/\(small.fileName)"), size: small.expectedSize, head: random(1 << 20))
sparse(src.appendingPathComponent("models/\(q5.fileName)"), size: q5.expectedSize, head: random(1 << 20))
write(src.appendingPathComponent("models/\(ModelStore.WhisperModel.largeV3.fileName)"), random(100))                 // unvollständig
write(src.appendingPathComponent("models/\(ModelStore.WhisperModel.largeV3Turbo.fileName).part"), random(5000))        // .part
write(outside.appendingPathComponent("echtes-turbo.bin"), random(4096))
try! fm.createSymbolicLink(at: src.appendingPathComponent("models/\(ModelStore.WhisperModel.largeV3Turbo.fileName)"),
                           withDestinationURL: outside.appendingPathComponent("echtes-turbo.bin"))                       // Symlink
write(src.appendingPathComponent("models/fremd.bin"), random(64))
write(src.appendingPathComponent("history.json"), Data("[{\"probe\":1}]".utf8))
write(src.appendingPathComponent("recordings/a.wav"), random(8 << 20))     // echte Daten: Klon-Nachweis
write(src.appendingPathComponent("recordings/b.wav"), random(2000))
write(outside.appendingPathComponent("fremd.wav"), random(500))
try! fm.createSymbolicLink(at: src.appendingPathComponent("recordings/c.wav"), withDestinationURL: outside.appendingPathComponent("fremd.wav"))
write(src.appendingPathComponent("recordings/notiz.txt"), Data("x".utf8))
write(src.appendingPathComponent("dictionary.json"), Data("{\"prompt\":\"Probe\",\"replacements\":[]}".utf8))
write(src.appendingPathComponent("diagnose-letzte.json"), Data("{}".utf8))  // fremd für die Migration

// Reine Speicher-Defaults (Sources/MemoryDefaults.swift): nichts landet in ~/Library/Preferences.
let srcDefaults = MemoryDefaults(), dstDefaults = MemoryDefaults()
srcDefaults.set(61, forKey: "hotkeyCode")
srcDefaults.set("small", forKey: "selectedModel")
srcDefaults.set(4, forKey: "colorId")
srcDefaults.set("oben-links", forKey: PositionSetting.key)
srcDefaults.set("UUID-PROBE", forKey: DisplaySetting.key)
srcDefaults.set(false, forKey: ShoutUppercaseSetting.key)
srcDefaults.set(true, forKey: RestoreClipboardSetting.key)
srcDefaults.set(true, forKey: "launchAtLogin")       // gibt es als Einstellung nicht – darf trotzdem nie wandern
srcDefaults.set(true, forKey: "autostart")
dstDefaults.set(1, forKey: "colorId")                // im Ziel schon gesetzt -> bleibt
let srcDomainBefore = srcDefaults.contents as NSDictionary
let before = snapshot(work.appendingPathComponent("quelle"))
let outsideBefore = snapshot(outside)

// MARK: Lauf 1
let mig = SuperbubbleMigration(sourceSupportDir: src, targetSupportDir: dst, sourceDefaults: srcDefaults, targetDefaults: dstDefaults)
let t0 = Date()
let r1 = mig.runIfNeeded()
let secs = Date().timeIntervalSince(t0)
check("Lauf 1 ohne Fehler, Marker gesetzt", r1.errors.isEmpty && r1.markerSet && dstDefaults.bool(forKey: SuperbubbleMigration.markerKey), r1.errors.joined(separator: "; "))
check("Modelle: genau die 2 vollständigen regulären Dateien übernommen", Set(r1.copiedModels) == [small.fileName, q5.fileName], r1.copiedModels.joined(separator: ", "))
check("Modelle byte-identisch (SHA-256 über die volle Größe)",
      sha(src.appendingPathComponent("models/\(small.fileName)")) == sha(dst.appendingPathComponent("models/\(small.fileName)"))
      && sha(src.appendingPathComponent("models/\(q5.fileName)")) == sha(dst.appendingPathComponent("models/\(q5.fileName)")))
let ls = try! fm.contentsOfDirectory(atPath: dst.appendingPathComponent("models").path).sorted()
check("Ignoriert: Symlink, unvollständige Datei, .part, fremde Datei; keine Zwischendateien übrig",
      ls == [q5.fileName, small.fileName].sorted(), ls.joined(separator: ", "))
let pa = physical(src.appendingPathComponent("recordings/a.wav")), pb = physical(dst.appendingPathComponent("recordings/a.wav"))
check("APFS-Klon: Kopie teilt die physischen Blöcke der Quelle (F_LOG2PHYS gleich)", pa != nil && pa == pb, "Quelle \(pa ?? -1), Ziel \(pb ?? -1)")
check("Schnell (Klone statt Vollkopie von > 1 GB Sollgröße)", secs < 5, String(format: "%.2f s", secs))
check("History, Wörterbuch und 2 reguläre .wav übernommen (Symlink-wav und .txt nicht)",
      r1.copiedHistory && r1.copiedDictionary && r1.copiedRecordings == 2
      && (try! fm.contentsOfDirectory(atPath: dst.appendingPathComponent("recordings").path).sorted()) == ["a.wav", "b.wav"])
check("Fremde Dateien (Diagnose) nicht übernommen", !fm.fileExists(atPath: dst.appendingPathComponent("diagnose-letzte.json").path))
check("Einstellungen: fehlende Schlüssel übernommen, vorhandenes colorId bleibt",
      dstDefaults.integer(forKey: "hotkeyCode") == 61 && dstDefaults.string(forKey: "selectedModel") == "small"
      && dstDefaults.integer(forKey: "colorId") == 1 && dstDefaults.string(forKey: PositionSetting.key) == "oben-links"
      && dstDefaults.string(forKey: DisplaySetting.key) == "UUID-PROBE" && dstDefaults.object(forKey: ShoutUppercaseSetting.key) as? Bool == false
      && dstDefaults.object(forKey: RestoreClipboardSetting.key) as? Bool == true, r1.copiedSettings.joined(separator: ", "))
check("Autostart nie übernommen", dstDefaults.object(forKey: "launchAtLogin") == nil && dstDefaults.object(forKey: "autostart") == nil
      && !r1.copiedSettings.contains { $0.lowercased().contains("launch") || $0.lowercased().contains("auto") })
check("Quelle byte-identisch unverändert (Typ, Rechte, Größe, mtime, Inode, Inhalt, Link-Ziele)", snapshot(work.appendingPathComponent("quelle")) == before)
check("Link-Ziele außerhalb unverändert", snapshot(outside) == outsideBefore)
check("Quell-Defaults unverändert", (srcDefaults.contents as NSDictionary) == srcDomainBefore)

// MARK: Lauf 2 (Marker gesetzt) und Lauf 3 (Marker entfernt): nie überschreiben
write(dst.appendingPathComponent("history.json"), Data("[\"geaendert\"]".utf8))
dstDefaults.set(5, forKey: "colorId"); dstDefaults.set(54, forKey: "hotkeyCode")
let dstAfterEdit = snapshot(dst)
let r2 = mig.runIfNeeded()
check("Lauf 2: Marker erkannt, nichts getan", r2.alreadyDone && snapshot(dst) == dstAfterEdit)
dstDefaults.removeObject(forKey: SuperbubbleMigration.markerKey)
let r3 = mig.runIfNeeded()
check("Lauf 3 (ohne Marker): geänderte Zieldaten und -werte bleiben, nichts neu kopiert",
      snapshot(dst) == dstAfterEdit && r3.copiedModels.isEmpty && !r3.copiedHistory && r3.copiedRecordings == 0 && r3.copiedSettings.isEmpty
      && dstDefaults.integer(forKey: "colorId") == 5 && dstDefaults.integer(forKey: "hotkeyCode") == 54)
check("Quelle auch nach 3 Läufen unverändert", snapshot(work.appendingPathComponent("quelle")) == before)

// MARK: Symlink-Fälle
let linkSrcParent = work.appendingPathComponent("linkquelle"); try! fm.createDirectory(at: linkSrcParent, withIntermediateDirectories: true)
let linkSrc = linkSrcParent.appendingPathComponent("Bubblehead Lab")
try! fm.createSymbolicLink(at: linkSrc, withDestinationURL: src)
let d4 = MemoryDefaults()
let r4 = SuperbubbleMigration(sourceSupportDir: linkSrc, targetSupportDir: work.appendingPathComponent("ziel4/Superbubble"), sourceDefaults: nil, targetDefaults: d4).runIfNeeded()
check("Quellordner als Symlink: keine Datei übernommen", r4.copiedModels.isEmpty && !r4.copiedHistory && !fm.fileExists(atPath: work.appendingPathComponent("ziel4/Superbubble/history.json").path))
let src5 = work.appendingPathComponent("quelle5/Bubblehead Lab")
try! fm.createDirectory(at: src5, withIntermediateDirectories: true)
try! fm.createSymbolicLink(at: src5.appendingPathComponent("models"), withDestinationURL: src.appendingPathComponent("models"))
try! fm.createSymbolicLink(at: src5.appendingPathComponent("history.json"), withDestinationURL: src.appendingPathComponent("history.json"))
let d5 = MemoryDefaults()
let r5 = SuperbubbleMigration(sourceSupportDir: src5, targetSupportDir: work.appendingPathComponent("ziel5/Superbubble"), sourceDefaults: nil, targetDefaults: d5).runIfNeeded()
check("models/ als Symlink und history.json als Symlink: nicht übernommen", r5.copiedModels.isEmpty && !r5.copiedHistory
      && r5.skipped.contains("models/: kein echtes Verzeichnis") && r5.skipped.contains("history.json: keine reguläre Datei"), r5.skipped.joined(separator: "; "))
let d6 = MemoryDefaults()
let r6 = SuperbubbleMigration(sourceSupportDir: work.appendingPathComponent("gibt-es-nicht"), targetSupportDir: work.appendingPathComponent("ziel6/Superbubble"),
                              sourceDefaults: nil, targetDefaults: d6).runIfNeeded()
check("Keine Quelle: nichts angelegt, Marker gesetzt (einmalig)", r6.sourceMissing && r6.markerSet && !fm.fileExists(atPath: work.appendingPathComponent("ziel6").path))

// MARK: Review-Fund 5a: echter Lesefehler ist kein „fehlt“
let src7 = work.appendingPathComponent("quelle7/Bubblehead Lab")
write(src7.appendingPathComponent("history.json"), Data("[]".utf8))
write(src7.appendingPathComponent("recordings/x.wav"), random(1000))
let rec7 = src7.appendingPathComponent("recordings")
chmod(rec7.path, 0o000)   // unlesbar
let d7 = MemoryDefaults()
let r7 = SuperbubbleMigration(sourceSupportDir: src7, targetSupportDir: work.appendingPathComponent("ziel7/Superbubble"), sourceDefaults: nil, targetDefaults: d7).runIfNeeded()
chmod(rec7.path, 0o700)   // Aufräumen: wieder lesbar
check("Unlesbares recordings/ (chmod 000): Fehler gemeldet, Marker NICHT gesetzt (nächster Start holt nach)",
      !r7.errors.isEmpty && r7.errors.contains { $0.hasPrefix("recordings/") } && !r7.markerSet && !d7.bool(forKey: SuperbubbleMigration.markerKey),
      r7.errors.joined(separator: "; "))
let r7b = SuperbubbleMigration(sourceSupportDir: src7, targetSupportDir: work.appendingPathComponent("ziel7/Superbubble"), sourceDefaults: nil, targetDefaults: d7).runIfNeeded()
check("Nach Behebung: zweiter Start holt die Aufnahme nach und setzt dann den Marker",
      r7b.errors.isEmpty && r7b.copiedRecordings == 1 && r7b.markerSet && !r7b.copiedHistory)
let src8 = work.appendingPathComponent("quelle8/Bubblehead Lab")
write(src8.appendingPathComponent("history.json"), Data("[]".utf8))
let probeParent = work.appendingPathComponent("quelle8/gesperrt")
try! fm.createDirectory(at: probeParent, withIntermediateDirectories: true)
chmod(probeParent.path, 0o000)
let p8 = SuperbubbleMigration.probe(probeParent.appendingPathComponent("datei"))
chmod(probeParent.path, 0o700)
check("lstat-Unterscheidung: ENOENT = fehlt, EACCES = Fehler",
      SuperbubbleMigration.probe(work.appendingPathComponent("gibt-es-wirklich-nicht")) == .missing && p8 == .error(EACCES), "\(p8)")

// MARK: Review-Fund 5b: atomares, überschreibungsfreies Veröffentlichen (RENAME_EXCL), auch ohne Vorab-Prüfung
let src9 = work.appendingPathComponent("quelle9/Bubblehead Lab")
write(src9.appendingPathComponent("history.json"), Data("[\"quelle\"]".utf8))
write(src9.appendingPathComponent("dictionary.json"), Data("{\"prompt\":\"q\",\"replacements\":[]}".utf8))
let dst9 = work.appendingPathComponent("ziel9/Superbubble")
var m9 = SuperbubbleMigration(sourceSupportDir: src9, targetSupportDir: dst9, sourceDefaults: nil, targetDefaults: MemoryDefaults())
let konkurrent = Data("[\"konkurrierend-entstanden\"]".utf8)
m9.beforePublish = { target in
    // Ziel entsteht genau zwischen Vorab-Prüfung und Veröffentlichen (nur für history.json)
    if target.lastPathComponent == "history.json" { try? konkurrent.write(to: target) }
}
let r9 = m9.runIfNeeded()
let leftovers = ((try? fm.contentsOfDirectory(atPath: dst9.path)) ?? []).filter { $0.contains(SuperbubbleMigration.tempSuffix) }
check("Ziel entsteht konkurrierend: RENAME_EXCL überschreibt nie, Zwischendatei entfernt, kein Fehler, anderes normal kopiert",
      (try? Data(contentsOf: dst9.appendingPathComponent("history.json"))) == konkurrent && leftovers.isEmpty && !r9.copiedHistory
      && r9.copiedDictionary && r9.errors.isEmpty && r9.skipped.contains("history.json: im Ziel vorhanden (nicht überschrieben)"),
      "Reste \(leftovers), übersprungen \(r9.skipped)")

// MARK: Produktiv-Weiche und Quelltext
func code(_ f: String) -> String {
    ((try? String(contentsOfFile: srcCode + "/" + f, encoding: .utf8)) ?? "").split(separator: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("///") }.joined(separator: "\n")
}
let mainCode = code("main.swift"), migCode = code("SuperbubbleMigration.swift"), launch = code("GrafikTest.swift")
let gate = mainCode.range(of: "if !options.isTestRun && LabIdentity.supportDirOverride == nil {\n    SuperbubbleMigration.production().runIfNeeded()\n}")
let override = mainCode.range(of: "LabIdentity.supportDirOverride = options.dataDir")
let delegate = mainCode.range(of: "AppDelegate(options: options)")
check("main.swift: Migration nur ohne Testlauf und ohne --daten, nach dem Setzen von --daten und VOR AppDelegate/Stores",
      gate != nil && override != nil && delegate != nil && override!.upperBound <= gate!.lowerBound && gate!.upperBound <= delegate!.lowerBound
      && mainCode.components(separatedBy: "SuperbubbleMigration").count == 2)
check("isTestRun umfasst alle Testarten (Grafik-, Fenster-, Diktat-, Modelltest, --nur-ziel)",
      ["grafikTest: grafikTest", "dictationTest: isDictationTest", "windowTest: windowTest", "modelTest: modelTestCancelAfter != nil", "onlyTarget: testOnlyTargetBundleID != nil", "dataDir: dataDir != nil"].allSatisfy { launch.contains($0) })
for (argv, label) in [(["x", "--fenstertest"], "--fenstertest"), (["x", "--grafiktest"], "--grafiktest"), (["x", "--transkribiere", "a.wav"], "--transkribiere"),
                      (["x", "--modelltest", "1"], "--modelltest"), (["x", "--nur-ziel", "com.example"], "--nur-ziel"), (["x", "--testaufnahme", "2"], "--testaufnahme"),
                      (["x", "--daten", "/tmp/x"], "--daten allein")] {
    check("Testlauf \(label) gilt als isTestRun (Migration aus)", LaunchOptions.parse(argv).isTestRun)
}
check("Veröffentlichen nur per renamex_np(…, RENAME_EXCL), kein ersetzendes rename(", migCode.contains("renamex_np(tmp.path, target.path, UInt32(RENAME_EXCL))")
      && !migCode.contains(" rename(tmp") && !migCode.contains("= rename("))
check("Migration schreibt nie in die Quelle (kein set/remove auf Quell-Defaults, kein Verschieben/Löschen der Quelle)",
      !migCode.contains("source.set") && !migCode.contains("sourceDefaults?.set") && !migCode.contains("sourceDefaults?.remove")
      && !migCode.contains(".moveItem(") && migCode.components(separatedBy: "removeItem(at: tmp)").count - 1 == migCode.components(separatedBy: "removeItem(").count - 1 && !migCode.contains("removeItem(at: from") && !migCode.contains("removeItem(at: src"))
check("Migration fasst Autostart/SMAppService nicht an", !migCode.contains("LaunchAtLogin") && !migCode.contains("SMAppService"))
check("Echte Quelle ist der Lab-Ordner, Ziel der Superbubble-Ordner (Namen als Konstanten, keine Benutzerpfade)",
      LabIdentity.legacyLabSupportDir.lastPathComponent == "Bubblehead Lab" && LabIdentity.realSupportDir.lastPathComponent == "Superbubble"
      && SuperbubbleMigration.sourceDefaultsDomain == "com.m01n.bubblehead.lab" && !migCode.contains("/Users/"))

print(fails == 0 ? "Migration: alle \(total) Prüfungen bestanden" : "Migration: \(fails) von \(total) Prüfungen NICHT bestanden")
exit(fails == 0 ? 0 : 1)
