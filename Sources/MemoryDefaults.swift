import Foundation

/// Rein speicherbasierte Einstellungen für Testläufe und Prüfwerkzeuge: liest und schreibt nie echte Defaults-Domains
/// und legt keine Datei in `~/Library/Preferences` an. Jede Instanz beginnt leer.
/// (Die Oberklasse wird mit einem eigenen, nie beschriebenen Suite-Namen angelegt; alle benutzten Zugriffe sind überschrieben.)
class MemoryDefaults: UserDefaults {
    private var store: [String: Any] = [:]

    init() {
        super.init(suiteName: "com.m01n.superbubble.speicher-nie-auf-platte")!
    }

    /// Kopie des Inhalts (Prüfungen).
    var contents: [String: Any] { store }

    override func object(forKey k: String) -> Any? { store[k] }
    override func set(_ v: Any?, forKey k: String) { store[k] = v }
    override func set(_ v: Int, forKey k: String) { store[k] = NSNumber(value: v) }
    override func set(_ v: Bool, forKey k: String) { store[k] = NSNumber(value: v) }
    override func set(_ v: Double, forKey k: String) { store[k] = NSNumber(value: v) }
    override func set(_ v: Float, forKey k: String) { store[k] = NSNumber(value: v) }
    override func set(_ url: URL?, forKey k: String) { store[k] = url }
    override func removeObject(forKey k: String) { store[k] = nil }
    override func string(forKey k: String) -> String? { store[k] as? String }
    override func bool(forKey k: String) -> Bool { (store[k] as? NSNumber)?.boolValue ?? ((store[k] as? String).map { $0 == "YES" || $0 == "1" || $0.lowercased() == "true" } ?? false) }
    override func integer(forKey k: String) -> Int { (store[k] as? NSNumber)?.intValue ?? Int((store[k] as? String) ?? "") ?? 0 }
    override func double(forKey k: String) -> Double { (store[k] as? NSNumber)?.doubleValue ?? 0 }
    override func float(forKey k: String) -> Float { (store[k] as? NSNumber)?.floatValue ?? 0 }
    override func array(forKey k: String) -> [Any]? { store[k] as? [Any] }
    override func dictionary(forKey k: String) -> [String: Any]? { store[k] as? [String: Any] }
    override func data(forKey k: String) -> Data? { store[k] as? Data }
    override func stringArray(forKey k: String) -> [String]? { store[k] as? [String] }
    override func url(forKey k: String) -> URL? { store[k] as? URL }
    override func dictionaryRepresentation() -> [String: Any] { store }
    override func persistentDomain(forName domainName: String) -> [String: Any]? { nil }
    override func setPersistentDomain(_ domain: [String: Any], forName domainName: String) {}
    override func removePersistentDomain(forName domainName: String) { store.removeAll() }
    override func synchronize() -> Bool { true }
}
