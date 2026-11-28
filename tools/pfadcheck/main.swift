import Cocoa

// Aufruf: pfadcheck <prüfbereich>. Legt dort einen Ersatz-Schutzordner samt Symlinks an und prüft die produktive
// Funktion LabIdentity.isSeparateDataDir(_:protected:) gegen erwartete Ergebnisse.
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fm = FileManager.default
try? fm.removeItem(at: root)
let support = root.appendingPathComponent("Library/Application Support", isDirectory: true)
let protected = support.appendingPathComponent("Superbubble", isDirectory: true)
// Weitere geschützte Ordner (bisherige Lab-App, Original) – im Prüffeld nachgestellt.
let legacyLab = support.appendingPathComponent("Bubblehead Lab", isDirectory: true)
let original = support.appendingPathComponent("Bubblehead", isDirectory: true)
try! fm.createDirectory(at: legacyLab.appendingPathComponent("models"), withIntermediateDirectories: true)
try! fm.createDirectory(at: original, withIntermediateDirectories: true)
try! fm.createDirectory(at: protected.appendingPathComponent("vorhanden"), withIntermediateDirectories: true)
let other = root.appendingPathComponent("getrennt", isDirectory: true)
try! fm.createDirectory(at: other, withIntermediateDirectories: true)
let link = root.appendingPathComponent("link-auf-schutz")
try! fm.createSymbolicLink(at: link, withDestinationURL: protected)
let linkParent = root.appendingPathComponent("link-auf-eltern")
try! fm.createSymbolicLink(at: linkParent, withDestinationURL: support)
let linkSub = root.appendingPathComponent("link-auf-unterordner")
try! fm.createSymbolicLink(at: linkSub, withDestinationURL: protected.appendingPathComponent("vorhanden"))
let linkRel = other.appendingPathComponent("rel-link")
try! fm.createSymbolicLink(atPath: linkRel.path, withDestinationPath: "../Library/Application Support/Superbubble")

