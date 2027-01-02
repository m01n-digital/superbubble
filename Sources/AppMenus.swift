import Cocoa

/// Ziele aller Menüpunkte (Menüleiste, Rechtsklick auf die Figur, App-Hauptmenü). Die App setzt die Closures; Prüfungen
/// setzen eigene. Menüpunkte zeigen nur auf dieses Objekt, nie direkt auf Daten.
final class MenuActions: NSObject {
    var toggleDictation: () -> Void = {}
    var cancelDictation: () -> Void = {}
    var copyLast: () -> Void = {}
    var repasteLast: () -> Void = {}
    @objc func copyLastAction(_ sender: Any?) { copyLast() }
    @objc func repasteLastAction(_ sender: Any?) { repasteLast() }
    var clearBelly: () -> Void = {}
    var revealBelly: (UUID) -> Void = { _ in }
    @objc func clearBellyAction(_ sender: Any?) { clearBelly() }
    @objc func revealBellyAction(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { revealBelly(id) }
    }
    var openHistory: () -> Void = {}
    var chooseModel: (ModelStore.WhisperModel) -> Void = { _ in }
    @objc func chooseModelAction(_ sender: NSMenuItem) {
        if let model = sender.representedObject as? ModelStore.WhisperModel { chooseModel(model) }
    }
    var openSettings: () -> Void = {}
    /// „Nach Updates suchen …“ bzw. „Update auf X verfügbar …“: Einstellungen → Allgemein, ggf. Prüfung anstoßen.
    var checkForUpdates: () -> Void = {}
    @objc func checkForUpdatesAction(_ sender: Any?) { checkForUpdates() }
    /// Einrichtungsassistent (nur solange Sprachmodell, Mikrofon oder Bedienungshilfen fehlen).
    var openOnboarding: () -> Void = {}
    var quit: () -> Void = {}
    /// Kopiert das Diktat mit dieser ID (App: in die Zwischenablage DIESER Instanz; Testläufe: eigene, isolierte).
    var copyEntry: (String) -> Void = { _ in }

    @objc func toggleDictationAction(_ sender: Any?) { toggleDictation() }
    @objc func cancelDictationAction(_ sender: Any?) { cancelDictation() }
    @objc func openHistoryAction(_ sender: Any?) { openHistory() }
    @objc func openSettingsAction(_ sender: Any?) { openSettings() }
    @objc func openOnboardingAction(_ sender: Any?) { openOnboarding() }
    @objc func quitAction(_ sender: Any?) { quit() }
    @objc func copyEntryAction(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { copyEntry(id) }
    }
}

/// Aufbau der Menüs, rein aus übergebenem Zustand (ohne AppDelegate prüfbar).
enum AppMenus {
    /// Zustand für das Menüleisten-Menü.
    struct StatusState {
        enum Dictation { case idle, starting, recording, transcribing }
        var bellyCount = 0
        /// Freier Stil aktiv: die Bauch-Ablage ist nur beim klassischen Rand-Stil sichtbar (Dateien bleiben erhalten).
        var bellyHiddenByStyle = false
        var hasLastDictation = false
        var restricted = false
        /// Kopfzeilen der gesperrten Test-Instanz (Grafik- bzw. Fenstertest).
        var restrictedTitle = L10n.t("Superbubble · stummer Grafiktest")
        var restrictedQuitTitle = L10n.t("Grafiktest beenden")
        var dictation: Dictation = .idle
        /// Statuszeile, z. B. „Bereit“ oder „🔴 Aufnahme läuft (Esc bricht ab)“.
        var statusText = "Bereit"
        /// Nur bei Bedarf: Warnungen/Hinweise (Renderer, letzter Fehler, letzte Info), schon fertig formuliert.
        var notices: [String] = []
        /// Kompakte Diktier-Tasten-Zeile, z. B. „Diktier-Taste: ⌘ Rechts“.
        var hotkeyLine = ""
        /// Modell, Engine, Mikrofon oder Bedienungshilfen fehlen noch.
        var needsSetup = false
        /// Der Einrichtungsassistent hat noch Schritte (Sprachmodell, Mikrofon, Bedienungshilfen): eigener Eintrag
        /// „⚠️ Einrichtung abschließen …“ ganz oben, „Einstellungen …“ bleibt dann schlicht.
        var setupStepsOpen = false
        /// Gefundenes, angebotenes Update (Version). nil = „Nach Updates suchen …“.
        var updateVersion: String?
        var selectedModel: ModelStore.WhisperModel?
        var installedModels: Set<ModelStore.WhisperModel> = []
        var canChooseModel = false
    }

    static func bellyStatus(_ count: Int) -> String {
        count == 1 ? L10n.t("Bauch-Ablage: 1 Datei") : L10n.f("Bauch-Ablage: %d Dateien", count)
    }

