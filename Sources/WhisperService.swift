import Foundation

/// Eigener whisper-server von Superbubble: eigenes Process-Objekt, eigener Loopback-Port 18974.
/// Regeln: nie den Port des Originals (18971) oder der bisherigen Lab-App (18972), nie einen fremden Server übernehmen oder beenden,
/// kein Start beim App-Start (nur wenn wirklich diktiert wird), begrenzte Wiederholungen.
/// Die Engine kommt aus dem eigenen App-Bundle (`Contents/MacOS/whisper-server`), nicht aus Homebrew.
final class WhisperService {
    enum State: Equatable {
        case stopped
        case starting
        case ready
        case failed(String)

        var label: String {
            switch self {
            case .stopped: return L10n.t("aus")
            case .starting: return L10n.t("startet (Modell wird geladen)")
            case .ready: return L10n.t("bereit")
            case .failed(let m): return L10n.f("Fehler: %@", L10n.display(m))
            }
        }
    }

    struct WhisperError: Error, CustomStringConvertible {
        let description: String
        var cancelled = false
        /// Der erkannte Text war auch ohne Fenster-Kontext eine Wiederholungsschleife und wurde verworfen (`loopGuard`).
        var repetitionLoop = false
        /// Nur für den fehlgeschlagenen History-Eintrag, niemals automatisch einfügen.
        var partialText: String? = nil

        /// Fehlerfall „Schleife in beiden Läufen“: der Aufrufer liefert nichts aus, die Aufnahme bleibt erhalten.
        static var repetitionLoopDetected: WhisperError {
            WhisperError(description: L10n.t("Die Erkennung lief in eine Wiederholungsschleife, der Text wurde verworfen"), repetitionLoop: true)
        }
    }

    static let port = 18974
    static let originalPort = 18971
    /// Port der bisherigen Lab-App („Bubblehead Lab“), die parallel laufen kann.
    static let legacyLabPort = 18972
    /// Höchstens 180 s für das Laden des Modells (langsame Platte, wenig RAM), dann klarer Fehler statt Endlosschleife.
    private static let maxReadinessAttempts = 360

