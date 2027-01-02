import Foundation
import CryptoKit

/// Sprachmodell im eigenen Ordner `~/Library/Application Support/Superbubble/models/`.
/// Kontrollierter Erstdownload: nur auf Knopfdruck, mit Fortschritt, Abbruch, HTTP-, Größen- und SHA-256-Prüfung.
/// Erst nach bestandener Prüfung wird die Datei auf den Zielnamen umbenannt; die Engine startet nie mit einer ungeprüften Datei.
/// Werte laut Release-Schnittstelle des Packaging (bubblehead-release-contract.md, Stand 17.11.2026).
final class ModelStore: NSObject, URLSessionDownloadDelegate {
    /// Vier Whisper-Modelle aus ggerganov/whisper.cpp und Cohere Transcribe 2 aus
    /// handy-computer/cohere-transcribe-2.0-gguf. Beide Quellen sind auf feste Revisionen gesetzt.
    /// Die Rohwerte `largeV3Turbo`/`largeV3` sind die bisher gespeicherten Werte und dürfen sich nicht ändern.
    enum WhisperModel: String, CaseIterable {
        case small
        case largeV3TurboQ5
        case largeV3Turbo
        case largeV3
        case cohere

        static let pinnedCommit = "5359861c739e955e79d9a303bcbc70fb988958b1"

        var fileName: String {
            switch self {
            case .small: return "ggml-small.bin"
            case .largeV3TurboQ5: return "ggml-large-v3-turbo-q5_0.bin"
            case .largeV3Turbo: return "ggml-large-v3-turbo.bin"
            case .largeV3: return "ggml-large-v3.bin"
            case .cohere: return "cohere-transcribe-2.0-Q8_0.gguf"
            }
        }

        var displayName: String {
            switch self {
            case .small: return "Whisper Small"
            case .largeV3TurboQ5: return L10n.t("Whisper Large v3 Turbo (kompakt, Q5)")
            case .largeV3Turbo: return "Whisper Large v3 Turbo"
            case .largeV3: return "Whisper Large v3"
            case .cohere: return "Cohere Transcribe 2"
            }
        }

        /// Kurzbeschreibung für Menü, Einrichtung und Einstellungen.
        var shortDescription: String {
            switch self {
            case .small: return L10n.t("klein und flott, merklich ungenauer, nur für sehr knappen Speicher")
            case .largeV3TurboQ5: return L10n.t("komprimiertes Turbo-Modell: fast so genau wie Turbo bei einem Drittel der Größe")
            case .largeV3Turbo: return L10n.t("schnell und genau, guter Standard")
            case .largeV3: return L10n.t("braucht mehr Speicher und Rechenzeit als Turbo")
            case .cohere: return L10n.t("wörtliches Diktat mit Füllwörtern, ohne Wortliste")
            }
        }

        /// RAM-Hinweis (Arbeitsspeicher des Macs, für den das Modell gedacht ist).
        var ramHint: String {
            switch self {
            case .small: return L10n.t("läuft ab 8 GB RAM")
            case .largeV3TurboQ5: return L10n.t("empfohlen unter 12 GB RAM (z. B. 8-GB-Mac)")
            case .largeV3Turbo: return L10n.t("empfohlen ab 12 GB RAM (z. B. 16/18 GB)")
            case .largeV3: return L10n.t("empfohlen ab 24 GB RAM")
            case .cohere: return L10n.t("bisher nur auf einem Mac mit 64 GB RAM getestet")
            }
        }

        /// Kurzer Zusatz im Menü (wie bisher „schnell“/„mehr Speicher“).
        private var tag: String {
            switch self {
            case .small: return L10n.t("klein")
            case .largeV3TurboQ5: return L10n.t("sparsam")
            case .largeV3Turbo: return L10n.t("schnell")
            case .largeV3: return L10n.t("mehr Speicher")
            case .cohere: return L10n.t("wörtlich")
            }
        }

        var menuLabel: String { "\(displayName) (\(sizeLabel), \(tag))" }

