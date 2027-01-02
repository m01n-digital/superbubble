import Foundation

// Prüft ModelStore.verifyAndInstall (unveränderter App-Code) mit kleinen eigenen Dateien in einem eigenen Testordner.
// Aufruf: modelcheck <leerer-testordner>
let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fm = FileManager.default
try? fm.removeItem(at: dir)
try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
func write(_ name: String, _ text: String) -> URL { let u = dir.appendingPathComponent(name); try! text.data(using: .utf8)!.write(to: u); return u }
func read(_ u: URL) -> String? { (try? Data(contentsOf: u)).flatMap { String(data: $0, encoding: .utf8) } }
func inode(_ u: URL) -> UInt64 { ((try? fm.attributesOfItem(atPath: u.path)[.systemFileNumber]) as? NSNumber)?.uint64Value ?? 0 }

let newContent = "NEUES-MODELL-" + String(repeating: "x", count: 5000)
let sha = ModelStore.sha256(of: write("referenz.bin", newContent))!
let size = Int64(newContent.utf8.count)

// 1. Erstinstallation ohne vorhandenes Ziel
var target = dir.appendingPathComponent("fall1-modell.bin"), part = write("fall1-modell.bin.part", newContent)
var r = ModelStore.verifyAndInstall(part: part, target: target, expectedSize: size, expectedSHA256: sha)
check("1 Erstinstallation: bereit, Ziel vorhanden, Teil-Datei weg", r == .ready && read(target) == newContent && !fm.fileExists(atPath: part.path))

// 2. Vorhandenes Modell wird durch geprüfte Teil-Datei ersetzt; eine zweite Verknüpfung auf die ALTE Datei bleibt unverändert
target = write("fall2-modell.bin", "ALTES-MODELL")
let otherLink = dir.appendingPathComponent("fall2-fremde-verknuepfung.bin")
try! fm.linkItem(at: target, to: otherLink)   // steht für eine fremde Datei, die denselben Inhalt teilt
let oldInode = inode(target)
part = write("fall2-modell.bin.part", newContent)
let partInode = inode(part)
r = ModelStore.verifyAndInstall(part: part, target: target, expectedSize: size, expectedSHA256: sha)
check("2 Ersatz: bereit, Ziel hat neuen Inhalt", r == .ready && read(target) == newContent)
check("2 Ersatz: Ziel IST die Teil-Datei (Umbenennen, kein Kopieren)", inode(target) == partInode && inode(target) != oldInode, "inode alt \(oldInode), neu \(inode(target))")
check("2 Ersatz: Teil-Datei weg", !fm.fileExists(atPath: part.path))
check("2 Ersatz: andere Verknüpfung auf die alte Datei unverändert", read(otherLink) == "ALTES-MODELL" && inode(otherLink) == oldInode)

// 3. Falsche Prüfsumme: vorhandenes Modell bleibt unangetastet, Teil-Datei wird verworfen
target = write("fall3-modell.bin", "ALTES-MODELL")
let before3 = inode(target)
part = write("fall3-modell.bin.part", String(newContent.reversed()))
r = ModelStore.verifyAndInstall(part: part, target: target, expectedSize: size, expectedSHA256: sha)
var isFailed = false; if case .failed = r { isFailed = true }
check("3 Prüfsumme falsch: Fehler gemeldet", isFailed, r.label)
check("3 Prüfsumme falsch: altes Modell unverändert, Teil-Datei weg", read(target) == "ALTES-MODELL" && inode(target) == before3 && !fm.fileExists(atPath: part.path))

// 4. Falsche Größe: wie 3
target = write("fall4-modell.bin", "ALTES-MODELL")
part = write("fall4-modell.bin.part", "zu kurz")
r = ModelStore.verifyAndInstall(part: part, target: target, expectedSize: size, expectedSHA256: sha)
isFailed = false; if case .failed = r { isFailed = true }
check("4 Größe falsch: Fehler, altes Modell unverändert, Teil-Datei weg", isFailed && read(target) == "ALTES-MODELL" && !fm.fileExists(atPath: part.path), r.label)

