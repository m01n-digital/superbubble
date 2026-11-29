// Space-Prüfung (28.11.2026): Figur und Ziel-Marke auf allen macOS-Schreibtischen.
// Schaltet NIE Spaces um, sendet keine Tastenkürzel, aktiviert keine App. Den Fehlerzustand vom 28.11. (WindowServer hat dem
// Sticky-Panel den aktiven Space entzogen) stellt die Prüfung ausschließlich an ihren EIGENEN Fenstern nach
// (SkyLight `SLSRemoveWindowsFromSpaces`, nur lesend sonst). Die App selbst nutzt keine private API.
import Cocoa
import Metal
import ScreenCaptureKit
import CoreMedia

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
    // Wie AppDelegate: Frische-Signal nur bei laufender Aufnahme.
    ov.backdropFrameClock = { cap.isRunning ? cap.lastDeliveredDisplayTime : nil }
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
    try require(diag(ov, "spaceDucks") == 0 && diag(ov, "spaceDuckSkips") == 0 && diag(ov, "spaceDuckActive") == 0, "verborgen: Space-Duck")
    print("  verborgen: 10 Space-Wechsel (5 davon beschädigt) -> 0 draw, 0 wake, 0 Aufnahme, 0 Erneuerung, 0 Space-Duck")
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

// MARK: Space-Duck-and-Pop (Schreibtischwechsel bei sichtbarer Figur)

func waitFor(_ timeout: Double, _ cond: () -> Bool) -> Bool {
    let t0 = Date()
    while !cond() { if Date().timeIntervalSince(t0) > timeout { return false }; spin(0.004) }
    return true
}
func show(_ ov: OverlayController) -> Double { ov.sim.showAmount }
func simDrive(_ ov: OverlayController) -> String { "\(ov.sim.drive)" }
let duckPB: CVPixelBuffer = {
    var pb: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true]
    CVPixelBufferCreate(nil, 64, 52, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
    return pb!
}()
/// Echter Lieferweg (Ring-Slot, Blit, Tor, frameDelivered) mit einer gewählten Anzeigezeit; wartet auf die Veröffentlichung.
func deliverFrame(_ cap: BackdropCapture, displayTime: UInt64) throws {
    let before = cap.gate.published
    guard let t = cap.gate.ticket(stream: ObjectIdentifier(cap), displayTime: displayTime) else { throw Failure(description: "kein Ticket (Aufnahme nicht aktiv)") }
    cap.deliverForTest(pixelBuffer: duckPB, ticket: t, displayTime: displayTime)
    try require(waitFor(1) { cap.gate.published > before && cap.lastDeliveredDisplayTime >= displayTime }, "Frame nicht veröffentlicht")
}
/// Sichtbar und ganz oben (Feder ausgeschwungen).
func up(_ ov: OverlayController, _ name: String) throws {
    try require(waitFor(2.5) { ov.presence == .visible && show(ov) > 0.97 && !ov.spaceDuckActive }, "\(name): Figur nicht oben (\(show(ov)))")
    spin(0.25)
}
/// Ein Duck bis zum Boden: Dauer in ms, Boden-Zustand geprüft (sichtbar, Display-Link läuft, transparenter Frame).
func duckToBottom(_ ov: OverlayController, _ name: String) throws -> Double {
    let t0 = CACurrentMediaTime()
    postSpaceChange()
    try require(ov.spaceDuckActive, "\(name): Space-Duck nicht ausgelöst")
    try require(waitFor(1) { ov.sim.spaceDuckAtBottom }, "\(name): kommt nicht unten an (\(show(ov)))")
    let ms = (CACurrentMediaTime() - t0) * 1000
    let clears = diag(ov, "clearFrames")
    try require(waitFor(0.5) { diag(ov, "clearFrames") > clears }, "\(name): kein transparenter Boden-Frame")
    try require(ov.presence == .visible && diag(ov, "viewPaused") == 0 && diag(ov, "windowVisible") == 1 && show(ov) == 0,
                "\(name): unten nicht sichtbar/Display-Link (presence \(ov.presence))")
    return ms
}

