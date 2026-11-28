// Space-Prüfung (28.11.2026): Figur und Ziel-Marke auf allen macOS-Schreibtischen.
// Schaltet NIE Spaces um, sendet keine Tastenkürzel, aktiviert keine App. Den Fehlerzustand vom 28.11. (WindowServer hat dem
// Sticky-Panel den aktiven Space entzogen) stellt die Prüfung ausschließlich an ihren EIGENEN Fenstern nach
// (SkyLight `SLSRemoveWindowsFromSpaces`, nur lesend sonst). Die App selbst nutzt keine private API.
import Cocoa
import Metal

_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)
let resources = URL(fileURLWithPath: CommandLine.arguments[1])
let src = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let work = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
L10n.resourcesRootOverride = resources

struct Failure: Error, CustomStringConvertible { let description: String }
var passed = 0
func require(_ ok: Bool, _ message: String) throws {
    if !ok { throw Failure(description: message) }
    passed += 1
}
func spin(_ t: Double) { RunLoop.current.run(until: Date().addingTimeInterval(t)) }

// MARK: WindowServer (nur Prüfwerkzeug)

typealias CID = Int32
@_silgen_name("CGSMainConnectionID") func CGSMainConnectionID() -> CID
@_silgen_name("CGSGetActiveSpace") func CGSGetActiveSpace(_ c: CID) -> Int
@_silgen_name("CGSCopyManagedDisplaySpaces") func CGSCopyManagedDisplaySpaces(_ c: CID) -> Unmanaged<CFArray>?
typealias CopyWindows = @convention(c) (CID, Int32, CFArray, Int32, UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<UInt64>) -> Unmanaged<CFArray>?
typealias RemoveFromSpaces = @convention(c) (CID, CFArray, CFArray) -> Void
let skylight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
guard let copySym = dlsym(skylight, "SLSCopyWindowsWithOptionsAndTags"), let removeSym = dlsym(skylight, "SLSRemoveWindowsFromSpaces") else {
    print("SPACECHECK FEHLER: SkyLight-Symbole fehlen"); exit(1)
}
let copyWindows = unsafeBitCast(copySym, to: CopyWindows.self)
let removeFromSpaces = unsafeBitCast(removeSym, to: RemoveFromSpaces.self)
let cid = CGSMainConnectionID()
let activeSpace = CGSGetActiveSpace(cid)
/// Alle Benutzer-Schreibtische (type 0) des Bildschirms, dessen aktueller Space der aktive ist.
let displaySpaces: [Int] = {
    let monitors = CGSCopyManagedDisplaySpaces(cid)?.takeRetainedValue() as? [[String: Any]] ?? []
    for m in monitors {
        let spaces = (m["Spaces"] as? [[String: Any]]) ?? []
        let ids = spaces.filter { ($0["type"] as? Int ?? 0) == 0 }.compactMap { $0["ManagedSpaceID"] as? Int }
        if ids.contains(activeSpace) { return ids }
    }
    return [activeSpace]
}()
func memberships(_ wid: Int) -> [Int] {
    displaySpaces.filter { sp in
        var s: UInt64 = 0, c: UInt64 = 0
        return (copyWindows(cid, 0, [sp] as CFArray, 0x7, &s, &c)?.takeRetainedValue() as? [Int] ?? []).contains(wid)
    }
}
/// Fehlerzustand vom 28.11. an einem eigenen Fenster nachstellen: dem aktiven Space entziehen (wie Schreibtisch 2 live).
func detachFromActiveSpace(_ wid: Int) { removeFromSpaces(cid, [wid] as CFArray, [activeSpace] as CFArray); spin(0.05) }

// MARK: Konfiguration

func checkConfiguration(_ p: NSPanel, _ name: String) throws {
    try require(p.collectionBehavior == OverlayPanel.allSpacesBehavior, "\(name): collectionBehavior \(p.collectionBehavior.rawValue)")
    try require(p.collectionBehavior.contains(.canJoinAllSpaces) && !p.collectionBehavior.contains(.moveToActiveSpace),
                "\(name): canJoinAllSpaces + moveToActiveSpace")
    try require(p.collectionBehavior.contains(.stationary) && p.collectionBehavior.contains(.fullScreenAuxiliary)
                && p.collectionBehavior.contains(.ignoresCycle), "\(name): stationary/fullScreenAuxiliary/ignoresCycle")
    try require(p.level == .statusBar, "\(name): level \(p.level.rawValue)")
    try require(!p.hidesOnDeactivate, "\(name): hidesOnDeactivate")
    try require(!p.canBecomeKey && !p.canBecomeMain && p.styleMask.contains(.nonactivatingPanel), "\(name): darf nie Fokus nehmen")
}

