import Cocoa
import ApplicationServices

/// LAB: Abschottung aller Testläufe des Bundles von der System-Zwischenablage und den echten Einstellungen.
/// Testlauf = `--grafiktest`, `--transkribiere`, `--testaufnahme`, `--fenstertest`, `--modelltest` oder `--nur-ziel`.
/// Testläufe bekommen eine eigene, eindeutig benannte Zwischenablage (`NSPasteboard.withUniqueName()`), sperren
/// „Zwischenablage wiederherstellen“ und den Autostart; im normalen Betrieb gilt `NSPasteboard.general`.
enum TestRunIsolation {
    /// Jede Testart UND jeder Lauf mit eigenem Datenordner (`--daten`) ist ein Testlauf.
    static func isTestRun(grafikTest: Bool, dictationTest: Bool, windowTest: Bool, modelTest: Bool, onlyTarget: Bool, dataDir: Bool = false) -> Bool {
        grafikTest || dictationTest || windowTest || modelTest || onlyTarget || dataDir
    }

    /// Einstellungen dieser Instanz: normal die eigene Domain (`com.m01n.superbubble`); im Testlauf rein im Speicher
    /// (liest und schreibt nie echte Defaults, legt keine Plist an).
    static func defaults(testRun: Bool) -> UserDefaults {
        testRun ? MemoryDefaults() : .standard
    }

    /// Zwischenablage für diese Instanz. Im Testlauf wird `NSPasteboard.general` nicht einmal angefordert.
    static func pasteboard(testRun: Bool) -> NSPasteboard {
        testRun ? NSPasteboard.withUniqueName() : NSPasteboard.general
    }

    // MARK: Pfade in `--daten`/`--ausgabe` (Testläufe)

    /// Erster symbolischer Link UNTERHALB von `dir` (der Ordner selbst prüft `isSeparateDataDir` kanonisch). Folgt keinem
    /// Link (verlinkte Ordner werden nicht betreten). nil = keiner oder Ordner fehlt.
    static func firstSymlink(inside dir: URL) -> URL? {
        let fm = FileManager.default
        let base = dir.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: base.path, isDirectory: &isDir), isDir.boolValue,
              let en = fm.enumerator(at: base, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [], errorHandler: { _, _ in true })
        else { return nil }
        for case let u as URL in en where (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            return u
        }
        return nil
    }

    /// true nur, wenn `url` unterhalb von `root` liegt und weder eine Zwischenkomponente noch das Ziel selbst ein symbolischer
    /// Link ist (lstat Komponente für Komponente ab der Wurzel, kein `.`/`..`), dann bleibt der Pfad zwingend in der Wurzel.
    /// Noch fehlende Komponenten sind erlaubt (sie werden als echte Ordner/Dateien angelegt). Für Testläufe mit `--daten`/`--ausgabe`.
    static func isInsideWithoutLinks(_ url: URL, root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.path
        let target = url.standardizedFileURL.path
        guard rootPath != "/", target.hasPrefix(rootPath + "/") else { return false }
        let rest = target.dropFirst(rootPath.count + 1).split(separator: "/").map(String.init)
        guard !rest.isEmpty, !rest.contains(".."), !rest.contains(".") else { return false }
        var current = root.resolvingSymlinksInPath().path
        for component in rest {
            current += "/" + component
            var st = stat()
            guard lstat(current, &st) == 0 else { break }   // ab hier fehlt der Pfad: wird neu und echt angelegt
            if st.st_mode & S_IFMT == S_IFLNK { return false }
        }
        // Ab der aufgelösten Wurzel nur echte Einträge, kein Link, kein `.`/`..`: der Pfad kann die Wurzel nicht verlassen.
        return true
    }
}

/// LAB: Einstellung „Zwischenablage nach Einfügen wiederherstellen“ (UserDefaults-Key `restoreClipboard`, Standard aus).
/// Gesperrte Instanzen (Grafiktest) lesen und schreiben die Defaults nie: dort immer aus.
struct RestoreClipboardSetting {
    static let key = "restoreClipboard"
    let defaults: UserDefaults
    let restricted: Bool

    var isEnabled: Bool {
        guard !restricted else { return false }
        return defaults.object(forKey: RestoreClipboardSetting.key) as? Bool ?? false
    }

