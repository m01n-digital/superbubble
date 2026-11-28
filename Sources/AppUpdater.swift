import Foundation
import CryptoKit
import Security

// Nativer Ein-Klick-Selbst-Updater (Stufe 2): 0 WebKit, 0 Fremdbibliotheken, nur Foundation, CryptoKit und Security.
//
// Ablauf und Prüfkette (jede Stufe bricht bei Abweichung sofort ab und hinterlässt nichts):
//   1. `latest.json` + `latest.json.sig` nur über HTTPS von exakt `superbubble.m01n.com/updates/` (Weiterleitungen nur
//      innerhalb derselben Regeln), ephemere Sitzung ohne Cookies/Cache, neutraler User-Agent, harte Größenlimits.
//   2. Ed25519-Signatur über die unveränderten Rohbytes von `latest.json` VOR dem Parsen. Passt das Paar nicht (Übergang
//      zwischen den beiden Server-Umbenennungen), wird es nach kurzer Pause genau einmal frisch geladen.
//   3. Schema, Bundle-ID, Build strikt größer, macOS-Mindestversion, Download-URL, SHA-256-Format, Größe.
//   4. Streaming-Download (Adresse exakt an den Archivnamen aus dem Manifest gebunden, auch bei Weiterleitungen) in einen
//      privaten 0700-Ordner (O_EXCL|O_NOFOLLOW), laufend Größe und SHA-256.
//   5. ZIP-Verzeichnis VOR dem Entpacken prüfen (Einträge, entpackte Größe, Pfade), dann `/usr/bin/ditto`, danach lstat-Walk:
//      genau eine `Superbubble.app`, keine verschachtelten Apps, kein Link nach draußen, keine Sonderdateien, kein setuid/setgid.
//   6. Apple-Codesignatur (Security.framework, festes Requirement mit Team-ID, Hardened Runtime) und Info.plist.
//   7. Tausch per `renamex_np(RENAME_SWAP)` auf demselben Volume durch das NEUE Binary im Modus `--apply-update`, nachdem
//      sich die alte Instanz beendet hat. Der Helfer prüft vor UND nach dem Warten alles erneut (inkl. Apple-Signatur,
//      neuerem Build und unveränderter Ordner-Identität).

// MARK: - Manifest

struct UpdateManifest: Codable, Equatable {
    struct Notes: Codable, Equatable {
        var de: String
        var en: String
    }
    var schemaVersion: Int
    var bundleId: String
    var version: String
    var build: Int
    var minOS: String
    var publishedAt: String
    var url: String
    var sha256: String
    var size: Int64
    var notes: Notes

    /// Release-Notes in der Sprache der App-Oberfläche.
    func localizedNotes(_ language: L10n.Language = L10n.current) -> String {
        (language == .de ? notes.de : notes.en).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Einziger erlaubter Dateiname des Archivs zu diesem Manifest.
    var archiveFileName: String { "Superbubble-\(version)-build\(build)-arm64.zip" }
}

// MARK: - Fehler

enum UpdateError: Error, Equatable {
    case network(String)
    case httpStatus(Int)
    case blockedURL
    case tooLarge
    case badSignature
    case badManifest(String)
    case wrongBundle
    case notNewer
    case osTooOld(String)
    case sizeMismatch
    case hashMismatch
    case unpack(String)
    case unsafeArchive(String)
    case codeSignature(String)
    case bundleInfo(String)
    case staging(String)
    case notInstallable
    case engineRunning
    case busy(String)
    case cancelled

    /// Meldung für die Oberfläche (aktuelle App-Sprache). Technische Einzelheiten stehen zusätzlich im Protokoll.
    var message: String {
        switch self {
        case .network(let why): return L10n.f("Update-Server nicht erreichbar (%@).", why)
        case .httpStatus(let code): return L10n.f("Update-Server antwortet mit Fehler %d.", code)
        case .blockedURL: return L10n.t("Update abgelehnt: unerwartete Adresse oder Weiterleitung.")
        case .tooLarge: return L10n.t("Update abgelehnt: Die Datei ist größer als erlaubt.")
        case .badSignature: return L10n.t("Update abgelehnt: Die Signatur des Update-Hinweises ist ungültig.")
        case .badManifest(let field): return L10n.f("Update abgelehnt: Der Update-Hinweis ist fehlerhaft (%@).", field)
        case .wrongBundle: return L10n.t("Update abgelehnt: Das Update gehört nicht zu Superbubble.")
        case .notNewer: return L10n.t("Update abgelehnt: Die angebotene Version ist nicht neuer.")
        case .osTooOld(let v): return L10n.f("Dieses Update braucht macOS %@ oder neuer.", v)
        case .sizeMismatch: return L10n.t("Download beschädigt (Größe stimmt nicht). Die Datei wurde gelöscht.")
        case .hashMismatch: return L10n.t("Download beschädigt (Prüfsumme stimmt nicht). Die Datei wurde gelöscht.")
        case .unpack: return L10n.t("Das Update ließ sich nicht entpacken.")
        case .unsafeArchive: return L10n.t("Update abgelehnt: unsicherer Inhalt im Archiv.")
        case .codeSignature: return L10n.t("Update abgelehnt: Die Apple-Signatur der neuen App ist nicht gültig.")
        case .bundleInfo: return L10n.t("Update abgelehnt: Die neue App passt nicht zum Update-Hinweis.")
        case .staging: return L10n.t("Das Update ließ sich nicht vorbereiten. Superbubble bleibt unverändert.")
        case .notInstallable: return L10n.t("Superbubble kann sich an diesem Ort nicht selbst ersetzen.")
        case .engineRunning: return L10n.t("Die Sprach-Engine ließ sich nicht beenden. Das Update wurde abgebrochen, Superbubble bleibt unverändert.")
        case .busy(let why): return why
        case .cancelled: return L10n.t("Update abgebrochen.")
        }
    }
}

// MARK: - Updater (Kern, ohne Oberfläche)

final class AppUpdater {
    /// Was geladen wird. Archive sind an den exakten Dateinamen aus dem signierten Manifest gebunden.
    enum Resource: Equatable {
        case manifest, signature
        case archive(expectedFileName: String)
    }

    /// Feste Regeln für Adressen, Schlüssel und Limits. Produktion: nur `production`. Prüfungen: `loopbackForTests`
    /// (einziger Weg, `allowInsecureLoopbackForTests` einzuschalten).
    struct Configuration {
        static let productionHost = "superbubble.m01n.com"
        /// Öffentlicher Ed25519-Schlüssel (Base64, 32 Byte). Der private Schlüssel ist NICHT Teil dieses Repositorys; er liegt
        /// nur beim Herausgeber und wird nur von `Packaging/publish-update.sh` benutzt. Eigene Builds: eigenes Schlüsselpaar
        /// (`Packaging/update-sign.swift`) und eigenen Update-Host eintragen.
        static let productionPublicKey = "aQQeHrlm98qUXMaEnuO+V1jsx/2nskPlxxmqU81uGLw="
        static let productionTeamID = "UA3AACQWP2"
        static let productionRequirement =
            "anchor apple generic and identifier \"com.m01n.superbubble\" and certificate leaf[subject.OU] = \"UA3AACQWP2\""
        static let archivePattern = #"^Superbubble-[0-9]{1,4}\.[0-9]{1,4}(\.[0-9]{1,4})?-build[0-9]{1,9}-arm64\.zip$"#

        let manifestURL: URL
        let signatureURL: URL
        let publicKeyBase64: String
        let host: String
        /// Nur Prüfungen: `http://127.0.0.1:<loopbackPort>` statt HTTPS. In `production` fest `false`.
        let allowInsecureLoopbackForTests: Bool
        let loopbackPort: Int?
        let pathPrefix = "/updates/"
        let maxManifestBytes = 64 * 1024
        let maxSignatureBytes = 1024
        let maxArchiveBytes: Int64 = 200 * 1024 * 1024
        let bundleID = "com.m01n.superbubble"
        /// Privater Arbeitsordner für Downloads und Entpacken (wird als 0700 angelegt und geprüft).
        let workRoot: URL
        let requestTimeout: TimeInterval
        /// Pause vor dem einmaligen Neuabruf von Manifest + Signatur, wenn das Paar nicht zusammenpasst.
        let signatureRetryDelay: TimeInterval

        private init(manifestURL: URL, signatureURL: URL, publicKeyBase64: String, host: String, allowInsecureLoopbackForTests: Bool,
                     loopbackPort: Int?, workRoot: URL, requestTimeout: TimeInterval, signatureRetryDelay: TimeInterval) {
            self.manifestURL = manifestURL
            self.signatureURL = signatureURL
            self.publicKeyBase64 = publicKeyBase64
            self.host = host
            self.allowInsecureLoopbackForTests = allowInsecureLoopbackForTests
            self.loopbackPort = loopbackPort
            self.workRoot = workRoot
            self.requestTimeout = requestTimeout
            self.signatureRetryDelay = signatureRetryDelay
        }

        static var production: Configuration {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches", isDirectory: true)
            return Configuration(manifestURL: URL(string: "https://\(productionHost)/updates/latest.json")!,
                                 signatureURL: URL(string: "https://\(productionHost)/updates/latest.json.sig")!,
                                 publicKeyBase64: productionPublicKey, host: productionHost, allowInsecureLoopbackForTests: false,
                                 loopbackPort: nil,
                                 workRoot: caches.appendingPathComponent("com.m01n.superbubble/Updates", isDirectory: true),
                                 requestTimeout: 30, signatureRetryDelay: 0.35)
        }

        /// Nur Prüfungen: lokaler Testserver auf 127.0.0.1, eigener Schlüssel, eigener Arbeitsordner.
        static func loopbackForTests(port: Int, publicKeyBase64: String, workRoot: URL, signatureRetryDelay: TimeInterval = 0.05) -> Configuration {
            Configuration(manifestURL: URL(string: "http://127.0.0.1:\(port)/updates/latest.json")!,
                          signatureURL: URL(string: "http://127.0.0.1:\(port)/updates/latest.json.sig")!,
                          publicKeyBase64: publicKeyBase64, host: "127.0.0.1", allowInsecureLoopbackForTests: true, loopbackPort: port,
                          workRoot: workRoot, requestTimeout: 10, signatureRetryDelay: signatureRetryDelay)
        }