func exerciseConfiguration() throws {
    try require(!OverlayPanel.allSpacesBehavior.contains(.moveToActiveSpace), "allSpacesBehavior ohne moveToActiveSpace (AppKit-Falle)")
    let p = OverlayPanel.make(size: NSSize(width: 8, height: 8))
    try require(p.windowNumber > 0, "OverlayPanel.make: defer:false (Fensternummer vor dem ersten Zeigen)")
    try checkConfiguration(p, "OverlayPanel")
    // Abweichung wird bei applySpaceConfiguration zurückgesetzt.
    p.level = .normal; p.collectionBehavior = [.managed]; p.hidesOnDeactivate = true
    p.applySpaceConfiguration()
    try checkConfiguration(p, "OverlayPanel nach applySpaceConfiguration")
    let m = MoveMarker()
    try require(m.windowNumber > 0, "MoveMarker: defer:false")
    try checkConfiguration(m.panel, "MoveMarker")
    p.close()
    print("  Konfiguration Figur + Ziel-Marke: ok")
}

// MARK: Rohes Panel: Fehlerzustand erkennen, Gegenprobe, Erneuerung (ohne Space-Wechsel)

func exerciseRawRenewal() throws {
    for (trial, whileHidden) in [false, true, false, true, false, true].enumerated() {
        let p = OverlayPanel.make(size: NSSize(width: 4, height: 4))
        p.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 4, height: 4))
        p.contentView = content
        p.orderFrontRegardless(); spin(0.1)
        try require(Set(memberships(p.windowNumber)) == Set(displaySpaces), "frisches Panel nicht auf allen Spaces \(memberships(p.windowNumber))")
        if whileHidden { p.orderOut(nil); spin(0.05) }
        detachFromActiveSpace(p.windowNumber)
        if !whileHidden { p.orderOut(nil); spin(0.05) }
        try require(!p.isOnActiveSpace, "Fehlerzustand am verborgenen Panel nicht erkennbar (Versuch \(trial))")
        // Gegenprobe (belegt den Ansatz): orderOut/orderFront und erneutes Setzen derselben Konfiguration heilen NICHT.
        p.orderFrontRegardless(); p.orderOut(nil); p.orderFrontRegardless()
        p.collectionBehavior = OverlayPanel.allSpacesBehavior; p.level = .statusBar; p.applySpaceConfiguration(); spin(0.15)
        try require(!p.isOnActiveSpace, "Gegenprobe: Neu-Setzen hätte geheilt (Versuch \(trial))")
        p.orderOut(nil)
        let fresh = OverlayPanel.renewed(p)
        try require(fresh.windowNumber > 0 && fresh.windowNumber != p.windowNumber && fresh.isOnActiveSpace, "renewed: neues Fenster")
        try require(fresh.contentView === content && fresh.frame == p.frame, "renewed: Inhalt/Lage übernommen")
        try checkConfiguration(fresh, "renewed")
        p.close()
        fresh.orderFrontRegardless(); spin(0.15)
        try require(fresh.isOnActiveSpace && Set(memberships(fresh.windowNumber)) == Set(displaySpaces), "renewed: nicht auf allen Spaces")
        fresh.orderOut(nil); fresh.close()
    }
    print("  Fehlerzustand (sichtbar/verborgen entzogen) erkannt, Neu-Setzen heilt nicht, frisches Panel 6/6 auf allen Spaces \(displaySpaces)")
}

// MARK: OverlayController

final class Counters { var presence = 0; var geometry = 0; var own = 0 }

func makeOverlay(_ renderer: BubbleRenderer) -> (OverlayController, BackdropCapture, Counters) {
    let ov = OverlayController(renderer: renderer, colorId: 0)
    ov.scriptedPointer = { .init(x: -5000, y: -5000, down: false) }
    ov.applyOptics(lightMode: .standard, jellyEnabled: true, jellyStrength: 0.79)
    let cap = BackdropCapture(renderer: renderer, testRun: false, permission: { true }, fps: { 30 }, dryRun: true)
    let c = Counters()
    ov.onPresenceChanged = { [weak ov] _ in c.presence += 1; cap.update(enabled: true, overlay: ov) }
    ov.onPanelGeometryChanged = { [weak ov] in c.geometry += 1; cap.update(enabled: true, overlay: ov) }
    ov.onOwnWindowsChanged = { [weak ov] in c.own += 1; cap.update(enabled: true, overlay: ov) }
    return (ov, cap, c)
}
func diag(_ ov: OverlayController, _ k: String) -> Int { (ov.diagnostics[k] as? Int) ?? ((ov.diagnostics[k] as? Bool).map { $0 ? 1 : 0 } ?? -1) }
func capDiag(_ cap: BackdropCapture, _ k: String) -> Int { cap.diagnostics[k] as? Int ?? -1 }
func postSpaceChange() { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared) }
func settle(_ ov: OverlayController) { let t0 = Date(); spin(0.05); while !ov.testOnlyPanel.isOnActiveSpace && Date().timeIntervalSince(t0) < 1 { spin(0.02) }; spin(0.1) }