// 5. Umbenennen scheitert (Ziel ist ein nicht leerer Ordner): Fehler, nichts wird gelöscht außer der Teil-Datei
target = dir.appendingPathComponent("fall5-ziel-ist-ordner")
try! fm.createDirectory(at: target, withIntermediateDirectories: true)
_ = try! "bleibt".data(using: .utf8)!.write(to: target.appendingPathComponent("inhalt.txt"))
part = write("fall5.part", newContent)
r = ModelStore.verifyAndInstall(part: part, target: target, expectedSize: size, expectedSHA256: sha)
isFailed = false; if case .failed = r { isFailed = true }
check("5 Umbenennen scheitert: Fehler gemeldet, Ziel unverändert", isFailed && fm.fileExists(atPath: target.appendingPathComponent("inhalt.txt").path), r.label)

print(failures == 0 ? "Modelltausch: alle Prüfungen bestanden" : "Modelltausch: \(failures) Fehler")

// MARK: Paket A: 4 Modelle, RAM-Empfehlung, Erstwahl, Löschen (eigener Testordner, eigene Defaults-Domain, Platzhalter-Dateien
// mit exakter Modellgröße als „sparse“ Dateien – es wird nichts geladen und nichts im echten Lab-Ordner berührt)
typealias M = ModelStore.WhisperModel
let GiB: UInt64 = 1 << 30
// 1. Katalog
let pin = "5359861c739e955e79d9a303bcbc70fb988958b1"
let want: [(M, String, Int64, String, Int64)] = [
    (.small, "ggml-small.bin", 487_601_967, "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b", 700_000_000),
    (.largeV3TurboQ5, "ggml-large-v3-turbo-q5_0.bin", 574_041_195, "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2", 850_000_000),
    (.largeV3Turbo, "ggml-large-v3-turbo.bin", 1_624_555_275, "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69", 2_000_000_000),
    (.largeV3, "ggml-large-v3.bin", 3_095_033_483, "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2", 3_500_000_000),
    (.cohere, "cohere-transcribe-2.0-Q8_0.gguf", 2_352_361_856, "5541edf296d1c2eac72aa299d653ad750dc1161c8986e1a3df560c3f1507d9ca", 2_800_000_000)]
check("Katalog: vier Whisper-Modelle und Cohere", M.allCases == want.map { $0.0 })
for (m, file, size, sha, free) in want {
    check("Katalog \(m.rawValue): Datei, Größe, SHA-256, freier Speicher, gepinnter Commit",
          m.fileName == file && m.expectedSize == size && m.expectedSHA256 == sha && m.requiredFreeBytes == free && free > size
          && m.downloadURL.absoluteString == (m == .cohere ? "https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/resolve/c5ee570b152bafdede71a08da15a10526d889209/\(file)" : "https://huggingface.co/ggerganov/whisper.cpp/resolve/\(pin)/\(file)"),
          "\(m.sizeLabel), \(m.downloadURL.absoluteString)")
}
check("Gespeicherte Rohwerte der bisherigen Modelle unverändert", M(rawValue: "largeV3Turbo") == .largeV3Turbo && M(rawValue: "largeV3") == .largeV3)
// 2. RAM-Empfehlung
let rec: [(UInt64, M)] = [(8 * GiB, .largeV3TurboQ5), (12 * GiB - 1, .largeV3TurboQ5), (12 * GiB, .largeV3Turbo), (16 * GiB, .largeV3Turbo),
                          (18 * GiB, .largeV3Turbo), (24 * GiB - 1, .largeV3Turbo), (24 * GiB, .largeV3), (32 * GiB, .largeV3), (64 * GiB, .largeV3)]
