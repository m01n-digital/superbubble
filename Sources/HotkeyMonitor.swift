import Cocoa

enum DictationMode: String, CaseIterable {
    case automatic, holdOnly, toggleOnly

    var label: String {
        switch self {
        case .automatic: return L10n.t("Halten & Tippen (automatisch)")
        case .holdOnly: return L10n.t("Nur gedrückt halten (Push-to-Talk)")
        case .toggleOnly: return L10n.t("Nur tippen (Start / Stopp)")
        }
    }

    func stopsOnRelease(duration: Double) -> Bool {
        self == .holdOnly || (self == .automatic && duration >= 0.42)
    }
}

struct CustomShortcut: Equatable {
    static let mask = NSEvent.ModifierFlags([.command, .option, .control, .shift]).rawValue
    static let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    let keyCode: UInt16
    let modifiers: UInt
    let keyName: String

    init?(keyCode: UInt16, modifiers: UInt, name: String = "") {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers & Self.mask)
        guard keyCode < 128, keyCode != 53, !(54...63).contains(keyCode) else { return nil }
        let function = Self.functionKeys.firstIndex(of: keyCode)
        guard function != nil || !flags.intersection([.command, .control, .option]).isEmpty else { return nil }
        let reserved: Set<UInt16> = [12, 13, 8, 9, 7, 0, 6, 48, 49]
        let reservedCharacters: Set<String> = ["q", "w", "c", "v", "x", "a", "z", " ", "\t"]
        guard flags != .command || (!reserved.contains(keyCode) && !reservedCharacters.contains(name.lowercased())) else { return nil }
        // Common macOS session and capture shortcuts also use multiple modifiers.
        if flags == [.command, .shift], [12, 20, 21, 23, 22].contains(keyCode) { return nil }
        self.keyCode = keyCode
        self.modifiers = flags.rawValue
        let symbols: [UInt16: String] = [36: "↩", 48: "⇥", 51: "⌫", 76: "⌤", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑"]
        keyName = function.map { "F\($0 + 1)" } ?? symbols[keyCode] ?? (name.isEmpty ? "#\(keyCode)" : name.uppercased())
    }

    var label: String {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        let keys: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return keys.filter { flags.contains($0.0) }.map { $0.1 }.joined() + (keyCode == 49 ? L10n.t("Leertaste") : keyName)
    }
}

/// Ereignisregeln ohne Systemzugriff. Ein geschluckter Druck gehört bis zum Loslassen derselben Taste.
struct EscapePress {
    enum Decision { case pass, swallow, cancelMove, cancelDictation }

    private(set) var swallowingHeldEscape = false

    static func shouldInstallEscapeTap(dictating: Bool, moving: Bool, held: Bool,
                                       installed: Bool, testRun: Bool, trusted: Bool) -> Bool {
        installed && !testRun && trusted && (dictating || moving || held)
    }

    mutating func handle(code: UInt16, flags: CGEventFlags, down: Bool, repeated: Bool,
                         dictating: Bool, moving: Bool, heldDictationKey: HotkeyMonitor.Key? = nil) -> Decision {
        guard code == HotkeyMonitor.escapeKeyCode else { return .pass }
        let held = swallowingHeldEscape
        if !down || !repeated { swallowingHeldEscape = false }
        var flags = flags
        if let key = heldDictationKey, !moving, dictating || held {
            let right = UInt64(key.deviceMask)
            switch key {
            case .rightCommand where flags.rawValue & (right | 0x08) == right:
                flags.subtract([.maskCommand, CGEventFlags(rawValue: right)])
            case .rightOption where flags.rawValue & (right | 0x20) == right:
                flags.subtract([.maskAlternate, CGEventFlags(rawValue: right)])
            default: break
            }
            if !flags.intersection([.maskAlternate, .maskShift]).isEmpty { return .pass }
        }
        guard flags.intersection([.maskCommand, .maskControl]).isEmpty else { return .pass }
        if !down || repeated { return held ? .swallow : .pass }
        if moving {
            swallowingHeldEscape = true
            return .cancelMove
        }
        guard dictating, flags.intersection([.maskAlternate, .maskShift]).isEmpty else { return .pass }
        swallowingHeldEscape = true
        return .cancelDictation
    }