        /// Darf diese Adresse für diese Ressource geladen werden (Start, JEDE Weiterleitung und finale Antwort)?
        /// Produktion: `https`, exakt der Host, Standardport, kein Benutzer/Passwort/Query/Fragment, keine Prozent-Kodierung,
        /// keine `.`/`..`-Komponenten, exakt der erwartete Pfad unter `/updates/`. Archive: exakt der erwartete Dateiname.
        func permits(_ url: URL?, for resource: Resource) -> Bool {
            guard let url = url, let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
                  let scheme = c.scheme?.lowercased(), let host = c.host?.lowercased() else { return false }
            if allowInsecureLoopbackForTests {
                guard scheme == "http", host == "127.0.0.1", let p = loopbackPort, c.port == p else { return false }
            } else {
                guard scheme == "https", host == self.host.lowercased(), c.port == nil || c.port == 443 else { return false }
            }
            let path = c.percentEncodedPath
            guard !path.contains("%"), !path.contains("\\"), !path.contains("//"), path.hasPrefix(pathPrefix) else { return false }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0 == "." || $0 == ".." }) else { return false }
            let name = String(path.dropFirst(pathPrefix.count))
            switch resource {
            case .manifest: return name == "latest.json"
            case .signature: return name == "latest.json.sig"
            case .archive(let expected):
                return name == expected && AppUpdater.matches(name, Configuration.archivePattern)
            }
        }
    }

    enum CheckResult: Equatable {
        case upToDate(UpdateManifest)
        case available(UpdateManifest)
        case incompatibleOS(UpdateManifest)
    }

    /// Geprüftes, entpacktes Update im privaten Arbeitsordner.
    struct VerifiedUpdate: Equatable {
        let manifest: UpdateManifest
        let workDir: URL
        let app: URL
    }

    let configuration: Configuration
    let currentVersion: String
    let currentBuild: Int
    let osVersion: OperatingSystemVersion
    /// Apple-Codesignaturprüfung des entpackten Bundles. Produktion: `verifyCodeSignature` mit festem Requirement.
    /// Prüfungen können eine eigene Prüfung für ad-hoc signierte Testbundles einsetzen (nur im Prüfwerkzeug, nie im
    /// App-Bundle); die Produktionsprüfung selbst wird separat gegen echte und gefälschte Bundles geprüft.
    let codeValidator: (URL) throws -> Void

    init(configuration: Configuration, currentVersion: String, currentBuild: Int,
         osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
         codeValidator: @escaping (URL) throws -> Void = { try AppUpdater.verifyCodeSignature($0) }) {
        self.configuration = configuration
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
        self.osVersion = osVersion
        self.codeValidator = codeValidator
    }

    /// Version und Build des laufenden Bundles (`CFBundleShortVersionString`, `CFBundleVersion`).
    static var runningVersion: (version: String, build: Int) {
        let info = Bundle.main.infoDictionary ?? [:]
        return (info["CFBundleShortVersionString"] as? String ?? "0", Int(info["CFBundleVersion"] as? String ?? "") ?? 0)
    }

    var userAgent: String { "Superbubble/\(currentVersion)" }

    // MARK: Prüfen

    /// Lädt Manifest und Signatur, prüft die Signatur VOR dem Parsen, dann Inhalt und Kompatibilität. Ergebnis auf dem Main-Thread.
    /// Passt die Signatur nicht, wird das Paar nach `signatureRetryDelay` genau einmal frisch geladen (Übergangsfenster beim
    /// Versionswechsel auf dem Server); erst wenn auch das fehlschlägt, kommt `.badSignature`.
    @discardableResult
    func check(completion: @escaping (Result<CheckResult, UpdateError>) -> Void) -> UpdateOperation {
        let op = UpdateOperation()
        fetchPair(op, attempt: 1, completion: completion)
        return op
    }

    /// Bewusst starke Bindung an `self`: der Updater lebt genau so lange wie dieser Vorgang (Aufrufer müssen ihn nicht halten).
    private func fetchPair(_ op: UpdateOperation, attempt: Int, completion: @escaping (Result<CheckResult, UpdateError>) -> Void) {
        let cfg = configuration
        op.run(UpdateTransfer(configuration: cfg, resource: .manifest, url: cfg.manifestURL, maxBytes: Int64(cfg.maxManifestBytes),
                              userAgent: userAgent) { r1 in
            switch r1 {
            case .failure(let e): op.finish(); completion(.failure(e))
            case .success(let manifestData):
                guard !op.isCancelled else { op.finish(); completion(.failure(.cancelled)); return }
                op.run(UpdateTransfer(configuration: cfg, resource: .signature, url: cfg.signatureURL, maxBytes: Int64(cfg.maxSignatureBytes),
                                      userAgent: self.userAgent) { r2 in
                    switch r2 {
                    case .failure(let e): op.finish(); completion(.failure(e))
                    case .success(let sigData):
                        do {
                            try AppUpdater.verifySignature(manifest: manifestData.data, signatureFile: sigData.data, publicKeyBase64: cfg.publicKeyBase64)
                        } catch {
                            if attempt == 1 {
                                DispatchQueue.main.asyncAfter(deadline: .now() + cfg.signatureRetryDelay) {
                                    guard !op.isCancelled else { op.finish(); completion(.failure(.cancelled)); return }
                                    self.fetchPair(op, attempt: 2, completion: completion)
                                }
                            } else {
                                op.finish(); completion(.failure(.badSignature))
                            }
                            return
                        }
                        op.finish()
                        do {
                            let m = try AppUpdater.decodeManifest(manifestData.data, configuration: cfg)
                            completion(.success(AppUpdater.evaluate(m, currentBuild: self.currentBuild, osVersion: self.osVersion)))
                        } catch let e as UpdateError {
                            completion(.failure(e))
                        } catch {
                            completion(.failure(.badManifest("json")))
                        }
                    }
                })
            }
        })
    }

    /// Ed25519 über die exakten Rohbytes. Signaturdatei: Base64 (Leerraum/Zeilenumbruch drumherum erlaubt) -> genau 64 Byte.
    static func verifySignature(manifest: Data, signatureFile: Data, publicKeyBase64: String) throws {
        guard let text = String(data: signatureFile, encoding: .utf8),
              let sig = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), sig.count == 64,
              let pubRaw = Data(base64Encoded: publicKeyBase64), pubRaw.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pubRaw),
              key.isValidSignature(sig, for: manifest) else { throw UpdateError.badSignature }
    }

    /// Parst das (bereits signaturgeprüfte) Manifest und prüft jedes Feld.
    static func decodeManifest(_ data: Data, configuration cfg: Configuration) throws -> UpdateManifest {
        guard data.count <= cfg.maxManifestBytes else { throw UpdateError.tooLarge }
        let m: UpdateManifest
        do { m = try JSONDecoder().decode(UpdateManifest.self, from: data) } catch { throw UpdateError.badManifest("json") }
        guard m.schemaVersion == 1 else { throw UpdateError.badManifest("schemaVersion") }
        guard m.bundleId == cfg.bundleID else { throw UpdateError.wrongBundle }
        guard matches(m.version, #"^[0-9]{1,4}\.[0-9]{1,4}(\.[0-9]{1,4})?$"#) else { throw UpdateError.badManifest("version") }
        guard m.build > 0 else { throw UpdateError.badManifest("build") }
        guard parseOSVersion(m.minOS) != nil else { throw UpdateError.badManifest("minOS") }
        guard ISO8601DateFormatter().date(from: m.publishedAt) != nil else { throw UpdateError.badManifest("publishedAt") }
        guard let url = URL(string: m.url), cfg.permits(url, for: .archive(expectedFileName: m.archiveFileName)) else {
            throw UpdateError.blockedURL
        }
        guard matches(m.sha256, "^[0-9a-fA-F]{64}$") else { throw UpdateError.badManifest("sha256") }
        guard m.size > 0 else { throw UpdateError.badManifest("size") }
        guard m.size <= cfg.maxArchiveBytes else { throw UpdateError.tooLarge }
        guard !m.notes.de.isEmpty, !m.notes.en.isEmpty, m.notes.de.count <= 4000, m.notes.en.count <= 4000 else { throw UpdateError.badManifest("notes") }
        return m
    }

    /// Build strikt größer -> anbieten, sofern macOS reicht. Gleich/kleiner -> auf dem neuesten Stand.
    static func evaluate(_ m: UpdateManifest, currentBuild: Int, osVersion: OperatingSystemVersion) -> CheckResult {
        guard m.build > currentBuild else { return .upToDate(m) }
        return osSatisfies(minimum: m.minOS, osVersion) ? .available(m) : .incompatibleOS(m)
    }

    /// `major.minor[.patch]` (nur Ziffern). nil = ungültig.
    static func parseOSVersion(_ s: String) -> OperatingSystemVersion? {
        guard matches(s, #"^[0-9]{1,3}\.[0-9]{1,3}(\.[0-9]{1,3})?$"#) else { return nil }
        let p = s.split(separator: ".").compactMap { Int($0) }
        return OperatingSystemVersion(majorVersion: p[0], minorVersion: p[1], patchVersion: p.count > 2 ? p[2] : 0)
    }

    static func osSatisfies(minimum: String, _ os: OperatingSystemVersion) -> Bool {
        guard let m = parseOSVersion(minimum) else { return false }
        return (os.majorVersion, os.minorVersion, os.patchVersion) >= (m.majorVersion, m.minorVersion, m.patchVersion)
    }

    static func matches(_ s: String, _ pattern: String) -> Bool {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return false }
        return re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    // MARK: Laden und prüfen

    /// Lädt das Archiv in einen neuen privaten Ordner, prüft Größe und SHA-256, prüft das ZIP-Verzeichnis, entpackt es und
    /// prüft Baum, Info.plist und Apple-Signatur. Jeder Fehler löscht den Ordner. Fortschritt 0…1 und Ergebnis auf dem Main-Thread.
    @discardableResult
    func downloadAndVerify(_ m: UpdateManifest, progress: @escaping (Double) -> Void,
                           completion: @escaping (Result<VerifiedUpdate, UpdateError>) -> Void) -> UpdateOperation {
        let op = UpdateOperation()
        let cfg = configuration
        let resource = Resource.archive(expectedFileName: m.archiveFileName)
        guard m.build > currentBuild else {
            DispatchQueue.main.async { completion(.failure(.notNewer)) }
            return op
        }
        guard let url = URL(string: m.url), cfg.permits(url, for: resource), m.size > 0, m.size <= cfg.maxArchiveBytes else {
            DispatchQueue.main.async { completion(.failure(.blockedURL)) }
            return op
        }
        var workDir: URL?
        let fd: Int32
        do {
            try AppUpdater.ensurePrivateDirectory(cfg.workRoot, createIntermediates: true)
            AppUpdater.purgeStaleWorkDirs(in: cfg.workRoot)
            let dir = cfg.workRoot.appendingPathComponent("update-" + UUID().uuidString, isDirectory: true)
            try AppUpdater.makePrivateDirectory(dir)
            workDir = dir
            fd = open(dir.appendingPathComponent(m.archiveFileName).path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw UpdateError.staging("archive") }
        } catch {
            // Leeren Arbeitsordner nicht liegen lassen: `rmdir` braucht keinen Dateideskriptor (greift auch am FD-Limit).
            if let dir = workDir, Darwin.rmdir(dir.path) != 0 { try? FileManager.default.removeItem(at: dir) }
            DispatchQueue.main.async { completion(.failure(error as? UpdateError ?? .staging("workdir"))) }
            return op
        }
        let dir = workDir!
        let archive = dir.appendingPathComponent(m.archiveFileName)
        let validator = codeValidator
        op.run(UpdateTransfer(configuration: cfg, resource: resource, url: url, maxBytes: m.size, userAgent: userAgent,
                              fileDescriptor: fd, progress: progress) { result in
            op.finish()
            switch result {
            case .failure(let e):
                try? FileManager.default.removeItem(at: dir)
                completion(.failure(e))
            case .success(let payload):
                guard payload.bytes == m.size else {
                    try? FileManager.default.removeItem(at: dir); completion(.failure(.sizeMismatch)); return
                }
                guard payload.sha256 == m.sha256.lowercased() else {
                    try? FileManager.default.removeItem(at: dir); completion(.failure(.hashMismatch)); return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    let r: Result<VerifiedUpdate, UpdateError>
                    do {
                        try AppUpdater.inspectZip(archive)
                        let extract = dir.appendingPathComponent("extract", isDirectory: true)
                        try AppUpdater.makePrivateDirectory(extract)
                        try AppUpdater.unzip(archive, into: extract)
                        let app = try AppUpdater.validateExtractedTree(extract)
                        try AppUpdater.validateBundleInfo(app, manifest: m, bundleID: cfg.bundleID)
                        try validator(app)
                        r = .success(VerifiedUpdate(manifest: m, workDir: dir, app: app))
                    } catch {
                        try? FileManager.default.removeItem(at: dir)
                        r = .failure(error as? UpdateError ?? .unpack("\(error)"))
                    }
                    DispatchQueue.main.async {
                        if op.isCancelled {
                            try? FileManager.default.removeItem(at: dir)
                            completion(.failure(.cancelled))
                        } else { completion(r) }
                    }
                }
            }
        })
        return op
    }

    // MARK: Dateisystem

    /// Privater Ordner: echt (kein Link), gehört dem Nutzer, Rechte 0700. Fehlt er, wird er angelegt.
    static func ensurePrivateDirectory(_ url: URL, createIntermediates: Bool = false) throws {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            if createIntermediates {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            guard mkdir(url.path, 0o700) == 0 || errno == EEXIST else { throw UpdateError.staging("mkdir") }
            guard lstat(url.path, &st) == 0 else { throw UpdateError.staging("lstat") }
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == geteuid() else { throw UpdateError.staging("kein privater Ordner") }
        if (st.st_mode & 0o077) != 0 { guard chmod(url.path, 0o700) == 0 else { throw UpdateError.staging("chmod") } }
    }

    /// Neuer privater Ordner (darf noch nicht existieren).
    static func makePrivateDirectory(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0 else { throw UpdateError.staging("mkdir \(url.lastPathComponent)") }
        try ensurePrivateDirectory(url)
    }

    /// Alte, abgebrochene Arbeitsordner (`update-*`) wegräumen. Folgt keinem Link.
    static func purgeStaleWorkDirs(in root: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix("update-") {
            let u = root.appendingPathComponent(name)
            var st = stat()
            if lstat(u.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR { try? fm.removeItem(at: u) }
        }
    }

    static func unzip(_ archive: URL, into dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", archive.path, dir.path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw UpdateError.unpack("ditto") }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError.unpack("ditto \(p.terminationStatus)") }
    }

    static func realPath(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    static let maxArchiveEntries = 20_000
    static let maxUnpackedBytes: UInt64 = 1 << 30

    /// Prüft das ZIP VOR dem Entpacken anhand seines zentralen Verzeichnisses (EOCD, ZIP64): höchstens 20 000 Einträge,
    /// Summe der entpackten Größen ≤ 1 GiB, nur Pfade unter `Superbubble.app/`, keine absoluten Pfade, kein `.`/`..`,
    /// keine verschachtelten `.app`-Ordner, nur UTF-8-Namen, kein mehrteiliges Archiv. So kann `ditto` die Platte nicht füllen.
    static func inspectZip(_ url: URL, appName: String = "Superbubble.app") throws {
        func bad(_ why: String) -> UpdateError { .unsafeArchive("ZIP: " + why) }
        guard let fh = try? FileHandle(forReadingFrom: url) else { throw bad("unlesbar") }
        defer { try? fh.close() }
        guard let end = try? fh.seekToEnd(), end >= 22 else { throw bad("zu kurz") }
        let size = end
        /// Summe aus dem Archiv gelesener Werte ohne Überlauf-Abbruch: Überlauf = unzulässiges Archiv.
        func add(_ a: UInt64, _ b: UInt64) throws -> UInt64 {
            let (r, overflow) = a.addingReportingOverflow(b)
            guard !overflow else { throw bad("Zahlenüberlauf") }
            return r
        }
        func read(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
            guard count >= 0, try add(offset, UInt64(count)) <= size else { throw bad("Bereich außerhalb der Datei") }
            try fh.seek(toOffset: offset)
            guard let d = try fh.read(upToCount: count), d.count == count else { throw bad("Lesefehler") }
            return [UInt8](d)
        }
        func u16(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(b[i]) | UInt64(b[i + 1]) << 8 }
        func u32(_ b: [UInt8], _ i: Int) -> UInt64 { u16(b, i) | u16(b, i + 2) << 16 }
        func u64(_ b: [UInt8], _ i: Int) -> UInt64 { u32(b, i) | u32(b, i + 4) << 32 }

        let tailLen = Int(min(size, 22 + 65_535 + 20))
        let tail = try read(size - UInt64(tailLen), tailLen)
        var eocd = -1
        var i = tail.count - 22
        while i >= 0 { if u32(tail, i) == 0x0605_4b50 { eocd = i; break }; i -= 1 }
        guard eocd >= 0, eocd + 22 + Int(u16(tail, eocd + 20)) == tail.count else { throw bad("kein Verzeichnisende") }
        var total = u16(tail, eocd + 10)
        var cdSize = u32(tail, eocd + 12)
        var cdOffset = u32(tail, eocd + 16)
        let needs64 = u16(tail, eocd + 4) == 0xFFFF || u16(tail, eocd + 6) == 0xFFFF || u16(tail, eocd + 8) == 0xFFFF
            || total == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF
        if needs64 {
            guard eocd >= 20, u32(tail, eocd - 20) == 0x0706_4b50, u32(tail, eocd - 16) == 0, u32(tail, eocd - 4) <= 1 else { throw bad("ZIP64-Locator") }
            let rec = try read(u64(tail, eocd - 12), 56)
            guard u32(rec, 0) == 0x0606_4b50, u32(rec, 16) == 0, u32(rec, 20) == 0, u64(rec, 24) == u64(rec, 32) else { throw bad("ZIP64-Ende") }
            total = u64(rec, 32); cdSize = u64(rec, 40); cdOffset = u64(rec, 48)
        } else {
            guard u16(tail, eocd + 4) == 0, u16(tail, eocd + 6) == 0, u16(tail, eocd + 8) == total else { throw bad("mehrteilig") }
        }
        guard total > 0, total <= UInt64(maxArchiveEntries) else { throw bad("\(total) Einträge") }
        guard cdSize <= 32 << 20, try add(cdOffset, cdSize) <= size else { throw bad("Verzeichnisgröße") }
        let cd = try read(cdOffset, Int(cdSize))
        var p = 0, count: UInt64 = 0, sum: UInt64 = 0
        while p < cd.count {
            guard p + 46 <= cd.count, u32(cd, p) == 0x0201_4b50 else { throw bad("Verzeichniseintrag") }
            var compressed = u32(cd, p + 20), uncompressed = u32(cd, p + 24), local = u32(cd, p + 42)
            let nameLen = Int(u16(cd, p + 28)), extraLen = Int(u16(cd, p + 30)), commentLen = Int(u16(cd, p + 32))
            guard p + 46 + nameLen + extraLen + commentLen <= cd.count else { throw bad("Eintrag abgeschnitten") }
            if uncompressed == 0xFFFF_FFFF || compressed == 0xFFFF_FFFF || local == 0xFFFF_FFFF {
                var e = p + 46 + nameLen
                let extraEnd = e + extraLen
                var found = false
                while e + 4 <= extraEnd {
                    let id = u16(cd, e), len = Int(u16(cd, e + 2))
                    guard e + 4 + len <= extraEnd else { throw bad("Zusatzfeld") }
                    if id == 0x0001 {
                        var q = e + 4
                        func next() throws -> UInt64 { guard q + 8 <= e + 4 + len else { throw bad("ZIP64-Feld") }; defer { q += 8 }; return u64(cd, q) }
                        if uncompressed == 0xFFFF_FFFF { uncompressed = try next() }
                        if compressed == 0xFFFF_FFFF { compressed = try next() }
                        if local == 0xFFFF_FFFF { local = try next() }
                        found = true
                    }
                    e += 4 + len
                }
                guard found else { throw bad("ZIP64-Feld fehlt") }
            }
            guard local < size else { throw bad("Eintragsposition") }
            guard let name = String(bytes: cd[(p + 46)..<(p + 46 + nameLen)], encoding: .utf8), !name.contains("\0") else { throw bad("Name") }
            try checkArchivePath(name, appName: appName)
            count += 1
            sum = try add(sum, uncompressed)
            guard count <= UInt64(maxArchiveEntries) else { throw bad("zu viele Einträge") }
            guard sum <= maxUnpackedBytes else { throw bad("entpackt größer als 1 GiB") }
            p += 46 + nameLen + extraLen + commentLen
        }
        guard count == total else { throw bad("Eintragszahl \(count) ≠ \(total)") }
    }

    /// Ein Pfad im Archiv: relativ, ohne `\`, `.`/`..`, unter `Superbubble.app/`, ohne weitere `.app`-Ordner.
    static func checkArchivePath(_ name: String, appName: String = "Superbubble.app") throws {
        func bad(_ why: String) -> UpdateError { .unsafeArchive("ZIP-Pfad \(why): \(name.prefix(80))") }
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\") else { throw bad("absolut") }
        var parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { parts.removeLast() }   // Ordner-Eintrag `…/`
        guard let first = parts.first, first == appName else { throw bad("außerhalb") }
        for part in parts {
            guard !part.isEmpty, part != ".", part != ".." else { throw bad("..") }
        }
        guard !parts.dropFirst().contains(where: { $0.lowercased().hasSuffix(".app") }) else { throw bad("verschachtelte App") }
    }

    /// Strenger lstat-Walk über den entpackten Ordner: genau EIN Eintrag `Superbubble.app` (echter Ordner); darin nur
    /// Ordner, normale Dateien und relative Links, deren aufgelöstes Ziel existiert und streng innerhalb des Bundles liegt.
    /// Auf ALLEN Einträgen: kein setuid/setgid, keine verschachtelte `.app`. Grenzen: 20 000 Einträge, 1 GiB.
    @discardableResult
    static func validateExtractedTree(_ extractDir: URL) throws -> URL {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: extractDir.path) else { throw UpdateError.unsafeArchive("leer") }
        guard entries == ["Superbubble.app"] else { throw UpdateError.unsafeArchive("Inhalt: \(entries.sorted().joined(separator: ", "))") }
        let app = extractDir.appendingPathComponent("Superbubble.app", isDirectory: true)
        var st = stat()
        guard lstat(app.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { throw UpdateError.unsafeArchive("Superbubble.app ist kein Ordner") }
        guard (st.st_mode & (S_ISUID | S_ISGID)) == 0 else { throw UpdateError.unsafeArchive("setuid/setgid") }
        guard let appReal = realPath(app.path) else { throw UpdateError.unsafeArchive("realpath") }
        var count = 0
        var bytes: Int64 = 0
        func walk(_ dir: String) throws {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { throw UpdateError.unsafeArchive("unlesbar") }
            for name in names {
                count += 1
                guard count <= maxArchiveEntries else { throw UpdateError.unsafeArchive("zu viele Dateien") }
                guard !name.lowercased().hasSuffix(".app") else { throw UpdateError.unsafeArchive("verschachtelte App: \(name)") }
                let path = dir + "/" + name
                var s = stat()
                guard lstat(path, &s) == 0 else { throw UpdateError.unsafeArchive("lstat") }
                guard (s.st_mode & (S_ISUID | S_ISGID)) == 0 else { throw UpdateError.unsafeArchive("setuid/setgid: \(name)") }
                switch s.st_mode & S_IFMT {
                case S_IFDIR:
                    try walk(path)
                case S_IFREG:
                    bytes += Int64(s.st_size)
                    guard UInt64(bytes) <= maxUnpackedBytes else { throw UpdateError.unsafeArchive("zu groß") }
                case S_IFLNK:
                    var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
                    let n = readlink(path, &buf, Int(PATH_MAX))
                    guard n > 0 else { throw UpdateError.unsafeArchive("Link") }
                    let target = String(decoding: buf[0..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    guard !target.hasPrefix("/") else { throw UpdateError.unsafeArchive("absoluter Link") }
                    guard let resolved = realPath(path), resolved.hasPrefix(appReal + "/") else {
                        throw UpdateError.unsafeArchive("Link nach außerhalb")
                    }
                default:
                    throw UpdateError.unsafeArchive("Sonderdatei")
                }
            }
        }
        try walk(app.path)
        return app
    }

    /// Info.plist eines Bundles (nur reguläre Datei, < 1 MiB), sonst nil.
    static func bundleInfo(_ app: URL) -> [String: Any]? {
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        var st = stat()
        guard lstat(plistURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size < 1 << 20,
              let data = FileManager.default.contents(atPath: plistURL.path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    static func bundleBuild(_ info: [String: Any]?) -> Int? {
        guard let s = info?["CFBundleVersion"] as? String, let b = Int(s), b > 0 else { return nil }
        return b
    }

    /// `Contents/MacOS/Superbubble` und `whisper-server`: reguläre, ausführbare Dateien (kein Link).
    static func validateExecutables(_ app: URL) throws {
        for exe in ["Superbubble", "whisper-server"] {
            let p = app.appendingPathComponent("Contents/MacOS/" + exe).path
            var s = stat()
            guard lstat(p, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG, (s.st_mode & 0o111) != 0 else { throw UpdateError.bundleInfo(exe) }
        }
    }

    /// Info.plist und Programmdateien des entpackten Bundles gegen das Manifest.
    static func validateBundleInfo(_ app: URL, manifest m: UpdateManifest, bundleID: String) throws {
        guard let info = bundleInfo(app) else { throw UpdateError.bundleInfo("Info.plist") }
        guard info["CFBundleIdentifier"] as? String == bundleID else { throw UpdateError.bundleInfo("CFBundleIdentifier") }
        guard info["CFBundleExecutable"] as? String == "Superbubble" else { throw UpdateError.bundleInfo("CFBundleExecutable") }
        guard bundleBuild(info) == m.build else { throw UpdateError.bundleInfo("CFBundleVersion") }
        guard info["CFBundleShortVersionString"] as? String == m.version else { throw UpdateError.bundleInfo("CFBundleShortVersionString") }
        if let minOS = info["LSMinimumSystemVersion"] as? String, minOS != m.minOS { throw UpdateError.bundleInfo("LSMinimumSystemVersion") }
        try validateExecutables(app)
    }

    /// Echte Apple-Codesignaturprüfung: festes Requirement (Apple-Anker, Bundle-ID, Team-ID im Blattzertifikat),
    /// strikte Prüfung inkl. verschachteltem Code und aller Architekturen, Hardened Runtime und Team-ID in den Signaturdaten.
    static func verifyCodeSignature(_ app: URL, requirement: String = Configuration.productionRequirement,
                                    teamID: String = Configuration.productionTeamID) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, SecCSFlags(), &code) == errSecSuccess, let code = code else {
            throw UpdateError.codeSignature("SecStaticCodeCreateWithPath")
        }
        var req: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, SecCSFlags(), &req) == errSecSuccess, let req = req else {
            throw UpdateError.codeSignature("SecRequirementCreateWithString")
        }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        var cfError: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, req, &cfError)
        guard status == errSecSuccess else {
            let why = (cfError?.takeRetainedValue()).map { CFErrorCopyDescription($0) as String } ?? "OSStatus \(status)"
            throw UpdateError.codeSignature(why)
        }
        var infoCF: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any] else { throw UpdateError.codeSignature("SecCodeCopySigningInformation") }
        let codeFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        guard codeFlags & SecCodeSignatureFlags.runtime.rawValue != 0 else { throw UpdateError.codeSignature("ohne Hardened Runtime") }
        guard info[kSecCodeInfoTeamIdentifier as String] as? String == teamID else { throw UpdateError.codeSignature("Team-ID") }
    }

    // MARK: Installierbarkeit

    enum ManualReason: String, Equatable {
        case readOnlyVolume, translocated, notWritable, unexpectedLocation
    }

    enum Installability: Equatable {
        /// Direkter Tausch möglich (Ziel = aufgelöster Bundle-Pfad).
        case direct(URL)
        /// Kein Selbst-Tausch: geprüftes Update im Finder zeigen.
        case manual(ManualReason)

        var isDirect: Bool { if case .direct = self { return true }; return false }
    }

    /// Kann sich das Bundle an seinem Ort selbst ersetzen? Read-Only-Volume (z. B. direkt aus dem DMG), App Translocation,
    /// fehlende Schreibrechte (zusätzlich echtes Probe-Verzeichnis im Elternordner) -> manueller Weg.
    static func installability(of bundleURL: URL) -> Installability {
        let fm = FileManager.default
        let target = bundleURL.resolvingSymlinksInPath()
        let name = target.lastPathComponent
        guard name.hasSuffix(".app"), !name.lowercased().hasPrefix("bubblehead") else { return .manual(.unexpectedLocation) }
        if target.path.contains("/AppTranslocation/") { return .manual(.translocated) }
        if (try? target.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true { return .manual(.readOnlyVolume) }
        let parent = target.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: target.path), fm.isWritableFile(atPath: parent.path) else { return .manual(.notWritable) }
        var template = Array((parent.path + "/.Superbubble-probe-XXXXXX").utf8CString)
        guard let made = mkdtemp(&template) else { return .manual(.notWritable) }
        rmdir(made)
        return .direct(target)
    }

    // MARK: Installation vorbereiten

    struct StagedInstall: Equatable {
        let stagingDir: URL
        let stagedApp: URL
        let target: URL
    }

    static let stagingPrefix = ".Superbubble-update-"

    /// Legt neben dem Ziel einen privaten Ordner `.Superbubble-update-<uuid>` an (selbes Volume -> RENAME_SWAP atomar),
    /// kopiert die geprüfte App hinein und prüft sie dort noch einmal vollständig (Baum, Info.plist, Apple-Signatur,
    /// Build strikt neuer als das Ziel). Fehler: Ordner weg, Ziel unberührt.
    static func stageForInstall(_ v: VerifiedUpdate, target: URL, bundleID: String = "com.m01n.superbubble",
                                codeValidator: (URL) throws -> Void) throws -> StagedInstall {
        let targetInfo = bundleInfo(target)
        guard targetInfo?["CFBundleIdentifier"] as? String == bundleID, let targetBuild = bundleBuild(targetInfo) else {
            throw UpdateError.bundleInfo("Ziel")
        }
        guard v.manifest.build > targetBuild else { throw UpdateError.notNewer }
        let parent = target.deletingLastPathComponent()
        let dir = parent.appendingPathComponent(stagingPrefix + UUID().uuidString, isDirectory: true)
        try makePrivateDirectory(dir)
        do {
            let staged = dir.appendingPathComponent("Superbubble.app", isDirectory: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = [v.app.path, staged.path]
            p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw UpdateError.staging("ditto \(p.terminationStatus)") }
            try validateExtractedTree(dir)
            try validateBundleInfo(staged, manifest: v.manifest, bundleID: bundleID)
            guard (bundleBuild(bundleInfo(staged)) ?? 0) > targetBuild else { throw UpdateError.notNewer }
            try codeValidator(staged)
            var a = stat(), b = stat()
            guard stat(staged.path, &a) == 0, stat(target.path, &b) == 0, a.st_dev == b.st_dev else { throw UpdateError.staging("anderes Volume") }
            return StagedInstall(stagingDir: dir, stagedApp: staged, target: target)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error as? UpdateError ?? .staging("\(error)")
        }
    }

    /// Startet das NEUE, geprüfte Binary als abgelösten Helfer (`--apply-update`, eigene Session, stdio auf /dev/null).
    @discardableResult
    static func launchApplier(_ s: StagedInstall, oldPID: pid_t, relaunch: Bool = true, log: URL? = nil) throws -> pid_t {
        let exe = s.stagedApp.appendingPathComponent("Contents/MacOS/Superbubble").path
        var args = [exe, "--apply-update", "--pid", String(oldPID), "--target", s.target.path, "--staged", s.stagedApp.path,
                    "--cleanup", s.stagingDir.path]
        if let l = log { args += ["--log", l.path] }
        if !relaunch { args.append("--no-relaunch") }
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
            posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == STDIN_FILENO ? O_RDONLY : O_WRONLY, 0)
        }
        var cargs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        var env: [UnsafeMutablePointer<CChar>?] = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=" + NSHomeDirectory()].map { strdup($0) } + [nil]
        defer { env.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, exe, &actions, &attr, &cargs, &env)
        guard rc == 0 else { throw UpdateError.staging("posix_spawn \(rc)") }
        return pid
    }

    /// Manueller Weg (schreibgeschützter Ort): geprüfte App in einen sichtbaren Ordner kopieren (Standard: Downloads).
    /// Rückgabe: Pfad der abgelegten `Superbubble.app`.
    static func exportForManualInstall(_ v: VerifiedUpdate, into folder: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var dir = folder.appendingPathComponent("Superbubble \(v.manifest.version)", isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: dir.path) {
            dir = folder.appendingPathComponent("Superbubble \(v.manifest.version) (\(n))", isDirectory: true); n += 1
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        let out = dir.appendingPathComponent("Superbubble.app", isDirectory: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = [v.app.path, out.path]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { try? fm.removeItem(at: dir); throw UpdateError.staging("ditto \(p.terminationStatus)") }
        return out
    }
}

// MARK: - Abbrechbarer Vorgang

/// Hält die laufende Übertragung nur schwach (die URLSession hält sie bis zum Ende stark). Nach `finish()` gibt es keine
/// gegenseitige Referenz mehr zwischen Vorgang und Übertragung.
final class UpdateOperation {
    private let lock = NSLock()
    private var cancelled = false
    private weak var current: UpdateTransfer?

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    fileprivate func run(_ t: UpdateTransfer) {
        lock.lock()
        let stop = cancelled
        current = t
        lock.unlock()
        t.start()
        if stop { t.cancel() }
    }

    fileprivate func finish() {
        lock.lock(); current = nil; lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let t = current
        lock.unlock()
        t?.cancel()
    }
}

// MARK: - Übertragung (eine Anfrage, eigene ephemere Sitzung)

final class UpdateTransfer: NSObject, URLSessionDataDelegate {
    struct Payload {
        let data: Data
        let bytes: Int64
        let sha256: String
    }

    private let configuration: AppUpdater.Configuration
    private let resource: AppUpdater.Resource
    private let url: URL
    private let maxBytes: Int64
    private let userAgent: String
    private var fd: Int32
    private let progress: ((Double) -> Void)?
    /// Wird nach der Übergabe an den Main-Thread geleert (kein Rückverweis bleibt bestehen).
    private var completion: ((Result<Payload, UpdateError>) -> Void)?
    private let queue: OperationQueue
    private var session: URLSession?
    private var task: URLSessionDataTask?
    // Nur auf `queue`:
    private var buffer = Data()
    private var received: Int64 = 0
    private var hasher = SHA256()
    private var failure: UpdateError?
    private var finished = false
    private var lastProgress = -1.0

    init(configuration: AppUpdater.Configuration, resource: AppUpdater.Resource, url: URL, maxBytes: Int64, userAgent: String,
         fileDescriptor: Int32 = -1, progress: ((Double) -> Void)? = nil, completion: @escaping (Result<Payload, UpdateError>) -> Void) {
        self.configuration = configuration
        self.resource = resource
        self.url = url
        self.maxBytes = maxBytes
        self.userAgent = userAgent
        self.fd = fileDescriptor
        self.progress = progress
        self.completion = completion
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "com.m01n.superbubble.update"
        super.init()
    }

    /// Neutrale Sitzung: ephemer, keine Cookies, kein Cache, keine Zusatzkennungen.
    static func sessionConfiguration(userAgent: String, timeout: TimeInterval) -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCredentialStorage = nil
        c.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept-Encoding": "identity"]
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = 15 * 60
        c.waitsForConnectivity = false
        c.httpMaximumConnectionsPerHost = 1
        c.tlsMinimumSupportedProtocolVersion = .TLSv12
        return c
    }

    func start() {
        guard configuration.permits(url, for: resource) else {
            queue.addOperation { self.fail(.blockedURL); self.finish() }
            return
        }
        let s = URLSession(configuration: UpdateTransfer.sessionConfiguration(userAgent: userAgent, timeout: configuration.requestTimeout),
                           delegate: self, delegateQueue: queue)
        session = s
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: configuration.requestTimeout)
        req.httpShouldHandleCookies = false
        let t = s.dataTask(with: req)
        task = t
        t.resume()
    }

    func cancel() {
        queue.addOperation { self.fail(.cancelled) }
        task?.cancel()
    }

    private func fail(_ e: UpdateError) { if failure == nil { failure = e } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if configuration.permits(request.url, for: resource) {
            completionHandler(request)
        } else {
            fail(.blockedURL)
            completionHandler(nil)
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, configuration.permits(http.url, for: resource) else {
            fail(.blockedURL); completionHandler(.cancel); return
        }
        guard http.statusCode == 200 else { fail(.httpStatus(http.statusCode)); completionHandler(.cancel); return }
        if http.expectedContentLength > maxBytes { fail(.tooLarge); completionHandler(.cancel); return }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        received += Int64(data.count)
        guard received <= maxBytes else { fail(.tooLarge); dataTask.cancel(); return }
        if fd >= 0 {
            let ok = data.withUnsafeBytes { raw -> Bool in
                var off = 0
                while off < raw.count {
                    let n = write(fd, raw.baseAddress!.advanced(by: off), raw.count - off)
                    if n <= 0 { return false }
                    off += n
                }
                return true
            }
            guard ok else { fail(.staging("write")); dataTask.cancel(); return }
            hasher.update(data: data)
            if let p = progress, maxBytes > 0 {
                let f = min(1, Double(received) / Double(maxBytes))
                if f - lastProgress >= 0.01 || f >= 1 {
                    lastProgress = f
                    DispatchQueue.main.async { p(f) }
                }
            }
        } else {
            buffer.append(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let e = error as? URLError, failure == nil {
            fail(e.code == .cancelled ? .cancelled : .network(e.localizedDescription))
        } else if let e = error, failure == nil {
            fail(.network(e.localizedDescription))
        }
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        if fd >= 0 { close(fd); fd = -1 }
        session?.invalidateAndCancel()
        session = nil
        task = nil
        let result: Result<Payload, UpdateError>
        if let f = failure {
            result = .failure(f)
        } else {
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            result = .success(Payload(data: buffer, bytes: received, sha256: digest))
        }
        buffer = Data()
        let done = completion
        completion = nil
        DispatchQueue.main.async { done?(result) }
    }
}

// MARK: - Helfer-Modus `--apply-update` (läuft im NEUEN Binary, vor NSApplication/AppDelegate)

enum UpdateApplier {
    struct Arguments: Equatable {
        var pid: pid_t = 0
        var target: URL?
        var staged: URL?
        var cleanup: URL?
        var log: URL?
        var relaunch = true
        var timeout: TimeInterval = 15
    }

    enum Exit: Int32 { case ok = 0, usage = 64, invalid = 65, timeout = 66, swapFailed = 67 }

    static func parse(_ args: [String]) -> Arguments? {
        guard args.count >= 2, args[1] == "--apply-update" else { return nil }
        var a = Arguments()
        var i = 2
        func path(_ s: String) -> URL? { s.hasPrefix("/") ? URL(fileURLWithPath: s) : nil }
        while i < args.count {
            let k = args[i]
            let v: String? = i + 1 < args.count ? args[i + 1] : nil
            switch k {
            case "--pid": guard let v = v, let p = Int32(v) else { return nil }; a.pid = p; i += 1
            case "--target": guard let v = v, let u = path(v) else { return nil }; a.target = u; i += 1
            case "--staged": guard let v = v, let u = path(v) else { return nil }; a.staged = u; i += 1
            case "--cleanup": guard let v = v, let u = path(v) else { return nil }; a.cleanup = u; i += 1
            case "--log": guard let v = v, let u = path(v) else { return nil }; a.log = u; i += 1
            case "--timeout": guard let v = v, let t = Double(v), t > 0 else { return nil }; a.timeout = min(15, t); i += 1
            case "--no-relaunch": a.relaunch = false
            default: return nil
            }
            i += 1
        }
        guard a.pid > 1, a.target != nil, a.staged != nil, a.cleanup != nil else { return nil }
        return a
    }

    /// Identität (Gerät, Inode) eines Pfads; nil bei Link oder fehlend.
    private static func identity(_ path: String, kind: mode_t = S_IFDIR) -> [UInt64]? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == kind else { return nil }
        return [UInt64(UInt32(bitPattern: st.st_dev)), UInt64(st.st_ino)]
    }

    /// Staging-Ordner darf ohne Risiko gelöscht werden: echter Ordner des Nutzers, 0700, enthält ausschließlich `Superbubble.app`.
    static func cleanupProblem(_ cleanup: URL) -> String? {
        var st = stat()
        guard lstat(cleanup.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return "Staging ist kein echter Ordner" }
        guard st.st_uid == geteuid() else { return "Staging gehört nicht dem Nutzer" }
        guard (st.st_mode & 0o777) == 0o700 else { return "Staging nicht privat (0700)" }
        guard (try? FileManager.default.contentsOfDirectory(atPath: cleanup.path)) == ["Superbubble.app"] else {
            return "Staging enthält mehr als Superbubble.app"
        }
        return nil
    }

    /// Entfernt den Staging-Ordner, verankert an geöffneten Deskriptoren statt an erneut aufgelösten Pfaden:
    /// Ordner per `O_DIRECTORY|O_NOFOLLOW` öffnen, per `fstat` gegen die gemerkte Identität (`st_dev`/`st_ino`), den
    /// Nutzer und exakt 0700 prüfen, einziger Eintrag muss `Superbubble.app` sein; das Bundle relativ dazu öffnen und
    /// gegen die erwartete Identität prüfen (vor dem Tausch die Staging-App, nach erfolgreichem `RENAME_SWAP` die
    /// herausgetauschte alte App). Dann nur den Inhalt dieses Bundles über `openat`/`unlinkat` entfernen (Links werden
    /// nie verfolgt, nur selbst entfernt), danach das Bundle und zuletzt den äußeren Ordner nur leer per `rmdir`.
    /// Rückgabe: nil = vollständig entfernt, sonst der Grund (dann ist nichts oder nur ein Teil des Bundles gelöscht).
    static func removeBoundCleanup(_ cleanup: URL, folder: [UInt64], bundle: [UInt64]) -> String? {
        let dirFD = open(cleanup.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { return "Staging-Ordner nicht zu öffnen (errno \(errno))" }
        var dirOpen = true
        defer { if dirOpen { close(dirFD) } }
        var st = stat()
        guard fstat(dirFD, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR,
              [UInt64(UInt32(bitPattern: st.st_dev)), UInt64(st.st_ino)] == folder else { return "Staging-Ordner ist nicht mehr der geprüfte" }
        guard st.st_uid == geteuid(), (st.st_mode & 0o777) == 0o700 else { return "Staging-Ordner nicht mehr privat (0700)" }
        guard let names = directoryEntries(dirFD) else { return "Staging-Ordner nicht lesbar (errno \(errno))" }
        guard names.count == 1, String(cString: names[0]) == "Superbubble.app" else { return "Staging enthält mehr als Superbubble.app" }
        let bundleFD = openat(dirFD, "Superbubble.app", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard bundleFD >= 0 else { return "Bundle im Staging nicht zu öffnen (errno \(errno))" }
        var bst = stat()
        guard fstat(bundleFD, &bst) == 0, [UInt64(UInt32(bitPattern: bst.st_dev)), UInt64(bst.st_ino)] == bundle else {
            close(bundleFD); return "Bundle im Staging ist nicht das erwartete"
        }
        let inner = removeContents(of: bundleFD, device: bst.st_dev)
        close(bundleFD)
        if let why = inner { return "Bundle nur teilweise entfernt: \(why)" }
        guard unlinkat(dirFD, "Superbubble.app", AT_REMOVEDIR) == 0 else { return "Bundle-Ordner nicht entfernbar (errno \(errno))" }
        close(dirFD); dirOpen = false
        guard Darwin.rmdir(cleanup.path) == 0 else { return "Staging-Ordner nicht leer entfernbar (errno \(errno))" }
        return nil
    }

    /// Namen eines geöffneten Ordners (ohne `.`/`..`), als rohe Bytes; nil = nicht lesbar. Der FD bleibt offen.
    private static func directoryEntries(_ fd: Int32) -> [[CChar]]? {
        let copy = dup(fd)
        guard copy >= 0 else { return nil }
        guard let dir = fdopendir(copy) else { close(copy); return nil }
        defer { closedir(dir) }
        var out: [[CChar]] = []
        errno = 0
        while let ent = readdir(dir) {
            var raw = ent.pointee.d_name
            let name = withUnsafeBytes(of: &raw) { buf -> [CChar] in
                let bytes = buf.bindMemory(to: CChar.self)
                let n = min(Int(ent.pointee.d_namlen), bytes.count)
                return Array(bytes[0..<n]) + [0]
            }
            if name == [46, 0] || name == [46, 46, 0] { continue }
            out.append(name)
        }
        return errno == 0 ? out : nil
    }

    /// Inhalt eines geöffneten Ordners rekursiv entfernen: Unterordner nur relativ geöffnet (`O_NOFOLLOW`, gleiche
    /// Identität wie beim `fstatat`, gleiches Volume), alles andere (Dateien, Links) nur als Eintrag per `unlinkat`.
    private static func removeContents(of dirFD: Int32, device: dev_t, depth: Int = 0) -> String? {
        guard depth < 64 else { return "zu tief verschachtelt" }
        guard let names = directoryEntries(dirFD) else { return "Ordner nicht lesbar (errno \(errno))" }
        for name in names {
            let label = String(cString: name)
            var st = stat()
            guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return "\(label): fstatat errno \(errno)" }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                guard st.st_dev == device else { return "\(label): anderes Volume" }
                let sub = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard sub >= 0 else { return "\(label): openat errno \(errno)" }
                var sst = stat()
                guard fstat(sub, &sst) == 0, sst.st_dev == st.st_dev, sst.st_ino == st.st_ino else {
                    close(sub); return "\(label): während des Löschens ersetzt"
                }
                let r = removeContents(of: sub, device: device, depth: depth + 1)
                close(sub)
                if let r = r { return "\(label)/\(r)" }
                guard unlinkat(dirFD, name, AT_REMOVEDIR) == 0 else { return "\(label): unlinkat errno \(errno)" }
            } else {
                guard unlinkat(dirFD, name, 0) == 0 else { return "\(label): unlinkat errno \(errno)" }
            }
        }
        return nil
    }

    /// Vollständige Prüfung vor UND nach dem Warten. Ergebnis: Identitäten von Ziel, Staging-App, Staging-Ordner und
    /// Elternordner (für den Vergleich vorher/nachher) oder der Grund für den Abbruch.
    /// Ergebnis der Vorabprüfung des Helfers.
    enum Preflight: Equatable {
        case ok([[UInt64]])
        case refused(String)
    }

    static func preflight(_ a: Arguments, ownBundle: URL?, ownPID: pid_t = getpid(),
                          osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                          codeValidator: (URL) throws -> Void) -> Preflight {
        guard let target = a.target, let staged = a.staged, let cleanup = a.cleanup else { return .refused("Argumente fehlen") }
        for u in [target, staged, cleanup] where u.standardizedFileURL.path != u.path { return .refused("Pfad nicht kanonisch: \(u.path)") }
        guard target.lastPathComponent.hasSuffix(".app"), staged.lastPathComponent == "Superbubble.app" else { return .refused("kein .app-Ziel") }
        guard !target.lastPathComponent.lowercased().hasPrefix("bubblehead") else { return .refused("Bubblehead-App ist nie ein Ziel") }
        guard cleanup.lastPathComponent.hasPrefix(AppUpdater.stagingPrefix) else { return .refused("Staging-Ordner unerwartet") }
        let parent = target.deletingLastPathComponent()
        guard let idT = identity(target.path), let idS = identity(staged.path), let idC = identity(cleanup.path),
              let idP = identity(parent.path) else { return .refused("Ordner fehlt oder ist ein Link") }
        guard let tParent = AppUpdater.realPath(parent.path),
              let cParent = AppUpdater.realPath(cleanup.deletingLastPathComponent().path),
              let sParent = AppUpdater.realPath(staged.deletingLastPathComponent().path),
              let cReal = AppUpdater.realPath(cleanup.path),
              let tReal = AppUpdater.realPath(target.path), let sReal = AppUpdater.realPath(staged.path) else { return .refused("realpath") }
        guard tReal == tParent + "/" + target.lastPathComponent, sReal == sParent + "/" + staged.lastPathComponent else { return .refused("Link im Pfad") }
        guard tParent == cParent, sParent == cReal else { return .refused("Ziel, Staging und Update nicht im selben Ordner") }
        guard idT[0] == idS[0], idT[0] == idC[0] else { return .refused("anderes Volume") }
        if let why = cleanupProblem(cleanup) { return .refused(why) }
        do { try AppUpdater.validateExtractedTree(cleanup) } catch { return .refused("Baumprüfung: \(error)") }
        let tInfo = AppUpdater.bundleInfo(target), sInfo = AppUpdater.bundleInfo(staged)
        guard tInfo?["CFBundleIdentifier"] as? String == "com.m01n.superbubble",
              sInfo?["CFBundleIdentifier"] as? String == "com.m01n.superbubble" else { return .refused("kein Superbubble-Bundle") }
        guard let tBuild = AppUpdater.bundleBuild(tInfo), let sBuild = AppUpdater.bundleBuild(sInfo) else { return .refused("CFBundleVersion ungültig") }
        guard sBuild > tBuild else { return .refused("Build \(sBuild) ist nicht neuer als \(tBuild)") }
        guard sInfo?["CFBundleExecutable"] as? String == "Superbubble" else { return .refused("CFBundleExecutable") }
        do { try AppUpdater.validateExecutables(staged) } catch { return .refused("Programmdateien fehlen") }
        if let minOS = sInfo?["LSMinimumSystemVersion"] {
            guard let s = minOS as? String, AppUpdater.osSatisfies(minimum: s, osVersion) else { return .refused("macOS zu alt für das Update") }
        }
        guard a.pid > 1, a.pid != ownPID else { return .refused("PID ungültig") }
        if let own = ownBundle {
            guard AppUpdater.realPath(own.path) == sReal else { return .refused("Helfer läuft nicht aus dem neuen Bundle") }
        }
        do { try codeValidator(staged) } catch { return .refused("Codesignatur: \(error)") }
        return .ok([idT, idS, idC, idP])
    }

    static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// Ganzer Helfer-Ablauf. Produktion (main.swift): fest `AppUpdater.verifyCodeSignature`, es gibt keinen Schalter dagegen.
    /// Rückgabe: Exit-Code.
    static func run(_ argv: [String], ownBundle: URL? = Bundle.main.bundleURL,
                    osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                    codeValidator: (URL) throws -> Void = { try AppUpdater.verifyCodeSignature($0) }) -> Int32 {
        guard let a = parse(argv) else {
            // Ungültige Argumente: keine Datei öffnen (auch kein übergebenes --log).
            FileHandle.standardError.write("Superbubble --apply-update: ungültige Argumente\n".data(using: .utf8)!)
            return Exit.usage.rawValue
        }
        let logURL: URL
        if let l = a.log {
            guard isAcceptableLog(l) else {
                FileHandle.standardError.write("Superbubble --apply-update: --log nicht erlaubt\n".data(using: .utf8)!)
                return Exit.invalid.rawValue
            }
            logURL = l
        } else {
            logURL = defaultLogURL
            try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let log = Logger(url: logURL)
        log.write("Start: pid \(a.pid), Ziel \(a.target!.path)")
        let before: [[UInt64]]
        switch preflight(a, ownBundle: ownBundle, osVersion: osVersion, codeValidator: codeValidator) {
        case .refused(let why): log.write("Abbruch ohne Änderung (vor dem Warten): \(why)"); return Exit.invalid.rawValue
        case .ok(let ids): before = ids
        }
        let target = a.target!, staged = a.staged!, cleanup = a.cleanup!
        let deadline = Date().addingTimeInterval(a.timeout)
        while isAlive(a.pid) {
            if Date() >= deadline {
                if let why = removeBoundCleanup(cleanup, folder: before[2], bundle: before[1]) {
                    log.write("Abbruch: alte Instanz lebt nach \(Int(a.timeout)) s noch. Ziel unverändert, Staging NICHT entfernt: \(why)")
                } else {
                    log.write("Abbruch: alte Instanz lebt nach \(Int(a.timeout)) s noch. Staging entfernt, Ziel unverändert.")
                }
                return Exit.timeout.rawValue
            }
            usleep(50_000)
        }
        // Unmittelbar vor dem Tausch: alles erneut prüfen und die Identität mit dem Stand vor dem Warten vergleichen.
        switch preflight(a, ownBundle: ownBundle, osVersion: osVersion, codeValidator: codeValidator) {
        case .refused(let why):
            log.write("Abbruch ohne Änderung (nach dem Warten): \(why)"); return Exit.invalid.rawValue
        case .ok(let after):
            guard after == before else {
                log.write("Abbruch ohne Änderung: Ziel oder Staging wurde während des Wartens ersetzt"); return Exit.invalid.rawValue
            }
        }
        removeQuarantine(staged)
        guard renamex_np(staged.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
            let e = errno
            if let why = removeBoundCleanup(cleanup, folder: before[2], bundle: before[1]) {
                log.write("Abbruch: RENAME_SWAP fehlgeschlagen (errno \(e)). Ziel unverändert, Staging NICHT entfernt: \(why)")
            } else {
                log.write("Abbruch: RENAME_SWAP fehlgeschlagen (errno \(e)). Ziel unverändert, Staging entfernt.")
            }
            return Exit.swapFailed.rawValue
        }
        log.write("Getauscht: neue Version liegt in \(target.path)")
        // Die alte App liegt jetzt am Staging-Pfad (einziger Eintrag im geprüften privaten Ordner, mit der vorher gemerkten
        // Identität des alten Ziels): verankert entfernen.
        if let why = removeBoundCleanup(cleanup, folder: before[2], bundle: before[0]) {
            log.write("Hinweis: alte Version im Staging NICHT entfernt: \(why)")
        } else {
            log.write("Alte Version und Staging entfernt")
        }
        if a.relaunch {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-n", target.path]
            p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            do { try p.run(); p.waitUntilExit(); log.write("Neustart: open -n (Exit \(p.terminationStatus))") }
            catch { log.write("Neustart fehlgeschlagen: \(error)") }
        }
        return Exit.ok.rawValue
    }

    /// `com.apple.quarantine` rekursiv entfernen (folgt keinem Link). Die Prüfkette (Ed25519, SHA-256, Apple-Signatur mit
    /// Team-ID und Hardened Runtime) ist zu diesem Zeitpunkt bereits ein zweites Mal bestanden.
    static func removeQuarantine(_ root: URL) {
        removexattr(root.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        guard let en = FileManager.default.enumerator(atPath: root.path) else { return }
        while let rel = en.nextObject() as? String {
            removexattr(root.path + "/" + rel, "com.apple.quarantine", XATTR_NOFOLLOW)
        }
    }

    static var cacheDir: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches", isDirectory: true)
        return caches.appendingPathComponent("com.m01n.superbubble", isDirectory: true)
    }

    static var defaultLogURL: URL { cacheDir.appendingPathComponent("updater.log") }

    /// `--log` nur, wenn: absolut und kanonisch, endet auf `.log`, ist (falls vorhanden) eine echte Datei des Nutzers (kein Link)
    /// mit genau einem Verzeichniseintrag (`st_nlink == 1`) und liegt direkt im eigenen Cache-Ordner oder in einem dem
    /// Nutzer gehörenden privaten Ordner (exakt 0700) unter `/private/tmp` bzw. dem Temp-Ordner. Sonst wird nichts geöffnet.
    static func isAcceptableLog(_ url: URL) -> Bool {
        guard url.path.hasPrefix("/"), url.standardizedFileURL.path == url.path, url.lastPathComponent.hasSuffix(".log") else { return false }
        var st = stat()
        if lstat(url.path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid(), st.st_nlink == 1 else { return false }
        }
        guard let parent = AppUpdater.realPath(url.deletingLastPathComponent().path) else { return false }
        if let own = AppUpdater.realPath(cacheDir.path), parent == own { return true }
        var ps = stat()
        guard lstat(parent, &ps) == 0, (ps.st_mode & S_IFMT) == S_IFDIR, ps.st_uid == geteuid(), (ps.st_mode & 0o777) == 0o700 else { return false }
        let roots = ["/private/tmp", AppUpdater.realPath(NSTemporaryDirectory()) ?? "/private/tmp"]
        return roots.contains { parent.hasPrefix($0 + "/") }
    }

    /// Kompaktes Protokoll (höchstens 256 KiB, danach neu begonnen). Nie Schlüssel, nie Inhalte, nur Schritte und Pfade.
    /// Schreibt nur in eine echte Datei des Nutzers ohne weiteren harten Link (O_NOFOLLOW, fstat-Prüfung vor jedem Kürzen).
    struct Logger {
        let url: URL
        func write(_ line: String) {
            let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid(), st.st_nlink == 1 else { return }
            if st.st_size > 256 * 1024 { _ = ftruncate(fd, 0) }
            let text = ISO8601DateFormatter().string(from: Date()) + " [\(getpid())] " + line + "\n"
            _ = text.withCString { Darwin.write(fd, $0, strlen($0)) }
        }
    }
}

// MARK: - Koordinator für Oberfläche und automatische Prüfung (Main-Thread)

/// Höchstens EIN aktiver Vorgang (Prüfen oder Laden), verfolgt über `activeOperationID`. Rückrufe eines alten Vorgangs
/// (nach Abbrechen oder neuem Start) werden verworfen. Die automatische Prüfung plant ihren nächsten Termin erst nach
/// Abschluss: 24 h nach Erfolg, `failureRetryDelay` nach einem Fehler (nie eine 8-Sekunden-Schleife).
final class UpdateCoordinator {
    enum Phase: Equatable {
        case idle
        case checking(manual: Bool)
        case upToDate
        case available(UpdateManifest)
        case incompatible(UpdateManifest)
        case downloading(UpdateManifest, Double)
        case verifying(UpdateManifest)
        case installing(UpdateManifest)
        case revealed(UpdateManifest, URL)
        case failed(String)

        var manifest: UpdateManifest? {
            switch self {
            case .available(let m), .incompatible(let m), .downloading(let m, _), .verifying(let m), .installing(let m), .revealed(let m, _): return m
            default: return nil
            }
        }
        var isBusy: Bool {
            switch self {
            case .checking, .downloading, .verifying, .installing: return true
            default: return false
            }
        }
        var diagnosticName: String {
            switch self {
            case .idle: return "idle"
            case .checking: return "checking"
            case .upToDate: return "upToDate"
            case .available: return "available"
            case .incompatible: return "incompatible"
            case .downloading: return "downloading"
            case .verifying: return "verifying"
            case .installing: return "installing"
            case .revealed: return "revealed"
            case .failed: return "failed"
            }
        }
    }

    static let autoCheckKey = "autoCheckUpdates"
    static let lastCheckKey = "lastUpdateCheck"
    static let skippedBuildKey = "skippedUpdateBuild"
    static let notifiedBuildKey = "notifiedUpdateBuild"
    static let defaultLaunchDelay: TimeInterval = 8
    static let defaultCheckInterval: TimeInterval = 24 * 3600
    static let defaultFailureRetryDelay: TimeInterval = 3600

    /// Nur Prüfungen verkürzen diese Werte; in der App gelten die Standards (8 s, 24 h, 1 h).
    var launchDelay = UpdateCoordinator.defaultLaunchDelay
    var checkInterval = UpdateCoordinator.defaultCheckInterval
    var failureRetryDelay = UpdateCoordinator.defaultFailureRetryDelay

    private(set) var phase: Phase = .idle { didSet { if phase != oldValue { onChange?() } } }
    /// Testlauf: nie ein Netzwerkzugriff, nie ein Zeitgeber, nie ein Schreibzugriff auf Defaults.
    let restricted: Bool
    private let defaults: UserDefaults
    private let makeUpdater: () -> AppUpdater
    private var operation: UpdateOperation?
    /// Der einzige aktive Vorgang (nil = keiner).
    private(set) var activeOperationID: UUID?
    private var activeIsCheck = false
    private var activeIsManual = false
    /// Abschluss der automatischen Prüfung (plant den nächsten Termin); auch beim Abbrechen genau einmal gerufen.
    private var activeDone: ((Bool) -> Void)?
    private var timer: Timer?
    /// Anzahl gestarteter Prüf- oder Ladevorgänge (Prüfungen: Testlauf = 0).
    private(set) var networkOperations = 0
    /// Anzahl tatsächlich gestarteter automatischer Prüfungen.
    private(set) var automaticChecksStarted = 0
    var onChange: (() -> Void)?
    /// Automatische Prüfung hat ein neues, installierbares Update gefunden (für den einmaligen Hinweis).
    var onAutomaticFind: ((UpdateManifest) -> Void)?
    var now: () -> Date = { Date() }

    init(defaults: UserDefaults, restricted: Bool, updater: @escaping () -> AppUpdater) {
        self.defaults = defaults
        self.restricted = restricted
        makeUpdater = updater
    }

    var autoCheckEnabled: Bool { restricted ? false : (defaults.object(forKey: UpdateCoordinator.autoCheckKey) as? Bool ?? true) }
    var lastCheck: Date? { restricted ? nil : defaults.object(forKey: UpdateCoordinator.lastCheckKey) as? Date }
    var skippedBuild: Int? { restricted ? nil : defaults.object(forKey: UpdateCoordinator.skippedBuildKey) as? Int }
    var automaticCheckScheduled: Bool { timer != nil }
    /// Nächster automatischer Termin (nil = keiner).
    var nextAutomaticCheck: Date? { timer?.fireDate }

    func setAutoCheck(_ on: Bool) {
        guard !restricted else { return }
        defaults.set(on, forKey: UpdateCoordinator.autoCheckKey)
        if on { scheduleAutomaticChecks() } else { stopAutomaticChecks() }
        onChange?()
    }

    /// Ein einziger Einmal-Zeitgeber. Ohne `after`: `launchDelay` nach dem Start, wenn die letzte erfolgreiche Prüfung > 24 h
    /// her ist (oder nie war), sonst zum Ablauf der 24 h. Großzügige Toleranz, kein Polling (Zero-Idle).
    func scheduleAutomaticChecks(after explicit: TimeInterval? = nil) {
        stopAutomaticChecks()
        guard !restricted, autoCheckEnabled else { return }
        var delay = explicit ?? launchDelay
        if explicit == nil, let last = lastCheck {
            let since = now().timeIntervalSince(last)
            if since >= 0 && since < checkInterval { delay = max(launchDelay, checkInterval - since) }
        }
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.automaticTimerFired() }
        t.tolerance = min(600, delay * 0.1)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopAutomaticChecks() {
        timer?.invalidate()
        timer = nil
    }

    private func automaticTimerFired() {
        timer = nil
        guard !restricted, autoCheckEnabled else { return }
        var revealed = false
        if case .revealed = phase { revealed = true }
        // Läuft schon etwas (Download, Prüfen oder Installieren, auch ohne Netzwerkvorgang) oder liegt ein geprüftes Update
        // im Finder: später erneut. Sonst könnte ein Feedcheck die Installationsanzeige überschreiben.
        guard activeOperationID == nil, !phase.isBusy, !revealed else {
            scheduleAutomaticChecks(after: max(launchDelay, failureRetryDelay)); return
        }
        automaticChecksStarted += 1
        startCheck(manual: false) { [weak self] ok in
            guard let self = self else { return }
            self.scheduleAutomaticChecks(after: ok ? self.checkInterval : self.failureRetryDelay)
        }
    }

    /// Prüfen. Manuell: jedes Ergebnis sichtbar (auch „Auf dem neuesten Stand“, Fehler, zu altes macOS).
    /// Automatisch: still; nur ein neues, installierbares Update wird gemeldet (Menü, Einstellungen, einmaliger Hinweis).
    /// Läuft gerade eine stille Prüfung, übernimmt ein manueller Klick sie (keine zweite parallele Anfrage).
    func checkNow(manual: Bool) {
        guard !restricted else { return }
        if activeOperationID != nil {
            if manual && activeIsCheck && !activeIsManual {
                activeIsManual = true
                phase = .checking(manual: true)
            }
            return
        }
        if !manual, case .revealed = phase { return }
        // Staging bzw. Installation läuft ohne Netzwerkvorgang weiter: keine neue Prüfung, Anzeige bleibt stehen.
        if phase.isBusy { return }
        startCheck(manual: manual, done: nil)
    }

    private func startCheck(manual: Bool, done: ((Bool) -> Void)?) {
        let id = UUID()
        activeOperationID = id
        activeIsCheck = true
        activeIsManual = manual
        activeDone = done
        let previous = phase
        if manual { phase = .checking(manual: true) }
        networkOperations += 1
        operation = makeUpdater().check { [weak self] result in
            guard let self = self, self.activeOperationID == id else { return }   // alter Vorgang: verwerfen
            let manualNow = self.activeIsManual
            let finished = self.activeDone
            self.clearActive()
            var ok = true
            switch result {
            case .success(let r):
                self.defaults.set(self.now(), forKey: UpdateCoordinator.lastCheckKey)
                switch r {
                case .available(let m):
                    self.phase = .available(m)
                    if !manualNow && self.skippedBuild != m.build { self.onAutomaticFind?(m) }
                case .upToDate:
                    self.phase = manualNow ? .upToDate : (previous.manifest == nil ? .upToDate : .idle)
                case .incompatibleOS(let m):
                    self.phase = manualNow ? .incompatible(m) : previous
                }
            case .failure(let e):
                ok = false
                if manualNow { self.phase = e == .cancelled ? .idle : .failed(e.message) }
                else { NSLog("Superbubble: automatische Update-Prüfung ohne Ergebnis – \(e.message)") }
            }
            finished?(ok)
        }
    }

    private func clearActive() {
        activeOperationID = nil
        activeIsCheck = false
        activeIsManual = false
        activeDone = nil
        operation = nil
    }

    /// Laufenden Vorgang beenden; ein Abschluss der automatischen Prüfung wird (als „fehlgeschlagen“) genau einmal gemeldet.
    private func abortActive(notify: Bool = true) {
        let done = activeDone
        operation?.cancel()
        clearActive()
        if notify { done?(false) }
    }

    /// Lädt und prüft das angebotene Update; Erfolg -> `then` mit dem geprüften Update (genau einmal, nur für diesen Vorgang).
    func downloadOffered(then: @escaping (AppUpdater.VerifiedUpdate) -> Void) {
        guard !restricted, case .available(let m) = phase else { return }
        if activeOperationID != nil {
            guard activeIsCheck, !activeIsManual else { return }
            abortActive()   // stille Prüfung weicht dem Klick auf „Jetzt aktualisieren“
        }
        let id = UUID()
        activeOperationID = id
        activeIsCheck = false
        phase = .downloading(m, 0)
        networkOperations += 1
        operation = makeUpdater().downloadAndVerify(m, progress: { [weak self] p in
            guard let self = self, self.activeOperationID == id, case .downloading(let cur, _) = self.phase, cur == m else { return }
            self.phase = p >= 1 ? .verifying(m) : .downloading(m, p)
        }, completion: { [weak self] result in
            guard let self = self, self.activeOperationID == id else {
                if case .success(let v) = result { try? FileManager.default.removeItem(at: v.workDir) }   // verspätet: nichts liegen lassen
                return
            }
            self.clearActive()
            switch result {
            case .success(let v): self.phase = .verifying(m); then(v)
            case .failure(.cancelled): self.phase = .available(m)
            case .failure(let e): self.phase = .failed(e.message)
            }
        })
    }

    func cancel() {
        let was = phase
        abortActive()
        if let m = was.manifest, was.isBusy { phase = .available(m) } else if case .checking = was { phase = .idle }
    }

    /// „Später“: Angebot ausblenden; für diese Build-Nummer kommt kein automatischer Hinweis mehr.
    func skipOffered() {
        guard !restricted, let m = phase.manifest, !phase.isBusy else { return }
        defaults.set(m.build, forKey: UpdateCoordinator.skippedBuildKey)
        phase = .idle
    }

    /// Einmaliger Hinweis je Build-Nummer: true genau beim ersten Mal (und dann gemerkt).
    func claimNotice(for m: UpdateManifest) -> Bool {
        guard !restricted, skippedBuild != m.build, defaults.object(forKey: UpdateCoordinator.notifiedBuildKey) as? Int != m.build else { return false }
        defaults.set(m.build, forKey: UpdateCoordinator.notifiedBuildKey)
        return true
    }

    /// App endet: Zeitgeber und laufenden Vorgang beenden (ohne Zustandswechsel, ohne neuen Termin).
    func shutdown() {
        stopAutomaticChecks()
        abortActive(notify: false)
    }

    func markInstalling(_ m: UpdateManifest) { phase = .installing(m) }
    func markRevealed(_ m: UpdateManifest, _ url: URL) { phase = .revealed(m, url) }
    func markFailed(_ e: UpdateError) { phase = .failed(e.message) }
    /// Nur Prüfungen/Fenstertest: Zustand setzen.
    func testOnlySetPhase(_ p: Phase) { phase = p }
}
