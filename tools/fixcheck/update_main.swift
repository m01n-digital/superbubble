import Cocoa
import CryptoKit
import Security

// Bereichs-Check „update“: echter Updater-Code gegen einen lokalen Loopback-HTTP-Server (127.0.0.1, ephemerer Port) mit
// ephemerem Ed25519-Testschlüssel. Kein Internet, kein Schlüsselbund, /Applications/Superbubble.app wird höchstens LESEND
// geprüft (Codesignatur), nie verändert oder gestartet. Alle Dateien liegen im übergebenen Arbeitsordner.
// Die ad-hoc-Testprüfung (`adhocValidator`) existiert nur in diesem Prüfwerkzeug; das gebaute App-Binary hat keinen Bypass.
// Aufruf: updatecheck <arbeitsordner> <gebautes Superbubble.app> <Sources-Ordner>

signal(SIGPIPE, SIG_IGN)
setvbuf(stdout, nil, _IOLBF, 0)
_ = NSApplication.shared   // Menü-Aktionen über NSApp.sendAction (keine Fenster, kein Start der App)
let args = CommandLine.arguments
guard args.count == 4 else { print("Aufruf: updatecheck <work> <Superbubble.app> <Sources>"); exit(64) }
let work = URL(fileURLWithPath: args[1], isDirectory: true).appendingPathComponent("update-feld", isDirectory: true)
let builtApp = URL(fileURLWithPath: args[2], isDirectory: true)
let srcDir = URL(fileURLWithPath: args[3], isDirectory: true)
let packagingDir = srcDir.deletingLastPathComponent().appendingPathComponent("Packaging", isDirectory: true)
let fm = FileManager.default
guard work.path.hasPrefix("/tmp/") || work.path.hasPrefix("/private/tmp/") else { print("Arbeitsordner muss unter /tmp liegen"); exit(2) }
guard !builtApp.path.hasPrefix("/Applications") else { print("Gebautes Bundle darf nicht aus /Applications kommen"); exit(2) }
try? fm.removeItem(at: work)
try! fm.createDirectory(at: work, withIntermediateDirectories: true)
chmod(work.path, 0o700)   // privater Prüfordner: Protokoll-Elternordner im Temp-Bereich muss exakt 0700 sein

var total = 0, fails = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if !ok { fails += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
func waitUntil(_ seconds: Double = 20, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return cond()
}
@discardableResult
func sh(_ exe: String, _ a: [String], env: [String: String]? = nil, output: UnsafeMutablePointer<String>? = nil) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = a
    if let e = env { p.environment = e }
    let pipe = Pipe()
    p.standardOutput = output == nil ? FileHandle.nullDevice : pipe
    p.standardError = output == nil ? FileHandle.nullDevice : pipe
    try! p.run()
    if let o = output { o.pointee = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
    p.waitUntilExit()
    return p.terminationStatus
}
func plist(_ app: URL, _ key: String) -> String? { AppUpdater.bundleInfo(app)?[key] as? String }

// MARK: Loopback-Testserver

final class TestServer {
    struct Response {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        var omitLength = false
    }
    private let lock = NSLock()
    /// Je Pfad eine Folge von Antworten: jede Anfrage nimmt die erste, die letzte bleibt stehen.
    private var routes: [String: [Response]] = [:]
    private(set) var requests: [(path: String, headers: [String: String])] = []
    let port: Int
    private let fd: Int32

    init() {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        self.fd = fd
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        listen(fd, 16)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        port = Int(UInt16(bigEndian: addr.sin_port))
        let t = Thread { [unowned self] in self.loop() }
        t.start()
    }

    func set(_ path: String, _ r: Response?) { lock.lock(); routes[path] = r.map { [$0] }; lock.unlock() }
    func setSequence(_ path: String, _ rs: [Response]) { lock.lock(); routes[path] = rs; lock.unlock() }
    func clearLog() { lock.lock(); requests.removeAll(); lock.unlock() }
    var requestCount: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
    func count(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; return requests.filter { $0.path == path }.count }
    var lastHeaders: [String: String] { lock.lock(); defer { lock.unlock() }; return requests.last?.headers ?? [:] }

    private func loop() {
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 { continue }
            var no: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &no, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global().async { self.handle(c) }
        }
    }

    private func handle(_ c: Int32) {
        defer { close(c) }
        var raw = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while raw.range(of: Data("\r\n\r\n".utf8)) == nil {
            let n = read(c, &buf, buf.count)
            if n <= 0 { return }
            raw.append(buf, count: n)
        }
        let head = String(decoding: raw, as: UTF8.self).components(separatedBy: "\r\n")
        let parts = head.first?.split(separator: " ") ?? []
        let path = parts.count > 1 ? String(parts[1]) : "/"
        var headers: [String: String] = [:]
        for line in head.dropFirst() where line.contains(":") {
            let kv = line.split(separator: ":", maxSplits: 1)
            headers[kv[0].trimmingCharacters(in: .whitespaces).lowercased()] = kv[1].trimmingCharacters(in: .whitespaces)
        }
        lock.lock()
        requests.append((path, headers))
        var r = Response(status: 404, body: Data("nicht gefunden".utf8))
        if var seq = routes[path], !seq.isEmpty {
            r = seq[0]
            if seq.count > 1 { seq.removeFirst(); routes[path] = seq }
        }
        lock.unlock()
        var out = "HTTP/1.1 \(r.status) X\r\nConnection: close\r\n"
        for (k, v) in r.headers { out += "\(k): \(v)\r\n" }
        if !r.omitLength { out += "Content-Length: \(r.body.count)\r\n" }
        out += "\r\n"
        var payload = Data(out.utf8)
        payload.append(r.body)
        payload.withUnsafeBytes { p in
            var off = 0
            while off < p.count {
                let n = write(c, p.baseAddress!.advanced(by: off), min(65536, p.count - off))
                if n <= 0 { return }
                off += n
            }
        }
    }
}

let realLogBefore = try? String(contentsOf: UpdateApplier.defaultLogURL, encoding: .utf8)
let server = TestServer()
let testKey = Curve25519.Signing.PrivateKey()
let otherKey = Curve25519.Signing.PrivateKey()
let pubB64 = testKey.publicKey.rawRepresentation.base64EncodedString()
let workRoot = work.appendingPathComponent("cache/Updates", isDirectory: true)
let cfg = AppUpdater.Configuration.loopbackForTests(port: server.port, publicKeyBase64: pubB64, workRoot: workRoot)
let base = "http://127.0.0.1:\(server.port)/updates/"
let zip3 = "Superbubble-0.3.0-build3-arm64.zip"
print("Loopback-Testserver: 127.0.0.1:\(server.port) (ephemerer Ed25519-Testschlüssel, kein Schlüsselbund)")

/// Test-Codeprüfung für ad-hoc signierte Testbundles: echte strikte Signaturprüfung OHNE Team-Requirement (nur hier).
let adhocValidator: (URL) throws -> Void = { app in
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(app as CFURL, SecCSFlags(), &code) == errSecSuccess, let code = code,
          SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures), nil) == errSecSuccess
    else { throw UpdateError.codeSignature("ad-hoc ungültig") }
}

func updater(build: Int = 2, os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
             validator: @escaping (URL) throws -> Void = adhocValidator) -> AppUpdater {
    AppUpdater(configuration: cfg, currentVersion: "0.2.0", currentBuild: build, osVersion: os, codeValidator: validator)
}

func manifestData(version: String = "0.3.0", build: Int = 3, minOS: String = "14.0", bundle: String = "com.m01n.superbubble",
                  url: String? = nil, sha: String = String(repeating: "a", count: 64), size: Int64 = 1000) -> Data {
    let m = UpdateManifest(schemaVersion: 1, bundleId: bundle, version: version, build: build, minOS: minOS, publishedAt: "2026-11-27T16:00:00Z",
                           url: url ?? base + "Superbubble-\(version)-build\(build)-arm64.zip", sha256: sha, size: size,
                           notes: .init(de: "Testnotiz", en: "Test note"))
    let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try! e.encode(m)
}
func sig(_ d: Data, key: Curve25519.Signing.PrivateKey = testKey) -> Data { Data((try! key.signature(for: d).base64EncodedString() + "\n").utf8) }
func publish(_ m: Data, signature: Data? = nil) {
    server.set("/updates/latest.json", .init(body: m))
    server.set("/updates/latest.json.sig", .init(body: signature ?? sig(m)))
}
func runCheck(_ u: AppUpdater) -> Result<AppUpdater.CheckResult, UpdateError>? {
    var r: Result<AppUpdater.CheckResult, UpdateError>?
    u.check { r = $0 }
    _ = waitUntil { r != nil }
    return r
}
func isFailure(_ r: Result<AppUpdater.CheckResult, UpdateError>?, _ e: UpdateError) -> Bool { if case .failure(let x)? = r { return x == e }; return false }

// MARK: A. Produktions-Konfiguration und URL-Regeln
print("— A. Produktion: feste Adressen, Schlüssel, URL-Regeln —")
let prod = AppUpdater.Configuration.production
let arch3 = AppUpdater.Resource.archive(expectedFileName: zip3)
check("Produktion: allowInsecureLoopbackForTests fest false, HTTPS auf superbubble.m01n.com",
      !prod.allowInsecureLoopbackForTests && prod.loopbackPort == nil
      && prod.manifestURL.absoluteString == "https://superbubble.m01n.com/updates/latest.json"
      && prod.signatureURL.absoluteString == "https://superbubble.m01n.com/updates/latest.json.sig")
check("Produktion: öffentlicher Ed25519-Schlüssel gültig (32 Byte), Limits 64 KiB / 1 KiB / 200 MiB, Neuabruf-Pause 0,35 s",
      (try? Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: prod.publicKeyBase64) ?? Data())) != nil
      && prod.maxManifestBytes == 65536 && prod.maxSignatureBytes == 1024 && prod.maxArchiveBytes == 209_715_200 && prod.signatureRetryDelay == 0.35)
let okZip = "https://superbubble.m01n.com/updates/" + zip3
let bad = ["http://superbubble.m01n.com/updates/" + zip3,
           "https://evil.example/updates/" + zip3,
           "https://superbubble.m01n.com.evil.example/updates/" + zip3,
           "https://superbubble.m01n.com:8443/updates/" + zip3,
           "https://superbubble.m01n.com/updates/../updates/" + zip3,
           "https://superbubble.m01n.com/updates/%2e%2e/" + zip3,
           "https://superbubble.m01n.com/updates/\(zip3)?x=1",
           "https://user@superbubble.m01n.com/updates/" + zip3,
           "https://superbubble.m01n.com/updates/Evil-0.3.0-build3-arm64.zip",
           "https://superbubble.m01n.com/" + zip3,
           "https://127.0.0.1/updates/" + zip3,
           "https://superbubble.m01n.com/updates/Superbubble-0.3.1-build4-arm64.zip"]
let rejected = bad.filter { !prod.permits(URL(string: $0), for: arch3) }
check("Produktions-URL-Regel: exakt erwartete ZIP-URL erlaubt; http/fremder Host/Port/../%2e/Query/User/Name/Pfad/Loopback/anderer gültiger ZIP-Name abgelehnt",
      prod.permits(URL(string: okZip), for: arch3) && rejected.count == bad.count, "abgelehnt \(rejected.count)/\(bad.count)")
check("Produktion: Manifest-/Signatur-URL nur exakt latest.json bzw. latest.json.sig",
      prod.permits(prod.manifestURL, for: .manifest) && !prod.permits(prod.manifestURL, for: .signature)
      && !prod.permits(URL(string: "https://superbubble.m01n.com/updates/latest.json"), for: arch3)
      && !prod.permits(URL(string: "http://127.0.0.1:\(server.port)/updates/latest.json"), for: .manifest))
check("Testkonfiguration: nur 127.0.0.1 mit genau diesem Port", cfg.permits(URL(string: base + "latest.json"), for: .manifest)
      && !cfg.permits(URL(string: "http://127.0.0.1:\(server.port + 1)/updates/latest.json"), for: .manifest)
      && !cfg.permits(URL(string: "http://localhost:\(server.port)/updates/latest.json"), for: .manifest))

