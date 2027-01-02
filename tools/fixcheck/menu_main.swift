import Cocoa
import AVFoundation

// Prüft (an unverändertem App-Code, ohne die App zu starten und ohne ein Fenster zu zeigen):
//   A. das entschlackte Menüleisten-Menü (alle Diktat-Zustände, Grafiktest, Einrichtungs-Hinweis, keine Untermenüs)
//   B. das Rechtsklick-Kontextmenü der Figur (0 / 3 / 8 Diktate, höchstens 5 kompakte Einträge, Kopieren nur auf eigener
//      Zwischenablage, Grafiktest ohne Datenzugriff)
//   C. das App-Hauptmenü (⌘, ⌘H ⌘Q ⌘W und Bearbeiten-Kürzel)
//   D. Rechtsklick/⌃-Klick greift nie (kein Griff, kein Umziehen, kein onOptionDrag), Hitbox-Prüfung, Overlay verborgen = kein Menü
//   E. SettingsWindowController: Tab-Wechsel, Testlauf-Sperre, Erststart-Auswahl, Freigabe-Meldung
//   K. Einrichtungsassistent (Schrittlogik, Überspringen, Fokus nach Freigaben, Sperre, Zero-Idle), Zweitstart, „Allgemein“
// Aufruf: menucheck <Shaders.metal> <arbeitsordner> <Quellordner>
let args = CommandLine.arguments
// Nur im Prüfprozess beide Einstellungen der macOS-Tastaturnavigation nachstellen.
final class MenuTestApplication: NSApplication {
    var keyboardNavigation: Bool?
    override var isFullKeyboardAccessEnabled: Bool { keyboardNavigation ?? super.isFullKeyboardAccessEnabled }
}
let app = MenuTestApplication.shared
app.setActivationPolicy(.prohibited)
let work = URL(fileURLWithPath: args[2], isDirectory: true)
try? FileManager.default.removeItem(at: work)
try! FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
// Paket B2: echte DE/EN-Tabellen aus Resources/*.lproj (kein App-Bundle); alle bisherigen Prüfungen laufen auf Deutsch.
let resourcesDir = URL(fileURLWithPath: args[1]).deletingLastPathComponent()
L10n.resourcesRootOverride = resourcesDir
L10n.select(.de)