    /// false = nicht gespeichert (gesperrte Grafiktest-Instanz).
    @discardableResult
    func set(_ enabled: Bool) -> Bool {
        guard !restricted else { return false }
        defaults.set(enabled, forKey: RestoreClipboardSetting.key)
        return true
    }
}

/// LAB: Vollständige Kopie des Inhalts einer Zwischenablage (alle Einträge mit allen lesbaren Typen als Rohdaten).
/// Typen ohne Daten (z. B. nicht mehr lieferbare „lazy“ Typen einer beendeten App) werden übersprungen.
struct ClipboardSnapshot {
    let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]
    /// Die Zwischenablage war vorher leer: Wiederherstellen = wieder leeren.
    let wasEmpty: Bool

    /// Inhalt sichern. nil nur, wenn es Einträge gab, aber kein einziger Typ lesbar war (dann gibt es nichts Sicheres
    /// zurückzulegen; das Diktat bleibt in der Zwischenablage).
    static func capture(_ pb: NSPasteboard) -> ClipboardSnapshot? {
        let raw = pb.pasteboardItems ?? []
        if raw.isEmpty { return ClipboardSnapshot(items: [], wasEmpty: true) }
        var items: [[(type: NSPasteboard.PasteboardType, data: Data)]] = []
        for item in raw {
            var entries: [(type: NSPasteboard.PasteboardType, data: Data)] = []
            for t in item.types {
                if let d = item.data(forType: t) { entries.append((t, d)) }
            }
            if !entries.isEmpty { items.append(entries) }
        }
        return items.isEmpty ? nil : ClipboardSnapshot(items: items, wasEmpty: false)
    }

    /// Inhalt zurücklegen (ersetzt den aktuellen Inhalt vollständig). Liefert den changeCount danach.
    @discardableResult
    func restore(to pb: NSPasteboard) -> Int {
        pb.clearContents()
        if !items.isEmpty {
            let objs: [NSPasteboardItem] = items.map { entries in
                let it = NSPasteboardItem()
                for e in entries { it.setData(e.data, forType: e.type) }
                return it
            }
            pb.writeObjects(objs)
        }
        return pb.changeCount
    }
}

/// LAB: Wiederherstellen der Zwischenablage kurz nach dem Einfügen (nur wenn eingestellt und wirklich ⌘V gesendet wurde).
/// Zurückgelegt wird nur, wenn seit dem Schreiben des Diktats niemand die Zwischenablage geändert hat (`changeCount`).
/// Ein neues Ausliefern bricht einen noch ausstehenden Restore immer zuerst ab – alter Inhalt überschreibt nie ein neues Diktat.
final class ClipboardRestorer {
    static let shared = ClipboardRestorer()
    /// Wartezeit nach dem Senden von ⌘V, bis die Ziel-App den Text sicher gelesen hat.
    var delay: TimeInterval = 0.25

    private struct Pending {
        let snapshot: ClipboardSnapshot
        let pasteboard: NSPasteboard
        let expectedChangeCount: Int
        let work: DispatchWorkItem
    }
    private var pending: Pending?
    private(set) var restoredCount = 0
    private(set) var skippedChangedCount = 0
    private(set) var cancelledCount = 0

    var hasPending: Bool { pending != nil }

    /// Ausstehenden Restore abbrechen. Liefert dessen Sicherung, wenn die Zwischenablage seither unverändert ist (sie enthält
    /// dann noch das vorige Diktat; die Sicherung ist der eigentliche Inhalt des Nutzers und gilt für ein Folge-Diktat weiter).
    @discardableResult
    func cancelPending(on pb: NSPasteboard) -> ClipboardSnapshot? {
        guard let p = pending else { return nil }
        p.work.cancel()
        pending = nil
        cancelledCount += 1
        return (p.pasteboard === pb && pb.changeCount == p.expectedChangeCount) ? p.snapshot : nil
    }