// MARK: B. Manifest + Signatur über echten Loopback-Server
print("— B. Manifest & Ed25519 (echte HTTP-Anfragen an 127.0.0.1) —")
let good = manifestData()
publish(good)
server.clearLog()
if case .success(.available(let m))? = runCheck(updater()) {
    check("Gültige Ed25519-Signatur: Update 0.3.0 (Build 3) angeboten, genau 2 Anfragen", m.version == "0.3.0" && m.build == 3 && server.requestCount == 2)
} else { check("Gültige Ed25519-Signatur: Update angeboten", false) }
let h = server.lastHeaders
check("Neutrale Anfrage: User-Agent „Superbubble/0.2.0“, kein Cookie, Accept-Encoding identity",
      h["user-agent"] == "Superbubble/0.2.0" && h["cookie"] == nil && h["accept-encoding"] == "identity", "\(h["user-agent"] ?? "-")")
var tampered = good
tampered[tampered.index(tampered.startIndex, offsetBy: 40)] ^= 0x01
publish(tampered, signature: sig(good))
server.clearLog()
check("Dauerhaft manipuliertes Byte in latest.json: nach genau einem Neuabruf weiter abgelehnt (vor dem Parsen)",
      isFailure(runCheck(updater()), .badSignature) && server.count("/updates/latest.json") == 2 && server.count("/updates/latest.json.sig") == 2)
// Übergangsfenster beim Versionswechsel: altes Manifest + neue Signatur, beim Neuabruf passendes Paar
let older = manifestData(version: "0.2.5", build: 2)
server.setSequence("/updates/latest.json", [.init(body: older), .init(body: good)])
server.setSequence("/updates/latest.json.sig", [.init(body: sig(good)), .init(body: sig(good))])
server.clearLog()
let transition = runCheck(updater())
check("Übergang (erstes Paar inkonsistent, zweites gültig): nach einem Neuabruf angenommen",
      { if case .success(.available(let m))? = transition { return m.build == 3 }; return false }() && server.requestCount == 4)
publish(good, signature: sig(good, key: otherKey))
check("Signatur mit fremdem Schlüssel: abgelehnt", isFailure(runCheck(updater()), .badSignature))
publish(good, signature: Data("kein-base64!!\n".utf8))
check("Kaputte .sig: abgelehnt", isFailure(runCheck(updater()), .badSignature))
server.set("/updates/latest.json", .init(body: good)); server.set("/updates/latest.json.sig", nil)
check("Fehlende .sig (404): abgelehnt", isFailure(runCheck(updater()), .httpStatus(404)))
for (b, label) in [(2, "gleicher Build"), (1, "älterer Build")] {
    publish(manifestData(version: "0.2.0", build: b))
    check("Downgrade-Schutz (\(label) \(b) bei aktuellem Build 2): auf dem neuesten Stand",
          { if case .success(.upToDate)? = runCheck(updater()) { return true }; return false }())
}
publish(manifestData(minOS: "99.0"))
check("minOS 99.0: nicht installierbar (incompatibleOS)", { if case .success(.incompatibleOS)? = runCheck(updater()) { return true }; return false }())
check("minOS-Vergleich: 14.0 ≤ 14.0.1, 14.1 > 14.0.9, ungültige Angaben abgelehnt",
      AppUpdater.osSatisfies(minimum: "14.0", OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 1))
      && !AppUpdater.osSatisfies(minimum: "14.1", OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 9))
      && AppUpdater.parseOSVersion("14") == nil && AppUpdater.parseOSVersion("14.a") == nil)
publish(manifestData(bundle: "com.m01n.bubblehead"))
check("Falsche bundleId: abgelehnt", isFailure(runCheck(updater()), .wrongBundle))
publish(manifestData(url: "http://evil.example/updates/" + zip3))
check("Download-URL auf fremden Host (signiert!): abgelehnt", isFailure(runCheck(updater()), .blockedURL))
publish(manifestData(url: base + "Superbubble-0.4.0-build9-arm64.zip"))
check("Download-URL passt nicht zu Version/Build: abgelehnt", isFailure(runCheck(updater()), .blockedURL))
publish(manifestData(sha: "xyz"))
check("sha256 kein 64-Hex: abgelehnt", isFailure(runCheck(updater()), .badManifest("sha256")))
publish(manifestData(size: 300 * 1024 * 1024))
check("size > 200 MiB: abgelehnt", isFailure(runCheck(updater()), .tooLarge))

print("— C. Weiterleitungen & Größenlimits —")
server.set("/updates/latest.json", .init(status: 302, headers: ["Location": "http://evil.example/updates/latest.json"]))
check("Redirect auf fremden Host: abgelehnt", isFailure(runCheck(updater()), .blockedURL))
server.set("/updates/latest.json", .init(status: 302, headers: ["Location": "https://superbubble.m01n.com/updates/latest.json"]))
check("Redirect von Loopback auf HTTPS-Produktion (anderes Schema/Host): abgelehnt", isFailure(runCheck(updater()), .blockedURL))
server.set("/updates/latest.json", .init(status: 302, headers: ["Location": base + "../geheim/latest.json"]))
check("Redirect mit ..-Pfad: abgelehnt", { if case .failure(let e)? = runCheck(updater()) { return e == .blockedURL || e == .httpStatus(404) }; return false }())
server.set("/updates/latest.json", .init(status: 301, headers: ["Location": base + "latest.json.sig"]))
check("Redirect auf andere Ressource (latest.json -> .sig): abgelehnt", isFailure(runCheck(updater()), .blockedURL))
var big = Data(repeating: 0x20, count: 70 * 1024)
server.set("/updates/latest.json", .init(body: big))
check("Manifest > 64 KiB (Content-Length): abgelehnt", isFailure(runCheck(updater()), .tooLarge))
server.set("/updates/latest.json", .init(body: big, omitLength: true))
check("Manifest > 64 KiB ohne Content-Length (Streaming): abgelehnt", isFailure(runCheck(updater()), .tooLarge))
big = Data(repeating: 0x41, count: 2048)
server.set("/updates/latest.json", .init(body: good)); server.set("/updates/latest.json.sig", .init(body: big, omitLength: true))
check("Signatur > 1 KiB: abgelehnt", isFailure(runCheck(updater()), .tooLarge))