        /// Menütext mit „(Empfohlen)“, wenn das Modell für diesen Mac empfohlen ist.
        func menuLabel(recommendedFor memory: UInt64) -> String {
            menuLabel + (isRecommended(forMemoryBytes: memory) ? " " + L10n.t("(Empfohlen)") : "")
        }

        func isRecommended(forMemoryBytes memory: UInt64) -> Bool { ModelStore.recommendedModel(physicalMemoryBytes: memory) == self }

        var sizeLabel: String {
            switch self {
            case .small: return "488 MB"
            case .largeV3TurboQ5: return "574 MB"
            case .largeV3Turbo: return L10n.f("%.2f GB", 1.62)   // Dezimalzeichen der Anzeigesprache (1,62 / 1.62)
            case .largeV3: return L10n.f("%.2f GB", 3.10)
            case .cohere: return L10n.f("%.2f GB", 2.35)
            }
        }

        var downloadURL: URL {
            if self == .cohere { return URL(string: "https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/resolve/c5ee570b152bafdede71a08da15a10526d889209/\(fileName)")! }
            return URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/\(WhisperModel.pinnedCommit)/\(fileName)")!
        }

        var expectedSize: Int64 {
            switch self {
            case .small: return 487_601_967
            case .largeV3TurboQ5: return 574_041_195
            case .largeV3Turbo: return 1_624_555_275
            case .largeV3: return 3_095_033_483
            case .cohere: return 2_352_361_856
            }
        }

        var expectedSHA256: String {
            switch self {
            case .small: return "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"
            case .largeV3TurboQ5: return "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
            case .largeV3Turbo: return "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"
            case .largeV3: return "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2"
            case .cohere: return "5541edf296d1c2eac72aa299d653ad750dc1161c8986e1a3df560c3f1507d9ca"
            }
        }

        var requiredFreeBytes: Int64 {
            switch self {
            case .small: return 700_000_000
            case .largeV3TurboQ5: return 850_000_000
            case .largeV3Turbo: return 2_000_000_000
            case .largeV3: return 3_500_000_000
            case .cohere: return 2_800_000_000
            }
        }
    }

