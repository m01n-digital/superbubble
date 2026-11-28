import Foundation
import ServiceManagement

// Prüft LaunchAtLogin (unveränderter App-Code) mit einem nachgestellten Backend – die echten macOS-Anmeldeobjekte
// (SMAppService.mainApp) werden nie registriert, abgemeldet oder auch nur abgefragt.
// Aufruf: autostartcheck <AppDelegate.swift>
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
final class FakeBackend: LaunchAtLogin.Backend {
    private var _status: LaunchAtLogin.Status
    var status: LaunchAtLogin.Status { reads += 1; return _status }
    var registers = 0, unregisters = 0, reads = 0
    var failNext: Error?
    var afterRegister: LaunchAtLogin.Status = .enabled
    init(_ s: LaunchAtLogin.Status) { _status = s }
    func set(_ s: LaunchAtLogin.Status) { _status = s }
    /// Wie SMAppService: ein Fehler zählt als Versuch, ändert den Zustand aber nicht.
    func register() throws { registers += 1; if let e = failNext { failNext = nil; throw e }; _status = afterRegister }
    func unregister() throws { unregisters += 1; if let e = failNext { failNext = nil; throw e }; _status = .notRegistered }
}
struct Boom: LocalizedError { var errorDescription: String? { "Operation not permitted" } }

// 1. Gesperrt (Grafiktest/Testlauf): Backend wird nie erzeugt oder angefasst
var made = 0
let locked = LaunchAtLogin(restricted: true, backend: { made += 1; return FakeBackend(.enabled) })
let ls = locked.status, le = locked.isEnabled
var lockErr: LaunchAtLogin.Failure?
do { try locked.setEnabled(true) } catch let f as LaunchAtLogin.Failure { lockErr = f } catch {}
check("Gesperrt: Status „nicht registriert“, Schalten verweigert, Backend nie erzeugt/abgefragt",
      ls == .notRegistered && !le && lockErr == .restricted && made == 0 && locked.backendAccesses == 0 && locked.statusText.contains("gesperrt"))

// 2. Erstes Anlegen fasst nichts an (nie automatisch einschalten)
var made2 = 0
let fake = FakeBackend(.notRegistered)
let lal = LaunchAtLogin(restricted: false, backend: { made2 += 1; return fake })
check("Anlegen schaltet nichts ein und fragt nichts ab", made2 == 0 && fake.registers == 0 && lal.backendAccesses == 0)
check("Status „nicht registriert“: aus, deutscher Text", lal.status == .notRegistered && !lal.isEnabled && lal.statusText == "Startet nicht automatisch")

// 3. Einschalten, doppelt einschalten, ausschalten
try? lal.setEnabled(true)
check("Einschalten registriert genau einmal", fake.registers == 1 && lal.status == .enabled && lal.isEnabled && lal.statusText == "Startet automatisch beim Anmelden")
try? lal.setEnabled(true)
check("Erneut einschalten bei „aktiv“: keine zweite Registrierung", fake.registers == 1)
try? lal.setEnabled(false)
check("Ausschalten meldet ab", fake.unregisters == 1 && lal.status == .notRegistered)
try? lal.setEnabled(false)
check("Erneut ausschalten bei „aus“: kein zweites Abmelden", fake.unregisters == 1)

// 4. Freigabe nötig (requiresApproval): gilt als an, Hinweis auf Systemeinstellungen; Ausschalten meldet ab
fake.afterRegister = .requiresApproval
try? lal.setEnabled(true)
check("Freigabe nötig: gilt als eingeschaltet, Hinweis Systemeinstellungen → Allgemein → Anmeldeobjekte",
      lal.status == .requiresApproval && lal.isEnabled && lal.statusText.contains("Systemeinstellungen → Allgemein → Anmeldeobjekte"), lal.statusText)
try? lal.setEnabled(false)
check("Freigabe nötig -> Ausschalten meldet ab", fake.unregisters == 2 && lal.status == .notRegistered)

// 5. macOS 27.2.1: vor der ersten Registrierung meldet das System .notFound -> aus, bedienbar, Klick registriert genau einmal
let nfFake = FakeBackend(.notFound)
let nf = LaunchAtLogin(restricted: false, backend: { nfFake })
let nfStatus = nf.status
check("„.notFound“: aus, neutraler Text (kein falscher Hinweis auf den Ordner „Programme“), nur gelesen -> 0× register",
      nfStatus == .notFound && !nfStatus.isOn && nf.statusText(for: nfStatus) == "Noch nicht als Anmeldeobjekt registriert."
      && !nf.statusText.contains("Programme") && nfFake.registers == 0 && nfFake.unregisters == 0, nf.statusText)