// MARK: D. Testbundles (Kopien des gebauten Bundles, ad-hoc signiert)
print("— D. Download, SHA-256, ZIP-Verzeichnis, Entpacken, Baum, Info.plist, Signatur —")
let bundles = work.appendingPathComponent("bundles", isDirectory: true)
try! fm.createDirectory(at: bundles, withIntermediateDirectories: true)
var madeBundles: [URL] = []
func makeBundle(_ name: String, version: String, build: Int, extra: ((URL) -> Void)? = nil) -> URL {
    let dir = bundles.appendingPathComponent(name, isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let app = dir.appendingPathComponent("Superbubble.app")
    try? fm.removeItem(at: app)
    sh("/usr/bin/ditto", [builtApp.path, app.path])
    let pl = app.appendingPathComponent("Contents/Info.plist").path
    sh("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleShortVersionString \(version)", pl])
    sh("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleVersion \(build)", pl])
    let ws = app.appendingPathComponent("Contents/MacOS/whisper-server").path
    try? fm.removeItem(atPath: ws)
    try! fm.copyItem(atPath: app.appendingPathComponent("Contents/MacOS/Superbubble").path, toPath: ws)
    extra?(app)
    sh("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "com.m01n.superbubble.whisper-server", ws])
    sh("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "com.m01n.superbubble", app.path])
    madeBundles.append(app)
    return app
}
func zip(_ app: URL, _ name: String) -> (URL, Data) {
    let out = work.appendingPathComponent(name)
    try? fm.removeItem(at: out)
    sh("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, out.path])
    return (out, fm.contents(atPath: out.path)!)
}
func hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
func runDownload(_ u: AppUpdater, _ m: UpdateManifest, progress: ((Double) -> Void)? = nil) -> Result<AppUpdater.VerifiedUpdate, UpdateError>? {
    var r: Result<AppUpdater.VerifiedUpdate, UpdateError>?
    u.downloadAndVerify(m, progress: { progress?($0) }) { r = $0 }
    _ = waitUntil(60) { r != nil }
    return r
}
func leftoverWorkDirs() -> [String] { ((try? fm.contentsOfDirectory(atPath: workRoot.path)) ?? []).filter { $0.hasPrefix("update-") } }
func dlFailure(_ r: Result<AppUpdater.VerifiedUpdate, UpdateError>?, _ match: (UpdateError) -> Bool) -> Bool {
    if case .failure(let e)? = r { return match(e) }; return false
}

let v3 = makeBundle("v3", version: "0.3.0", build: 3)
let (v3zipURL, v3zip) = zip(v3, zip3)
server.set("/updates/" + zip3, .init(body: v3zip))
func m3(sha: String? = nil, size: Int64? = nil, version: String = "0.3.0", url: String? = nil) -> UpdateManifest {
    try! JSONDecoder().decode(UpdateManifest.self, from: manifestData(version: version, url: url, sha: sha ?? hex(v3zip), size: size ?? Int64(v3zip.count)))
}
var progressSeen: [Double] = []
let okDl = runDownload(updater(), m3(), progress: { progressSeen.append($0) })
var verified: AppUpdater.VerifiedUpdate?
if case .success(let v)? = okDl { verified = v }
check("Echter Download (\(v3zip.count) Byte): Größe, SHA-256, ZIP-Verzeichnis, Entpacken, Baum, Info.plist, Test-Codeprüfung bestanden",
      verified != nil && plist(verified!.app, "CFBundleVersion") == "3", verified == nil ? "\(String(describing: okDl))" : "")
check("Fortschritt 0…1 gemeldet", !progressSeen.isEmpty && progressSeen.last == 1 && progressSeen == progressSeen.sorted())
if let v = verified {
    var st = stat(); lstat(v.workDir.path, &st)
    check("Arbeitsordner privat (0700, eigener Nutzer, kein Link)", (st.st_mode & 0o777) == 0o700 && st.st_uid == getuid() && (st.st_mode & S_IFMT) == S_IFDIR)
    var ast = stat(); lstat(v.workDir.appendingPathComponent(zip3).path, &ast)
    check("Archivdatei 0600 (O_EXCL|O_NOFOLLOW angelegt)", (ast.st_mode & 0o777) == 0o600)
}
check("Gleicher Build wie installiert: downloadAndVerify verweigert (notNewer), ohne Netz",
      dlFailure(runDownload(updater(build: 3), m3()), { $0 == .notNewer }))
check("Manipulierter SHA-256: abgelehnt und Temp-Datei/Ordner gelöscht",
      dlFailure(runDownload(updater(), m3(sha: String(repeating: "b", count: 64))), { $0 == .hashMismatch }) && leftoverWorkDirs().isEmpty)
check("Angekündigte Größe größer als Lieferung: abgelehnt, gelöscht",
      dlFailure(runDownload(updater(), m3(size: Int64(v3zip.count) + 10)), { $0 == .sizeMismatch }) && leftoverWorkDirs().isEmpty)
server.set("/updates/" + zip3, .init(body: v3zip + Data(repeating: 0, count: 5000), omitLength: true))
check("Lieferung größer als manifest.size (Streaming ohne Content-Length): sofort abgebrochen, gelöscht",
      dlFailure(runDownload(updater(), m3()), { $0 == .tooLarge }) && leftoverWorkDirs().isEmpty)
server.set("/updates/" + zip3, .init(status: 302, headers: ["Location": base + "Superbubble-0.3.1-build4-arm64.zip"]))
server.set("/updates/Superbubble-0.3.1-build4-arm64.zip", .init(body: v3zip))
check("Redirect des Archivs auf anderen GÜLTIGEN ZIP-Namen: abgelehnt (exakter Dateiname aus dem Manifest), gelöscht",
      dlFailure(runDownload(updater(), m3()), { $0 == .blockedURL }) && leftoverWorkDirs().isEmpty)
server.set("/updates/" + zip3, .init(body: v3zip))
check("Produktionsprüfung im echten Ablauf: ad-hoc signiertes Update strikt abgelehnt, gelöscht",
      dlFailure(runDownload(updater(validator: { try AppUpdater.verifyCodeSignature($0) }), m3()), { if case .codeSignature = $0 { return true }; return false })
      && leftoverWorkDirs().isEmpty)
server.set("/updates/Superbubble-0.3.1-build3-arm64.zip", .init(body: v3zip))   // Bundle 0.3.0 unter dem Namen von 0.3.1
let wrongInfo = runDownload(updater(), m3(version: "0.3.1"))
check("Info.plist passt nicht zum Manifest (0.3.1 vs. 0.3.0): abgelehnt, gelöscht",
      dlFailure(wrongInfo, { $0 == .bundleInfo("CFBundleShortVersionString") }) && leftoverWorkDirs().isEmpty, "\(String(describing: wrongInfo))")

// ZIP-Verzeichnis VOR dem Entpacken
print("— D2. ZIP-Verzeichnis vor ditto —")
check("Echtes ZIP: ZIP-Verzeichnis-Prüfung bestanden", (try? AppUpdater.inspectZip(v3zipURL)) != nil)
var bomb = v3zip
if let r = bomb.range(of: Data([0x50, 0x4b, 0x01, 0x02])) {   // erster zentraler Verzeichniseintrag: entpackte Größe auf ~2 GiB setzen
    let at = r.lowerBound + 24
    bomb.replaceSubrange(at..<(at + 4), with: [0xFF, 0xFF, 0xFF, 0x7F])
}
let bombURL = work.appendingPathComponent("bombe.zip")
try! bomb.write(to: bombURL)
var bombWhy = ""
do { try AppUpdater.inspectZip(bombURL) } catch { bombWhy = "\(error)" }
check("ZIP mit deklarierter entpackter Größe > 1 GiB: vor ditto abgelehnt", bombWhy.contains("1 GiB"), bombWhy)
server.set("/updates/" + zip3, .init(body: bomb))
let bombDl = runDownload(updater(), m3(sha: hex(bomb), size: Int64(bomb.count)))
check("… auch im echten Ablauf (signiert, Hash stimmt): unsafeArchive, nichts entpackt, gelöscht",
      dlFailure(bombDl, { if case .unsafeArchive(let w) = $0 { return w.contains("ZIP") }; return false }) && leftoverWorkDirs().isEmpty)
server.set("/updates/" + zip3, .init(body: v3zip))
let nestedApp = makeBundle("nested", version: "0.3.0", build: 3) { app in
    try! fm.createDirectory(at: app.appendingPathComponent("Contents/Resources/Extra.app/Contents"), withIntermediateDirectories: true)
}
let (nestedZipURL, _) = zip(nestedApp, "nested.zip")
check("ZIP mit verschachteltem Contents/Resources/Extra.app: vor ditto abgelehnt", (try? AppUpdater.inspectZip(nestedZipURL)) == nil)
let twoRoots = work.appendingPathComponent("zwei-wurzeln", isDirectory: true)
try! fm.createDirectory(at: twoRoots, withIntermediateDirectories: true)
sh("/usr/bin/ditto", [v3.path, twoRoots.appendingPathComponent("Superbubble.app").path])
fm.createFile(atPath: twoRoots.appendingPathComponent("beigabe.txt").path, contents: Data("x".utf8))
let twoZip = work.appendingPathComponent("zwei.zip")
sh("/usr/bin/ditto", ["-c", "-k", twoRoots.path, twoZip.path])
check("ZIP mit Eintrag außerhalb von Superbubble.app/: vor ditto abgelehnt", (try? AppUpdater.inspectZip(twoZip)) == nil)
check("ZIP-Pfadregeln: absolut, .., Backslash, verschachtelte App abgelehnt; normale Pfade erlaubt",
      ["/etc/x", "Superbubble.app/../x", "Superbubble.app\\x", "Superbubble.app/Contents/Plug.APP/", "Other.app/x", "../Superbubble.app/x"]
        .allSatisfy { (try? AppUpdater.checkArchivePath($0)) == nil }
      && ["Superbubble.app/", "Superbubble.app/Contents/MacOS/Superbubble", "Superbubble.app/Contents/._CodeResources"]
        .allSatisfy { (try? AppUpdater.checkArchivePath($0)) != nil })

// ZIP64-Felder mit Werten nahe UInt64.max: sauberer Fehler statt Integer-Überlauf (ein Absturz beendete diesen Prozess).
func le(_ v: UInt64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8((v >> (8 * UInt64($0))) & 0xFF) } }
func zip64Tail(recordAt rec: UInt64, entries: UInt64, cdSize: UInt64, cdOffset: UInt64) -> [UInt8] {
    var r: [UInt8] = le(0x0606_4b50, 4) + le(44, 8) + le(45, 2) + le(45, 2) + le(0, 4) + le(0, 4)
    r += le(entries, 8) + le(entries, 8) + le(cdSize, 8) + le(cdOffset, 8)                            // 56 Byte
    let locator = le(0x0706_4b50, 4) + le(0, 4) + le(rec, 8) + le(1, 4)                                 // 20 Byte
    let eocd = le(0x0605_4b50, 4) + le(0xFFFF, 2) + le(0xFFFF, 2) + le(0xFFFF, 2) + le(0xFFFF, 2)
        + le(0xFFFF_FFFF, 4) + le(0xFFFF_FFFF, 4) + le(0, 2)                                            // 22 Byte
    return r + locator + eocd
}
func cdEntry(_ name: String, uncompressed: UInt64, zip64: Bool) -> [UInt8] {
    let n = Array(name.utf8)
    let extra: [UInt8] = zip64 ? le(0x0001, 2) + le(8, 2) + le(uncompressed, 8) : []
    return le(0x0201_4b50, 4) + le(45, 2) + le(45, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 4)
        + le(0, 4) + le(zip64 ? 0xFFFF_FFFF : uncompressed, 4) + le(UInt64(n.count), 2) + le(UInt64(extra.count), 2)
        + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(0, 4) + n + extra
}
func zip64Why(_ name: String, _ bytes: [UInt8]) -> String {
    let u = work.appendingPathComponent(name)
    try! Data(bytes).write(to: u)
    do { try AppUpdater.inspectZip(u); return "angenommen!" } catch { return "\(error)" }
}
let ovCD = zip64Why("zip64-cd-ueberlauf.zip", zip64Tail(recordAt: 0, entries: 1, cdSize: 0x100, cdOffset: 0xFFFF_FFFF_FFFF_FFF0))
check("ZIP64: Verzeichnis-Offset + Größe läuft über: sauberer Fehler statt Absturz", ovCD.contains("Zahlenüberlauf"), ovCD)
let ovRec = zip64Why("zip64-locator-ueberlauf.zip", zip64Tail(recordAt: 0xFFFF_FFFF_FFFF_FFF0, entries: 1, cdSize: 0x100, cdOffset: 0))
check("ZIP64: Locator zeigt auf Offset nahe UInt64.max: sauberer Fehler statt Absturz", ovRec.contains("Zahlenüberlauf"), ovRec)
let sumCD = cdEntry("Superbubble.app/", uncompressed: 1, zip64: false) + cdEntry("Superbubble.app/x", uncompressed: UInt64.max, zip64: true)
let sumEOCD = le(0x0605_4b50, 4) + le(0, 2) + le(0, 2) + le(2, 2) + le(2, 2) + le(UInt64(sumCD.count), 4) + le(0, 4) + le(0, 2)
let ovSum = zip64Why("zip64-summe-ueberlauf.zip", sumCD + sumEOCD)
check("ZIP64: Summe der entpackten Größen läuft über (1 + UInt64.max): sauberer Fehler statt Absturz", ovSum.contains("Zahlenüberlauf"), ovSum)

// Dateideskriptor-Limit erschöpft: Archivdatei nicht anlegbar -> Fehler und KEIN leerer Arbeitsordner (rmdir braucht kein FD).
do {
    let u = updater(), m = m3()
    let before = leftoverWorkDirs()
    var saved = rlimit(); getrlimit(RLIMIT_NOFILE, &saved)
    var lowered = saved; lowered.rlim_cur = min(saved.rlim_cur, 1024)
    setrlimit(RLIMIT_NOFILE, &lowered)
    var fillers: [Int32] = []
    while fillers.count < 2048 { let f = open("/dev/null", O_RDONLY | O_CLOEXEC); if f < 0 { break }; fillers.append(f) }
    let exhausted = open("/dev/null", O_RDONLY | O_CLOEXEC) < 0 && errno == EMFILE
    var r: Result<AppUpdater.VerifiedUpdate, UpdateError>?
    u.downloadAndVerify(m, progress: { _ in }) { r = $0 }   // synchroner Teil (Ordner, open) läuft hier, unter dem Limit
    for f in fillers { close(f) }
    setrlimit(RLIMIT_NOFILE, &saved)
    _ = waitUntil(5) { r != nil }
    check("FD-Limit erschöpft: staging(\"archive\"), kein leerer Arbeitsordner zurück",
          exhausted && dlFailure(r, { $0 == .staging("archive") }) && before.isEmpty && leftoverWorkDirs().isEmpty,
          "erschöpft \(exhausted), \(String(describing: r)), Reste \(leftoverWorkDirs())")
}

// Path-Traversal & unsichere Bäume (nach dem Entpacken)
print("— D3. Baum nach dem Entpacken —")
func tree(_ name: String, _ build: (URL) -> Void) -> URL {
    let ex = work.appendingPathComponent("baum-" + name, isDirectory: true)
    try? fm.removeItem(at: ex)
    try! fm.createDirectory(at: ex.appendingPathComponent("Superbubble.app/Contents/MacOS"), withIntermediateDirectories: true)
    fm.createFile(atPath: ex.appendingPathComponent("Superbubble.app/Contents/MacOS/x").path, contents: Data("x".utf8))
    build(ex)
    return ex
}
func rejectsTree(_ ex: URL) -> Bool { (try? AppUpdater.validateExtractedTree(ex)) == nil }
check("Baum ok: innerer relativer Link erlaubt", !rejectsTree(tree("ok") { ex in
    try! fm.createSymbolicLink(atPath: ex.appendingPathComponent("Superbubble.app/Contents/link").path, withDestinationPath: "MacOS/x") }))
check("Path-Traversal-Link (../../..) abgelehnt", rejectsTree(tree("traversal") { ex in
    try! fm.createSymbolicLink(atPath: ex.appendingPathComponent("Superbubble.app/Contents/MacOS/evil").path, withDestinationPath: "../../../../../../etc") }))
check("Absoluter Link abgelehnt", rejectsTree(tree("absolut") { ex in
    try! fm.createSymbolicLink(atPath: ex.appendingPathComponent("Superbubble.app/Contents/abs").path, withDestinationPath: "/Applications") }))
check("Link auf Bundle-Wurzel-Nachbarn (..) abgelehnt", rejectsTree(tree("nachbar") { ex in
    try! fm.createSymbolicLink(atPath: ex.appendingPathComponent("Superbubble.app/up").path, withDestinationPath: "..") }))
check("Zusätzliche (versteckte) App neben Superbubble.app abgelehnt", rejectsTree(tree("zweite") { ex in
    try! fm.createDirectory(at: ex.appendingPathComponent(".Hidden.app"), withIntermediateDirectories: true) }))
check("Verschachteltes Contents/Resources/Extra.app (tiefe Ebene) abgelehnt", rejectsTree(tree("verschachtelt") { ex in
    try! fm.createDirectory(at: ex.appendingPathComponent("Superbubble.app/Contents/Resources/Extra.app"), withIntermediateDirectories: true) }))
check("Verschachtelte App in Großschreibung (Plug.APP) abgelehnt", rejectsTree(tree("gross") { ex in
    try! fm.createDirectory(at: ex.appendingPathComponent("Superbubble.app/Contents/Plug.APP"), withIntermediateDirectories: true) }))
check("Superbubble.app selbst als Link abgelehnt", { () -> Bool in
    let ex = work.appendingPathComponent("baum-applink", isDirectory: true)
    try? fm.removeItem(at: ex); try! fm.createDirectory(at: ex, withIntermediateDirectories: true)
    try! fm.createSymbolicLink(atPath: ex.appendingPathComponent("Superbubble.app").path, withDestinationPath: v3.path)
    return rejectsTree(ex) }())
check("FIFO/Sonderdatei abgelehnt", rejectsTree(tree("fifo") { ex in _ = mkfifo(ex.appendingPathComponent("Superbubble.app/Contents/pipe").path, 0o600) }))
check("setuid-Datei abgelehnt", rejectsTree(tree("setuid") { ex in _ = chmod(ex.appendingPathComponent("Superbubble.app/Contents/MacOS/x").path, 0o4755) }))
var setgidSet = false
check("setgid auf Unterordner abgelehnt", rejectsTree(tree("setgid-ordner") { ex in
    let d = ex.appendingPathComponent("Superbubble.app/Contents/MacOS").path
    _ = chown(d, getuid(), getgid())   // eigene Gruppe, sonst ignoriert macOS das setgid-Bit (/tmp gehört wheel)
    _ = chmod(d, 0o2755)
    var st = stat(); lstat(d, &st); setgidSet = (st.st_mode & S_ISGID) != 0
}) && setgidSet, setgidSet ? "" : "setgid-Bit ließ sich nicht setzen")
let evil = makeBundle("evil", version: "0.3.0", build: 3) { app in
    try! fm.createSymbolicLink(atPath: app.appendingPathComponent("Contents/Resources/ausbruch").path, withDestinationPath: "../../../../../../../../etc/hosts")
}
let (_, evilZip) = zip(evil, "evil.zip")
server.set("/updates/" + zip3, .init(body: evilZip))
check("ZIP mit Path-Traversal-Link (signiert, Hash stimmt): nach dem Entpacken abgelehnt, gelöscht",
      dlFailure(runDownload(updater(validator: { _ in }), m3(sha: hex(evilZip), size: Int64(evilZip.count))), { if case .unsafeArchive = $0 { return true }; return false })
      && leftoverWorkDirs().isEmpty)
server.set("/updates/" + zip3, .init(body: v3zip))

// Echte Apple-Codesignatur
print("— E. Security.framework: echte Codesignatur —")
var adhocReason = ""
do { try AppUpdater.verifyCodeSignature(v3); adhocReason = "angenommen!" } catch let e as UpdateError { if case .codeSignature(let w) = e { adhocReason = w } } catch {}
check("Ad-hoc signierte Fake-App: vom Produktions-Requirement (UA3AACQWP2 + Hardened Runtime) strikt abgelehnt",
      !adhocReason.isEmpty && adhocReason != "angenommen!", String(adhocReason.prefix(90)))
let hardenedFake = makeBundle("hardened-adhoc", version: "0.3.0", build: 3)
sh("/usr/bin/codesign", ["--force", "--sign", "-", "--options", "runtime", "--identifier", "com.m01n.superbubble", hardenedFake.path])
check("Ad-hoc + Hardened Runtime (ohne Apple-Anker/Team): ebenfalls abgelehnt", (try? AppUpdater.verifyCodeSignature(hardenedFake)) == nil)
let live = URL(fileURLWithPath: "/Applications/Superbubble.app")
if fm.fileExists(atPath: live.path) {
    var why = "ok"
    do { try AppUpdater.verifyCodeSignature(live) } catch { why = "\(error)" }
    check("Rein lesend: /Applications/Superbubble.app (Developer ID UA3AACQWP2, Hardened Runtime) besteht die Produktionsprüfung", why == "ok", why)
    check("Rein lesend: falsches Team-Requirement lehnt dieselbe echte App ab",
          (try? AppUpdater.verifyCodeSignature(live, requirement: "anchor apple generic and identifier \"com.m01n.superbubble\" and certificate leaf[subject.OU] = \"AAAAAAAAAA\"")) == nil)
} else { print("[INFO] /Applications/Superbubble.app fehlt – positive Produktionsprüfung übersprungen") }
let tamper = makeBundle("tamper", version: "0.3.0", build: 3)
try! Data("manipuliert".utf8).write(to: tamper.appendingPathComponent("Contents/Resources/Shaders.metal"))
check("Nach dem Signieren veränderte Ressource: strikte Signaturprüfung schlägt an", (try? adhocValidator(tamper)) == nil && (try? adhocValidator(v3)) != nil)

// MARK: F. Installierbarkeit
print("— F. Installierbarkeit (Fallback statt Schreibversuch) —")
let progDir = work.appendingPathComponent("Programme", isDirectory: true)
try! fm.createDirectory(at: progDir, withIntermediateDirectories: true)
let target = progDir.appendingPathComponent("Superbubble.app")
let v2 = makeBundle("v2", version: "0.2.0", build: 2)
sh("/usr/bin/ditto", [v2.path, target.path]); madeBundles.append(target)
check("Beschreibbarer Ort: direkter Tausch möglich", AppUpdater.installability(of: target).isDirect)
check("Probe hinterlässt nichts im Elternordner", ((try? fm.contentsOfDirectory(atPath: progDir.path)) ?? []) == ["Superbubble.app"])
let trans = work.appendingPathComponent("AppTranslocation/ABCD/d", isDirectory: true)
try! fm.createDirectory(at: trans, withIntermediateDirectories: true)
sh("/usr/bin/ditto", [v3.path, trans.appendingPathComponent("Superbubble.app").path]); madeBundles.append(trans.appendingPathComponent("Superbubble.app"))
check("App Translocation erkannt: manueller Weg", AppUpdater.installability(of: trans.appendingPathComponent("Superbubble.app")) == .manual(.translocated))
let roParent = work.appendingPathComponent("nurlesen", isDirectory: true)
try! fm.createDirectory(at: roParent, withIntermediateDirectories: true)
sh("/usr/bin/ditto", [v3.path, roParent.appendingPathComponent("Superbubble.app").path]); madeBundles.append(roParent.appendingPathComponent("Superbubble.app"))
chmod(roParent.path, 0o555)
check("Elternordner ohne Schreibrecht: manueller Weg", AppUpdater.installability(of: roParent.appendingPathComponent("Superbubble.app")) == .manual(.notWritable))
chmod(roParent.path, 0o755)
check("Bubblehead.app: nie Ziel eines Selbst-Tauschs", AppUpdater.installability(of: URL(fileURLWithPath: "/Applications/Bubblehead.app")) == .manual(.unexpectedLocation))
let dmgSrc = work.appendingPathComponent("dmg-quelle", isDirectory: true)
try! fm.createDirectory(at: dmgSrc.appendingPathComponent("Superbubble.app/Contents"), withIntermediateDirectories: true)
let dmg = work.appendingPathComponent("ro.dmg"), mnt = work.appendingPathComponent("mnt", isDirectory: true)
try! fm.createDirectory(at: mnt, withIntermediateDirectories: true)
sh("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", dmgSrc.path, "-format", "UDRO", "-volname", "SBTest", dmg.path])
if sh("/usr/bin/hdiutil", ["attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mnt.path, dmg.path]) == 0 {
    check("Read-Only-Volume (eigenes DMG): manueller Weg statt Schreibversuch",
          AppUpdater.installability(of: mnt.appendingPathComponent("Superbubble.app")) == .manual(.readOnlyVolume))
    sh("/usr/bin/hdiutil", ["detach", "-quiet", mnt.path])
} else { check("Read-Only-DMG einhängbar", false) }

// MARK: G. Staging + Helfer `--apply-update`
print("— G. Staging, Helfer-Prüfungen vor/nach dem Warten, echter RENAME_SWAP —")
func targetBuild() -> String? { plist(target, "CFBundleVersion") }
func stagingDirs(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(".Superbubble-update-") } }
let logURL = work.appendingPathComponent("updater.log")
func logText() -> String { (try? String(contentsOf: logURL, encoding: .utf8)) ?? "" }
func spawnSleeper(_ s: String) -> Process {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = [s]; try! p.run(); return p
}
let deadPID: pid_t = { let p = spawnSleeper("0.05"); p.waitUntilExit(); return p.processIdentifier }()
func helperArgs(_ st: AppUpdater.StagedInstall, pid: pid_t = deadPID, cleanup: URL? = nil, extra: [String] = []) -> [String] {
    ["/x", "--apply-update", "--pid", "\(pid)", "--target", st.target.path, "--staged", st.stagedApp.path,
     "--cleanup", (cleanup ?? st.stagingDir).path, "--no-relaunch", "--log", logURL.path] + extra
}
/// In-Process-Helfer mit Test-Codeprüfung (nur in diesem Prüfwerkzeug).
func applyInProcess(_ a: [String], own: URL?) -> Int32 { UpdateApplier.run(a, ownBundle: own, codeValidator: adhocValidator) }
func runBinary(_ exe: URL, _ a: [String]) -> Int32 {
    let p = Process(); p.executableURL = exe; p.arguments = Array(a.dropFirst())
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try! p.run(); p.waitUntilExit(); return p.terminationStatus
}
server.set("/updates/" + zip3, .init(body: v3zip))
verified = nil
if case .success(let v)? = runDownload(updater(), m3()) { verified = v }
if let v = verified {
    // 0. stageForInstall verweigert einen nicht neueren Build (Ziel hat schon Build 3)
    let t3dir = work.appendingPathComponent("schon3", isDirectory: true)
    try! fm.createDirectory(at: t3dir, withIntermediateDirectories: true)
    sh("/usr/bin/ditto", [v3.path, t3dir.appendingPathComponent("Superbubble.app").path]); madeBundles.append(t3dir.appendingPathComponent("Superbubble.app"))
    check("stageForInstall: Ziel hat bereits Build 3 -> notNewer, kein Staging-Ordner",
          { do { _ = try AppUpdater.stageForInstall(v, target: t3dir.appendingPathComponent("Superbubble.app"), codeValidator: adhocValidator); return false }
            catch { return (error as? UpdateError) == .notNewer } }() && stagingDirs(t3dir).isEmpty)

    // 1. ECHTES Produktions-Binary (ad-hoc Staging): strikt Exit 65, Ziel unverändert
    let stP = try! AppUpdater.stageForInstall(v, target: target, codeValidator: adhocValidator)
    var sst = stat(); lstat(stP.stagingDir.path, &sst)
    check("Staging: .Superbubble-update-<uuid> direkt neben dem Ziel, 0700, selbes Volume, erneut geprüft",
          stP.stagingDir.deletingLastPathComponent().path == progDir.path && (sst.st_mode & 0o777) == 0o700 && plist(stP.stagedApp, "CFBundleVersion") == "3")
    let rcProd = runBinary(stP.stagedApp.appendingPathComponent("Contents/MacOS/Superbubble"), helperArgs(stP))
    check("Echtes gebautes Binary --apply-update mit ad-hoc signiertem Staging: Exit 65 (Apple-Signatur), Ziel Build 2, nichts gelöscht",
          rcProd == 65 && targetBuild() == "2" && stagingDirs(progDir).count == 1 && logText().contains("Codesignatur"), "rc \(rcProd)")
    try? fm.removeItem(at: stP.stagingDir)

    // 2. Simulierter Fehler: alte Instanz beendet sich nicht -> 66, Ziel unverändert, Staging (geprüft) entfernt
    let st1 = try! AppUpdater.stageForInstall(v, target: target, codeValidator: adhocValidator)
    let alive = spawnSleeper("30")
    let log1 = logText().count
    let rc1 = applyInProcess(helperArgs(st1, pid: alive.processIdentifier, extra: ["--timeout", "0.5"]), own: st1.stagedApp)
    alive.terminate()
    check("Alte Instanz beendet sich nicht: Exit 66, alte Kopie unversehrt (Build 2), Staging entfernt (und so protokolliert)",
          rc1 == 66 && targetBuild() == "2" && stagingDirs(progDir).isEmpty && String(logText().dropFirst(log1)).contains("Staging entfernt"), "rc \(rc1)")

    // 2b. Timeout, aber die Staging-App wurde während des Wartens ersetzt (gleicher Name, neue Inode): nichts löschen
    let st1b = try! AppUpdater.stageForInstall(v, target: target, codeValidator: adhocValidator)
    let alive1b = spawnSleeper("30")
    let aside1b = work.appendingPathComponent("staging-alt-1b", isDirectory: true)
    try! fm.createDirectory(at: aside1b, withIntermediateDirectories: true)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {   // nach der ersten Prüfung, während des Wartens
        try? fm.moveItem(at: st1b.stagedApp, to: aside1b.appendingPathComponent("Superbubble.app"))
        _ = sh("/usr/bin/ditto", [aside1b.appendingPathComponent("Superbubble.app").path, st1b.stagedApp.path])
    }
    madeBundles += [st1b.stagedApp, aside1b.appendingPathComponent("Superbubble.app")]
    let log1b = logText().count
    let rc1b = applyInProcess(helperArgs(st1b, pid: alive1b.processIdentifier, extra: ["--timeout", "1.0"]), own: st1b.stagedApp)
    alive1b.terminate()
    check("Timeout mit während des Wartens ersetzter Staging-App: Exit 66, Ziel Build 2, Staging NICHT gelöscht",
          rc1b == 66 && targetBuild() == "2" && fm.fileExists(atPath: st1b.stagedApp.path)
          && String(logText().dropFirst(log1b)).contains("Staging NICHT entfernt: Bundle im Staging ist nicht das erwartete"), "rc \(rc1b)")
    try? fm.removeItem(at: st1b.stagingDir); try? fm.removeItem(at: aside1b)

    // 2c. FD-verankertes Aufräumen direkt (removeBoundCleanup): nur gemerkter Ordner + gemerktes Bundle, Links nie verfolgt
    do {
        func ident(_ u: URL) -> [UInt64] { var s = stat(); lstat(u.path, &s); return [UInt64(UInt32(bitPattern: s.st_dev)), UInt64(s.st_ino)] }
        let outsideDir = work.appendingPathComponent("aussen-bleibt", isDirectory: true)
        try? fm.removeItem(at: outsideDir); try! fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let outsideFile = outsideDir.appendingPathComponent("wichtig.txt")
        try! Data("BLEIBT".utf8).write(to: outsideFile)
        func fresh(_ name: String) -> (URL, URL, [UInt64], [UInt64]) {
            let c = work.appendingPathComponent(".Superbubble-update-\(name)", isDirectory: true)
            try? fm.removeItem(at: c)
            try! AppUpdater.makePrivateDirectory(c)
            let b = c.appendingPathComponent("Superbubble.app", isDirectory: true)
            try! fm.createDirectory(at: b.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            try! Data("x".utf8).write(to: b.appendingPathComponent("Contents/MacOS/Superbubble"))
            return (c, b, ident(c), ident(b))
        }
        // a) verändertes/ersetztes Bundle, zusätzlicher Eintrag, fremder Ordner, nicht mehr privat: nichts gelöscht
        var (c, b, idC, idB) = fresh("ersetzt")
        try! fm.removeItem(at: b); try! fm.createDirectory(at: b.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let whyReplaced = UpdateApplier.removeBoundCleanup(c, folder: idC, bundle: idB)
        let keptReplaced = fm.fileExists(atPath: b.appendingPathComponent("Contents").path)
        try? fm.removeItem(at: c)
        (c, b, idC, idB) = fresh("zusatz")
        try! Data("fremd".utf8).write(to: c.appendingPathComponent("fremd.txt"))
        let whyExtra = UpdateApplier.removeBoundCleanup(c, folder: idC, bundle: idB)
        let keptExtra = fm.fileExists(atPath: b.appendingPathComponent("Contents/MacOS/Superbubble").path) && fm.fileExists(atPath: c.appendingPathComponent("fremd.txt").path)
        try? fm.removeItem(at: c)
        (c, b, idC, idB) = fresh("ordner")
        let whyFolder = UpdateApplier.removeBoundCleanup(c, folder: ident(work), bundle: idB)
        chmod(c.path, 0o755)
        let whyMode = UpdateApplier.removeBoundCleanup(c, folder: idC, bundle: idB)
        let keptFolder = fm.fileExists(atPath: b.appendingPathComponent("Contents/MacOS/Superbubble").path)
        try? fm.removeItem(at: c)
        check("removeBoundCleanup: ersetztes Bundle, zusätzlicher Eintrag, fremder Ordner, 0755 -> Grund gemeldet, nichts gelöscht",
              whyReplaced?.contains("nicht das erwartete") == true && keptReplaced && whyExtra?.contains("mehr als Superbubble.app") == true && keptExtra
              && whyFolder?.contains("nicht mehr der geprüfte") == true && whyMode?.contains("0700") == true && keptFolder,
              [whyReplaced, whyExtra, whyFolder, whyMode].map { $0 ?? "nil" }.joined(separator: " | "))
        // b) Links im Bundle (auf Datei und Ordner außerhalb): nur die Links selbst entfernt, Ziele unangetastet
        (c, b, idC, idB) = fresh("links")
        try! fm.createSymbolicLink(atPath: b.appendingPathComponent("Contents/datei-link").path, withDestinationPath: outsideFile.path)
        try! fm.createSymbolicLink(atPath: b.appendingPathComponent("Contents/ordner-link").path, withDestinationPath: outsideDir.path)
        let whyLinks = UpdateApplier.removeBoundCleanup(c, folder: idC, bundle: idB)
        check("removeBoundCleanup: Links im Bundle nur selbst entfernt, Staging ganz weg, Ziele außerhalb unverändert",
              whyLinks == nil && !fm.fileExists(atPath: c.path) && fm.contents(atPath: outsideFile.path) == Data("BLEIBT".utf8)
              && (try? fm.contentsOfDirectory(atPath: outsideDir.path)) == ["wichtig.txt"], whyLinks ?? "entfernt")
        // c) Löschen scheitert (schreibgeschützter Unterordner): ehrlicher Grund, Staging-Ordner bleibt
        (c, b, idC, idB) = fresh("schreibschutz")
        chmod(b.appendingPathComponent("Contents/MacOS").path, 0o500)
        let whyRO = UpdateApplier.removeBoundCleanup(c, folder: idC, bundle: idB)
        check("removeBoundCleanup: Löschen scheitert (Unterordner 0500): Grund mit errno 13, Staging-Ordner bleibt",
              whyRO?.contains("errno 13") == true && fm.fileExists(atPath: c.path), whyRO ?? "nil")
        chmod(b.appendingPathComponent("Contents/MacOS").path, 0o700)
        try? fm.removeItem(at: c); try? fm.removeItem(at: outsideDir)
    }
    // 2d. Löschen scheitert im echten Helfer-Ablauf (Timeout): Protokoll nennt den Fehler statt „Staging entfernt“
    do {
        let stRO = try! AppUpdater.stageForInstall(v, target: target, codeValidator: adhocValidator)
        let roDir = stRO.stagedApp.appendingPathComponent("Contents/Resources/de.lproj")
        chmod(roDir.path, 0o500)
        let aliveRO = spawnSleeper("30")
        let logRO = logText().count
        let rcRO = applyInProcess(helperArgs(stRO, pid: aliveRO.processIdentifier, extra: ["--timeout", "0.5"]), own: stRO.stagedApp)
        aliveRO.terminate()
        let newLog = String(logText().dropFirst(logRO))
        check("Timeout, Löschen scheitert (schreibgeschützter Ordner im Staging): Exit 66, Protokoll „NICHT entfernt … errno 13“, kein „Staging entfernt“",
              rcRO == 66 && targetBuild() == "2" && newLog.contains("Staging NICHT entfernt") && newLog.contains("errno 13")
              && !newLog.contains("Staging entfernt") && fm.fileExists(atPath: stRO.stagingDir.path), "rc \(rcRO), \(newLog.split(separator: "\n").last ?? "")")
        chmod(roDir.path, 0o755)
        try? fm.removeItem(at: stRO.stagingDir)
    }
    let applierSrc = (try? String(contentsOf: srcDir.appendingPathComponent("AppUpdater.swift"), encoding: .utf8)) ?? ""
    check("Helfer: alle drei Löschzweige FD-verankert (Timeout/Swap-Fehler: Staging-App, nach dem Tausch: altes Ziel), kein rekursives removeItem",
          applierSrc.components(separatedBy: "removeBoundCleanup(cleanup, folder: before[2], bundle: before[1])").count == 3
          && applierSrc.components(separatedBy: "removeBoundCleanup(cleanup, folder: before[2], bundle: before[0])").count == 2
          && !applierSrc.contains("removeItem(at: cleanup)") && !applierSrc.contains("if cleanupProblem(cleanup) == nil"))

    // 3. Reihe von Ablehnungen VOR dem Warten (je ein frisches Staging)
    func refuses(_ label: String, expect: String, prepare: (AppUpdater.StagedInstall) -> (args: [String], own: URL?)) {
        let st = try! AppUpdater.stageForInstall(v, target: target, codeValidator: adhocValidator)
        let (a, own) = prepare(st)
        let before = logText().count
        let rc = applyInProcess(a, own: own)
        let newLog = String(logText().dropFirst(before))
        check(label, rc == 65 && targetBuild() == "2" && newLog.contains(expect), "rc \(rc), \(newLog.split(separator: "\n").last ?? "")")
        try? fm.removeItem(at: st.stagingDir)
    }
    refuses("Helfer läuft nicht aus dem neuen Bundle: 65", expect: "nicht aus dem neuen Bundle") { st in (helperArgs(st), builtApp) }
    refuses("Staging-Ordner nicht privat (0755): 65", expect: "nicht privat") { st in chmod(st.stagingDir.path, 0o755); return (helperArgs(st), st.stagedApp) }
    refuses("Staging-Ordner enthält zusätzlich eine Datei: 65 (nichts mitgelöscht)", expect: "mehr als Superbubble.app") { st in
        fm.createFile(atPath: st.stagingDir.appendingPathComponent("fremd.txt").path, contents: Data("bleibt".utf8))
        return (helperArgs(st), st.stagedApp)
    }
    refuses("Staging-App nicht neuer (Build 2 auf Build 2): 65", expect: "nicht neuer") { st in
        sh("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleVersion 2", st.stagedApp.appendingPathComponent("Contents/Info.plist").path])
        return (helperArgs(st), st.stagedApp)
    }
    refuses("Staging mit verschachtelter App (Baumprüfung im Helfer): 65", expect: "Baumprüfung") { st in
        try! fm.createDirectory(at: st.stagedApp.appendingPathComponent("Contents/Resources/Extra.app"), withIntermediateDirectories: true)
        return (helperArgs(st), st.stagedApp)
    }
    refuses("Staging-App ohne whisper-server: 65", expect: "Programmdateien") { st in
        try! fm.removeItem(at: st.stagedApp.appendingPathComponent("Contents/MacOS/whisper-server"))
        return (helperArgs(st), st.stagedApp)
    }
    refuses("macOS zu alt für LSMinimumSystemVersion der Staging-App: 65", expect: "macOS zu alt") { st in
        sh("/usr/libexec/PlistBuddy", ["-c", "Set :LSMinimumSystemVersion 99.0", st.stagedApp.appendingPathComponent("Contents/Info.plist").path])
        return (helperArgs(st), st.stagedApp)
    }
    let bhDir = work.appendingPathComponent("bh", isDirectory: true)
    try! fm.createDirectory(at: bhDir, withIntermediateDirectories: true)
    let bh = bhDir.appendingPathComponent("Bubblehead.app")
    sh("/usr/bin/ditto", [target.path, bh.path]); madeBundles.append(bh)
    let bhStage = bhDir.appendingPathComponent(".Superbubble-update-test", isDirectory: true)
    try! AppUpdater.makePrivateDirectory(bhStage)
    sh("/usr/bin/ditto", [v.app.path, bhStage.appendingPathComponent("Superbubble.app").path]); madeBundles.append(bhStage.appendingPathComponent("Superbubble.app"))
    let bhInstall = AppUpdater.StagedInstall(stagingDir: bhStage, stagedApp: bhStage.appendingPathComponent("Superbubble.app"), target: bh)
    let rcBH = applyInProcess(helperArgs(bhInstall), own: bhInstall.stagedApp)
    check("Ziel Bubblehead.app: Exit 65, Bubblehead.app und Staging unberührt",
          rcBH == 65 && plist(bh, "CFBundleVersion") == "2" && fm.fileExists(atPath: bhInstall.stagedApp.path))
    refuses("Cleanup-Ordner in fremdem Elternordner: 65", expect: "nicht im selben Ordner") { st in (helperArgs(st, cleanup: bhStage), st.stagedApp) }

    // 4. TOCTOU: Ziel wird WÄHREND des Wartens ersetzt -> Abbruch nach dem Warten, nichts getauscht
    let stT = try! AppUpdater.stageForInstall(v, target: target, codeValidator: adhocValidator)
    let sleeper = spawnSleeper("1.5")
    let swapAside = progDir.appendingPathComponent("Superbubble-alt.app")
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) {   // nach der ersten Prüfung, während des Wartens
        try? fm.moveItem(at: target, to: swapAside)
        _ = sh("/usr/bin/ditto", [v2.path, target.path])   // gleicher Inhalt, aber neue Inode
    }
    let rcT = applyInProcess(helperArgs(stT, pid: sleeper.processIdentifier), own: stT.stagedApp)
    sleeper.waitUntilExit()
    check("Ziel während des Wartens ersetzt (gleicher Inhalt, neue Inode): Exit 65 nach dem Warten, kein Tausch",
          rcT == 65 && targetBuild() == "2" && logText().contains("während des Wartens ersetzt") && fm.fileExists(atPath: stT.stagedApp.path), "rc \(rcT)")
    try? fm.removeItem(at: target); try? fm.moveItem(at: swapAside, to: target); try? fm.removeItem(at: stT.stagingDir)

    // 5. Protokoll: --log nur sicher
    let foreign = work.appendingPathComponent("fremd.log")
    try! Data("UNBERÜHRT\n".utf8).write(to: foreign)
    let stL = try! AppUpdater.stageForInstall(v, target: target, codeValidator: adhocValidator)
    let rcBadArgs = applyInProcess(["/x", "--apply-update", "--log", foreign.path, "--pid", "abc"], own: stL.stagedApp)
    check("Ungültige Argumente mit --log auf fremde Datei: Exit 64, Datei unberührt", rcBadArgs == 64 && (try? String(contentsOf: foreign, encoding: .utf8)) == "UNBERÜHRT\n")
    let txt = work.appendingPathComponent("fremd.txt"); try! Data("BLEIBT".utf8).write(to: txt)
    var a = helperArgs(stL); a[a.firstIndex(of: "--log")! + 1] = txt.path
    check("--log ohne .log-Endung: Exit 65, Datei unberührt, nichts getauscht",
          applyInProcess(a, own: stL.stagedApp) == 65 && (try? String(contentsOf: txt, encoding: .utf8)) == "BLEIBT" && targetBuild() == "2")
    let linkLog = work.appendingPathComponent("link.log")
    try? fm.removeItem(at: linkLog); try! fm.createSymbolicLink(atPath: linkLog.path, withDestinationPath: foreign.path)
    a = helperArgs(stL); a[a.firstIndex(of: "--log")! + 1] = linkLog.path
    check("--log als Link auf fremde Datei: Exit 65, Ziel der Verknüpfung unberührt",
          applyInProcess(a, own: stL.stagedApp) == 65 && (try? String(contentsOf: foreign, encoding: .utf8)) == "UNBERÜHRT\n")
    a = helperArgs(stL); a[a.firstIndex(of: "--log")! + 1] = "/etc/superbubble-test.log"
    check("--log außerhalb Cache/Temp (/etc): Exit 65, keine Datei angelegt",
          applyInProcess(a, own: stL.stagedApp) == 65 && !fm.fileExists(atPath: "/etc/superbubble-test.log"))
    check("Erlaubte Protokollorte: eigener Cache-Ordner und privater Temp-Ordner; fremde abgelehnt",
          UpdateApplier.isAcceptableLog(logURL) && !UpdateApplier.isAcceptableLog(URL(fileURLWithPath: "/private/tmp/x.log"))
          && !UpdateApplier.isAcceptableLog(txt) && !UpdateApplier.isAcceptableLog(linkLog))
    // Protokoll-Elternordner im Temp-Bereich exakt 0700, Protokolldatei ohne zweiten harten Link
    let logDirs = [0o700, 0o750, 0o755].map { mode -> (Int, URL) in
        let d = work.appendingPathComponent("logdir-\(String(mode, radix: 8))", isDirectory: true)
        try? fm.removeItem(at: d); try! fm.createDirectory(at: d, withIntermediateDirectories: false); chmod(d.path, mode_t(mode))
        return (mode, d)
    }
    let modeOK = logDirs.map { UpdateApplier.isAcceptableLog($0.1.appendingPathComponent("u.log")) }
    check("--log: Temp-Elternordner 0700 erlaubt, 0750 und 0755 abgelehnt", modeOK == [true, false, false], "\(modeOK)")
    let hardA = logDirs[0].1.appendingPathComponent("a.log"), hardB = logDirs[0].1.appendingPathComponent("b.log")
    try! Data("ORIGINAL\n".utf8).write(to: hardA)
    link(hardA.path, hardB.path)
    var hst = stat(); lstat(hardA.path, &hst)
    UpdateApplier.Logger(url: hardA).write("darf nicht geschrieben werden")
    a = helperArgs(stL); a[a.firstIndex(of: "--log")! + 1] = hardA.path
    let rcHard = applyInProcess(a, own: stL.stagedApp)
    check("Protokoll mit zweitem harten Link (st_nlink == 2): abgelehnt (Exit 65), Logger schreibt nicht, Inhalt unverändert",
          hst.st_nlink == 2 && !UpdateApplier.isAcceptableLog(hardA) && rcHard == 65
          && (try? String(contentsOf: hardB, encoding: .utf8)) == "ORIGINAL\n" && targetBuild() == "2", "nlink \(hst.st_nlink), rc \(rcHard)")
    try? fm.removeItem(at: hardB)
    UpdateApplier.Logger(url: hardA).write("Zeile")
    check("… nach Entfernen des zweiten Links: Protokoll wieder beschreibbar", ((try? String(contentsOf: hardA, encoding: .utf8)) ?? "").contains("Zeile"))
    for (_, d) in logDirs { try? fm.removeItem(at: d) }
    try? fm.removeItem(at: stL.stagingDir)

    // 6. Echter Tausch Build 2 -> 3 (in-process Helfer mit Test-Codeprüfung, bereits beendete alte PID)
    let st3 = try! AppUpdater.stageForInstall(v, target: target, codeValidator: adhocValidator)
    let inodeBefore = { () -> UInt64 in var s = stat(); lstat(target.path, &s); return UInt64(s.st_ino) }()
    let logBeforeSwap = logText().count
    let rcSwap = applyInProcess(helperArgs(st3), own: st3.stagedApp)
    var tst = stat(); lstat(target.path, &tst)
    check("RENAME_SWAP (--no-relaunch): Build 2 -> 3, Staging samt alter App weggeräumt, neue Inode, Signatur intakt",
          rcSwap == 0 && targetBuild() == "3" && plist(target, "CFBundleShortVersionString") == "0.3.0" && stagingDirs(progDir).isEmpty
          && UInt64(tst.st_ino) != inodeBefore && (try? adhocValidator(target)) != nil
          && String(logText().dropFirst(logBeforeSwap)).contains("Alte Version und Staging entfernt"),
          "Exit \(rcSwap), Build \(targetBuild() ?? "?")")
    check("Protokoll nachvollziehbar (vor/nach dem Warten, Tausch), ohne Schlüssel",
          logText().contains("Getauscht") && logText().contains("vor dem Warten") && logText().contains("während des Wartens") && !logText().contains(pubB64))
    let launchSrc = (try? String(contentsOf: srcDir.appendingPathComponent("AppUpdater.swift"), encoding: .utf8)) ?? ""
    check("launchApplier startet das Staging-Binary per posix_spawn (eigene Session, stdio /dev/null)",
          launchSrc.contains("POSIX_SPAWN_SETSID") && launchSrc.contains("posix_spawn(&pid, exe"))
    try? fm.removeItem(at: v.workDir)
} else { check("Staging/Helfer-Prüfung (braucht erfolgreichen Download)", false) }
let mainSrc = (try? String(contentsOf: srcDir.appendingPathComponent("main.swift"), encoding: .utf8)) ?? ""
let applyPos = mainSrc.range(of: "UpdateApplier.run")?.lowerBound
check("main.swift: --apply-update vor Optionen/Einzelinstanz/NSApplication/AppDelegate, fest mit AppUpdater.verifyCodeSignature",
      applyPos != nil && ["LaunchOptions.parse", "runningApplications", "NSApplication.shared", "AppDelegate(options"].allSatisfy {
          (mainSrc.range(of: $0)?.lowerBound).map { applyPos! < $0 } ?? false }
      && mainSrc.contains("UpdateApplier.run(CommandLine.arguments, codeValidator: { try AppUpdater.verifyCodeSignature($0) })")
      && !mainSrc.contains("adhoc") && !mainSrc.contains("getenv"))