    /// Empfehlung nach Arbeitsspeicher: < 12 GiB -> Turbo Q5, 12 ..< 24 GiB -> Turbo, ab 24 GiB -> Large v3.
    static func recommendedModel(physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> WhisperModel {
        let gib: UInt64 = 1 << 30
        if physicalMemoryBytes < 12 * gib { return .largeV3TurboQ5 }
        if physicalMemoryBytes < 24 * gib { return .largeV3Turbo }
        return .largeV3
    }

    /// Bestes Modell aus einer Menge installierter Modelle (Whisper zuerst), nil = keins.
    static func bestInstalled(_ installed: Set<WhisperModel>) -> WhisperModel? {
        [WhisperModel.largeV3, .largeV3Turbo, .largeV3TurboQ5, .small, .cohere].first { installed.contains($0) }
    }

    /// Erstwahl: 1. ausdrücklich übergeben, 2. gespeichert, 3. bestes bereits installiertes (bestehende Nutzer ohne
    /// gespeicherte Wahl), 4. Empfehlung nach Arbeitsspeicher.
    static func initialSelection(explicit: WhisperModel?, stored: String?, installed: Set<WhisperModel>, physicalMemoryBytes: UInt64) -> WhisperModel {
        if let e = explicit { return e }
        if let raw = stored, let m = WhisperModel(rawValue: raw) { return m }
        if let best = bestInstalled(installed) { return best }
        return recommendedModel(physicalMemoryBytes: physicalMemoryBytes)
    }

    static let fileName = WhisperModel.largeV3Turbo.fileName
    static let displayName = WhisperModel.largeV3Turbo.displayName
    static let downloadURL = WhisperModel.largeV3Turbo.downloadURL
    static let expectedSize: Int64 = WhisperModel.largeV3Turbo.expectedSize
    static let expectedSHA256 = WhisperModel.largeV3Turbo.expectedSHA256
    static let requiredFreeBytes: Int64 = WhisperModel.largeV3Turbo.requiredFreeBytes
    private static let selectedModelDefaultsKey = "selectedModel"

    enum State: Equatable {
        case missing
        case downloading(received: Int64, total: Int64)
        case verifying
        case ready
        case failed(String)

        var label: String {
            switch self {
            case .missing: return L10n.t("fehlt")
            case .downloading(let r, let t):
                let pct = t > 0 ? Double(r) / Double(t) * 100 : 0
                return L10n.f("lädt … %.0f / %.0f MB (%.0f %%)", Double(r) / 1_048_576, Double(t) / 1_048_576, pct)
            case .verifying: return L10n.t("wird geprüft (Prüfsumme) …")
            case .ready: return L10n.t("vorhanden und geprüft")
            case .failed(let m): return L10n.f("Fehler: %@", L10n.display(m))
            }
        }
    }

    private(set) var selectedModel: WhisperModel
    private(set) var state: State = .missing { didSet { if state != oldValue { onChange?() } } }
    var onChange: (() -> Void)?

    let modelsDir: URL
    private let devOverridePath: String?
    private let defaults: UserDefaults
    /// Arbeitsspeicher dieses Macs (für „(Empfohlen)“); in Prüfungen frei wählbar.
    let physicalMemoryBytes: UInt64
    var recommendedModel: WhisperModel { ModelStore.recommendedModel(physicalMemoryBytes: physicalMemoryBytes) }
    /// LAB Löschen: liefert einen Grund, warum gerade nicht gelöscht werden darf (z. B. laufendes Diktat), sonst nil.
    var deletionBlockedReason: (() -> String?)?
    /// LAB Löschen: wird direkt vor dem Löschen des gerade gewählten Modells aufgerufen (AppDelegate: `whisper.shutdown()`).
    var onWillDeleteSelectedModel: (() -> Void)?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var cancelledByUser = false
    /// Laden eines anderen Modells: das vorher aktive, geladene Modell. Erst wenn der GESTARTETE Download abbricht oder
    /// fehlschlägt (auch bei der Prüfung), schaltet der Store darauf zurück. nil = kein Rückfall vorgemerkt.
    private(set) var fallbackAfterDownload: WhisperModel?
    /// Klartext, warum zuletzt auf das vorherige Modell zurückgeschaltet wurde (Anzeige im Einstellungsfenster).
    private(set) var lastDownloadProblem: String?
    /// Fortschritt der SHA-256-Prüfung (gelesene/gesamte Bytes), nur während `.verifying`.
    private(set) var verifyProgress: (done: Int64, total: Int64)?
    /// Nur Prüfungen: Download-Quelle je Modell ersetzen (z. B. lokale file://-Datei statt huggingface.co).
    var testOnlyDownloadURL: ((WhisperModel) -> URL)?

    func url(for model: WhisperModel) -> URL {
        modelsDir.appendingPathComponent(model.fileName)
    }

    func isInstalled(_ model: WhisperModel) -> Bool {
        ModelStore.fileSize(url(for: model)) == model.expectedSize
    }

    var modelURL: URL { url(for: selectedModel) }
    private var partURL: URL { modelsDir.appendingPathComponent(selectedModel.fileName + ".part") }
    var isDownloading: Bool { task != nil }
    var usesDevOverride: Bool { devOverridePath != nil }

    /// Installierte Modelle (richtige Größe) im Modell-Ordner.
    var installedModels: Set<WhisperModel> { Set(WhisperModel.allCases.filter { isInstalled($0) }) }

    /// - Parameters:
    ///   - devOverridePath: nur für Entwicklungs-/Testläufe (`--modell <pfad>`); wird nur gelesen.
    ///   - defaults: Ort der gespeicherten Modellwahl (Prüfungen: eigene Domain).
    ///   - physicalMemoryBytes: Arbeitsspeicher für die Empfehlung (Prüfungen: 8/16/24/64 GB nachgestellt).
    init(labSupportDir: URL, devOverridePath: String?, initialModel: WhisperModel? = nil, defaults: UserDefaults = .standard,
         physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) {
        let dir = labSupportDir.appendingPathComponent("models", isDirectory: true)
        modelsDir = dir
        self.devOverridePath = devOverridePath
        self.defaults = defaults
        self.physicalMemoryBytes = physicalMemoryBytes
        let installed = Set(WhisperModel.allCases.filter { ModelStore.fileSize(dir.appendingPathComponent($0.fileName)) == $0.expectedSize })
        selectedModel = ModelStore.initialSelection(explicit: initialModel, stored: defaults.string(forKey: ModelStore.selectedModelDefaultsKey),
                                                    installed: installed, physicalMemoryBytes: physicalMemoryBytes)
        super.init()
        refresh()
    }

    func selectModel(_ model: WhisperModel) {
        guard task == nil, state != .verifying, devOverridePath == nil else { return }
        lastDownloadProblem = nil
        selectedModel = model
        defaults.set(model.rawValue, forKey: ModelStore.selectedModelDefaultsKey)
        state = .missing
        refresh()
        onChange?()
    }

    // MARK: Löschen

    enum DeleteError: Error, Equatable, CustomStringConvertible {
        case devOverride
        case busy(String)
        case notInstalled
        case unsafePath
        case failed(String)

        var description: String {
            switch self {
            case .devOverride: return L10n.t("Im Testlauf mit eigenem Modellpfad wird nichts gelöscht")
            case .busy(let why): return L10n.f("Gerade nicht möglich: %@", why)
            case .notInstalled: return L10n.t("Dieses Modell ist nicht geladen")
            case .unsafePath: return L10n.t("Kein sicher löschbarer Eintrag (nicht direkt im eigenen, unverlinkten Modell-Ordner oder ein Verzeichnis). Nichts gelöscht.")
            case .failed(let m): return L10n.f("Das Modell konnte nicht gelöscht werden: %@", m)
            }
        }
    }

    /// Dateityp per `lstat` (folgt keinem Link): S_IFREG, S_IFDIR, S_IFLNK …; nil = nicht vorhanden.
    static func entryType(_ url: URL) -> mode_t? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return st.st_mode & S_IFMT
    }