    /// Freier Stil mit belegter Bauch-Ablage: kurzer Hinweis, wo die Dateien sind.
    static func bellyHiddenHint(_ count: Int) -> String {
        count == 1 ? L10n.t("Bauch-Ablage: 1 Datei, sichtbar im Stil „Klassisch“")
            : L10n.f("Bauch-Ablage: %d Dateien, sichtbar im Stil „Klassisch“", count)
    }

    static let maxContextEntries = 5

    private static func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private static func action(_ title: String, _ selector: Selector, _ target: MenuActions, key: String = "", enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = target
        item.isEnabled = enabled
        return item
    }

    static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)).trimmingCharacters(in: .whitespaces) + "…" : s }

    /// Schlankes Menüleisten-Menü: Kopf/Status, Diktat-Aktionen, History, Einstellungen, Beenden und Modellwahl.
    static func statusMenu(_ s: StatusState, actions: MenuActions) -> NSMenu {
        let menu = NSMenu()
        populateStatusMenu(menu, state: s, actions: actions)
        return menu
    }

    static func populateStatusMenu(_ menu: NSMenu, state s: StatusState, actions: MenuActions) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        if s.restricted {
            menu.addItem(disabled(s.restrictedTitle))
            menu.addItem(disabled(L10n.t("Kein Diktat, keine Einstellungen in dieser Instanz")))
            menu.addItem(.separator())
            menu.addItem(action(s.restrictedQuitTitle, #selector(MenuActions.quitAction(_:)), actions, key: "q"))
            return
        }
        let head = NSMenuItem(title: "Superbubble", action: nil, keyEquivalent: "")
        head.attributedTitle = NSAttributedString(string: "Superbubble", attributes: [.font: NSFont.menuFont(ofSize: 0).bold])
        head.isEnabled = false
        menu.addItem(head)
        menu.addItem(disabled(s.statusText))
        if s.bellyCount > 0 && s.bellyHiddenByStyle { menu.addItem(disabled(bellyHiddenHint(s.bellyCount))) }
        if s.bellyCount > 0 { menu.addItem(action(L10n.t("Bauch leeren"), #selector(MenuActions.clearBellyAction(_:)), actions)) }
        for n in s.notices { menu.addItem(disabled(clip(n, 120))) }
        if !s.hotkeyLine.isEmpty { menu.addItem(disabled(clip(s.hotkeyLine, 110))) }

        menu.addItem(.separator())
        if s.setupStepsOpen {
            menu.addItem(action(L10n.t("⚠️ Einrichtung abschließen …"), #selector(MenuActions.openOnboardingAction(_:)), actions))
            menu.addItem(.separator())
        }
        let recTitle: String
        switch s.dictation {
        case .idle: recTitle = L10n.t("Diktat starten")
        case .starting, .recording: recTitle = L10n.t("Diktat beenden und Text einfügen")
        case .transcribing: recTitle = L10n.t("Diktat starten")   // gesperrt, bis der Text fertig ist
        }
        menu.addItem(action(recTitle, #selector(MenuActions.toggleDictationAction(_:)), actions, enabled: s.dictation != .transcribing))
        if s.dictation != .idle {
            let cancelTitle = s.dictation == .transcribing ? L10n.t("Transkription abbrechen") : L10n.t("Aufnahme abbrechen")
            menu.addItem(action(cancelTitle, #selector(MenuActions.cancelDictationAction(_:)), actions))
        }

        menu.addItem(.separator())
        if s.hasLastDictation {
            menu.addItem(action(L10n.t("Letztes Diktat kopieren"), #selector(MenuActions.copyLastAction(_:)), actions))
            menu.addItem(action(L10n.t("Letztes Diktat erneut einfügen"), #selector(MenuActions.repasteLastAction(_:)), actions))
        }
        menu.addItem(action(L10n.t("History …"), #selector(MenuActions.openHistoryAction(_:)), actions, key: "h"))
        if let selected = s.selectedModel {
            let item = NSMenuItem(title: selected.displayName, action: nil, keyEquivalent: "")
            let choices = NSMenu(title: L10n.t("Sprachmodell"))
            choices.autoenablesItems = false
            for model in ModelStore.WhisperModel.allCases {
                let title = s.installedModels.contains(model) ? model.displayName
                    : L10n.f("%@ laden (%@) …", model.displayName, model.sizeLabel)
                let choice = action(title, #selector(MenuActions.chooseModelAction(_:)), actions,
                                    enabled: s.canChooseModel && s.dictation == .idle)
                choice.state = selected == model ? .on : .off
                choice.representedObject = model
                choices.addItem(choice)
            }
            item.submenu = choices
            menu.addItem(item)
        }
        menu.addItem(action(s.needsSetup && !s.setupStepsOpen ? L10n.t("⚠️ Einstellungen (Einrichtung nötig) …") : L10n.t("Einstellungen …"),
                            #selector(MenuActions.openSettingsAction(_:)), actions, key: ","))
        let update = action(s.updateVersion.map { L10n.f("Update auf %@ verfügbar …", $0) } ?? L10n.t("Nach Updates suchen …"),
                            #selector(MenuActions.checkForUpdatesAction(_:)), actions)
        if s.updateVersion != nil {
            update.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(hierarchicalColor: .controlAccentColor))
        }
        menu.addItem(update)
        menu.addItem(.separator())
        menu.addItem(action(L10n.t("Superbubble beenden"), #selector(MenuActions.quitAction(_:)), actions, key: "q"))
    }

    /// Text eines Diktat-Eintrags im Kontextmenü: `[HH:mm] <gekürzter Text>` (einzeilig).
    static func contextTitle(_ entry: HistoryEntry, formatter: DateFormatter) -> String {
        let oneLine = entry.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return "[\(formatter.string(from: entry.timestamp))] \(clip(oneLine, 46))"
    }

    /// Ruhiges Kontextmenü auf der sichtbaren Figur: bis zu 5 letzte erfolgreiche Diktate (Klick kopiert), History, Einstellungen.
    /// Gesperrte Instanz (Grafiktest): nur ein neutraler Hinweis, kein Zugriff auf Diktate oder Einstellungen.
    static func figureContextMenu(entries: [HistoryEntry], restricted: Bool, actions: MenuActions, belly: [BellyItem] = [],
                                  bellyHiddenByStyle: Bool = false) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if restricted {
            menu.addItem(disabled(L10n.t("Superbubble · stummer Grafiktest")))
            menu.addItem(disabled(L10n.t("Kein Zugriff auf Diktate oder Einstellungen")))
            return menu
        }
        if !belly.isEmpty {
            menu.addItem(disabled(bellyHiddenByStyle ? bellyHiddenHint(belly.count) : L10n.f("Bauch-Ablage (%d)", belly.count)))
            for file in belly {
                let item = action(file.name, #selector(MenuActions.revealBellyAction(_:)), actions)
                item.toolTip = L10n.t("Im Finder zeigen")
                item.representedObject = file.id
                menu.addItem(item)
            }
            menu.addItem(action(L10n.t("Bauch leeren"), #selector(MenuActions.clearBellyAction(_:)), actions))
            menu.addItem(.separator())
        }
        let recent = entries.filter { $0.status == .ok && !$0.text.isEmpty }.prefix(maxContextEntries)
        menu.addItem(disabled(recent.isEmpty ? L10n.t("Noch keine Diktate") : L10n.t("Letzte Diktate")))
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        for entry in recent {
            let item = action(contextTitle(entry, formatter: df), #selector(MenuActions.copyEntryAction(_:)), actions)
            item.representedObject = entry.id
            item.toolTip = L10n.t("Klick kopiert den ganzen Text")
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(action(L10n.t("History öffnen …"), #selector(MenuActions.openHistoryAction(_:)), actions, key: "h"))
        menu.addItem(action(L10n.t("Einstellungen …"), #selector(MenuActions.openSettingsAction(_:)), actions, key: ","))
        return menu
    }

    /// Minimales App-Hauptmenü: macht ⌘, / ⌘H / ⌘Q, ⌘W und die Bearbeiten-Kürzel (⌘Z, ⇧⌘Z, ⌘X, ⌘C, ⌘V, ⌘A) in allen
    /// eigenen Fenstern verfügbar (eine Menüleisten-App hat sonst kein Bearbeiten-Menü, Textfelder könnten nicht kopieren).
    static func mainMenu(actions: MenuActions) -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }
            root.submenu = m
            main.addItem(root)
        }
        func std(_ title: String, _ sel: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i   // target nil -> Responder-Kette (Textfeld, Fenster)
        }
        func own(_ title: String, _ sel: Selector, _ key: String) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.target = actions
            return i
        }
        submenu("Superbubble", [
            own(L10n.t("Einstellungen …"), #selector(MenuActions.openSettingsAction(_:)), ","),
            own(L10n.t("History …"), #selector(MenuActions.openHistoryAction(_:)), "h"),
            .separator(),
            own(L10n.t("Superbubble beenden"), #selector(MenuActions.quitAction(_:)), "q")
        ])
        submenu(L10n.t("Ablage"), [std(L10n.t("Fenster schließen"), #selector(NSWindow.performClose(_:)), "w")])
        submenu(L10n.t("Bearbeiten"), [
            std(L10n.t("Widerrufen"), Selector(("undo:")), "z"),
            std(L10n.t("Wiederholen"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            std(L10n.t("Ausschneiden"), #selector(NSText.cut(_:)), "x"),
            std(L10n.t("Kopieren"), #selector(NSText.copy(_:)), "c"),
            std(L10n.t("Einfügen"), #selector(NSText.paste(_:)), "v"),
            std(L10n.t("Alles auswählen"), #selector(NSText.selectAll(_:)), "a")
        ])
        return main
    }
}

private extension NSFont {
    var bold: NSFont { NSFontManager.shared.convert(self, toHaveTrait: .boldFontMask) }
}
