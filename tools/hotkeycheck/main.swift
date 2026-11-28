import Cocoa

// Logik-Prüfung der Diktier-Taste ohne echte Tastatur: speist Ereignisfolgen direkt in HotkeyMonitor.handle(...)
// und prüft die gemeldeten Übergänge. Installiert KEINEN Tasten-Monitor und berührt keine anderen Apps.
// Aufruf: tools/hotkeycheck/run.sh
var failures = 0
func check(_ name: String, _ got: [String], _ want: [String]) {
    let ok = got == want
    if !ok { failures += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(ok ? "" : " – erhalten \(got), erwartet \(want)")")
}

let RCMD: UInt = 0x10, LCMD: UInt = 0x08, CMD: UInt = 0x100000
let ROPT: UInt = 0x40, OPT: UInt = 0x80000, FN: UInt = 0x800000, SHIFT: UInt = 0x20000

func run(_ key: HotkeyMonitor.Key, _ events: [(flags: Bool, code: UInt16, raw: UInt, t: Double)]) -> [String] {
    let m = HotkeyMonitor(key: key)
    var log = [String]()
    m.onPress = { log.append("press") }
    m.onRelease = { held, chord in log.append(String(format: "release(%.2f,%@)", held, chord ? "chord" : "allein")) }
    m.onChord = { log.append("chord") }
    m.onEscape = { _ in log.append("esc") }
    m.updateEscapeCapture(dictating: true, moving: false, testRun: true, trusted: false)
    for e in events { m.handle(isFlagsChanged: e.flags, keyCode: e.code, flagsRaw: e.raw, isRepeat: false, now: e.t) }
    return log
}

check("⌘ Rechts: tippen", run(.rightCommand, [(true, 54, CMD | RCMD, 0), (true, 54, 0, 0.10)]), ["press", "release(0.10,allein)"])
check("⌘ Rechts: halten", run(.rightCommand, [(true, 54, CMD | RCMD, 0), (true, 54, 0, 1.50)]), ["press", "release(1.50,allein)"])
check("⌘ Links löst nichts aus", run(.rightCommand, [(true, 55, CMD | LCMD, 0), (true, 55, 0, 0.2)]), [])
check("⌥ Rechts löst bei gewählter ⌘ Rechts nichts aus", run(.rightCommand, [(true, 61, OPT | ROPT, 0), (true, 61, 0, 0.2)]), [])
check("⌘ Rechts löst bei gewählter ⌥ Rechts nichts aus", run(.rightOption, [(true, 54, CMD | RCMD, 0), (true, 54, 0, 0.2)]), [])
check("Linke ⌘ gehalten: Loslassen der rechten ⌘ wird trotzdem erkannt",
      run(.rightCommand, [(true, 55, CMD | LCMD, 0), (true, 54, CMD | LCMD | RCMD, 0.1), (true, 54, CMD | LCMD, 0.6), (true, 55, 0, 0.9)]),
      ["press", "release(0.50,allein)"])
check("Tastenkürzel ⌘ Rechts + C", run(.rightCommand, [(true, 54, CMD | RCMD, 0), (false, 8, CMD | RCMD, 0.05), (true, 54, 0, 0.15)]),
      ["press", "chord", "release(0.15,chord)"])
check("Zusätzlicher Modifier zählt als Kürzel", run(.rightCommand, [(true, 54, CMD | RCMD, 0), (true, 56, CMD | RCMD | SHIFT, 0.05), (true, 54, SHIFT, 0.2)]),
      ["press", "chord", "release(0.20,chord)"])
check("Esc wird gemeldet", run(.rightCommand, [(false, 53, 0, 0)]), ["esc"])
check("Andere Taste ohne gehaltene Diktier-Taste: nichts", run(.rightCommand, [(false, 8, 0, 0)]), [])
check("⌥ Rechts: tippen", run(.rightOption, [(true, 61, OPT | ROPT, 0), (true, 61, 0, 0.1)]), ["press", "release(0.10,allein)"])
check("Fn: tippen", run(.fn, [(true, 63, FN, 0), (true, 63, 0, 0.1)]), ["press", "release(0.10,allein)"])
check("Doppeltes Drücken ohne Loslassen wird nicht doppelt gemeldet",
      run(.rightCommand, [(true, 54, CMD | RCMD, 0), (true, 54, CMD | RCMD, 0.1), (true, 54, 0, 0.3)]), ["press", "release(0.30,allein)"])

// MARK: LAB Umziehen (⌥ + Ziehen) und Diktier-Taste
// `engaged` steht für OverlayController.pointerEngagedWithFigure (Zeiger auf der sichtbaren Figur / Griff / Umziehen),
// `absorbAt` für den Zeitpunkt, an dem das Overlay „⌥ dient diesem Griff als Umzieh-Taste“ meldet (onOptionDrag ->
// absorbCurrentPress, nur wenn die Diktier-Taste ⌥ Rechts ist und gerade gehalten wird – wie im AppDelegate).
func runMove(_ key: HotkeyMonitor.Key, engaged: @escaping (Double) -> Bool, absorbAt: Double? = nil,
             _ events: [(flags: Bool, code: UInt16, raw: UInt, t: Double)]) -> (log: [String], swallowed: Int, absorbed: Int, ignored: Int) {
    let m = HotkeyMonitor(key: key)
    var log = [String]()
    var now = 0.0
    m.onPress = { log.append("press") }
    m.onRelease = { held, chord in log.append(String(format: "release(%.2f,%@)", held, chord ? "chord" : "allein")) }
    m.onChord = { log.append("chord") }
    m.onEscape = { _ in log.append("esc") }
    m.optionBelongsToMove = { engaged(now) }
    var absorbed = false
    for e in events {
        if let a = absorbAt, !absorbed, e.t >= a {
            absorbed = true
            m.noteOptionUsedForMove()      // wie AppDelegate (overlay.onOptionDrag)
            if HotkeyMonitor.doublesAsMoveModifier(m.key) && m.isHeld { m.absorbCurrentPress() }
        }
        now = e.t
        m.updateEscapeCapture(dictating: false, moving: engaged(now), testRun: true, trusted: false)
        m.handle(isFlagsChanged: e.flags, keyCode: e.code, flagsRaw: e.raw, isRepeat: false, now: e.t)
    }
    return (log, m.swallowedPresses, m.absorbedPresses, m.ignoredMoveModifierEvents)
}
func checkMove(_ name: String, _ got: (log: [String], swallowed: Int, absorbed: Int, ignored: Int), _ want: [String],
               swallowed: Int = 0, absorbed: Int = 0, ignored: Int = 0) {
    let ok = got.log == want && got.swallowed == swallowed && got.absorbed == absorbed && got.ignored == ignored
    if !ok { failures += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(ok ? "" : " – erhalten \(got), erwartet \(want) / verschluckt \(swallowed), entzogen \(absorbed), übergangen \(ignored)")")
}
let LOPT: UInt = 0x20
// ⌥ Rechts als Diktier-Taste
checkMove("⌥ Rechts: Druck über der Figur (Umziehen) wird samt Loslassen verschluckt – kein Diktat-Start/-Stopp",
          runMove(.rightOption, engaged: { _ in true }, [(true, 61, OPT | ROPT, 0), (true, 61, 0, 1.2)]), [], swallowed: 1)
checkMove("⌥ Rechts: Druck über der Figur, Esc dabei bleibt Esc (bricht Umziehen ab)",
          runMove(.rightOption, engaged: { _ in true }, [(true, 61, OPT | ROPT, 0), (false, 53, OPT | ROPT, 0.4), (true, 61, 0, 0.8)]), ["esc"], swallowed: 1)
checkMove("⌥ Rechts: Druck über der Figur + weitere Taste -> kein Tastenkürzel gemeldet",
          runMove(.rightOption, engaged: { _ in true }, [(true, 61, OPT | ROPT, 0), (false, 8, OPT | ROPT, 0.1), (true, 56, OPT | ROPT | SHIFT, 0.2), (true, 61, 0, 0.5)]), [], swallowed: 1)
checkMove("⌥ Rechts: erst gedrückt (Zeiger woanders = Diktat), dann Griff mit ⌥ -> Loslassen dem Diktat entzogen",
          runMove(.rightOption, engaged: { t in t >= 0.3 }, absorbAt: 0.3, [(true, 61, OPT | ROPT, 0), (true, 61, 0, 1.4)]), ["press"], absorbed: 1)
checkMove("⌥ Rechts: nach verschlucktem Druck wieder normal (nächster Druck außerhalb der Figur = Diktat)",
          runMove(.rightOption, engaged: { t in t < 1 }, [(true, 61, OPT | ROPT, 0), (true, 61, 0, 0.5), (true, 61, OPT | ROPT, 2), (true, 61, 0, 2.1)]),
          ["press", "release(0.10,allein)"], swallowed: 1)
checkMove("⌥ Rechts: Zeiger nicht auf der Figur -> unverändert Diktat (tippen)",
          runMove(.rightOption, engaged: { _ in false }, [(true, 61, OPT | ROPT, 0), (true, 61, 0, 0.1)]), ["press", "release(0.10,allein)"])
checkMove("⌥ Rechts: ⌥ Links zum Umziehen berührt die Diktier-Taste nicht",
          runMove(.rightOption, engaged: { _ in true }, [(true, 58, OPT | LOPT, 0), (true, 58, 0, 0.8)]), [])
// ⌘ Rechts (Standard) und Fn: ⌥ zum Umziehen, während die Diktier-Taste gehalten wird
checkMove("⌘ Rechts gehalten + ⌥ zum Umziehen -> kein Tastenkürzel, Halten/Loslassen normal",
          runMove(.rightCommand, engaged: { _ in true }, [(true, 54, CMD | RCMD, 0), (true, 58, CMD | RCMD | OPT | LOPT, 0.2), (true, 58, CMD | RCMD, 0.9), (true, 54, 0, 1.5)]),
          ["press", "release(1.50,allein)"], ignored: 2)
checkMove("Fn gehalten + ⌥ Rechts zum Umziehen -> kein Tastenkürzel",
          runMove(.fn, engaged: { _ in true }, [(true, 63, FN, 0), (true, 61, FN | OPT | ROPT, 0.2), (true, 61, FN, 0.7), (true, 63, 0, 1.0)]),
          ["press", "release(1.00,allein)"], ignored: 2)
checkMove("⌘ Rechts gehalten + ⌥ ohne Figur unter dem Zeiger -> bleibt Tastenkürzel (wie bisher)",
          runMove(.rightCommand, engaged: { _ in false }, [(true, 54, CMD | RCMD, 0), (true, 58, CMD | RCMD | OPT | LOPT, 0.1), (true, 54, OPT | LOPT, 0.2)]),
          ["press", "chord", "release(0.20,chord)"])
checkMove("⌘ Rechts gehalten + ⇧ über der Figur -> bleibt Tastenkürzel (nur ⌥ gehört dem Umziehen)",
          runMove(.rightCommand, engaged: { _ in true }, [(true, 54, CMD | RCMD, 0), (true, 56, CMD | RCMD | SHIFT, 0.1), (true, 54, SHIFT, 0.2)]),
          ["press", "chord", "release(0.20,chord)"])
checkMove("⌘ Rechts: ⌥ über der Figur ohne gehaltene Diktier-Taste -> nichts",
          runMove(.rightCommand, engaged: { _ in true }, [(true, 58, OPT | LOPT, 0), (true, 58, 0, 0.5)]), [])
checkMove("⌘ Rechts: Entziehen greift nur bei ⌥ Rechts als Diktier-Taste",
          runMove(.rightCommand, engaged: { _ in true }, absorbAt: 0.2, [(true, 54, CMD | RCMD, 0), (true, 54, 0, 0.6)]), ["press", "release(0.60,allein)"])

// Nachbesserung Mangel 3: ⌥ erst NACH dem Absetzen loslassen, Zeiger schon weit weg von der Figur (engaged = false):
// kein Tastenkürzel; danach meldet ein echtes Diktier-Taste + ⌥ außerhalb der Figur wieder korrekt ein Kürzel.
for key in [HotkeyMonitor.Key.rightCommand, .fn] {
    let (code, raw): (UInt16, UInt) = key == .rightCommand ? (54, CMD | RCMD) : (63, FN)
    // t 0: Diktier-Taste; 0,2: ⌥ über der Figur; 0,2–1,0 Umziehen; 1,0 Maustaste los; ab 1,1 Zeiger weg; 1,5 ⌥ los;
    // 2,0 ⌥ erneut (außerhalb der Figur) = echtes Kürzel; 2,3 ⌥ los; 2,6 Diktier-Taste los.
    checkMove("\(key.label) gehalten: ⌥ über der Figur, umziehen, Zeiger weg, ⌥ erst danach los -> kein Kürzel; danach ⌥ außerhalb = Kürzel",
              runMove(key, engaged: { t in t >= 0.2 && t < 1.1 }, [(true, code, raw, 0), (true, 58, raw | OPT | LOPT, 0.2), (true, 58, raw, 1.5),
                                                                  (true, 58, raw | OPT | LOPT, 2.0), (true, 58, raw, 2.3), (true, code, 0, 2.6)]),
              ["press", "chord", "release(2.60,chord)"], ignored: 2)
    // ⌥ schon vor der Diktier-Taste gedrückt (Zeiger noch nicht auf der Figur), Griff mit ⌥ meldet das Overlay (t 0,5),
    // Zeiger weg, ⌥ los -> kein Kürzel.
    checkMove("\(key.label): ⌥ vor der Diktier-Taste gedrückt, Umzieh-Griff gemeldet, Zeiger weg, ⌥ los -> kein Kürzel",
              runMove(key, engaged: { t in t >= 0.4 && t < 0.9 }, absorbAt: 0.5,
                      [(true, 58, OPT | LOPT, 0), (true, code, raw | OPT | LOPT, 0.1), (true, code, raw | OPT | LOPT, 0.6), (true, 58, raw, 1.2), (true, code, 0, 1.6)]),
              ["press", "release(1.50,allein)"], ignored: 1)
}
// ⌥ Rechts als Diktier-Taste, ⌥ Links zum Umziehen über der Figur, ⌥ Links erst nach dem Wegziehen los: kein Kürzel.
checkMove("⌥ Rechts gehalten (Diktat), ⌥ Links über der Figur, umziehen, Zeiger weg, ⌥ Links los -> kein Kürzel",
          runMove(.rightOption, engaged: { t in t >= 0.2 && t < 1.0 }, absorbAt: 0.4,
                  [(true, 61, OPT | ROPT, 0), (true, 58, OPT | ROPT | LOPT, 0.2), (true, 58, OPT | ROPT, 1.4), (true, 61, 0, 1.8)]),
          ["press"], absorbed: 1, ignored: 1)

// Derselbe Zustandsautomat wie im aktiven Tap, ohne Zugriff auf Tastatur oder Bedienungshilfen.
func expect(_ name: String, _ ok: Bool) { check(name, ok ? [] : ["unerwartet"], []) }

for state in ["idle", "starting", "recording", "transcribing"] {
    let dictating = state == "starting" || state == "recording"
    for moving in [false, true] {
        var press = EscapePress()
        func event(_ code: UInt16 = 53, _ flags: CGEventFlags = [], down: Bool = true,
                   repeated: Bool = false) -> EscapePress.Decision {
            press.handle(code: code, flags: flags, down: down, repeated: repeated, dictating: dictating, moving: moving)
        }
        let scene = "\(state), Umziehen \(moving)"
        expect("\(scene): fremde Taste und einzelnes Esc-keyUp durchlassen", event(0) == .pass && event(down: false) == .pass)
        for flags: CGEventFlags in [.maskCommand, .maskControl, [.maskCommand, .maskAlternate]] {
            expect("\(scene): Systemkürzel \(flags.rawValue) durchlassen", event(53, flags) == .pass && !press.swallowingHeldEscape)
        }
        let action: EscapePress.Decision = moving ? .cancelMove : (dictating ? .cancelDictation : .pass)
        expect("\(scene): Esc-Abbruchziel", event() == action)
        if action != .pass {
            expect("\(scene): andere Taste bei gehaltenem Esc durchlassen", event(0) == .pass && press.swallowingHeldEscape)
            let repeatDown = press.handle(code: 53, flags: [], down: true, repeated: true, dictating: false, moving: false)
            let up = press.handle(code: 53, flags: [], down: false, repeated: false, dictating: false, moving: false)
            let next = press.handle(code: 53, flags: [], down: true, repeated: false, dictating: false, moving: false)
            expect("\(scene): Repeat und keyUp nach Abbruch schlucken, nächstes Esc frei", repeatDown == .swallow && up == .swallow && next == .pass)
            _ = event()
            expect("\(scene): geschütztes keyUp beendet Halten", event(53, .maskCommand, down: false) == .pass && !press.swallowingHeldEscape)
            _ = event()
            press.expire()
            expect("\(scene): Timeout gibt verlorenes keyUp frei", !press.swallowingHeldEscape && event(down: false) == .pass)
        }
        for modifier: CGEventFlags in [.maskAlternate, .maskShift] {
            expect("\(scene): modifiziertes Esc", event(53, modifier) == (moving ? .cancelMove : .pass))
            _ = event(down: false)
        }
        for installed in [false, true] { for testRun in [false, true] { for trusted in [false, true] { for held in [false, true] {
            let want = installed && !testRun && trusted && (moving || dictating || held)
            let got = EscapePress.shouldInstallEscapeTap(dictating: dictating, moving: moving, held: held,
                                                        installed: installed, testRun: testRun, trusted: trusted)
            expect("\(scene): Tap installed=\(installed) testRun=\(testRun) trusted=\(trusted) held=\(held)", got == want)
        } } } }
    }
}

// Gleiche Esc-Einstiege wie Tap/lokaler Monitor und rein beobachtender globaler Monitor.
func checkHeldEscape(_ key: HotkeyMonitor.Key, raw: UInt, name: String, cancels: Bool,
                     moving: Bool = false, releaseAt: Double = 1.5) {
    for global in [false, true] {
        let monitor = HotkeyMonitor(key: key)
        var callbacks = [String]()
        monitor.onPress = { callbacks.append("press") }
        monitor.onChord = { callbacks.append("chord") }
        monitor.onRelease = { _, _ in callbacks.append("release") }
        monitor.onEscape = { [weak monitor] action in
            callbacks.append(action == .cancelDictation ? "cancelDictation" : "unexpectedEscape")
            monitor?.updateEscapeCapture(dictating: false, moving: false, testRun: true, trusted: false)
        }
        let ownFlags: UInt
        switch key {
        case .rightCommand: ownFlags = CMD | RCMD
        case .rightOption: ownFlags = OPT | ROPT
        case .rightControl: ownFlags = UInt(CGEventFlags.maskControl.rawValue) | 0x2000
        case .fn: ownFlags = FN
        }
        func modifier(_ raw: UInt, at time: Double) {
            monitor.handle(isFlagsChanged: true, keyCode: UInt16(key.rawValue), flagsRaw: raw, isRepeat: false, now: time)
        }
        monitor.updateEscapeCapture(dictating: true, moving: moving, testRun: true, trusted: false)
        modifier(ownFlags, at: 0)
        let flags = CGEventFlags(rawValue: UInt64(raw))
        let scene = "\(name), \(global ? "global beobachtet" : "Tap/lokal"), \(releaseAt) s"
        if global {
            monitor.observeGlobalEscape(flags: flags)
            expect("\(scene): kein lokales keyUp reserviert", !monitor.handleEscape(flags: flags, down: false, repeated: false))
        } else {
            let down = monitor.handle(isFlagsChanged: false, keyCode: 53, flagsRaw: raw, isRepeat: false, now: 0.1)
            let again = monitor.handleEscape(flags: flags, down: true, repeated: true)
            let up = monitor.handleEscape(flags: flags, down: false, repeated: false)
            expect("\(scene): Esc-Druck, Repeat und Loslassen", [down, again, up] == Array(repeating: cancels, count: 3))
        }
        modifier(0, at: releaseAt)
        check("\(scene): genau eine Aktion, kein Release an den Diktatcontroller", callbacks, ["press", cancels ? "cancelDictation" : "chord"])
        callbacks.removeAll()
        modifier(ownFlags, at: 2)
        modifier(0, at: 2.1)
        check("\(scene): nächster Druck vollständig", callbacks, ["press", "release"])
    }
}

for duration in [0.2, 1.5] {
    checkHeldEscape(.rightCommand, raw: CMD | RCMD, name: "Diktat mit ⌘ Rechts + Esc", cancels: true, releaseAt: duration)
}
checkHeldEscape(.rightOption, raw: OPT | ROPT, name: "Diktat mit ⌥ Rechts + Esc", cancels: true)
checkHeldEscape(.fn, raw: FN, name: "Diktat mit Fn + Esc", cancels: true)
checkHeldEscape(.rightCommand, raw: CMD | RCMD | LCMD, name: "Beide ⌘ + Esc", cancels: false)
checkHeldEscape(.rightCommand, raw: CMD | LCMD, name: "Nur linkes ⌘-Bit am Esc", cancels: false)
checkHeldEscape(.rightCommand, raw: CMD, name: "⌘ ohne Seitenbit am Esc", cancels: false)
checkHeldEscape(.rightCommand, raw: CMD | RCMD | OPT | LOPT, name: "Sofort beenden im Diktat", cancels: false)
checkHeldEscape(.rightCommand, raw: CMD | RCMD | OPT | LOPT, name: "Sofort beenden beim Umziehen", cancels: false, moving: true)
checkHeldEscape(.rightCommand, raw: CMD | RCMD | UInt(CGEventFlags.maskControl.rawValue), name: "⌘ Rechts + ⌃ + Esc", cancels: false)
checkHeldEscape(.rightCommand, raw: CMD | RCMD | SHIFT, name: "⌘ Rechts + ⇧ + Esc", cancels: false)
checkHeldEscape(.rightOption, raw: OPT | ROPT | LOPT, name: "Beide ⌥ + Esc", cancels: false)
checkHeldEscape(.fn, raw: FN | CMD | LCMD, name: "Fn + ⌘ + Esc", cancels: false)

checkMove("⌃ Rechts + Umzieh-Option: kein Tastenkürzel", runMove(.rightControl, engaged: { _ in true },
          [(true, 62, 0x42000, 0), (true, 58, 0x42000 | OPT | LOPT, 0.2), (true, 58, 0x42000, 0.9), (true, 62, 0, 1.5)]),
          ["press", "release(1.50,allein)"], ignored: 2)
check("⌃ Rechts erkennt nur das rechte Gerätebit",
      run(.rightControl, [(true, 59, 0x40001, 0), (true, 62, 0x42000, 1), (true, 62, 0, 2)]),
      ["press", "release(1.00,allein)"])
for code: UInt16 in [12, 13, 8, 9, 7, 0, 6, 48, 49] {
    expect("Reserviertes Command-Kürzel \(code)", CustomShortcut(keyCode: code, modifiers: CMD) == nil)
}
for code: UInt16 in [0, 2, 18, 49] {
    expect("Kein ungeschütztes Zeichen \(code)", CustomShortcut(keyCode: code, modifiers: 0) == nil && CustomShortcut(keyCode: code, modifiers: SHIFT) == nil)
}
expect("⌘Z auf abweichender Tastaturbelegung", CustomShortcut(keyCode: 16, modifiers: CMD, name: "z") == nil)
expect("Escape immer reserviert", CustomShortcut(keyCode: 53, modifiers: OPT) == nil)
for code in CustomShortcut.functionKeys { expect("Funktionstaste \(code) allein", CustomShortcut(keyCode: code, modifiers: 0) != nil) }
for (code, mods): (UInt16, UInt) in [(49, OPT), (49, 0x40000), (2, CMD | SHIFT)] {
    let monitor = HotkeyMonitor(key: .rightCommand)
    monitor.custom = CustomShortcut(keyCode: code, modifiers: mods)
    var presses = 0, releases = 0
    monitor.onPress = { presses += 1 }
    monitor.onRelease = { duration, chord in if duration == 1 && !chord { releases += 1 } }
    func custom(_ key: UInt16, _ flags: UInt, down: Bool = true, repeatKey: Bool = false, time: Double = 0) -> Bool {
        monitor.handleCustom(code: key, flags: flags, down: down, repeated: repeatKey, now: time)
    }
    expect("Fremdtaste und falsche Modifier gehen durch", !custom(code + 1, mods) && !custom(code, 0))
    expect("Gewähltes Kürzel samt Repeat und keyUp nach Modifier-Loslassen", custom(code, mods) && custom(code, mods, repeatKey: true)
           && !custom(code + 1, mods, down: false) && custom(code, 0, down: false, time: 1) && presses == 1 && releases == 1)
    expect("Einzelnes keyUp und verwaister Repeat frei", !custom(code, mods, down: false) && !custom(code, mods, repeatKey: true))
}
for (mode, short, long): (DictationMode, Bool, Bool) in [(.automatic, false, true), (.holdOnly, true, true), (.toggleOnly, false, false)] {
    expect("\(mode): kurzer und langer Druck", mode.stopsOnRelease(duration: 0.1) == short && mode.stopsOnRelease(duration: 1) == long)
}
print(failures == 0 ? "Diktier-Taste: alle Prüfungen bestanden" : "Diktier-Taste: \(failures) Prüfung(en) fehlgeschlagen")
exit(failures == 0 ? 0 : 1)