for (mem, m) in rec {
    let got = ModelStore.recommendedModel(physicalMemoryBytes: mem)
    let marked = M.allCases.filter { $0.menuLabel(recommendedFor: mem).hasSuffix("(Empfohlen)") }
    let memLabel = mem % GiB == 0 ? "\(mem / GiB) GiB" : "\(mem / GiB + 1) GiB − 1 Byte"
    check("RAM \(memLabel) -> \(m.rawValue), genau ein „(Empfohlen)“",
          got == m && marked == [m] && m.isRecommended(forMemoryBytes: mem), marked.map { $0.menuLabel(recommendedFor: mem) }.joined(separator: " | "))
}
check("Metadaten: Kurzbeschreibung und RAM-Hinweis je Modell vorhanden", M.allCases.allSatisfy { !$0.shortDescription.isEmpty && $0.ramHint.contains("RAM") })
// 3. Erstwahl (rein)
check("Erstwahl 1: ausdrücklich gewählt gewinnt", ModelStore.initialSelection(explicit: .small, stored: "largeV3", installed: [.largeV3], physicalMemoryBytes: 64 * GiB) == .small)
check("Erstwahl 2: gespeicherter Wert vor Installiertem", ModelStore.initialSelection(explicit: nil, stored: "largeV3Turbo", installed: [.largeV3], physicalMemoryBytes: 64 * GiB) == .largeV3Turbo)
check("Erstwahl 3: ohne Speicherung bestes installiertes (v3 > Turbo > Q5 > Small)",
      ModelStore.initialSelection(explicit: nil, stored: nil, installed: [.small, .largeV3TurboQ5], physicalMemoryBytes: 64 * GiB) == .largeV3TurboQ5
      && ModelStore.initialSelection(explicit: nil, stored: nil, installed: [.largeV3Turbo, .largeV3], physicalMemoryBytes: 8 * GiB) == .largeV3
      && ModelStore.initialSelection(explicit: nil, stored: "quatsch", installed: [.small], physicalMemoryBytes: 64 * GiB) == .small)
check("Erstwahl 4: nichts installiert -> RAM-Empfehlung (8/16/24 GB)",
      ModelStore.initialSelection(explicit: nil, stored: nil, installed: [], physicalMemoryBytes: 8 * GiB) == .largeV3TurboQ5
      && ModelStore.initialSelection(explicit: nil, stored: nil, installed: [], physicalMemoryBytes: 16 * GiB) == .largeV3Turbo
      && ModelStore.initialSelection(explicit: nil, stored: nil, installed: [], physicalMemoryBytes: 24 * GiB) == .largeV3)
// 4. Echte Instanz: Erstwahl über Dateien und Defaults
let support = dir.appendingPathComponent("lab-support", isDirectory: true)
let models = support.appendingPathComponent("models", isDirectory: true)
try! fm.createDirectory(at: models, withIntermediateDirectories: true)
func place(_ m: M, size: Int64? = nil) { let u = models.appendingPathComponent(m.fileName); fm.createFile(atPath: u.path, contents: nil)
    let h = try! FileHandle(forWritingTo: u); try! h.truncate(atOffset: UInt64(size ?? m.expectedSize)); try! h.close() }
