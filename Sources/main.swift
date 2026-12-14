import Cocoa

// Superbubble (früher „Bubblehead Lab“) – eigenständige native Diktier-App (Swift + Metal), entstanden als Neubau
// einer früheren App "Bubblehead". Kein WebKit, kein Zugriff auf Daten des Originals; Daten der bisherigen Lab-App werden höchstens einmal
// rein kopierend übernommen (SuperbubbleMigration).

// Identitäts-Schutz: nur als gebündelte App laufen, damit Defaults und Daten sicher in der eigenen Domain landen.
guard Bundle.main.bundleIdentifier == LabIdentity.bundleID else {
    FileHandle.standardError.write("Superbubble startet nur aus dem eigenen App-Bundle (\(LabIdentity.bundleID)).\n".data(using: .utf8)!)
    exit(64)
}

// Update-Helfer (`--apply-update`, nur als ERSTES Argument): läuft aus dem neuen, geprüften Bundle, BEVOR Optionen, Ordner-Isolation,
// Einzelinstanz-Prüfung, NSApplication, AppDelegate, EventTap oder Sprach-Engine starten. Tauscht das Bundle atomar und endet.
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--apply-update" {
    // Fest die echte Apple-Signaturprüfung (Team UA3AACQWP2, Hardened Runtime): kein Schalter, keine Umgebungsvariable dagegen.
    exit(UpdateApplier.run(CommandLine.arguments, codeValidator: { try AppUpdater.verifyCodeSignature($0) }))
}

let options = LaunchOptions.parse(CommandLine.arguments)

// Ordner-Isolation VOR jedem Lese- oder Schreibzugriff: `--daten`/`--ausgabe` nie in, auf oder über dem Superbubble-, Lab- oder
// Original-Ordner; jeder Testlauf (auch `--daten` allein) braucht einen eigenen `--daten`-Ordner.
if let problem = options.isolationProblem() {
    FileHandle.standardError.write("Superbubble: \(problem).\n".data(using: .utf8)!)
    exit(66)
}

// `--freistiltest`: rein offscreen (Metal) mit eigenem `--daten`, VOR Einzelinstanz-Prüfung, NSApplication, AppDelegate, Engine
// und Einstellungen. Schreibt ausschließlich nach `--ausgabe` und darf deshalb neben einer laufenden Superbubble prüfen.
if options.freeStyleTest {
    exit(FreeStyleTest.run(options))
}

// `--mikrotest`: Mikrofon-Warnung (rotes Kreuz + Label) rein offscreen, gleiche Isolation wie `--freistiltest`.
if options.microphoneWarningTest {
    exit(MicrophoneWarningTest.run(options))
}

// Nur eine Instanz (verhindert doppelte Overlays). Betrifft ausschließlich Prozesse mit der eigenen Bundle-ID.
// Ausnahme: stummer Grafiktest mit eigenem, vom echten Ordner getrenntem Datenordner (`--grafiktest --daten <ordner>`).
// Er hat keine Diktier-Taste, kein Mikrofon, keine Engine, ein Menü ohne Diktat- und Einstellungsaktionen und schreibt nichts
// in die gemeinsamen Einstellungen. Ebenso der Fenstertest mit eigenem Datenordner (`--fenstertest --daten <ordner>`): er zeichnet
// nur offscreen PNGs (Testlauf: keine Diktier-Taste, kein Mikrofon, keine Engine, Einstellungen gesperrt, Defaults im Speicher)
// und darf deshalb neben einer laufenden Superbubble prüfen, ohne sie anzufassen.
// Zweitstart außerhalb von Testläufen (Programme, Spotlight, direkter Start der Binary): nicht stumm sterben, sondern die
// laufende Instanz wecken. Sie holt dann ihr Einrichtungs- bzw. Einstellungsfenster nach vorn (AppDelegate.bringToFrontOrOpenWindow).
// `open -a Superbubble` bei laufender App startet keine zweite Instanz, sondern landet in applicationShouldHandleReopen.
let ownPID = ProcessInfo.processInfo.processIdentifier
let isolatedTestRun = options.isIsolatedParallelTest   // genau ein reiner Grafik- ODER Fenstertest, eigener --daten
if !isolatedTestRun,
   let running = NSRunningApplication.runningApplications(withBundleIdentifier: LabIdentity.bundleID).first(where: { $0.processIdentifier != ownPID }) {
    if !options.isTestRun {
        DistributedNotificationCenter.default().postNotificationName(LabIdentity.reopenNotification, object: nil, userInfo: nil, deliverImmediately: true)
        running.activate(from: NSRunningApplication.current, options: [.activateAllWindows])
        running.activate(options: .activateAllWindows)
        FileHandle.standardError.write("Superbubble läuft bereits – laufende Instanz geweckt, zweite Instanz beendet sich.\n".data(using: .utf8)!)
    } else {
        FileHandle.standardError.write("Superbubble läuft bereits – zweite Instanz beendet sich.\n".data(using: .utf8)!)
    }
    exit(65)
}

LabIdentity.supportDirOverride = options.dataDir

// Einmalige, rein kopierende Übernahme aus „Bubblehead Lab“ – nur im echten Produktivstart (nie in Testläufen, nie mit
// `--daten`) und VOR dem Anlegen von ModelStore/HistoryStore/DictionaryStore und dem Lesen der Defaults im AppDelegate.
if !options.isTestRun && LabIdentity.supportDirOverride == nil {
    SuperbubbleMigration.production().runIfNeeded()
}

// `--fenstertest` mit eigenem Datenordner: neutrale Beispieldaten anlegen (nur dort, nie im echten Ordner), bevor die
// Stores sie lesen.
if options.windowTest, let dir = options.dataDir, LabIdentity.isSeparateDataDir(dir) {
    let kept = WindowTest.seedSampleData(into: dir)
    if !kept.isEmpty { print("FENSTERTEST: vorhandene Dateien unverändert gelassen: \(kept.joined(separator: ", "))") }
}

let app = NSApplication.shared
let delegate = AppDelegate(options: options)
app.delegate = delegate
app.run()