func exerciseSpaceDuck(_ renderer: BubbleRenderer) throws {
    let fm = FileManager.default
    let field = work.appendingPathComponent("duck-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: field, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: field) }

    // 1. Diktat mit Wut: Abtauchen ohne Zustandsverlust, wartet unten auf den ersten frischen Frame, taucht dann sofort auf.
    do {
        let (ov, cap, _) = makeOverlay(renderer)
        defer { cap.stop(); ov.forceHide() }
        ov.levelProvider = { (0.5, 0.3, 0, 0.9, 0) }
        ov.setDrive(.speaking); settle(ov); try up(ov, "Diktat")
        try require(waitFor(1) { ov.sim.anger > 0.6 } && cap.isRunning && cap.current != nil, "Diktat: Wut/Aufnahme")
        try deliverFrame(cap, displayTime: mach_absolute_time())   // alter Schreibtisch: Götterspeise läuft
        let starts = capDiag(cap, "startAttempts"), stops = capDiag(cap, "streamsStopped")
        let stale = mach_absolute_time()
        let ms = try duckToBottom(ov, "Diktat")
        try require(ms < 220, "Diktat: Abtauchen zu langsam \(Int(ms)) ms")
        try require(simDrive(ov) == "speaking" && ov.sim.anger > 0.6 && ov.sim.r > BubbleSim.baseRadius * 1.1,
                    "Diktat: Zustand unten verloren (drive \(simDrive(ov)), anger \(ov.sim.anger))")
        try require(diag(ov, "jellyBackdrop") == 1, "Diktat: Götterspeise unten auf Klassik-Gel zurückgesetzt")
        // Veralteter Frame (Anzeige vor dem Wechsel) zählt nicht.
        try deliverFrame(cap, displayTime: stale)
        spin(0.08)
        try require(ov.sim.spaceDuckAtBottom, "Diktat: taucht mit veraltetem Frame auf")
        let fresh = mach_absolute_time()
        try deliverFrame(cap, displayTime: fresh)
        try require(waitFor(0.15) { !ov.spaceDuckActive }, "Diktat: taucht mit frischem Frame nicht auf")
        try require(diag(ov, "spaceDuckPopsFresh") == 1 && diag(ov, "spaceDuckPopsTimeout") == 0, "Diktat: Zählung frisch")
        try require(waitFor(0.6) { show(ov) > 0.95 }, "Diktat: kommt nicht zügig hoch (\(show(ov)))")
        try require(show(ov) < 1.12 && simDrive(ov) == "speaking" && ov.sim.anger > 0.6 && ov.presence == .visible, "Diktat: nach dem Auftauchen")
        try require(capDiag(cap, "startAttempts") == starts && capDiag(cap, "streamsStopped") == stops && cap.isRunning,
                    "Diktat: Aufnahme neu gestartet/gestoppt")
        try up(ov, "Diktat danach")
        // 1b. Kein frischer Frame (statischer Schreibtisch / Pause): Maximal-Wartezeit, nie hängen.
        _ = try duckToBottom(ov, "statisch")
        try require(waitFor(0.6) { !ov.spaceDuckActive }, "statisch: hängt unten")
        let waited = ov.diagnostics["spaceDuckLastBottomMs"] as? Double ?? -1
        try require(diag(ov, "spaceDuckPopsTimeout") == 1 && waited >= OverlayController.spaceDuckFreshTimeout * 1000 - 1 && waited < 330,
                    "statisch: Maximal-Wartezeit \(waited) ms")
        try up(ov, "statisch danach")
        // 1c. Frischer Frame schon während des Abtauchens: unten nur der kurze Boden-Moment.
        postSpaceChange()
        try deliverFrame(cap, displayTime: mach_absolute_time())
        try require(waitFor(0.8) { diag(ov, "spaceDuckPopsFresh") == 2 && !ov.spaceDuckActive }, "früh frisch: taucht nicht auf")
        let early = ov.diagnostics["spaceDuckLastBottomMs"] as? Double ?? -1
        try require(early < 90, "früh frisch: wartet unnötig \(early) ms")
        try up(ov, "früh frisch danach")
        print("  Space-Duck Diktat: unten nach \(Int(ms)) ms (Wut/Antrieb/Götterspeise erhalten), veralteter Frame ignoriert, frischer Frame -> sofort hoch; statisch \(Int(waited)) ms Maximal-Wartezeit; früh frisch \(Int(early)) ms")
    }

    // 2. Nachdenken ohne Götterspeise bzw. ohne laufende Aufnahme: direkt wieder heraus.
    do {
        let (ov, cap, _) = makeOverlay(renderer)
        defer { cap.stop(); ov.forceHide() }
        ov.setDrive(.thinking); settle(ov); try up(ov, "Denken")
        try require(waitFor(1) { ov.sim.think > 0.9 }, "Denken: Nachdenk-Gewicht")
        ov.applyOptics(lightMode: .standard, jellyEnabled: false, jellyStrength: 0.79)
        _ = try duckToBottom(ov, "Denken ohne Götterspeise")
        try require(ov.sim.think > 0.9 && simDrive(ov) == "thinking", "Denken: Zustand unten")
        try require(waitFor(0.3) { !ov.spaceDuckActive }, "Denken ohne Götterspeise: kein direktes Auftauchen")
        try require(diag(ov, "spaceDuckPopsDirect") == 1 && (ov.diagnostics["spaceDuckLastBottomMs"] as? Double ?? 99) < 90, "Denken: direkt")
        try up(ov, "Denken danach")
        ov.applyOptics(lightMode: .standard, jellyEnabled: true, jellyStrength: 0.79)
        ov.backdropFrameClock = { nil }                    // Götterspeise an, aber keine laufende Aufnahme
        _ = try duckToBottom(ov, "Denken ohne Aufnahme")
        try require(waitFor(0.3) { !ov.spaceDuckActive } && diag(ov, "spaceDuckPopsDirect") == 2, "Denken ohne Aufnahme: direkt")
        try up(ov, "Denken ohne Aufnahme danach")
        try require(ov.sim.think > 0.9 && simDrive(ov) == "thinking", "Denken: nach dem Auftauchen")
        print("  Space-Duck Denken: ohne Götterspeise / ohne Aufnahme direkt nach dem Boden-Moment wieder oben, Nachdenken erhalten")
    }

    // 3. Bauch-Ablage: Dateien, Standby-Gesicht und Ablage bleiben vollständig unangetastet.
    do {
        let (ov, cap, _) = makeOverlay(renderer)
        let tray = BellyTray(restricted: false, tempRoot: field)
        ov.belly = tray
        defer { cap.stop(); ov.forceHide(); tray.cleanup() }
        var files: [URL] = []
        for i in 0..<3 { let f = field.appendingPathComponent("ablage-\(i).txt"); try Data("Space-Duck \(i)".utf8).write(to: f); files.append(f) }
        ov.setDrive(.holding)
        for f in files { try require(tray.add(file: f), "Bauch: Datei") }
        settle(ov); try up(ov, "Bauch")
        try require(waitFor(1) { ov.sim.standby == 1 }, "Bauch: Standby-Gesicht")
        let ids = tray.items.map(\.id)
        _ = try duckToBottom(ov, "Bauch")
        try require(tray.items.map(\.id) == ids && ov.sim.standby == 1 && simDrive(ov) == "holding" && diag(ov, "bellyCount") == 3,
                    "Bauch: unten verändert (standby \(ov.sim.standby), count \(tray.count))")
        try deliverFrame(cap, displayTime: mach_absolute_time())
        try require(waitFor(0.15) { !ov.spaceDuckActive }, "Bauch: taucht nicht auf")
        try up(ov, "Bauch danach")
        try require(tray.items.map(\.id) == ids && ov.sim.standby == 1 && simDrive(ov) == "holding" && tray.pulledID == nil, "Bauch: nach dem Auftauchen")
        // 3b. Neuer Antrieb während des Duck (Diktat beginnt mit vollem Bauch): läuft mit dem neuen Antrieb weiter.
        _ = try duckToBottom(ov, "Antriebswechsel")
        ov.setDrive(.speaking)
        try require(ov.spaceDuckActive && ov.presence == .visible && simDrive(ov) == "speaking", "Antriebswechsel: Duck abgebrochen")
        try deliverFrame(cap, displayTime: mach_absolute_time())
        try require(waitFor(0.15) { !ov.spaceDuckActive }, "Antriebswechsel: taucht nicht auf"); try up(ov, "Antriebswechsel danach")
        try require(simDrive(ov) == "speaking" && tray.count == 3, "Antriebswechsel: Zustand")
        ov.setDrive(.holding); spin(0.3)
        print("  Space-Duck Bauch: 3 Dateien, Standby-Gesicht und Antrieb unten und danach unverändert; neuer Antrieb im Duck läuft weiter")
    }

    // 4. Interaktions-Schutz: nie aus der Hand abtauchen.
    do {
        let (ov, cap, _) = makeOverlay(renderer)
        let tray = BellyTray(restricted: false, tempRoot: field)
        ov.belly = tray
        var ptr = OverlayController.ScriptedPointer(x: -5000, y: -5000, down: false)
        ov.scriptedPointer = { ptr }
        defer { ov.cancelMove(); ptr = .init(x: -5000, y: -5000, down: false); spin(0.1); cap.stop(); ov.forceHide(); tray.cleanup() }
        let f = field.appendingPathComponent("griff.txt"); try Data("Griff".utf8).write(to: f)
        ov.setDrive(.holding); try require(tray.add(file: f), "Schutz: Datei")
        settle(ov); try up(ov, "Schutz"); spin(0.4)
        func noDuck(_ name: String) throws {
            let ducks = diag(ov, "spaceDucks"), skips = diag(ov, "spaceDuckSkips")
            postSpaceChange(); spin(0.15)
            try require(diag(ov, "spaceDucks") == ducks && diag(ov, "spaceDuckSkips") == skips + 1 && !ov.spaceDuckActive && show(ov) > 0.9,
                        "\(name): Duck aus der Hand (\(show(ov)))")
        }
        // a) Bauchgriff (begonnen, vor der Auslöseschwelle)
        let panel = ov.testOnlyPanel, view = panel.contentView!.subviews[0]
        let pos = tray.items[0].position, cl = ov.sim.toClient(pos.x, pos.y)
        let pt = view.convert(NSPoint(x: cl.x, y: view.isFlipped ? cl.y : view.bounds.height - cl.y), to: nil)
        NSApp.sendEvent(mouse(panel, .leftMouseDown, pt))
        try require(tray.pulledID != nil, "Schutz: Bauchgriff beginnt nicht")
        try noDuck("Bauchgriff")
        NSApp.sendEvent(mouse(panel, .leftMouseUp, pt)); spin(0.2)
        try require(tray.pulledID == nil && tray.count == 1, "Schutz: Bauchgriff hängt")
        // b) Datei-Drag von außen nähert sich (eigenes, benanntes Pasteboard, nie das allgemeine)
        let board = NSPasteboard(name: NSPasteboard.Name("superbubble-spacecheck-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        ov.dragPasteboard = board
        board.clearContents(); board.writeObjects([f as NSURL])   // neuer Drag: changeCount steigt (wie AppKit beim Drag-Beginn)
        let c = ov.contentFrame
        ov.externalDragEvent(at: NSPoint(x: c.midX, y: c.midY), released: false)
        try require(diag(ov, "bellyDragWake") == 0 && ov.dragPasteboard === board, "Schutz: Drag-Vorbedingung")
        try noDuck("Datei-Drag (Annäherung)")
        // c) Drag über dem Panel (AppKit-Ziel)
        let h = ov.sim.restHeadWorld, hc = ov.sim.toClient(h.x, h.y)
        _ = ov.dropOperation(types: [.fileURL], mask: .copy, at: NSPoint(x: hc.x, y: hc.y))
        try noDuck("Datei-Drag (über dem Panel)")
        ov.externalDragEvent(at: NSPoint(x: c.midX, y: c.midY), released: true)
        _ = ov.dropOperation(types: [], mask: [], at: NSPoint(x: -999, y: -999))
        ov.dragPasteboard = nil; spin(0.2)
        // d) Figur gegriffen (ohne ⌥)
        let w = ov.windowFrame, head = NSPoint(x: w.minX + hc.x, y: w.maxY - hc.y)
        func client(_ g: NSPoint) -> (Double, Double) { let f = ov.windowFrame; return (Double(g.x - f.minX), Double(f.maxY - g.y)) }
        ptr = .init(x: client(head).0, y: client(head).1, down: false); spin(0.08)
        ptr.down = true
        try require(waitFor(0.5) { ov.sim.pointerDown }, "Schutz: Griff beginnt nicht")
        try noDuck("Griff")
        ptr.down = false; spin(0.3)
        // e) Umziehen (⌥ gezogen, Figur gelöst)
        let s = NSScreen.main!.frame, goal = NSPoint(x: s.minX + s.width * 0.12, y: s.maxY - s.height * 0.15)
        ptr = .init(x: client(head).0, y: client(head).1, down: false, optionDown: true); spin(0.08)
        ptr.down = true; spin(0.08)
        for k in 1...24 {
            let a = Double(k) / 24, g = NSPoint(x: head.x + (goal.x - head.x) * a, y: head.y + (goal.y - head.y) * a)
            ptr = .init(x: client(g).0, y: client(g).1, down: true, optionDown: true); spin(0.025)
        }
        try require(waitFor(0.5) { ov.isMoving }, "Schutz: Umziehen beginnt nicht")
        let ducks = diag(ov, "spaceDucks"), skips = diag(ov, "spaceDuckSkips")
        postSpaceChange(); spin(0.1)
        try require(diag(ov, "spaceDucks") == ducks && diag(ov, "spaceDuckSkips") == skips + 1 && !ov.spaceDuckActive && ov.isMoving, "Umziehen: Duck")
        ov.cancelMove(); ptr = .init(x: -5000, y: -5000, down: false); spin(0.3)
        print("  Space-Duck Schutz: Bauchgriff, Datei-Drag (Annäherung + über dem Panel), Griff, Umziehen -> kein Duck (je 1 Skip)")
    }

    // 5. Schnelles Mehrfach-Wischen: bleibt unten, bis der NEUESTE Schreibtisch frisch ist; nie hängen, kein Timer.
    do {
        let (ov, cap, _) = makeOverlay(renderer)
        defer { cap.stop(); ov.forceHide() }
        ov.setDrive(.speaking); settle(ov); try up(ov, "Mehrfach")
        try deliverFrame(cap, displayTime: mach_absolute_time())
        postSpaceChange(); spin(0.04)                 // mitten im Abtauchen
        postSpaceChange()
        try require(waitFor(1) { ov.sim.spaceDuckAtBottom }, "Mehrfach: unten")
        let between = mach_absolute_time()
        spin(0.05)
        postSpaceChange()                             // dritter Wechsel, während sie unten wartet
        try deliverFrame(cap, displayTime: between)   // frisch für Wechsel 2, aber nicht für den neuesten
        spin(0.1)
        try require(ov.sim.spaceDuckAtBottom, "Mehrfach: taucht vor dem neuesten Schreibtisch auf")
        try deliverFrame(cap, displayTime: mach_absolute_time())
        try require(waitFor(0.15) { !ov.spaceDuckActive }, "Mehrfach: taucht nicht auf")
        spin(0.06)                                    // vierter Wechsel mitten im Auftauchen
        try require(show(ov) > 0.05 && show(ov) < 0.97, "Mehrfach: nicht im Auftauchen (\(show(ov)))")
        postSpaceChange()
        try require(ov.spaceDuckActive, "Mehrfach: Wechsel im Auftauchen taucht nicht wieder ab")
        try require(waitFor(1) { !ov.spaceDuckActive } && diag(ov, "spaceDuckPopsTimeout") == 1, "Mehrfach: hängt nach Wechsel im Auftauchen")
        try up(ov, "Mehrfach danach")
        try require(diag(ov, "spaceDucks") == 2 && diag(ov, "spaceDuckRestarts") == 2 && diag(ov, "spaceDuckPopsFresh") == 1,
                    "Mehrfach: Zählung \(diag(ov, "spaceDucks"))/\(diag(ov, "spaceDuckRestarts"))")
        try require(simDrive(ov) == "speaking" && ov.presence == .visible, "Mehrfach: Zustand")
        print("  Space-Duck Mehrfach-Wischen: 4 Wechsel (Abtauchen, unten, Auftauchen) -> 2 Ducks + 2 Neustarts, wartet auf den neuesten, kein Hängen")
    }

    // 6. Aktivitätsende / forceHide während des Duck: kein Wiederauftauchen, sauber in Zero-Idle.
    for (name, drive, atBottom, reaction) in [("Diktat endet unten", BubbleSim.Drive.speaking, true, true), ("Diktat endet im Abtauchen", .speaking, false, false),
                                             ("Bauch geleert unten", .holding, true, false), ("Denken endet unten", .thinking, true, true)] {
        let (ov, cap, _) = makeOverlay(renderer)
        defer { cap.stop(); ov.forceHide() }
        ov.setDrive(drive); settle(ov); try up(ov, name)
        let hides = diag(ov, "hideCount")
        if atBottom { _ = try duckToBottom(ov, name) } else { postSpaceChange(); spin(0.03); try require(show(ov) > 0.05 && ov.spaceDuckActive, "\(name): nicht im Abtauchen") }
        if reaction { ov.playReaction(.aha) }
        let atAbort = show(ov)
        ov.setDrive(.none)
        try require(!ov.spaceDuckActive && diag(ov, "spaceDuckAborts") == 1, "\(name): Duck nicht abgebrochen")
        var peak = show(ov)
        try require(waitFor(1) { peak = max(peak, show(ov)); return ov.presence == .hidden }, "\(name): nicht verborgen")
        try require(peak <= atAbort + 0.01 && diag(ov, "hideCount") == hides + 1, "\(name): ploppt wieder hoch (\(peak) > \(atAbort))")
        try require(diag(ov, "spaceDuckPopsFresh") + diag(ov, "spaceDuckPopsTimeout") + diag(ov, "spaceDuckPopsDirect") == 0, "\(name): Pop gezählt")
        let draws = diag(ov, "drawCallbacks")
        postSpaceChange(); spin(0.35)
        try require(diag(ov, "drawCallbacks") <= draws + 1 && diag(ov, "drawCallbacksWhileHidden") == 0 && diag(ov, "viewPaused") == 1
                    && !cap.isRunning && diag(ov, "spaceDucks") == 1 && diag(ov, "windowVisible") == 0, "\(name): kein Zero-Idle")
    }
    do {
        let (ov, cap, _) = makeOverlay(renderer)
        defer { cap.stop(); ov.forceHide() }
        ov.setDrive(.speaking); settle(ov); try up(ov, "forceHide")
        _ = try duckToBottom(ov, "forceHide")
        ov.forceHide()
        try require(ov.presence == .hidden && !ov.spaceDuckActive && diag(ov, "spaceDuckAborts") == 1 && !cap.isRunning, "forceHide: Duck/Aufnahme")
        let draws = diag(ov, "drawCallbacks"); spin(0.3)
        try require(diag(ov, "drawCallbacks") <= draws + 1 && diag(ov, "drawCallbacksWhileHidden") == 0, "forceHide: zeichnet weiter")
        // Nächstes Aufwachen beginnt normal (kein hängender Duck-Zustand).
        ov.setDrive(.speaking); settle(ov); try up(ov, "nach forceHide")
        try require(!ov.spaceDuckActive && ov.presence == .visible, "nach forceHide: Zustand")
    }
    print("  Space-Duck Ende: Diktat/Denken/Bauch enden im Duck (unten + im Abtauchen, mit Abschluss-Reaktion) -> kein Hochploppen, Zero-Idle; forceHide sofort")

    // 7. Positionswechsel während des Duck: kein Konflikt, die Figur wächst an der neuen Stelle normal heraus.
    do {
        let (ov, cap, _) = makeOverlay(renderer)
        defer { ov.position = .untenRechts; cap.stop(); ov.forceHide() }
        ov.position = .untenRechts
        ov.setDrive(.speaking); settle(ov); try up(ov, "Position")
        _ = try duckToBottom(ov, "Position")
        ov.position = .untenLinks
        try require(!ov.spaceDuckActive && diag(ov, "spaceDuckAborts") == 1, "Position: Duck nicht beendet")
        try up(ov, "Position neu")
        try require(ov.sim.position == .untenLinks && simDrive(ov) == "speaking", "Position: Zustand")
        print("  Space-Duck Positionswechsel: Duck beendet, normales Herauswachsen an der neuen Kante")
    }
}

// MARK: Space-Duck Nachbesserung (Review 28.11.2026): späte Reaktion, Abbruch im Rückzug, undatierte Frames

/// Ab dem Aufruf bis zum Verbergen: größter Anstieg über das zwischenzeitliche Minimum.
func riseUntilHidden(_ ov: OverlayController, timeout: Double) -> (rise: Double, hidden: Bool, ms: Double) {
    var lo = show(ov), rise = 0.0
    let t0 = CACurrentMediaTime()
    let hidden = waitFor(timeout) { let v = show(ov); lo = min(lo, v); rise = max(rise, v - lo); return ov.presence == .hidden }
    return (rise, hidden, (CACurrentMediaTime() - t0) * 1000)
}
/// Im laufenden Rückzug bei showAmount im Band anhalten (der Duck ist danach noch aktiv).
func diveInto(_ ov: OverlayController, below: Double, _ name: String) throws -> Double {
    postSpaceChange()
    try require(waitFor(0.5) { show(ov) <= below }, "\(name): Rückzug erreicht \(below) nicht")
    let v = show(ov)
    try require(ov.spaceDuckActive && v > 0.15, "\(name): nicht mehr im Rückzug (\(v))")
    return v
}
/// Lokaler Sample-Puffer (kein ScreenCaptureKit), Host-PTS = jetzt; optional mit `.displayTime`-Anhang.
func sampleBuffer(_ pb: CVPixelBuffer, displayTime: UInt64?) throws -> CMSampleBuffer {
    var fd: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &fd)
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
    var sb: CMSampleBuffer?
    guard let f = fd, CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: f, sampleTiming: &timing,
                                                                sampleBufferOut: &sb) == noErr, let b = sb else { throw Failure(description: "CMSampleBuffer") }
    if let t = displayTime {
        guard let arr = CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: true), CFArrayGetCount(arr) > 0 else { throw Failure(description: "Anhänge") }
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(dict, Unmanaged.passUnretained(SCStreamFrameInfo.displayTime.rawValue as CFString).toOpaque(),
                             Unmanaged.passUnretained(NSNumber(value: t)).toOpaque())
    }
    return b
}