let defaults = MemoryDefaults()   // rein im Speicher: keine Prüf-Plist in ~/Library/Preferences
var store = ModelStore(labSupportDir: support, devOverridePath: nil, defaults: defaults, physicalMemoryBytes: 16 * GiB)
check("Instanz ohne Dateien/Speicherung (16 GB): Empfehlung Turbo, fehlt", store.selectedModel == .largeV3Turbo && store.state == .missing)
place(.largeV3TurboQ5); place(.largeV3)
store = ModelStore(labSupportDir: support, devOverridePath: nil, defaults: defaults, physicalMemoryBytes: 8 * GiB)
check("Bestehender Nutzer ohne gespeicherte Wahl (v3 + Q5 geladen, 8 GB): bestes geladenes = Large v3, bereit", store.selectedModel == .largeV3 && store.state == .ready)
defaults.set("largeV3TurboQ5", forKey: "selectedModel")
store = ModelStore(labSupportDir: support, devOverridePath: nil, defaults: defaults, physicalMemoryBytes: 64 * GiB)
check("Gespeicherte Wahl (Q5) gewinnt vor Installiertem und Empfehlung", store.selectedModel == .largeV3TurboQ5 && store.state == .ready)
// 5. Löschen
let outside = dir.appendingPathComponent("fremd.bin")
try! "FREMD".data(using: .utf8)!.write(to: outside)
func throwsErr(_ f: () throws -> Void) -> ModelStore.DeleteError? { do { try f(); return nil } catch let e as ModelStore.DeleteError { return e } catch { return .failed("\(error)") } }
let exists = { (m: M) in fm.fileExists(atPath: models.appendingPathComponent(m.fileName).path) }
var willDelete: [String] = []
store.onWillDeleteSelectedModel = { willDelete.append(exists(store.selectedModel) ? "vorher-da" : "schon-weg") }
var blockReason: String? = "Ein Diktat läuft"
store.deletionBlockedReason = { blockReason }
let eBusy = throwsErr { try store.deleteModel(.largeV3) }
check("Löschen während Diktat gesperrt: Fehler, Datei bleibt", eBusy == .busy("Ein Diktat läuft") && exists(.largeV3) && !store.canDelete(.largeV3))
blockReason = nil
check("Löschen nicht geladener Modelle: Fehler „nicht geladen“", throwsErr { try store.deleteModel(.small) } == .notInstalled)
let eOther = throwsErr { try store.deleteModel(.largeV3) }
check("Nicht gewähltes Modell löschen: Datei weg, Wahl bleibt, Engine nicht angefasst", eOther == nil && !exists(.largeV3) && store.selectedModel == .largeV3TurboQ5
      && store.state == .ready && willDelete.isEmpty)
place(.largeV3Turbo)
fm.createFile(atPath: models.appendingPathComponent(M.largeV3TurboQ5.fileName + ".part").path, contents: Data([1, 2, 3]))
let eSel = throwsErr { try store.deleteModel(.largeV3TurboQ5) }
check("Gewähltes Modell löschen: vorher Engine beenden, Datei + .part weg, Umschalten auf anderes geladenes (Turbo), gemerkt",
      eSel == nil && willDelete == ["vorher-da"] && !exists(.largeV3TurboQ5) && !fm.fileExists(atPath: models.appendingPathComponent(M.largeV3TurboQ5.fileName + ".part").path)
      && store.selectedModel == .largeV3Turbo && store.state == .ready && defaults.string(forKey: "selectedModel") == "largeV3Turbo", "Hooks \(willDelete)")
// Eintrag im Modell-Ordner ist ein Link auf eine fremde Datei: nur der Link verschwindet, die fremde Datei bleibt.
try! fm.createSymbolicLink(at: models.appendingPathComponent(M.small.fileName), withDestinationURL: outside)
let eLink = throwsErr { try store.deleteModel(.small) }
check("Link im Modell-Ordner auf fremde Datei: nur der Link entfernt, fremde Datei unverändert",
      eLink == nil && (try? fm.destinationOfSymbolicLink(atPath: models.appendingPathComponent(M.small.fileName).path)) == nil
      && (try? String(contentsOf: outside, encoding: .utf8)) == "FREMD")
let eLast = throwsErr { try store.deleteModel(.largeV3Turbo) }
check("Letztes Modell gelöscht: Zustand „fehlt“, Wahl bleibt (Download wird angeboten)", eLast == nil && willDelete.count == 2 && store.state == .missing
      && store.selectedModel == .largeV3Turbo && store.usablePath == nil)