var fails = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if !ok { fails += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
func titles(_ m: NSMenu) -> [String] { m.items.map { $0.isSeparatorItem ? "—" : $0.title } }

// MARK: A. Menüleiste
print("— A. Menüleisten-Menü —")
let actions = MenuActions()
var fired: [String] = []
actions.toggleDictation = { fired.append("toggle") }
actions.cancelDictation = { fired.append("cancel") }
actions.openHistory = { fired.append("history") }
actions.openSettings = { fired.append("settings") }
actions.quit = { fired.append("quit") }

var st = AppMenus.StatusState()
st.hotkeyLine = "Diktier-Taste: ⌘ Rechts"
let idle = AppMenus.statusMenu(st, actions: actions)
check("Ruhezustand: genau Kopf, Status, Taste | Diktat starten | History, Einstellungen, Updates | Beenden",
      titles(idle) == ["Superbubble", "Bereit", "Diktier-Taste: ⌘ Rechts", "—", "Diktat starten", "—", "History …", "Einstellungen …", "Nach Updates suchen …", "—", "Superbubble beenden"],
      titles(idle).joined(separator: " / "))
check("Ohne Modellzustand keine Modellauswahl", idle.items.allSatisfy { $0.submenu == nil })
do {
    var state = st
    state.selectedModel = .cohere
    state.installedModels = [.largeV3, .cohere]
    state.canChooseModel = true
    let picker = MenuActions()
    var picked: ModelStore.WhisperModel?
    picker.chooseModel = { picked = $0 }
    let menu = AppMenus.statusMenu(state, actions: picker)
    let choices = menu.items.compactMap(\.submenu).first?.items ?? []
    if let c = choices.last, let action = c.action { _ = c.target?.perform(action, with: c) }
    check("Modellwahl: vier Whisper-Modelle und Cohere, Auswahl, Status und Download",
          choices.count == 5 && choices.last?.state == .on && picked == .cohere &&
          choices.first?.title.contains("laden") == true && choices[3].title == "Whisper Large v3")
    state.dictation = .recording
    check("Modellwechsel während Aufnahme gesperrt",
          AppMenus.statusMenu(state, actions: picker).items.compactMap(\.submenu).first?.items.allSatisfy { !$0.isEnabled } == true)
}
let keyOf = { (m: NSMenu, t: String) in m.items.first { $0.title == t }?.keyEquivalent ?? "?" }
check("Kürzel: History ⌘H, Einstellungen ⌘,, Beenden ⌘Q",
      keyOf(idle, "History …") == "h" && keyOf(idle, "Einstellungen …") == "," && keyOf(idle, "Superbubble beenden") == "q")
check("Kopf/Status/Taste nicht anklickbar", idle.items[0...2].allSatisfy { !$0.isEnabled })
for item in idle.items where item.action != nil { _ = item.target?.perform(item.action!, with: item) }
check("Aktionen erreichen die App (Start, History, Einstellungen, Beenden)", fired == ["toggle", "history", "settings", "quit"], fired.joined(separator: ","))

st.dictation = .recording; st.statusText = "🔴 Aufnahme läuft (Esc bricht ab)"
let rec = AppMenus.statusMenu(st, actions: actions)
check("Aufnahme: „Diktat beenden und Text einfügen“ + „Aufnahme abbrechen“",
      titles(rec).contains("Diktat beenden und Text einfügen") && titles(rec).contains("Aufnahme abbrechen"))
st.dictation = .starting
check("Mikrofon startet: ebenfalls Abbrechen-Eintrag", titles(AppMenus.statusMenu(st, actions: actions)).contains("Aufnahme abbrechen"))
st.dictation = .transcribing; st.statusText = "⏳ Text entsteht lokal …"
let tr = AppMenus.statusMenu(st, actions: actions)
let trStart = tr.items.first { $0.title == "Diktat starten" }
check("Transkription: Start gesperrt, „Transkription abbrechen“ vorhanden",
      trStart?.isEnabled == false && titles(tr).contains("Transkription abbrechen"))
check("Abbrechen-Eintrag nur außerhalb des Ruhezustands", !titles(idle).contains("Aufnahme abbrechen") && !titles(idle).contains("Transkription abbrechen"))
st.dictation = .idle; st.statusText = "Bereit"; st.needsSetup = true; st.notices = ["⚠️ Testfehler"]
let setup = AppMenus.statusMenu(st, actions: actions)
check("Einrichtung nötig: „⚠️ Einstellungen (Einrichtung nötig) …“ mit ⌘,", keyOf(setup, "⚠️ Einstellungen (Einrichtung nötig) …") == ",")
check("Warnzeile nur bei Bedarf", titles(setup).contains("⚠️ Testfehler") && !titles(idle).contains("⚠️ Testfehler"))
var gst = AppMenus.StatusState(); gst.restricted = true
let g = AppMenus.statusMenu(gst, actions: actions)
check("Grafiktest-Menü bleibt isoliert", titles(g) == ["Superbubble · stummer Grafiktest", "Kein Diktat, keine Einstellungen in dieser Instanz", "—", "Grafiktest beenden"])

// MARK: B. Kontextmenü
print("— B. Kontextmenü der Figur —")
func entries(_ n: Int, failedEvery: Int = 0) -> [HistoryEntry] {
    (0..<n).map { i in
        let failed = failedEvery > 0 && i % failedEvery == 1
        return HistoryEntry(id: "id\(i)", timestamp: Date(timeIntervalSince1970: 1_800_000_000 - Double(i) * 60), durationSeconds: 3, processingMs: 500,
                            text: failed ? "" : "Diktat Nummer \(i) mit einem ziemlich langen Text, der im Menü gekürzt werden muss",
                            wavFile: nil, status: failed ? .failed : .ok, note: nil)
    }
}
var copied: [String] = []
actions.copyEntry = { copied.append($0) }
let c0 = AppMenus.figureContextMenu(entries: [], restricted: false, actions: actions)
check("0 Diktate: „Noch keine Diktate“, History öffnen …, Einstellungen …",
      titles(c0) == ["Noch keine Diktate", "—", "History öffnen …", "Einstellungen …"], titles(c0).joined(separator: " / "))
let c3 = AppMenus.figureContextMenu(entries: entries(3), restricted: false, actions: actions)
check("3 Diktate: Kopf + 3 Einträge + Trenner + 2 Aktionen", c3.items.count == 7 && c3.items[0].title == "Letzte Diktate" && !c3.items[0].isEnabled)
let c8 = AppMenus.figureContextMenu(entries: entries(8), restricted: false, actions: actions)
let c8entries = c8.items.filter { $0.representedObject is String }
check("8 Diktate: nur 5 Einträge, neueste zuerst", c8entries.count == 5 && c8entries.map { $0.representedObject as! String } == ["id0", "id1", "id2", "id3", "id4"])
let re = try! NSRegularExpression(pattern: "^\\[\\d\\d:\\d\\d\\] .{1,47}$")
check("Einträge kompakt: „[HH:mm] <gekürzt>“ (≤ 46 Zeichen Text + …)",
      c8entries.allSatisfy { re.firstMatch(in: $0.title, range: NSRange($0.title.startIndex..., in: $0.title)) != nil && $0.title.hasSuffix("…") },
      c8entries.first?.title ?? "")
let cf = AppMenus.figureContextMenu(entries: entries(8, failedEvery: 2), restricted: false, actions: actions)
check("Fehlgeschlagene Diktate erscheinen nicht", cf.items.compactMap { $0.representedObject as? String }.allSatisfy { Int($0.dropFirst(2))! % 2 == 0 })
check("Kürzel im Kontextmenü: History ⌘H, Einstellungen ⌘,", keyOf(c3, "History öffnen …") == "h" && keyOf(c3, "Einstellungen …") == ",")
let pick = c3.items[2]
_ = pick.target?.perform(pick.action!, with: pick)
check("Klick auf Eintrag kopiert genau dieses Diktat (ID an die App)", copied == ["id1"], copied.joined(separator: ","))
let cg = AppMenus.figureContextMenu(entries: entries(8), restricted: true, actions: actions)
check("Grafiktest: nur neutraler Hinweis, keine Diktate, keine Einstellungen",
      cg.items.count == 2 && cg.items.allSatisfy { !$0.isEnabled && $0.action == nil })

// Kopieren der App: in die Zwischenablage DIESER Instanz (Testlauf: eigene), nie NSPasteboard.general.
let src = args[3]
func code(_ f: String) -> String {
    ((try? String(contentsOfFile: src + "/" + f, encoding: .utf8)) ?? "").split(separator: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
}
let appCode = code("AppDelegate.swift")
let copyFn = appCode.range(of: "private func copyHistoryEntry(id: String)").map { String(appCode[$0.lowerBound...].prefix(400)) } ?? ""
check("App kopiert auf die eigene Zwischenablage `pasteboard` (Testlauf: TestRunIsolation), nicht .general",
      copyFn.contains("let pb = pasteboard") && copyFn.contains("guard !restrictedTestInstance")
      && appCode.contains("TestRunIsolation.pasteboard(testRun: options.isTestRun)")
      && !["AppDelegate.swift", "AppMenus.swift", "SettingsWindowController.swift", "SettingsUI.swift", "OverlayController.swift"].contains { code($0).contains("NSPasteboard.general") })
// Echter Kopierweg wie in der App, auf einer eigenen, isolierten Zwischenablage
let iso = TestRunIsolation.pasteboard(testRun: true)
let store = entries(3)
actions.copyEntry = { id in
    guard let e = store.first(where: { $0.id == id }) else { return }
    iso.clearContents(); iso.setString(e.text, forType: .string)
}
_ = c3.items[1].target?.perform(c3.items[1].action!, with: c3.items[1])
check("Kopieren landet auf der isolierten Zwischenablage", iso.string(forType: .string) == store[0].text)
iso.releaseGlobally()

// MARK: C. Hauptmenü
print("— C. App-Hauptmenü —")
let main = AppMenus.mainMenu(actions: actions)
let all = main.items.flatMap { $0.submenu?.items ?? [] }
func has(_ key: String, _ mods: NSEvent.ModifierFlags, _ sel: String) -> Bool {
    all.contains { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == mods && $0.action.map(NSStringFromSelector) == sel }
}
check("App-Menü: ⌘, Einstellungen, ⌘H History, ⌘Q Beenden",
      has(",", .command, "openSettingsAction:") && has("h", .command, "openHistoryAction:") && has("q", .command, "quitAction:"))
check("Ablage: ⌘W schließt das Fenster", has("w", .command, "performClose:"))
check("Bearbeiten: ⌘Z ⇧⌘Z ⌘X ⌘C ⌘V ⌘A über die Responder-Kette",
      has("z", .command, "undo:") && has("z", [.command, .shift], "redo:") && has("x", .command, "cut:") && has("c", .command, "copy:")
      && has("v", .command, "paste:") && has("a", .command, "selectAll:")
      && all.filter { ["undo:", "redo:", "cut:", "copy:", "paste:", "selectAll:", "performClose:"].contains($0.action.map(NSStringFromSelector) ?? "") }.allSatisfy { $0.target == nil })

// MARK: D. Rechtsklick greift nie
print("— D. Rechtsklick / ⌃-Klick —")
check("Tastenauswertung: links greift, rechts/⌃-links nie",
      OverlayController.primaryButtonDown(pressedMouseButtons: 1, modifiers: []) && OverlayController.primaryButtonDown(pressedMouseButtons: 1, modifiers: [.option])
      && !OverlayController.primaryButtonDown(pressedMouseButtons: 2, modifiers: []) && !OverlayController.primaryButtonDown(pressedMouseButtons: 2, modifiers: [.option])
      && !OverlayController.primaryButtonDown(pressedMouseButtons: 1, modifiers: [.control]) && !OverlayController.primaryButtonDown(pressedMouseButtons: 1, modifiers: [.control, .option]))
for p in [OverlayPosition.untenRechts, .obenMitte, .linksMitte] {
    let sim = BubbleSim()
    sim.position = p
    sim.layout(width: p.panelSize.width, height: p.panelSize.height)
    let hiddenHit = sim.hitsBody(clientX: p.panelSize.width / 2, clientY: p.panelSize.height / 2)
    var frame = 0
    func step(_ m: (Double, Double), buttons: Int, mods: NSEvent.ModifierFlags) {
        sim.setDrive(.speaking)
        let down = OverlayController.primaryButtonDown(pressedMouseButtons: buttons, modifiers: mods)
        sim.applyInput(level: 0, syllable: 0, pitchTilt: 0, mouse: m, mouseDown: down, optionDown: mods.contains(.option), nowMs: Double(frame + 1) * 1000 / 60)
        _ = sim.takeMoveEvent()
        sim.advanceClock(by: 1.0 / 60)
        _ = sim.physics(1.0 / 60)
        frame += 1
    }
    for _ in 0..<60 { step((-500, -500), buttons: 0, mods: []) }
    let h = sim.restHeadWorld, c = sim.toClient(h.x, h.y)
    let hitHead = sim.hitsBody(clientX: c.x, clientY: c.y)
    let hitFar = sim.hitsBody(clientX: -55, clientY: -55)
    // Rechtsklick (auch mit ⌥ und ⌃) auf den Kopf und weit wegziehen
    var everGrip = false, everMove = false
    for mods: NSEvent.ModifierFlags in [[], [.option], [.control, .option]] {
        let buttons = mods.contains(.control) ? 1 : 2   // ⌃-Klick = linke Taste mit ⌃
        step((c.x, c.y), buttons: 0, mods: mods)
        for k in 0...30 {
            step((c.x - Double(k) * 12, c.y - Double(k) * 9), buttons: buttons, mods: mods)
            everGrip = everGrip || sim.pointerDown
            everMove = everMove || sim.moving
        }
        step((c.x, c.y), buttons: 0, mods: [])
    }
    // Gegenprobe: echtes ⌥-Linksziehen löst die Figur (die Prüfung ist empfindlich)
    step((c.x, c.y), buttons: 0, mods: [.option])
    var leftMoves = false
    for k in 0...30 { step((c.x - Double(k) * 12, c.y - Double(k) * 9), buttons: 1, mods: [.option]); leftMoves = leftMoves || sim.moving }
    check("\(p.rawValue): Hitbox (Kopf ja, weit daneben nein, verborgen nein); Rechts-/⌃-Klick ohne Griff und Umziehen; ⌥-Links zieht um (Gegenprobe)",
          hitHead && !hitFar && !hiddenHit && !everGrip && !everMove && leftMoves,
          "Kopf \(hitHead), daneben \(hitFar), verborgen \(hiddenHit), Griff \(everGrip), Umziehen \(everMove), Gegenprobe \(leftMoves)")
}
if let device = MTLCreateSystemDefaultDevice(), let shader = try? String(contentsOfFile: args[1], encoding: .utf8),
   let renderer = try? BubbleRenderer(device: device, shaderSource: shader) {
    let overlay = OverlayController(renderer: renderer, colorId: 3)
    var providerCalls = 0, dragSignals = 0
    overlay.contextMenuProvider = { providerCalls += 1; return NSMenu() }
    overlay.onOptionDrag = { dragSignals += 1 }
    let m = overlay.contextMenu(atScreenPoint: NSPoint(x: overlay.windowFrame.midX, y: overlay.windowFrame.midY))
    check("Overlay verborgen: kein Kontextmenü, Provider nicht gefragt, kein onOptionDrag",
          m == nil && providerCalls == 0 && dragSignals == 0 && (overlay.diagnostics["contextMenuMisses"] as? Int) == 1)
} else { check("Renderer für Overlay-Prüfung", false) }

// MARK: E. Einstellungsfenster
print("— E. Einstellungsfenster —")
final class FakeHost: SettingsHost {
    var snap = SettingsSnapshot()
    var received: [SettingsAction] = []
    /// Optional: verhält sich wie die App (z. B. synchrones refresh(), echtes Speichern).
    var onPerform: ((SettingsAction) -> String?)?
    func settingsSnapshot() -> SettingsSnapshot { snap }
    @discardableResult
    func perform(_ action: SettingsAction) -> String? { received.append(action); return onPerform?(action) }
}
let defaults = MemoryDefaults()   // rein im Speicher: keine Prüf-Plist
let dataEmpty = work.appendingPathComponent("leer"), dataModel = work.appendingPathComponent("mit-modell")
let modelsEmpty = ModelStore(labSupportDir: dataEmpty, devOverridePath: nil, initialModel: .largeV3Turbo, defaults: defaults)
try! FileManager.default.createDirectory(at: dataModel.appendingPathComponent("models"), withIntermediateDirectories: true)
let mURL = dataModel.appendingPathComponent("models/\(ModelStore.WhisperModel.largeV3Turbo.fileName)")
FileManager.default.createFile(atPath: mURL.path, contents: nil)
let fh = try! FileHandle(forWritingTo: mURL); try! fh.truncate(atOffset: UInt64(ModelStore.WhisperModel.largeV3Turbo.expectedSize)); try! fh.close()
let modelsReady = ModelStore(labSupportDir: dataModel, devOverridePath: nil, initialModel: .largeV3Turbo, defaults: defaults)
check("Erststart ohne Modell -> Bereich „Sprachmodell“", SettingsWindowController.initialSection(models: modelsEmpty) == .model)
check("Erststart mit Modell -> Bereich „Allgemein“", SettingsWindowController.initialSection(models: modelsReady) == .general)
check("Einrichtung vollständig nur mit Modell, Engine, Mikrofon und Bedienungshilfen",
      SettingsWindowController.isSetupComplete(models: modelsReady, engineAvailable: true, micAuthorized: true, accessibilityTrusted: true)
      && !SettingsWindowController.isSetupComplete(models: modelsReady, engineAvailable: false, micAuthorized: true, accessibilityTrusted: true)
      && !SettingsWindowController.isSetupComplete(models: modelsReady, engineAvailable: true, micAuthorized: false, accessibilityTrusted: true)
      && !SettingsWindowController.isSetupComplete(models: modelsReady, engineAvailable: true, micAuthorized: true, accessibilityTrusted: false)
      && !SettingsWindowController.isSetupComplete(models: modelsEmpty, engineAvailable: true, micAuthorized: true, accessibilityTrusted: true))
check("Fehlliste nennt genau das Fehlende",
      SettingsWindowController.missingRequirements(models: modelsEmpty, engineAvailable: true, micAuthorized: false, accessibilityTrusted: true)
      == ["Sprachmodell laden", "Mikrofon erlauben"])

let dict = DictionaryStore(supportDir: dataModel)
try! dict.update(prompt: "Kubernetes", replacements: [ReplacementRule(original: "a", with: "b"), ReplacementRule(original: "c", with: "d")])
var trusted = false
let host = FakeHost()
let openWin = SettingsWindowController(host: host, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { trusted },
                                    microphoneStatus: { .authorized })
for s in SettingsWindowController.Section.allCases {
    openWin.prepareOffscreen(s)
    let texts = allViews(openWin.windowForTest?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
    check("Tab „\(s.title)“: aktiv, Titel sichtbar, Fenster „Superbubble · Einstellungen“",
          openWin.currentSection == s && texts.contains(s.title) && openWin.windowForTest?.title == "Superbubble · Einstellungen" && openWin.windowForTest?.isVisible == false)
}
func allViews(_ v: NSView?) -> [NSView] { guard let v = v else { return [] }; return [v] + v.subviews.flatMap { allViews($0) } }
check("Wörterbuch-Bereich zeigt die gespeicherten Regeln", openWin.dictionaryRuleCountForTest == 2)
do {
    final class CountingDefaults: MemoryDefaults {
        var reads = 0, writes = 0
        override func object(forKey key: String) -> Any? {
            reads += 1
            return super.object(forKey: key)
        }
        override func set(_ value: Bool, forKey key: String) {
            writes += 1
            super.set(value, forKey: key)
        }
    }
    let prefs = CountingDefaults()
    let setting = HoverPeekSetting(defaults: prefs, restricted: false)
    check("Hover-Durchblick ist ab Werk aus", !setting.isEnabled)
    setting.set(true)
    check("Hover-Durchblick wird in isolierten Einstellungen gespeichert", prefs.bool(forKey: "clickThroughHoverPeek") == true && setting.isEnabled)
    let locked = HoverPeekSetting(defaults: prefs, restricted: true)
    let reads = prefs.reads, writes = prefs.writes
    check("Gesperrter Hover-Durchblick liest und schreibt nie", !locked.isEnabled && !locked.set(false) && prefs.reads == reads && prefs.writes == writes && setting.isEnabled)
    setting.set(false)
    check("Hover-Durchblick lässt sich ausschalten", !setting.isEnabled)

    openWin.prepareOffscreen(.appearance)
    func hoverSwitch() -> NSSwitch? {
        let rows = allViews(openWin.windowForTest?.contentView).compactMap { $0 as? SettingsRow }
        return rows.first { $0.titleLabel.stringValue == "Beim Drüberfahren leicht durchscheinen" }?.accessory as? NSSwitch
    }
    check("Ohne Durchklick ist die Unterzeile ausgeblendet", hoverSwitch() == nil)
    host.snap.clickThrough = true
    openWin.refresh()
    check("Mit Durchklick erscheint der ausgeschaltete Schalter", hoverSwitch()?.state == .off)
    host.snap.clickThroughHoverPeek = true
    openWin.refresh()
    check("Schalter zeigt gespeicherten Hover-Durchblick", hoverSwitch()?.state == .on)
    if let control = hoverSwitch() {
        control.state = .off
        _ = control.sendAction(control.action, to: control.target)
    }
    check("Schalter sendet die Hover-Aktion", host.received.last == .clickThroughHoverPeek(false))
    host.snap.clickThrough = false
    openWin.refresh()
    check("Durchklick aus blendet die eingeschaltete Unteroption aus", hoverSwitch() == nil)
    host.snap.clickThroughHoverPeek = false
}
openWin.prepareOffscreen(.general)
let switchesOpen = allViews(openWin.windowForTest?.contentView).compactMap { $0 as? NSSwitch }
check("Normalbetrieb: Autostart-, Zwischenablage- und Update-Schalter bedienbar", switchesOpen.count == 7 && switchesOpen.allSatisfy { $0.isEnabled })
check("Aktion erreicht die App (Farbe)", openWin.send(.color(2)) && host.received.last == .color(2))
openWin.refresh(); trusted = true; openWin.refresh()
check("Bedienungshilfen neu erteilt -> App startet den Tasten-Monitor neu", host.received.contains(.accessibilityGranted))

// Review-Fund 1: Host ruft wie die App synchron refresh() auf – genau ein Signal, keine Rekursion.
var axTrusted = false, reentrantCalls = 0
let axHost = FakeHost()
let axWin = SettingsWindowController(host: axHost, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { axTrusted },
                                     microphoneStatus: { .authorized })
axHost.onPerform = { a in
    if a == .accessibilityGranted { reentrantCalls += 1; if reentrantCalls < 50 { axWin.refresh() } }   // wie AppDelegate.perform
    return nil
}
axWin.prepareOffscreen(.general)
axWin.refresh()            // „fehlt“ gemerkt
axTrusted = true
axWin.refresh()            // Übergang fehlt -> erteilt, Host ruft synchron zurück
axWin.refresh(); axWin.refresh()
check("Freigabe-Übergang mit synchronem Host-refresh(): genau 1 Signal, kehrt sauber zurück (keine Rekursion)",
      axHost.received.filter { $0 == .accessibilityGranted }.count == 1 && reentrantCalls == 1, "Signale \(reentrantCalls)")

// Review-Fund 6: ungespeicherter Wörterbuch-Entwurf und echte Schreibfehler
let dHost = FakeHost()
let dWin = SettingsWindowController(host: dHost, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { true },
                                    microphoneStatus: { .authorized })
dHost.onPerform = { a in
    if case .saveDictionary(let p, let r) = a {
        do { try dict.update(prompt: p, replacements: r) } catch { return "Speichern fehlgeschlagen: \(error.localizedDescription)" }
    }
    return nil
}
dWin.prepareOffscreen(.dictionary)
dWin.testOnlyEditPrompt("Entwurf: Kubernetes, Superbubble, Metal")
dWin.prepareForShow(.dictionary)    // erneutes „Einstellungen …“
dWin.prepareForShow(nil)
check("Ungespeicherter Entwurf bleibt bei erneutem Öffnen erhalten (nicht durch den gespeicherten Stand ersetzt)",
      dWin.dictionaryPromptForTest == "Entwurf: Kubernetes, Superbubble, Metal" && dWin.dictionaryDirty && dict.prompt == "Kubernetes")
dWin.testOnlySaveDictionary()
check("Speichern mit Erfolg: „Gespeichert“, Entwurf übernommen, nicht mehr ungespeichert",
      dWin.dictionaryStatusForTest == "Gespeichert" && !dWin.dictionaryDirty && dict.prompt == "Entwurf: Kubernetes, Superbubble, Metal")
let roDir = work.appendingPathComponent("schreibgeschuetzt")
try! FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
let roDict = DictionaryStore(supportDir: roDir)
chmod(roDir.path, 0o500)
let roHost = FakeHost()
let roWin = SettingsWindowController(host: roHost, models: modelsReady, dictionary: roDict, locked: false, accessibilityTrusted: { true },
                                     microphoneStatus: { .authorized })
roHost.onPerform = { a in
    if case .saveDictionary(let p, let r) = a {
        do { try roDict.update(prompt: p, replacements: r) } catch { return "Speichern fehlgeschlagen: \(error.localizedDescription)" }
    }
    return nil
}
roWin.prepareOffscreen(.dictionary)
roWin.testOnlyEditPrompt("geht nicht")
roWin.testOnlySaveDictionary()
chmod(roDir.path, 0o700)
check("Schreibfehler (schreibgeschützter Ordner): Fehlermeldung statt „Gespeichert“, Entwurf bleibt ungespeichert, Store unverändert",
      roWin.dictionaryStatusForTest.hasPrefix("Speichern fehlgeschlagen") && roWin.dictionaryDirty && roDict.prompt.isEmpty
      && roWin.dictionaryPromptForTest == "geht nicht" && !FileManager.default.fileExists(atPath: roDict.fileURL.path), roWin.dictionaryStatusForTest)

// Review-Fund 3: Testlauf-Isolation (Optionen, Ordner, Defaults)
print("— F. Testlauf-Isolation —")
let fieldSupport = work.appendingPathComponent("feld/Library/Application Support", isDirectory: true)
let pSB = fieldSupport.appendingPathComponent("Superbubble"), pLab = fieldSupport.appendingPathComponent("Bubblehead Lab"),
    pOrig = fieldSupport.appendingPathComponent("Bubblehead")
for d in [pSB, pLab, pOrig] { try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
let sep = work.appendingPathComponent("getrennt").path
func problem(_ a: [String]) -> String? { LaunchOptions.parse(["x"] + a).isolationProblem(protected: pSB, alsoProtected: [pLab, pOrig]) }
check("--daten allein ist ein Testlauf", LaunchOptions.parse(["x", "--daten", sep]).isTestRun && !LaunchOptions.parse(["x"]).isTestRun)
check("Normalstart ohne Schalter: keine Beanstandung", problem([]) == nil)
check("Testmodi ohne --daten abgelehnt (öffnen nie den echten Ordner)",
      ["--fenstertest", "--grafiktest"].allSatisfy { problem([$0]) != nil } && problem(["--transkribiere", "a.wav"]) != nil
      && problem(["--modelltest", "1"]) != nil && problem(["--nur-ziel", "com.example"]) != nil)
check("Testmodi mit getrenntem --daten (und getrenntem --ausgabe) erlaubt",
      problem(["--fenstertest", "--daten", sep]) == nil && problem(["--fenstertest", "--daten", sep, "--ausgabe", sep + "/png"]) == nil
      && problem(["--grafiktest", "--daten", sep, "--ausgabe", sep + "/belege"]) == nil)
check("--ausgabe im/auf/über geschütztem Ordner abgelehnt – beim Fenstertest genauso wie beim Grafiktest",
      problem(["--fenstertest", "--daten", sep, "--ausgabe", pSB.path + "/fenster"]) != nil
      && problem(["--fenstertest", "--daten", sep, "--ausgabe", pLab.path]) != nil
      && problem(["--grafiktest", "--daten", sep, "--ausgabe", pOrig.path + "/x"]) != nil
      && problem(["--fenstertest", "--daten", sep, "--ausgabe", fieldSupport.path]) != nil)
check("--daten im geschützten Ordner abgelehnt", problem(["--fenstertest", "--daten", pLab.path + "/models"]) != nil && problem(["--daten", pSB.path]) != nil)
let mem = TestRunIsolation.defaults(testRun: true)
mem.set(4, forKey: "colorId"); mem.set("oben-links", forKey: PositionSetting.key)
let mem2 = TestRunIsolation.defaults(testRun: true)
let density = JellyStrengthSetting(defaults: mem2, restricted: false)
check("F3-Dichte 0,79 bei leerer Einstellung, gespeicherte individuelle Dichte bleibt wirksam",
      JellyStrengthSetting.standard == 0.79 && density.value == JellyStrengthSetting.standard && density.set(0.55) && density.value == 0.55
      && JellyStrengthSetting(defaults: mem2, restricted: true).value == JellyStrengthSetting.standard)
let expectedShadow = BezelShadowConfig(strength: 0.75, softness: 0.46, depth: 1.25)
let shadowSetting = BezelShadowSetting(defaults: mem2, restricted: false)
check("Rahmenschatten bei leeren und gesperrten Einstellungen", shadowSetting.value == expectedShadow
      && shadowSetting.set(.legacyVariantB) && shadowSetting.value == .legacyVariantB
      && BezelShadowSetting(defaults: mem2, restricted: true).value == expectedShadow)
check("Testlauf-Defaults: rein im Speicher, je Instanz leer, echte Domain unberührt",
      mem is MemoryDefaults && mem.integer(forKey: "colorId") == 4 && mem2.object(forKey: "colorId") == nil
      && code("PasteService.swift").contains("testRun ? MemoryDefaults() : .standard"))
let appSrc = code("AppDelegate.swift"), mainSrc = code("main.swift")
check("App: alle Einstellungen über die Instanz-Defaults (kein UserDefaults.standard), Prüfung vor den Stores in main.swift",
      !appSrc.contains("UserDefaults.standard") && !appSrc.contains("defaults: .standard")
      && appSrc.contains("ModelStore(labSupportDir: support, devOverridePath: options.modelPath, defaults: defaults)")
      && (mainSrc.range(of: "options.isolationProblem()")?.lowerBound ?? mainSrc.endIndex) < (mainSrc.range(of: "AppDelegate(options: options)")?.lowerBound ?? mainSrc.startIndex)
      && (mainSrc.range(of: "options.isolationProblem()")?.lowerBound ?? mainSrc.endIndex) < (mainSrc.range(of: "WindowTest.seedSampleData")?.lowerBound ?? mainSrc.startIndex))

let lockedHost = FakeHost()
let locked = SettingsWindowController(host: lockedHost, models: modelsReady, dictionary: dict, locked: true, accessibilityTrusted: { false },
                                      microphoneStatus: { .notDetermined })
locked.prepareOffscreen(.general)
let switchesLocked = allViews(locked.windowForTest?.contentView).compactMap { $0 as? NSSwitch }
let changing: [SettingsAction] = [.figureSize(.small), .bezelShadow(.init(strength: 0)), .color(1), .position(.obenLinks), .display(nil), .hotkey(.fn), .shoutUppercase(false), .restoreClipboard(true), .previewSound, .mode(.holdOnly), .muteMedia(true), .sounds(false), .removeFillers(true), .microphone("uid", "Test"), .shortcutRecording(true),
                                  .launchAtLogin(true), .selectModel(.small), .downloadModel(.small), .cancelDownload, .deleteModel(.largeV3Turbo),
                                  .saveDictionary(prompt: "x", rules: []), .writeDiagnostics, .preview(.confused), .accessibilityGranted,
                                  .checkForUpdates, .installUpdate, .cancelUpdate, .skipUpdate, .revealUpdate, .autoCheckUpdates(false),
                                  .color(CustomBubbleColor.colorId), .customColor(CustomBubbleColor(hex: "#22C55E")!)]
let forwarded = changing.filter { locked.send($0) }
check("Testlauf-Sperre: keine verändernde Aktion erreicht die App (\(changing.count) geprüft)",
      forwarded.isEmpty && lockedHost.received.isEmpty && locked.blockedActions == changing.count)
check("Testlauf: Autostart-, Zwischenablage- und Update-Schalter gesperrt", switchesLocked.count == 7 && switchesLocked.allSatisfy { !$0.isEnabled })
lockedHost.snap.bezelShadow = .init(depth: 1.8)
locked.prepareOffscreen(.appearance)
let lockedViews = allViews(locked.windowForTest?.contentView)
let shadowSliders = lockedViews.compactMap { $0 as? NSSlider }.filter { ["Stärke", "Weichheit", "Tiefe"].contains($0.accessibilityLabel() ?? "") }
check("D2 Testlauf: Größe, drei Regler und Zurücksetzen auch bei abweichender Anzeige gesperrt",
      lockedViews.compactMap { $0 as? NSSegmentedControl }.first?.isEnabled == false
      && shadowSliders.count == 3 && shadowSliders.allSatisfy { !$0.isEnabled }
      && lockedViews.compactMap { $0 as? NSButton }.first { $0.title == "Zurücksetzen" }?.isEnabled == false)
locked.prepareOffscreen(.general)
check("Testlauf: reine Anzeige (Ordner zeigen) bleibt erlaubt", locked.send(.revealDataDir) && lockedHost.received == [.revealDataDir])
let dictBefore = try? Data(contentsOf: dict.fileURL)
locked.prepareOffscreen(.dictionary)
check("Testlauf: Wörterbuch-Datei unverändert", (try? Data(contentsOf: dict.fileURL)) == dictBefore)


// MARK: F. HistoryStore: Nur-Lesen-Modus (Fenster-/Grafiktest) lässt unlesbare history.json unberührt
print("— F. HistoryStore readOnly —")
do {
    let fm = FileManager.default
    let broken = Data("{ angefangen, kaputt".utf8)
    func asides(_ d: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { $0.hasPrefix("history.unlesbar-") } }
    let roDir = work.appendingPathComponent("history-readonly", isDirectory: true)
    try! fm.createDirectory(at: roDir, withIntermediateDirectories: true)
    try! broken.write(to: roDir.appendingPathComponent("history.json"))
    let ro = HistoryStore(supportDir: roDir, readOnly: true)
    check("readOnly: unlesbare history.json bleibt bitgleich an Ort und Stelle",
          (try? Data(contentsOf: roDir.appendingPathComponent("history.json"))) == broken)
    check("readOnly: keine history.unlesbar-*-Datei", asides(roDir).isEmpty)
    check("readOnly: loadProblem gesetzt, entries leer", ro.loadProblem != nil && ro.entries.isEmpty)
    ro.add(HistoryEntry(id: "x", timestamp: Date(), durationSeconds: 1, processingMs: 1, text: "t", wavFile: nil, status: .ok, note: nil))
    check("readOnly: add() schreibt nichts", (try? Data(contentsOf: roDir.appendingPathComponent("history.json"))) == broken && asides(roDir).isEmpty)
    _ = ro.newRecordingURL(id: "x")
    check("readOnly: kein recordings-Ordner angelegt", !fm.fileExists(atPath: ro.recordingsDir.path))

    let rwDir = work.appendingPathComponent("history-normal", isDirectory: true)
    try! fm.createDirectory(at: rwDir, withIntermediateDirectories: true)
    try! broken.write(to: rwDir.appendingPathComponent("history.json"))
    let rw = HistoryStore(supportDir: rwDir)
    check("Normalbetrieb: unlesbare Datei wird weiter beiseitegelegt (history.unlesbar-*)",
          asides(rwDir).count == 1 && !fm.fileExists(atPath: rwDir.appendingPathComponent("history.json").path) && rw.loadProblem != nil)
}

// MARK: G. Mehrsprachigkeit: App-Oberfläche (Paket B2)
print("— G. App-Sprache DE/EN —")
do {
    let de = L10n.table(.de), en = L10n.table(.en)
    check("de.lproj und en.lproj geladen (echte .strings-Dateien), je über 300 Schlüssel", de.count > 300 && en.count > 300, "\(de.count)/\(en.count)")
    check("Schlüssel-Parität: de.lproj und en.lproj haben exakt denselben Schlüsselbestand", Set(de.keys) == Set(en.keys),
          "nur DE: \(Set(de.keys).subtracting(en.keys).prefix(3)), nur EN: \(Set(en.keys).subtracting(de.keys).prefix(3))")
    let ipDe = L10n.load(L10n.tableURL(.de, file: "InfoPlist")), ipEn = L10n.load(L10n.tableURL(.en, file: "InfoPlist"))
    check("InfoPlist.strings DE/EN: Bildschirmaufnahme, Mikrofon und Copyright, gleiche Schlüssel",
          Set(ipDe.keys) == ["NSScreenCaptureUsageDescription", "NSMicrophoneUsageDescription", "NSHumanReadableCopyright"]
          && Set(ipEn.keys) == Set(ipDe.keys) && ipEn["NSMicrophoneUsageDescription"]?.contains("locally") == true
          && ipDe["NSScreenCaptureUsageDescription"]?.contains("hinter der Figur") == true
          && ipEn["NSScreenCaptureUsageDescription"]?.contains("behind the figure") == true)
    // Jeder Schlüssel im Code steht in beiden Tabellen (sonst erschiene in Englisch Deutsch)
    let srcDir = URL(fileURLWithPath: args[3])
    let re = try! NSRegularExpression(pattern: #"L10n\.(?:t|f)\("((?:[^"\\]|\\.)*)""#)
    var codeKeys = Set<String>()
    for f in (try? FileManager.default.contentsOfDirectory(atPath: srcDir.path)) ?? [] where f.hasSuffix(".swift") {
        let text = (try? String(contentsOf: srcDir.appendingPathComponent(f), encoding: .utf8)) ?? ""
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let raw = String(text[Range(m.range(at: 1), in: text)!])
            codeKeys.insert(raw.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\\\", with: "\\"))
        }
    }
    let missing = codeKeys.filter { de[$0] == nil || en[$0] == nil }
    check("Alle \(codeKeys.count) L10n-Schlüssel aus Sources/ stehen in DE und EN", codeKeys.count > 300 && missing.isEmpty, missing.prefix(3).joined(separator: " | "))
    func specs(_ s: String) -> [String] {
        let r = try! NSRegularExpression(pattern: "%(?:\\.\\d+)?[@dfs%]")
        return r.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range, in: s)!]) }
    }
    check("Formatangaben (%@, %d, %.1f …) in EN identisch zu DE", de.keys.allSatisfy { specs($0) == specs(en[$0] ?? "") })
    check("Deutsch: Tabelle = Entwicklungssprache (Wert = Schlüssel), ohne Gedankenstriche (— bzw. –)",
          de.allSatisfy { $0.key == $0.value } && !de.values.contains { $0.contains("—") || $0.contains(" – ") })
    check("Englisch wirklich übersetzt (mind. 85 % der Texte weichen vom Deutschen ab)",
          Double(en.filter { $0.key != $0.value }.count) / Double(max(1, en.count)) > 0.85)

    // Auto-Auswahl aus den Systemsprachen
    check("Auto: erste Systemsprache „de…“ -> Deutsch, sonst Englisch",
          AppLanguage.auto.resolved(preferredLanguages: ["de-DE", "en-US"]) == .de && AppLanguage.auto.resolved(preferredLanguages: ["de-CH"]) == .de
          && AppLanguage.auto.resolved(preferredLanguages: ["en-GB", "de-DE"]) == .en && AppLanguage.auto.resolved(preferredLanguages: ["fr-FR", "de"]) == .en
          && AppLanguage.auto.resolved(preferredLanguages: []) == .en)
    check("Feste Wahl Deutsch/English unabhängig von der Systemsprache",
          AppLanguage.de.resolved(preferredLanguages: ["en-US"]) == .de && AppLanguage.en.resolved(preferredLanguages: ["de-DE"]) == .en)
    let saved = L10n.preferredLanguages
    L10n.preferredLanguages = { ["en-US"] }; L10n.select(.auto)
    let autoEN = L10n.current == .en && AppMenus.statusMenu(AppMenus.StatusState(), actions: MenuActions()).items.contains { $0.title == "Start Dictation" }
    L10n.preferredLanguages = { ["de-AT"] }; L10n.select(.auto)
    let autoDE = L10n.current == .de
    L10n.preferredLanguages = saved
    check("Auto wirkt live: Systemsprache Englisch -> englisches Menü, Österreich-Deutsch -> Deutsch", autoEN && autoDE)

    // Gespeicherte App-Sprache
    let mdef = TestRunIsolation.defaults(testRun: true)
    let als = AppLanguageSetting(defaults: mdef, restricted: false)
    let a0 = als.stored
    als.set(.en)
    let a1 = als.stored
    mdef.set("klingonisch", forKey: AppLanguageSetting.key)
    let a2 = als.stored
    let alsR = AppLanguageSetting(defaults: mdef, restricted: true)
    check("App-Sprache: Standard Automatisch, Speichern unter „appLanguage“, unbekannt -> Automatisch, Grafiktest liest/schreibt nie",
          a0 == .auto && a1 == .en && a2 == .auto && alsR.stored == .auto && !alsR.set(.de) && mdef.string(forKey: "appLanguage") == "klingonisch")

    // Englische Menüs und Bezeichnungen
    L10n.select(.en)
    var stEN = AppMenus.StatusState(); stEN.hotkeyLine = "x"
    let menuEN = titles(AppMenus.statusMenu(stEN, actions: MenuActions()))
    check("EN: Menüleiste übersetzt (Start Dictation, History…, Settings…, Quit Superbubble)",
          menuEN.contains("Start Dictation") && menuEN.contains("History…") && menuEN.contains("Settings…") && menuEN.contains("Quit Superbubble"), menuEN.joined(separator: " / "))
    let mainEN = AppMenus.mainMenu(actions: MenuActions())
    check("EN: App-Hauptmenü „File“/„Edit“ mit „Copy“, Kürzel unverändert",
          mainEN.items.map(\.title).contains("File") && mainEN.items.map(\.title).contains("Edit")
          && mainEN.items.flatMap { $0.submenu?.items ?? [] }.contains { $0.title == "Copy" && $0.keyEquivalent == "c" })
    check("EN: Kontextmenü der Figur („No dictations yet“, „Open History…“)",
          titles(AppMenus.figureContextMenu(entries: [], restricted: false, actions: MenuActions())) == ["No dictations yet", "—", "Open History…", "Settings…"])
    check("EN: Position, Diktier-Taste, Autostart, Engine-Zustand, Farbnamen",
          OverlayPosition.untenRechts.label == "Bottom Right" && OverlayPosition.obenMitte.label == "Top Center"
          && HotkeyMonitor.Key.rightCommand.label == "Right ⌘" && LaunchAtLogin.Status.notRegistered.label == "Doesn’t open automatically"
          && WhisperService.State.ready.label == "ready" && SettingsWindowController.colorChoices.map(\.name) == ["Lava", "Cobalt", "Sun Yellow", "Mint", "Slime Green", "Raspberry", "Custom"])
    L10n.select(.de)
    check("DE: Farbnamen und Position zurück auf Deutsch",
          SettingsWindowController.colorChoices.map(\.name) == ["Lava", "Kobalt", "Sonnengelb", "Mint", "SlimeGrün", "Himbeere", "Eigene Farbe"] && OverlayPosition.untenRechts.label == "Unten rechts")

    // Live-Umschaltung des offenen Einstellungsfensters mit ungespeichertem Wörterbuch-Entwurf
    let lHost = FakeHost()
    let lWin = SettingsWindowController(host: lHost, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { true },
                                        microphoneStatus: { .authorized }, previewEngineFactory: { nil })
    lHost.onPerform = { a in
        if case .appLanguage(let l) = a { L10n.select(l); lWin.relocalize() }   // wie AppDelegate.applyAppLanguage
        return nil
    }
    lWin.prepareOffscreen(.dictionary)
    let savedPrompt = dict.prompt
    lWin.testOnlyEditPrompt("Entwurf DE/EN: Kubernetes, Metal")
    lWin.testOnlyAddRule()
    lWin.testOnlyEditRule(lWin.dictionaryRuleCountForTest - 1, original: "kubernetis", with: "Kubernetes\nCluster")
    let rulesBefore = lWin.dictionaryRulesForTest.map { "\($0.0)->\($0.1)" }
    lWin.send(.appLanguage(.en))
    let textsEN = allViews(lWin.windowForTest?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
    let phEN = allViews(lWin.windowForTest?.contentView).compactMap { ($0 as? NSTextField)?.placeholderString }
    check("Live auf Englisch: Fenstertitel, Seitenleiste, Bereichstitel, Knöpfe sofort englisch, ohne Neustart",
          lWin.windowForTest?.title == "Superbubble · Settings" && textsEN.contains("General") && textsEN.contains("Figure & Appearance")
          && textsEN.contains("Dictionary") && textsEN.contains("Your Own Terms") && !textsEN.contains("Wörterbuch")
          && lWin.relocalizations == 1 && lWin.currentSection == .dictionary)
    check("Live auf Englisch: ungespeicherter Wörterbuch-Entwurf (Text + Regeln) bleibt vollständig erhalten, weiter ungespeichert",
          lWin.dictionaryPromptForTest == "Entwurf DE/EN: Kubernetes, Metal" && lWin.dictionaryDirty
          && lWin.dictionaryRulesForTest.map { "\($0.0)->\($0.1)" } == rulesBefore && dict.prompt == savedPrompt
          && phEN.contains("Recognized") && phEN.contains("Replace with"))
    for sec in SettingsWindowController.Section.allCases { lWin.prepareOffscreen(sec) }
    let allEN = allViews(lWin.windowForTest?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
    lWin.send(.appLanguage(.de))
    lWin.prepareOffscreen(.general)
    let textsDE = allViews(lWin.windowForTest?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
    check("Zurück auf Deutsch: Titel/Seitenleiste deutsch, „Sprache“-Karte da; Entwurf weiter erhalten",
          lWin.windowForTest?.title == "Superbubble · Einstellungen" && textsDE.contains("Allgemein") && textsDE.contains("App-Sprache")
          && textsDE.contains("Diktier-Sprache") && lWin.dictionaryPromptForTest == "Entwurf DE/EN: Kubernetes, Metal" && lWin.dictionaryDirty
          && lWin.dictionaryRulesForTest.map { "\($0.0)->\($0.1)" } == rulesBefore && !allEN.isEmpty)
    let popTitles = allViews(lWin.windowForTest?.contentView).compactMap { $0 as? NSPopUpButton }.map { $0.itemTitles }
    check("Karte „Sprache“: App-Sprache (Automatisch, Deutsch, English) und Diktier-Sprache (Auto, DE, EN, Trennlinie, 9 weitere)",
          popTitles.contains(["Automatisch (Systemsprache)", "Deutsch", "English"])
          && popTitles.contains { $0.count == 13 && Array($0.prefix(3)) == ["Automatisch erkennen", "Deutsch", "Englisch"] && $0.contains("Japanisch") })

    // History-Fenster
    let hDir = work.appendingPathComponent("history-l10n", isDirectory: true)
    try? FileManager.default.createDirectory(at: hDir, withIntermediateDirectories: true)
    let hStore = HistoryStore(supportDir: hDir, readOnly: true)
    let hWin = HistoryWindowController(history: hStore, pasteboard: TestRunIsolation.pasteboard(testRun: true), onRetry: { _ in })
    hWin.prepareOffscreenForTest()
    let hDE = allViews(hWin.windowForTest?.contentView).compactMap { ($0 as? NSButton)?.title } + allViews(hWin.windowForTest?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
    L10n.select(.en); hWin.relocalize()
    let hEN = allViews(hWin.windowForTest?.contentView).compactMap { ($0 as? NSButton)?.title } + allViews(hWin.windowForTest?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
    L10n.select(.de); hWin.relocalize()
    check("History-Fenster live: „Alle löschen …“/„Noch keine Diktate“ <-> „Delete All…“/„No dictations yet“",
          hDE.contains("Alle löschen …") && hDE.contains("Noch keine Diktate") && hEN.contains("Delete All…") && hEN.contains("No dictations yet"))
    let dfDE = HistoryWindowController.makeDateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000))
    L10n.select(.en)
    let dfEN = HistoryWindowController.makeDateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000))
    L10n.select(.de)
    check("Datumsformat folgt der Sprache", dfDE.contains("15.01.2027") && dfEN.contains("Jan 15, 2027"), "\(dfDE) | \(dfEN)")
    let appSrcL = code("AppDelegate.swift")
    check("App: Sprachwechsel baut Menüleiste, Hauptmenü, Einstellungen und History neu (Kontextmenü entsteht je Öffnen)",
          appSrcL.contains("NSApp.mainMenu = AppMenus.mainMenu(actions: menuActions)") && appSrcL.contains("settingsWindow.relocalize()")
          && appSrcL.contains("historyWindow.relocalize()") && appSrcL.contains("L10n.select(appLanguageSetting.stored)")
          && appSrcL.contains("AppLanguageSetting(defaults: settingsDefaults, restricted: launchOptions.grafikTest)"))
}

// MARK: H. Diktier-Sprache (Whisper)
print("— H. Diktier-Sprache —")
do {
    check("Standard an einer Stelle: DictationLanguage.standard == .auto", DictationLanguage.standard == .auto)
    check("12 Sprachen: auto, de, en | fr, es, it, nl, pl, pt, tr, uk, ja",
          DictationLanguage.primary.map(\.rawValue) == ["auto", "de", "en"]
          && DictationLanguage.more.map(\.rawValue) == ["fr", "es", "it", "nl", "pl", "pt", "tr", "uk", "ja"]
          && Set(DictationLanguage.allCases) == Set(DictationLanguage.primary + DictationLanguage.more))
    let mdef = TestRunIsolation.defaults(testRun: true)
    let dls = DictationLanguageSetting(defaults: mdef, restricted: false, preferredLanguages: { ["fr-CA", "de-DE"] })
    let d0 = dls.stored
    dls.set(.de)
    let d1 = dls.stored, raw1 = mdef.string(forKey: "dictationLanguage")
    mdef.set("xx", forKey: "dictationLanguage")
    let d2 = dls.stored
    mdef.set(" EN ", forKey: "dictationLanguage")
    let d3 = dls.stored
    let dlsR = DictationLanguageSetting(defaults: mdef, restricted: true, preferredLanguages: { ["ja-JP"] })
    check("Diktier-Sprache: ungesetzt -> Systemsprache (fr-CA -> fr), Speichern unter „dictationLanguage“, unbekannt -> Systemsprache, Grafiktest liest/schreibt nie (immer Automatisch)",
          d0 == .fr && d1 == .de && raw1 == "de" && d2 == .fr && d3 == .en && dlsR.stored == .standard && !dlsR.set(.ja))
    // Weg C: Werkseinstellung = Systemsprache, ausdrückliche Wahl (auch „Automatisch“) bleibt
    let wegC = TestRunIsolation.defaults(testRun: true)
    let deSys = DictationLanguageSetting(defaults: wegC, restricted: false, preferredLanguages: { ["de-DE", "en-US"] })
    let unsetDE = deSys.stored
    deSys.set(.auto)
    let explicitAuto = deSys.stored, rawAuto = wegC.string(forKey: "dictationLanguage")
    deSys.set(.en)
    let explicitEN = deSys.stored
    let koSys = DictationLanguageSetting(defaults: TestRunIsolation.defaults(testRun: true), restricted: false, preferredLanguages: { ["ko-KR"] })
    check("Weg C Einstellung: ungesetzt -> Systemsprache (de), ausdrücklich „Automatisch“ -> auto, ausdrücklich Englisch -> en, nicht unterstützt (ko) -> auto",
          unsetDE == .de && explicitAuto == .auto && rawAuto == "auto" && explicitEN == .en && koSys.stored == .auto,
          "\(unsetDE) \(explicitAuto) \(explicitEN) \(koSys.stored)")
    let sysCases: [([String], DictationLanguage)] = [(["de-DE"], .de), (["en-US"], .en), (["fr-CA"], .fr), (["ja-JP"], .ja), (["pt-BR"], .pt),
        (["uk-UA"], .uk), (["es_ES"], .es), (["it"], .it), (["nl-NL"], .nl), (["pl-PL"], .pl), (["tr-TR"], .tr), (["DE-AT"], .de),
        (["ko-KR", "de-DE"], .auto), (["zh-Hans-CN"], .auto), ([], .auto), ([""], .auto), (["auto"], .auto)]
    let sysBad = sysCases.filter { DictationLanguage.systemDefault(preferredLanguages: $0.0) != $0.1 }
    check("systemDefault: erste Systemsprache -> Basis-Code (de-DE, en-US, fr-CA, ja-JP, pt-BR, uk-UA, es_ES …); nicht unterstützt/leer -> auto",
          sysBad.isEmpty, sysBad.map { "\($0.0)" }.joined(separator: " "))
    let de = ["de-DE"]
    func eff(_ s: DictationLanguage, _ t: Double, _ p: [String] = ["de-DE"]) -> DictationLanguage {
        DictationLanguage.effectiveForInference(selected: s, audioSeconds: t, preferredLanguages: p)
    }
    check("effectiveForInference: Automatisch + 0,8 s / 1,99 s -> Systemsprache (de); 2,0 s / 5,0 s -> auto; NaN/unendlich/negativ -> auto",
          DictationLanguage.shortAutoFallbackMaxSeconds == 2.0 && eff(.auto, 0.8) == .de && eff(.auto, 1.99) == .de && eff(.auto, 0) == .de
          && eff(.auto, 2.0) == .auto && eff(.auto, 5.0) == .auto && eff(.auto, .nan) == .auto && eff(.auto, .infinity) == .auto && eff(.auto, -0.5) == .auto
          && DictationLanguage.effectiveForInference(selected: .auto, audioSeconds: 0.8, preferredLanguages: de) == .de)
    check("effectiveForInference: feste Sprache bleibt (Englisch bei 0,8 s -> en), nicht unterstützte Systemsprache (ko-KR) bei 0,8 s -> auto",
          eff(.en, 0.8) == .en && eff(.ja, 0.3, ["de-DE"]) == .ja && eff(.auto, 0.8, ["ko-KR"]) == .auto && eff(.auto, 0.8, []) == .auto)
    var argsOK = true, fieldsOK = true, contextOK = true
    for l in DictationLanguage.allCases {
        let a = WhisperService.serverArguments(model: "m.bin", threads: 6, port: 18999, vadModel: "v.bin", language: l)
        if let i = a.firstIndex(of: "-l"), a.indices.contains(i + 1), a[i + 1] == l.rawValue, a.contains("--vad"), a.contains("-sns"), !a.contains("-nt") {} else { argsOK = false }
        for shout in [false, true] {
            let f = WhisperService.inferenceFields(language: l, wantsShout: shout, prompt: nil)
            if f.first(where: { $0.name == "language" })?.value != l.rawValue || f.first(where: { $0.name == "response_format" })?.value != (shout ? "verbose_json" : "json") { fieldsOK = false }
            // verbose_json bricht sonst Segmente mitten im Wort um (gemessen); json bleibt exakt wie bisher
            if f.contains(where: { $0.name == "split_on_word" && $0.value == "true" }) != shout { fieldsOK = false }
            // Fenster-Kontext: window_context=false immer; max_context=0 genau ohne Wörterbuch-Hinweis oder im Zweitlauf
            for (prompt, retry) in [(nil, false), ("Kubernetes", false), (nil, true), ("Kubernetes", true)] as [(String?, Bool)] {
                let c = WhisperService.inferenceFields(language: l, wantsShout: shout, prompt: prompt, disableContext: retry)
                if c.filter({ $0.name == "window_context" }).map(\.value) != ["false"] { contextOK = false }
                if c.filter({ $0.name == "max_context" }).map(\.value) != (prompt == nil || retry ? ["0"] : []) { contextOK = false }
                if WhisperService.isContextFree(c) != (prompt == nil || retry) { contextOK = false }
            }
        }
    }
    check("whisper-server-Start: „-l <code|auto>“, VAD und -sns bleiben, kein -nt (alle 12 Sprachen)", argsOK)
    check("Jede /inference-Anfrage trägt das Feld „language“ (gemessen: gilt je Anfrage, kein Neustart nötig); split_on_word nur mit verbose_json", fieldsOK)
    let pf = WhisperService.inferenceFields(language: .de, wantsShout: false, prompt: "  Kubernetes  ")
    let pe = WhisperService.inferenceFields(language: .de, wantsShout: false, prompt: "   ")
    check("Wörterbuch-Hinweis „prompt“ nur wenn nicht leer (getrimmt)", pf.contains { $0.name == "prompt" && $0.value == "Kubernetes" } && !pe.contains { $0.name == "prompt" })
    check("Fenster-Kontext: jede Anfrage trägt window_context=false; max_context=0 genau ohne Wörterbuch-Hinweis oder im Zweitlauf (alle 12 Sprachen, json und verbose_json)", contextOK)
    let pr = WhisperService.inferenceFields(language: .de, wantsShout: false, prompt: "  Kubernetes  ", disableContext: true)
    check("Feldreihenfolge fest: mit Hinweis …prompt, window_context; ohne Hinweis …window_context, max_context; Zweitlauf …prompt, window_context, max_context",
          pf.map(\.name) == ["temperature", "response_format", "language", "prompt", "window_context"]
          && pe.map(\.name) == ["temperature", "response_format", "language", "window_context", "max_context"]
          && pr.map(\.name) == ["temperature", "response_format", "language", "prompt", "window_context", "max_context"]
          && pr.contains { $0.name == "prompt" && $0.value == "Kubernetes" },
          pr.map { "\($0.name)=\($0.value)" }.joined(separator: " "))
    let svc = WhisperService(modelPathProvider: { nil }, engineOverride: "/nicht/da", port: 18999)
    check("WhisperService: Sprachquelle Standard = Automatisch", svc.languageProvider() == .auto)
    svc.languageProvider = { .ja }
    check("WhisperService: Sprachquelle austauschbar (App: gespeicherte Einstellung)", svc.languageProvider() == .ja)
    let ws = code("WhisperService.swift"), ad = code("AppDelegate.swift")
    check("Code: Sprache je Auftrag genau einmal (effectiveLanguage -> requestFields -> inferenceFields) und im Ergebnis zurück, Start serverArguments(… languageProvider()), App setzt die Quelle",
          ws.contains("let language = self.effectiveLanguage(audioSeconds: audioSeconds)")
          && ws.contains("let fields = requestFields(language: language, wantsShout: wantsShout, disableContext: firstPass != nil)")
          && ws.contains("Transcription(text: composed.text, language: language, afterLoop: firstPass != nil)") && ws.contains("let plain = ShoutText.plainText(text)")
          && ws.contains("Transcription(text: plain, language: language, afterLoop: firstPass != nil)")
          && ws.contains("let chosen = languageProvider()") && ws.contains("DictationLanguage.effectiveForInference(selected: chosen, audioSeconds: audioSeconds,")
          && ws.contains("preferredLanguages: preferredLanguagesProvider())")
          && ws.contains("WhisperService.inferenceFields(language: language, wantsShout: wantsShout") && ws.contains("language: languageProvider())")
          && ad.contains("whisper.languageProvider = { [weak self] in self?.dictationLanguageSetting.stored ?? .standard }")
          && ad.contains("DictationLanguageSetting(defaults: settingsDefaults, restricted: launchOptions.grafikTest,")
          && ad.contains("preferredLanguages: launchOptions.windowTest ? { [] } : { Locale.preferredLanguages })"))
    check("Code: Schleifen-Wächter in der App gesetzt (TranscriptGuard.verdict, nur der Kurzbefund), Zweitlauf am selben Auftrag, Schleifen-Text wird nie abgeschlossen",
          ad.contains("whisper.loopGuard = { TranscriptGuard.verdict(text: $0, units: $1, contextFree: $2, firstPass: $3, cohere: $4)?.summary }")
          && ws.contains("let units = WhisperService.guardUnits(json: json)")
          && ws.contains("guard let finding = self.loopGuard?(reply.plain, reply.units, contextFree, firstPass, cohere) else {")
          && ws.contains("finish(.failure(.repetitionLoopDetected))")
          && ws.contains("language: language, firstPass: reply.plain, finish: finish)")
          && ws.contains("guard let self = self, self.activeJob == job else { return }")
          && ws.components(separatedBy: "trace?.expect(filename)").count == 2 && ws.components(separatedBy: "currentTask = task").count == 2)
    let dc = code("DictationController.swift")
    check("Füllwörter: genau die an Whisper gesendete Sprache dieses Auftrags (kein erneutes Lesen der Einstellung), nur wenn eingeschaltet",
          dc.contains("whisper.transcribeWithLanguage(wavURL: wavURL, audioSeconds: duration, shoutIntervals: shout)")
          && dc.contains("let usedLanguage = transcription.language")
          && dc.contains("TextCleanup.apply(Self.stripOuterGuillemets(rawText), language: usedLanguage)")
          && !dc.contains("effectiveForInference") && !dc.contains("cleanupLanguage")
          && ad.contains("dictation.fillerCleanupEnabled = { [weak self] in self?.settingsDefaults.bool(forKey: \"removeFillerWords\") == true }"))
    let svcP = WhisperService(modelPathProvider: { nil }, engineOverride: "/nicht/da", port: 18999)
    check("WhisperService: Systemsprachen-Quelle Standard = Locale.preferredLanguages, austauschbar",
          svcP.preferredLanguagesProvider() == Locale.preferredLanguages && { svcP.preferredLanguagesProvider = { ["ja-JP"] }; return svcP.preferredLanguagesProvider() == ["ja-JP"] }())
}

// MARK: I. Live-3D-Vorschau: Zero-Idle, 7 Metal-Farbporträts (6 feste + eigene Farbe), 8 Positionen
print("— I. Metal-Vorschau —")
let shaderSource = (try? String(contentsOfFile: args[1], encoding: .utf8)) ?? ""
if let engine = FigurePreviewEngine.make(shaderSource: shaderSource) {
    // Farbporträts (die eigene Farbe erst nach dem Übersetzen ihrer Shader, sonst gibt es bewusst noch kein Porträt)
    let notYet = engine.portrait(colorId: CustomBubbleColor.colorId) == nil
    check("Porträt der eigenen Farbe vor dem Übersetzen: nil (Ersatz-Kugel), kein Rückfall-Bild im Cache", notYet && engine.portraitRenders == 0)
    engine.renderer.waitForOwnColor()
    let ids = SettingsWindowController.colorChoices.map(\.id)
    var means: [(Double, Double, Double)] = []
    var portraitsOK = true, faceOK = true
    for id in ids {
        guard let img = engine.portrait(colorId: id), img.width == FigurePreviewEngine.portraitPixels, img.height == FigurePreviewEngine.portraitPixels else { portraitsOK = false; continue }
        let n = img.width * img.height
        var px = [UInt8](repeating: 0, count: n * 4)
        let ctx = CGContext(data: &px, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        var cover = 0, dark = 0, r = 0.0, g = 0.0, b = 0.0
        for i in 0..<n {
            let a = Double(px[i * 4 + 3]) / 255
            guard a > 0.9 else { continue }
            cover += 1
            let R = Double(px[i * 4]) / 255 / a, G = Double(px[i * 4 + 1]) / 255 / a, B = Double(px[i * 4 + 2]) / 255 / a
            if 0.2126 * R + 0.7152 * G + 0.0722 * B < 0.12 { dark += 1 } else { r += R; g += G; b += B }
        }
        let lit = Double(max(1, cover - dark))
        means.append((r / lit, g / lit, b / lit))
        if Double(cover) / Double(n) < 0.30 { portraitsOK = false }
        if dark < 12 { faceOK = false }   // schwarze Augen/Mund
        let out = work.appendingPathComponent("portraet-\(id).png")
        if let d = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d) }
    }
    check("7 Metal-Farbporträts (6 feste + eigene Farbe Violett): je 112×112 px (56 pt @2x), nicht leer (≥ 30 % deckend)", portraitsOK && means.count == 7)
    check("Porträts zeigen das schwarze Gesicht (dunkle, deckende Pixel)", faceOK)
    var minDist = 9.0
    for i in 0..<means.count { for j in (i + 1)..<means.count {
        let d = sqrt(pow(means[i].0 - means[j].0, 2) + pow(means[i].1 - means[j].1, 2) + pow(means[i].2 - means[j].2, 2))
        minDist = min(minDist, d)
    } }
    check("Porträts farblich klar unterschiedlich (kleinster Farbabstand ≥ 0,12)", minDist >= 0.12, String(format: "%.3f", minDist))
    let again = engine.portraitRenders
    _ = engine.portrait(colorId: 3)
    check("Porträts je Farbe gecacht (kein zweites Rendern) und ohne gehaltene Render-Ziele",
          engine.portraitRenders == again && again == 7 && !engine.renderer.hasTargets && engine.renderer.stats.offscreenFrames == 7)

    // Zero-Idle: Bereich, Schließen
    let pHost = FakeHost()
    pHost.snap.position = .obenLinks; pHost.snap.colorId = 1
    let pWin = SettingsWindowController(host: pHost, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { true },
                                        microphoneStatus: { .authorized }, previewEngineFactory: { engine })
    pWin.previewRequiresVisibleWindow = false   // Fenster wird in der Prüfung nie gezeigt
    pWin.prepareOffscreen(.appearance)
    let pc = pWin.previewController
    pc?.testOnlyDrawFrame()
    let liveOK = pWin.previewActive && !pWin.previewPaused && pWin.previewHasTargets && pc?.position == .obenLinks && pc?.colorId == 1
    check("„Figur & Aussehen“: Live-Figur läuft (MTKView an, Render-Ziele beim Zeichnen), Position/Farbe aus dem Zustand", liveOK,
          "aktiv \(pWin.previewActive) pausiert \(pWin.previewPaused) Ziele \(pWin.previewHasTargets)")
    pc?.play(.schreien)
    let timersPlaying = pc?.pendingTimers ?? 0
    pWin.select(.model)
    check("Anderer Bereich: sofort isPaused, Timer gestoppt, releaseTransientResources (keine Render-Ziele)",
          timersPlaying == 1 && !pWin.previewActive && pWin.previewPaused && !pWin.previewHasTargets && pc?.pendingTimers == 0)
    let framesBefore = engine.renderer.stats.renderedFrames, cbBefore = engine.renderer.stats.commandBuffersCommitted
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    check("Pausiert: 0 Display-Link-Frames (höchstens 1 eingereihter Nachzügler < 34 ms, der nichts zeichnet), 0 Render-Ziele",
          pc?.drawCallbacksWhileInactive == 0 && (pc?.inFlightCallbacksAtDeactivate ?? 9) <= 1 && engine.renderer.stats.renderedFrames == framesBefore
          && engine.renderer.stats.commandBuffersCommitted == cbBefore && !pWin.previewHasTargets,
          "inaktiv \(pc?.drawCallbacksWhileInactive ?? -1), Nachzügler \(pc?.inFlightCallbacksAtDeactivate ?? -1)")
    pWin.select(.appearance)
    pc?.testOnlyDrawFrame()
    let back = pWin.previewActive && pWin.previewHasTargets
    pc?.play(.aha)
    pWin.windowWillClose(Notification(name: NSWindow.willCloseNotification))
    check("Zurück auf „Figur & Aussehen“ läuft wieder; Schließen: sofort pausiert, 0 Timer, 0 Render-Ziele",
          back && !pWin.previewActive && pWin.previewPaused && !pWin.previewHasTargets && pc?.pendingTimers == 0 && (pc?.deactivations ?? 0) >= 2)
    pWin.previewRequiresVisibleWindow = true
    pWin.select(.appearance)
    check("Nicht sichtbares Fenster (geschlossen/minimiert/verdeckt): Vorschau startet gar nicht", !pWin.previewActive && pWin.previewPaused && !pWin.previewHasTargets)
    // Klick auf Punkt / Farbe erreicht die App; Ausdruck spielt nur lokal (keine App-Aktion)
    pWin.previewRequiresVisibleWindow = false
    pWin.select(.appearance)
    let received0 = pHost.received.count
    pc?.play(.hae)
    check("Ausdrucks-Knöpfe spielen nur in der Vorschau (keine Aktion an die App, echtes Overlay unberührt)", pHost.received.count == received0)
    pWin.select(.general)
    let fpSrc = code("FigurePreview.swift"), swSrc = code("SettingsWindowController.swift")
    check("Vorschau ist vom Desktop-Overlay getrennt (eigener Renderer, eigene BubbleSim, kein OverlayController-Objekt)",
          fpSrc.contains("try? BubbleRenderer(device: device, shaderSource: source)") && !fpSrc.contains("overlay?.") && !swSrc.contains("overlay?.")
          && !code("AppDelegate.swift").contains("previewEngineFactory: { overlay"))
    check("Diagnose meldet Vorschau-Zustand (settingsPreviewActive/-Paused/-HasTargets)",
          code("AppDelegate.swift").contains("\"settingsPreviewHasTargets\": settingsWindow.previewHasTargets"))

    // 8 Positionen: Figur sitzt an der richtigen Ecke/Kante, oben Mitte unter der Notch
    NSApp.appearance = NSAppearance(named: .aqua)
    var tiles: [NSBitmapImageRep] = []
    var placeOK = true, notchOK = false
    let stagePreview = FigurePreviewController(engine: engine, colorId: 3, position: .untenRechts)
    let stage = DisplayStageView(preview: stagePreview)
    for p in OverlayPosition.allCases {
        stage.selected = p
        if p == .obenMitte { notchOK = stagePreview.sim.notchHalfWidthWorld > 0 && abs(stage.panelRect(p).maxY - stage.notchRect.minY) < 0.01 }
        guard let img = stagePreview.snapshotFrame(scale: 1) else { placeOK = false; continue }
        // Schwerpunkt der deckenden Pixel relativ zur Panelmitte muss zur Kante zeigen
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sx = 0.0, sy = 0.0, cnt = 0.0
        for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] > 200 { sx += Double(x); sy += Double(y); cnt += 1 } }
        let cx = sx / max(1, cnt) / Double(w) - 0.5, cy = 0.5 - sy / max(1, cnt) / Double(h)   // Speicherzeile 0 = oben -> cy nach oben
        let okX = p.edgeX == 0 ? abs(cx) < 0.08 : (Double(p.edgeX) * cx > 0.05)
        let okY = p.edgeY == 0 ? abs(cy) < 0.12 : (Double(p.edgeY) * cy > 0.05)
        if cnt < 500 || !okX || !okY { placeOK = false; print("   Position \(p.rawValue): Schwerpunkt \(String(format: "%.2f/%.2f", cx, cy)), \(Int(cnt)) px") }
        stage.snapshotImage = stagePreview.snapshotFrame(scale: stage.scale * 2)
        stage.layoutSubtreeIfNeeded()
        if let rep = stage.bitmapImageRepForCachingDisplay(in: stage.bounds) {
            stage.cacheDisplay(in: stage.bounds, to: rep)
            tiles.append(rep)
        }
    }
    check("8 Positionen: echte 3D-Figur je Position sichtbar und an der richtigen Ecke/Kante", placeOK)
    check("Oben Mitte: hängt bündig unter der Notch (notchWidthPoints gesetzt, Panel-Oberkante = Notch-Unterkante)", notchOK)
    check("Positionspunkte: Klick trifft jede der 8 Positionen (auch wenn die Figur dort sitzt)",
          OverlayPosition.allCases.allSatisfy { stage.position(at: stage.dotCenter($0)) == $0 && stage.position(at: NSPoint(x: stage.dotCenter($0).x + 6, y: stage.dotCenter($0).y - 6)) == $0 })
    // Beleg: alle 8 Positionen im Display
    if tiles.count == 8, let first = tiles.first {
        let tw = first.pixelsWide, th = first.pixelsHigh
        if let sheet = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: tw * 4, pixelsHigh: th * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
           let gc = NSGraphicsContext(bitmapImageRep: sheet) {
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = gc
            NSColor.windowBackgroundColor.setFill(); NSRect(x: 0, y: 0, width: tw * 4, height: th * 2).fill()
            for (i, t) in tiles.enumerated() { t.draw(in: NSRect(x: (i % 4) * tw, y: (1 - i / 4) * th, width: tw, height: th)) }
            NSGraphicsContext.restoreGraphicsState()
            let url = work.appendingPathComponent("vorschau-8-positionen.png")
            try? sheet.representation(using: .png, properties: [:])?.write(to: url)
            print("   Beleg: \(url.path)")
        }
    }
} else {
    check("Metal-Gerät für die Vorschau-Prüfung vorhanden", false, "MTLCreateSystemDefaultDevice() oder Shader nicht verfügbar")
}
check("Ohne Metal: sauberer Rückfall ohne Absturz (Fabrik liefert nil -> Farbfelder als Gel-Kugeln, Display ohne Figur)", {
    let h = FakeHost()
    let w = SettingsWindowController(host: h, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { true },
                                     microphoneStatus: { .authorized }, previewEngineFactory: { nil })
    w.previewRequiresVisibleWindow = false
    w.prepareOffscreen(.appearance)
    let sw = allViews(w.windowForTest?.contentView).compactMap { $0 as? ColorSwatchView }
    return w.previewController == nil && !w.previewActive && sw.count == 7 && sw.allSatisfy { $0.portrait == nil }
}())