func exerciseHiddenZeroIdle(_ renderer: BubbleRenderer) throws {
    let (ov, cap, c) = makeOverlay(renderer)
    try require(ov.ownWindowIDs.count == 1, "verborgen: Figuren-Panel hat sofort eine Fensternummer (defer:false)")
    let wid = ov.testOnlyPanel.windowNumber
    for _ in 0..<5 { postSpaceChange(); spin(0.02) }
    // Auch mit beschädigter Zuordnung bleibt verborgen alles still (erneuert wird erst beim nächsten Aufwachen).
    ov.testOnlyPanel.orderFrontRegardless(); spin(0.1); ov.testOnlyPanel.orderOut(nil); detachFromActiveSpace(wid)
    for _ in 0..<5 { postSpaceChange(); spin(0.02) }
    spin(0.5)
    try require(ov.presence == .hidden, "verborgen: Space-Wechsel weckt")
    try require(diag(ov, "spaceChangeEvents") == 10, "verborgen: Ereignisse nicht gezählt")
    try require(diag(ov, "drawCallbacks") == 0 && diag(ov, "drawCallbacksWhileHidden") == 0, "verborgen: draw()")
    try require(diag(ov, "wakeCount") == 0 && diag(ov, "windowVisible") == 0 && diag(ov, "viewPaused") == 1, "verborgen: Panel/Display-Link aktiv")
    try require(diag(ov, "spaceReasserts") == 0 && ov.testOnlyPanel.windowNumber == wid, "verborgen: Panel ersetzt")
    try require(c.presence == 0 && c.geometry == 0 && c.own == 0, "verborgen: Aufnahme-Rückrufe \(c.presence)/\(c.geometry)/\(c.own)")
    try require(capDiag(cap, "startAttempts") == 0 && !cap.isRunning, "verborgen: Aufnahme gestartet")
    print("  verborgen: 10 Space-Wechsel (5 davon beschädigt) -> 0 draw, 0 wake, 0 Aufnahme, 0 Erneuerung")
}

func exerciseVisible(_ renderer: BubbleRenderer) throws {
    let (ov, cap, c) = makeOverlay(renderer)
    defer { ov.forceHide() }
    ov.setDrive(.holding)                            // Bauch-Ablage (sichtbar ohne Diktat)
    settle(ov)
    var panel = ov.testOnlyPanel
    try require(ov.presence == .visible && panel.isOnActiveSpace, "holding: nicht auf dem aktiven Space")
    try require(Set(memberships(panel.windowNumber)) == Set(displaySpaces), "holding: nicht auf allen Spaces")
    try checkConfiguration(panel, "Figur nach wake")
    try require(diag(ov, "spaceReasserts") == 0, "gesund: unnötige Erneuerung")
    // Gesunder Space-Wechsel: nichts ersetzen, Aufnahme nur idempotent nachziehen (kein Neustart).
    let starts = capDiag(cap, "startAttempts"), filters = capDiag(cap, "filterUpdates"), geo = c.geometry
    postSpaceChange(); spin(0.1)
    try require(diag(ov, "spaceReasserts") == 0 && ov.testOnlyPanel === panel && c.geometry == geo + 1, "gesund: Space-Wechsel")
    try require(capDiag(cap, "startAttempts") == starts && capDiag(cap, "filterUpdates") == filters && cap.isRunning, "gesund: Aufnahme angefasst")
    // Fehlerzustand während sichtbar (= Wechsel auf Schreibtisch 2 mit verlorenem Space): Wechsel-Meldung erneuert das Panel.
    for (round, drive) in [(1, BubbleSim.Drive.holding), (2, .speaking), (3, .thinking)] {
        ov.setDrive(drive); spin(0.1)
        panel = ov.testOnlyPanel
        let oldID = panel.windowNumber, draws = diag(ov, "drawCallbacks")
        detachFromActiveSpace(oldID)
        try require(!panel.isOnActiveSpace && diag(ov, "onActiveSpace") == 0, "Fehlerzustand nicht sichtbar in der Diagnose")
        postSpaceChange()
        let fresh = ov.testOnlyPanel
        try require(diag(ov, "spaceReasserts") == round && fresh !== panel && fresh.isVisible && !panel.isVisible, "\(drive): nicht erneuert")
        try require(ov.ownWindowIDs.contains(CGWindowID(fresh.windowNumber)) && !ov.ownWindowIDs.contains(CGWindowID(oldID)), "\(drive): Ausschluss alt/neu")
        settle(ov)
        try require(fresh.isOnActiveSpace && diag(ov, "onActiveSpace") == 1 && Set(memberships(fresh.windowNumber)) == Set(displaySpaces), "\(drive): nicht auf allen Spaces")
        try checkConfiguration(fresh, "Figur nach Erneuerung")
        try require(diag(ov, "drawCallbacks") > draws + 3 && diag(ov, "viewPaused") == 0, "\(drive): zeichnet im neuen Panel nicht weiter")
        try require(capDiag(cap, "startAttempts") == starts && capDiag(cap, "filterUpdates") == filters + round && cap.isRunning, "\(drive): Aufnahme nicht nur Filter")
    }
    print("  sichtbar (Bauch/Diktat/Denken): gesunder Wechsel 0 Erneuerungen; Fehlerzustand 3/3 erneuert, zeichnet weiter, Aufnahme nur Filter (kein Neustart)")
}