    private(set) var state: State = .stopped { didSet { if state != oldValue { onStateChange?() } } }
    private var process: Process?
    private var vadTrace: VADTrace?
    // Nur die App wählt anhand des ModelStore. Die Dienstprüfungen bleiben unabhängig davon.
    var usesCohere: () -> Bool = { false }
    private var cohereSession: String?
    private var runningModelPath: String?
    private var readinessAttempts = 0
    private var waiters: [(WhisperError?) -> Void] = []
    private var terminatedByUs = false
    private var restartAfterExit = false
    private var restartPending = false
    private var recoveryID: UUID?
    private let signalOrphan: (pid_t, Int32) -> Int32
    private var currentTask: URLSessionDataTask?
    /// Der eine laufende Transkriptionsauftrag: Kennung und sein Abschluss. Der Abschluss läuft höchstens einmal.
    private var activeJob = 0
    private var jobCounter = 0
    private var activeFinish: ((Swift.Result<Transcription, WhisperError>) -> Void)?
    /// true, solange `transcribeWithLanguage` den bisherigen Auftrag ablöst. In dieser Zeit läuft dessen Abbruch-Callback
    /// synchron; ein Auftrag, der von dort aus gestartet wird, darf nie aktiv werden (der ablösende Auftrag setzt sich danach ein).
    private var replacingJob = false
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.timeoutIntervalForResource = 24 * 3600
        return URLSession(configuration: c)
    }()
    private let modelPathProvider: () -> String?
    private let engineOverride: String?
    private let vadModelOverride: String?
    private let promptProvider: (() -> String?)?
    /// Port dieser Instanz. Die App benutzt immer `WhisperService.port` (18974); ein anderer Wert ist nur für isolierte Dienstprüfungen.
    let port: Int

    var onStateChange: (() -> Void)?
    /// Diktier-Sprache je Anfrage (App: gespeicherte Einstellung). Gemessen an whisper-server v1.9.5 (siehe README/Bericht):
    /// das Formularfeld `language` in `POST /inference` gilt genau für diese eine Anfrage und überstimmt `-l`; danach gilt wieder
    /// die Startsprache. Deshalb wird es bei JEDER Anfrage mitgeschickt: ein Sprachwechsel braucht keinen Server-Neustart.
    var languageProvider: () -> DictationLanguage = { .standard }
    /// Bevorzugte Systemsprachen für den Kurzdiktat-Schutz (`DictationLanguage.effectiveForInference`), austauschbar für Prüfungen.
    var preferredLanguagesProvider: () -> [String] = { Locale.preferredLanguages }
    /// Schleifen-Wächter (App: `TranscriptGuard.verdict`). Bekommt den erkannten Text fortlaufend und ohne
    /// Schrei-Großschreibung, dazu die ursprünglichen Einheiten der Engine (`guardUnits`: Rohtext-Zeilen und Segment-Texte),
    /// ob die Anfrage ohne Fenster-Kontext lief (`max_context=0`), den Text des ersten Laufs und ob Cohere antwortete.
    /// nil = der Text gilt; sonst ein Kurzbefund ohne Diktatinhalt (nur er geht ins Protokoll). Meldet der Wächter eine
    /// Schleife, rechnet der Auftrag dieselbe Aufnahme genau einmal ohne Fenster-Kontext nach; bleibt die Schleife oder
    /// bleibt der Zweitlauf ohne Text, endet er mit `WhisperError.repetitionLoopDetected`. Ohne Wächter (nil) läuft jeder
    /// Auftrag genau einmal.
    var loopGuard: ((_ text: String, _ units: [[String]], _ contextFree: Bool, _ firstPass: String?, _ cohere: Bool) -> String?)?
    var processID: Int32? { (process?.isRunning ?? false) ? process?.processIdentifier : nil }
    var isProcessRunning: Bool { process?.isRunning ?? false }

    /// - Parameters:
    ///   - modelPathProvider: liefert den Pfad des geprüften Modells oder nil.
    ///   - engineOverride: nur für Entwicklungs-/Testläufe (`--engine <pfad>`); im Paket nil.
    ///   - vadModelOverride: nur für kompilierte Dienstprüfungen; im Nutzerbetrieb immer nil = Modell aus dem eigenen Bundle.
    ///   - promptProvider: liefert optionalen Hinweis-Prompt für Fachbegriffe und Eigennamen.
    init(modelPathProvider: @escaping () -> String?, engineOverride: String?, port: Int = WhisperService.port, vadModelOverride: String? = nil, promptProvider: (() -> String?)? = nil,
         signalOrphan: @escaping (pid_t, Int32) -> Int32 = Darwin.kill) {
        self.modelPathProvider = modelPathProvider
        self.engineOverride = engineOverride
        self.vadModelOverride = vadModelOverride
        self.promptProvider = promptProvider
        self.signalOrphan = signalOrphan
        self.port = port
    }

    /// Pfad der Engine: ausdrücklicher Test-Schalter oder die im Bundle mitgelieferte Datei. Kein stiller Rückfall auf Homebrew.
    var enginePath: String? {
        if let o = engineOverride { return FileManager.default.isExecutableFile(atPath: o) ? o : nil }
        guard let url = Bundle.main.url(forAuxiliaryExecutable: usesCohere() ? "cohere-server" : "whisper-server"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url.path
    }

    /// Silero-VAD v6.2.0 (ggml, MIT) liegt im Bundle; Größe laut Resources/ggml-silero-v6.2.0.HERKUNFT.txt.
    static let vadModelName = "ggml-silero-v6.2.0"
    static let vadModelSize = 885098

    /// Pfad des geprüften VAD-Modells: ausdrücklicher Test-Pfad oder die Datei im Bundle. Kein Rückfall auf andere Orte.
    /// nil, wenn die Datei fehlt oder nicht die erwartete Größe hat.
    var vadModelPath: String? {
        let path: String
        if let o = vadModelOverride { path = o }
        else if let url = Bundle.main.url(forResource: WhisperService.vadModelName, withExtension: "bin") { path = url.path }
        else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue
        return size == WhisperService.vadModelSize ? path : nil
    }

    static var threadCount: Int { min(8, max(4, ProcessInfo.processInfo.activeProcessorCount - 2)) }

    /// true, wenn auf 127.0.0.1:port bereits jemand lauscht.
    static func isLoopbackPortInUse(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        // Auch bei voller Listen-Warteschlange bleibt die Prüfung zeitlich begrenzt.
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return true }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if rc == 0 { return true }
        guard errno == EINPROGRESS else { return errno != ECONNREFUSED }
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&descriptor, 1, 10) > 0 else { return true }
        var error: Int32 = 0, length = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) != 0 || error != ECONNREFUSED
    }

    /// Startet den eigenen Server, falls nötig, und meldet Bereitschaft (nil) oder einen Fehler.
    func ensureRunning(_ completion: @escaping (WhisperError?) -> Void) {
        precondition(Thread.isMainThread)
        guard let model = modelPathProvider() else {
            restartAfterExit = false
            restartPending = false
            terminateOwnProcess()
            waiters.append(completion)
            fail(L10n.t("Das Sprachmodell fehlt. Bitte in den Einstellungen laden."))
            return
        }
        if state == .ready, isProcessRunning, !terminatedByUs, runningModelPath == model {
            completion(nil)
            return
        }
        waiters.append(completion)
        if state == .starting, isProcessRunning, !terminatedByUs, runningModelPath == model { return }
        if restartPending || recoveryID != nil { return }
        if isProcessRunning, terminatedByUs || runningModelPath != model {
            restartAfterExit = true
            if !terminatedByUs { terminateOwnProcess() }
            return
        }
        launchProcess()
    }

    private func launchProcess(allowRecovery: Bool = true) {
        guard !isProcessRunning else { return }
        guard port != WhisperService.originalPort, port != WhisperService.legacyLabPort else {
            fail(L10n.t("Interner Fehler: Port entspricht dem Port einer älteren Bubblehead-App")); return
        }
        guard let engine = enginePath else {
            fail(L10n.t("Die Sprach-Engine fehlt in dieser App (whisper-server nicht im App-Bundle)")); return
        }
        guard let model = modelPathProvider() else {
            fail(L10n.t("Das Sprachmodell fehlt. Bitte in den Einstellungen laden.")); return
        }
        guard let vadModel = vadModelPath else {
            fail(L10n.t("Das VAD-Modell (Sprachaktivität) fehlt oder ist beschädigt. Bitte die App neu installieren.")); return
        }
        if WhisperService.isLoopbackPortInUse(port) {
            let paths = allowRecovery ? recoveryEnginePaths(engine) : []
            if !paths.isEmpty {
                recoverOrphans(engines: paths)
            } else {
                fail(portInUseMessage)
            }
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: engine)
        cohereSession = usesCohere() ? UUID().uuidString : nil
        if let key = cohereSession {
            proc.environment = ProcessInfo.processInfo.environment.merging(["SUPERBUBBLE_SESSION": key]) { _, new in new }
            proc.arguments = ["-m", model, "-vm", vadModel, "--host", "127.0.0.1", "--port", String(port)]
        } else {
            proc.arguments = WhisperService.serverArguments(model: model, threads: WhisperService.threadCount, port: port,
                                                            vadModel: vadModel, language: languageProvider())
        }
        proc.standardOutput = FileHandle.nullDevice
        let stderr = Pipe()
        let trace = cohereSession == nil ? VADTrace(reader: stderr.fileHandleForReading) : nil
        if cohereSession == nil, trace != nil { proc.standardError = stderr } else { proc.standardError = FileHandle.nullDevice }
        proc.terminationHandler = { [weak self] p in
            DispatchQueue.main.async { self?.processDidExit(p) }
        }
        terminatedByUs = false
        do {
            try proc.run()
        } catch {
            fail(L10n.f("Die Sprach-Engine startet nicht: %@", error.localizedDescription))
            return
        }
        process = proc
        vadTrace = trace
        runningModelPath = model
        readinessAttempts = 0
        state = .starting
        pollReadiness(for: proc)
    }

    var portInUseMessage: String { L10n.f("Port %@ ist von einem anderen Programm belegt", String(port)) }

    static func bundledEnginePath(_ name: String, in bundle: URL) -> String? {
        let url = bundle.resolvingSymlinksInPath().appendingPathComponent("Contents/MacOS/" + name)
        guard url.resolvingSymlinksInPath().path == url.path else { return nil }
        return url.path
    }

    // Im Paket zählen beide eingebetteten Engines, auch die des vorher gewählten Modells.
    private func recoveryEnginePaths(_ engine: String) -> [String] {
        let bundled = ["whisper-server", "cohere-server"].compactMap {
            Self.bundledEnginePath($0, in: Bundle.main.bundleURL)
        }
        let path = URL(fileURLWithPath: engine).resolvingSymlinksInPath().path
        if bundled.contains(path) { return bundled }
        // Entwicklertests dürfen zusätzlich ihr isoliertes Programm im temporären Verzeichnis verwenden.
        guard engineOverride != nil, !path.split(separator: "/").contains(where: { $0.hasSuffix(".app") }) else { return [] }
        let roots = [URL(fileURLWithPath: "/tmp"), FileManager.default.temporaryDirectory]
        return roots.contains { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") } ? [path] : []
    }

    struct OrphanSnapshot: Equatable {
        var pid: pid_t
        var uid: uid_t
        var parent: pid_t
        var startSeconds: UInt64
        var startMicros: UInt64
        var path: String
        var arguments: [String]  // ohne argv[0] und Umgebung

        func matches(engine: String, port: Int) -> Bool {
            guard pid > 1, pid != getpid(), uid == getuid(), parent == 1, path == engine,
                  (1...65535).contains(port), port != originalPort, port != legacyLabPort else { return false }
            func hasSinglePair(_ option: String, _ value: String) -> Bool {
                guard let i = arguments.firstIndex(of: option), i + 1 < arguments.count,
                      arguments[i + 1] == value, arguments.lastIndex(of: option) == i else { return false }
                return !arguments.contains { $0.hasPrefix(option + "=") }
            }
            return hasSinglePair("--host", "127.0.0.1") && hasSinglePair("--port", String(port))
        }
    }

    private static let maxArgumentBytes: Int = {
        var limit: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.argmax", &limit, &size, nil, 0) == 0 ? Int(limit) : 0
    }()

    private static func arguments(of pid: pid_t) -> [String]? {
        guard maxArgumentBytes > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var bytes = [UInt8](repeating: 0, count: maxArgumentBytes), size = bytes.count
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc > 0, argc < size,
              let endOfPath = bytes[MemoryLayout<Int32>.size..<size].firstIndex(of: 0) else { return nil }
        var start = endOfPath
        while start < size && bytes[start] == 0 { start += 1 }
        var result: [String] = []
        for i in 0..<argc {
            guard start < size, let end = bytes[start..<size].firstIndex(of: 0),
                  let argument = String(bytes: bytes[start..<end], encoding: .utf8) else { return nil }
            if i > 0 { result.append(argument) }
            start = end + 1
        }
        return result
    }

    private static func orphan(_ pid: pid_t, engine: String, port: Int) -> OrphanSnapshot? {
        guard pid > 1, pid != getpid() else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_pid == UInt32(pid),
              info.pbi_uid == getuid(), info.pbi_ppid == 1 else { return nil }
        var pathBytes = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &pathBytes, UInt32(pathBytes.count)) > 0 else { return nil }
        let path = String(cString: pathBytes)
        guard (path as NSString).lastPathComponent == (engine as NSString).lastPathComponent,
              URL(fileURLWithPath: path).resolvingSymlinksInPath().path == engine,
              let args = arguments(of: pid) else { return nil }
        let candidate = OrphanSnapshot(pid: pid, uid: info.pbi_uid, parent: pid_t(info.pbi_ppid),
                                       startSeconds: info.pbi_start_tvsec, startMicros: info.pbi_start_tvusec,
                                       path: engine, arguments: args)
        return candidate.matches(engine: engine, port: port) ? candidate : nil
    }

    static func orphans(engine: String, port: Int) -> [OrphanSnapshot] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 128)
        let bytes = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let found = proc_listallpids(&pids, bytes)
        return pids.prefix(max(0, Int(found))).compactMap { orphan($0, engine: engine, port: port) }
    }

    static func signalOrphanIfCurrent(_ candidate: OrphanSnapshot, port: Int,
                                      signal: (pid_t, Int32) -> Int32 = Darwin.kill) -> Bool {
        // PID-Recycling und exec zwischen Suche und Signal ausschließen, soweit Darwin dies zulässt.
        guard orphan(candidate.pid, engine: candidate.path, port: port) == candidate else { return false }
        return signal(candidate.pid, SIGTERM) == 0
    }

    private func recoverOrphans(engines: [String]) {
        let id = UUID(), port = self.port
        recoveryID = id
        state = .starting
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let candidates = engines.flatMap { Self.orphans(engine: $0, port: port) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.recoveryID == id else { return }
                var signalled = false
                for candidate in candidates {
                    if Self.signalOrphanIfCurrent(candidate, port: port, signal: self.signalOrphan) { signalled = true }
                }
                guard signalled else { self.fail(self.portInUseMessage); return }
                self.waitForPort(id: id, deadline: .now() + 2.5)
            }
        }
    }

    private func waitForPort(id: UUID, deadline: DispatchTime) {
        guard recoveryID == id else { return }
        if !Self.isLoopbackPortInUse(port) {
            recoveryID = nil
            launchProcess(allowRecovery: false)
        } else if DispatchTime.now() >= deadline {
            fail(portInUseMessage)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.waitForPort(id: id, deadline: deadline)
            }
        }
    }

    /// Startargumente der Engine. `-l` = Diktier-Sprache beim Start (`auto` = erkennen); maßgeblich ist trotzdem das Feld
    /// `language` jeder Anfrage (siehe `inferenceFields`).
    static func serverArguments(model: String, threads: Int, port: Int, vadModel: String, language: DictationLanguage) -> [String] {
        [
            "-m", model,
            "-l", language.whisperCode,
            "-t", "\(threads)",
            "--host", "127.0.0.1",
            "--port", "\(port)",
            // LAB: bewusst OHNE "-nt" (keine Zeitmarken) des Originals. Ohne Zeitmarken springt whisper.cpp in festen
            // 30-s-Fenstern weiter und verliert bei längeren Diktaten Text an den Fenstergrenzen (am 17.11.2026 gemessen).
            "-sns",
            // Silero-VAD der Engine: schneidet vor Whisper die Sprachsegmente aus. Ohne Sprache ist der Text leer
            // (Whisper erfand sonst bei kurzen Geräuschen in stiller Aufnahme Wörter). Schwellen: `softVADParameters`.
            "--vad", "-vm", vadModel
        ] + softVADParameters.flatMap { [$0.flag, $0.value] }
    }

    /// Weiche Silero-VAD-Schwellen für kurze Wörter und leise Einsätze.
    ///   -vt   Sprachschwelle (Standard 0,50): niedriger = auch leise Einsätze zählen als Sprache
    ///   -vspd kürzeste Sprachdauer in ms (Standard 250): kurze Wörter bleiben
    ///   -vsd  Mindest-Stille in ms, die Segmente trennt (Standard 100): kurze Pausen zerschneiden Sätze nicht mehr
    ///   -vo   Überlappung zwischen Segmenten in Sekunden (Standard 0,10)
    ///   -vp   Speech-Padding in ms (Standard 30): 200 ms erhalten leise Anlaute. Bei 250 ms ordnete Whisper in
    ///         einigen Übergängen noch ein Schreiwort der Pause zu. ShoutText rechnet die Token-Zeiten je VAD-Block zurück.
    static let softVADParameters: [(flag: String, value: String)] = [
        ("-vt", "0.35"), ("-vspd", "100"), ("-vsd", "450"), ("-vo", "0.15"), ("-vp", "200")
    ]

    /// Formularfelder einer `/inference`-Anfrage (ohne die Audiodatei), in dieser Reihenfolge.
    /// Mit `verbose_json` bricht whisper-server Segmente nach etwa 60 Zeichen um, ohne `split_on_word` mitten im Wort
    /// (am 27.11.2026 gemessen: `" …Autistin anger"` + `"annt kam."`). Deshalb dort immer `split_on_word=true`.
    ///
    /// Fenster-Kontext: whisper.cpp reicht den Text jedes 30-s-Fensters als Kontext ins nächste weiter. Daran kippte ein
    /// langes Diktat in eine Wiederholungsschleife (am 10.12.2026 gemessen). Deshalb:
    ///   `window_context=false`  bei jeder Anfrage. Die eigene Engine behält damit den Wörterbuch-Hinweis in jedem Fenster
    ///                           und gibt keinen erkannten Text weiter; eine Engine ohne dieses Feld ignoriert es.
    ///   `max_context=0`         ohne Wörterbuch-Hinweis und im Zweitlauf (`disableContext`): gar kein Kontext. Das wirkt
    ///                           in jeder Engine und hat Vorrang; ein mitgeschickter Hinweis bleibt dann ohne Wirkung.
    static func inferenceFields(language: DictationLanguage, wantsShout: Bool, prompt: String?,
                                disableContext: Bool = false) -> [(name: String, value: String)] {
        var f: [(name: String, value: String)] = [("temperature", "0.0"), ("response_format", wantsShout ? "verbose_json" : "json"),
                                                  ("language", language.whisperCode)]
        if wantsShout { f.append(("split_on_word", "true")) }
        let p = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !p.isEmpty { f.append(("prompt", p)) }
        f.append(("window_context", "false"))
        if p.isEmpty || disableContext { f.append(("max_context", "0")) }
        return f
    }

    /// true, wenn diese Felder den Fenster-Kontext ganz abschalten (`max_context=0`).
    static func isContextFree(_ fields: [(name: String, value: String)]) -> Bool {
        fields.contains { $0.name == "max_context" && $0.value == "0" }
    }

    /// Sprache, die eine Anfrage für eine Aufnahme dieser Länge bekommt. Kurzdiktat-Schutz: bei „Automatisch“ und einer
    /// Aufnahme unter 2 s die Systemsprache (sonst wurde ein kurzes „Ja“ als Englisch erkannt und zu „Yeah.“).
    func effectiveLanguage(audioSeconds: Double) -> DictationLanguage {
        let chosen = languageProvider()
        if usesCohere() { return chosen }
        return DictationLanguage.effectiveForInference(selected: chosen, audioSeconds: audioSeconds,
                                                preferredLanguages: preferredLanguagesProvider())
    }

    /// Formularfelder einer konkreten Anfrage in genau dieser Sprache. `disableContext`: Zweitlauf ohne Fenster-Kontext.
    func requestFields(language: DictationLanguage, wantsShout: Bool, disableContext: Bool = false) -> [(name: String, value: String)] {
        WhisperService.inferenceFields(language: language, wantsShout: wantsShout, prompt: usesCohere() ? nil : promptProvider?(), disableContext: disableContext)
    }

    /// Ergebnis einer Transkription: Text und die Sprache, die genau diese Anfrage an die Engine geschickt hat.
    struct Transcription: Equatable {
        let text: String
        let language: DictationLanguage
        /// true: der Text stammt aus dem Zweitlauf nach einer erkannten Wiederholungsschleife. Die Aufnahme enthält dann
        /// Sprache. Behält der Aufrufer keinen verwertbaren Text, darf er sie nicht wie eine stille Aufnahme verwerfen.
        var afterLoop = false
    }

    /// Ursprüngliche Einheiten einer Engine-Antwort für den Schleifen-Wächter, je Quelle eine Folge: die Zeilen des
    /// Rohtexts (die Engine schreibt je Segment eine Zeile) und, bei `verbose_json`, die Texte der Segmente. Im
    /// fortlaufenden Text (`ShoutText.plainText`) sind diese Grenzen nicht mehr zu sehen.
    static func guardUnits(json: [String: Any]) -> [[String]] {
        var units: [[String]] = []
        if let text = json["text"] as? String { units.append(text.split(whereSeparator: \.isNewline).map(String.init)) }
        if let segments = json["segments"] as? [[String: Any]] { units.append(segments.compactMap { $0["text"] as? String }) }
        return units
    }

    /// true, wenn der Text mindestens einen Buchstaben oder eine Ziffer enthält.
    static func hasWords(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains)
    }

    private func pollReadiness(for proc: Process) {
        guard process === proc, proc.isRunning, state == .starting else { return }
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!)
        req.timeoutInterval = 0.6
        session.dataTask(with: req) { [weak self] _, response, error in
            DispatchQueue.main.async {
                guard let self = self, self.process === proc, self.state == .starting else { return }
                if error == nil, let http = response as? HTTPURLResponse, proc.isRunning,
                   self.cohereSession == nil || http.value(forHTTPHeaderField: "X-Superbubble-Session") == self.cohereSession {
                    self.state = .ready
                    self.flushWaiters(nil)
                    return
                }
                self.readinessAttempts += 1
                if self.readinessAttempts >= WhisperService.maxReadinessAttempts {
                    self.terminateOwnProcess()
                    self.fail(L10n.f("Das Sprachmodell war nach %d s noch nicht geladen", WhisperService.maxReadinessAttempts / 2))
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.pollReadiness(for: proc)
                }
            }
        }.resume()
    }

    private func processDidExit(_ p: Process) {
        guard process === p else { return }
        process = nil
        vadTrace = nil
        runningModelPath = nil
        if restartAfterExit {
            restartAfterExit = false
            restartPending = true
            state = .stopped
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self = self, self.restartPending else { return }
                self.restartPending = false
                guard !self.waiters.isEmpty else { return }
                self.launchProcess()
            }
            return
        }
        if terminatedByUs {
            if case .failed = state {} else { state = .stopped }
            flushWaiters(WhisperError(description: L10n.t("Die Sprach-Engine wurde beendet")))
        } else {
            fail(L10n.f("Die Sprach-Engine hat sich beendet (Status %d)", Int(p.terminationStatus)))
        }
    }

    private func fail(_ message: String) {
        recoveryID = nil
        state = .failed(message)
        flushWaiters(WhisperError(description: message))
    }

    private func flushWaiters(_ error: WhisperError?) {
        let w = waiters
        waiters.removeAll()
        w.forEach { $0(error) }
    }

    private func terminateOwnProcess() {
        if let p = process, p.isRunning {
            terminatedByUs = true
            p.terminate()   // ausschließlich das eigene Process-Objekt
        }
    }

    /// Beendet NUR den vom Lab selbst gestarteten Server.
    func shutdown() {
        restartAfterExit = false
        restartPending = false
        cancelCurrent()
        terminateOwnProcess()
        if !isProcessRunning {
            flushWaiters(WhisperError(description: L10n.t("Die Sprach-Engine wurde beendet")))
        }
    }

    /// Wie `shutdown()` (nur der eigene Prozess, nie Port 18971 oder fremde Prozesse), wartet aber ohne den Main-Thread zu
    /// blockieren auf das bestätigte Ende des EIGENEN `Process`. Lebt er nach der halben Zeitgrenze noch, bekommt genau diese
    /// eigene, noch nicht abgeholte PID ein SIGKILL. `completion(true)`: keine eigene Engine läuft mehr (Port frei);
    /// `false`: nach `timeout` noch nicht beendet. Immer auf dem Main-Thread, genau einmal.
    func shutdownAndWait(timeout: TimeInterval = 4.0, completion: @escaping (Bool) -> Void) {
        precondition(Thread.isMainThread)
        let own = process
        shutdown()
        guard let p = own, p.isRunning else { completion(true); return }
        let pid = p.processIdentifier
        let start = DispatchTime.now()
        var killed = false
        func poll() {
            if !p.isRunning { completion(true); return }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
            if elapsed >= timeout { completion(false); return }
            if !killed && elapsed >= timeout / 2 {
                killed = true
                _ = kill(pid, SIGKILL)   // nur das eigene Process-Objekt (läuft noch, PID also noch nicht abgeholt)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { poll() }
        }
        poll()
    }

    /// Bricht den laufenden Transkriptionsauftrag ab – egal, ob er noch auf die Engine wartet (Modell lädt) oder die
    /// Inferenz schon läuft. Der Auftrag wird sofort und genau einmal als abgebrochen abgeschlossen; was danach noch von
    /// der Engine oder vom Netzwerk-Auftrag kommt, wird verworfen. Die Aufnahme bleibt beim Aufrufer erhalten.
    func cancelCurrent() {
        precondition(Thread.isMainThread)
        if recoveryID != nil {
            recoveryID = nil
            state = .stopped
            flushWaiters(WhisperError(description: L10n.t("Transkription abgebrochen"), cancelled: true))
            return
        }
        guard let finish = activeFinish else { return }
        // Erst die Netzwerk-Anfrage dieses Auftrags abbrechen, dann abschließen: nach dem Callback folgt hier nichts mehr,
        // ein darin gestarteter neuer Auftrag wird also nicht angefasst.
        currentTask?.cancel()
        finish(.failure(WhisperError(description: L10n.t("Transkription abgebrochen"), cancelled: true)))
    }

    /// Großzügige Obergrenze statt pauschaler 15 s: schwächere Macs brauchen länger. Der Nutzer kann jederzeit abbrechen.
    static func inferenceTimeout(audioSeconds: Double) -> TimeInterval {
        300 + 3 * max(0, audioSeconds)
    }

    /// Transkribiert eine WAV-Datei über den eigenen Server. Ergebnis immer auf dem Main-Thread, genau einmal.
    /// LAB: `shoutIntervals` (Schrei-Fenster der Aufnahme, Sekunden) nicht leer -> `verbose_json` anfordern und nur die
    /// gebrüllten Abschnitte GROSS schreiben (`ShoutText`). Leer -> exakt der bisherige Ablauf mit `json`.
    func transcribe(wavURL: URL, audioSeconds: Double, shoutIntervals: [ClosedRange<Double>] = [],
                    completion: @escaping (Swift.Result<String, WhisperError>) -> Void) {
        transcribeWithLanguage(wavURL: wavURL, audioSeconds: audioSeconds, shoutIntervals: shoutIntervals) { completion($0.map(\.text)) }
    }

    /// Wie `transcribe`, liefert zusätzlich die beim Aufbau der Anfrage festgelegte und gesendete Sprache dieses Auftrags
    /// (für die Füllwort-Bereinigung; kein erneutes Lesen der Einstellung nach der Antwort).
    func transcribeWithLanguage(wavURL: URL, audioSeconds: Double, shoutIntervals: [ClosedRange<Double>] = [],
                                completion: @escaping (Swift.Result<Transcription, WhisperError>) -> Void) {
        precondition(Thread.isMainThread)
        // Wiedereintritt: dieser Aufruf kommt aus dem Abbruch-Callback eines Auftrags, den ein anderer Aufruf gerade
        // ablöst (C löst A ab, der Callback von A startet B). C setzt sich gleich danach ein. B wird deshalb gar nicht
        // erst aktiv, schickt nichts an die Engine und wird im nächsten Durchlauf der Main-Queue genau einmal als
        // abgebrochen abgeschlossen. Der Abschluss läuft bewusst nicht verschachtelt: auch ein Aufrufer, der in jedem
        // Abbruch-Callback neu startet, erzeugt so keine Endlosschleife und keine endlose Rekursion.
        guard !replacingJob else {
            DispatchQueue.main.async {
                completion(.failure(WhisperError(description: L10n.t("Transkription abgebrochen"), cancelled: true)))
            }
            return
        }
        // Es gibt nur einen Auftrag zur selben Zeit. Sollte doch noch einer offen sein, wird er sauber abgeschlossen.
        // Sein Callback läuft hier synchron; erst danach wird der neue Auftrag eingesetzt.
        replacingJob = true
        cancelCurrent()
        replacingJob = false
        jobCounter += 1
        let job = jobCounter
        activeJob = job
        // Einziger Weg zum Abschluss dieses Auftrags. Gilt nur, solange er der aktive ist -> höchstens ein Aufruf,
        // und ein alter Auftrag kann nie den Abschluss eines neueren auslösen.
        let finish: (Swift.Result<Transcription, WhisperError>) -> Void = { [weak self] result in
            guard let self = self, self.activeJob == job else { return }
            self.activeJob = 0
            self.activeFinish = nil
            self.currentTask = nil
            completion(result)
        }
        activeFinish = finish

        ensureRunning { [weak self] error in
            // Wurde der Auftrag inzwischen abgebrochen (z. B. während das Modell lud), startet KEINE Inferenz mehr.
            guard let self = self, self.activeJob == job else { return }
            if let error = error { finish(.failure(error)); return }
            guard let audioData = try? Data(contentsOf: wavURL) else {
                finish(.failure(WhisperError(description: L10n.t("Die Aufnahme-Datei ist nicht lesbar")))); return
            }
            // Sprache genau einmal festlegen: sie geht in jede Anfrage dieses Auftrags und mit dem Ergebnis zurück.
            let language = self.effectiveLanguage(audioSeconds: audioSeconds)
            if self.cohereSession != nil && (language == .tr || language == .uk) {
                finish(.failure(WhisperError(description: L10n.t("Bitte wähle für Türkisch oder Ukrainisch ein Whisper-Modell."))))
                return
            }
            self.sendInference(job: job, audioData: audioData, audioSeconds: audioSeconds, shoutIntervals: shoutIntervals,
                               language: language, firstPass: nil, finish: finish)
        }
    }

    /// Schickt die Aufnahme des Auftrags `job` an die Engine und wertet die Antwort aus. `firstPass == nil`: erster Lauf.
    /// Sonst der Zweitlauf ohne Fenster-Kontext, `firstPass` ist der Text des ersten Laufs. Jede Anfrage hat ihren eigenen
    /// Dateinamen und ihre eigene VAD-Erwartung, damit der Zweitlauf nie die Zeitblöcke des ersten Laufs liest. Beide
    /// Anfragen hängen am selben Auftrag (`activeJob`, `currentTask`, `finish`): ein Abbruch trifft die gerade laufende.
    private func sendInference(job: Int, audioData: Data, audioSeconds: Double, shoutIntervals: [ClosedRange<Double>],
                               language: DictationLanguage, firstPass: String?,
                               finish: @escaping (Swift.Result<Transcription, WhisperError>) -> Void) {
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/inference")!)
        let cohere = cohereSession != nil
        if let key = cohereSession { request.setValue(key, forHTTPHeaderField: "X-Superbubble-Session") }
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = WhisperService.inferenceTimeout(audioSeconds: audioSeconds)

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        let wantsShout = !shoutIntervals.isEmpty
        let filename = wantsShout ? "\(boundary).wav" : "audio.wav"
        let trace = wantsShout ? vadTrace : nil
        trace?.expect(filename)
        let fields = requestFields(language: language, wantsShout: wantsShout, disableContext: firstPass != nil)
        let contextFree = WhisperService.isContextFree(fields)
        for f in fields {
            appendField(f.name, f.value)
        }
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let task = session.dataTask(with: request) { [weak self] data, response, error in
            // `plain` und `units`: der erkannte Text ohne Schrei-Großschreibung, fortlaufend und in den ursprünglichen
            // Einheiten der Engine. Beides nur für den Schleifen-Wächter.
            let result: Swift.Result<(transcription: Transcription, plain: String, units: [[String]]), WhisperError>
            if let error = error as NSError? {
                if error.code == NSURLErrorCancelled {
                    result = .failure(WhisperError(description: L10n.t("Transkription abgebrochen"), cancelled: true))
                } else if error.code == NSURLErrorTimedOut {
                    result = .failure(WhisperError(description: L10n.t("Die Transkription hat zu lange gedauert")))
                } else {
                    result = .failure(WhisperError(description: L10n.f("Transkription fehlgeschlagen: %@", error.localizedDescription)))
                }
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                if cohere && http.statusCode == 422 {
                    let partial = data.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }?["partial"]
                    result = .failure(WhisperError(description: L10n.t("Cohere konnte einen Abschnitt nicht vollständig erkennen. Wähle Whisper und versuche es erneut"),
                                                   partialText: partial.flatMap { WhisperService.hasWords($0) ? $0 : nil }))
                } else {
                    result = .failure(WhisperError(description: L10n.f("Die Sprach-Engine antwortet mit HTTP %d", http.statusCode)))
                }
            } else if let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let text = json["text"] as? String {
                // Die Engine liefert je Segment eine Zeile; für ein Diktat wird daraus fortlaufender Text.
                // LAB: mit Schrei-Fenstern die gebrüllten Abschnitte GROSS; nicht verwertbar -> unveränderter Text.
                let plain = ShoutText.plainText(text)
                let units = WhisperService.guardUnits(json: json)
                if wantsShout, let composed = ShoutText.compose(json: json, shout: shoutIntervals,
                        timeline: cohere ? .original : (trace?.timeline(for: filename) ?? .unavailable), wav: audioData) {
                    result = .success((Transcription(text: composed.text, language: language, afterLoop: firstPass != nil), plain, units))
                } else {
                    result = .success((Transcription(text: plain, language: language, afterLoop: firstPass != nil), plain, units))
                }
            } else {
                result = .failure(WhisperError(description: L10n.t("Die Antwort der Sprach-Engine ist nicht lesbar")))
            }
            DispatchQueue.main.async {
                // Abgebrochen oder von einem neueren Auftrag abgelöst: nichts mehr auswerten, keinen Zweitlauf starten.
                guard let self = self, self.activeJob == job else { return }
                switch result {
                case .failure(let error):
                    finish(.failure(error))
                case .success(let reply):
                    // Antwort nur gelten lassen, wenn der eigene Server die ganze Zeit lief.
                    guard self.isProcessRunning else {
                        finish(.failure(WhisperError(description: L10n.t("Die Sprach-Engine lief während der Transkription nicht mehr"))))
                        return
                    }
                    // Zweitlauf nach erkannter Schleife ohne ein einziges Wort: das ist keine stille Aufnahme (der erste
                    // Lauf hat Sprache gehört). Ein Erfolg mit leerem Text ließe den Aufrufer die Aufnahme verwerfen.
                    if firstPass != nil, !WhisperService.hasWords(reply.plain) {
                        NSLog("%@", "Superbubble: Zweitlauf ohne Fenster-Kontext blieb ohne Text, Aufnahme bleibt erhalten")
                        finish(.failure(.repetitionLoopDetected))
                        return
                    }
                    guard let finding = self.loopGuard?(reply.plain, reply.units, contextFree, firstPass, cohere) else {
                        finish(.success(reply.transcription))
                        return
                    }
                    if contextFree {
                        // Letzte Instanz: Schleifen-Text wird nie ausgeliefert.
                        NSLog("%@", "Superbubble: Wiederholungsschleife auch ohne Fenster-Kontext (\(finding)), Text verworfen")
                        finish(.failure(.repetitionLoopDetected))
                    } else {
                        NSLog("%@", "Superbubble: Wiederholungsschleife erkannt (\(finding)), Zweitlauf ohne Fenster-Kontext")
                        self.sendInference(job: job, audioData: audioData, audioSeconds: audioSeconds, shoutIntervals: shoutIntervals,
                                           language: language, firstPass: reply.plain, finish: finish)
                    }
                }
            }
        }
        currentTask = task
        task.resume()
    }
}

