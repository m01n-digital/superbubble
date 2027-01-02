import Cocoa

/// History-Fenster: Text, Aufnahmedauer, Transkriptionszeit; Kopieren, einzelnes Löschen, alles löschen (mit Rückfrage),
/// fehlgeschlagene Einträge erneut transkribieren.
final class HistoryWindowController: NSObject, NSSearchFieldDelegate {
    private let history: HistoryStore
    private let onRetry: (String) -> Void
    private var window: NSWindow?
    private let stack = NSStackView()
    private let countLabel = NSTextField(labelWithString: "")
    private let search = NSSearchField()
    private var dateFormatter = HistoryWindowController.makeDateFormatter()
    private var deleteAllButton: NSButton?

    /// Datum in der Anzeigesprache: Deutsch „24.11.2026, 12:03:44“, Englisch „Nov 24, 2026 at 12:03:44 PM“.
    static func makeDateFormatter() -> DateFormatter {
        let df = DateFormatter()
        df.locale = L10n.locale
        df.dateStyle = .medium
        df.timeStyle = .medium
        return df
    }

    /// Zwischenablage für „Kopieren“ (Testläufe: eigene, siehe `TestRunIsolation`).
    private let pasteboard: NSPasteboard

    init(history: HistoryStore, pasteboard: NSPasteboard = .general, onRetry: @escaping (String) -> Void) {
        self.pasteboard = pasteboard
        self.history = history
        self.onRetry = onRetry
        super.init()
    }

    var isVisible: Bool { window?.isVisible ?? false }
    var contentViewForTest: NSView? { window?.contentView }
    var windowForTest: NSWindow? { window }

    func show() {
        if window == nil { build() }
        reload()
        guard let w = window else { return }
        SetupSystemActions.live.activateApp()
        SetupSystemActions.live.orderFront(w)
    }

    /// Nur für die Fenster-PNG im Testlauf: Fenster aufbauen und füllen, ohne es zu zeigen.
    func prepareOffscreenForTest() {
        if window == nil { build() }
        reload()
        window?.layoutIfNeeded()
    }

    private func build() {
        let win = HistoryWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        win.title = L10n.t("Superbubble · History")
        win.collectionBehavior.insert(.moveToActiveSpace)
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 480, height: 300)
        win.center()