/// Der eigentliche Fehlerfall: verborgene Figur mit verlorenem Space, Aktivierung (Hotkey/Bauch) auf Schreibtisch 2.
func exerciseWakeAfterHide(_ renderer: BubbleRenderer) throws {
    let (ov, cap, _) = makeOverlay(renderer)
    defer { ov.forceHide() }
    let cases: [(String, Bool)] = [("forceHide (Ruhezustand/Beenden), sichtbar entzogen", false), ("Abtauchen, sichtbar entzogen", false),
                                   ("forceHide, verborgen entzogen", true), ("Abtauchen, verborgen entzogen", true)]
    for (i, (name, whileHidden)) in cases.enumerated() {
        ov.setDrive(.speaking); settle(ov)
        let panel = ov.testOnlyPanel
        if !whileHidden { detachFromActiveSpace(panel.windowNumber) }
        if name.hasPrefix("Abtauchen") {
            ov.setDrive(.none)
            let t0 = Date(); while ov.presence != .hidden && Date().timeIntervalSince(t0) < 3 { spin(0.02) }
        } else {
            ov.forceHide()
        }
        try require(ov.presence == .hidden && !panel.isVisible && !cap.isRunning, "\(name): nicht verborgen")
        if whileHidden { detachFromActiveSpace(panel.windowNumber) }
        try require(!panel.isOnActiveSpace, "\(name): Fehlerzustand verborgen nicht erkennbar")
        let draws = diag(ov, "drawCallbacks")
        ov.setDrive(.holding)                          // Aufwachen auf dem aktiven Space (Hotkey/Bauch)
        let fresh = ov.testOnlyPanel
        try require(fresh !== panel && fresh.isVisible && fresh.level == .statusBar && fresh.collectionBehavior == OverlayPanel.allSpacesBehavior,
                    "\(name): wake erneuert nicht")
        try require(ov.ownWindowIDs.contains(CGWindowID(fresh.windowNumber)) && cap.isRunning, "\(name): Aufnahme ohne neues Panel")
        settle(ov)
        try require(ov.presence == .visible && fresh.isOnActiveSpace && Set(memberships(fresh.windowNumber)) == Set(displaySpaces),
                    "\(name): nicht auf allen Spaces \(memberships(fresh.windowNumber))")
        try require(diag(ov, "spaceReasserts") == i + 1 && diag(ov, "drawCallbacks") > draws + 3, "\(name): Zählung/Zeichnen")
        ov.forceHide()
    }
    // Gesundes Aufwachen: kein Ersatz; fremde Abweichung der Fenstereinstellung setzt wake zurück.
    let before = diag(ov, "spaceReasserts"), panel = ov.testOnlyPanel
    panel.level = .normal; panel.collectionBehavior = [.managed]
    ov.setDrive(.thinking); settle(ov)
    try require(diag(ov, "spaceReasserts") == before && ov.testOnlyPanel === panel && panel.isOnActiveSpace, "gesundes wake ersetzt unnötig")
    try checkConfiguration(panel, "gesundes wake")
    print("  wake nach forceHide/Abtauchen, sichtbar oder verborgen entzogen: 4/4 auf allen Spaces; gesundes wake ohne Ersatz")
}

func exerciseMarker() throws {
    let host = OverlayPanel.make(size: NSSize(width: 4, height: 4))
    host.setFrameOrigin(NSPoint(x: -4000, y: -4000)); host.orderFrontRegardless()
    defer { host.orderOut(nil); host.close() }
    let screen = NSScreen.main!.frame
    let m = MoveMarker()
    try require(!m.show(position: .untenRechts, screenFrame: screen, colorId: 0, isOrigin: false, below: host.windowNumber), "gesund: show ersetzt")
    spin(0.15)
    try require(m.isVisible && m.isOnActiveSpace && Set(memberships(m.windowNumber)) == Set(displaySpaces), "Ziel-Marke: nicht auf allen Spaces")
    try require(!m.ensureOnActiveSpace(below: host.windowNumber), "Ziel-Marke gesund: unnötige Erneuerung")
    // Sichtbar entzogen (Space-Wechsel während des Umziehens).
    var old = m.windowNumber
    detachFromActiveSpace(old)
    try require(!m.isOnActiveSpace && m.ensureOnActiveSpace(below: host.windowNumber), "Ziel-Marke: Erneuerung nicht ausgelöst")
    try require(m.windowNumber != old && m.panel.isVisible, "Ziel-Marke: nicht ersetzt/sichtbar"); spin(0.15)
    try require(m.isOnActiveSpace && Set(memberships(m.windowNumber)) == Set(displaySpaces), "Ziel-Marke: nicht geheilt")
    try checkConfiguration(m.panel, "Ziel-Marke nach Erneuerung")
    // Verborgen entzogen (wie live 80698), erneut gezeigt: show() ersetzt VOR dem Zeigen.
    m.hide(); old = m.windowNumber; detachFromActiveSpace(old)
    try require(m.show(position: .obenLinks, screenFrame: screen, colorId: 1, isOrigin: false, below: host.windowNumber), "Ziel-Marke: show ersetzt nicht")
    try require(m.windowNumber != old && m.snapshot() != nil, "Ziel-Marke: Inhalt nach Ersatz"); spin(0.15)
    try require(m.isOnActiveSpace && Set(memberships(m.windowNumber)) == Set(displaySpaces), "Ziel-Marke: show() nach Verlust nicht auf allen Spaces")
    m.hide()
    try require(!m.isVisible && !m.panel.isVisible, "Ziel-Marke: hide")
    print("  Ziel-Marke: Konfiguration, Erneuerung sichtbar und vor show(): ok")
}