    /// Darf diese Datei gelöscht werden? Nur ein vorhandener direkter Eintrag im Modell-Ordner, der selbst eine reguläre
    /// Datei oder ein Dateilink ist (nie ein Verzeichnis – `removeItem` würde es samt Inhalt entfernen), mit dem Namen einer
    /// bekannten Modelldatei bzw. ihrer `.part`-Datei; der Modell-Ordner muss ein echtes Verzeichnis sein (kein Link, der die
    /// Grenze umbiegt); kein Unterordner, kein `..`, kein Umweg über einen verlinkten Ordner; nie der Test-Modellpfad (`--modell`).
    static func isSafeDeletionTarget(_ url: URL, modelsDir: URL, devOverridePath: String?) -> Bool {
        let names = Set(WhisperModel.allCases.flatMap { [$0.fileName, $0.fileName + ".part"] })
        let name = url.lastPathComponent
        guard names.contains(name), !url.path.contains("/../"), !url.path.hasSuffix("/..") else { return false }
        // Modell-Ordner selbst: echtes Verzeichnis, kein Link (lstat auf den letzten Pfadteil, ohne abschließenden „/“).
        let dirPath = modelsDir.standardizedFileURL.path
        guard entryType(URL(fileURLWithPath: dirPath)) == S_IFDIR else { return false }
        // Eintrag: reguläre Datei oder Link (entfernt nur den Link), nie ein Verzeichnis.
        guard let t = entryType(url), t == S_IFREG || t == S_IFLNK else { return false }
        let dir = modelsDir.standardizedFileURL.resolvingSymlinksInPath()
        let parent = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        guard parent.path == dir.path else { return false }
        if let o = devOverridePath {
            let ov = URL(fileURLWithPath: o).standardizedFileURL.resolvingSymlinksInPath()
            // Auch wenn der Eintrag selbst ein Link ist: nie den Test-Modellpfad (oder einen Link darauf) anfassen.
            if ov.path == parent.appendingPathComponent(name).path || ov.path == url.standardizedFileURL.resolvingSymlinksInPath().path { return false }
        }
        return true
    }