// Pfadgrenze (lstat verlangt vorhandene Einträge)
place(.largeV3)
fm.createFile(atPath: models.appendingPathComponent("ggml-small.bin.part").path, contents: Data([1]))
check("Pfadgrenze: nur direkte Modelldateien im Modell-Ordner",
      ModelStore.isSafeDeletionTarget(models.appendingPathComponent("ggml-large-v3.bin"), modelsDir: models, devOverridePath: nil)
      && ModelStore.isSafeDeletionTarget(models.appendingPathComponent("ggml-small.bin.part"), modelsDir: models, devOverridePath: nil)
      && !ModelStore.isSafeDeletionTarget(outside, modelsDir: models, devOverridePath: nil)
      && !ModelStore.isSafeDeletionTarget(models.appendingPathComponent("unter/ggml-large-v3.bin"), modelsDir: models, devOverridePath: nil)
      && !ModelStore.isSafeDeletionTarget(models.appendingPathComponent("../ggml-large-v3.bin"), modelsDir: models, devOverridePath: nil)
      && !ModelStore.isSafeDeletionTarget(models.appendingPathComponent("history.json"), modelsDir: models, devOverridePath: nil)
      && !ModelStore.isSafeDeletionTarget(models.appendingPathComponent("ggml-large-v3.bin"), modelsDir: models, devOverridePath: models.appendingPathComponent("ggml-large-v3.bin").path))
// Verlinkter Unterordner als „Modell-Ordner-Umweg“
let linkedDir = dir.appendingPathComponent("umweg")
try! fm.createSymbolicLink(at: linkedDir, withDestinationURL: support)
check("Pfadgrenze: Umweg über verlinkten Ordner außerhalb wird als anderer Ordner erkannt",
      !ModelStore.isSafeDeletionTarget(linkedDir.appendingPathComponent("ggml-large-v3.bin"), modelsDir: models, devOverridePath: nil))
// Test-Modellpfad (--modell): nie löschen
place(.largeV3)
let dev = ModelStore(labSupportDir: support, devOverridePath: models.appendingPathComponent(M.largeV3.fileName).path, defaults: defaults)
check("Test-Modellpfad (--modell): Löschen gesperrt, Datei bleibt", throwsErr { try dev.deleteModel(.largeV3) } == .devOverride && exists(.largeV3) && !dev.canDelete(.largeV3))
try? fm.removeItem(at: models.appendingPathComponent("ggml-small.bin.part"))

// Nachbesserung Mangel 1a: Modell-Ordner ist selbst ein Link in ein anderes Verzeichnis -> nichts freigeben, nichts löschen.
let realElsewhere = dir.appendingPathComponent("anderswo-modelle", isDirectory: true)
try! fm.createDirectory(at: realElsewhere, withIntermediateDirectories: true)
let q5Elsewhere = realElsewhere.appendingPathComponent(M.largeV3TurboQ5.fileName)
fm.createFile(atPath: q5Elsewhere.path, contents: nil)
do { let h = try! FileHandle(forWritingTo: q5Elsewhere); try! h.truncate(atOffset: UInt64(M.largeV3TurboQ5.expectedSize)); try! h.close() }
let supportLinked = dir.appendingPathComponent("lab-support-verlinkt", isDirectory: true)
try! fm.createDirectory(at: supportLinked, withIntermediateDirectories: true)
try! fm.createSymbolicLink(at: supportLinked.appendingPathComponent("models"), withDestinationURL: realElsewhere)
let linkedStore = ModelStore(labSupportDir: supportLinked, devOverridePath: nil, initialModel: .largeV3TurboQ5, defaults: defaults)
var linkedHook = 0
linkedStore.onWillDeleteSelectedModel = { linkedHook += 1 }
let eLinkedDir = throwsErr { try linkedStore.deleteModel(.largeV3TurboQ5) }
check("1a Verlinkter Modell-Ordner: isSafeDeletionTarget = false, canDelete = false, deleteModel verweigert, Datei im Ziel bleibt, Engine unberührt",
      linkedStore.isInstalled(.largeV3TurboQ5)
      && !ModelStore.isSafeDeletionTarget(linkedStore.modelsDir.appendingPathComponent(M.largeV3TurboQ5.fileName), modelsDir: linkedStore.modelsDir, devOverridePath: nil)
      && !linkedStore.canDelete(.largeV3TurboQ5) && eLinkedDir == .unsafePath && linkedHook == 0
      && ModelStore.fileSize(q5Elsewhere) == M.largeV3TurboQ5.expectedSize,
      "Fehler \(eLinkedDir.map { "\($0)" } ?? "keiner")")