    func schedule(_ snapshot: ClipboardSnapshot, on pb: NSPasteboard, expectedChangeCount: Int) {
        _ = cancelPending(on: pb)
        let work = DispatchWorkItem { [weak self] in self?.fire() }
        pending = Pending(snapshot: snapshot, pasteboard: pb, expectedChangeCount: expectedChangeCount, work: work)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func fire() {
        guard let p = pending, !p.work.isCancelled else { return }
        pending = nil
        if p.pasteboard.changeCount == p.expectedChangeCount {
            p.snapshot.restore(to: p.pasteboard)
            restoredCount += 1
        } else {
            skippedChangedCount += 1   // inzwischen etwas anderes kopiert: nichts anfassen
        }
    }
}

/// Fügt das Diktat in den Kontext ein, in dem der Nutzer beim Ende der Aufnahme war – und nur dort.
/// Hat sich das Ziel während des Rechnens geändert oder fehlt die Bedienungshilfen-Freigabe, wird NICHT blind eingefügt:
/// der Text landet in der Zwischenablage (und steht in der History), der Nutzer bekommt das klar gesagt.
enum PasteService {
    /// Das Ziel, wie es beim Ende der Aufnahme aussah.
    struct Target {
        let pid: pid_t
        let appName: String
        /// Fokussiertes Fenster der Ziel-App (nur mit Bedienungshilfen-Freigabe bestimmbar). Ohne gemerktes Fenster wird nie eingefügt.
        let window: AXUIElement?
    }

    enum Outcome: Equatable {
        case pasted(app: String)
        case copiedNoPermission
        case copiedTargetChanged(app: String)
        case copiedTargetUnknown(app: String)
        case copiedNoTarget

        var message: String {
            switch self {
            case .pasted(let app): return L10n.f("Eingefügt in %@", app)
            case .copiedNoPermission: return L10n.t("Bedienungshilfen fehlen. Der Text liegt in der Zwischenablage (⌘V).")
            case .copiedTargetChanged(let app): return L10n.f("Fenster gewechselt (Ziel war %@). Der Text liegt in der Zwischenablage (⌘V).", app)
            case .copiedTargetUnknown(let app): return L10n.f("Zielfenster in %@ nicht eindeutig bestimmbar. Der Text liegt in der Zwischenablage (⌘V).", app)
            case .copiedNoTarget: return L10n.t("Kein Zielfenster. Der Text liegt in der Zwischenablage (⌘V).")
            }
        }
    }

    /// Entscheidung, ob eingefügt werden darf – als reine Funktion, damit sie ohne Fenster und Tasten prüfbar ist.
    enum Decision: Equatable { case paste, noTarget, noPermission, targetUnknown, targetChanged }

