import Foundation

/// Einmalige, rein kopierende Übernahme der Daten der bisherigen App „Bubblehead Lab“ nach Superbubble.
///
/// Regeln (verbindlich):
/// - Läuft nur im echten Produktivstart (main.swift: kein Testlauf, kein `--daten`) und VOR dem Anlegen der Stores.
/// - Die Quelle ist 100 % read-only: nichts wird dort verschoben, verändert oder gelöscht; die Quell-Defaults werden nur gelesen.
/// - Kopiert nur, was im Ziel noch fehlt. Vorhandene Superbubble-Daten und -Einstellungen werden nie überschrieben.
/// - Typprüfung per `lstat`: Quellordner und `models/`/`recordings/` müssen echte Verzeichnisse sein (kein Symlink), jede
///   kopierte Datei eine reguläre Datei (kein Symlink, kein Verzeichnis). `.part`-Dateien und fremde Dateien werden nie kopiert.
/// - Kopie per `FileManager.copyItem` (auf APFS ein speicherschonender Copy-on-Write-Klon) zuerst unter einem Zwischennamen,
///   nach Größenprüfung per `renamex_np(…, RENAME_EXCL)` atomar und überschreibungsfrei auf den Zielnamen – ein abgebrochener
///   Lauf hinterlässt nie eine halbe Datei, ein inzwischen entstandenes Ziel wird nie ersetzt.
/// - Nur „fehlt wirklich“ (ENOENT) wird still übergangen; echte Lese-/Rechtefehler landen in `errors` (Marker bleibt aus).
/// - Der Autostart (SMAppService) wird nie übernommen oder eingeschaltet; diese Datei fasst ihn nicht an.
/// - Einmaligkeit über den Marker `migratedFromBubbleheadLabV1` in der Ziel-Domain. Er wird nur gesetzt, wenn der Lauf ohne
///   Kopierfehler endete (sonst beim nächsten Start erneut – sicher, weil nur Fehlendes kopiert wird).
struct SuperbubbleMigration {
    static let markerKey = "migratedFromBubbleheadLabV1"
    /// Defaults-Domain der bisherigen Lab-App (nur lesen).
    static let sourceDefaultsDomain = LabIdentity.legacyLabBundleID
    /// Bekannte Einstellungen (Schlüssel wie im App-Code) mit erwartetem Typ. Der Autostart ist bewusst nicht dabei.
    enum ValueKind { case int, string, bool }
    static let settingKeys: [(key: String, kind: ValueKind)] = [
        ("hotkeyCode", .int),
        ("selectedModel", .string),
        ("colorId", .int),
        (PositionSetting.key, .string),          // "position"
        (DisplaySetting.key, .string),           // "displayUUID" (gemerkter Bildschirm)
        (ShoutUppercaseSetting.key, .bool),      // "shoutUppercase"
        (RestoreClipboardSetting.key, .bool)     // "restoreClipboard"
    ]
    static let modelFileNames: [String] = ModelStore.WhisperModel.allCases.map(\.fileName)
    static let tempSuffix = ".superbubble-migration"

    struct Report: Equatable {
        var alreadyDone = false
        var sourceMissing = false
        var copiedModels: [String] = []
        var copiedHistory = false
        var copiedRecordings = 0
        var copiedDictionary = false
        var copiedSettings: [String] = []
        /// Übersprungen mit Grund (z. B. „models/ist ein Symlink“, „history.json: Ziel vorhanden“).
        var skipped: [String] = []
        var errors: [String] = []
        var markerSet = false
    }

    let sourceSupportDir: URL
    let targetSupportDir: URL
    /// Quell-Defaults (nur `object(forKey:)` wird benutzt; nie geschrieben).
    let sourceDefaults: UserDefaults?
    let targetDefaults: UserDefaults

    /// Echte Anbindung: `~/Library/Application Support/Bubblehead Lab/` + Domain `com.m01n.bubblehead.lab`
    /// -> `~/Library/Application Support/Superbubble/` + eigene Domain (`UserDefaults.standard` = `com.m01n.superbubble`).
    static func production() -> SuperbubbleMigration {
        SuperbubbleMigration(sourceSupportDir: LabIdentity.legacyLabSupportDir, targetSupportDir: LabIdentity.realSupportDir,
                             sourceDefaults: UserDefaults(suiteName: sourceDefaultsDomain), targetDefaults: .standard)
    }

    /// Führt die Übernahme aus, falls der Marker noch nicht gesetzt ist.
    @discardableResult
    func runIfNeeded() -> Report {
        if targetDefaults.bool(forKey: SuperbubbleMigration.markerKey) { return Report(alreadyDone: true) }
        var r = Report()
        copyFiles(&r)
        copySettings(&r)
        if r.errors.isEmpty {
            targetDefaults.set(true, forKey: SuperbubbleMigration.markerKey)
            r.markerSet = true
        }
        if !r.copiedModels.isEmpty || r.copiedHistory || r.copiedDictionary || r.copiedRecordings > 0 || !r.copiedSettings.isEmpty || !r.errors.isEmpty {
            NSLog("Superbubble: Übernahme aus Bubblehead Lab – Modelle \(r.copiedModels.count), History \(r.copiedHistory), Aufnahmen \(r.copiedRecordings), Wörterbuch \(r.copiedDictionary), Einstellungen \(r.copiedSettings.count), Fehler \(r.errors.count)")
        }
        return r
    }