// MARK: J. Nachbesserung Paket B2 (Review-Funde 1–3)
print("— J. Meldungen in der aktiven Sprache, Thread-Sicherheit, Rand-Demo —")
do {
    // Fund 1: gespeicherte eigene Meldungen folgen der aktiven Sprache, Fremdes bleibt
    let foreign = "The operation couldn’t be completed. (NSPOSIXErrorDomain error 13 - Permission denied)"
    L10n.select(.en)
    let en1 = L10n.display("Die Sprach-Engine fehlt in dieser App")
    let en2 = L10n.display("Aufnahme abgebrochen: Kein Mikrofon-Eingang verfügbar")
    let en3 = L10n.display("Eingefügt in Notizen · 6,4 s Aufnahme, 820 ms Transkription")
    let en4 = L10n.display("Die Sprach-Engine hat sich beendet (Status 9). Die Aufnahme liegt in der History und kann erneut transkribiert werden.")
    let en5 = L10n.display("Laden von Whisper Large v3 fehlgeschlagen: Download fehlgeschlagen: \(foreign). Whisper Large v3 Turbo bleibt aktiv.")
    let enF = L10n.display(foreign)
    L10n.select(.de)
    let de1 = L10n.display(en1), de3 = L10n.display(en3), de4 = L10n.display(en4)
    check("Eigene Meldung DE -> EN (einfach, mit Parameter, verschachtelt, Zahlen im Format der Sprache)",
          en1 == "The speech engine is missing from this app" && en2 == "Recording stopped: No microphone input available"
          && en3 == "Inserted into Notizen · 6.4 s recording, 820 ms transcription"
          && en4 == "The speech engine quit (status 9). The recording is in History and can be transcribed again.", en3 + " | " + en4)
    check("… und EN -> DE zurück, identisch zum Original", de1 == "Die Sprach-Engine fehlt in dieser App"
          && de3 == "Eingefügt in Notizen · 6,4 s Aufnahme, 820 ms Transkription"
          && de4 == "Die Sprach-Engine hat sich beendet (Status 9). Die Aufnahme liegt in der History und kann erneut transkribiert werden.")
    check("Fremde Fehlertexte (macOS) bleiben Zeichen für Zeichen erhalten, auch eingebettet",
          enF == foreign && en5 == "Download of Whisper Large v3 failed: Download failed: \(foreign). Whisper Large v3 Turbo stays active.", en5)

    // History-Fenster mit bestehenden Einträgen: DE -> EN -> DE
    let hDir = work.appendingPathComponent("history-meldungen", isDirectory: true)
    try? FileManager.default.removeItem(at: hDir)
    try! FileManager.default.createDirectory(at: hDir, withIntermediateDirectories: true)
    let hs = HistoryStore(supportDir: hDir)
    func he(_ id: String, _ text: String, ok: Bool, note: String?) -> HistoryEntry {
        HistoryEntry(id: id, timestamp: Date(timeIntervalSince1970: 1_800_000_000), durationSeconds: 2, processingMs: 300, text: text,
                     wavFile: nil, status: ok ? .ok : .failed, note: note)
    }
    hs.add(he("a", "", ok: false, note: "Die Sprach-Engine fehlt in dieser App"))                 // alter DE-Eintrag
    hs.add(he("b", "", ok: false, note: "The speech engine quit (status 9)"))                     // in EN entstanden
    hs.add(he("c", "", ok: false, note: foreign))                                                // Fremdfehler
    hs.add(he("d", "Aufnahme abgebrochen", ok: true, note: nil))                                  // Diktat, das zufällig wie eine Meldung lautet
    let hw = HistoryWindowController(history: hs, pasteboard: TestRunIsolation.pasteboard(testRun: true), onRetry: { _ in })
    hw.prepareOffscreenForTest()
    check("History-Fenster folgt beim Öffnen dem aktiven Space", hw.windowForTest?.collectionBehavior.contains(.moveToActiveSpace) == true)
    func htexts() -> [String] { allViews(hw.windowForTest?.contentView).compactMap { ($0 as? NSTextField)?.stringValue } }
    let hDE = htexts()
    L10n.select(.en); hw.relocalize()
    let hEN = htexts()
    L10n.select(.de); hw.relocalize()
    let hDE2 = htexts()
    check("History DE: eigene Fehler deutsch (auch der in EN entstandene), Fremdfehler und Diktat unverändert",
          hDE.contains("⚠️ Nicht transkribiert: Die Sprach-Engine fehlt in dieser App") && hDE.contains("⚠️ Nicht transkribiert: Die Sprach-Engine hat sich beendet (Status 9)")
          && hDE.contains("⚠️ Nicht transkribiert: \(foreign)") && hDE.contains("Aufnahme abgebrochen"))
    check("History live EN: „Not transcribed: The speech engine is missing from this app“, Fremdfehler und Diktat unverändert",
          hEN.contains("⚠️ Not transcribed: The speech engine is missing from this app") && hEN.contains("⚠️ Not transcribed: The speech engine quit (status 9)")
          && hEN.contains("⚠️ Not transcribed: \(foreign)") && hEN.contains("Aufnahme abgebrochen") && !hEN.contains { $0.contains("Nicht transkribiert") })
    check("History zurück auf DE: identisch zum Ausgangszustand", hDE2 == hDE)
    check("Gespeicherte Daten unverändert (nur die Anzeige übersetzt)",
          Set(hs.entries.compactMap(\.note)) == ["Die Sprach-Engine fehlt in dieser App", "The speech engine quit (status 9)", foreign]
          && hs.entries.contains { $0.text == "Aufnahme abgebrochen" && $0.status == .ok })
    let wtSrc = code("WindowTest.swift")
    check("Fenstertest-Beispiel nutzt eine echte App-Meldung (EN-Bild komplett englisch)", wtSrc.contains("note: \"Die Sprach-Engine fehlt in dieser App\"")
          && !wtSrc.contains("Entwicklungsbuild\")"))

    // Menüleiste: letzter Fehler/Info und Renderer-Fehler werden bei der Darstellung übersetzt
    let adSrc = code("AppDelegate.swift")
    check("Menü-Hinweise (letzter Fehler, letzte Info, Renderer) über L10n.display -> aktive Sprache",
          adSrc.contains("st.notices.append(\"⚠️ \" + L10n.display(e))") && adSrc.contains("st.notices.append(\"ℹ️ \" + L10n.display(i))")
          && adSrc.contains("L10n.f(\"⚠️ Figur aus: %@\", L10n.display(e))"))

    // Renderer-Fehler
    let rDE = RendererError.noDevice.description, rDE2 = RendererError.shaderCompile("MTLCompilerError 3").description
    L10n.select(.en)
    let rEN = RendererError.noDevice.description, rEN2 = RendererError.shaderCompile("MTLCompilerError 3").description
    let notice = L10n.f("⚠️ Figur aus: %@", L10n.display(rDE))
    L10n.select(.de)
    check("Renderer-Fehler: Deutsch/Englisch, auch gespeicherter DE-Text erscheint im EN-Menü englisch",
          rDE == "Kein Metal-Gerät verfügbar" && rEN == "No Metal device available" && rDE2 == "Shader-Kompilierung fehlgeschlagen: MTLCompilerError 3"
          && rEN2 == "Shader compilation failed: MTLCompilerError 3" && notice == "⚠️ Figure off: No Metal device available", notice)

    // Wörterbuch-Speicherfehler: genau ein Präfix in der aktiven Sprache
    check("Host liefert nur die Ursache (kein hartcodiertes „Speichern fehlgeschlagen:“ mehr)",
          adSrc.contains("catch { failure = error.localizedDescription }") && !adSrc.contains("\"Speichern fehlgeschlagen: \\("))
    var hostError = "You don’t have permission to save the file “dictionary.json”."
    let eHost = FakeHost()
    eHost.onPerform = { a in if case .saveDictionary = a { return hostError }; return nil }
    let eWin = SettingsWindowController(host: eHost, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { true },
                                        microphoneStatus: { .authorized }, previewEngineFactory: { nil })
    eWin.prepareOffscreen(.dictionary)
    L10n.select(.en); eWin.relocalize()
    eWin.testOnlyEditPrompt("x"); eWin.testOnlySaveDictionary()
    let sEN = eWin.dictionaryStatusForTest
    hostError = "Speichern fehlgeschlagen: Kein Platz"   // älterer Host mit eigenem deutschen Präfix
    eWin.testOnlySaveDictionary()
    let sEN2 = eWin.dictionaryStatusForTest
    L10n.select(.de); eWin.relocalize()
    let sDE = eWin.dictionaryStatusForTest
    check("Wörterbuch-Schreibfehler EN: „Saving failed: <Ursache>“, kein Deutsch, kein doppelter Präfix; live zurück auf DE",
          sEN == "Saving failed: You don’t have permission to save the file “dictionary.json”." && sEN2 == "Saving failed: Kein Platz"
          && !sEN.contains("Speichern") && !sEN2.contains("Speichern") && sDE == "Speichern fehlgeschlagen: Kein Platz" && eWin.dictionaryDirty, "\(sEN) | \(sEN2) | \(sDE)")
    check("Wörterbuch-Schreibfehler DE (bestehender Host mit Präfix): genau ein Präfix",
          roWin.dictionaryStatusForTest.hasPrefix("Speichern fehlgeschlagen: ") && roWin.dictionaryStatusForTest.components(separatedBy: "Speichern fehlgeschlagen").count == 2)
}

