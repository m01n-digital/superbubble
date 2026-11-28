import Foundation

/// Eine Ersetzungsregel für die Nachbearbeitung von Transkripten.
struct ReplacementRule: Codable, Equatable {
    var original: String
    var with: String
}

/// Persisted Wörterbuch-Daten: optionaler Whisper-Prompt sowie Wort-Ersetzungen.
struct DictionaryData: Codable, Equatable {
    var prompt: String
    var replacements: [ReplacementRule]
}

/// Verwaltet das lokale Wörterbuch (`dictionary.json`) im Support-Ordner der App.
/// Erkennt externe Änderungen anhand von Änderungsdatum und Dateigröße automatisch.
final class DictionaryStore {
    let fileURL: URL
    private let supportDir: URL

    private(set) var prompt: String = ""
    private(set) var replacements: [ReplacementRule] = []
    private var compiledRules: [(regex: NSRegularExpression, replacementTemplate: String)] = []
    private var lastModDate: Date?
    private var lastFileSize: NSNumber?

    var onChange: (() -> Void)?

    /// Testlauf mit eigenem `--daten`: Lesen und Schreiben nur innerhalb dieser Wurzel und nie über einen symbolischen Link.
    private let containmentRoot: URL?

    init(supportDir: URL, containmentRoot: URL? = nil) {
        self.supportDir = supportDir
        self.fileURL = supportDir.appendingPathComponent("dictionary.json")
        self.containmentRoot = containmentRoot
        load()
    }

    private var fileAllowed: Bool { containmentRoot.map { TestRunIsolation.isInsideWithoutLinks(fileURL, root: $0) } ?? true }

    struct LinkRefused: LocalizedError {
        var errorDescription: String? { L10n.t("Datei liegt hinter einem symbolischen Link (Testlauf)") }
    }

    /// Lädt die Datei neu, falls sie außerhalb der App erstellt, geändert oder gelöscht wurde.
    func reloadIfModified() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            if lastModDate != nil || lastFileSize != nil || !prompt.isEmpty || !replacements.isEmpty {
                load()
            }
            return
        }
        let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
        let mod = attrs?[.modificationDate] as? Date
        let size = attrs?[.size] as? NSNumber
        if mod != lastModDate || size != lastFileSize {
            load()
        }
    }

    func load() {
        let fm = FileManager.default
        guard fileAllowed, fm.fileExists(atPath: fileURL.path), let data = try? Data(contentsOf: fileURL) else {
            prompt = ""
            replacements = []
            compiledRules = []
            lastModDate = nil
            lastFileSize = nil
            return
        }
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode(DictionaryData.self, from: data) {
            prompt = decoded.prompt
            replacements = DictionaryStore.cleanRules(decoded.replacements)
        } else if let legacy = try? decoder.decode([ReplacementRule].self, from: data) {
            prompt = ""
            replacements = DictionaryStore.cleanRules(legacy)
        } else {
            prompt = ""
            replacements = []
        }
        compileRules()
        updateFileMetadata()
    }

    /// Speichert Hinweis und Regeln. Erst schreiben, dann übernehmen: schlägt das Schreiben fehl, wird der Fehler geworfen und
    /// der bisherige (gespeicherte) Stand bleibt unverändert aktiv.
    func update(prompt: String, replacements: [ReplacementRule]) throws {
        let newPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let newRules = DictionaryStore.cleanRules(replacements)
        try write(DictionaryData(prompt: newPrompt, replacements: newRules))
        self.prompt = newPrompt
        self.replacements = newRules
        compileRules()
        onChange?()
    }

    /// Legt `dictionary.json` bei Bedarf leer an, damit die Datei im Finder gezeigt werden kann.
    func ensureFileExists() {
        guard !FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do { try write(DictionaryData(prompt: prompt, replacements: replacements)) } catch {
            NSLog("Superbubble: Wörterbuch konnte nicht angelegt werden: \(error)")
        }
    }

    func currentPrompt() -> String {
        reloadIfModified()
        return prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Entfernt ein unnötiges äußeres `»…«`-Paar und wendet alle Wort-Ersetzungen an.
    func apply(to input: String) -> String {
        reloadIfModified()
        var out = DictionaryStore.stripOuterGuillemets(input)
        for item in compiledRules {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = item.regex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: item.replacementTemplate)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Entfernt `»` am Anfang und `«` am Ende nur, wenn sonst keine Guillemets im Text stehen.
    static func stripOuterGuillemets(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.hasPrefix("»"), trimmed.hasSuffix("«") else {
            return trimmed
        }
        let inner = trimmed.dropFirst().dropLast()
        guard !inner.contains("»"), !inner.contains("«") else {
            return trimmed
        }
        return String(inner).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanRules(_ raw: [ReplacementRule]) -> [ReplacementRule] {
        raw.compactMap { rule in
            let orig = rule.original.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !orig.isEmpty else { return nil }
            let target = rule.with.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return ReplacementRule(original: orig, with: target)
        }
    }

    private func compileRules() {
        compiledRules = replacements.sorted { $0.original.count > $1.original.count }.compactMap { rule in
            let pattern = "(?<![\\p{L}\\p{N}])" + rule.original.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s+"#) + "(?![\\p{L}\\p{N}])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            let template = NSRegularExpression.escapedTemplate(for: rule.with)
            return (regex: regex, replacementTemplate: template)
        }
    }

    private func write(_ payload: DictionaryData) throws {
        guard fileAllowed else { throw LinkRefused() }
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(payload).write(to: fileURL, options: .atomic)
        updateFileMetadata()
    }

    private func updateFileMetadata() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        lastModDate = attrs?[.modificationDate] as? Date
        lastFileSize = attrs?[.size] as? NSNumber
    }
}