try? nf.setEnabled(false)
check("„.notFound“ ausschalten: kein unregister()", nfFake.unregisters == 0 && nfFake.registers == 0)
try? nf.setEnabled(true)
check("„.notFound“ -> ausdrücklich einschalten -> genau 1× register() -> „.enabled“, neu gelesen",
      nfFake.registers == 1 && nf.status == .enabled && nf.statusAfterLastChange == .enabled)
try? nf.setEnabled(true)
check("„.enabled“: kein zweites register()", nfFake.registers == 1)
let nfApproval = FakeBackend(.notFound); nfApproval.afterRegister = .requiresApproval
let nfa = LaunchAtLogin(restricted: false, backend: { nfApproval })
try? nfa.setEnabled(true)
let approvalOnce = nfApproval.registers == 1 && nfa.status == .requiresApproval && nfa.isEnabled
try? nfa.setEnabled(true)
check("„.notFound“ -> einschalten -> „.requiresApproval“ (gilt als an), erneuter Klick: kein zweites register()",
      approvalOnce && nfApproval.registers == 1 && nfa.statusAfterLastChange == .requiresApproval)

// 6. Systemfehler: Domäne, Code und Text bleiben erhalten, echter Zustand wird neu gelesen (bleibt .notFound)
let errFake = FakeBackend(.notFound)
errFake.failNext = NSError(domain: "SMAppServiceErrorDomain", code: 1, userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])
let errLal = LaunchAtLogin(restricted: false, backend: { errFake })
var sysErr: LaunchAtLogin.Failure?
let readsBefore = errFake.reads
do { try errLal.setEnabled(true) } catch let f as LaunchAtLogin.Failure { sysErr = f } catch {}
check("Fehler bei register(): Domäne, Code, Text erhalten; Zustand danach neu gelesen und weiter „.notFound“",
      sysErr == .system(domain: "SMAppServiceErrorDomain", code: 1, message: "Operation not permitted")
      && "\(sysErr!)" == "Autostart konnte nicht geändert werden: Operation not permitted (SMAppServiceErrorDomain 1)"
      && errFake.registers == 1 && errFake.reads == readsBefore + 2 && errLal.statusAfterLastChange == .notFound && errLal.status == .notFound,
      sysErr.map { "\($0)" } ?? "kein Fehler")
fake.set(.enabled); fake.failNext = Boom()
var offErr: LaunchAtLogin.Failure?
do { try lal.setEnabled(false) } catch let f as LaunchAtLogin.Failure { offErr = f } catch {}
if case .system(_, _, let m)? = offErr { check("Fehler bei unregister(): Meldung erhalten, Zustand bleibt „.enabled“", m == "Operation not permitted" && lal.status == .enabled) }
else { check("Fehler bei unregister(): Meldung erhalten", false) }
fake.set(.notRegistered)

// 7. Unbekannter künftiger Zustand: gesperrt, nie geschaltet
let unkFake = FakeBackend(.unknown)
let unk = LaunchAtLogin(restricted: false, backend: { unkFake })
try? unk.setEnabled(true); try? unk.setEnabled(false)
check("„.unknown“: weder register() noch unregister(), eigener Text", unkFake.registers == 0 && unkFake.unregisters == 0
      && unk.statusText.contains("unbekannten Autostart-Zustand"))
let nr = FakeBackend(.notRegistered)
let nrl = LaunchAtLogin(restricted: false, backend: { nr })
try? nrl.setEnabled(false)
check("„.notRegistered“ ausschalten: kein unregister()", nr.unregisters == 0 && nr.registers == 0)

// 8. Schalter-Freigabe (dieselbe reine Funktion nutzt das Einstellungsfenster)
let toggles = LaunchAtLogin.Status.allCases.map { ($0, LaunchAtLogin.canToggle(status: $0, locked: false, restricted: false)) }
check("canToggle: .notRegistered/.notFound/.enabled/.requiresApproval bedienbar, .unknown gesperrt",
      toggles.allSatisfy { $0.1 == ($0.0 != .unknown) } && LaunchAtLogin.canToggle(status: .notFound, locked: false, restricted: false))
check("canToggle: Testlauf (locked) und gesperrte Instanz (restricted) immer gesperrt, auch bei „.notFound“",
      LaunchAtLogin.Status.allCases.allSatisfy { !LaunchAtLogin.canToggle(status: $0, locked: true, restricted: false)
                                                 && !LaunchAtLogin.canToggle(status: $0, locked: false, restricted: true) })