    /// Löscht ein geladenes Modell (und eine liegengebliebene `.part`-Datei) aus dem eigenen Modell-Ordner.
    /// Gesperrt während Download/Prüfung, während eines Diktats (`deletionBlockedReason`) und im Testlauf mit `--modell`.
    /// Ist es das gewählte Modell: vorher `onWillDeleteSelectedModel` (Engine beenden), danach auf das beste noch geladene
    /// Modell umschalten oder – wenn keins mehr da ist – Zustand `.missing` (Wahl bleibt, Einrichtung bietet den Download an).
    func deleteModel(_ model: WhisperModel) throws {
        guard devOverridePath == nil else { throw DeleteError.devOverride }
        guard task == nil, state != .verifying else { throw DeleteError.busy(L10n.t("Ein Download bzw. eine Prüfung läuft")) }
        if let why = deletionBlockedReason?() { throw DeleteError.busy(why) }
        let file = url(for: model), part = modelsDir.appendingPathComponent(model.fileName + ".part")
        let fm = FileManager.default
        let exists = { (u: URL) in ModelStore.entryType(u) != nil }   // lstat: auch kaputte Links und Verzeichnisse zählen
        guard exists(file) || exists(part) else { throw DeleteError.notInstalled }
        for u in [file, part] where exists(u) {
            guard ModelStore.isSafeDeletionTarget(u, modelsDir: modelsDir, devOverridePath: devOverridePath) else { throw DeleteError.unsafePath }
        }
        let wasSelected = model == selectedModel
        if wasSelected { onWillDeleteSelectedModel?() }
        do {
            for u in [file, part] where exists(u) { try fm.removeItem(at: u) }
        } catch {
            refresh()
            throw DeleteError.failed(error.localizedDescription)
        }
        if wasSelected {
            if let next = ModelStore.bestInstalled(installedModels) {
                selectedModel = next
                defaults.set(next.rawValue, forKey: ModelStore.selectedModelDefaultsKey)
            }
            state = .missing
        }
        refresh()
        onChange?()
    }

    /// Darf ein Modell gerade gelöscht werden (für Menü/Einrichtung)? Es muss mindestens ein Eintrag (Modell oder `.part`)
    /// vorhanden sein, und jeder vorhandene muss die Pfad- und Typprüfung bestehen (`isSafeDeletionTarget`).
    func canDelete(_ model: WhisperModel) -> Bool {
        guard devOverridePath == nil, task == nil, state != .verifying, deletionBlockedReason?() == nil else { return false }
        let present = [url(for: model), modelsDir.appendingPathComponent(model.fileName + ".part")].filter { ModelStore.entryType($0) != nil }
        return !present.isEmpty && present.allSatisfy { ModelStore.isSafeDeletionTarget($0, modelsDir: modelsDir, devOverridePath: devOverridePath) }
    }

    /// Pfad eines benutzbaren Modells oder nil.
    var usablePath: String? {
        if let o = devOverridePath { return FileManager.default.fileExists(atPath: o) ? o : nil }
        return state == .ready ? modelURL.path : nil
    }