    mutating func expire() { swallowingHeldEscape = false }
}

/// Globale Diktier-Taste. Es lauscht ausschließlich die EINE gewählte Taste (keine zusätzlichen ⌘/⌥-Aliase),
/// unterschieden nach rechter/linker Taste über die gerätespezifischen Modifier-Bits.
/// Der Monitor existiert nur, solange `start()` aktiv ist – läuft die Original-App, wird er gar nicht installiert.
final class HotkeyMonitor {
    enum Key: Int, CaseIterable {
        case rightCommand = 54
        case rightOption = 61
        case rightControl = 62
        case fn = 63

        var label: String {
            switch self {
            case .rightCommand: return L10n.t("⌘ Rechts")
            case .rightOption: return L10n.t("⌥ Rechts")
            case .rightControl: return L10n.t("⌃ Rechts")
            case .fn: return L10n.t("Fn / Globus")
            }
        }

        /// Bit in `NSEvent.modifierFlags.rawValue`, das genau diese Taste meldet.
        var deviceMask: UInt {
            switch self {
            case .rightCommand: return 0x10        // NX_DEVICERCMDKEYMASK
            case .rightOption: return 0x40         // NX_DEVICERALTKEYMASK
            case .rightControl: return 0x2000
            case .fn: return 0x800000              // NX_SECONDARYFNMASK
            }
        }
    }

    static let escapeKeyCode: UInt16 = 53

    // AppKit liefert Sekunden, CoreGraphics Nanosekunden derselben monotonen Zeitbasis.
    static func eventTimestamp(seconds: TimeInterval, fallback: () -> CFTimeInterval = CACurrentMediaTime) -> CFTimeInterval {
        guard seconds.isFinite, seconds > 0 else { return fallback() }
        return seconds
    }

    static func cgEventTimestamp(_ raw: CGEventTimestamp, fallback: () -> CFTimeInterval = CACurrentMediaTime) -> CFTimeInterval {
        eventTimestamp(seconds: Double(raw) / 1_000_000_000.0, fallback: fallback)
    }

    var key: Key { didSet { if key != oldValue { reset() } } }
    var custom: CustomShortcut? { didSet { reset(); reconcileTap() } }
    var label: String { custom?.label ?? key.label }
    /// Die Diktier-Taste ist eine einzelne Modifikatortaste (⌘/⌥/⌃ rechts, Fn): darauf kann ein Tastenkürzel wie ⌘C folgen
    /// (`onChord`). Eine eigene Taste oder Kombination (`custom`) meldet nie ein Kürzel.
    var isModifierOnly: Bool { custom == nil }

    /// Diktier-Taste gedrückt.
    var onPress: (() -> Void)?
    /// Diktier-Taste losgelassen: Haltedauer und ob währenddessen eine andere Taste gedrückt wurde (Tastenkürzel).
    var onRelease: ((_ heldSeconds: Double, _ chord: Bool) -> Void)?
    /// Andere Taste gedrückt, während die Diktier-Taste gehalten wird.
    var onChord: (() -> Void)?
    var onEscape: ((EscapePress.Decision) -> Void)?
    private var escape = EscapePress()
    private var dictating = false
    private var moving = false
    private var testRun = true
    private var trusted = false
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var releaseTimeout: Timer?

    func updateEscapeCapture(dictating: Bool, moving: Bool, testRun: Bool, trusted: Bool) {
        self.dictating = dictating
        self.moving = moving
        self.testRun = testRun
        self.trusted = trusted
        reconcileTap()
    }

    private var needsTap: Bool {
        (custom != nil && isInstalled && !testRun && trusted) || EscapePress.shouldInstallEscapeTap(dictating: dictating, moving: moving, held: escape.swallowingHeldEscape,
                                           installed: isInstalled, testRun: testRun, trusted: trusted)
    }