    /// Eingefügt wird NUR, wenn bei Aufnahme-Ende ein bestimmtes Fenster gemerkt wurde und genau dieses Fenster beim
    /// Ergebnis noch das aktuelle der vordersten App ist. Fehlt das gemerkte oder das aktuelle Fenster, wird nie eingefügt –
    /// auch nicht in ein anderes Fenster derselben App.
    static func decide(targetCaptured: Bool, trusted: Bool, storedWindowKnown: Bool, sameFrontApp: Bool,
                       currentWindowKnown: Bool, sameWindow: Bool) -> Decision {
        if !targetCaptured { return .noTarget }
        if !trusted { return .noPermission }
        if !storedWindowKnown { return .targetUnknown }
        if !sameFrontApp { return .targetChanged }
        if !currentWindowKnown { return .targetUnknown }
        return sameWindow ? .paste : .targetChanged
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Zeigt die reguläre macOS-Abfrage für Bedienungshilfen (nur auf ausdrücklichen Klick in der Einrichtung).
    static func requestTrust() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    private static func focusedWindow(of pid: pid_t) -> AXUIElement? {
        guard isTrusted else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// Nur für Testläufe (`--nur-ziel <bundle-id>`): Einfügen ausschließlich in diese App zulassen.
    static var testOnlyTargetBundleID: String?

    /// Aktuelles Ziel bestimmen (vorderste App, nicht das Lab selbst).
    static func captureTarget() -> Target? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        if let only = testOnlyTargetBundleID, app.bundleIdentifier != only { return nil }
        return Target(pid: app.processIdentifier, appName: app.localizedName ?? "App", window: focusedWindow(of: app.processIdentifier))
    }

    /// Schreibt den Text in die Zwischenablage; liefert den changeCount direkt nach dem Schreiben.
    @discardableResult
    static func copy(_ text: String, to pb: NSPasteboard = .general) -> Int {
        pb.clearContents()
        pb.setString(text, forType: .string)
        return pb.changeCount
    }

    /// Nimmt die Zwischenablage für ein neues Ausliefern in Besitz: bricht einen ausstehenden Restore ab, sichert (nur mit
    /// `restoreClipboard`) den Inhalt des Nutzers – bei schnellem Folge-Diktat die noch gültige Sicherung von davor – und
    /// schreibt den Text. Rückgabe: Sicherung (nil = nichts wiederherzustellen) und changeCount nach dem Schreiben.
    static func prepareClipboard(_ text: String, restoreClipboard: Bool, pasteboard pb: NSPasteboard,
                                 restorer: ClipboardRestorer = .shared) -> (snapshot: ClipboardSnapshot?, changeCount: Int) {
        let carried = restorer.cancelPending(on: pb)
        let snapshot = restoreClipboard ? (carried ?? ClipboardSnapshot.capture(pb)) : nil
        let cc = copy(text, to: pb)
        return (snapshot, cc)
    }

    /// Nach dem Ergebnis: nur bei `.pasted` (⌘V wirklich gesendet) und vorhandener Sicherung den Restore planen.
    /// Alle „kopiert“-Fälle behalten das Diktat in der Zwischenablage (der Nutzer braucht es für ⌘V).
    static func finishClipboard(_ outcome: Outcome, snapshot: ClipboardSnapshot?, changeCount: Int, pasteboard pb: NSPasteboard,
                                restorer: ClipboardRestorer = .shared) {
        guard case .pasted = outcome, let s = snapshot else { return }
        restorer.schedule(s, on: pb, expectedChangeCount: changeCount)
    }

    /// Liefert den Text aus. Der Text liegt danach in jedem Fall in der Zwischenablage (wie beim Original).
    /// `restoreClipboard` (Einstellung, nie bei „Erneut transkribieren“): nach erfolgreichem Einfügen wird der vorige Inhalt
    /// nach ~250 ms zurückgelegt, sofern die Zwischenablage seither unverändert ist.
    /// Isolierte Zwischenablage (Testlauf, `TestRunIsolation`): nur dorthin schreiben – nie ⌘V senden, denn das globale ⌘V
    /// würde in der Ziel-App den Inhalt der System-Zwischenablage einfügen. Ergebnis dann immer `.copiedNoTarget`, kein Restore.
    static func deliver(_ text: String, to target: Target?, restoreClipboard: Bool = false, pasteboard: NSPasteboard = .general) -> Outcome {
        let prep = prepareClipboard(text, restoreClipboard: restoreClipboard, pasteboard: pasteboard)
        guard pasteboard.name == .general else { return .copiedNoTarget }
        let outcome = decideAndPaste(target: target)
        finishClipboard(outcome, snapshot: prep.snapshot, changeCount: prep.changeCount, pasteboard: pasteboard)
        return outcome
    }

    /// Wie oft dieser Prozess ⌘V gesendet hat (Diagnose/Prüfung).
    private(set) static var commandVPosts = 0

    private static func decideAndPaste(target: Target?) -> Outcome {
        let trusted = isTrusted
        let front = NSWorkspace.shared.frontmostApplication
        let sameFrontApp = target != nil && front?.processIdentifier == target?.pid
        // Das aktuelle Fenster nur bestimmen, wenn es darauf noch ankommt.
        let currentWindow: AXUIElement? = (trusted && sameFrontApp && target?.window != nil) ? focusedWindow(of: target!.pid) : nil
        let sameWindow: Bool = {
            guard let before = target?.window, let now = currentWindow else { return false }
            return CFEqual(before, now)
        }()
        let decision = decide(targetCaptured: target != nil, trusted: trusted, storedWindowKnown: target?.window != nil,
                              sameFrontApp: sameFrontApp, currentWindowKnown: currentWindow != nil, sameWindow: sameWindow)
        let appName = target?.appName ?? "App"
        switch decision {
        case .noTarget: return .copiedNoTarget
        case .noPermission: return .copiedNoPermission
        case .targetUnknown: return .copiedTargetUnknown(app: appName)
        case .targetChanged: return .copiedTargetChanged(app: appName)
        case .paste: break
        }
        guard let src = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true),   // 9 = "v"
              let keyUp = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false) else {
            return .copiedNoPermission
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        commandVPosts += 1
        return .pasted(app: appName)
    }
}