    static func fileSize(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    /// Zustand anhand der Datei neu bestimmen (schnell: nur Existenz und Größe; die Prüfsumme wurde beim Download geprüft).
    func refresh() {
        if task != nil || state == .verifying { return }
        if let o = devOverridePath {
            state = FileManager.default.fileExists(atPath: o) ? .ready : .failed(L10n.t("Test-Modellpfad nicht gefunden"))
            return
        }
        if let size = ModelStore.fileSize(modelURL) {
            state = size == selectedModel.expectedSize ? .ready : .failed(L10n.t("Modelldatei hat die falsche Größe. Bitte neu laden."))
        } else if case .failed = state {
            // Fehlermeldung des letzten Versuchs stehen lassen
        } else {
            state = .missing
        }
    }

    // MARK: Download

    /// „Laden“ auf einer Modellkarte: Modell `model` wählen und SEINEN geprüften Download starten. War vorher ein anderes
    /// Modell aktiv (`.ready`), wird es als Rückfall vorgemerkt – aber erst NACH dem Start des Downloads, damit der synchrone
    /// Zustandswechsel `.ready -> .missing` beim Umschalten nie sofort zurückspringt. Scheitert schon der Start (Ordner,
    /// Speicherplatz), wird sofort zurückgeschaltet. Rückgabe: Download läuft.
    @discardableResult
    func downloadSwitching(to model: WhisperModel) -> Bool {
        guard task == nil, state != .verifying, devOverridePath == nil else { return false }
        let previous: WhisperModel? = (model != selectedModel && state == .ready) ? selectedModel : nil
        lastDownloadProblem = nil
        fallbackAfterDownload = nil
        if model != selectedModel { selectModel(model) }
        startDownload()
        if task != nil {
            fallbackAfterDownload = previous
            return true
        }
        if let p = previous { revert(to: p, because: L10n.f("Laden von %@ nicht gestartet: %@", model.displayName, state.label)) }
        return false
    }

    /// Nach Ende eines Downloads (Abbruch, Fehler, fehlgeschlagene Prüfung): auf das vorgemerkte Modell zurückschalten.
    private func downloadEnded() {
        guard let fb = fallbackAfterDownload else { return }
        fallbackAfterDownload = nil
        guard state != .ready else { return }
        let failed = selectedModel
        let why: String
        switch state {
        case .failed(let m): why = L10n.f("Laden von %@ fehlgeschlagen: %@", failed.displayName, m)
        default: why = L10n.f("Laden von %@ abgebrochen", failed.displayName)
        }
        revert(to: fb, because: why)
    }

    private func revert(to model: WhisperModel, because why: String) {
        guard isInstalled(model) else { return }
        lastDownloadProblem = L10n.f("%@. %@ bleibt aktiv.", why, model.displayName)
        selectedModel = model
        defaults.set(model.rawValue, forKey: ModelStore.selectedModelDefaultsKey)
        state = .missing
        refresh()
        onChange?()
    }

    func startDownload() {
        guard task == nil, state != .verifying, devOverridePath == nil else { return }
        let model = selectedModel
        do {
            try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        } catch {
            state = .failed(L10n.f("Modell-Ordner kann nicht angelegt werden: %@", error.localizedDescription))
            return
        }
        if let values = try? modelsDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let free = values.volumeAvailableCapacityForImportantUsage, free < model.requiredFreeBytes {
            let neededGB = Double(model.requiredFreeBytes) / 1e9
            state = .failed(L10n.f("Zu wenig freier Speicher: %.1f GB frei, %.1f GB nötig", Double(free) / 1e9, neededGB))
            return
        }
        try? FileManager.default.removeItem(at: partURL)
        cancelledByUser = false
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 3600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        self.session = session
        let t = session.downloadTask(with: testOnlyDownloadURL?(model) ?? model.downloadURL)
        task = t
        state = .downloading(received: 0, total: model.expectedSize)
        t.resume()
    }

    func cancelDownload() {
        guard let t = task else { return }
        cancelledByUser = true
        t.cancel()
    }

    private func finishSession() {
        task = nil
        session?.finishTasksAndInvalidate()
        session = nil
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard downloadTask === task else { return }
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : selectedModel.expectedSize
        // Nur bei spürbarem Fortschritt neu melden (jedes volle MB), sonst baut die Oberfläche unnötig oft neu.
        if case .downloading(let r, _) = state, totalBytesWritten - r < 1_048_576, totalBytesWritten < total { return }
        state = .downloading(received: totalBytesWritten, total: total)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard downloadTask === task else { return }
        // Die temporäre Datei existiert nur während dieses Aufrufs -> sofort in den eigenen Ordner verschieben.
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            pendingFailure = L10n.f("Der Server antwortet mit HTTP %d", http.statusCode)
            return
        }
        do {
            try? FileManager.default.removeItem(at: partURL)
            try FileManager.default.moveItem(at: location, to: partURL)
            downloadedToPart = true
        } catch {
            pendingFailure = L10n.f("Die geladene Datei kann nicht gespeichert werden: %@", error.localizedDescription)
        }
    }