    // MARK: Dateien

    /// Ergebnis von `lstat`: fehlt wirklich (ENOENT), Typ, oder echter Fehler (Rechte, I/O, ENOTDIR …).
    enum Probe: Equatable {
        case missing
        case type(mode_t, size: Int64)
        case error(Int32)
    }

    /// `lstat` folgt keinem Link. Nur ENOENT zählt als „fehlt“; jeder andere Fehler wird gemeldet.
    static func probe(_ url: URL) -> Probe {
        var st = stat()
        if lstat(url.path, &st) == 0 { return .type(st.st_mode & S_IFMT, size: Int64(st.st_size)) }
        return errno == ENOENT ? .missing : .error(errno)
    }

    static func describe(_ code: Int32) -> String { String(cString: strerror(code)) }

    /// Dateityp per `lstat` (folgt keinem Link), nil = nicht vorhanden oder nicht lesbar.
    static func entryType(_ url: URL) -> mode_t? {
        if case .type(let t, _) = probe(url) { return t }
        return nil
    }

    static func regularFileSize(_ url: URL) -> Int64? {
        if case .type(let t, let size) = probe(url), t == S_IFREG { return size }
        return nil
    }

    /// Nur Prüfungen: wird direkt vor dem atomaren Veröffentlichen aufgerufen (z. B. um ein konkurrierend entstandenes Ziel
    /// nachzustellen). Im Betrieb nil.
    var beforePublish: ((URL) -> Void)?

    private func copyFiles(_ r: inout Report) {
        let src = sourceSupportDir, dst = targetSupportDir
        switch SuperbubbleMigration.probe(src) {
        case .missing: r.sourceMissing = true; return
        case .error(let e): r.errors.append("Quellordner nicht lesbar: \(SuperbubbleMigration.describe(e))"); return
        case .type(let t, _) where t != S_IFDIR: r.skipped.append("Quellordner ist kein echtes Verzeichnis"); return
        default: break
        }
        // Ziel: fehlt -> anlegen; vorhanden -> muss echtes Verzeichnis sein (nie durch einen Link hindurch schreiben).
        switch SuperbubbleMigration.probe(dst) {
        case .error(let e): r.errors.append("Zielordner nicht prüfbar: \(SuperbubbleMigration.describe(e))"); return
        case .type(let t, _) where t != S_IFDIR: r.errors.append("Zielordner ist kein echtes Verzeichnis"); return
        default: break
        }
        do { try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true) } catch {
            r.errors.append("Zielordner nicht anlegbar: \(error.localizedDescription)"); return
        }

        // 1. Modelle: nur bekannte Namen, nur reguläre Dateien mit genau der erwarteten Größe.
        let srcModels = src.appendingPathComponent("models", isDirectory: true)
        switch SuperbubbleMigration.probe(srcModels) {
        case .missing: break
        case .error(let e): r.errors.append("models/ nicht lesbar: \(SuperbubbleMigration.describe(e))")
        case .type(let t, _) where t == S_IFDIR:
            for model in ModelStore.WhisperModel.allCases {
                let from = srcModels.appendingPathComponent(model.fileName)
                switch SuperbubbleMigration.probe(from) {
                case .missing: continue
                case .error(let e): r.errors.append("models/\(model.fileName): \(SuperbubbleMigration.describe(e))")
                case .type(let t, let size):
                    guard t == S_IFREG else { r.skipped.append("models/\(model.fileName): keine reguläre Datei"); continue }
                    guard size == model.expectedSize else { r.skipped.append("models/\(model.fileName): unvollständig (\(size) Bytes)"); continue }
                    let toDir = dst.appendingPathComponent("models", isDirectory: true)
                    if copyIfMissing(from, toDir: toDir, name: model.fileName, expectedSize: size, &r) { r.copiedModels.append(model.fileName) }
                }
            }
        default: r.skipped.append("models/: kein echtes Verzeichnis")
        }