// Nachbesserung Mangel 1b: echtes Unterverzeichnis mit Modellnamen -> nie entfernen (auch nicht als .part neben einer Datei).
let dirNamed = models.appendingPathComponent(M.small.fileName, isDirectory: true)
try! fm.createDirectory(at: dirNamed, withIntermediateDirectories: true)
try! "bleibt".data(using: .utf8)!.write(to: dirNamed.appendingPathComponent("inhalt.txt"))
let eDir = throwsErr { try store.deleteModel(.small) }
check("1b Verzeichnis „ggml-small.bin/“ mit Inhalt: isSafeDeletionTarget = false, canDelete = false, deleteModel verweigert, Verzeichnis samt Inhalt bleibt",
      !ModelStore.isSafeDeletionTarget(dirNamed, modelsDir: models, devOverridePath: nil) && !store.canDelete(.small) && eDir == .unsafePath
      && (try? String(contentsOf: dirNamed.appendingPathComponent("inhalt.txt"), encoding: .utf8)) == "bleibt",
      "Fehler \(eDir.map { "\($0)" } ?? "keiner")")
let partDir = models.appendingPathComponent(M.largeV3.fileName + ".part", isDirectory: true)
try! fm.createDirectory(at: partDir, withIntermediateDirectories: true)
try! "bleibt".data(using: .utf8)!.write(to: partDir.appendingPathComponent("inhalt.txt"))
let ePartDir = throwsErr { try store.deleteModel(.largeV3) }
check("1b „.part“ als Verzeichnis neben gültiger Modelldatei: ganz oder gar nicht – nichts gelöscht, weder Datei noch Verzeichnis",
      !store.canDelete(.largeV3) && ePartDir == .unsafePath && exists(.largeV3)
      && (try? String(contentsOf: partDir.appendingPathComponent("inhalt.txt"), encoding: .utf8)) == "bleibt")