let builtStrings: String = { var out = ""; sh("/usr/bin/strings", ["-a", builtApp.appendingPathComponent("Contents/MacOS/Superbubble").path], output: &out); return out }()
check("Gebautes Binary enthält keine Test-Prüfung (kein „adhocValidator“, kein Test-Schalter)",
      !builtStrings.contains("adhocValidator") && !builtStrings.contains("ad-hoc ungültig") && builtStrings.contains("--apply-update"))

// MARK: H. Koordinator: Testlauf-Isolierung, echter Zeitgeber, ein Vorgang, verspätete Rückrufe
print("— H. Koordinator —")
var factoryCalls = 0
server.clearLog()
let restrictedC = UpdateCoordinator(defaults: MemoryDefaults(), restricted: true) { factoryCalls += 1; return updater() }
restrictedC.scheduleAutomaticChecks()
restrictedC.checkNow(manual: true)
restrictedC.checkNow(manual: false)
_ = waitUntil(0.5) { false }
check("Testlauf (restricted): kein Zeitgeber, kein Updater, 0 Anfragen, Auto-Prüfung aus",
      !restrictedC.automaticCheckScheduled && factoryCalls == 0 && restrictedC.networkOperations == 0 && server.requestCount == 0 && !restrictedC.autoCheckEnabled)