    private func reconcileTap() {
        guard needsTap else { removeTap(); return }
        guard tap == nil else { return }
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        // Installation, Callback und Invalidierung laufen ausschließlich auf dem Main-Runloop.
        // stop()/deinit invalidieren den Port synchron vor Freigabe von self.
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if monitor.needsTap, let tap = monitor.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            guard type == .keyDown || type == .keyUp else { return Unmanaged.passUnretained(event) }
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            if monitor.handleCustom(code: code, flags: UInt(event.flags.rawValue), down: type == .keyDown,
                                    repeated: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                                    now: HotkeyMonitor.cgEventTimestamp(event.timestamp)) { return nil }
            guard code == HotkeyMonitor.escapeKeyCode else { return Unmanaged.passUnretained(event) }
            let consumed = monitor.handleEscape(flags: event.flags, down: type == .keyDown,
                                                repeated: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
            return consumed ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { CFMachPortInvalidate(port); return }
        tap = port
        tapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func removeTap() {
        if let tap { CFMachPortInvalidate(tap) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tapSource = nil
        tap = nil
    }

    func resetEscapeCapture() {
        releaseTimeout?.invalidate()
        releaseTimeout = nil
        escape.expire()
        trusted = false
        moving = false
        dictating = false
        removeTap()
    }

    private var heldDictationKey: Key? { custom == nil && isDown && !swallowed ? key : nil }

    private func respondToEscape(_ decision: EscapePress.Decision, down: Bool, repeated: Bool) {
        if down, !repeated, heldDictationKey != nil, decision == .pass || decision == .cancelDictation {
            // Auch ein spätes Esc-Kürzel darf beim Loslassen keine Transkription auslösen.
            skipReleaseAfterEscape = true
            if decision == .pass, !chord {
                chord = true
                onChord?()
            }
        }
        if decision == .cancelMove || decision == .cancelDictation { onEscape?(decision) }
    }

    func handleEscape(flags: CGEventFlags, down: Bool, repeated: Bool) -> Bool {
        let decision = escape.handle(code: Self.escapeKeyCode, flags: flags, down: down, repeated: repeated,
                                     dictating: dictating, moving: moving, heldDictationKey: heldDictationKey)
        releaseTimeout?.invalidate()
        releaseTimeout = nil
        if escape.swallowingHeldEscape {
            let timer = Timer(timeInterval: 0.8, repeats: false) { [weak self] _ in
                self?.escape.expire()
                self?.releaseTimeout = nil
                self?.reconcileTap()
            }
            releaseTimeout = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        respondToEscape(decision, down: down, repeated: repeated)
        // Bei tapCreate-Fehlern bleibt der NSEvent-Fallback aktiv. Kein neuer Versuch je Tastendruck.
        if tap != nil && !needsTap { removeTap() }
        return decision != .pass
    }

    func observeGlobalEscape(flags: CGEventFlags) {
        // Das Ziel erhält das ganze Tastenpaar. Kein lokales Esc-keyUp vormerken.
        var observed = EscapePress()
        let decision = observed.handle(code: Self.escapeKeyCode, flags: flags, down: true, repeated: false,
                                       dictating: dictating, moving: moving, heldDictationKey: heldDictationKey)
        respondToEscape(decision, down: true, repeated: false)
    }
    /// LAB Umziehen (⌥ + Ziehen): true = eine ⌥-Taste gehört gerade dem Umziehen, weil der Zeiger auf der sichtbaren Figur
    /// liegt, sie greift oder umzieht (AppDelegate: `OverlayController.pointerEngagedWithFigure`). Dann gilt:
    ///  - Diktier-Taste ⌥ Rechts: Drücken, Tastenkürzel und Loslassen dieses Drucks werden verschluckt (kein onPress/onChord/
    ///    onRelease) – ein laufendes Diktat läuft unverändert weiter, im Ruhezustand startet keins.
    ///  - Diktier-Taste ⌘ Rechts / Fn gehalten: ein dazu gedrücktes ⌥ (links/rechts) zählt nicht als Tastenkürzel.
    var optionBelongsToMove: (() -> Bool)?
    /// Verschluckte bzw. nachträglich entzogene Drücke und als Umzieh-Taste übergangene ⌥-Wechsel (Diagnose/Prüfung).
    private(set) var swallowedPresses = 0
    private(set) var absorbedPresses = 0
    private(set) var ignoredMoveModifierEvents = 0

    /// Die Diktier-Taste ⌥ Rechts ist zugleich eine Umzieh-Taste (⌥ + Ziehen).
    static func doublesAsMoveModifier(_ key: Key) -> Bool { key == .rightOption }
    /// Tastencodes der beiden ⌥-Tasten (58 links, 61 rechts).
    static func isOptionKeyCode(_ code: UInt16) -> Bool { code == 58 || code == 61 }
    /// ⌥ (links oder rechts) in `NSEvent.modifierFlags.rawValue`.
    static let optionFlagMask: UInt = 0x80000

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var isDown = false
    private var chord = false
    /// Laufender Druck gehört nicht (mehr) dem Diktat: weitere Meldungen bis einschließlich Loslassen unterdrücken.
    private var swallowed = false
    private var skipReleaseAfterEscape = false
    /// Zuletzt gesehener ⌥-Zustand (aus den Modifier-Bits jedes flagsChanged-Ereignisses).
    private var optionDown = false
    /// Das gerade gehaltene ⌥ dient dem Umziehen (beim Drücken über der Figur oder später per `noteOptionUsedForMove`).
    /// Bleibt gesetzt, bis ⌥ vollständig losgelassen ist – auch wenn der Zeiger die Figur längst verlassen hat –, damit das
    /// Loslassen nach dem Absetzen kein Tastenkürzel meldet. Danach gilt ⌥ wieder normal.
    private(set) var optionHeldForMove = false
    private var downTime: CFTimeInterval = 0

    var isInstalled: Bool { globalMonitor != nil }
    /// Diktier-Taste gerade gedrückt (auch wenn der Druck verschluckt wurde).
    var isHeld: Bool { isDown }

    /// LAB Umziehen: den gerade gehaltenen Druck nachträglich dem Diktat entziehen (Umziehen mit ⌥ Rechts begann, während die
    /// Taste schon gehalten wurde): Tastenkürzel und Loslassen werden nicht mehr gemeldet, eine laufende Aufnahme läuft weiter
    /// (wie nach einem kurzen Tipp). true = es gab einen Druck zu entziehen.
    @discardableResult
    func absorbCurrentPress() -> Bool {
        noteOptionUsedForMove()
        guard isDown, !swallowed else { return false }
        swallowed = true
        absorbedPresses += 1
        return true
    }

    /// LAB Umziehen: ein gerade gehaltenes ⌥ dient dem Umziehen (Griff mit ⌥ / Umzieh-Start, vom Overlay gemeldet).
    /// Weiterhalten und Loslassen dieses ⌥ melden kein Tastenkürzel. Ohne gehaltenes ⌥ wirkungslos.
    func noteOptionUsedForMove() {
        if optionDown { optionHeldForMove = true }
    }

    init(key: Key) { self.key = key }

    deinit { stop() }

    func start() {
        guard globalMonitor == nil else { return }
        reset()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            guard let self else { return }
            if event.type == .keyDown && event.keyCode == Self.escapeKeyCode {
                // Globales NSEvent ist nur beobachtet: dem Ziel gehört weiterhin das vollständige Tastenpaar.
                guard !self.tapEnabled, !event.isARepeat else { return }
                let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
                self.observeGlobalEscape(flags: flags)
            } else if event.keyCode != Self.escapeKeyCode {
                _ = self.handle(event)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
    }

    func stop() {
        resetEscapeCapture()
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        globalMonitor = nil
        localMonitor = nil
        reset()
    }

    private func reset() {
        isDown = false
        chord = false
        swallowed = false
        optionDown = false
        optionHeldForMove = false
    }

    private var tapEnabled: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    func handleCustom(code: UInt16, flags: UInt, down: Bool, repeated: Bool, now: CFTimeInterval) -> Bool {
        guard let shortcut = custom, shortcut.keyCode == code else { return false }
        if down {
            if isDown { return repeated }
            guard !repeated, flags & CustomShortcut.mask == shortcut.modifiers else { return false }
            isDown = true
            downTime = now
            onPress?()
        } else {
            guard isDown else { return false }
            isDown = false
            onRelease?(max(0, now - downTime), false)
        }
        return true
    }

    func handle(_ event: NSEvent) -> Bool {
        if custom != nil && event.keyCode != Self.escapeKeyCode {
            guard !tapEnabled, event.type == .keyDown || event.type == .keyUp else { return false }
            return handleCustom(code: event.keyCode, flags: event.modifierFlags.rawValue, down: event.type == .keyDown,
                                repeated: event.isARepeat, now: Self.eventTimestamp(seconds: event.timestamp))
        }
        // Ein vom aktiven Tap durchgelassenes Escape bleibt auch im lokalen Fenster frei.
        if event.keyCode == Self.escapeKeyCode && tapEnabled { return false }
        if event.type == .keyUp {
            guard event.keyCode == Self.escapeKeyCode else { return false }
            return handleEscape(flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)), down: false, repeated: false)
        }
        return handle(isFlagsChanged: event.type == .flagsChanged, keyCode: event.keyCode, flagsRaw: event.modifierFlags.rawValue,
                      isRepeat: event.type == .keyDown && event.isARepeat, now: Self.eventTimestamp(seconds: event.timestamp))
    }

    @discardableResult
    func handle(isFlagsChanged: Bool, keyCode: UInt16, flagsRaw: UInt, isRepeat: Bool, now: CFTimeInterval) -> Bool {
        if !isFlagsChanged && keyCode == Self.escapeKeyCode {
            return handleEscape(flags: CGEventFlags(rawValue: UInt64(flagsRaw)), down: true, repeated: isRepeat)
        }
        if isFlagsChanged {
            optionDown = (flagsRaw & HotkeyMonitor.optionFlagMask) != 0
            // Ende eines Umzieh-⌥ erst nach Auswertung dieses Ereignisses (sein Loslassen selbst bleibt unbeachtet).
            defer { if !optionDown { optionHeldForMove = false } }
            if Int(keyCode) == key.rawValue {
                let nowDown = (flagsRaw & key.deviceMask) != 0
                if nowDown && !isDown {
                    isDown = true
                    chord = false
                    skipReleaseAfterEscape = false
                    downTime = now
                    if HotkeyMonitor.doublesAsMoveModifier(key) && optionBelongsToMove?() == true {
                        swallowed = true
                        swallowedPresses += 1
                    } else {
                        swallowed = false
                        onPress?()
                    }
                } else if !nowDown && isDown {
                    isDown = false
                    let wasSwallowed = swallowed
                    swallowed = false
                    if !wasSwallowed && !skipReleaseAfterEscape { onRelease?(max(0, now - downTime), chord) }
                }
            } else if HotkeyMonitor.isOptionKeyCode(keyCode)
                        && (optionHeldForMove || (optionDown && optionBelongsToMove?() == true)) {
                // ⌥ dient dem Umziehen der Figur (gedrückt über der Figur bzw. vom Overlay gemeldet): bis zum vollständigen
                // Loslassen kein Tastenkürzel, das Diktat bleibt unberührt – auch wenn die Diktier-Taste erst später kommt.
                optionHeldForMove = true
                if isDown && !swallowed { ignoredMoveModifierEvents += 1 }
            } else if isDown, !swallowed {
                if !chord {
                    // Ein weiterer Modifier während des Haltens zählt wie ein Tastenkürzel.
                    chord = true; onChord?()
                }
            }
        } else if isDown, !swallowed, !isRepeat {
            if !chord { chord = true; onChord?() }
        }
        return false
    }
}