func exerciseSpaceDuckFixes(_ renderer: BubbleRenderer) throws {
    // Befund 1: Abschluss-Reaktion vor und nach dem Aktivitätsende mitten im Rückzug -> kein Wiederanstieg, zügig Zero-Idle.
    var report1: [String] = []
    for reaction in [BubbleSim.Reaction.aha, .confused] {
        for reactionFirst in [true, false] {
            let name = "Reaktion \(reaction.rawValue) \(reactionFirst ? "vor" : "nach") Aktivitätsende"
            let (ov, cap, _) = makeOverlay(renderer)
            defer { cap.stop(); ov.forceHide() }
            ov.setDrive(.thinking); settle(ov); try up(ov, name)
            let v = try diveInto(ov, below: 0.65, name)
            if reactionFirst { ov.playReaction(reaction); ov.setDrive(.none) } else { ov.setDrive(.none); ov.playReaction(reaction) }
            try require(ov.sim.reaction == nil && !ov.spaceDuckActive, "\(name): Reaktion angenommen")
            let r = riseUntilHidden(ov, timeout: 0.6)
            try require(r.hidden && r.rise <= 0.002, "\(name): ab \(String(format: "%.3f", v)) wieder +\(String(format: "%.3f", r.rise)), verborgen \(r.hidden) nach \(Int(r.ms)) ms")
            try require(diag(ov, "spaceDuckReactionsSuppressed") == (reactionFirst ? 0 : 1) && diag(ov, "spaceDuckAborts") == 1, "\(name): Zählung")
            let draws = diag(ov, "drawCallbacks"); spin(0.25)
            try require(diag(ov, "drawCallbacks") <= draws + 1 && diag(ov, "viewPaused") == 1 && !cap.isRunning, "\(name): kein Zero-Idle")
            // Nächster echter Antrieb: Reaktionen gelten wieder.
            ov.setDrive(.speaking); settle(ov); try up(ov, "\(name), danach")
            ov.playReaction(reaction)
            try require(ov.sim.reaction == reaction, "\(name): Reaktion danach weiter gesperrt")
            report1.append("\(reaction.rawValue)/\(reactionFirst ? "vor" : "nach"): ab \(String(format: "%.2f", v)) Anstieg \(String(format: "%.3f", r.rise)), \(Int(r.ms)) ms")
        }
    }
    print("  Nachbesserung 1: " + report1.joined(separator: "; ") + " -> kein Hochploppen, Zero-Idle, danach Reaktionen wieder frei")

    // Befund 2a, Simulation: Abbruch mitten im Rückzug bei 60 und 120 Hz -> sofort wieder nach oben, nie tiefer.
    var report2: [String] = []
    for hz in [60.0, 120.0] {
        for cut in [0.75, 0.45] {
            let sim = BubbleSim(), dt = 1 / hz
            func step() { sim.advanceClock(by: dt); _ = sim.physics(dt) }
            sim.setDrive(.speaking)
            for _ in 0..<Int(2 * hz) { step() }
            try require(sim.showAmount > 0.97, "Sim \(Int(hz)) Hz: nicht oben")
            sim.beginSpaceDuck()
            var n = 0
            while sim.showAmount > cut && n < 200 { step(); n += 1 }
            let start = sim.showAmount
            try require(sim.spaceDucking && start > 0.15 && start <= cut, "Sim \(Int(hz)) Hz: Rückzug \(start)")
            sim.endSpaceDuck(pop: true)
            step()
            let first = sim.showAmount
            var lo = first, t = 0
            while sim.showAmount <= 0.95 && t < Int(hz) { step(); lo = min(lo, sim.showAmount); t += 1 }
            try require(first > start && lo >= first && sim.showAmount > 0.95,
                        "Sim \(Int(hz)) Hz ab \(start): erster Schritt \(first), Minimum \(lo), Ende \(sim.showAmount)")
            report2.append("\(Int(hz)) Hz \(String(format: "%.2f", start))→\(String(format: "%.3f", first))")
        }
    }
    // Befund 2a, Overlay: Datei-Drag bzw. Drag über dem Panel erreicht die Figur mitten im Rückzug.
    for (name, overPanel, cut) in [("Datei-Drag (Annäherung)", false, 0.75), ("Datei-Drag über dem Panel", true, 0.75), ("Datei-Drag über dem Panel, tiefer", true, 0.55)] {
        let (ov, cap, _) = makeOverlay(renderer)
        let field = work.appendingPathComponent("duckfix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: field, withIntermediateDirectories: true)
        let tray = BellyTray(restricted: false, tempRoot: field)
        ov.belly = tray
        let board = NSPasteboard(name: NSPasteboard.Name("superbubble-spacecheck-\(UUID().uuidString)"))
        defer { board.releaseGlobally(); cap.stop(); ov.forceHide(); tray.cleanup(); try? FileManager.default.removeItem(at: field) }
        let f = field.appendingPathComponent("drag.txt"); try Data("Drag".utf8).write(to: f)
        ov.setDrive(.speaking); settle(ov); try up(ov, name)
        ov.dragPasteboard = board
        board.clearContents(); board.writeObjects([f as NSURL])
        let pops = diag(ov, "spaceDuckPopsInteraction")
        let start = try diveInto(ov, below: cut, name)
        let c = ov.contentFrame
        if overPanel { _ = ov.dropOperation(types: [.fileURL], mask: .copy, at: NSPoint(x: c.width / 2, y: c.height / 2)) }
        else { ov.externalDragEvent(at: NSPoint(x: c.midX, y: c.midY), released: false) }
        var lo = start
        try require(waitFor(1) { lo = min(lo, show(ov)); return show(ov) > 0.95 }, "\(name): kommt nicht wieder hoch (\(show(ov)))")
        try require(diag(ov, "spaceDuckPopsInteraction") == pops + 1 && !ov.spaceDuckActive && lo >= start,
                    "\(name): ab \(start) Minimum \(lo), Abbrüche \(diag(ov, "spaceDuckPopsInteraction") - pops)")
        report2.append("\(name) \(String(format: "%.2f", start)), Minimum \(String(format: "%.2f", lo))")
        ov.externalDragEvent(at: NSPoint(x: c.midX, y: c.midY), released: true)
        _ = ov.dropOperation(types: [], mask: [], at: NSPoint(x: -999, y: -999))
        ov.dragPasteboard = nil
    }
    print("  Nachbesserung 2a: " + report2.joined(separator: "; ") + " -> sofort wieder nach oben, nie unter den Abbruchwert")

    // Befund 2b: laufender Duck + Bauchgriff + zweite Meldung mit Panel-Erneuerung vor dem nächsten draw().
    do {
        let field = work.appendingPathComponent("duckgrip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: field, withIntermediateDirectories: true)
        let (ov, cap, _) = makeOverlay(renderer)
        let tray = BellyTray(restricted: false, tempRoot: field)
        ov.belly = tray
        defer { cap.stop(); ov.forceHide(); tray.cleanup(); try? FileManager.default.removeItem(at: field) }
        let f = field.appendingPathComponent("griff.txt"); try Data("Griff".utf8).write(to: f)
        ov.setDrive(.holding); try require(tray.add(file: f), "2b: Datei")
        settle(ov); try up(ov, "2b"); spin(0.4)
        let old = ov.testOnlyPanel, view = old.contentView!.subviews[0]
        let pos = tray.items[0].position, cl = ov.sim.toClient(pos.x, pos.y)
        let pt = view.convert(NSPoint(x: cl.x, y: view.isFlipped ? cl.y : view.bounds.height - cl.y), to: nil)
        let skips = diag(ov, "spaceDuckSkips"), pops = diag(ov, "spaceDuckPopsInteraction"), renews = diag(ov, "spaceReasserts")
        // Alles ohne Run-Loop-Durchlauf (kein draw() dazwischen): Duck starten, Panel entziehen, Kachel greifen, zweite Meldung.
        postSpaceChange()
        try require(ov.spaceDuckActive, "2b: Duck läuft nicht")
        removeFromSpaces(cid, [old.windowNumber] as CFArray, [activeSpace] as CFArray)
        var w = 0; while old.isOnActiveSpace && w < 50 { usleep(10_000); w += 1 }
        try require(!old.isOnActiveSpace, "2b: Panel nicht entzogen")
        NSApp.sendEvent(mouse(old, .leftMouseDown, pt))
        try require(tray.pulledID != nil, "2b: Kachelgriff beginnt nicht")
        let start = show(ov)
        postSpaceChange()
        try require(ov.testOnlyPanel !== old && diag(ov, "spaceReasserts") == renews + 1 && tray.pulledID == nil, "2b: Panel nicht erneuert / Griff nicht gelöst")
        try require(diag(ov, "spaceDuckSkips") == skips + 1 && diag(ov, "spaceDuckPopsInteraction") == pops + 1 && !ov.spaceDuckActive,
                    "2b: Skip \(diag(ov, "spaceDuckSkips") - skips), Abbruch \(diag(ov, "spaceDuckPopsInteraction") - pops), Duck aktiv \(ov.spaceDuckActive)")
        var lo = start
        try require(waitFor(1) { lo = min(lo, show(ov)); return show(ov) > 0.95 } && lo > 0.9 && !ov.sim.spaceDuckAtBottom,
                    "2b: taucht ab (Minimum \(lo))")
        NSApp.sendEvent(mouse(old, .leftMouseUp, pt)); spin(0.15)
        try require(tray.count == 1 && tray.pulledID == nil && simDrive(ov) == "holding", "2b: Ablage danach")
        print("  Nachbesserung 2b: Duck + Kachelgriff + Erneuerung im selben Takt -> Panel ersetzt, 1 Skip, 1 Interaktions-Abbruch, Minimum \(String(format: "%.2f", lo)), kein Boden")
    }

    // Befund 3: alter Puffer ohne .displayTime über den echten Sample-Callback -> gezeigt, aber nicht frisch.
    do {
        let (ov, cap, _) = makeOverlay(renderer)
        defer { cap.stop(); ov.forceHide() }
        ov.setDrive(.speaking); settle(ov); try up(ov, "undatiert")
        try deliverFrame(cap, displayTime: mach_absolute_time())
        // Ungestartetes SCStream-Objekt nur als Identität am Prüf-Tor (keine Aufnahme, kein Systemdialog).
        let stream = SCStream(filter: SCContentFilter(), configuration: SCStreamConfiguration(), delegate: nil)
        guard let gen = cap.gate.ticket(stream: ObjectIdentifier(cap), displayTime: mach_absolute_time())?.gen,
              cap.gate.activate(stream: ObjectIdentifier(stream), expectedGen: gen, uvOrigin: .zero, uvSize: CGSize(width: 1, height: 1))
        else { throw Failure(description: "undatiert: Prüf-Tor") }
        func callback(_ sb: CMSampleBuffer) throws {
            try require(waitFor(1) { cap.framesInFlightForTest == 0 }, "undatiert: Kopie offen")
            let before = cap.gate.published
            cap.stream(stream, didOutputSampleBuffer: sb, of: .screen)
            try require(waitFor(1) { cap.gate.published > before && cap.framesInFlightForTest == 0 }, "undatiert: Frame nicht gezeigt")
            spin(0.02)   // frameDelivered auf dem Hauptthread
        }
        for round in ["Timeout", "datiert"] {
            let old = try sampleBuffer(duckPB, displayTime: nil)          // vor dem Wechsel erzeugt
            let mark = cap.lastDeliveredDisplayTime, fresh0 = diag(ov, "spaceDuckPopsFresh"), timeout0 = diag(ov, "spaceDuckPopsTimeout")
            let delivered0 = capDiag(cap, "framesDelivered")
            _ = try duckToBottom(ov, "undatiert \(round)")
            try callback(old)
            try require(capDiag(cap, "framesDelivered") == delivered0 + 1 && diag(ov, "jellyBackdrop") == 1, "undatiert \(round): nicht gerendert")
            try require(cap.lastDeliveredDisplayTime == mark, "undatiert \(round): Frische-Marke fortgeschrieben")
            spin(0.06)
            try require(ov.sim.spaceDuckAtBottom && diag(ov, "spaceDuckPopsFresh") == fresh0, "undatiert \(round): gilt als frisch")
            if round == "datiert" {
                try callback(try sampleBuffer(duckPB, displayTime: mach_absolute_time()))
                try require(cap.lastDeliveredDisplayTime > mark, "datiert: Marke nicht fortgeschrieben (Anhang nicht gelesen)")
                try require(waitFor(0.15) { !ov.spaceDuckActive } && diag(ov, "spaceDuckPopsFresh") == fresh0 + 1, "datiert: taucht nicht frisch auf")
            } else {
                try require(waitFor(0.6) { !ov.spaceDuckActive } && diag(ov, "spaceDuckPopsTimeout") == timeout0 + 1 && diag(ov, "spaceDuckPopsFresh") == fresh0,
                            "Timeout: kein Auftauchen über die Maximal-Wartezeit")
            }
            try up(ov, "undatiert \(round) danach")
        }
        print("  Nachbesserung 3: undatierter alter Puffer über den echten Callback -> gerendert, Marke unverändert, nicht frisch; danach Timeout bzw. datierter Frame -> frisch")
    }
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
    try exerciseSpaceDuck(renderer)
    try exerciseSpaceDuckFixes(renderer)
    try exerciseSourceInvariants()
    print("SPACECHECK OK: \(passed) Prüfungen")
} catch {
    print("SPACECHECK FEHLER: \(error)")
    exit(1)
}