let appSrc = (try? String(contentsOf: srcDir.appendingPathComponent("AppDelegate.swift"), encoding: .utf8)) ?? ""
check("App: Auto-Prüfung nur außerhalb von Testläufen, Updater im Testlauf gesperrt",
      appSrc.contains("if !launchOptions.isTestRun { updates.scheduleAutomaticChecks() }")
      && appSrc.contains("UpdateCoordinator(defaults: settingsDefaults, restricted: launchOptions.isTestRun)")
      && !((try? String(contentsOf: srcDir.appendingPathComponent("AppUpdater.swift"), encoding: .utf8)) ?? "x").contains("UserDefaults.standard"))
let shutdownPos = appSrc.range(of: "whisper.shutdownAndWait(timeout: 4.0)")?.lowerBound
let launchPos = appSrc.range(of: "AppUpdater.launchApplier(st, oldPID: getpid())")?.lowerBound
check("App: Helfer erst nach bestätigtem Ende der eigenen Engine (shutdownAndWait 4 s), sonst Abbruch + Staging gelöscht",
      shutdownPos != nil && launchPos != nil && shutdownPos! < launchPos! && appSrc.contains("guard stopped, self.dictation.state == .idle")
      && appSrc.contains(".engineRunning") && !appSrc.contains("self.whisper.shutdown()   //"))