/// Quelltext: Ruhezustand/Aufwachen bleiben gepaart; der Space-Beobachter fasst weder Escape-Sperre noch Hotkey an.
func exerciseSourceInvariants() throws {
    let app = try String(contentsOf: src.appendingPathComponent("AppDelegate.swift"))
    let ov = try String(contentsOf: src.appendingPathComponent("OverlayController.swift"))
    let hk = try String(contentsOf: src.appendingPathComponent("HotkeyMonitor.swift"))
    try require(app.contains("NSWorkspace.willSleepNotification") && app.contains("self?.systemWillSleep()"), "willSleep-Beobachter")
    try require(app.contains("NSWorkspace.didWakeNotification") && app.contains("self?.escapeSuspended = false"), "didWake hebt Escape-Sperre auf")
    try require(app.contains("holding: !escapeSuspended &&"), "Bauch-Ablage folgt der Escape-Sperre")
    try require(!app.contains("activeSpaceDidChange") && !hk.contains("activeSpaceDidChange"), "Space-Wechsel bleibt allein beim Overlay")
    guard let r = ov.range(of: "private func activeSpaceChanged() {") else { throw Failure(description: "activeSpaceChanged fehlt") }
    let body = String(ov[r.upperBound...].prefix(120))
    try require(body.contains("stats.spaceChangeEvents += 1\n        guard presence != .hidden else { return }"), "Zero-Idle-Wächter zuerst")
    try require(!ov.contains(".moveToActiveSpace]") && !ov.contains("SLS") && !ov.contains("CGSCopy"), "keine private API / kein moveToActiveSpace")
    print("  Quelltext: Sleep/Wake gepaart, Space-Beobachter isoliert, keine private API in der App")
}

// MARK: Nachbesserung 1: Aufnahme-Startfenster, Filter-Reihenfolge, gemeinsamer Ersatz Figur + Marke

func request(_ excluded: [CGWindowID], x: CGFloat = 0) -> BackdropCapture.Request {
    .init(displayID: CGMainDisplayID(), sourceRect: CGRect(x: x, y: 0, width: 640, height: 520), uvOrigin: .zero,
          uvSize: CGSize(width: 1, height: 1), fps: 30, excluded: excluded, scale: 2)
}