// Nachbesserung 2: Tausendertrennzeichen und Alttext
do {
    L10n.select(.de)
    let infoDE = L10n.f("%@ · %.1f s Aufnahme, %d ms Transkription", "Eingefügt in Notizen", 6.4, 1240)
    let portDE = L10n.f("Port %@ ist von einem anderen Programm belegt", String(18974))
    let bigDE = L10n.f("Zu wenig freier Speicher: %.1f GB frei, %.1f GB nötig", 1234.5, 3.1)
    L10n.select(.en)
    let infoEN = L10n.f("%@ · %.1f s Aufnahme, %d ms Transkription", "Inserted into Notizen", 6.4, 1240)
    let portEN = L10n.f("Port %@ ist von einem anderen Programm belegt", String(18974))
    let bigEN = L10n.f("Zu wenig freier Speicher: %.1f GB frei, %.1f GB nötig", 1234.5, 3.1)
    let toEN = (L10n.display(infoDE), L10n.display(portDE), L10n.display(bigDE))
    let oldPortEN = L10n.display("Port 18.974 ist von einem anderen Programm belegt")
    let ungroupedEN = L10n.display("Port 18974 ist von einem anderen Programm belegt")
    let legacyEN = L10n.display("Die Sprach-Engine fehlt in diesem Entwicklungsbuild")
    L10n.select(.de)
    let toDE = (L10n.display(infoEN), L10n.display(portEN), L10n.display(bigEN))
    let oldPortDE = L10n.display("Port 18,974 is in use by another program")
    let ungroupedDE = L10n.display("Port 18974 is in use by another program")
    let legacyDE = L10n.display("Die Sprach-Engine fehlt in diesem Entwicklungsbuild"), legacyBack = L10n.display(legacyEN)
    check("L10n.f gruppiert Messwerte und lässt die Portnummer in beiden Sprachen ungruppiert: DE 1.240 / 18974 / 1.234,5, EN 1,240 / 18974 / 1,234.5",
          infoDE == "Eingefügt in Notizen · 6,4 s Aufnahme, 1.240 ms Transkription" && portDE == "Port 18974 ist von einem anderen Programm belegt"
          && infoEN == "Inserted into Notizen · 6.4 s recording, 1,240 ms transcription" && portEN == "Port 18974 is in use by another program"
          && bigDE.contains("1.234,5 GB") && bigEN.contains("1,234.5 GB"), "\(infoDE) | \(portDE) | \(infoEN) | \(portEN) | \(bigDE) | \(bigEN)")
    check("Gruppierte Zahlen DE -> EN: 1.240 ms -> 1,240 ms, Port 18974 -> 18974, 1.234,5 GB -> 1,234.5 GB",
          toEN.0 == infoEN && toEN.1 == portEN && toEN.2 == bigEN, "\(toEN.0) | \(toEN.1) | \(toEN.2)")
    check("Gruppierte Zahlen EN -> DE: 1,240 ms -> 1.240 ms, Port 18974 -> 18974, 1,234.5 GB -> 1.234,5 GB",
          toDE.0 == infoDE && toDE.1 == portDE && toDE.2 == bigDE, "\(toDE.0) | \(toDE.1) | \(toDE.2)")
    check("Ungruppierte Zahlen funktionieren weiter (Port 18974 in beide Richtungen, 820 ms aus Abschnitt J)",
          ungroupedEN == portEN && ungroupedDE == portDE && oldPortEN == portEN && oldPortDE == portDE)
    check("Alttext „Die Sprach-Engine fehlt in diesem Entwicklungsbuild“: EN vollständig englisch, DE unverändert, EN -> DE zurück",
          legacyEN == "The speech engine is missing in this development build" && legacyDE == "Die Sprach-Engine fehlt in diesem Entwicklungsbuild"
          && legacyBack == legacyDE, legacyEN)
    // Alte history.json mit genau diesem Text: EN-Fenster englisch, Datei unverändert
    let lDir = work.appendingPathComponent("history-alttext", isDirectory: true)
    try? FileManager.default.removeItem(at: lDir)
    try! FileManager.default.createDirectory(at: lDir, withIntermediateDirectories: true)
    let lStore = HistoryStore(supportDir: lDir)
    lStore.add(HistoryEntry(id: "alt", timestamp: Date(timeIntervalSince1970: 1_800_000_000), durationSeconds: 2.2, processingMs: 0, text: "",
                            wavFile: nil, status: .failed, note: "Die Sprach-Engine fehlt in diesem Entwicklungsbuild"))
    let fileBefore = try? Data(contentsOf: lDir.appendingPathComponent("history.json"))
    let lWin = HistoryWindowController(history: HistoryStore(supportDir: lDir, readOnly: true), pasteboard: TestRunIsolation.pasteboard(testRun: true), onRetry: { _ in })
    L10n.select(.en)
    lWin.prepareOffscreenForTest()
    let lTexts = allViews(lWin.windowForTest?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
    L10n.select(.de)
    check("Ältere history.json mit dem Alttext: EN-Fenster „⚠️ Not transcribed: The speech engine is missing in this development build“, Datei bitgleich",
          lTexts.contains("⚠️ Not transcribed: The speech engine is missing in this development build")
          && (try? Data(contentsOf: lDir.appendingPathComponent("history.json"))) == fileBefore && fileBefore != nil)
}

// Fund 2: Thread-Sicherheit von L10n (Sprachwechsel auf einem Thread, Übersetzen auf vielen)
do {
    let lockOK = NSLock()
    var bad = 0, calls = 0
    let fmtDE = "X · 6,4 s Aufnahme, 820 ms Transkription", fmtEN = "X · 6.4 s recording, 820 ms transcription"
    let disDE = "Aufnahme abgebrochen: Kein Mikrofon-Eingang verfügbar"
    let disEN = "Recording stopped: No microphone input available"
    DispatchQueue.concurrentPerform(iterations: 12) { worker in
        var localBad = 0, localCalls = 0
        for i in 0..<4000 {
            if worker < 3 {
                L10n.select([AppLanguage.de, .en, .auto][(i + worker) % 3])
                if i % 500 == 0 { L10n.resourcesRootOverride = resourcesDir }   // Cache neu aufbauen lassen
            } else {
                let f = L10n.f("%@ · %.1f s Aufnahme, %d ms Transkription", "X", 6.4, 820)
                if f != fmtDE && f != fmtEN { localBad += 1 }   // Format und Zahlenschreibweise immer aus derselben Sprache
                let t = L10n.t("Diktat starten")
                if t != "Diktat starten" && t != "Start Dictation" { localBad += 1 }
                let d = L10n.display("Aufnahme abgebrochen: Kein Mikrofon-Eingang verfügbar")
                if d != disDE && d != disEN { localBad += 1 }
                localCalls += 3
            }
        }
        lockOK.lock(); bad += localBad; calls += localCalls; lockOK.unlock()
    }
    L10n.select(.de)
    check("L10n threadsicher: 3 Threads schalten de/en/auto, 9 Threads übersetzen parallel (\(calls) Aufrufe), keine Mischsprache, kein Absturz",
          bad == 0 && calls == 9 * 4000 * 3, "inkonsistent: \(bad)")
    check("L10n: Zustand hinter NSLock, f() nutzt einen Schnappschuss (Sprache + Tabelle) für Format und Locale",
          code("L10n.swift").contains("private static let lock = NSLock()") && code("L10n.swift").contains("let (lang, tab) = snapshot()")
          && code("L10n.swift").contains("String(format: tab[key] ?? key, locale: locale(lang), arguments: args)"))
}

// Fund 3 (Götterspeise v2): „Vorschau am Bildschirmrand“ ist ein Dauer-Umschalter; Ausdrücke spielen bei laufender
// Dauer-Vorschau genau den gewählten Ausdruck an der echten Figur (danach ruhiges Plappern, kein Abtauchen).
if let eng3 = FigurePreviewEngine.make(shaderSource: (try? String(contentsOfFile: args[1], encoding: .utf8)) ?? "") {
    let rHost = FakeHost()
    let rWin = SettingsWindowController(host: rHost, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { true },
                                        microphoneStatus: { .authorized }, previewEngineFactory: { eng3 })
    rWin.previewRequiresVisibleWindow = false
    rWin.prepareOffscreen(.appearance)
    let buttons = { allViews(rWin.windowForTest?.contentView).compactMap { $0 as? NSButton } }
    let edgeSwitch = { allViews(rWin.windowForTest?.contentView).compactMap { $0 as? NSSwitch }.first { $0.accessibilityIdentifier() == "edgePreviewSwitch" } }
    let texts = { allViews(rWin.windowForTest?.contentView).compactMap { ($0 as? NSTextField)?.stringValue } }
    let offHint = "Zeigt die echte Figur dauerhaft stumm am Bildschirmrand, damit du Größe, Rahmen-Schatten und weitere Änderungen sofort siehst. Ohne Mikrofon, ohne Text."
    let onHint = "Die echte Figur bleibt am Bildschirmrand sichtbar: Farbe, Position, Größe, Licht, Rahmen-Schatten, Götterspeise, Gel-Dichte und Ausdrücke wirken sofort. Taucht beim Ausschalten, beim Schließen dieses Fensters oder bei einem echten Diktat wieder ab."
    rHost.onPerform = { action in
        switch action {
        case .figureSize(let size): rHost.snap.figureSize = size; rWin.refresh()
        case .bezelShadow(let shadow): rHost.snap.bezelShadow = shadow
        default: break
        }
        return nil
    }
    for lang in [AppLanguage.de, .en] {
        L10n.select(lang)
        rWin.relocalize()
        let views = allViews(rWin.windowForTest?.contentView)
        guard let sizes = views.compactMap({ $0 as? NSSegmentedControl }).first,
              let stage = views.compactMap({ $0 as? DisplayStageView }).first,
              let reset = buttons().first(where: { $0.title == L10n.t("Zurücksetzen") }) else {
            check("D2 Bedienelemente \(lang)", false); continue
        }
        let notch = stage.notchRect.width
        check("D2 Größenbeschriftungen \(lang)", (0..<sizes.segmentCount).map { sizes.label(forSegment: $0) ?? "" }
              == (lang == .de ? ["Klein", "Mittel", "Groß"] : ["Small", "Medium", "Large"]))
        for (i, size) in FigureSize.allCases.enumerated() {
            sizes.selectedSegment = i
            _ = sizes.sendAction(sizes.action, to: sizes.target)
            check("D2 Display-Vorschau \(lang) \(size)", stage.figureSize == size && stage.preview?.sim.figureScale == size.scale
                  && abs(stage.panelRect(.obenMitte).width - 760 * size.scale * stage.scale) < 1e-8 && notch == stage.notchRect.width)
        }
        let labels = lang == .de ? ["Stärke", "Weichheit", "Tiefe"] : ["Strength", "Softness", "Depth"]
        for (label, v) in zip(labels, [1.5, 0.5, 1.8]) {
            guard let slider = views.compactMap({ $0 as? ClosureSlider }).first(where: { $0.accessibilityLabel() == label }) else {
                check("D2 Regler \(label)", false); continue
            }
            slider.doubleValue = v
            _ = slider.sendAction(slider.action, to: slider.target)
            check("D2 Live-Regler \(label)", slider.isContinuous && reset.isEnabled && stage.preview?.optics.bezelShadow == rHost.snap.bezelShadow)
        }
        check("D2 alle drei Werte übertragen \(lang)", rHost.snap.bezelShadow == .init(strength: 1.5, softness: 0.50, depth: 1.80))
        reset.performClick(nil)
        check("D2 Zurücksetzen \(lang)", !reset.isEnabled && rHost.snap.bezelShadow.isStandard && stage.preview?.optics.bezelShadow.isStandard == true)
    }
    rHost.onPerform = nil
    L10n.select(.de)
    rWin.relocalize()
    let startOff = edgeSwitch()?.state == .off && edgeSwitch()?.isEnabled == true && texts().contains(offHint)
    // Ohne Dauer-Vorschau: Ausdruck nur in der kleinen Vorschau, nichts an die echte Figur
    let before = rHost.received.count
    buttons().first { $0.title == FigurePreviewController.Expression.schreien.title }?.performClick(nil)
    let localOnly = rHost.received.count == before && rWin.lastPreviewExpressionForTest == .schreien
    edgeSwitch()?.performClick(nil)
    let sentOn = rHost.received.last == .edgePreview(true)
    rHost.snap.edgePreviewActive = true; rWin.refresh()
    let shownOn = edgeSwitch()?.state == .on && texts().contains(onHint)
    check("Dauer-Vorschau: Umschalter statt Kurz-Demo (aus -> an sendet .edgePreview(true), Hinweis wechselt), ohne Dauer-Vorschau nur die kleine Vorschau",
          startOff && localOnly && sentOn && shownOn, "Start aus \(startOff), nur lokal \(localOnly), gesendet \(sentOn), angezeigt \(shownOn)")
    let expect: [(FigurePreviewController.Expression, SettingsAction.Preview, [AppDelegate.DemoStyle], BubbleSim.Reaction?)] = [
        (.plappern, .plappern, [.plappern], nil), (.nachdenken, .nachdenken, [.denken], nil), (.schreien, .schreien, [.schreien], nil),
        (.fluestern, .fluestern, [.fluestern], nil), (.aha, .aha, [.denken], .aha), (.hae, .hae, [.denken], .confused)]
    var allOK = true
    for (e, preview, styles, outcome) in expect {
        buttons().first { $0.title == e.title }?.performClick(nil)
        let plan = AppDelegate.demoPlan(preview)
        if rHost.received.last != .edgeExpression(e) || e.realEdgeDemo != preview || plan.steps.map(\.style) != styles || plan.outcome != outcome
            || rWin.lastPreviewExpressionForTest != e { allOK = false; print("   \(e.rawValue): gesendet \(String(describing: rHost.received.last))") }
    }
    check("Dauer-Vorschau an: jeder der 6 Ausdrücke (Plappern, Nachdenken, Schreien, Flüstern, Aha!, Hä?) spielt genau diesen Ablauf an der echten Figur", allOK)
    edgeSwitch()?.performClick(nil)
    check("Dauer-Vorschau: an -> aus sendet .edgePreview(false)", rHost.received.last == .edgePreview(false))
    rHost.snap.dictationRunning = true; rWin.refresh()
    let stillSwitchable = edgeSwitch()?.isEnabled == true
    rHost.snap.edgePreviewActive = false; rWin.refresh()
    let lockedDuringDictation = edgeSwitch()?.isEnabled == false && texts().contains("Gesperrt, solange ein Diktat läuft.")
    rHost.snap.dictationRunning = false; rHost.snap.overlayAvailable = false; rWin.refresh()
    let lockedNoOverlay = edgeSwitch()?.isEnabled == false
    check("Sperren: echtes Diktat sperrt das Einschalten (laufende Dauer-Vorschau bleibt ausschaltbar), ohne Overlay aus",
          stillSwitchable && lockedDuringDictation && lockedNoOverlay, "ausschaltbar \(stillSwitchable), Diktat \(lockedDuringDictation), ohne Overlay \(lockedNoOverlay)")
    rWin.select(.general)
    check("Rand-Demo startet nie während eines Diktats (startDemo prüft dictation.state == .idle)",
          code("AppDelegate.swift").contains("guard overlay != nil, dictation.state == .idle else { return }"))
} else {
    check("Metal-Gerät für die Rand-Demo-Prüfung vorhanden", false)
}

// MARK: K. Paket B3: Einrichtungsassistent, Fokus nach Freigaben, Zweitstart, „Allgemein“
print("— K. Einrichtung, Fokus & Zweitstart —")
/// Zählt Systemzugriffe statt echter Dialoge (kein Mikrofon-, Bedienungshilfen-, Finder- oder Systemeinstellungen-Aufruf).
final class SetupSysLog {
    var mic = 0, ax = 0, reveal = 0, activate = 0, front = 0
    var urls: [URL] = []
    weak var frontWindow: NSWindow?
    var micDone: ((Bool) -> Void)?
    var actions: SetupSystemActions {
        SetupSystemActions(requestMicrophone: { [unowned self] d in self.mic += 1; self.micDone = d },
                           requestAccessibility: { [unowned self] in self.ax += 1 },
                           openURL: { [unowned self] u in self.urls.append(u); return true },
                           revealApp: { [unowned self] in self.reveal += 1 },
                           activateApp: { [unowned self] in self.activate += 1 },
                           orderFront: { [unowned self] w in self.front += 1; self.frontWindow = w })
    }
}
/// Lässt die Main-RunLoop verlässlich die volle Zeit laufen (auch DispatchQueue.main). Ohne angehängte Quelle kehrt
/// `run(until:)` sofort zurück; ein Einmal-Timer bis zum Ende ist die Quelle, die Schleife deckt frühe Rückkehr ab.
func spin(_ seconds: Double) {
    let deadline = Date().addingTimeInterval(seconds)
    let keepAlive = Timer(fire: deadline, interval: 0, repeats: false) { _ in }
    RunLoop.main.add(keepAlive, forMode: .default)
    while Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
    keepAlive.invalidate()
}
/// Lässt die Main-RunLoop in kurzen Schritten (0,01 s) laufen, bis `condition` gilt oder `timeout` abläuft.
/// Für asynchrone Schrittwechsel: wartet nur so lange wie nötig, auch unter Last; das Ergebnis prüft danach `check`.
@discardableResult
func spinUntil(timeout: Double = 2.0, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline { spin(0.01) }
    return condition()
}
func visibleButtons(_ w: NSWindow?) -> [NSButton] { allViews(w?.contentView).compactMap { $0 as? NSButton }.filter { !$0.isHiddenOrHasHiddenAncestor } }
@discardableResult
func press(_ w: NSWindow?, _ title: String) -> Bool {
    guard let b = visibleButtons(w).first(where: { $0.title == title }) else { return false }
    b.performClick(nil)
    return true
}
func texts(_ w: NSWindow?) -> [String] { allViews(w?.contentView).compactMap { ($0 as? NSTextField)?.stringValue } }
do {
    typealias OB = OnboardingWindowController
    // Reine Schrittlogik
    check("Schrittlogik: erster offener Schritt (alles offen -> Sprachmodell, Modell da -> Mikrofon, + Mikrofon -> Bedienungshilfen, alles -> Fertig)",
          OB.firstOpenStep(hasModel: false, microphone: .notDetermined, trusted: false) == .model
          && OB.firstOpenStep(hasModel: true, microphone: .denied, trusted: false) == .microphone
          && OB.firstOpenStep(hasModel: true, microphone: .authorized, trusted: false) == .accessibility
          && OB.firstOpenStep(hasModel: false, microphone: .authorized, trusted: true) == .model
          && OB.firstOpenStep(hasModel: true, microphone: .authorized, trusted: true) == .done)
    check("Erledigte Schritte werden übersprungen, „Später“-Schritte ebenfalls",
          OB.firstOpenStep(hasModel: false, microphone: .authorized, trusted: false, skipped: [.model]) == .accessibility
          && OB.firstOpenStep(hasModel: false, microphone: .notDetermined, trusted: false, skipped: [.model, .microphone, .accessibility]) == .done
          && OB.openSteps(hasModel: true, microphone: .restricted, trusted: true) == [.microphone])
    check("Abfragen nur bei sichtbarem Fenster: Bedienungshilfen immer, Mikrofon nur nach Ablehnung, nie Modell/Fertig",
          OB.shouldPoll(step: .accessibility, windowVisible: true, microphone: .authorized) && !OB.shouldPoll(step: .accessibility, windowVisible: false, microphone: .authorized)
          && OB.shouldPoll(step: .microphone, windowVisible: true, microphone: .denied) && !OB.shouldPoll(step: .microphone, windowVisible: true, microphone: .notDetermined)
          && !OB.shouldPoll(step: .model, windowVisible: true, microphone: .denied) && !OB.shouldPoll(step: .done, windowVisible: true, microphone: .denied))

    // Durchlauf mit eingespeisten Zuständen und gezählten Systemzugriffen
    let log = SetupSysLog()
    var hm = false, mic: AVAuthorizationStatus = .notDetermined, tr = false
    let obHost = FakeHost()
    var opened: [SettingsWindowController.Section?] = []
    let ob = OB(host: obHost, models: modelsEmpty, locked: false, hasModel: { hm }, microphoneStatus: { mic }, accessibilityTrusted: { tr },
                engineAvailable: { true }, system: log.actions, openSettings: { opened.append($0) })
    ob.pollingRequiresVisibleWindow = false
    ob.advanceDelay = 0.05
    ob.prepare()
    check("Einrichtungsfenster folgt beim Öffnen dem aktiven Space", ob.windowForTest?.collectionBehavior.contains(.moveToActiveSpace) == true)
    check("Assistent: Fenster „Superbubble · Einrichtung“, startet bei „Sprachmodell“, nie angezeigt",
          ob.displayedStep == .model && ob.windowForTest?.title == "Superbubble · Einrichtung" && ob.windowForTest?.isVisible == false
          && ob.indicatorStatesForTest == [.current, .upcoming, .upcoming, .upcoming])
    press(ob.windowForTest, "Empfohlenes Modell laden")
    press(ob.windowForTest, "Anderes Modell wählen …")
    check("Sprachmodell: Hauptknopf lädt das empfohlene Modell, Nebenknopf öffnet Einstellungen → Sprachmodell",
          obHost.received.last == .downloadModel(modelsEmpty.recommendedModel) && opened.count == 1 && opened.first! == .model)
    press(ob.windowForTest, "Cohere Transcribe 2 laden (2,35 GB) …")
    check("Einrichtung: Cohere ausdrücklich laden", obHost.received.last == .downloadModel(.cohere))
    hm = true; let act0 = log.activate
    ob.refresh()
    let flashModel = ob.grantedStep == .model && ob.hasPendingAdvance
    spinUntil { ob.displayedStep == .microphone && !ob.hasPendingAdvance }
    check("Modell fertig -> kurz grüner Haken, dann automatisch „Mikrofon“ (ohne Fokus-Klau)",
          flashModel && ob.displayedStep == .microphone && !ob.hasPendingAdvance && log.activate == act0
          && ob.indicatorStatesForTest == [.done, .current, .upcoming, .upcoming])
    check("Mikrofon noch nicht gefragt: kein Abfrage-Timer (Rückruf meldet sich)", !ob.isPolling)
    press(ob.windowForTest, "Mikrofon erlauben")
    check("„Mikrofon erlauben“ löst genau eine Systemabfrage aus", log.mic == 1 && log.micDone != nil)
    mic = .authorized
    let act1 = log.activate, front1 = log.front
    log.micDone?(true)
    spinUntil { log.activate > act1 && log.front > front1 }   // Rückruf kommt über die Main-Queue
    check("Fokus-Garantie: nach dem Mikrofon-Rückruf sofort App aktiviert und Fenster nach vorn, grüner Haken steht",
          log.activate > act1 && log.front > front1 && ob.grantedStep == .microphone && texts(ob.windowForTest).contains("Erteilt"))
    spinUntil { ob.displayedStep == .accessibility && ob.isPolling }
    check("… danach automatisch „Bedienungshilfen“, Abfrage-Timer läuft (0,5 s)", ob.displayedStep == .accessibility && ob.isPolling)
    press(ob.windowForTest, "Bedienungshilfen freigeben")
    press(ob.windowForTest, "Systemeinstellungen öffnen …")
    press(ob.windowForTest, "Superbubble im Finder zeigen")
    check("Bedienungshilfen: Abfrage (trägt in die Liste ein), Systemeinstellungen (Privacy_Accessibility), Finder",
          log.ax == 1 && log.reveal == 1 && log.urls.first?.absoluteString.contains("Privacy_Accessibility") == true
          && texts(ob.windowForTest).contains("Fehlt Superbubble in der Liste? Die App aus dem Finder in die Liste ziehen."))
    tr = true; let act2 = log.activate
    spinUntil(timeout: 3.0) { ob.displayedStep == .done }   // ein Abfrage-Takt + Haken-Zeit
    check("Freigabe erkannt (Abfrage-Takt): Diktier-Taste neu (genau 1× accessibilityGranted), Fenster nach vorn, „Fertig“",
          obHost.received.filter { $0 == .accessibilityGranted }.count == 1 && log.activate > act2 && ob.displayedStep == .done
          && ob.indicatorStatesForTest == [.done, .done, .done, .current])
    check("Zero-Idle: im Schritt „Fertig“ kein Timer, keine ausstehende Weiterschaltung", !ob.isPolling && !ob.hasPendingAdvance)
    check("Abschluss: „Alles bereit zum Diktieren“ mit aktueller Diktier-Taste, Knöpfe „Fertig“ und „Einstellungen öffnen …“",
          texts(ob.windowForTest).contains("Alles bereit zum Diktieren")
          && texts(ob.windowForTest).contains { $0.hasPrefix("Drücke ⌘ Rechts in einer beliebigen App") }
          && Set(visibleButtons(ob.windowForTest).map(\.title)).isSuperset(of: ["Fertig", "Einstellungen öffnen …"]))
    L10n.select(.en); ob.relocalize()
    let enTexts = texts(ob.windowForTest)
    L10n.select(.de); ob.relocalize()
    check("Live-Sprachwechsel: Assistent komplett englisch, Schritt bleibt, zurück auf Deutsch",
          enTexts.contains("Set Up Superbubble") && enTexts.contains("Ready to Dictate") && ob.windowForTest?.title == "Superbubble · Einrichtung"
          && ob.displayedStep == .done && ob.relocalizations == 2 && texts(ob.windowForTest).contains("Superbubble einrichten"))

    // Abgelehntes Mikrofon: Systemeinstellungen + Abfrage, Freigabe holt das Fenster nach vorn
    let log2 = SetupSysLog()
    var mic2: AVAuthorizationStatus = .denied
    let ob2 = OB(host: FakeHost(), models: modelsReady, locked: false, hasModel: { true }, microphoneStatus: { mic2 }, accessibilityTrusted: { false },
                 engineAvailable: { true }, system: log2.actions, openSettings: { _ in })
    ob2.pollingRequiresVisibleWindow = false
    ob2.advanceDelay = 0.05
    ob2.prepare()
    check("Erledigtes Modell wird übersprungen: Start direkt bei „Mikrofon“, Sprachmodell abgehakt",
          ob2.displayedStep == .microphone && ob2.indicatorStatesForTest.first == .done)
    press(ob2.windowForTest, "Systemeinstellungen öffnen …")
    check("Mikrofon abgelehnt: „Systemeinstellungen öffnen …“ (Privacy_Microphone), Abfrage-Timer läuft",
          log2.urls.first?.absoluteString.contains("Privacy_Microphone") == true && log2.mic == 0 && ob2.isPolling)
    mic2 = .authorized
    spinUntil(timeout: 3.0) { ob2.displayedStep == .accessibility }   // ein Abfrage-Takt + Haken-Zeit
    check("… Freigabe in den Systemeinstellungen: Fenster nach vorn, weiter zu „Bedienungshilfen“", log2.activate >= 1 && log2.front >= 1 && ob2.displayedStep == .accessibility)
    ob2.windowForTest?.close()
    check("Zero-Idle: Schließen stoppt den Abfrage-Timer", !ob2.isPolling && !ob2.hasPendingAdvance)
    let obVis = OB(host: FakeHost(), models: modelsReady, locked: false, hasModel: { true }, microphoneStatus: { .authorized }, accessibilityTrusted: { false },
                   engineAvailable: { true }, system: SetupSysLog().actions, openSettings: { _ in })
    obVis.prepare()
    check("Zero-Idle: nicht angezeigtes Fenster fragt nie ab (auch im offenen Schritt „Bedienungshilfen“)", obVis.displayedStep == .accessibility && !obVis.isPolling)

    // „Später“ sperrt niemanden ein
    let log3 = SetupSysLog()
    let ob3 = OB(host: FakeHost(), models: modelsEmpty, locked: false, hasModel: { false }, microphoneStatus: { .notDetermined }, accessibilityTrusted: { false },
                 engineAvailable: { true }, system: log3.actions, openSettings: { _ in })
    ob3.prepare()
    var path: [OB.Step] = [ob3.displayedStep]
    for _ in 0..<3 { press(ob3.windowForTest, "Später"); path.append(ob3.displayedStep) }
    check("„Später“ geht Schritt für Schritt weiter bis „Fast fertig“ mit ehrlicher Liste, Schritte als übersprungen markiert",
          path == [.model, .microphone, .accessibility, .done] && texts(ob3.windowForTest).contains("Fast fertig")
          && texts(ob3.windowForTest).contains("Noch offen: Sprachmodell laden · Mikrofon erlauben · Bedienungshilfen freigeben.")
          && ob3.indicatorStatesForTest == [.skipped, .skipped, .skipped, .current] && log3.mic + log3.ax + log3.reveal == 0)
    ob3.show()
    check("Erneutes Öffnen beginnt wieder beim ersten offenen Schritt (App aktiviert, Fenster nach vorn)",
          ob3.displayedStep == .model && log3.activate == 1 && log3.front == 1)

    // Testlauf-Sperre
    let logL = SetupSysLog(), hostL = FakeHost()
    var openedL = 0
    let obL = OB(host: hostL, models: modelsEmpty, locked: true, hasModel: { false }, microphoneStatus: { .notDetermined }, accessibilityTrusted: { false },
                 engineAvailable: { true }, system: logL.actions, openSettings: { _ in openedL += 1 })
    obL.prepare()
    let lockedDisabled = visibleButtons(obL.windowForTest).filter { $0.title == "Empfohlenes Modell laden" || $0.title == "Anderes Modell wählen …" }.allSatisfy { !$0.isEnabled }
    obL.snapshotMode = true   // Knöpfe sichtbar bedienbar (wie im Fenster-PNG): die innere Sperre muss trotzdem greifen
    obL.prepare()
    for t in ["Empfohlenes Modell laden", "Anderes Modell wählen …"] { press(obL.windowForTest, t) }
    press(obL.windowForTest, "Später")
    press(obL.windowForTest, "Mikrofon erlauben")
    press(obL.windowForTest, "Später")
    for t in ["Bedienungshilfen freigeben", "Systemeinstellungen öffnen …", "Superbubble im Finder zeigen"] { press(obL.windowForTest, t) }
    check("Testlauf-Sperre: Knöpfe gesperrt; selbst gedrückt kein Download, keine Systemabfrage, kein Finder, keine Einstellungen (6 abgefangen)",
          lockedDisabled && hostL.received.isEmpty && logL.mic + logL.ax + logL.reveal + logL.activate + logL.front == 0 && logL.urls.isEmpty
          && openedL == 0 && obL.blockedActions == 6, "abgefangen \(obL.blockedActions)")

    // Einstellungsfenster „Allgemein“: Banner-Knopf, entzerrte Bedienungshilfen-Zeile, Fokus nach Mikrofon-Abfrage
    let liveSource = code("OnboardingWindowController.swift").components(separatedBy: "static let inert")[0]
    let liveFocus = ["NSApp.activate(ignoringOtherApps: true)", "if window.isMiniaturized { window.deminiaturize(nil) }",
                     "window.orderFrontRegardless()", "window.makeKeyAndOrderFront(nil)"]
    let focusOffsets = liveFocus.compactMap { liveSource.range(of: $0)?.lowerBound }
    check("Live-Fokus aktiviert die App, entminimiert bei Bedarf und holt das Fenster nach vorn und macht es zum Schlüsselfenster",
          focusOffsets.count == liveFocus.count && focusOffsets == focusOffsets.sorted())

    let focusLog = SetupSysLog(), focusHost = FakeHost()
    var axAllowed = true, micStatus: AVAuthorizationStatus = .authorized
    let focusWin = SettingsWindowController(host: focusHost, models: modelsReady, dictionary: dict, locked: false,
                                            accessibilityTrusted: { axAllowed }, microphoneStatus: { micStatus },
                                            previewEngineFactory: { nil }, system: focusLog.actions)
    focusWin.previewRequiresVisibleWindow = false
    focusWin.prepareOffscreen(.general)
    check("Erste Zustandsabfrage mit beiden Freigaben holt die Einstellungen nicht nach vorn", focusLog.activate == 0 && focusLog.front == 0)
    focusWin.show()
    check("Einstellungen öffnen aktiviert die App und adressiert ihr Fenster im aktiven Space",
          focusLog.activate == 1 && focusLog.front == 1 && focusLog.frontWindow === focusWin.windowForTest
          && focusWin.windowForTest?.collectionBehavior.contains(.moveToActiveSpace) == true)
    axAllowed = false
    micStatus = .denied
    focusWin.refresh()
    axAllowed = true
    focusWin.refresh()
    focusWin.refresh()
    check("Externe Bedienungshilfen-Freigabe holt die Einstellungen genau einmal nach vorn", focusLog.activate == 2 && focusLog.front == 2)
    micStatus = .authorized
    focusWin.refresh()
    focusWin.refresh()
    check("Externe Mikrofon-Freigabe holt die Einstellungen genau einmal nach vorn", focusLog.activate == 3 && focusLog.front == 3)
    focusHost.onPerform = { _ in focusWin.refresh(); return nil }
    focusHost.snap.screenCaptureGranted = true
    focusWin.refresh()
    focusWin.refresh()
    check("Externe Bildschirmfreigabe: auch bei synchronem refresh genau ein Fokuswechsel und eine Meldung an die Aufnahme",
          focusLog.activate == 4 && focusLog.front == 4 && focusHost.received.filter { $0 == .screenCaptureGranted }.count == 1)
    focusHost.onPerform = nil
    focusWin.windowForTest?.close()

    for (label, locked, snapshot, requiresVisible) in [("offscreen", false, false, true), ("gesperrt", true, false, false),
                                                      ("Fensteraufnahme", false, true, false)] {
        let log = SetupSysLog()
        var granted = false
        let w = SettingsWindowController(host: focusHost, models: modelsReady, dictionary: dict, locked: locked,
                                         accessibilityTrusted: { granted }, microphoneStatus: { granted ? .authorized : .denied },
                                         previewEngineFactory: { nil }, system: log.actions)
        w.snapshotMode = snapshot
        w.previewRequiresVisibleWindow = requiresVisible
        w.prepareOffscreen(.general)
        granted = true
        w.refresh()
        check("Beide Freigaben ohne Fokuswechsel (\(label))", w.windowForTest?.isVisible == false && log.activate == 0 && log.front == 0)
    }

    let sLog = SetupSysLog(), sHost = FakeHost()
    let sWin = SettingsWindowController(host: sHost, models: modelsEmpty, dictionary: dict, locked: false, accessibilityTrusted: { false },
                                        microphoneStatus: { .notDetermined }, previewEngineFactory: { nil }, system: sLog.actions)
    sWin.previewRequiresVisibleWindow = false
    sWin.prepareOffscreen(.general)
    check("Banner „Einrichtung noch nicht abgeschlossen“ hat den Knopf „Einrichtung öffnen …“ -> Aktion openOnboarding (reine Navigation)",
          press(sWin.windowForTest, "Einrichtung öffnen …") && sHost.received.last == .openOnboarding && SettingsAction.openOnboarding.isReadOnly)
    let axTitles = sWin.accessibilityActionRowForTest?.arrangedSubviews.compactMap { ($0 as? NSButton)?.title } ?? []
    let axSettingsRow = allViews(sWin.windowForTest?.contentView).compactMap { $0 as? SettingsRow }.first { $0.titleLabel.stringValue == "Bedienungshilfen" }
    check("Bedienungshilfen: rechts nur ein kompakter Hauptknopf „Abfrage zeigen“, die zwei Hilfsknöpfe in eigener Aktionszeile darunter",
          (axSettingsRow?.accessory as? NSButton)?.title == "Abfrage zeigen"
          && axTitles == ["Systemeinstellungen öffnen …", "Superbubble im Finder zeigen"]
          && !(sWin.accessibilityActionRowForTest?.superview is SettingsRow))
    let avail = SettingsWindowController.accessibilityActionRowAvailableWidth(windowWidth: 700)
    let widthDE = sWin.accessibilityActionRowForTest?.fittingSize.width ?? .infinity
    L10n.select(.en); sWin.relocalize()
    let widthEN = sWin.accessibilityActionRowForTest?.fittingSize.width ?? .infinity
    let enAx = sWin.accessibilityActionRowForTest?.arrangedSubviews.compactMap { ($0 as? NSButton)?.title } ?? []
    L10n.select(.de); sWin.relocalize()
    check("Aktionszeile passt bei 700 pt Fensterbreite einzeilig, DE und EN (Platz \(Int(avail)) pt)",
          widthDE <= avail && widthEN <= avail && enAx.count == 2,
          "DE \(Int(widthDE)) / EN \(Int(widthEN)) pt, EN: \(enAx.joined(separator: " | "))")
    press(sWin.windowForTest, "Superbubble im Finder zeigen")
    press(sWin.windowForTest, "Zugriff erlauben …")
    let sAct = sLog.activate, sFront = sLog.front
    sLog.micDone?(false)   // auch bei Ablehnung zurück nach vorn
    spinUntil { sLog.activate > sAct && sLog.front > sFront }   // Rückruf kommt über die Main-Queue
    check("Einstellungen: Finder zeigt Superbubble; nach dem Mikrofon-Rückruf sofort App + Einstellungsfenster nach vorn",
          sLog.reveal == 1 && sLog.mic == 1 && sLog.activate == sAct + 1 && sLog.front == sFront + 1)
    let sReady = SettingsWindowController(host: FakeHost(), models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { true },
                                          microphoneStatus: { .authorized }, previewEngineFactory: { nil }, system: SetupSysLog().actions)
    sReady.prepareOffscreen(.general)
    check("Nur die Engine fehlt (Entwicklungsbuild): Banner ohne Assistenten-Knopf (der Assistent hätte nichts zu tun)",
          texts(sReady.windowForTest).contains("Einrichtung noch nicht abgeschlossen") && !visibleButtons(sReady.windowForTest).contains { $0.title == "Einrichtung öffnen …" })
    let sLockLog = SetupSysLog()
    let sLocked = SettingsWindowController(host: FakeHost(), models: modelsEmpty, dictionary: dict, locked: true, accessibilityTrusted: { false },
                                           microphoneStatus: { .notDetermined }, previewEngineFactory: { nil }, system: sLockLog.actions)
    sLocked.snapshotMode = true
    sLocked.prepareOffscreen(.general)
    for t in ["Abfrage zeigen", "Systemeinstellungen öffnen …", "Superbubble im Finder zeigen", "Zugriff erlauben …"] { press(sLocked.windowForTest, t) }
    check("Einstellungen im Testlauf: Berechtigungs-Knöpfe lösen nichts aus (auch im Fenster-PNG-Modus)",
          sLockLog.mic + sLockLog.ax + sLockLog.reveal + sLockLog.activate + sLockLog.front == 0 && sLockLog.urls.isEmpty && sLocked.blockedActions == 4)

    sHost.snap.jellySupported = true
    sHost.snap.jellyGlass = true
    sHost.snap.screenCaptureNotice = .requestFailed
    sWin.prepareOffscreen(.appearance)
    for lang in [AppLanguage.de, .en] {
        L10n.select(lang)
        sWin.relocalize()
        sWin.windowForTest?.setContentSize(NSSize(width: 700, height: 560))
        sWin.windowForTest?.contentView?.layoutSubtreeIfNeeded()
        let capButtons = visibleButtons(sWin.windowForTest)
        let settings = capButtons.first { $0.title == L10n.t("Systemeinstellungen öffnen …") }
        let finder = capButtons.first { $0.title == L10n.t("Superbubble im Finder zeigen") }
        let row = settings?.superview as? NSStackView
        let fits = settings.flatMap { left in finder.map { right in
            row != nil && row === right.superview && row?.orientation == .horizontal
                && left.frame.maxX <= right.frame.minX && abs(left.frame.midY - right.frame.midY) < 1
                && left.frame.width >= left.fittingSize.width && right.frame.width >= right.fittingSize.width
                && right.frame.maxX <= (row?.bounds.width ?? 0) && right.frame.maxX <= avail
        } } ?? false
        check("Bildschirmaufnahme: beide Hilfsknöpfe einzeilig bei 700 pt (\(lang.rawValue))", fits,
              "\(NSStringFromRect(settings?.frame ?? .zero)) / \(NSStringFromRect(finder?.frame ?? .zero))")
        let deniedText = lang == .de ? "Superbubble hat keinen Zugriff erhalten." : "Superbubble could not access the screen."
        check("Ablehnung nach Live-Sprachwechsel auf \(lang.rawValue) sichtbar und orange",
              allViews(sWin.windowForTest?.contentView).compactMap { $0 as? NSTextField }.contains {
                  !$0.isHiddenOrHasHiddenAncestor && $0.textColor == .systemOrange && $0.stringValue.hasPrefix(deniedText)
              })
    }
    L10n.select(.de)
    sWin.relocalize()
    let reveals = sLog.reveal
    sHost.received.removeAll()
    for title in ["Zugriff erlauben …", "Systemeinstellungen öffnen …", "Superbubble im Finder zeigen"] { press(sWin.windowForTest, title) }
    check("Bildschirmaufnahme: Klicks erreichen getrennt Abfrage, Einstellungen und Finder",
          sHost.received == [.requestScreenCapture, .openScreenCaptureSettings] && sLog.reveal == reveals + 1)
    sHost.snap.screenCaptureNotice = nil
    sHost.snap.screenCaptureGranted = true
    sWin.refresh()
    check("Bei Freigabe verschwinden Hauptknopf und manuelle Hilfe",
          !visibleButtons(sWin.windowForTest).contains { ["Zugriff erlauben …", "Systemeinstellungen öffnen …", "Superbubble im Finder zeigen"].contains($0.title) })
    sHost.snap.captureLiveState = .failed("Test")
    sWin.refresh()
    check("Bei Streamfehler bleiben beide Hilfsknöpfe und der Neustart-Hinweis sichtbar",
          Set(visibleButtons(sWin.windowForTest).map(\.title)).isSuperset(of: ["Systemeinstellungen öffnen …", "Superbubble im Finder zeigen"])
          && texts(sWin.windowForTest).contains { $0.contains("bitte Superbubble einmal neu starten") })
    let capLockHost = FakeHost()
    capLockHost.snap.jellyGlass = true
    capLockHost.snap.screenCaptureLocked = true
    let capLocked = SettingsWindowController(host: capLockHost, models: modelsReady, dictionary: dict, locked: true,
                                            accessibilityTrusted: { false }, microphoneStatus: { .denied },
                                            previewEngineFactory: { nil }, system: sLockLog.actions)
    capLocked.snapshotMode = true
    capLocked.prepareOffscreen(.appearance)
    let lockedCaptureButtons = visibleButtons(capLocked.windowForTest).filter {
        ["Zugriff erlauben …", "Systemeinstellungen öffnen …", "Superbubble im Finder zeigen"].contains($0.title)
    }
    lockedCaptureButtons.forEach { $0.performClick(nil) }
    check("Fenster-PNG: alle drei Bildschirmaufnahme-Knöpfe sichtbar und gesperrt, kein Finder oder Systemzugriff",
          lockedCaptureButtons.count == 3 && lockedCaptureButtons.allSatisfy { !$0.isEnabled }
          && capLockHost.received.isEmpty && sLockLog.urls.isEmpty && sLockLog.reveal == 0)

    // Menüleiste: eigener Eintrag „Einrichtung abschließen …“ nur bei offener Einrichtung
    let obActions = MenuActions()
    var obFired = 0
    obActions.openOnboarding = { obFired += 1 }
    var ost = AppMenus.StatusState(); ost.needsSetup = true; ost.setupStepsOpen = true
    let om = AppMenus.statusMenu(ost, actions: obActions)
    if let item = om.items.first(where: { $0.title == "⚠️ Einrichtung abschließen …" }) { _ = item.target?.perform(item.action!, with: item) }
    var engOnly = AppMenus.StatusState(); engOnly.needsSetup = true
    check("Menü: „⚠️ Einrichtung abschließen …“ öffnet den Assistenten, „Einstellungen …“ bleibt schlicht; nur Engine fehlt -> alter Hinweis",
          obFired == 1 && titles(om).contains("Einstellungen …") && !titles(om).contains("⚠️ Einstellungen (Einrichtung nötig) …")
          && !titles(AppMenus.statusMenu(engOnly, actions: obActions)).contains("⚠️ Einrichtung abschließen …")
          && titles(AppMenus.statusMenu(engOnly, actions: obActions)).contains("⚠️ Einstellungen (Einrichtung nötig) …")
          && !titles(AppMenus.statusMenu(AppMenus.StatusState(), actions: obActions)).contains("⚠️ Einrichtung abschließen …"))

    AppMenus.populateStatusMenu(om, state: AppMenus.StatusState(), actions: obActions)
    check("Dasselbe Menü verliert nach abgeschlossener Einrichtung die Warnung und behält alle regulären Einträge",
          !titles(om).contains { $0.contains("⚠️") } && titles(om) == titles(AppMenus.statusMenu(AppMenus.StatusState(), actions: obActions)))

    // Zweitstart & Erststart (Quelltext der App)
    let mainB3 = code("main.swift"), appB3 = code("AppDelegate.swift")
    let menuHooks = appB3.components(separatedBy: "func menuNeedsUpdate(_ menu: NSMenu) {").last?.components(separatedBy: "private func figureContextMenu").first ?? ""
    let restart = appB3.components(separatedBy: "private func restartHotkeyIfNewlyTrusted() {").last?.components(separatedBy: "\n    }").first ?? ""
    check("Menü-Delegate befüllt beim Update das öffnende Menü und prüft beim Öffnen den Tasten-Monitor ohne Fenster oder Dialog",
          appB3.contains("statusItem.menu = statusMenu")
          && menuHooks.contains("AppMenus.populateStatusMenu(menu, state: statusMenuState(), actions: menuActions)")
          && menuHooks.contains("func menuWillOpen(_ menu: NSMenu) {\n        guard menu === statusMenu else { return }\n        restartHotkeyIfNewlyTrusted()\n    }")
          && !menuHooks.contains("settingsWindow") && !menuHooks.contains("onboardingWindow") && !menuHooks.contains("requestTrust"))
    check("Tasten-Monitor startet bei neuer Freigabe einmal neu und synchronisiert Escape",
          restart.contains("guard !launchOptions.isTestRun, hotkey.isInstalled, readAccessibilityTrust(), !hotkeyStartedWithTrust")
          && restart.contains("hotkeyStartedWithTrust = true\n        hotkey.stop()\n        hotkey.start()\n        updateEscapeCapture()")
          && !restart.contains("requestTrust"))
    let post = mainB3.range(of: "DistributedNotificationCenter.default().postNotificationName(LabIdentity.reopenNotification, object: nil, userInfo: nil, deliverImmediately: true)")
    let gate = mainB3.range(of: "if !options.isTestRun {\n        DistributedNotificationCenter")
    let exit65 = mainB3.range(of: "exit(65)")
    check("Zweitstart-Konstante: com.m01n.superbubble.reopen", LabIdentity.reopenNotification.rawValue == "com.m01n.superbubble.reopen")
    check("main.swift: zweite Instanz weckt die laufende (verteilte Mitteilung, sofort zugestellt + activate) nur außerhalb von Testläufen, Exit 65 bleibt",
          post != nil && gate != nil && exit65 != nil && post!.lowerBound < exit65!.lowerBound
          && mainB3.contains("running.activate(options: .activateAllWindows)") && !mainB3.contains("IgnoringOtherApps")
          && mainB3.contains("running.activate(from: NSRunningApplication.current, options: [.activateAllWindows])"))
    check("main.swift: nur isolierte Testläufe (Grafik- oder Fenstertest mit eigenem --daten) dürfen neben einer laufenden Superbubble starten",
          mainB3.contains("let isolatedTestRun = options.isIsolatedParallelTest"))
    check("AppDelegate: Reopen + Weckruf-Beobachter (nur ohne Testlauf, beim Beenden abgemeldet) -> bringToFrontOrOpenWindow",
          appB3.contains("func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {\n        bringToFrontOrOpenWindow()")
          && appB3.contains("if !launchOptions.isTestRun {\n            reopenObserver = DistributedNotificationCenter.default().addObserver(forName: LabIdentity.reopenNotification")
          && appB3.contains("DistributedNotificationCenter.default().removeObserver(o)")
          && appB3.contains("func bringToFrontOrOpenWindow() {\n        guard !launchOptions.isTestRun else { return }"))
    check("Erststart: bei offenen Schritten der Assistent statt des großen Einstellungsfensters (nie im Testlauf)",
          appB3.contains("} else if !launchOptions.noSetup, !launchOptions.isTestRun, onboardingStepsOpen {")
          && appB3.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.onboardingWindow.show() }")
          && appB3.contains("system: launchOptions.isTestRun ? .inert : .live"))
    check("Assistent nutzt nie NSPasteboard.general", !code("OnboardingWindowController.swift").contains("NSPasteboard.general"))
}