var failures = 0
func expect(_ label: String, _ path: String, separate: Bool) {
    let got = LabIdentity.isSeparateDataDir(URL(fileURLWithPath: path, isDirectory: true), protected: protected, alsoProtected: [legacyLab, original])
    let ok = got == separate
    if !ok { failures += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(label): \(separate ? "erlaubt" : "abgewiesen") erwartet, \(got ? "erlaubt" : "abgewiesen") – \(path.replacingOccurrences(of: root.path, with: "<feld>"))")
}
let P = protected.path, S = support.path, R = root.path
expect("Schutzordner selbst", P, separate: false)
expect("Schutzordner mit Schrägstrich", P + "/", separate: false)
expect("vorhandener Unterordner", P + "/vorhanden", separate: false)
expect("fehlender Unterordner", P + "/neu/tiefer", separate: false)
expect("Elternordner", S, separate: false)
expect("Wurzel", "/", separate: false)
expect("..-Umweg", S + "/../Application Support/Superbubble/neu", separate: false)
expect("Symlink auf Schutzordner", link.path, separate: false)
expect("Symlink + fehlender Unterordner", link.path + "/neu", separate: false)
expect("Symlink + fehlende tiefe Unterordner", link.path + "/neu/a/b", separate: false)
expect("Symlink auf Eltern + fehlender Pfad", linkParent.path + "/Superbubble/neu", separate: false)
expect("relativer Symlink + fehlender Unterordner", linkRel.path + "/neu", separate: false)
expect("Symlink auf Unterordner + .. + fehlendes Kind", linkSub.path + "/../neu", separate: false)
expect("Symlink auf Unterordner + .. + .. + fehlendes Kind (Elternordner)", linkSub.path + "/../../neu", separate: true)
expect("Symlink auf Unterordner + ..  auf Schutzordner selbst", linkSub.path + "/..", separate: false)
expect("relativer Symlink + .. = physischer Elternordner, Geschwister-Kind", other.path + "/rel-link/../neu", separate: true)
expect("relativer Symlink + .. + Schutzordner-Name + fehlendes Kind", other.path + "/rel-link/../Superbubble/neu", separate: false)
expect("Groß/klein: Schutzordner", P.uppercased(), separate: false)
expect("Groß/klein: Vorfahr + fehlender Unterordner", R + "/library/APPLICATION SUPPORT/superBUBBLE/neu", separate: false)
expect("Groß/klein: Symlink-Name + fehlender Unterordner", R + "/LINK-AUF-SCHUTZ/neu", separate: false)
expect("getrennter Ordner (vorhanden)", other.path, separate: true)
expect("getrennter Ordner (fehlend)", other.path + "/neu/belege", separate: true)
expect("Geschwister mit ähnlichem Namen", S + "/Superbubble 2/neu", separate: true)
expect("Ordner der bisherigen Lab-App (Bubblehead Lab)", legacyLab.path, separate: false)
expect("Unterordner der Lab-App (models)", legacyLab.path + "/models", separate: false)
expect("fehlender Unterordner der Lab-App", legacyLab.path + "/neu/belege", separate: false)
expect("Groß/klein: Lab-App", R + "/Library/Application Support/BUBBLEHEAD LAB/neu", separate: false)
expect("Ordner der Original-App (Bubblehead)", original.path + "/x", separate: false)
expect("Geschwister „Bubblehead Lab 2“", S + "/Bubblehead Lab 2/neu", separate: true)
expect("getrennter Prüfordner gegen Ersatz-Schutz (nur Gegenprobe, nichts angelegt)", "/tmp/superbubble-work/pfadcheck/x", separate: true)
// Produktive Standardwerte: echter Superbubble-, Lab- und Original-Ordner sind geschützt (nur Rechnung, nichts angelegt oder gelesen).
let realChecks = [LabIdentity.realSupportDir, LabIdentity.legacyLabSupportDir] + LabIdentity.otherProtectedDirs
let realOK = realChecks.allSatisfy { !LabIdentity.isSeparateDataDir($0.appendingPathComponent("neu")) } && LabIdentity.realSupportDir.lastPathComponent == "Superbubble"
if !realOK { failures += 1 }
print("[\(realOK ? "OK  " : "FEHL")] Standard: echter Superbubble-, Lab- und Original-Ordner (samt Unterordnern) abgewiesen")
// Review-Mangel 6 (B3): symbolische Links INNERHALB eines übergebenen --daten/--ausgabe-Ordners, die auf ein fremdes
// Verzeichnis außerhalb zeigen, werden abgewiesen; History, Wörterbuch, Modell-Platzhalter und PNG-Ausgabe fassen das
// Ziel außerhalb nie an.
func ok(_ label: String, _ cond: Bool, _ detail: String = "") {
    if !cond { failures += 1 }
    print("[\(cond ? "OK  " : "FEHL")] \(label)\(detail.isEmpty ? "" : " – \(detail)")")
}
let iso = root.appendingPathComponent("innere-links", isDirectory: true)
let fremd = iso.appendingPathComponent("fremd", isDirectory: true)      // „fremdes“ Verzeichnis außerhalb der Wurzeln
try! fm.createDirectory(at: fremd, withIntermediateDirectories: true)
let sentinel = fremd.appendingPathComponent("fremd.json")
let sentinelText = "{\"prompt\":\"FREMD\",\"replacements\":[]}"
try! sentinelText.write(to: sentinel, atomically: true, encoding: .utf8)
func fremdUnberuehrt() -> Bool {
    let names = (try? fm.contentsOfDirectory(atPath: fremd.path)) ?? []
    return names == ["fremd.json"] && (try? String(contentsOf: sentinel, encoding: .utf8)) == sentinelText
}
// 1. Startprüfung: Link in --daten bzw. --ausgabe -> Start abgewiesen; ohne Link erlaubt
let datenLink = iso.appendingPathComponent("daten-mit-link", isDirectory: true)
try! fm.createDirectory(at: datenLink, withIntermediateDirectories: true)
try! fm.createSymbolicLink(at: datenLink.appendingPathComponent("history.json"), withDestinationURL: sentinel)
try! fm.createSymbolicLink(at: datenLink.appendingPathComponent("dictionary.json"), withDestinationURL: sentinel)
let ausgabeLink = iso.appendingPathComponent("ausgabe-mit-link", isDirectory: true)
try! fm.createDirectory(at: ausgabeLink.appendingPathComponent("tief/tiefer"), withIntermediateDirectories: true)
try! fm.createSymbolicLink(at: ausgabeLink.appendingPathComponent("tief/tiefer/sub"), withDestinationURL: fremd)
let sauber = iso.appendingPathComponent("sauber", isDirectory: true)
try! fm.createDirectory(at: sauber, withIntermediateDirectories: true)
func startProblem(_ a: [String]) -> String? { LaunchOptions.parse(["x"] + a).isolationProblem(protected: protected, alsoProtected: [legacyLab, original]) }
let pDaten = startProblem(["--fenstertest", "--daten", datenLink.path])
let pAusgabe = startProblem(["--fenstertest", "--daten", sauber.path, "--ausgabe", ausgabeLink.path])
ok("Start: Link in --daten wird abgewiesen", pDaten?.contains("--daten enthält einen symbolischen Link") == true, pDaten ?? "nicht abgewiesen")
ok("Start: tief verschachtelter Ordner-Link in --ausgabe wird abgewiesen", pAusgabe?.contains("--ausgabe enthält einen symbolischen Link") == true, pAusgabe ?? "nicht abgewiesen")
ok("Start: sauberer Ordner ohne Links erlaubt", startProblem(["--fenstertest", "--daten", sauber.path, "--ausgabe", sauber.appendingPathComponent("png").path]) == nil)
// 2. Einzelzugriffe (zweite Schleuse, falls der Ordner nach dem Start verändert wird)
ok("isInsideWithoutLinks: Datei-Link, Ordner-Link (auch Zwischenkomponente), ..-Ausbruch abgewiesen; echter/fehlender Pfad erlaubt",
   !TestRunIsolation.isInsideWithoutLinks(datenLink.appendingPathComponent("history.json"), root: datenLink)
   && !TestRunIsolation.isInsideWithoutLinks(ausgabeLink.appendingPathComponent("tief/tiefer/sub/neu.png"), root: ausgabeLink)
   && !TestRunIsolation.isInsideWithoutLinks(sauber.appendingPathComponent("../fremd/x.json"), root: sauber)
   && !TestRunIsolation.isInsideWithoutLinks(fremd.appendingPathComponent("x.json"), root: sauber)
   && TestRunIsolation.isInsideWithoutLinks(sauber.appendingPathComponent("neu/tiefer/x.png"), root: sauber))
let hs = HistoryStore(supportDir: datenLink, readOnly: false, containmentRoot: datenLink)
hs.add(HistoryEntry(id: "x", timestamp: Date(), durationSeconds: 1, processingMs: 1, text: "darf nicht nach draußen", wavFile: nil, status: .ok, note: nil))
ok("HistoryStore: Link-Datei weder gelesen noch beschrieben (Ziel außerhalb unberührt)", hs.loadProblem != nil && fremdUnberuehrt())
let ds = DictionaryStore(supportDir: datenLink, containmentRoot: datenLink)
var dsThrew = false
do { try ds.update(prompt: "NICHT", replacements: []) } catch { dsThrew = true }
ds.ensureFileExists()
ok("DictionaryStore: fremder Inhalt nicht gelesen, Schreiben verweigert (Ziel außerhalb unberührt)", ds.prompt.isEmpty && dsThrew && fremdUnberuehrt(), "prompt=\(ds.prompt)")
let seedDir = iso.appendingPathComponent("seed-mit-models-link", isDirectory: true)
try! fm.createDirectory(at: seedDir, withIntermediateDirectories: true)
try! fm.createSymbolicLink(at: seedDir.appendingPathComponent("models"), withDestinationURL: fremd)
let skipped = WindowTest.seedSampleData(into: seedDir)
ok("Fenstertest-Beispieldaten: Modell-Platzhalter nie über den Link „models“ angelegt", skipped.contains("models (Link)") && fremdUnberuehrt(), skipped.joined(separator: ", "))
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
try! fm.createSymbolicLink(at: ausgabeLink.appendingPathComponent("datei-link.png"), withDestinationURL: fremd.appendingPathComponent("ziel.png"))
let w1 = WindowTest.writePNG(rep, to: ausgabeLink.appendingPathComponent("tief/tiefer/sub/bild.png"), root: ausgabeLink)
let w2 = WindowTest.writePNG(rep, to: ausgabeLink.appendingPathComponent("datei-link.png"), root: ausgabeLink)
let w3 = WindowTest.writePNG(rep, to: sauber.appendingPathComponent("bild.png"), root: sauber)
ok("PNG-Ausgabe: nie durch Ordner- oder Datei-Link nach draußen; im sauberen Ordner normal", !w1 && !w2 && w3 && fremdUnberuehrt())

print(failures == 0 ? "Ordnerisolierung: alle Prüfungen bestanden" : "Ordnerisolierung: \(failures) Prüfung(en) NICHT bestanden")
exit(failures == 0 ? 0 : 1)