/// Nachbesserung 2: Filter-Nachzug und Geometrie-Umstellung überlappen sich (beide Richtungen).
func exerciseFilterGeometryOverlap(_ renderer: BubbleRenderer) throws {
    // 1. Filter-Nachzug (zurückgehalten) läuft, dann Geometrie-Änderung mit derselben neuen Liste, dann alter Rückruf.
    for reverse in [false, true] {
        let cap = BackdropCapture(renderer: renderer, testRun: false, permission: { true }, fps: { 30 }, dryRun: true)
        cap.apply(request([1, 2]))
        var held: [() -> Void] = []
        cap.dryRunFetchDeferral = { held.append($0) }
        cap.apply(request([3, 2]))                      // Panel-Ersatz: Filter-Nachzug steht aus
        try require(capDiag(cap, "filterUpdates") == 1 && held.count == 1, "Filter-Nachzug ausstehend")
        cap.apply(request([3, 2], x: 300))              // Position/Geometrie ändert sich währenddessen
        try require(capDiag(cap, "reconfigurations") == 0 && capDiag(cap, "startAttempts") == 2, "Geometrie über offenem Filter: Neuaufbau statt reconfigure")
        for b in (reverse ? held.reversed() : held) { b() }
        spin(0.05)
        try require(cap.current == request([3, 2], x: 300) && cap.pendingRequest == nil && cap.streamFilterExcluded == [3, 2] && !cap.geometrySuspended,
                    "Filter→Geometrie (\(reverse ? "umgekehrt" : "geordnet")): current \(String(describing: cap.current?.excluded)) Stream-Filter \(cap.streamFilterExcluded)")
        cap.stop()
    }
    // 2. Geometrie-Umstellung (offen, geometrySuspended) läuft, dann neue Ausschlussliste.
    let cap = BackdropCapture(renderer: renderer, testRun: false, permission: { true }, fps: { 30 }, dryRun: true)
    cap.apply(request([1]))
    cap.apply(request([1], x: 300))                     // reconfigure, Bestätigung kommt erst im nächsten Main-Takt
    try require(cap.geometrySuspended && cap.pendingRequest == request([1], x: 300) && capDiag(cap, "reconfigurations") == 1, "Geometrie-Umstellung offen")
    cap.apply(request([5], x: 300))
    try require(capDiag(cap, "filterUpdates") == 0 && capDiag(cap, "startAttempts") == 2, "Filter über offener Geometrie: Neuaufbau statt Filter-Nachzug")
    spin(0.05)
    try require(!cap.geometrySuspended && cap.current == request([5], x: 300) && cap.pendingRequest == nil && cap.streamFilterExcluded == [5],
                "Geometrie→Filter: geometrySuspended \(cap.geometrySuspended), current \(String(describing: cap.current)), Stream-Filter \(cap.streamFilterExcluded)")
    // 3. Unverändert (B4): reine Geometrie-Folgen bleiben reconfigure, reiner Filter am bestätigten Stand bleibt Filter-Nachzug.
    cap.apply(request([5], x: 100)); cap.apply(request([5], x: 200)); spin(0.05)
    try require(capDiag(cap, "reconfigurations") == 3 && capDiag(cap, "startAttempts") == 2 && cap.current == request([5], x: 200) && !cap.geometrySuspended, "B4: Geometrie-Folge")
    cap.apply(request([6], x: 200)); spin(0.05)
    try require(capDiag(cap, "filterUpdates") == 1 && capDiag(cap, "startAttempts") == 2 && cap.current == request([6], x: 200) && cap.streamFilterExcluded == [6], "reiner Filter-Nachzug")
    cap.stop()
    print("  Aufnahme: Filter/Geometrie-Überlappung beide Richtungen -> neueste Geometrie + Liste am Stream, keine offene Sperre; B4 unverändert")
}

func exerciseCaptureWindow(_ renderer: BubbleRenderer) throws {
    // Probelauf mit zurückgehaltenem Filterabruf (wie SCShareableContent asynchron); ScreenCaptureKit wird nie aufgerufen.
    for reverse in [false, true] {
        let cap = BackdropCapture(renderer: renderer, testRun: false, permission: { true }, fps: { 30 }, dryRun: true)
        var held: [() -> Void] = []
        cap.dryRunFetchDeferral = { held.append($0) }
        cap.apply(request([11, 12]))
        try require(cap.pendingRequest == request([11, 12]) && cap.current == nil && cap.liveState == .starting && held.count == 1, "Start ausstehend")
        cap.apply(request([21, 12]))                   // Panel-Ersatz während des ausstehenden Starts
        try require(capDiag(cap, "filterUpdates") == 0 && capDiag(cap, "startAttempts") == 2 && held.count == 2, "ausstehender Start: kein Filter-Nachzug auf nil-Stream, sondern Neustart")
        cap.apply(request([21, 12]))                   // identisch: nichts Neues
        try require(capDiag(cap, "startAttempts") == 2 && held.count == 2, "identische Anforderung startet doppelt")
        for b in (reverse ? held.reversed() : held) { b() }
        spin(0.05)
        try require(cap.current == request([21, 12]) && cap.pendingRequest == nil && cap.isRunning && cap.streamFilterExcluded == [21, 12],
                    "Startfenster (\(reverse ? "umgekehrt" : "geordnet")): läuft nicht mit der letzten Liste \(cap.streamFilterExcluded)")
        cap.stop()
    }
    // Konkurrierende Filter-Rückrufe am laufenden Stream: stets gewinnt die letzte Anforderung.
    for reverse in [false, true] {
        let cap = BackdropCapture(renderer: renderer, testRun: false, permission: { true }, fps: { 30 }, dryRun: true)
        cap.apply(request([1, 2]))
        try require(cap.current == request([1, 2]) && cap.streamFilterExcluded == [1, 2], "Start sofort")
        var held: [() -> Void] = []
        cap.dryRunFetchDeferral = { held.append($0) }
        cap.apply(request([3, 2])); cap.apply(request([3, 4]))
        try require(capDiag(cap, "filterUpdates") == 2 && capDiag(cap, "startAttempts") == 1 && held.count == 2, "zwei Filter-Nachzüge erwartet")
        for b in (reverse ? held.reversed() : held) { b() }
        spin(0.05)
        try require(cap.current == request([3, 4]) && cap.pendingRequest == nil && cap.streamFilterExcluded == [3, 4],
                    "Filter-Rückrufe \(reverse ? "umgekehrt" : "geordnet"): ältere Liste gewinnt \(cap.streamFilterExcluded)")
        cap.stop()
    }
    // Ende zu Ende wie im Prüfbericht: sichtbares Overlay, Start ausstehend, Space-Ersatz, dann erst Rückruf.
    let (ov, cap, _) = makeOverlay(renderer)
    defer { cap.stop(); ov.forceHide() }
    var held: [() -> Void] = []
    cap.dryRunFetchDeferral = { held.append($0) }
    ov.setDrive(.holding); settle(ov)
    let p = ov.testOnlyPanel
    try require(cap.pendingRequest != nil && cap.isRunning && cap.current == nil, "Overlay: Start ausstehend")
    detachFromActiveSpace(p.windowNumber)
    postSpaceChange()
    try require(ov.testOnlyPanel !== p, "Overlay: Panel ersetzt")
    for b in held { b() }
    spin(0.1)
    try require(cap.current?.excluded == ov.ownWindowIDs && cap.streamFilterExcluded == ov.ownWindowIDs && cap.pendingRequest == nil,
                "Overlay: Aufnahme hängt bzw. alte Ausschlussliste \(cap.streamFilterExcluded) statt \(ov.ownWindowIDs)")
    cap.update(enabled: true, overlay: ov)
    try require(cap.current?.excluded == ov.ownWindowIDs && cap.pendingRequest == nil, "Overlay: erneutes update ändert nichts")
    print("  Aufnahme: Ersatz im Start-Zeitfenster startet mit letzter Liste (geordnet/umgekehrt), Filter-Rückrufe: letzte gewinnt, Overlay Ende zu Ende ok")
}