// Echter Zeitgeber: genau EINE automatische Prüfung, danach Termin in 24 h
publish(manifestData(version: "0.2.0", build: 2))
server.clearLog()
let timed = UpdateCoordinator(defaults: MemoryDefaults(), restricted: false) { updater() }
timed.launchDelay = 0.3
timed.scheduleAutomaticChecks()
_ = waitUntil(3) { false }
let next = timed.nextAutomaticCheck?.timeIntervalSinceNow ?? 0
check("Echter Zeitgeber (Start-Verzögerung 0,3 s statt 8 s): genau 1 automatische Prüfung in 3 s, Folgetermin ~24 h",
      timed.automaticChecksStarted == 1 && server.count("/updates/latest.json") == 1 && abs(next - 24 * 3600) < 120 && timed.lastCheck != nil,
      "Prüfungen \(timed.automaticChecksStarted), Anfragen \(server.count("/updates/latest.json")), nächster in \(Int(next)) s")
timed.shutdown()
// Zeitgeber feuert, während Staging/Installation läuft (kein Netzwerkvorgang aktiv, Phase „installing“): nichts starten
server.clearLog()
let inst = UpdateCoordinator(defaults: MemoryDefaults(), restricted: false) { updater() }
inst.launchDelay = 0.3
inst.markInstalling(m3())
inst.scheduleAutomaticChecks()
_ = waitUntil(1.5) { false }
let nextInst = inst.nextAutomaticCheck?.timeIntervalSinceNow ?? 0
inst.checkNow(manual: false)
inst.checkNow(manual: true)
_ = waitUntil(0.5) { false }
check("Echter Zeitgeber während „Installation läuft“: 0 automatische Prüfungen, 0 Netzwerkvorgänge, Anzeige bleibt, neuer Versuch in ~1 h",
      inst.automaticChecksStarted == 0 && inst.networkOperations == 0 && server.count("/updates/latest.json") == 0
      && inst.phase == .installing(m3()) && abs(nextInst - 3600) < 60,
      "Prüfungen \(inst.automaticChecksStarted), Vorgänge \(inst.networkOperations), \(inst.phase.diagnosticName), nächster in \(Int(nextInst)) s")