/// v1.9.5 liefert die VAD-Zuordnung auf stderr, während die HTTP-Antwort nur die verdichteten Wortzeiten enthält.
/// Die laufend geleerte Pipe speichert ausschließlich die Zeitblöcke der erwarteten Anfrage im Speicher.
private final class VADTrace {
    private let queue = DispatchQueue(label: "Superbubble.WhisperVADTrace")
    private let source: DispatchSourceRead
    private let fd: Int32
    private var pending = Data()
    private var parser = WhisperVADTraceParser()

    init?(reader: FileHandle) {
        fd = reader.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { try? reader.close() }
        source.resume()
    }

    deinit { source.cancel() }

    func expect(_ filename: String) {
        queue.sync { parser = WhisperVADTraceParser(filename: filename) }
    }

    func timeline(for filename: String) -> ShoutText.Timeline {
        queue.sync {
            // stderr wird vor dem HTTP-Reply geschrieben. Hier auch die Bytes lesen, deren Read-Event noch aussteht.
            drain()
            return parser.takeTimeline(for: filename)
        }
    }

    private func drain() {
        guard !source.isCancelled else { return }
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count == 0 { source.cancel(); return }
            if count < 0 {
                if errno == EINTR { continue }
                if errno != EAGAIN && errno != EWOULDBLOCK { source.cancel() }
                return
            }
            // Nur eine unvollständige Zeile aufbewahren. Fremde Diagnosezeilen werden weder ausgegeben noch gespeichert.
            var start = 0
            for i in 0..<count where buffer[i] == 10 {
                pending.append(contentsOf: buffer[start..<i])
                parser.consume(String(decoding: pending, as: UTF8.self))
                pending.removeAll(keepingCapacity: true)
                start = i + 1
            }
            pending.append(contentsOf: buffer[start..<count])
            if pending.count > 8192 { pending.removeAll(keepingCapacity: true) }
        }
    }
}