/// Fenster-Reihenfolge vorn -> hinten (WindowServer).
func frontIndex(_ wid: Int) -> Int {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.firstIndex { ($0[kCGWindowNumber as String] as? Int) == wid } ?? -1
}

func exerciseCombinedRenewal(_ renderer: BubbleRenderer) throws {
    let ov = OverlayController(renderer: renderer, colorId: 0)
    ov.applyOptics(lightMode: .standard, jellyEnabled: true, jellyStrength: 0.79)
    let cap = BackdropCapture(renderer: renderer, testRun: false, permission: { true }, fps: { 30 }, dryRun: true)
    var reports: [[CGWindowID]] = []
    ov.onPresenceChanged = { [weak ov] _ in cap.update(enabled: true, overlay: ov) }
    ov.onPanelGeometryChanged = { [weak ov] in cap.update(enabled: true, overlay: ov) }
    ov.onOwnWindowsChanged = { [weak ov] in reports.append(ov?.ownWindowIDs ?? []); cap.update(enabled: true, overlay: ov) }
    var ptr = OverlayController.ScriptedPointer(x: -5000, y: -5000, down: false)
    ov.scriptedPointer = { ptr }
    defer { ov.cancelMove(); ptr = .init(x: -5000, y: -5000, down: false); spin(0.1); cap.stop(); ov.forceHide() }
    ov.position = .untenRechts
    ov.setDrive(.speaking); settle(ov); spin(0.4)
    // Umziehen mit ⌥ beginnen, bis die Ziel-Marke steht (wie umziehcheck).
    let w = ov.windowFrame, h = ov.sim.restHeadWorld, cl = ov.sim.toClient(h.x, h.y)
    let head = NSPoint(x: w.minX + cl.x, y: w.maxY - cl.y), s = NSScreen.main!.frame
    let goal = NSPoint(x: s.minX + s.width * 0.12, y: s.maxY - s.height * 0.15)
    func client(_ g: NSPoint) -> (Double, Double) { let f = ov.windowFrame; return (Double(g.x - f.minX), Double(f.maxY - g.y)) }
    ptr = .init(x: client(head).0, y: client(head).1, down: false, optionDown: true); spin(0.08)
    ptr.down = true; spin(0.08)
    for k in 1...24 {
        let a = Double(k) / 24, g = NSPoint(x: head.x + (goal.x - head.x) * a, y: head.y + (goal.y - head.y) * a)
        ptr = .init(x: client(g).0, y: client(g).1, down: true, optionDown: true); spin(0.025)
    }
    spin(0.3)
    try require(ov.isMoving && ov.moveMarkerVisible && ov.ownWindowIDs.count == 2, "Umziehen/Ziel-Marke nicht aktiv")
    let oldIDs = ov.ownWindowIDs
    for wid in oldIDs { detachFromActiveSpace(Int(wid)) }
    try require(diag(ov, "onActiveSpace") == 0 && diag(ov, "moveMarkerOnActiveSpace") == 0, "beide entzogen")
    reports.removeAll()
    let filters = capDiag(cap, "filterUpdates"), starts = capDiag(cap, "startAttempts")
    postSpaceChange()
    let newIDs = ov.ownWindowIDs
    try require(newIDs.count == 2 && Set(newIDs).isDisjoint(with: oldIDs), "beide Fenster ersetzt \(oldIDs) -> \(newIDs)")
    try require(reports == [newIDs] && newIDs[0] == CGWindowID(ov.testOnlyPanel.windowNumber), "genau eine Meldung [Figur, Marke]: \(reports)")
    try require(capDiag(cap, "filterUpdates") == filters + 1 && capDiag(cap, "startAttempts") == starts, "genau ein Filter-Nachzug")
    spin(0.15)
    try require(cap.streamFilterExcluded == newIDs && cap.current?.excluded == newIDs, "Aufnahme-Filter \(cap.streamFilterExcluded)")
    let fi = frontIndex(Int(newIDs[0])), mi = frontIndex(Int(newIDs[1]))
    try require(fi >= 0 && mi >= 0 && fi < mi, "Z-Reihenfolge Figur vor Marke (\(fi) / \(mi))")
    try require(diag(ov, "onActiveSpace") == 1 && diag(ov, "moveMarkerOnActiveSpace") == 1 && ov.isMoving, "danach beide auf dem aktiven Space, Umziehen läuft")
    print("  Figur + Ziel-Marke im selben Ereignis: 1 Meldung [Figur, Marke], 1 Filter-Nachzug, Figur vor Marke")
}