        let deleteAll = NSButton(title: L10n.t("Alle löschen …"), target: self, action: #selector(deleteAllAction))
        deleteAll.bezelStyle = .rounded
        deleteAllButton = deleteAll
        search.placeholderString = L10n.t("Diktate durchsuchen")
        search.delegate = self
        search.widthAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
        win.searchField = search
        let top = NSStackView(views: [search, countLabel, NSView(), deleteAll])
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.lineBreakMode = .byTruncatingTail
        top.orientation = .horizontal
        top.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 6, right: 16)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let flipped = FlippedView()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(stack)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = flipped
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: flipped.topAnchor),
            stack.leadingAnchor.constraint(equalTo: flipped.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: flipped.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: flipped.bottomAnchor),
            flipped.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])

        let root = NSStackView(views: [top, scroll])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .leading
        top.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        win.contentView = root
        window = win
    }

    /// Sprache gewechselt: Titel, Knöpfe, Datumsformat und alle Zeilen in der neuen Sprache.
    func relocalize() {
        dateFormatter = HistoryWindowController.makeDateFormatter()
        guard let win = window else { return }
        win.title = L10n.t("Superbubble · History")
        search.placeholderString = L10n.t("Diktate durchsuchen")
        deleteAllButton?.title = L10n.t("Alle löschen …")
        reload()
    }

    func controlTextDidChange(_ notification: Notification) { reload() }

    /// Zeilen neu aufbauen (nur wenn das Fenster existiert).
    func reload() {
        guard window != nil else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = history.entries.filter { entry in
            query.isEmpty || [entry.text, entry.note ?? "", entry.note.map(L10n.display) ?? "", dateFormatter.string(from: entry.timestamp)]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
        countLabel.stringValue = history.entries.isEmpty ? L10n.t("Noch keine Diktate")
            : (history.entries.count == 1 ? L10n.t("1 Diktat (nur auf diesem Mac gespeichert)") : L10n.f("%d Diktate (nur auf diesem Mac gespeichert)", history.entries.count))
        if !query.isEmpty {
            countLabel.stringValue = entries.isEmpty ? L10n.t("Keine Treffer") : L10n.f("%d von %d Diktaten", entries.count, history.entries.count)
        }
        if let problem = history.loadProblem {
            let l = NSTextField(wrappingLabelWithString: "⚠️ \(problem)")
            l.textColor = .systemOrange
            stack.addArrangedSubview(l)
        }
        for entry in entries {
            let row = makeRow(entry)
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
            let line = NSBox()
            line.boxType = .separator
            stack.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }
    }

    private func makeRow(_ entry: HistoryEntry) -> NSView {
        let meta = NSTextField(labelWithString: L10n.f("%@ · %.1f s Aufnahme · %d ms Transkription",
                                                     dateFormatter.string(from: entry.timestamp), entry.durationSeconds, entry.processingMs))
        meta.font = .systemFont(ofSize: 11)
        meta.textColor = .secondaryLabelColor

        let body: NSTextField
        if entry.status == .ok {
            body = NSTextField(wrappingLabelWithString: entry.text)
            body.isSelectable = true
        } else {
            // Gespeicherte App-Meldung in der aktuellen Sprache (auch alte Einträge); fremde Fehlertexte bleiben unverändert.
            body = NSTextField(wrappingLabelWithString: L10n.f("⚠️ Nicht transkribiert: %@", entry.note.map { L10n.display($0) } ?? L10n.t("unbekannter Fehler")))
            if !entry.text.isEmpty {
                body.stringValue += "\n" + L10n.t("Unvollständiger Text") + "\n" + entry.text
                body.isSelectable = true
            }
            body.textColor = .systemOrange
        }
        body.font = .systemFont(ofSize: 13)

        var buttons: [NSView] = []
        if entry.status == .ok {
            let copy = NSButton(title: L10n.t("Kopieren"), target: self, action: #selector(copyAction(_:)))
            copy.identifier = NSUserInterfaceItemIdentifier(entry.id)
            buttons.append(copy)
        } else if history.wavURL(for: entry) != nil {
            let retry = NSButton(title: L10n.t("Erneut transkribieren"), target: self, action: #selector(retryAction(_:)))
            retry.identifier = NSUserInterfaceItemIdentifier(entry.id)
            buttons.append(retry)
        }
        let delete = NSButton(title: L10n.t("Löschen"), target: self, action: #selector(deleteAction(_:)))
        delete.identifier = NSUserInterfaceItemIdentifier(entry.id)
        buttons.append(delete)
        buttons.forEach { ($0 as? NSButton)?.bezelStyle = .rounded; ($0 as? NSButton)?.controlSize = .small }
        let buttonRow = NSStackView(views: buttons)
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        body.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [meta, body, buttonRow])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 5
        row.translatesAutoresizingMaskIntoConstraints = false
        body.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor).isActive = true
        return row
    }

    private func entryID(for sender: NSButton) -> String? {
        sender.identifier?.rawValue
    }

    @objc private func copyAction(_ sender: NSButton) {
        guard let id = entryID(for: sender), let entry = history.entry(id: id) else { return }
        let pb = pasteboard
        pb.clearContents()
        pb.setString(entry.text, forType: .string)
    }

    @objc private func retryAction(_ sender: NSButton) {
        guard let id = entryID(for: sender) else { return }
        onRetry(id)
    }

    @objc private func deleteAction(_ sender: NSButton) {
        guard let id = entryID(for: sender) else { return }
        history.delete(id: id)   // löscht auch die zugehörige Aufnahme
    }

    @objc private func deleteAllAction() {
        guard !history.entries.isEmpty, let win = window else { return }
        let alert = NSAlert()
        alert.messageText = L10n.f("Alle %d Diktate löschen?", history.entries.count)
        alert.informativeText = L10n.t("Texte und Aufnahmen werden von diesem Mac entfernt. Das lässt sich nicht rückgängig machen.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.t("Abbrechen"))
        alert.addButton(withTitle: L10n.t("Alle löschen"))
        alert.beginSheetModal(for: win) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.history.deleteAll() }
        }
    }
}

private final class HistoryWindow: NSWindow {
    weak var searchField: NSSearchField?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "f", let field = searchField {
            makeFirstResponder(field)
            field.selectText(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