try? fm.removeItem(at: partDir)
check("Gegenprobe: ohne das .part-Verzeichnis ist dieselbe Modelldatei wieder löschbar", store.canDelete(.largeV3))
try? fm.removeItem(at: support); try? fm.removeItem(at: linkedDir); try? fm.removeItem(at: supportLinked); try? fm.removeItem(at: realElsewhere)
// 6. „Laden“ auf einer anderen Karte (Review-Fund 2): B wird wirklich geladen; Rückfall auf A erst nach Abbruch/Fehler des
//    GESTARTETEN Downloads; SHA-256-Prüfung meldet echten Fortschritt. Quelle sind lokale file://-Dateien (kein Netz).
do {
    func spin(_ limit: Double, until done: () -> Bool) {
        let end = Date().addingTimeInterval(limit)
        while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
    let sw = dir.appendingPathComponent("wechsel", isDirectory: true)
    let swModels = sw.appendingPathComponent("models", isDirectory: true)
    try? fm.removeItem(at: sw)
    try! fm.createDirectory(at: swModels, withIntermediateDirectories: true)
    let a = M.largeV3Turbo
    let au = swModels.appendingPathComponent(a.fileName); fm.createFile(atPath: au.path, contents: nil)
    let ah = try! FileHandle(forWritingTo: au); try! ah.truncate(atOffset: UInt64(a.expectedSize)); try! ah.close()
    let d = MemoryDefaults()
    let st = ModelStore(labSupportDir: sw, devOverridePath: nil, initialModel: a, defaults: d)
    let tiny = sw.appendingPathComponent("quelle-zu-klein.bin")
    try! Data(repeating: 7, count: 4096).write(to: tiny)
    st.testOnlyDownloadURL = { _ in tiny }
    var selections: [M] = []
    st.onChange = { selections.append(st.selectedModel) }
    check("Ausgangslage: A (Turbo) aktiv", st.selectedModel == a && st.state == .ready)
    let started = st.downloadSwitching(to: .small)
    check("Laden auf Karte B (Small): B gewählt und SEIN Download läuft, kein sofortiger Rückfall auf A",
          started && st.selectedModel == .small && st.isDownloading && st.fallbackAfterDownload == a && !selections.contains(a)
          && d.string(forKey: "selectedModel") == "small", "Auswahlfolge \(selections.map(\.rawValue))")
    spin(20) { !st.isDownloading && st.state != .verifying && st.fallbackAfterDownload == nil }
    check("Download von B scheitert (Prüfung: zu klein) -> erst DANN zurück auf A, bereit, Hinweis",
          st.selectedModel == a && st.state == .ready && (st.lastDownloadProblem ?? "").contains("fehlgeschlagen")
          && d.string(forKey: "selectedModel") == a.rawValue, st.lastDownloadProblem ?? "kein Hinweis")
    let started2 = st.downloadSwitching(to: .largeV3)
    st.cancelDownload()
    spin(20) { !st.isDownloading && st.state != .verifying && st.fallbackAfterDownload == nil }
    check("Abbruch des gestarteten Downloads von B -> zurück auf A, bereit, Hinweis",
          started2 && st.selectedModel == a && st.state == .ready && st.lastDownloadProblem != nil, st.lastDownloadProblem ?? "kein Hinweis")
    // Prüfsummen-Fortschritt: Quelle in Sollgröße (sparse), aber falscher Inhalt -> Prüfung läuft ganz durch, dann Rückfall.
    let full = sw.appendingPathComponent("quelle-sollgroesse.bin")
    fm.createFile(atPath: full.path, contents: nil)
    let fh = try! FileHandle(forWritingTo: full); try! fh.truncate(atOffset: UInt64(M.small.expectedSize)); try! fh.close()
    st.testOnlyDownloadURL = { _ in full }
    var progress: [(Int64, Int64)] = []
    st.onChange = { if st.state == .verifying, let p = st.verifyProgress { progress.append(p) } }
    st.downloadSwitching(to: .small)
    spin(120) { !st.isDownloading && st.state != .verifying && st.fallbackAfterDownload == nil }
    let steps = Set(progress.map(\.0)).count
    check("SHA-256-Prüfung meldet echten Byte-Fortschritt (Stufen bis 100 %, Gesamtgröße = Modellgröße)",
          steps >= 10 && progress.last.map { $0.0 == $0.1 && $0.1 == M.small.expectedSize } == true, "\(steps) Stufen")
    check("Falsche Prüfsumme -> zurück auf A, Hinweis nennt die Prüfsumme, keine Teil-/Fremddatei für B übrig",
          st.selectedModel == a && st.state == .ready && (st.lastDownloadProblem ?? "").contains("Prüfsumme")
          && !fm.fileExists(atPath: swModels.appendingPathComponent(M.small.fileName).path)
          && !fm.fileExists(atPath: swModels.appendingPathComponent(M.small.fileName + ".part").path), st.lastDownloadProblem ?? "")
    // Ohne vorher aktives Modell gibt es keinen Rückfall (B bleibt gewählt, zeigt den Fehler).
    let empty = dir.appendingPathComponent("wechsel-leer", isDirectory: true); try? fm.removeItem(at: empty)
    let st2 = ModelStore(labSupportDir: empty, devOverridePath: nil, initialModel: a, defaults: MemoryDefaults())
    st2.testOnlyDownloadURL = { _ in tiny }
    st2.downloadSwitching(to: .small)
    spin(20) { !st2.isDownloading && st2.state != .verifying }
    if case .failed = st2.state { check("Ohne vorher aktives Modell: kein Rückfall, B bleibt mit Fehler gewählt", st2.selectedModel == .small && st2.fallbackAfterDownload == nil) }
    else { check("Ohne vorher aktives Modell: kein Rückfall, B bleibt mit Fehler gewählt", false, st2.state.label) }
    try? fm.removeItem(at: sw); try? fm.removeItem(at: empty)
}
print(failures == 0 ? "Modelle (Katalog, Empfehlung, Erstwahl, Löschen, Wechsel-Download): alle Prüfungen bestanden" : "Modelle: \(failures) Fehler")
exit(failures == 0 ? 0 : 1)