// MARK: Nachbesserung 2: Bauchgriff übersteht den Panel-Ersatz

func mouse(_ w: NSWindow, _ type: NSEvent.EventType, _ pt: NSPoint) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                       windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
}

func exerciseBellyGrip(_ renderer: BubbleRenderer) throws {
    let fm = FileManager.default
    let field = work.appendingPathComponent("belly-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: field, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: field) }
    let file = field.appendingPathComponent("ablage.txt")
    try Data("Superbubble Space-Prüfung".utf8).write(to: file)
    for mode in ["gesund", "Ersatz, mouseUp altes Fenster", "Ersatz, mouseUp neues Fenster"] {
        let (ov, _, _) = makeOverlay(renderer)
        let tray = BellyTray(restricted: false, tempRoot: field)
        ov.belly = tray
        defer { ov.forceHide(); tray.cleanup() }
        ov.setDrive(.holding)
        try require(tray.add(file: file) && tray.count == 1, "\(mode): Datei in die Ablage")
        settle(ov); spin(0.7)
        let id = tray.items[0].id
        func point(_ w: NSWindow) -> NSPoint {
            let view = w.contentView!.subviews[0]
            let pos = tray.items[0].position, cl = ov.sim.toClient(pos.x, pos.y)
            return view.convert(NSPoint(x: cl.x, y: view.isFlipped ? cl.y : view.bounds.height - cl.y), to: nil)
        }
        let old = ov.testOnlyPanel
        let pt = point(old)
        NSApp.sendEvent(mouse(old, .leftMouseDown, pt))
        try require(tray.pulledID == id, "\(mode): Griff beginnt nicht")
        if mode != "gesund" {
            detachFromActiveSpace(old.windowNumber); postSpaceChange(); spin(0.1)
            try require(ov.testOnlyPanel !== old && tray.pulledID == nil, "\(mode): Ersatz räumt den Griff nicht auf")
        }
        let fresh = ov.testOnlyPanel
        NSApp.sendEvent(mouse(mode.hasSuffix("neues Fenster") ? fresh : old, .leftMouseUp, pt))
        spin(0.15)
        try require(tray.pulledID == nil && tray.draggingItemID == nil && tray.count == 1 && tray.items[0].id == id, "\(mode): Griff hängt / Datei weg")
        try require(diag(ov, "bellyPullActive") == 0, "\(mode): Diagnose bellyPullActive")
        // Sofort erneut greifen (im aktuellen Fenster) und loslassen.
        spin(0.4)
        let p2 = point(fresh)
        NSApp.sendEvent(mouse(fresh, .leftMouseDown, p2))
        try require(tray.pulledID == id, "\(mode): erneuter Griff abgelehnt")
        NSApp.sendEvent(mouse(fresh, .leftMouseUp, p2)); spin(0.1)
        try require(tray.pulledID == nil && tray.count == 1, "\(mode): zweiter Griff hängt")
    }
    print("  Bauchgriff: Ersatz während des Griffs -> pulledID nil (mouseUp altes/neues Fenster), Datei bleibt, erneuter Griff sofort")
}

do {
    guard let device = MTLCreateSystemDefaultDevice() else { throw Failure(description: "kein Metal-Gerät") }
    let renderer = try BubbleRenderer(device: device, shaderSource: String(contentsOf: resources.appendingPathComponent("Shaders.metal")))
    print("SPACECHECK aktiver Space \(activeSpace), Schreibtische dieses Bildschirms \(displaySpaces)")
    try exerciseConfiguration()
    try exerciseRawRenewal()
    try exerciseHiddenZeroIdle(renderer)
    try exerciseVisible(renderer)
    try exerciseWakeAfterHide(renderer)
    try exerciseMarker()
    try exerciseCaptureWindow(renderer)
    try exerciseFilterGeometryOverlap(renderer)
    try exerciseCombinedRenewal(renderer)
    try exerciseBellyGrip(renderer)
    try exerciseSourceInvariants()
    print("SPACECHECK OK: \(passed) Prüfungen")
} catch {
    print("SPACECHECK FEHLER: \(error)")
    exit(1)
}
