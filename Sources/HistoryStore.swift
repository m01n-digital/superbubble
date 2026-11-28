import Foundation

/// Ein Diktat in der lokalen History des Labs.
struct HistoryEntry: Codable {
    enum Status: String, Codable { case ok, failed }

    let id: String
    let timestamp: Date
    let durationSeconds: Double
    var processingMs: Int
    var text: String
    /// Dateiname der Aufnahme im Ordner `recordings/` (nil, wenn keine mehr vorhanden).
    var wavFile: String?
    var status: Status
    /// Bei fehlgeschlagener Transkription: der Grund.
    var note: String?
}

/// Lokale History in `~/Library/Application Support/Superbubble/`. Übernimmt nichts aus der Original-App.
/// Schreibt atomar; eine unlesbare Datei wird beiseitegelegt statt überschrieben.
final class HistoryStore {
    static let maxEntries = 200

    private(set) var entries: [HistoryEntry] = []
    private(set) var loadProblem: String?
    var onChange: (() -> Void)?

    private let supportDir: URL
    private var fileURL: URL { supportDir.appendingPathComponent("history.json") }
    var recordingsDir: URL { supportDir.appendingPathComponent("recordings", isDirectory: true) }

    /// Im Nur-Lesen-Modus (Test-/Vorschaustarts) wird nie etwas auf Platte geschrieben, verschoben oder gelöscht.
    private let readOnly: Bool

    /// Testlauf mit eigenem `--daten`: alle Datei-Zugriffe nur innerhalb dieser Wurzel und nie über einen symbolischen Link.
    private let containmentRoot: URL?

    init(supportDir: URL, readOnly: Bool = false, containmentRoot: URL? = nil) {
        self.supportDir = supportDir
        self.readOnly = readOnly
        self.containmentRoot = containmentRoot
        load()
    }

    /// Darf diese Datei angefasst werden? Ohne Wurzel immer (Normalbetrieb), mit Wurzel nur linkfrei darin.
    private func allowed(_ url: URL) -> Bool {
        containmentRoot.map { TestRunIsolation.isInsideWithoutLinks(url, root: $0) } ?? true
    }

    private func load() {
        guard allowed(fileURL) else { loadProblem = L10n.t("Die History-Datei war nicht lesbar"); return }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            entries = try decoder.decode([HistoryEntry].self, from: Data(contentsOf: fileURL))
        } catch {
            if readOnly {
                loadProblem = L10n.t("Die History-Datei war nicht lesbar")
                return
            }
            // Nicht überschreiben: Datei beiseitelegen, damit nichts verloren geht.
            let aside = supportDir.appendingPathComponent("history.unlesbar-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            loadProblem = L10n.f("Die History-Datei war nicht lesbar und wurde als %@ beiseitegelegt", aside.lastPathComponent)
        }
    }

    private func save() {
        guard !readOnly, allowed(fileURL) else { onChange?(); return }
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(entries) {
            do {
                try data.write(to: fileURL, options: .atomic)
            } catch {
                NSLog("Superbubble: History konnte nicht gespeichert werden: \(error)")
            }
        }
        onChange?()
    }

    func wavURL(for entry: HistoryEntry) -> URL? {
        guard let f = entry.wavFile else { return nil }
        let url = recordingsDir.appendingPathComponent(f)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Legt die Datei für eine neue Aufnahme fest (Ordner wird bei Bedarf angelegt).
    func newRecordingURL(id: String) -> URL {
        if !readOnly { try? FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true) }
        return recordingsDir.appendingPathComponent("rec_\(id).wav")
    }

    func add(_ entry: HistoryEntry) {
        entries.insert(entry, at: 0)
        while entries.count > HistoryStore.maxEntries {
            let dropped = entries.removeLast()
            removeWAV(of: dropped)
        }
        save()
    }

    func update(id: String, _ change: (inout HistoryEntry) -> Void) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[i])
        save()
    }

    func entry(id: String) -> HistoryEntry? { entries.first { $0.id == id } }

    func delete(id: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        removeWAV(of: entries.remove(at: i))
        save()
    }

    func deleteAll() {
        entries.forEach(removeWAV)
        entries.removeAll()
        save()
    }

    private func removeWAV(of entry: HistoryEntry) {
        guard !readOnly, let f = entry.wavFile, allowed(recordingsDir.appendingPathComponent(f)) else { return }
        try? FileManager.default.removeItem(at: recordingsDir.appendingPathComponent(f))
    }
}