/// stdout bleibt verworfen. Die "processing"-Zeile auf stderr enthält den Multipart-Dateinamen und steht unter
/// dem Inferenz-Mutex vor den Silero-Zeilen. Damit kann eine abgebrochene Anfrage keinen späteren Auftrag verschieben.
struct WhisperVADTraceParser {
    private let filename: String?
    private var capturing = false
    private var expectedCount: Int?
    private var spans: [ShoutText.VADSpan] = []
    private var complete = false

    init(filename: String? = nil) { self.filename = filename }

    mutating func consume(_ line: String) {
        guard let filename, !complete else { return }
        if let start = line.range(of: ": processing '"),
           let end = line[start.upperBound...].firstIndex(of: "'") {
            capturing = line[start.upperBound..<end] == filename
            return
        }
        guard capturing else { return }
        let countPrefix = "whisper_vad: detected "
        let spanPrefix = "whisper_vad: vad_segment_info: "
        if line.hasPrefix(countPrefix) {
            expectedCount = line.dropFirst(countPrefix.count).split(separator: " ").first.flatMap { Int($0) }
        } else if line.hasPrefix(spanPrefix) {
            let fields = line.dropFirst(spanPrefix.count).split(separator: ", ")
            let keys = ["orig_start: ", "orig_end: ", "vad_start: ", "vad_end: "]
            let values = zip(fields, keys).compactMap { field, key in
                field.hasPrefix(key) ? Double(field.dropFirst(key.count)) : nil
            }
            guard fields.count == keys.count, values.count == keys.count, values.allSatisfy({ $0.isFinite && $0 >= 0 }),
                  values[0] < values[1], values[2] < values[3],
                  values[0] >= (spans.last?.original.upperBound ?? 0),
                  values[2] >= (spans.last?.processed.upperBound ?? 0) else { capturing = false; return }
            spans.append(.init(original: values[0]...values[1], processed: values[2]...values[3]))
        } else if line.hasPrefix("whisper_vad: Created time mapping table with ") {
            complete = expectedCount == spans.count && !spans.isEmpty && spans.first?.processed.lowerBound == 0
            capturing = false
        }
    }

    mutating func takeTimeline(for filename: String) -> ShoutText.Timeline {
        guard self.filename == filename else { return .unavailable }
        let timeline: ShoutText.Timeline = complete ? .silero(spans) : .unavailable
        self = WhisperVADTraceParser()
        return timeline
    }
}