        // 2. History + Aufnahmen
        if copyRegular("history.json", &r) { r.copiedHistory = true }
        let srcRec = src.appendingPathComponent("recordings", isDirectory: true)
        switch SuperbubbleMigration.probe(srcRec) {
        case .missing: break
        case .error(let e): r.errors.append("recordings/ nicht lesbar: \(SuperbubbleMigration.describe(e))")
        case .type(let t, _) where t == S_IFDIR:
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: srcRec.path).sorted() } catch {
                // Echter Lesefehler (z. B. keine Rechte) ist KEIN „leer“: melden, Marker bleibt aus, nächster Start holt nach.
                r.errors.append("recordings/ nicht auflistbar: \(error.localizedDescription)")
                break
            }
            for name in names where name.lowercased().hasSuffix(".wav") && !name.hasPrefix(".") && !name.contains("/") {
                let from = srcRec.appendingPathComponent(name)
                switch SuperbubbleMigration.probe(from) {
                case .missing: continue
                case .error(let e): r.errors.append("recordings/\(name): \(SuperbubbleMigration.describe(e))")
                case .type(let t, let size):
                    guard t == S_IFREG else { r.skipped.append("recordings/\(name): keine reguläre Datei"); continue }
                    if copyIfMissing(from, toDir: dst.appendingPathComponent("recordings", isDirectory: true), name: name, expectedSize: size, &r) {
                        r.copiedRecordings += 1
                    }
                }
            }
        default: r.skipped.append("recordings/: kein echtes Verzeichnis")
        }

        // 3. Wörterbuch
        if copyRegular("dictionary.json", &r) { r.copiedDictionary = true }
    }

    /// Kopiert eine reguläre Datei direkt im Quellordner, falls sie im Ziel fehlt.
    private func copyRegular(_ name: String, _ r: inout Report) -> Bool {
        let from = sourceSupportDir.appendingPathComponent(name)
        switch SuperbubbleMigration.probe(from) {
        case .missing: return false
        case .error(let e): r.errors.append("\(name): \(SuperbubbleMigration.describe(e))"); return false
        case .type(let t, let size):
            guard t == S_IFREG else { r.skipped.append("\(name): keine reguläre Datei"); return false }
            return copyIfMissing(from, toDir: targetSupportDir, name: name, expectedSize: size, &r)
        }
    }

    /// Klont/kopiert `from` als `toDir/name`, wenn dort noch NICHTS liegt (auch kein Link): erst unter Zwischennamen, dann
    /// atomar und strikt überschreibungsfrei per `renamex_np(…, RENAME_EXCL)`. Ist das Ziel inzwischen entstanden (EEXIST),
    /// bleibt es unberührt, die Zwischendatei wird entfernt.
    private func copyIfMissing(_ from: URL, toDir: URL, name: String, expectedSize: Int64, _ r: inout Report) -> Bool {
        let fm = FileManager.default
        switch SuperbubbleMigration.probe(toDir) {
        case .error(let e): r.errors.append("\(toDir.lastPathComponent)/ im Ziel nicht prüfbar: \(SuperbubbleMigration.describe(e))"); return false
        case .type(let t, _) where t != S_IFDIR: r.errors.append("\(toDir.lastPathComponent)/ im Ziel ist kein echtes Verzeichnis"); return false
        default: break
        }
        let target = toDir.appendingPathComponent(name)
        switch SuperbubbleMigration.probe(target) {
        case .missing: break
        case .error(let e): r.errors.append("\(name): Ziel nicht prüfbar: \(SuperbubbleMigration.describe(e))"); return false
        case .type: r.skipped.append("\(name): im Ziel vorhanden (nicht überschrieben)"); return false
        }
        do {
            try fm.createDirectory(at: toDir, withIntermediateDirectories: true)
            let tmp = toDir.appendingPathComponent(".\(name)\(SuperbubbleMigration.tempSuffix)")
            switch SuperbubbleMigration.probe(tmp) {
            case .missing: break
            case .type(let t, _) where t == S_IFREG: try fm.removeItem(at: tmp)   // Rest eines abgebrochenen Laufs (nur eigene reguläre Datei)
            default: r.errors.append("\(name): unerwarteter Zwischeneintrag"); return false
            }
            try fm.copyItem(at: from, to: tmp)   // APFS: clonefile (Copy-on-Write), sonst echte Kopie
            guard SuperbubbleMigration.regularFileSize(tmp) == expectedSize else {
                try? fm.removeItem(at: tmp)
                r.errors.append("\(name): Kopie unvollständig"); return false
            }
            beforePublish?(target)
            if renamex_np(tmp.path, target.path, UInt32(RENAME_EXCL)) != 0 {
                let code = errno
                try? fm.removeItem(at: tmp)
                if code == EEXIST { r.skipped.append("\(name): im Ziel vorhanden (nicht überschrieben)"); return false }
                r.errors.append("\(name): \(SuperbubbleMigration.describe(code))"); return false
            }
            return true
        } catch {
            r.errors.append("\(name): \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Einstellungen

    private func copySettings(_ r: inout Report) {
        guard let source = sourceDefaults else { return }
        for (key, kind) in SuperbubbleMigration.settingKeys {
            guard targetDefaults.object(forKey: key) == nil, let value = source.object(forKey: key) else { continue }
            switch kind {
            case .int:
                guard let n = value as? NSNumber, CFGetTypeID(n) == CFNumberGetTypeID() else { r.skipped.append("\(key): falscher Typ"); continue }
                targetDefaults.set(n.intValue, forKey: key)
            case .string:
                guard let s = value as? String else { r.skipped.append("\(key): falscher Typ"); continue }
                targetDefaults.set(s, forKey: key)
            case .bool:
                guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { r.skipped.append("\(key): falscher Typ"); continue }
                targetDefaults.set(n.boolValue, forKey: key)
            }
            r.copiedSettings.append(key)
        }
    }
}