inst.markFailed(.staging("test"))
inst.checkNow(manual: false)
_ = waitUntil { inst.activeOperationID == nil && inst.networkOperations == 1 }
check("… nach Ende der Installation (Fehler) prüft die App wieder normal", inst.networkOperations == 1)
inst.shutdown()
check("Produktionsstandard bleibt 8 s / 24 h / 1 h", UpdateCoordinator.defaultLaunchDelay == 8 && UpdateCoordinator.defaultCheckInterval == 86400
      && UpdateCoordinator.defaultFailureRetryDelay == 3600 && UpdateCoordinator(defaults: MemoryDefaults(), restricted: false, updater: { updater() }).launchDelay == 8)
server.set("/updates/latest.json", .init(status: 500))
server.clearLog()
let failing = UpdateCoordinator(defaults: MemoryDefaults(), restricted: false) { updater() }
failing.launchDelay = 0.2
failing.scheduleAutomaticChecks()
_ = waitUntil(2.5) { false }
let nextFail = failing.nextAutomaticCheck?.timeIntervalSinceNow ?? 0
check("Automatische Prüfung schlägt fehl: keine 8-s-Schleife, nächster Versuch in ~1 h",
      failing.automaticChecksStarted == 1 && server.count("/updates/latest.json") == 1 && abs(nextFail - 3600) < 60, "nächster in \(Int(nextFail)) s")
failing.shutdown()

// Manueller Klick während einer stillen Prüfung: keine zweite parallele Anfrage
publish(manifestData(version: "0.2.0", build: 2))
server.clearLog()
let joined = UpdateCoordinator(defaults: MemoryDefaults(), restricted: false) { updater() }
joined.checkNow(manual: false)
joined.checkNow(manual: true)
joined.checkNow(manual: true)
_ = waitUntil { joined.phase == .upToDate }
check("Manuell während stiller Prüfung: übernimmt sie (1 Vorgang, 1 Manifest-Abruf), Ergebnis sichtbar",
      joined.networkOperations == 1 && server.count("/updates/latest.json") == 1 && joined.phase == .upToDate && joined.activeOperationID == nil)

let mem = MemoryDefaults()
let liveC = UpdateCoordinator(defaults: mem, restricted: false) { updater() }
check("Standard: automatische Prüfung an", liveC.autoCheckEnabled)
liveC.scheduleAutomaticChecks()
check("Nie geprüft: Einmal-Zeitgeber geplant", liveC.automaticCheckScheduled)
liveC.setAutoCheck(false)
check("Schalter aus: Zeitgeber weg, gespeichert", !liveC.automaticCheckScheduled && mem.object(forKey: "autoCheckUpdates") as? Bool == false)
liveC.setAutoCheck(true); liveC.stopAutomaticChecks()
publish(manifestData(sha: hex(v3zip), size: Int64(v3zip.count)))
var found: [Int] = []
liveC.onAutomaticFind = { found.append($0.build) }
liveC.checkNow(manual: false)
_ = waitUntil { liveC.phase.manifest != nil }
check("Automatische Prüfung findet Build 3: Zustand „verfügbar“, einmaliger Hinweis-Rückruf, Prüfzeit gemerkt",
      { if case .available = liveC.phase { return true }; return false }() && found == [3] && liveC.lastCheck != nil)
let m = liveC.phase.manifest!
check("Einmaliger Hinweis je Build-Nummer", liveC.claimNotice(for: m) && !liveC.claimNotice(for: m))
var menuState = AppMenus.StatusState(); menuState.updateVersion = m.version
let acts = MenuActions(); var menuFired = 0; acts.checkForUpdates = { menuFired += 1 }
let menu = AppMenus.statusMenu(menuState, actions: acts)
if let item = menu.items.first(where: { $0.title == "Update auf 0.3.0 verfügbar …" }), let act = item.action { NSApp.sendAction(act, to: item.target, from: item) }
check("Menü: „Update auf 0.3.0 verfügbar …“ mit Symbol, Klick erreicht die App", menuFired == 1
      && menu.items.first { $0.title == "Update auf 0.3.0 verfügbar …" }?.image != nil
      && AppMenus.statusMenu(AppMenus.StatusState(), actions: acts).items.contains { $0.title == "Nach Updates suchen …" })
liveC.skipOffered()
check("„Später“: Angebot ausgeblendet, Build 3 gemerkt", liveC.phase == .idle && mem.object(forKey: "skippedUpdateBuild") as? Int == 3)
found.removeAll()
liveC.checkNow(manual: false)
_ = waitUntil { liveC.phase.manifest != nil }
check("Übersprungener Build: wieder im Menü, aber kein erneuter Hinweis", found.isEmpty && liveC.phase.manifest?.build == 3)
var installed = 0
var phases: [String] = []
liveC.onChange = { phases.append(liveC.phase.diagnosticName) }
var lastVerified: AppUpdater.VerifiedUpdate?
liveC.downloadOffered { installed += 1; lastVerified = $0 }
_ = waitUntil(60) { installed > 0 || { if case .failed = liveC.phase { return true }; return false }() }
check("„Jetzt aktualisieren“-Ablauf: Laden -> Prüfen -> geprüftes Update genau einmal übergeben",
      installed == 1 && phases.contains("downloading") && phases.contains("verifying"), phases.suffix(3).joined(separator: ","))
if let i = lastVerified { try? fm.removeItem(at: i.workDir) }

// Abbrechen + sofort neu laden: verspätete Rückrufe des alten Vorgangs stören nicht
let slowBody = v3zip + Data(count: 40 * 1024 * 1024)
let slowM = try! JSONDecoder().decode(UpdateManifest.self, from: manifestData(sha: hex(slowBody), size: Int64(slowBody.count)))
server.set("/updates/" + zip3, .init(body: slowBody))
liveC.testOnlySetPhase(.available(slowM))
var oldCalls = 0
liveC.downloadOffered { _ in oldCalls += 1 }
_ = waitUntil(5) { if case .downloading(_, let p) = liveC.phase { return p > 0 }; return false }
let oldID = liveC.activeOperationID
liveC.cancel()
check("„Abbrechen“ während des Downloads: zurück auf „verfügbar“, kein aktiver Vorgang", liveC.phase == .available(slowM) && liveC.activeOperationID == nil)
server.set("/updates/" + zip3, .init(body: v3zip))
let goodM = m3()
liveC.testOnlySetPhase(.available(goodM))
var newCalls = 0
liveC.downloadOffered { v in newCalls += 1; try? fm.removeItem(at: v.workDir) }
let newID = liveC.activeOperationID
_ = waitUntil(30) { newCalls > 0 || { if case .failed = liveC.phase { return true }; return false }() }
_ = waitUntil(1.5) { false }   // Zeit für verspätete Rückrufe des abgebrochenen Vorgangs
check("Sofort neu geladen: neuer Vorgang (neue ID) läuft durch, alter liefert nichts nach, keine Reste",
      newID != nil && newID != oldID && newCalls == 1 && oldCalls == 0 && liveC.phase == .verifying(goodM) && leftoverWorkDirs().isEmpty,
      "neu \(newCalls), alt \(oldCalls), \(liveC.phase.diagnosticName), Reste \(leftoverWorkDirs())")
liveC.shutdown()
check("shutdown(): kein Zeitgeber, kein aktiver Vorgang", !liveC.automaticCheckScheduled && liveC.activeOperationID == nil)
let manualC = UpdateCoordinator(defaults: MemoryDefaults(), restricted: false) { updater(build: 3) }
publish(manifestData(sha: hex(v3zip), size: Int64(v3zip.count)))
manualC.checkNow(manual: true)
_ = waitUntil { manualC.phase == .upToDate }
check("Manuelle Prüfung bei gleichem Build: „Auf dem neuesten Stand“", manualC.phase == .upToDate)
server.set("/updates/latest.json", nil)
manualC.checkNow(manual: true)
_ = waitUntil { if case .failed = manualC.phase { return true }; return false }
check("Manuelle Prüfung, Server-Fehler: klare Meldung", { if case .failed(let t) = manualC.phase { return t.contains("404") }; return false }())

// Keine gegenseitige Referenz nach Abschluss (Vorgang wird freigegeben)
weak var weakOp: UpdateOperation?
publish(manifestData(version: "0.2.0", build: 2))
do {
    var done = false
    let op = updater().check { _ in done = true }
    weakOp = op
    _ = waitUntil { done }
}
_ = waitUntil(1) { weakOp == nil }
check("UpdateOperation nach Abschluss freigegeben (kein Retain-Cycle mit der Übertragung)", weakOp == nil)

// MARK: I. Server-Teil der Veröffentlichung (Packaging/publish-remote.sh) lokal nachgestellt
print("— I. publish-remote.sh: Sperre, privates Staging, unveränderliches ZIP, Reihenfolge —")
let pub = work.appendingPathComponent("publish-sim", isDirectory: true)
let shim = pub.appendingPathComponent("shim", isDirectory: true)
let siteDir = pub.appendingPathComponent("srv/site/updates", isDirectory: true)
try! fm.createDirectory(at: shim, withIntermediateDirectories: true)
try! fm.createDirectory(at: siteDir, withIntermediateDirectories: true)
let mvLog = pub.appendingPathComponent("mv.log")
let shims = [
    "flock": "#!/bin/sh\nexit 0\n",                                                   // Linux-flock nachgestellt (Sperre selbst = Datei .publish.lock)
    "sha256sum": "#!/bin/sh\nexec /usr/bin/shasum -a 256 \"$@\"\n",
    "stat": "#!/bin/sh\n[ \"$1\" = \"-c\" ] && exec /usr/bin/stat -f %d \"$3\"\nexec /usr/bin/stat \"$@\"\n",
    "mv": "#!/bin/sh\nfor a; do last=$a; done\necho \"$(basename \"$last\")\" >> \"\(mvLog.path)\"\nexec /bin/mv \"$@\"\n"]