// 9. Gesperrt mit .notFound im Backend: 0 Backend-Zugriffe
var madeNF = 0
let nfFake2 = FakeBackend(.notFound)
let lockedNF = LaunchAtLogin(restricted: true, backend: { madeNF += 1; return nfFake2 })
var lockedNFErr: LaunchAtLogin.Failure?
do { try lockedNF.setEnabled(true) } catch let f as LaunchAtLogin.Failure { lockedNFErr = f } catch {}
try? lockedNF.setEnabled(false)
_ = lockedNF.status; _ = lockedNF.statusText; _ = lockedNF.isEnabled
check("restricted mit „.notFound“: Schalten verweigert, Backend nie erzeugt, 0 Zugriffe, 0 register()",
      lockedNFErr == .restricted && madeNF == 0 && lockedNF.backendAccesses == 0 && nfFake2.registers == 0 && nfFake2.reads == 0
      && !LaunchAtLogin.canToggle(status: .notFound, locked: false, restricted: lockedNF.restricted))

// 10. Abbildung der SMAppService-Zustände
check("SMAppService-Status vollständig abgebildet (Rohwerte 0–3, nichts landet in .unknown)",
      LaunchAtLogin.map(.enabled) == .enabled && LaunchAtLogin.map(.requiresApproval) == .requiresApproval
      && LaunchAtLogin.map(.notRegistered) == .notRegistered && LaunchAtLogin.map(.notFound) == .notFound
      && SMAppService.Status.notFound.rawValue == 3 && SMAppService.Status.notRegistered.rawValue == 0)

// 7. App-Code: Schalten nur über den Schalter im Einstellungsfenster (nie automatisch beim Start), gesperrt in Grafiktest und Testläufen
if CommandLine.arguments.count > 1, let src = try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8) {
    let calls = src.components(separatedBy: "launchAtLogin.setEnabled(").count - 1
    let handler = src.range(of: "private func setLaunchAtLogin(_ on: Bool)").map { src[$0.lowerBound...].prefix(500) } ?? ""
    let restrictedLine = src.contains("LaunchAtLogin(restricted: launchOptions.isTestRun)")   // alle Testarten, siehe fixcheck paste
    let onlyFromAction = src.components(separatedBy: "setLaunchAtLogin(").count - 1 == 2 && src.contains("case .launchAtLogin(let on): setLaunchAtLogin(on)")
    check("AppDelegate: setEnabled genau einmal, nur in setLaunchAtLogin (aufgerufen nur von der Schalter-Aktion); gesperrt für Grafiktest/Testläufe",
          calls == 1 && handler.contains("launchAtLogin.setEnabled(") && handler.contains("guard !launchAtLogin.restricted, !settingsLocked")
          && onlyFromAction && restrictedLine && !src.contains(".register()") && !src.contains("SMAppService.mainApp."), "Aufrufe: \(calls)")
    let settingsDir = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
    func code(_ f: String) -> String {   // ohne Kommentarzeilen
        ((try? String(contentsOf: settingsDir.appendingPathComponent(f), encoding: .utf8)) ?? "").split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
    }
    let settings = code("SettingsWindowController.swift"), mig = code("SuperbubbleMigration.swift")
    check("Einstellungsfenster/Migration rufen SMAppService nie direkt; Migration nennt den Autostart nicht",
          !settings.contains("SMAppService") && !settings.contains("setEnabled(") && !mig.contains("SMAppService") && !mig.contains("LaunchAtLogin(")
          && settings.contains("loginSwitch.isEnabled = LaunchAtLogin.canToggle(status: s.launchAtLogin, locked: self.locked, restricted: s.launchAtLoginRestricted)")
          && !settings.contains("!= .notFound"))
    let app = code("AppDelegate.swift")
    check("AppDelegate: Anmeldeobjekte über SMAppService.openSystemSettingsLoginItems(), Status im Snapshot genau einmal gelesen",
          app.contains("import ServiceManagement") && app.contains("SMAppService.openSystemSettingsLoginItems()")
          && !app.contains("LoginItems-Settings.extension")
          && app.contains("let loginStatus = launchAtLogin.status") && app.contains("s.launchAtLoginText = launchAtLogin.statusText(for: loginStatus)")
          && !app.contains("s.launchAtLoginText = launchAtLogin.statusText\n"))
} else { check("AppDelegate-Quelle lesbar", false) }

print(failures == 0 ? "Autostart: alle Prüfungen bestanden" : "Autostart: \(failures) Fehler")
exit(failures == 0 ? 0 : 1)