    private var pendingFailure: String?
    private var downloadedToPart = false

    func urlSession(_ session: URLSession, task finished: URLSessionTask, didCompleteWithError error: Error?) {
        guard finished === task else { return }
        finishSession()
        let failure = pendingFailure
        let hasPart = downloadedToPart
        pendingFailure = nil
        downloadedToPart = false

        if let error = error as NSError? {
            try? FileManager.default.removeItem(at: partURL)
            if error.code == NSURLErrorCancelled || cancelledByUser {
                state = .missing
            } else {
                state = .failed(L10n.f("Download fehlgeschlagen: %@", error.localizedDescription))
            }
            downloadEnded()
            return
        }
        if let failure = failure {
            try? FileManager.default.removeItem(at: partURL)
            state = .failed(failure)
            downloadEnded()
            return
        }
        guard hasPart else {
            state = .failed(L10n.t("Download ohne Datei beendet"))
            downloadEnded()
            return
        }
        verifyAndInstall()
    }

    private func verifyAndInstall() {
        let model = selectedModel
        verifyProgress = (0, model.expectedSize)
        state = .verifying
        let part = partURL, target = modelURL
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var lastStep = -1
            let outcome = ModelStore.verifyAndInstall(part: part, target: target, expectedSize: model.expectedSize,
                                                      expectedSHA256: model.expectedSHA256) { done, total in
                let step = total > 0 ? Int(Double(done) / Double(total) * 50) : 0   // alle 2 %
                guard step != lastStep else { return }
                lastStep = step
                DispatchQueue.main.async {
                    guard let self = self, self.state == .verifying else { return }
                    self.verifyProgress = (done, total)
                    self.onChange?()
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.verifyProgress = nil
                self.state = outcome
                self.downloadEnded()
            }
        }
    }

    /// Prüft die geladene Teil-Datei (Größe, SHA-256) und übernimmt sie erst danach – atomar per `rename(2)`.
    /// Ein schon vorhandenes Modell bleibt bis zum erfolgreichen Ersatz unangetastet und wird in einem Schritt ersetzt;
    /// schlägt die Prüfung oder das Umbenennen fehl, bleibt es unverändert liegen. `rename` tauscht nur den Verzeichniseintrag
    /// im eigenen Modell-Ordner und schreibt nie in eine andere Datei.
    static func verifyAndInstall(part: URL, target: URL, expectedSize: Int64, expectedSHA256: String,
                                 progress: ((Int64, Int64) -> Void)? = nil) -> State {
        let size = fileSize(part) ?? -1
        if size != expectedSize {
            try? FileManager.default.removeItem(at: part)
            return .failed(L10n.f("Die geladene Datei ist unvollständig (%@ statt %@ Bytes)", "\(size)", "\(expectedSize)"))
        }
        if sha256(of: part, progress: progress.map { p in { done in p(done, expectedSize) } }) != expectedSHA256 {
            try? FileManager.default.removeItem(at: part)
            return .failed(L10n.t("Die Prüfsumme der geladenen Datei stimmt nicht. Datei verworfen."))
        }
        if rename(part.path, target.path) != 0 {
            let reason = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: part)
            return .failed(L10n.f("Das Modell kann nicht abgelegt werden: %@", reason))
        }
        return .ready
    }

    /// SHA-256 streamend in 4-MB-Blöcken (die Datei ist 1,6 GB groß).
    static func sha256(of url: URL, progress: ((Int64) -> Void)? = nil) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var done: Int64 = 0
        while true {
            let chunk = autoreleasepool { handle.readData(ofLength: 4 * 1_048_576) }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            done += Int64(chunk.count)
            progress?(done)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