for (n, body) in shims {
    fm.createFile(atPath: shim.appendingPathComponent(n).path, contents: Data(body.utf8), attributes: [.posixPermissions: 0o755])
}
let remoteScript = packagingDir.appendingPathComponent("publish-remote.sh").path
let srvBase = pub.appendingPathComponent("srv").path
func runRemote(zipBytes: Data, manifest: Data, signature: Data, path: String? = nil) -> (Int32, String) {
    let tmp = URL(fileURLWithPath: srvBase).appendingPathComponent(".publish-tmp-\(UUID().uuidString)")
    try! fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try! zipBytes.write(to: tmp.appendingPathComponent(zip3))
    try! manifest.write(to: tmp.appendingPathComponent("latest.json"))
    try! signature.write(to: tmp.appendingPathComponent("latest.json.sig"))
    try? fm.removeItem(at: mvLog)
    var out = ""
    let rc = sh("/bin/sh", [remoteScript, srvBase, siteDir.path, tmp.path, zip3, hex(zipBytes), hex(manifest), hex(signature)],
                env: ["PATH": (path ?? shim.path) + ":/usr/bin:/bin", "HOME": NSHomeDirectory()], output: &out)
    check("   (Temp-Ordner danach entfernt)", !fm.fileExists(atPath: tmp.path))
    return (rc, out)
}
let man1 = manifestData(sha: hex(v3zip), size: Int64(v3zip.count))
let (rc1, out1) = runRemote(zipBytes: v3zip, manifest: man1, signature: sig(man1))
let order = ((try? String(contentsOf: mvLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
check("Erste Veröffentlichung: Exit 0, Reihenfolge ZIP -> latest.json.sig -> latest.json, Bytes korrekt, 0644",
      rc1 == 0 && order == [zip3, "latest.json.sig", "latest.json"] && fm.contents(atPath: siteDir.appendingPathComponent("latest.json").path) == man1
      && ((try? fm.attributesOfItem(atPath: siteDir.appendingPathComponent(zip3).path))?[.posixPermissions] as? Int) == 0o644
      && fm.fileExists(atPath: pub.appendingPathComponent("srv/.publish.lock").path), "rc \(rc1) \(order) \(out1.prefix(120))")
let man2 = manifestData(sha: hex(v3zip), size: Int64(v3zip.count)) + Data(" ".utf8)
let (rc2, out2) = runRemote(zipBytes: v3zip, manifest: man2, signature: sig(man2))
check("Gleiches ZIP erneut: identische Bytes wiederverwendet (kein mv für das ZIP), neues Manifest zuletzt",
      rc2 == 0 && out2.contains("wiederverwendet") && ((try? String(contentsOf: mvLog, encoding: .utf8)) ?? "").split(separator: "\n") == ["latest.json.sig", "latest.json"])
let manBefore = fm.contents(atPath: siteDir.appendingPathComponent("latest.json").path)
let otherZip = v3zip + Data("x".utf8)
let man3 = manifestData(sha: hex(otherZip), size: Int64(otherZip.count))
let (rc3, out3) = runRemote(zipBytes: otherZip, manifest: man3, signature: sig(man3))
check("ZIP mit gleichem Namen, aber ANDEREN Bytes: Exit 4, nichts geändert (ZIP, latest.json, .sig unverändert)",
      rc3 == 4 && out3.contains("ANDEREN Bytes") && fm.contents(atPath: siteDir.appendingPathComponent(zip3).path) == v3zip
      && fm.contents(atPath: siteDir.appendingPathComponent("latest.json").path) == manBefore && !fm.fileExists(atPath: mvLog.path), "rc \(rc3)")
check("Upload beschädigt (Hash passt nicht zur Angabe): Exit 5, nichts verschoben, Temp-Ordner weg", { () -> Bool in
    let tmp = URL(fileURLWithPath: srvBase).appendingPathComponent(".publish-tmp-falsch")
    try? fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try? v3zip.write(to: tmp.appendingPathComponent(zip3)); try? man1.write(to: tmp.appendingPathComponent("latest.json"))
    try? sig(man1).write(to: tmp.appendingPathComponent("latest.json.sig"))
    try? fm.removeItem(at: mvLog)
    let rc = sh("/bin/sh", [remoteScript, srvBase, siteDir.path, tmp.path, zip3, hex(v3zip), String(repeating: "0", count: 64), hex(sig(man1))],
                env: ["PATH": shim.path + ":/usr/bin:/bin"])
    return rc == 5 && !fm.fileExists(atPath: mvLog.path) && !fm.fileExists(atPath: tmp.path)
}())
let rcOutside = sh("/bin/sh", [remoteScript, srvBase, siteDir.path, siteDir.path, zip3, "a", "b", "c"], env: ["PATH": shim.path + ":/usr/bin:/bin"])
check("Temp-Ordner im Webroot statt <basis>/.publish-tmp-*: Exit 2, Webroot unberührt",
      rcOutside == 2 && fm.fileExists(atPath: siteDir.appendingPathComponent("latest.json").path))

// Gerätevergleich: gescheiterte bzw. leere `stat`-Ausgaben gelten nie als „selbes Dateisystem“
for (label, statBody) in [("stat scheitert ohne Ausgabe (Exit 1)", "#!/bin/sh\nexit 1\n"), ("stat liefert leere Ausgabe (Exit 0)", "#!/bin/sh\nexit 0\n")] {
    let badShim = pub.appendingPathComponent("shim-stat-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try! fm.createDirectory(at: badShim, withIntermediateDirectories: true)
    for (n, body) in shims {
        fm.createFile(atPath: badShim.appendingPathComponent(n).path, contents: Data((n == "stat" ? statBody : body).utf8), attributes: [.posixPermissions: 0o755])
    }
    let siteBefore = [zip3, "latest.json", "latest.json.sig"].map { fm.contents(atPath: siteDir.appendingPathComponent($0).path) }
    let manX = manifestData(sha: hex(v3zip), size: Int64(v3zip.count)) + Data("  ".utf8)
    let (rcX, outX) = runRemote(zipBytes: v3zip, manifest: manX, signature: sig(manX), path: badShim.path)
    let siteAfter = [zip3, "latest.json", "latest.json.sig"].map { fm.contents(atPath: siteDir.appendingPathComponent($0).path) }
    check("publish-remote.sh, \(label): Exit 2, keine Veröffentlichung, Webroot unverändert",
          rcX == 2 && outX.contains("nicht nachweislich") && !fm.fileExists(atPath: mvLog.path) && siteBefore == siteAfter, "rc \(rcX) \(outX.prefix(100))")
    try? fm.removeItem(at: badShim)
}

// publish-update.sh: --out nur privat (eigener Nutzer, nicht gruppen-/weltbeschreibbar); ZIP privat packen und am
// Ordner-FD exklusiv veröffentlichen. Taucht der Zielname nach der Vorprüfung auf (paralleler Lauf), als Datei oder als
// Link, bleibt alles Vorhandene unverändert. Der Zeitpunkt wird über eine PATH-Hülle für `ditto` exakt getroffen
// (`ditto -c` packt das ZIP direkt vor der Veröffentlichung).
do {
    let distDir = srcDir.deletingLastPathComponent().appendingPathComponent("dist", isDirectory: true)
    let dmg = ((try? fm.contentsOfDirectory(atPath: distDir.path)) ?? []).filter { $0.hasPrefix("Superbubble-") && $0.hasSuffix(".dmg") }.sorted().last
    if let dmg = dmg {
        let race = work.appendingPathComponent("publish-race", isDirectory: true)
        let raceShim = race.appendingPathComponent("shim", isDirectory: true), raceTmp = race.appendingPathComponent("tmp", isDirectory: true)
        for d in [raceShim, raceTmp] { try! fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let keyFile = race.appendingPathComponent("test.key")
        try! Data((Curve25519.Signing.PrivateKey().rawRepresentation.base64EncodedString() + "\n").utf8).write(to: keyFile)
        chmod(keyFile.path, 0o600)
        let outside = race.appendingPathComponent("aussen.txt")
        let dittoShim = """
        #!/bin/sh
        if [ "$1" = "-c" ] && [ -n "$RACE_OUT" ]; then
          for a; do last=$a; done
          z="$RACE_OUT/$(basename "$last")"
          if [ "$RACE_KIND" = "link" ]; then ln -s "$RACE_TARGET" "$z"; else printf 'FREMD' > "$z"; fi
        fi
        exec /usr/bin/ditto "$@"
        """
        fm.createFile(atPath: raceShim.appendingPathComponent("ditto").path, contents: Data(dittoShim.utf8), attributes: [.posixPermissions: 0o755])
        func runPublish(out: URL, kind: String?) -> (Int32, String) {
            var env = ["PATH": raceShim.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "TMPDIR": raceTmp.path]
            if let k = kind { env["RACE_OUT"] = out.path; env["RACE_KIND"] = k; env["RACE_TARGET"] = outside.path }
            var o = ""
            let rc = sh("/bin/bash", [packagingDir.appendingPathComponent("publish-update.sh").path, "--dmg", distDir.appendingPathComponent(dmg).path,
                                      "--notes-de", "Test", "--notes-en", "Test", "--dry-run", "--out", out.path, "--key-file", keyFile.path],
                        env: env, output: &o)
            return (rc, o)
        }
        func tmpEmpty() -> Bool { ((try? fm.contentsOfDirectory(atPath: raceTmp.path)) ?? ["?"]).isEmpty }
        let zipName = "Superbubble-0.2.0-build2-arm64.zip"
        // a) gruppen- bzw. weltbeschreibbarer Ausgabeordner: Abbruch vor jedem Schreibzugriff
        for mode in [0o777, 0o770, 0o1777] {
            let out = race.appendingPathComponent("out-\(String(mode, radix: 8))", isDirectory: true)
            try! fm.createDirectory(at: out, withIntermediateDirectories: false); chmod(out.path, mode_t(mode))
            let (rc, o) = runPublish(out: out, kind: nil)
            check("publish-update.sh: --out mit Rechten \(String(mode, radix: 8)) abgelehnt (Exit 1), nichts angelegt",
                  rc == 1 && o.contains("gruppen- oder weltbeschreibbar") && ((try? fm.contentsOfDirectory(atPath: out.path)) ?? ["?"]).isEmpty && tmpEmpty(),
                  "rc \(rc), \(o.split(separator: "\n").last ?? "")")
        }
        // b) vorhandene Datei unter dem ZIP-Namen schon beim Start: Exit 1, Bytes unverändert
        let outPre = race.appendingPathComponent("out-vorhanden", isDirectory: true)
        try! fm.createDirectory(at: outPre, withIntermediateDirectories: false); chmod(outPre.path, 0o755)
        try! Data("BESTAND".utf8).write(to: outPre.appendingPathComponent(zipName))
        let (rcPre, oPre) = runPublish(out: outPre, kind: nil)
        check("publish-update.sh: ZIP-Name existiert schon beim Start (--out 0755): Exit 1, Bestandsbytes unverändert, nichts weiter angelegt",
              rcPre == 1 && fm.contents(atPath: outPre.appendingPathComponent(zipName).path) == Data("BESTAND".utf8)
              && (try? fm.contentsOfDirectory(atPath: outPre.path)) == [zipName] && tmpEmpty(), "rc \(rcPre), \(oPre.split(separator: "\n").last ?? "")")
        // c) paralleler Lauf: Datei bzw. Link taucht nach der Vorprüfung auf
        for kind in ["datei", "link"] {
            try! Data("AUSSEN".utf8).write(to: outside)
            let out = race.appendingPathComponent("out-\(kind)", isDirectory: true)
            try! fm.createDirectory(at: out, withIntermediateDirectories: false); chmod(out.path, 0o700)
            let (rc, o) = runPublish(out: out, kind: kind)
            let names = (try? fm.contentsOfDirectory(atPath: out.path)) ?? []
            let z = out.appendingPathComponent(zipName)
            var lst = stat(); let isLink = lstat(z.path, &lst) == 0 && (lst.st_mode & S_IFMT) == S_IFLNK
            let kept = kind == "link"
                ? isLink && (try? fm.destinationOfSymbolicLink(atPath: z.path)) == outside.path && fm.contents(atPath: outside.path) == Data("AUSSEN".utf8)
                : !isLink && fm.contents(atPath: z.path) == Data("FREMD".utf8)
            check("publish-update.sh: ZIP-Name taucht nach der Vorprüfung als \(kind == "link" ? "Link nach außen" : "Datei") auf: Exit 1, nichts überschrieben, keine Zwischendatei, kein Manifest",
                  rc == 1 && kept && names == [zipName] && o.contains("existiert schon") && tmpEmpty(),
                  "rc \(rc), Dateien \(names), \(o.split(separator: "\n").suffix(2).joined(separator: " | "))")
        }
        try? fm.removeItem(at: race)
    } else {
        print("[INFO] publish-update.sh exklusives ZIP übersprungen: braucht ein signiertes Release-DMG in \(distDir.path)")
    }
}

// MARK: Aufräumen: alle Testbundles bei Launch Services abmelden und löschen
let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
for b in madeBundles + [target] { sh(lsregister, ["-u", b.path]) }
for d in [bundles, progDir, work.appendingPathComponent("bh"), work.appendingPathComponent("AppTranslocation"), roParent,
          work.appendingPathComponent("schon3"), twoRoots] { try? fm.removeItem(at: d) }
check("Echtes Update-Protokoll (~/Library/Caches/com.m01n.superbubble) unberührt",
      (try? String(contentsOf: UpdateApplier.defaultLogURL, encoding: .utf8)) == realLogBefore)
check("Testbundles abgemeldet (lsregister -u) und gelöscht", !fm.fileExists(atPath: bundles.path) && !fm.fileExists(atPath: progDir.path))

print("Update-Prüfungen insgesamt: \(total), Fehler: \(fails)")
exit(fails == 0 ? 0 : 1)