// MARK: L. Nachbesserung B3 (Review-Mängel 1–5; Mangel 6 prüft tools/pfadcheck)
print("— L. Nachbesserung B3 —")
do {
    // Mangel 1: Fenstertest-Instanz (echter AppDelegate) bietet kein Diktat an, Handler gesperrt
    let adDir = work.appendingPathComponent("appdelegate-fenstertest", isDirectory: true)
    try? FileManager.default.createDirectory(at: adDir, withIntermediateDirectories: true)
    let savedOverride = LabIdentity.supportDirOverride
    LabIdentity.supportDirOverride = adDir
    let winOpts = LaunchOptions.parse(["x", "--fenstertest", "--daten", adDir.path])
    let winApp = AppDelegate(options: winOpts)
    _ = winApp.perform(.requestScreenCapture)
    let captureDiagnostics = winApp.writeDiagnostics(tag: "menucheck").flatMap { try? Data(contentsOf: $0) }
        .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    check("Testlauf-Diagnose nach gesperrtem Klick: Freigabe und Anfrage jeweils false",
          captureDiagnostics?["screenCaptureGranted"] as? Bool == false && captureDiagnostics?["screenCaptureRequested"] as? Bool == false)
    let winMenu = winApp.testOnlyStatusMenu()
    winMenu.addItem(withTitle: "Veralteter Eintrag", action: nil, keyEquivalent: "")
    winMenu.delegate?.menuNeedsUpdate?(winMenu)
    winMenu.delegate?.menuWillOpen?(winMenu)
    check("Das Statusmenü verwendet seinen Delegate und ersetzt beim Update die veralteten Einträge",
          winMenu.delegate === winApp && !titles(winMenu).contains("Veralteter Eintrag"))
    let otherMenu = NSMenu()
    winApp.menuNeedsUpdate(otherMenu)
    check("Der Statusmenü-Delegate lässt ein fremdes Menü unverändert", otherMenu.items.isEmpty)
    let startItem = winMenu.items.first { $0.title == "Diktat starten" }
    winApp.testOnlyToggleDictationFromMenu()
    check("Mangel 1: Fenstertest-AppDelegate: kein (aktives) „Diktat starten“, eigenes gesperrtes Menü, Handler startet nichts",
          startItem == nil && titles(winMenu) == ["Superbubble · Fenstertest", "Kein Diktat, keine Einstellungen in dieser Instanz", "—", "Fenstertest beenden"]
          && winApp.dictationIdleForTest, titles(winMenu).joined(separator: " / "))
    let grafApp = AppDelegate(options: LaunchOptions.parse(["x", "--grafiktest", "--daten", adDir.path]))
    check("Mangel 1: Grafiktest-Menü unverändert gesperrt", titles(grafApp.testOnlyStatusMenu()).first == "Superbubble · stummer Grafiktest")

    // Mangel 3: „Anmeldeobjekte öffnen“ ist keine reine Anzeige mehr; Fenster- und App-Schleuse blockieren im Testlauf
    let lockedWinLI = SettingsWindowController(host: FakeHost(), models: modelsReady, dictionary: dict, locked: true, accessibilityTrusted: { true },
                                               microphoneStatus: { .authorized }, previewEngineFactory: { nil }, system: SetupSysLog().actions)
    let liHost = FakeHost()
    let openWinLI = SettingsWindowController(host: liHost, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { true },
                                             microphoneStatus: { .authorized }, previewEngineFactory: { nil }, system: SetupSysLog().actions)
    let blockedByWindow = !lockedWinLI.send(.openLoginItems) && lockedWinLI.blockedActions == 1
    let reply = winApp.perform(.openLoginItems)
    check("Mangel 3: openLoginItems.isReadOnly == false; gesperrtes Fenster blockt, Testlauf-App blockt (0 echte Aufrufe)",
          !SettingsAction.openLoginItems.isReadOnly && blockedByWindow && reply == "Testlauf – gesperrt" && winApp.loginItemsSettingsOpened == 0
          && openWinLI.send(.openLoginItems) && liHost.received == [.openLoginItems],
          "Antwort \(reply ?? "nil"), Aufrufe \(winApp.loginItemsSettingsOpened)")
    let adCode = code("AppDelegate.swift")
    check("Mangel 3: openLoginItemsSettings() hat eine eigene dritte Sperre vor ServiceManagement",
          adCode.contains("guard !launchOptions.isTestRun, !settingsLocked, !launchAtLogin.restricted else { return }\n        loginItemsSettingsOpened += 1\n        SMAppService.openSystemSettingsLoginItems()"))
    LabIdentity.supportDirOverride = savedOverride

    // Mangel 2: sich ausschließende Testmodi
    let sepL = work.appendingPathComponent("getrennt-l").path
    func modeProblem(_ a: [String]) -> String? { LaunchOptions.parse(["x"] + a).isolationProblem(protected: pSB, alsoProtected: [pLab, pOrig]) }
    let mixProblem = modeProblem(["--fenstertest", "--modelltest", "0", "--daten", sepL])
    check("Mangel 2: --fenstertest + --modelltest wird abgewiesen (klare Meldung), auch Grafik + Fenster, Diktat + Fenster",
          mixProblem?.contains("schließen sich aus") == true && mixProblem?.contains("--fenstertest + --modelltest") == true
          && modeProblem(["--grafiktest", "--fenstertest", "--daten", sepL]) != nil
          && modeProblem(["--fenstertest", "--transkribiere", "a.wav", "--daten", sepL]) != nil
          && modeProblem(["--fenstertest", "--daten", sepL]) == nil, mixProblem ?? "keine Meldung")
    check("Mangel 2: Einzelinstanz-Ausnahme nur für genau einen reinen Grafik- ODER Fenstertest mit eigenem --daten",
          LaunchOptions.parse(["x", "--fenstertest", "--daten", sepL]).isIsolatedParallelTest
          && LaunchOptions.parse(["x", "--grafiktest", "--daten", sepL]).isIsolatedParallelTest
          && !LaunchOptions.parse(["x", "--fenstertest", "--modelltest", "0", "--daten", sepL]).isIsolatedParallelTest
          && !LaunchOptions.parse(["x", "--grafiktest", "--fenstertest", "--daten", sepL]).isIsolatedParallelTest
          && !LaunchOptions.parse(["x", "--fenstertest"]).isIsolatedParallelTest
          && !LaunchOptions.parse(["x", "--modelltest", "0", "--daten", sepL]).isIsolatedParallelTest)

    // Mangel 4 + 5: echter Assistent, Klick auf „Bedienungshilfen freigeben“ (inert), Layout und Sprache des Hinweises
    let lLog = SetupSysLog()
    let obL4 = OnboardingWindowController(host: FakeHost(), models: modelsReady, locked: false, hasModel: { true }, microphoneStatus: { .authorized },
                                          accessibilityTrusted: { false }, engineAvailable: { true }, system: lLog.actions, openSettings: { _ in })
    obL4.prepareOffscreen()
    obL4.windowForTest?.appearance = NSAppearance(named: .aqua)
    let before = obL4.layoutCheckForTest()
    let clicked = press(obL4.windowForTest, "Bedienungshilfen freigeben")
    let afterDE = obL4.layoutCheckForTest()
    let deNotice = texts(obL4.windowForTest).contains("macOS trägt Superbubble jetzt in die Liste ein. Dort den Schalter bei „Superbubble“ einschalten.")
    func saveBeleg(_ name: String) -> Bool {
        guard let w = obL4.windowForTest, let rep = WindowTest.render(w) else { return false }
        return WindowTest.writePNG(rep, to: work.appendingPathComponent(name), root: work)
    }
    let pngDE = saveBeleg("beleg-nach-klick-de.png")
    check("Mangel 4: Klick auf „Bedienungshilfen freigeben“ (inert): Kopf bleibt 40 pt unter dem Rand, alles inkl. „Später“ im Fenster (DE)",
          clicked && lLog.ax == 1 && before.ok && afterDE.ok && before.headerTop == afterDE.headerTop, "vorher: \(before.detail) | nachher: \(afterDE.detail)")
    L10n.select(.en); obL4.relocalize()
    let afterEN = obL4.layoutCheckForTest()
    let enTexts = texts(obL4.windowForTest)
    let pngEN = saveBeleg("beleg-nach-klick-en.png")
    check("Mangel 4: dasselbe auf Englisch (nach Sprachwechsel)", afterEN.ok, afterEN.detail)
    check("Mangel 5: sichtbarer Freigabehinweis wechselt DE -> EN (kein deutscher Rest)",
          deNotice && obL4.accessibilityNotice == .promptRequested
          && enTexts.contains("macOS is adding Superbubble to the list now. Turn on the switch next to “Superbubble” there.")
          && !enTexts.contains { $0.contains("macOS trägt") })
    press(obL4.windowForTest, "Open System Settings…")   // längster Hinweis auf Englisch
    let afterENLong = obL4.layoutCheckForTest()
    check("Mangel 4: längster Hinweis (Systemeinstellungen geöffnet) auf Englisch passt ebenfalls",
          afterENLong.ok && obL4.accessibilityNotice == .settingsOpened
          && enTexts.count > 0 && texts(obL4.windowForTest).contains("System Settings opened: turn on “Superbubble”. Superbubble continues on its own afterwards."),
          afterENLong.detail)
    L10n.select(.de); obL4.relocalize()
    let backDE = texts(obL4.windowForTest).contains("Systemeinstellungen geöffnet: „Superbubble“ einschalten. Superbubble geht danach von selbst weiter.")
    let afterDELong = obL4.layoutCheckForTest()
    check("Mangel 5: und zurück auf Deutsch; Mangel 4: längster deutscher Hinweis passt", backDE && afterDELong.ok, afterDELong.detail)
    // Alle Schritte (DE + EN) passen ins feste Fenster
    var stepLayouts: [String] = []
    for lang in [AppLanguage.de, .en] {
        L10n.select(lang)
        for (hm, mic, tr) in [(false, AVAuthorizationStatus.notDetermined, false), (true, .denied, false), (true, .authorized, false), (true, .authorized, true)] {
            let o = OnboardingWindowController(host: FakeHost(), models: modelsEmpty, locked: false, hasModel: { hm }, microphoneStatus: { mic },
                                               accessibilityTrusted: { tr }, engineAvailable: { true }, system: SetupSysLog().actions, openSettings: { _ in })
            o.prepareOffscreen()
            let r = o.layoutCheckForTest()
            if !r.ok { stepLayouts.append("\(lang.rawValue)/\(o.displayedStep.slug): \(r.detail)") }
        }
    }
    L10n.select(.de)
    check("Mangel 4: alle vier Schritte in DE und EN ohne Überlappung im festen Fenster 560×515", stepLayouts.isEmpty, stepLayouts.joined(separator: " | "))
    check("Beleg-PNGs nach dem Klick (2×) geschrieben", pngDE && pngEN, work.appendingPathComponent("beleg-nach-klick-{de,en}.png").path)
}

check("Testlauf fordert ausschließlich eine eigene Zwischenablage an", code("PasteService.swift").contains("testRun ? NSPasteboard.withUniqueName() : NSPasteboard.general"))
print(fails == 0 ? "Menüs & Einstellungen: alle \(total) Prüfungen bestanden" : "Menüs & Einstellungen: \(fails) von \(total) Prüfungen NICHT bestanden")
do {
    let board = TestRunIsolation.pasteboard(testRun: true)
    defer { board.releaseGlobally() }
    let hs = HistoryStore(supportDir: work.appendingPathComponent("d1-suche"))
    let wav = hs.newRecordingURL(id: "failed")
    try! Data().write(to: wav)
    let day = Date(timeIntervalSince1970: 1_700_000_000)
    for (id, text, note) in [("old", "needle", ""), ("failed", "", "notiz"), ("new", "recent", "")] {
        hs.add(HistoryEntry(id: id, timestamp: day, durationSeconds: 1, processingMs: 10, text: text,
                            wavFile: note.isEmpty ? nil : wav.lastPathComponent, status: note.isEmpty ? .ok : .failed, note: note))
    }
    var retryID: String?
    let hw = HistoryWindowController(history: hs, pasteboard: board) { retryID = $0 }
    hw.prepareOffscreenForTest()
    func views() -> [NSView] { allViews(hw.contentViewForTest) }
    let field = views().compactMap { $0 as? NSSearchField }.first!
    func search(_ value: String) {
        field.stringValue = value
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
    }
    func click(_ title: String) {
        let b = views().compactMap { $0 as? NSButton }.first { $0.title == title }
        if let b { _ = b.sendAction(b.action, to: b.target) }
    }
    search("NEEDLE"); click("Kopieren")
    check("Suche: kopiert Treffer mit echter ID", board.string(forType: .string) == "needle")
    click("Löschen")
    check("Suche: löscht nur den Treffer", hs.entry(id: "old") == nil && hs.entries.count == 2)
    search("notiz"); click("Erneut transkribieren")
    check("Suche über Fehlernotiz: Retry mit echter ID", retryID == "failed")
    search("unbekannt")
    check("Leere Trefferanzeige", views().compactMap { ($0 as? NSTextField)?.stringValue }.contains("Keine Treffer"))
    search(HistoryWindowController.makeDateFormatter().string(from: day))
    check("Datumsfilter", views().compactMap { ($0 as? NSTextField)?.stringValue }.contains("2 von 2 Diktaten"))
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                                 context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3)!
    check("⌘F fokussiert Suche", hw.windowForTest?.performKeyEquivalent(with: event) == true && field.currentEditor() != nil)
    var state = AppMenus.StatusState()
    state.hasLastDictation = true
    let target = MenuActions()
    var calls = [String]()
    target.copyLast = { calls.append("copy") }
    target.repasteLast = { calls.append("paste") }
    let menu = AppMenus.statusMenu(state, actions: target)
    for title in ["Letztes Diktat kopieren", "Letztes Diktat erneut einfügen"] {
        if let item = menu.item(withTitle: title), let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
    }
    check("Beide Menüaktionen für letztes Diktat", calls == ["copy", "paste"])

    openWin.prepareOffscreen(.dictionary)
    let fields = allViews(openWin.windowForTest?.contentView).compactMap { $0 as? NSTextField }
    if let field = fields.first(where: { $0.placeholderString == L10n.t("Ersetzen durch") }),
       let window = openWin.windowForTest {
        field.selectText(nil)
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertText("Zeile 1", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            let inserted = openWin.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
            editor.insertText("Zeile 2", replacementRange: editor.selectedRange())
            window.makeFirstResponder(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            let origin = fields.first { $0.placeholderString == L10n.t("Erkannt") }
            check("Echter Feldeditor: Zeilenumbruch, Entwurf und mitwachsende Zeilenhöhe", inserted && field.stringValue == "Zeile 1\nZeile 2"
                  && field.frame.height > (origin?.frame.height ?? field.frame.height) && openWin.dictionaryDirty)
        } else { check("Feldeditor verfügbar", false) }
    } else { check("Mehrzeilenfeld verfügbar", false) }
    host.snap.microphoneUID = "gone"; host.snap.microphoneName = "Test USB"
    openWin.prepareForShow(.general)
    for language in [AppLanguage.de, .en] {
        L10n.select(language); openWin.relocalize()
        let content = allViews(openWin.windowForTest?.contentView)
        let labels = content.compactMap { ($0 as? NSTextField)?.stringValue }
        let buttons = content.compactMap { $0 as? NSButton }
        check("D1-Controls \(language)", ["Füllwörter entfernen", "Töne abspielen", "Diktiermodus", "Medien beim Diktieren stummschalten"]
                .allSatisfy { labels.contains(L10n.t($0)) } && buttons.contains { $0.title == L10n.t("Probehören") }
                && buttons.contains { $0.title == L10n.t("Eigenes Kürzel aufnehmen …") }
                && buttons.compactMap { $0 as? NSPopUpButton }.contains { $0.title == L10n.f("%@ (nicht angeschlossen · Systemstandard)", "Test USB") })
    }
    L10n.select(.de)
}
// MARK: M. Eigene Farbe (Farb-ID 6): Farbwähler, Sperre, Drosselung, Menüleisten-Icon
print("— M. Eigene Farbe —")
do {
    func swatches(_ w: SettingsWindowController) -> [ColorSwatchView] { allViews(w.windowForTest?.contentView).compactMap { $0 as? ColorSwatchView } }
    // 1. Gesperrt (Testlauf): Klick zählt nur, kein Farbwähler, nichts an die App
    let lh = FakeHost()
    let lw = SettingsWindowController(host: lh, models: modelsReady, dictionary: dict, locked: true, accessibilityTrusted: { true },
                                      microphoneStatus: { .authorized }, previewEngineFactory: { nil })
    lw.prepareOffscreen(.appearance)
    let lCustom = swatches(lw).first { $0.isCustom }
    let panelBefore = NSColorPanel.sharedColorPanelExists
    lCustom?.onClick?(CustomBubbleColor.colorId)
    lw.colorPanelChanged(NSColorPanel.shared)   // auch ein (fremd ausgelöstes) Farbwähler-Ereignis wird ignoriert
    check("Gesperrt: Klick auf „Eigene Farbe“ öffnet keinen Farbwähler und erreicht die App nicht (blockedActions)",
          !panelBefore && lCustom != nil && lw.blockedActions == 1 && lw.colorPanelOpens == 0 && !lw.colorPanelTargetsUs
          && lh.received.isEmpty && lw.customColorsSentForTest == 0, "abgefangen \(lw.blockedActions)")
    if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.orderOut(nil) }

    // 2. Normalbetrieb mit App-Ersatz (speichert wie die App und frischt bei festen Farben das Fenster auf)
    let engine = FigurePreviewEngine.make(shaderSource: shaderSource)
    let h = FakeHost()
    let w = SettingsWindowController(host: h, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { true },
                                     microphoneStatus: { .authorized }, previewEngineFactory: { engine })
    h.onPerform = { [weak w] a in
        switch a {
        case .color(let id): h.snap.colorId = id; w?.refresh()
        case .figureStyle(let style): h.snap.figureStyle = style; w?.refresh()
        case .customColor(let c): h.snap.customColor = c; h.snap.colorId = CustomBubbleColor.colorId   // wie die App: kein Neuaufbau
        default: break
        }
        return nil
    }
    w.previewRequiresVisibleWindow = false
    w.prepareOffscreen(.appearance)
    // Shader der eigenen Farbe übersetzen im Hintergrund; das Porträt kommt danach über den Hauptthread-Rückruf.
    let until = Date().addingTimeInterval(8)
    while (swatches(w).first { $0.isCustom }?.portrait == nil) && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    let sw = swatches(w), custom = sw.first { $0.isCustom }, cobalt = sw.first { $0.colorId == 1 }
    let classic = allViews(w.windowForTest?.contentView).compactMap { $0 as? StyleTileView }.first { $0.style == .classic }
    check("7 Farbfelder, das letzte ist „Eigene Farbe“ mit Farbrad-Hinweis und Metal-Porträt (nach Hintergrund-Übersetzung)",
          sw.count == 7 && sw.last?.isCustom == true && custom?.portrait != nil && custom?.toolTip == "Eigene Farbe frei wählen (öffnet den Farbwähler)")
    custom?.onClick?(CustomBubbleColor.colorId)
    let panel = NSColorPanel.shared
    check("Klick wählt Farb-ID 6 und öffnet den nativen Farbwähler (ohne Alpha, auf die aktuelle Wunschfarbe gesetzt)",
          h.received.last == .color(6) && w.colorPanelOpens == 1 && w.colorPanelTargetsUs && panel.isVisible && !panel.showsAlpha
          && CustomBubbleColor(color: panel.color) == .standard && w.previewController?.colorId == 6)
    check("Fünf 3D-Kacheln verwenden den Ausschnitt aus 0.4.9",
          FigureStyle.sculptedStyles.count == 5 && FigureStyle.sculptedStyles.allSatisfy { FlatMotif.thumbnailCrop($0) == 0.56 })
    // Ziehen im Farbwähler: 60 Zwischenwerte in einem Rutsch -> sofort einer, dann gedrosselt, der letzte kommt an
    let sentBefore = w.customColorsSentForTest, rendersBefore = engine?.portraitRenders ?? 0
    let classicBeforeDrag = classic?.thumbnail
    var classicKeptImage = classicBeforeDrag != nil
    var last = CustomBubbleColor.standard
    for k in 0..<60 {
        last = CustomBubbleColor(red: Double(k) / 59, green: 0.3, blue: 1 - Double(k) / 59)
        panel.color = last.nsColor
        w.colorPanelChanged(panel)
        classicKeptImage = classicKeptImage && classic?.thumbnail === classicBeforeDrag
    }
    check("Klassisch-Kachel behält beim Ziehen ihr Bild, bis die neue Miniatur vorliegt", classicKeptImage)
    let immediate = w.customColorsSentForTest - sentBefore
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    let total = w.customColorsSentForTest - sentBefore, renders = (engine?.portraitRenders ?? 0) - rendersBefore
    check("Live-Ziehen gedrosselt: 60 Zwischenwerte -> \(immediate) sofort, \(total) gesamt, letzte Farbe kommt an (App, Vorschau, Feld)",
          immediate == 1 && total == 2 && h.received.last == .customColor(last) && w.previewController?.customColor == last && custom?.customColor == last)
    check("Porträt gedrosselt und gecacht: \(renders) Metal-Rendering(s) für 60 Zwischenwerte, nur das letzte bleibt gemerkt",
          renders >= 1 && renders <= 2 && engine?.portrait(colorId: 6, customColor: last) === custom?.portrait
          && (engine?.portraitRenders ?? 0) == rendersBefore + renders)
    check("Klassisch-Kachel übernimmt die letzte Wunschfarbe mit eigenem Ausschnitt",
          classic?.thumbnail != nil && classic?.thumbnail !== custom?.portrait
          && classic?.thumbnail === engine?.cachedStyleThumbnail(.classic, colorId: 6, customColor: last))
    // Feste Farbe: Farbwähler lösen und schließen
    let rendersBeforeCobalt = engine?.portraitRenders
    cobalt?.onClick?(1)
    check("Wechsel auf eine feste Farbe löst den Farbwähler (Ziel/Aktion) und schließt den von uns geöffneten",
          h.received.last == .color(1) && !w.colorPanelTargetsUs && !panel.isVisible)
    check("Klassisch-Kachel wechselt sofort auf Kobalt aus dem Cache, ohne neuen Metal-Frame",
          classic?.thumbnail != nil && classic?.thumbnail !== cobalt?.portrait
          && classic?.thumbnail === engine?.cachedStyleThumbnail(.classic, colorId: 1, customColor: last)
          && engine?.portraitRenders == rendersBeforeCobalt && w.styleThumbDiagnostics.mainRenders == 0)
    let roundedHead = classic?.thumbnail.map { image in
        let pixels = NSBitmapImageRep(cgImage: image)
        func coveredWidth(at y: Int) -> Int {
            (0..<pixels.pixelsWide).count { x in (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
        }
        guard let crown = (0..<pixels.pixelsHigh).first(where: { coveredWidth(at: $0) > 0 }) else { return false }
        let shoulder = min(crown + pixels.pixelsHigh / 8, pixels.pixelsHigh - 1)
        return crown >= pixels.pixelsHigh / 24 && crown < pixels.pixelsHigh / 3
            && coveredWidth(at: crown) < coveredWidth(at: shoulder) / 2
            && coveredWidth(at: shoulder) > pixels.pixelsWide / 3
    } ?? false
    check("Klassisch-Kachel: vollständige Kopfrundung mit transparentem Abstand nach oben", roundedHead)
    // Noch einmal öffnen, dann das Fenster schließen
    custom?.onClick?(CustomBubbleColor.colorId)
    let reopened = panel.isVisible && w.colorPanelTargetsUs && w.colorPanelOpens == 2
    w.windowForTest?.close()
    check("Fenster schließen: Farbwähler gelöst und geschlossen (keine Zombie-Referenz)", reopened && !w.colorPanelTargetsUs && !panel.isVisible)
    // Stilwechsel bei offenem Farbwähler. Echte AppKit-Aktionen, Daten nur im Test-Host.
    w.prepareOffscreen(.appearance)
    let tiles = allViews(w.windowForTest?.contentView).compactMap { $0 as? StyleTileView }
    let fields = swatches(w)
    fields.first(where: { $0.isCustom })?.onClick?(6)
    var stylesOK = tiles.count == 8 && fields.count == 7 && panel.isVisible && w.colorPanelTargetsUs
    let choice = h.snap.customColor
    for style in FigureStyle.flatStyles + FigureStyle.sculptedStyles + [.classic] {
        let pressed = tiles.first(where: { $0.style == style })?.accessibilityPerformPress() == true
        let enabled = !style.hasOwnColors
        let selected = tiles.filter { $0.isSelected }.map { $0.style }
        let count = h.received.count
        for field in fields {
            if field.isEnabled != enabled || field.isAccessibilityEnabled() != enabled || field.acceptsFirstResponder != (enabled && app.isFullKeyboardAccessEnabled) { stylesOK = false }
            if !enabled {
                if field.accessibilityPerformPress() { stylesOK = false }
                field.onClick?(field.colorId)
            }
        }
        if !enabled { w.colorPanelChanged(panel) }
        stylesOK = stylesOK && pressed && selected == [style] && !panel.isVisible && !w.colorPanelTargetsUs
            && count == h.received.count && h.snap.colorId == 6 && h.snap.customColor == choice
    }
    check("Acht Kacheln wählbar, 2D sperrt alle sieben Farben samt Tastatur und Bedienungshilfen, löst den Farbwähler und erhält die Wunschfarbe", stylesOK)
    check("Zurück zu Klassisch: Farbwahl wieder aktiv", fields.first(where: { $0.colorId == 1 })?.accessibilityPerformPress() == true && h.snap.colorId == 1)
    w.windowForTest?.close()
    // Zweiter echter Empfänger desselben Farbwählers (eigene Konfiguration), Wiederherstellung und Fremdübernahme
    final class Receiver: NSObject { var hits = 0; @objc func took(_ s: Any?) { hits += 1 } }
    func panelTarget() -> AnyObject? { panel.perform(NSSelectorFromString("target"))?.takeUnretainedValue() }
    func panelAction() -> Selector? {
        typealias G = @convention(c) (AnyObject, Selector) -> Selector?
        return panel.method(for: NSSelectorFromString("action")).map { unsafeBitCast($0, to: G.self)(panel, NSSelectorFromString("action")) } ?? nil
    }
    /// Was der Farbwähler bei einer Farbwahl tut: Aktion an das aktuell gebundene Ziel senden.
    func fire() { if let a = panelAction() { NSApp.sendAction(a, to: panelTarget(), from: panel) } }
    func bind(_ r: Receiver, alpha: Bool, continuous: Bool) {
        panel.setTarget(r); panel.setAction(#selector(Receiver.took(_:))); panel.showsAlpha = alpha; panel.isContinuous = continuous
    }
    let other = Receiver()
    bind(other, alpha: true, continuous: false)
    panel.orderFront(nil)
    fire(); fire()
    let w2 = SettingsWindowController(host: h, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { true },
                                      microphoneStatus: { .authorized }, previewEngineFactory: { nil })
    w2.prepareOffscreen(.appearance)
    swatches(w2).first { $0.isCustom }?.onClick?(6)
    let sent2 = w2.customColorsSentForTest
    panel.color = NSColor(srgbRed: 0.1, green: 0.8, blue: 0.4, alpha: 1)   // neue Farbe (dieselbe verwirft die Drosselung)
    fire()   // geht jetzt an uns, nicht an den anderen Empfänger
    let duringOK = other.hits == 2 && w2.customColorsSentForTest == sent2 + 1 && !panel.showsAlpha && panel.isContinuous && !w2.colorPanelOpenedByUs
    swatches(w2).first { $0.colorId == 3 }?.onClick?(3)
    fire()
    check("Schon offener Farbwähler mit zweitem Empfänger: nach Lava wieder dessen Ziel/Aktion, showsAlpha true, isContinuous false, bleibt offen",
          duringOK && other.hits == 3 && panelTarget() === other && panelAction() == #selector(Receiver.took(_:)) && panel.showsAlpha
          && !panel.isContinuous && panel.isVisible && !w2.colorPanelTargetsUs,
          "während \(duringOK), Treffer \(other.hits), Ziel \(panelTarget() === other), Aktion \(panelAction().map(NSStringFromSelector) ?? "nil"), Alpha \(panel.showsAlpha), stetig \(panel.isContinuous), sichtbar \(panel.isVisible), uns \(w2.colorPanelTargetsUs)")
    // Fremdübernahme während wir verbunden sind: danach fassen wir nichts an (weder Bindung noch Konfiguration noch Sichtbarkeit)
    panel.orderOut(nil)
    swatches(w2).first { $0.isCustom }?.onClick?(6)
    let thief = Receiver()
    bind(thief, alpha: true, continuous: false)
    swatches(w2).first { $0.colorId == 3 }?.onClick?(3)
    w2.windowForTest?.close()
    fire()
    check("Fremdübernahme: Preset-Wechsel und Fenster schließen lassen den neuen Empfänger, Alpha/stetig und Sichtbarkeit unberührt",
          thief.hits == 1 && panelTarget() === thief && panel.showsAlpha && !panel.isContinuous && panel.isVisible && other.hits == 3)
    // deinit: ein freigegebenes Fenster gibt den Farbwähler an den Vorbesitzer zurück und schließt nur, was es geöffnet hat
    panel.orderOut(nil)
    bind(other, alpha: true, continuous: false)
    weak var gone: SettingsWindowController?
    autoreleasepool {
        let w3 = SettingsWindowController(host: h, models: modelsReady, dictionary: dict, locked: false, accessibilityTrusted: { true },
                                          microphoneStatus: { .authorized }, previewEngineFactory: { nil })
        gone = w3
        w3.prepareOffscreen(.appearance)
        swatches(w3).first { $0.isCustom }?.onClick?(6)
        w3.windowForTest?.delegate = nil   // nur den Controller freigeben (kein windowWillClose)
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    check("deinit: Farbwähler zurück an den Vorbesitzer (Ziel, Aktion, Alpha, stetig) und wieder geschlossen",
          gone == nil && panelTarget() === other && panelAction() == #selector(Receiver.took(_:)) && panel.showsAlpha && !panel.isContinuous && !panel.isVisible,
          "freigegeben \(gone == nil), Ziel \(panelTarget() === other), Aktion \(panelAction().map(NSStringFromSelector) ?? "nil"), Alpha \(panel.showsAlpha), stetig \(panel.isContinuous), sichtbar \(panel.isVisible)")
    panel.setTarget(nil); panel.setAction(nil); panel.showsAlpha = false; panel.isContinuous = true

    // Erster direkter Aufruf darf weder Fokus noch Leertaste an das erste Farbfeld geben.
    for navigation in [false, true] {
        let testApp = app as! MenuTestApplication
        testApp.keyboardNavigation = navigation
        defer { testApp.keyboardNavigation = nil }
        let host = FakeHost()
        host.snap.colorId = 5
        var system = SetupSystemActions.inert
        system.orderFront = { $0.alphaValue = 0; $0.orderBack(nil) }
        let settings = SettingsWindowController(host: host, models: modelsReady, dictionary: dict, locked: false,
                                                accessibilityTrusted: { true }, microphoneStatus: { .authorized },
                                                previewEngineFactory: { nil }, system: system)
        host.onPerform = { [weak host, weak settings] action in
            if case .color(let id) = action { host?.snap.colorId = id; settings?.refresh() }
            return nil
        }
        settings.show(.appearance)
        guard let win = settings.windowForTest, let fields = settings.swatchGridForTest?.swatches,
              let lava = fields.first(where: { $0.colorId == 3 }) else {
            check("Farbfelder beim Direktaufruf", false); continue
        }
        defer { win.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        let initial = win.firstResponder
        let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                    windowNumber: win.windowNumber, context: nil, characters: " ",
                                    charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
        if initial is ColorSwatchView { win.sendEvent(space) }
        let mode = navigation ? "an" : "aus"
        check("Tastaturnavigation \(mode): direkter Aufruf lässt Farbfelder und Himbeere in Ruhe",
              !(initial is ColorSwatchView) && host.snap.colorId == 5 && win.isVisible,
              "Fokus \(String(describing: initial.map { type(of: $0) }))")
        let eligible = fields.allSatisfy { $0.acceptsFirstResponder == navigation && $0.canBecomeKeyView == navigation }
        var reached = false
        for _ in 0..<32 {
            win.selectNextKeyView(nil)
            if win.firstResponder is ColorSwatchView { reached = true; break }
        }
        check("Tastaturnavigation \(mode): Farbfelder nur bei eingeschalteter Navigation per Tab erreichbar",
              eligible && reached == navigation, "Fokusberechtigung korrekt \(eligible), per Tab erreicht \(reached)")
        if navigation {
            let focus = win.makeFirstResponder(lava)
            win.sendEvent(space)
            check("Fokus mit nativer Ringmaske und Leertaste wählt Lava",
                  focus && win.firstResponder === lava && lava.focusRingType == .exterior &&
                  lava.focusRingMaskBounds.contains(lava.circleRect) && host.snap.colorId == 3)
        } else {
            win.makeFirstResponder(lava)
            let refused = win.firstResponder !== lava
            let pressed = lava.accessibilityPerformPress()
            check("Tastaturnavigation aus: kein direkter Fokus, Bedienungshilfen können Lava wählen",
                  refused && pressed && host.snap.colorId == 3, "Fokus abgelehnt \(refused), AXPress \(pressed)")
        }
        host.snap.figureStyle = .echo
        settings.refresh()
        check("Tastaturnavigation \(mode): 2D entfernt den Farbfokus und sperrt auch AXPress",
              !(win.firstResponder is ColorSwatchView) && !lava.canBecomeKeyView && !lava.accessibilityPerformPress())
        host.snap.figureStyle = .neonGel
        settings.select(.general)
        settings.select(.appearance)
        var viaSidebar = false
        for _ in 0..<32 {
            win.selectNextKeyView(nil)
            if win.firstResponder is ColorSwatchView { viaSidebar = true; break }
        }
        check("Tastaturnavigation \(mode): Tab nach Wechsel über die Seitenleiste", viaSidebar == navigation)
    }

    // Vollständiger Farbhinweis im offenen Fenster, auch nach erneutem Einblenden und Größenwechsel.
    for lang in [AppLanguage.de, .en] {
        L10n.select(lang)
        let host = FakeHost()
        let settings = SettingsWindowController(host: host, models: modelsReady, dictionary: dict, locked: false,
                                                accessibilityTrusted: { true }, microphoneStatus: { .authorized }, previewEngineFactory: { nil })
        host.onPerform = { [weak host, weak settings] action in
            if case .figureStyle(let style) = action { host?.snap.figureStyle = style; settings?.refresh() }
            return nil
        }
        settings.prepareOffscreen(.appearance)
        guard let win = settings.windowForTest, let hint = settings.colorHintForTest else {
            check("Farbhinweis vorhanden", false); continue
        }
        let tiles = allViews(win.contentView).compactMap { $0 as? StyleTileView }
        win.orderFront(nil)
        for width in [CGFloat(760), 700, 760] {
            win.setContentSize(NSSize(width: width, height: 560))
            for style in [FigureStyle.afterglow, .classic, .echo] {
                let pressed = tiles.first(where: { $0.style == style })?.accessibilityPerformPress() == true
                RunLoop.main.run(until: Date().addingTimeInterval(0.06))
                win.contentView?.layoutSubtreeIfNeeded()
                var fits = pressed && win.isVisible && hint.isHidden == !style.hasOwnColors
                if style.hasOwnColors {
                    hint.scrollToVisible(hint.bounds)
                    win.contentView?.layoutSubtreeIfNeeded()
                    let space = NSRect(x: 0, y: 0, width: hint.bounds.width, height: 1000)
                    let required = hint.cell?.cellSize(forBounds: space).height ?? 1000
                    let visible = hint.visibleRect.intersection(hint.bounds)
                    fits = fits && hint.window === win && visible.height >= required && visible.width >= hint.bounds.width
                        && hint.stringValue == L10n.t("Die 2D-Stile haben eigene Farben. Deine Farbwahl gilt wieder bei den anderen sechs Stilen.")
                    print("  Hinweis \(lang.rawValue) \(width) \(style.rawValue) Fläche \(hint.bounds.size) sichtbar \(visible.size) benötigt \(required)")
                }
                check("Farbhinweis \(lang.rawValue) \(Int(width)) pt nach Wechsel zu \(style.rawValue) vollständig oder ausgeblendet", fits)
            }
        }
        win.close()
    }

    // 700 pt Mindestbreite und 760 pt Standard, DE und EN: alle 7 Felder samt Ring, Abzeichen und Beschriftung in der Karte
    var layoutReport: [String] = [], layoutOK = true
    for lang in [AppLanguage.de, .en] {
        L10n.select(lang)
        for width in [CGFloat(700), 760] {
            let lw2 = SettingsWindowController(host: FakeHost(), models: modelsReady, dictionary: dict, locked: true, accessibilityTrusted: { true },
                                               microphoneStatus: { .authorized }, previewEngineFactory: { nil })
            lw2.offscreenWidth = width
            lw2.prepareOffscreen(.appearance)
            guard let win = lw2.windowForTest, let grid = lw2.swatchGridForTest, let card = grid.superview?.superview else { layoutOK = false; continue }
            for _ in 0..<3 { win.contentView?.layoutSubtreeIfNeeded() }
            let tiles = allViews(win.contentView).compactMap { $0 as? StyleTileView }
            let fits = tiles.allSatisfy { t in
                let title = t.fittingFont(t.style.label, size: 12, weight: .semibold)
                let sub = t.fittingFont(t.placementText, size: 10.5, weight: .regular)
                let tw = (t.style.label as NSString).size(withAttributes: [.font: title]).width
                let sw = (t.placementText as NSString).size(withAttributes: [.font: sub]).width
                return max(tw, sw) <= t.bounds.width - 4 && t.bounds.contains(t.thumbRect)
            }
            let rows = Dictionary(grouping: tiles, by: { $0.frame.minY })
            let fullGrid = rows.count == 2 && rows.values.allSatisfy { Set($0.map { $0.frame.minX }).count == 4 }
            check("Stilraster \(lang.rawValue) \(Int(width)) pt: acht Kacheln in zwei vollen Reihen, alle Namen und Untertitel passen",
                  tiles.count == 8 && fullGrid && fits,
                  "Kachelbreite \(tiles.first?.bounds.width ?? 0)")
            let s7 = grid.swatches
            let cardRect = card.convert(card.bounds, to: nil), content = win.contentView!.bounds
            var why: [String] = []
            if s7.count != 7 { why.append("Anzahl") }
            if abs(win.frame.width - width) >= 0.5 { why.append("Fensterbreite \(win.frame.width)") }
            if cardRect.maxX > min(content.maxX, win.frame.width) + 0.5 { why.append("Karte") }
            for (i, sw) in s7.enumerated() {
                let deco = sw.convert(sw.decorationBounds, to: nil), box = sw.convert(sw.bounds, to: nil)
                sw.isSelected = true   // halbfett = breiteste Beschriftung, dazu der Auswahlring
                let label = NSAttributedString(string: sw.name, attributes: [.font: sw.labelFont]).size().width
                if !sw.bounds.contains(sw.decorationBounds) { why.append("Deko\(i) \(sw.decorationBounds)") }
                if label > sw.bounds.width - 1 { why.append("Text\(i) \(label)") }
                if !cardRect.insetBy(dx: 1, dy: 1).contains(deco) || !cardRect.contains(box) { why.append("außerhalb\(i) \(box) Karte \(cardRect)") }
                for other in s7[(i + 1)...] where other.frame.intersects(sw.frame) { why.append("Überlappung\(i)") }
            }
            let ok = why.isEmpty
            if !ok { print("    Layout \(lang.rawValue) \(Int(width)): \(why.prefix(4))") }
            layoutOK = layoutOK && ok && grid.rows == (width >= 760 ? 1 : 2)
            layoutReport.append("\(lang.rawValue) \(Int(width)) pt: \(grid.rows) Zeile(n), Karte bis \(Int(cardRect.maxX)) von \(Int(content.maxX))\(ok ? "" : " FEHLER")")
            lw2.windowForTest?.close()
        }
    }
    L10n.select(.de)
    check("Farbfelder bei 700 pt (4 + 3) und 760 pt (1 Zeile), DE und EN: Ring, Farbrad, Beschriftung vollständig in der Karte, keine Überlappung",
          layoutOK, layoutReport.joined(separator: "; "))

    // Nicht blockierende Bereitschaft (Kaltlauf: veränderte Quelle umgeht den Metal-Cache)
    if let cold = try? BubbleRenderer(device: MTLCreateSystemDefaultDevice()!, shaderSource: shaderSource + "\n// kalt \(UUID().uuidString)\n") {
        var callbackOnMain = false
        let t0 = CFAbsoluteTimeGetCurrent()
        cold.prepareOwnColor { callbackOnMain = Thread.isMainThread }
        let readyNow = cold.ownColorReady
        let queryMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let t1 = CFAbsoluteTimeGetCurrent()
        let frame = FigurePreviewEngine.renderPortrait(renderer: cold, colorId: 6, customColor: .standard)
        let frameMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000
        let fallback = cold.stats.ownColorFallbackFrames
        let end = Date().addingTimeInterval(10)
        while !callbackOnMain && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        let compileMs = cold.stats.ownColorCompileMs
        let after = FigurePreviewEngine.renderPortrait(renderer: cold, colorId: 6, customColor: .standard)
        let changed = frame != nil && after != nil && frame!.dataProvider!.data! as Data != after!.dataProvider!.data! as Data
        check("Kaltlauf: ownColorReady direkt nach prepareOwnColor \(String(format: "%.2f", queryMs)) ms (false), Frame währenddessen "
              + "\(String(format: "%.1f", frameMs)) ms im Rückfall, Übersetzen \(String(format: "%.0f", compileMs)) ms im Hintergrund, Rückruf auf dem Hauptthread",
              !readyNow && queryMs < 5 && fallback >= 1 && compileMs > 50 && callbackOnMain && cold.ownColorReady && changed
              && cold.stats.ownColorFallbackFrames == fallback)
    } else { check("Kaltlauf-Renderer", false) }

    // Boolesche Farb-ID zurückweisen (CFBoolean), echte Zahlen 0…6 annehmen
    let bd = MemoryDefaults()
    bd.set(true, forKey: "colorId")
    let fromDefaults = CustomBubbleColor.validColorId(bd.object(forKey: "colorId"))
    check("Farb-ID: true/false (auch aus Defaults) -> Lava 3, NSNumber 0…6 bleibt, 7 -> 3",
          fromDefaults == 3 && CustomBubbleColor.validColorId(NSNumber(value: true)) == 3 && CustomBubbleColor.validColorId(NSNumber(value: false)) == 3
          && CustomBubbleColor.validColorId(false) == 3 && (0...6).allSatisfy { CustomBubbleColor.validColorId(NSNumber(value: $0)) == $0 }
          && CustomBubbleColor.validColorId(7) == 3)

    // 3. Menüleisten-Icon und Farbfeld-Ersatz
    let violet = StatusIcon.palette(colorId: 6, customColor: .standard)
    let ip = CustomBubbleColor.standard.iconPalette
    let black = CustomBubbleColor(hex: "#000000")!.iconPalette
    check("StatusIcon: Farb-ID 6 aus der Wunschfarbe, feste IDs unverändert, ungültige ID wie Lava, alte Aufrufe ohne neue Parameter",
          violet.mid.isEqual(NSColor(srgbRed: ip.mid.0, green: ip.mid.1, blue: ip.mid.2, alpha: 1))
          && StatusIcon.palette(colorId: 9).mid.isEqual(StatusIcon.palette(colorId: 3).mid)
          && StatusIcon.palette(colorId: 1).mid.isEqual(NSColor(srgbRed: 60 / 255, green: 125 / 255, blue: 250 / 255, alpha: 1))
          && StatusIcon.image(colorId: 3).size == NSSize(width: 18, height: 18) && max(black.mid.0, black.mid.1, black.mid.2) >= 0.449)
    // Beleg: Menüleisten-Icons der Beispiel-Wunschfarben (18 pt @2x, daneben 4-fach) auf heller und dunkler Leiste
    let samples = ["#8B5CF6", "#F472B6", "#38BDF8", "#3B0764", "#1E1B4B", "#F8FAFC", "#000000", "#EAB308"]
    let cell = 150, iw = samples.count * cell + 40, ih = 2 * 190 + 60
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: iw, pixelsHigh: ih, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor(white: 0.16, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: iw, height: ih).fill()
    ("Superbubble · Menüleisten-Icon, eigene Farbe (oben: helle Leiste, unten: dunkle Leiste; 36 px = 18 pt @2x und 4-fach)" as NSString)
        .draw(at: NSPoint(x: 20, y: ih - 34), withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white])
    for (row, bar) in [NSColor(white: 0.93, alpha: 1), NSColor(white: 0.12, alpha: 1)].enumerated() {
        let y = CGFloat(ih - 60 - (row + 1) * 190)
        bar.setFill(); NSRect(x: 20, y: y + 10, width: CGFloat(iw - 40), height: 170).fill()
        for (i, hex) in samples.enumerated() {
            let img = StatusIcon.image(colorId: 6, customColor: CustomBubbleColor(hex: hex)!)
            let x = CGFloat(20 + i * cell + 10)
            img.draw(in: NSRect(x: x, y: y + 120, width: 36, height: 36))
            NSGraphicsContext.current?.imageInterpolation = .high
            img.draw(in: NSRect(x: x + 46, y: y + 66, width: 72, height: 72))
            (hex as NSString).draw(at: NSPoint(x: x, y: y + 20), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .medium),
                                                                                .foregroundColor: row == 0 ? NSColor.black : NSColor.white])
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    let iconURL = work.appendingPathComponent("status-icons.png")
    try? rep.representation(using: .png, properties: [:])?.write(to: iconURL)
    check("Beleg status-icons.png geschrieben", FileManager.default.fileExists(atPath: iconURL.path), iconURL.path)

    // 4. Quellen: Farb-ID 6 überall akzeptiert, Speicherung nur über die eigene Domain und nie gesperrt
    let ad = code("AppDelegate.swift")
    let sel = ad.components(separatedBy: "private func selectCustomColor(_ c: CustomBubbleColor) {").dropFirst().first?.prefix(500) ?? ""
    check("Quellen: keine Klemmung auf 0…5 mehr, Migration übernimmt colorId unverändert, Speichern nur ungesperrt in settingsDefaults",
          !["AppDelegate.swift", "StatusIcon.swift", "OverlayController.swift", "GrafikTest.swift", "SuperbubbleMigration.swift"].contains { code($0).contains("min(5, max(0") }
          && ad.contains("selectedColorId = CustomBubbleColor.validColorId(defaults.object(forKey: \"colorId\"))")
          && sel.contains("guard !settingsLocked else { return }") && sel.contains("settingsDefaults.set(c.hex, forKey: CustomBubbleColor.defaultsKey)")
          && code("SuperbubbleMigration.swift").contains("(\"colorId\", .int)"))
    L10n.select(.en)
    let en = (SettingsWindowController.colorChoices.last?.name, L10n.t("Eigene Farbe frei wählen (öffnet den Farbwähler)"))
    L10n.select(.de)
    check("DE/EN: „Eigene Farbe“ / „Custom“, Hinweis übersetzt", en.0 == "Custom" && en.1 == "Pick your own color (opens the color picker)"
          && SettingsWindowController.colorChoices.last?.name == "Eigene Farbe")
}

print("Menüprüfungen insgesamt: \(total), Fehler: \(fails)")
exit(fails == 0 ? 0 : 1)
