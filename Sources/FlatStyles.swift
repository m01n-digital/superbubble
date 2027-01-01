import Foundation
import simd

// Flache 2D-Stile: Nachlicht und Nachhall. Ein Motiv besteht aus Licht statt aus Kugeln; gezeichnet
// wird es in einem Pass (Shaders.metal, Block SUPERBUBBLE_FLAT_PASS). Hier entstehen aus den Stimm-Signalen der freien
// Simulation zwei Pegel (gehalten und schnell) und ihr Verlauf; jeder Stil bewegt damit seine eigenen Federn
// (`LightDance`, `EchoPhysics`). Deterministisch, unabhängig von der Bildrate.

/// 8 × float4 = 128 Byte, Reihenfolge und Bedeutung wie `FlatUniforms` im Shader.
struct FlatUniforms {
    var view = FreeVec4()       // xy Motivmitte (Zielpixel, Ursprung oben links), z Pixel je Punkt bei Größe Mittel, w Deckkraft des Warnkreuzes
    var state = FreeVec4()      // x Deckkraft, y Maßstab, z gehaltener Pegel, w schneller Pegel
    var extra = FreeVec4()      // xy Nachziehen (Punkte, y nach unten), z Mikrofon-Warnung, w Lichtblitz
    var echo = FreeVec4()       // Nachhall: Kern (xy, r, glow). Nachlicht: xy Mitte, z Verschwinden, w Halbbreite
    var past = (FreeVec4(), FreeVec4(), FreeVec4(), FreeVec4())   // Nachlicht: Hülle und Farbfronten; Nachhall: 4 Farbringe (xy, r, glow)
}

struct FlatMotif {
    /// Zeitraster des Pegelverlaufs. Fest, damit 60 und 120 Hz dasselbe Bild ergeben.
    static let historyRate = 120.0
    static let historyCount = 128            // gut 1 s
    static let pastSteps = 16, pastSpacing = 0.05
    static let reactionDuration = 0.9

    let style: FigureStyle
    private(set) var time = 0.0
    /// Gehaltener Pegel 0…1 (Größe und Öffnung des Motivs) und schneller Pegel 0…1 (Silben).
    var level: Double { blend(ownLevel) { $0.level } }
    var fast: Double { blend(ownFast) { $0.fast } }
    private var ownLevel = 0.0, ownFast = 0.0
    private var held = 0.0, holdLeft = 0.0, quick = 0.0
    private var ring = [Double](repeating: 0, count: FlatMotif.historyCount)
    private var head = 0, ticks = 0
    private var think = 0.0, thinkTime = 0.0, warn = 0.0
    private var reaction: BubbleSim.Reaction?, reactionTime = 0.0
    private var tapTime = 10.0

    /// Bild im Augenblick eines Neustarts. Die Pegel beginnen sofort bei null, nur das noch sichtbare Bild blendet in
    /// `duration` dorthin über, sonst spränge das Motiv.
    private struct Fading { var level, fast, flash: Double, dir: SIMD2<Double>, past: [Double], duration: Double, time = 0.0 }
    private var fading: Fading?
    /// Nur Nachlicht: die beiden Lichtfronten.
    private var dance: LightDance?
    /// Nur Nachhall: gekoppelte 5-Körper-Federphysik mit Raum-Zeit-Nachhall.
    private var echoSim: EchoPhysics?

    init(style: FigureStyle) {
        self.style = style
        dance = style == .afterglow ? LightDance() : nil
        echoSim = style == .echo ? EchoPhysics() : nil
    }

    /// Läuft gerade eine Reaktion? Sie hält das Motiv ohne Diktat sichtbar.
    var reacting: Bool { reaction != nil }

    mutating func react(_ r: BubbleSim.Reaction) {
        reaction = r; reactionTime = 0
        echoSim?.triggerReaction(r)
    }
    mutating func cancelReaction() {
        guard reaction != nil else { return }
        let image = snapshot(presence: 1)
        reaction = nil
        fading = image
    }
    /// Antippen: ein kurzer Impuls wie beim „Aha!“, ohne das Motiv zu halten.
    mutating func tap() {
        tapTime = 0
        echoSim?.triggerTap()
    }

    /// Neue Aufnahme: nichts von der vorigen Sprache, vom Nachdenken oder einer Reaktion bleibt. Ist das Motiv noch zu
    /// sehen (`presence` > 0: Neustart während des Abtauchens oder aus dem Nachdenken), blendet es weich über.
    mutating func restart(presence: Double) {
        fading = presence > 0 ? snapshot(presence: presence) : nil
        ownLevel = 0; ownFast = 0; held = 0; holdLeft = 0; quick = 0
        ring = [Double](repeating: 0, count: Self.historyCount)
        think = 0; thinkTime = 0; reaction = nil; tapTime = 10
        if presence <= 0 { dance?.settle() }             // sichtbar klingen die Federn weich aus
        echoSim?.reset(keepBodies: presence > 0)
    }

    mutating func reset() { restart(presence: 0); warn = 0 }

    /// Voll sichtbar dauert das Überblenden 160 ms, fast abgetaucht halb so lange.
    private func snapshot(presence: Double) -> Fading {
        Fading(level: level, fast: fast, flash: flash, dir: echoDirection, past: (0..<Self.pastSteps).map { past(Double($0) * Self.pastSpacing) },
               duration: 0.08 + 0.08 * min(1, presence))
    }
    private func blend(_ own: Double, _ old: (Fading) -> Double) -> Double {
        guard let f = fading else { return own }
        let t = min(1, f.time / f.duration)
        return old(f) + (own - old(f)) * t
    }

    // MARK: Pegel

    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// Lautheit (dB-Kennlinie der Aufnahme) -> Pegel der Entwürfe: Flüstern ~0,25, Sprechen ~0,58, laut ~0,8, Schreien 1.
    static func designLevel(loudness raw: Double) -> Double {
        let l = raw.isFinite ? min(1, max(0, raw)) : 0
        let xs = [0.0, 0.06, 0.20, 0.50, 0.78, 0.95, 1.0], ys = [0.0, 0.05, 0.28, 0.58, 0.82, 1.0, 1.0]
        for i in 1..<xs.count where l <= xs[i] { return ys[i - 1] + (ys[i] - ys[i - 1]) * (l - xs[i - 1]) / (xs[i] - xs[i - 1]) }
        return 1
    }

    /// Impuls: schneller Anstieg, weiches Ausklingen.
    private static func bump(_ t: Double, rise: Double, fall: Double) -> Double {
        t <= 0 ? 0 : smooth(0, rise, t) * exp(-max(0, t - rise) / fall)
    }

    /// Pegel der laufenden Reaktion: „Aha!“ ein kräftiger Impuls, „Hä?“ zwei kleine, zögernde.
    private var impulse: Double {
        var v = 0.62 * Self.bump(tapTime, rise: 0.07, fall: 0.16)
        switch reaction {
        case .aha?: v = max(v, 0.88 * Self.bump(reactionTime, rise: 0.09, fall: 0.24))
        case .confused?: v = max(v, 0.34 * Self.bump(reactionTime, rise: 0.10, fall: 0.10), 0.48 * Self.bump(reactionTime - 0.36, rise: 0.11, fall: 0.14))
        case nil: break
        }
        return v
    }

    /// Nachdenken: eine leise, gleichmäßige Welle, die durch denselben Verlauf nach außen läuft wie sonst die Stimme.
    private func thinkWave(ago: Double) -> Double {
        let (base, swing, period): (Double, Double, Double)
        switch style {
        case .afterglow: (base, swing, period) = (0.34, 0.12, 2.6)
        default: (base, swing, period) = (0.42, 0.10, 2.2)
        }
        return base + swing * sin(2 * .pi * (thinkTime - ago) / period)
    }
    private var thinkHeld: Double {
        switch style {
        case .afterglow: return thinkWave(ago: 0)
        default: return 0.40
        }
    }

    mutating func step(_ dt: Double, loudness: Double, syllable: Double, think thinkW: Double, warning: Bool) {
        guard dt > 0 else { return }
        let t0 = time
        time += dt
        think = thinkW
        thinkTime = thinkW > 0.001 ? thinkTime + dt : 0
        if fading != nil {
            fading!.time += dt
            if fading!.time >= fading!.duration { fading = nil }
        }
        warn += ((warning ? 1 : 0) - warn) * (1 - exp(-dt * 9))
        tapTime = min(10, tapTime + dt)
        if reaction != nil {
            reactionTime += dt
            if reactionTime >= Self.reactionDuration { reaction = nil }
        }
        func ease(_ v: inout Double, _ target: Double, _ up: Double, _ down: Double) { v += (target - v) * (1 - exp(-dt * (target > v ? up : down))) }

        let target = Self.designLevel(loudness: loudness), kick = impulse
        // Gehalten: trägt Silben und Wortfugen, fällt in einer Sprechpause in gut einer halben Sekunde zusammen
        if target >= held { ease(&held, target, 13, 13); holdLeft = 0.14 } else if holdLeft > 0 { holdLeft -= dt } else { ease(&held, target, 13, 3.4) }
        // Schnell: folgt der einzelnen Silbe; die Betonung vertieft die Täler zwischen ihnen
        let s = syllable.isFinite ? min(1, max(0, syllable * 1.35)) : 0
        ease(&quick, target * (0.62 + 0.38 * s), 34, 12)

        let before = ownFast
        ownLevel = min(1, max(held + (thinkHeld - held) * think, kick))
        ownFast = min(1, max(quick + (thinkWave(ago: 0) - quick) * think, kick))
        // Verlauf auf festem Raster fortschreiben (Zwischenwerte aus diesem Schritt)
        while Double(ticks + 1) / Self.historyRate <= time {
            ticks += 1
            let f = min(1, max(0, (Double(ticks) / Self.historyRate - t0) / dt))
            head = (head + 1) % Self.historyCount
            ring[head] = before + (ownFast - before) * f
        }
        if dance != nil {
            // „Hä?“: das Licht legt sich fragend zur Seite
            let tilt = reaction == .confused ? 0.95 * sin(.pi * min(1, reactionTime / Self.reactionDuration)) : 0
            dance!.step(dt, .init(level: level, fast: fast, think: think, warn: warn, tilt: tilt))
        }
        if echoSim != nil {
            echoSim!.step(dt, voice: EchoPhysics.drive(loudness: loudness), level: ownLevel,
                          think: think, thinkTime: thinkTime, warn: warn,
                          reaction: reaction, reactionTime: reactionTime)
        }
    }

    /// Schneller Pegel vor `ago` Sekunden.
    func past(_ ago: Double) -> Double {
        blend(ownPast(ago)) {
            let x = min(Double(Self.pastSteps - 1), max(0, ago / Self.pastSpacing)), i = min(Int(x), Self.pastSteps - 2)
            return $0.past[i] + ($0.past[i + 1] - $0.past[i]) * (x - Double(i))
        }
    }

    private func ownPast(_ ago: Double) -> Double {
        let newest = time - Double(ticks) / Self.historyRate          // Alter des jüngsten Rasterwerts
        guard ago > newest else { return newest > 0 ? ownFast + (ring[head] - ownFast) * max(0, ago) / newest : ownFast }
        let x = min(Double(Self.historyCount - 2), (ago - newest) * Self.historyRate)
        let i = Int(x), n = Self.historyCount
        let a = ring[(head - i + n) % n], b = ring[(head - i - 1 + n) % n]
        return a + (b - a) * (x - Double(i))
    }

    // MARK: Maße (Punkte bei Größe Mittel)

    /// Sichtbare Ausdehnung um die Mitte; nie kleiner als die Ruhe-Gestalt samt Schein.
    var extentPoints: Double {
        let l = min(1, max(0, level))
        switch style {
        case .afterglow: return dance?.extent ?? 100
        default: return 86 + 114 * Self.smooth(0, 1, l)
        }
    }

    /// Anteil der Panelbreite, den eine Stil-Miniatur zeigt: das sprechende Motiv samt Schein, ohne angeschnittene Kante.
    static func thumbnailCrop(_ style: FigureStyle) -> Double {
        switch style {
        case .afterglow: return 0.94
        case .echo: return 0.90
        default: return 0.56
        }
    }

    /// Halbe Breite des Warnkreuzes: es liegt ganz auf dem deckenden Kern der Ruhe-Gestalt.
    var warnCrossHalfPoints: Double {
        switch style {
        case .afterglow: return 37
        default: return 33
        }
    }

    // MARK: Packen

    /// Lichtblitz bei „Aha!“ und beim Antippen.
    private var flash: Double {
        blend(max(reaction == .aha ? Self.bump(reactionTime, rise: 0.07, fall: 0.14) : 0, 0.6 * Self.bump(tapTime, rise: 0.06, fall: 0.12))) { $0.flash }
    }

    /// Nachhall: das Echo steht rechts vom Kern; beim Nachdenken kreist es langsam um ihn.
    private var echoDirection: SIMD2<Double> {
        let rest = SIMD2(0.91, 0.06 * sin(time * 2.7) * level)
        let angle = thinkTime * 2.1, orbit = SIMD2(cos(angle), sin(angle)) * 0.91
        let own = rest + (orbit - rest) * think
        return SIMD2(blend(own.x) { $0.dir.x }, blend(own.y) { $0.dir.y })
    }

    func uniforms(center: (x: Double, y: Double), pixelsPerPoint: Double, presence: Double, lag: SIMD2<Double>, crossAlpha: Double) -> FlatUniforms {
        var u = FlatUniforms()
        let p = min(1, max(0, presence)), pop = p * p * (3 - 2 * p)
        u.view = FreeVec4(Float(center.x), Float(center.y), Float(max(1e-3, pixelsPerPoint)), Float(crossAlpha))
        if let echoSim {
            // Nachhall: weiches Aufblühen aus dem Kern; beim Auftauchen öffnen sich die Farbringe nacheinander,
            // beim Abtauchen ziehen sie sich vor dem Kern wieder ein.
            let bloom = 0.42 + 0.58 * pop + 0.04 * sin(.pi * pop) * pop
            u.state = FreeVec4(Float(Self.smooth(0, 0.72, p)), Float(bloom), Float(level), Float(fast))
            u.extra = FreeVec4(Float(lag.x), Float(lag.y), Float(warn), Float(flash))
            let bodies = echoSim.bodies
            let c0 = bodies[0]
            func pack(_ i: Int) -> FreeVec4 {
                let b = bodies[i]
                let stagger = Self.smooth(0.05 * Double(i), 0.70 + 0.07 * Double(i), p)
                let pos = c0.pos + (b.pos - c0.pos) * stagger
                let rad = c0.rad + (b.rad - c0.rad) * stagger
                let gl = b.glow * stagger
                return FreeVec4(Float(pos.x), Float(pos.y), Float(rad), Float(gl))
            }
            u.echo = FreeVec4(Float(c0.pos.x), Float(c0.pos.y), Float(c0.rad), Float(c0.glow))
            u.past = (pack(1), pack(2), pack(3), pack(4))
            return u
        }
        // Auftauchen: das Licht blüht aus dem Kern auf, Abtauchen umgekehrt
        u.state = FreeVec4(Float(Self.smooth(0, 0.75, p)), Float(0.35 + 0.65 * pop), Float(level), Float(fast))
        u.extra = FreeVec4(Float(lag.x), Float(lag.y), Float(warn), Float(flash))
        if let dance {
            u.state.x = Float(pop)
            dance.pack(&u, presence: pop)
            return u
        }
        let dir = echoDirection
        u.echo = FreeVec4(Float(dir.x), Float(dir.y), 0, 0)
        withUnsafeMutableBytes(of: &u.past) { raw in
            let f = raw.bindMemory(to: Float.self)
            for i in 0..<Self.pastSteps { f[i] = Float(past(Double(i) * Self.pastSpacing)) }
        }
        return u
    }
}

// MARK: - Nachlicht

/// Zwei Lichtfronten in einer gemeinsamen weichen Hülle. Die warme reagiert sofort,
/// die kühle folgt federnd. Ihre Differenz verschiebt und kippt die helle Überlagerung.
struct LightDance {
    struct Input { var level = 0.0, fast = 0.0, think = 0.0, warn = 0.0, tilt = 0.0 }
    private struct Spring {
        var value = 0.0, speed = 0.0
        mutating func follow(_ goal: Double, _ w: Double, _ damping: Double, _ dt: Double) {
            speed += ((goal - value) * w * w - speed * 2 * damping * w) * dt
            value += speed * dt
        }
    }

    private var warm = Spring(), cool = Spring(), sweep = Spring(), drift = Spring()
    private var clock = 0.0, ticks = 0, last = Input()
    private var phase = 0.0, breath = 0.0, accent = 0.0

    mutating func settle() { self = LightDance() }

    mutating func step(_ dt: Double, _ now: Input) {
        let start = clock
        clock += dt
        let h = 1.0 / 240
        while Double(ticks + 1) * h <= clock {
            ticks += 1
            let f = min(1, max(0, (Double(ticks) * h - start) / dt))
            let fast = last.fast + (now.fast - last.fast) * f
            let held = last.level + (now.level - last.level) * f
            // Relative Anstiege zählen auch beim Flüstern. Ein gehaltener Laut
            // trägt die Bewegung weiter, jede neue Silbe verschiebt ihre Phase.
            let rise = max(0, now.fast - last.fast) * h / dt
            let hit = min(0.06, rise / (0.18 + fast)) * (1 - now.think)
            accent += hit - accent * h * 8
            let raw = 0.30 * held + 0.70 * fast
            let wake = min(1, max(0, (raw - 0.012) / 0.075))
            let voice = 0.26 * wake * wake * (3 - 2 * wake) + 0.74 * raw
            breath += h * (1.95 + 1.25 * voice)
            phase += h * (3.4 + 3.8 * voice - now.think) + 1.8 * hit
            let push = min(1, accent)
            warm.follow(voice + 0.34 * push + 0.06 * sin(phase), 31, 0.55, h)
            cool.follow(0.62 * warm.value + 0.38 * held, 17, 0.54, h)
            let wave = (0.13 + 0.55 * voice + 0.54 * push) * sin(phase) + 0.14 * sin(breath)
            sweep.follow(wave + now.tilt, 22, 0.56, h)
            drift.follow(sweep.value, 12, 0.59, h)
        }
        last = now
    }

    var extent: Double { min(208, 132 + 78 * max(0, cool.value, warm.value)) }

    func pack(_ u: inout FlatUniforms, presence: Double) {
        let live = 1 - Double(u.extra.z)
        let lift = max(-0.08, min(1.13, cool.value)) * live
        let pull = tanh(2.4 * (warm.value - cool.value)) * live
        let lead = tanh(sweep.value) * live, trail = tanh(drift.value) * live
        let idle = max(0, 1 - 3 * lift) * live
        let x = 26 * trail + 8 * sin(breath) * live + 10 * idle * sin(phase + 1.4)
        let y = 16 + 10 * cos(breath * 1.4) * live - 11 * pull - 24 * (1 - presence)
        // Hülle in Punkten. Oben verliert sich die Farbe im Licht, unten läuft sie rund aus.
        let width = 73 + 35 * lift + 22 * abs(lead - trail)
        let height = 73 + 12 * lift - 8 * pull
        u.state.y = 1
        u.echo = FreeVec4(Float(x), Float(y), Float(1 - presence), Float(width))
        u.past.0 = FreeVec4(Float(height), Float(86 + 64 * lift + 16 * pull + 13 * idle * cos(phase)), Float(0.23 * trail), 0)
        // Die Silbe zieht die Linse vor der langsameren Hülle heraus und quer durch sie hindurch.
        let crest = -9 - 39 * pull + 10 * cos(phase) * live + 8 * idle * sin(phase - 0.5)
        let slope = 45 * lead - 20 * trail
        let focus = 0.46 * lead - 0.22 * trail
        let depth = 26 + 9 * pull + 5 * sin(breath * 1.3) * live
        u.past.1 = FreeVec4(Float(crest), Float(slope), Float(focus), Float(depth))
    }
}

// MARK: - Nachhall: gekoppelte 5-Körper-Federphysik mit Raum-Zeit-Nachhall

/// Kern + 4 Farbringe auf festem 240-Hz-Raster (60 und 120 Hz identisch): jeder Ring trägt seinen eigenen verzögerten
/// Sprach- und Richtungs-Moment (70..310 ms) durch eine untergedämpfte Feder -> echte Silbenwellen, schwingende Kreuzungen,
/// Überschwingen, Nachwippen und organisches Atmen in Pausen.
struct EchoPhysics {
    static let count = 5
    static let fixedDt = 1.0 / 240.0
    static let bufCount = 256        // ~1,07 s bei 240 Hz
    struct Body {
        var pos = SIMD2<Double>.zero, vel = SIMD2<Double>.zero
        var rad = 0.088, vRad = 0.0
        var glow = 0.0
    }
    struct Sample {
        var pulse = 0.0, phrase = 0.0, wake = 0.0, angle = 0.0, accent = 0.0
    }
    var bodies: [Body] = EchoPhysics.restBodies()
    private var buf = [Sample](repeating: Sample(), count: EchoPhysics.bufCount)
    private var head = 0
    private var voicePulse = 0.0, phraseEnv = 0.0
    private var mean = 0.0, accent = 0.0, armed = true     // laufendes Satzmittel, Betonung der Silbe dagegen (−1…1)
    private var aimAngle = 0.0, aimVel = 0.0, swingTarget = 0.0
    private var simTime = 0.0, stepAcc = 0.0, restartEase = 0.0
    private var wasSpeaking = false, lastKick = -10.0
    private var swayPhase = 0.5, reactedConfused = 0

    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    static func restBodies() -> [Body] {
        let cumW = [0.0, 1.00, 1.92, 2.76, 3.52]
        var out: [Body] = []
        let x0 = -0.014, r0 = 0.088
        out.append(Body(pos: SIMD2(x0, 0), rad: r0))
        for i in 1..<count {
            let off = 0.0108 * cumW[i]
            out.append(Body(pos: SIMD2(x0 + off, 0), rad: r0 + off * 1.08))
        }
        return out
    }

    mutating func reset(keepBodies: Bool = false) {
        if !keepBodies {
            bodies = Self.restBodies()
            aimAngle = 0; aimVel = 0; restartEase = 0
        } else {
            for i in 0..<Self.count {
                bodies[i].vel *= 0.15
                bodies[i].vRad *= 0.15
            }
            aimVel *= 0.15
            restartEase = 0.24
        }
        buf = [Sample](repeating: Sample(), count: Self.bufCount)
        head = 0
        voicePulse = 0; phraseEnv = 0; swingTarget = 0; stepAcc = 0
        mean = 0; accent = 0; armed = true
        wasSpeaking = false; lastKick = -10; reactedConfused = 0
    }

    mutating func triggerTap() {
        let dir = SIMD2(cos(aimAngle), sin(aimAngle))
        bodies[0].vRad += 0.62
        bodies[0].vel -= dir * 0.36
        bodies[1].vel += dir * 0.54; bodies[1].vRad += 0.40
        bodies[0].glow = min(1.35, bodies[0].glow + 1.0)
    }

    mutating func triggerReaction(_ r: BubbleSim.Reaction) {
        reactedConfused = 0
        let dir = SIMD2(cos(aimAngle), sin(aimAngle))
        switch r {
        case .aha:
            bodies[0].vRad += 0.82
            bodies[0].vel -= dir * 0.45
            bodies[1].vel += dir * 0.72; bodies[1].vRad += 0.54
            bodies[2].vel += dir * 0.50; bodies[2].vRad += 0.36
            bodies[0].glow = 1.35; bodies[1].glow = max(bodies[1].glow, 1.0)
        case .confused:
            swingTarget = 0.52
            aimVel += 4.6
            bodies[0].vel.y -= 0.24; bodies[1].vel.y += 0.38
            bodies[0].glow = max(bodies[0].glow, 0.65)
            reactedConfused = 1
        }
    }

    private func sample(ago seconds: Double) -> Sample {
        let x = min(Double(Self.bufCount - 2), max(0, seconds / Self.fixedDt))
        let i = Int(x), f = x - Double(i), n = Self.bufCount
        let a = buf[(head - i + n) % n], b = buf[(head - i - 1 + n) % n]
        return Sample(pulse: a.pulse + (b.pulse - a.pulse) * f,
                      phrase: a.phrase + (b.phrase - a.phrase) * f,
                      wake: a.wake + (b.wake - a.wake) * f,
                      angle: a.angle + (b.angle - a.angle) * f,
                      accent: a.accent + (b.accent - a.accent) * f)
    }

    /// Lautheit -> Antrieb. Hebt leise Sprache deutlich über die Ruhe und lässt lauter Luft nach oben.
    static func drive(loudness raw: Double) -> Double {
        let l = raw.isFinite ? min(1, max(0, raw)) : 0
        let xs = [0.0, 0.02, 0.10, 0.30, 0.60, 0.85, 1.0], ys = [0.0, 0.03, 0.27, 0.42, 0.64, 0.85, 1.0]
        for i in 1..<xs.count where l <= xs[i] { return ys[i - 1] + (ys[i] - ys[i - 1]) * (l - xs[i - 1]) / (xs[i] - xs[i - 1]) }
        return 1
    }

    mutating func step(_ dt: Double, voice: Double, level: Double,
                       think: Double, thinkTime: Double, warn: Double,
                       reaction: BubbleSim.Reaction?, reactionTime: Double) {
        stepAcc += min(0.05, max(0, dt))
        while stepAcc >= Self.fixedDt {
            stepAcc -= Self.fixedDt
            substep(Self.fixedDt, voice: voice, level: level,
                    think: think, thinkTime: thinkTime, warn: warn,
                    reaction: reaction, reactionTime: reactionTime)
        }
    }

    private mutating func substep(_ dt: Double, voice: Double, level: Double,
                                  think: Double, thinkTime: Double, warn: Double,
                                  reaction: BubbleSim.Reaction?, reactionTime: Double) {
        simTime += dt
        if restartEase > 0 { restartEase = max(0, restartEase - dt) }
        let easeScale = restartEase > 0 ? (0.42 + 0.58 * (1 - restartEase / 0.24)) : 1.0
        if reaction == .confused && reactedConfused == 1 && reactionTime >= 0.35 {
            reactedConfused = 2
            swingTarget = -0.58
            aimVel -= 6.8
            bodies[0].vel.y += 0.30; bodies[1].vel.y -= 0.44
            bodies[0].glow = max(bodies[0].glow, 0.80)
        }

        // Satzpegel und Betonung: die Silbe zählt gegen das laufende Mittel des Satzes, nicht als absolute Lautstärke.
        // So zeichnet Flüstern so klar wie Rufen, und ein langer lauter Satz bleibt nicht am Anschlag stehen.
        let phrIn = max(voice, level * 0.78)
        phraseEnv += (phrIn - phraseEnv) * (1 - exp(-dt * (phrIn > phraseEnv ? 20.0 : 5.4)))
        mean += (voice - mean) * (1 - exp(-dt * 6.5))
        let accentIn = tanh((voice - mean) / (0.045 + 0.055 * phraseEnv))
        accent += (accentIn - accent) * (1 - exp(-dt * (accentIn > accent ? 55.0 : 34.0)))
        let pIn = max(voice * (0.66 + 0.34 * accent), level * 0.10)
        voicePulse += (pIn - voicePulse) * (1 - exp(-dt * (pIn > voicePulse ? 44.0 : 18.0)))

        let rawVoice = max(voicePulse, phraseEnv)
        let wakeNow = Self.smooth(0.025, 0.16, rawVoice)

        // Organisches Atmen und leichtes Schweben (lebt auch in Pausen, ruhig bei Warnung)
        let calm = (1 - warn) * (1 - 0.70 * think)
        let ph = 2 * .pi * 0.28 * simTime
        let breath = (sin(ph) + 0.24 * sin(2 * ph - 0.55)) / 1.15
        let breathRad = 0.0054 * breath * calm * (1 - 0.50 * wakeNow)
        let breathSep = 0.0038 * (0.5 + 0.5 * breath) * calm * (1 - 0.65 * wakeNow)
        let idleAngle = (0.19 * sin(simTime * 0.60) + 0.09 * sin(simTime * 1.13 + 1.1)) * calm
        let idleFloat = SIMD2(0.0044 * sin(simTime * 0.71), 0.0054 * cos(simTime * 0.53)) * calm * (1 - 0.55 * wakeNow)

        // Sprach-Einsatz und Silben-Stöße: am Satzanfang fächert die Kette sofort asymmetrisch nach rechts auf (keine Zielscheibe!)
        let speaking = rawVoice > 0.040 && think < 0.3 && warn < 0.3
        let mainDir = SIMD2(cos(aimAngle), sin(aimAngle))
        let perp = SIMD2(-mainDir.y, mainDir.x)

        if speaking && !wasSpeaking {
            let k = 0.42 + 0.58 * min(1, rawVoice * 1.6)
            swayPhase += 2.0
            let swing = sin(swayPhase)
            swingTarget = swing * (0.20 + 0.20 * k)
            aimVel += swing * (2.8 * k)
            bodies[0].vRad += 0.34 * k
            bodies[0].vel += (-mainDir * 0.22 + perp * (swing * 0.16)) * k
            // Ringe starten sofort gestaffelt nach rechts -> kein konzentrisches Zusammenziehen auf den Kern
            bodies[1].vel += (mainDir * 0.52 - perp * (swing * 0.14)) * k; bodies[1].vRad += 0.32 * k
            bodies[2].vel += (mainDir * 0.46 - perp * (swing * 0.10)) * k; bodies[2].vRad += 0.26 * k
            bodies[3].vel += (mainDir * 0.36) * k; bodies[3].vRad += 0.18 * k
            bodies[0].glow = max(bodies[0].glow, 0.72 * k)
            lastKick = simTime
        }
        wasSpeaking = speaking

        // Jede Silbe stößt einmal an, sobald sie sich aus dem Satz hebt; neu scharf erst im Tal danach
        if accent < 0.05 { armed = true }
        if speaking && armed && accent > 0.30 && (simTime - lastKick) > 0.100 {
            lastKick = simTime; armed = false
            let punch = 0.34 + 0.52 * min(1, phraseEnv)
            swayPhase += 2.0 + 0.5 * punch
            let swing = sin(swayPhase)
            swingTarget = swing * (0.20 + 0.34 * punch)
            aimVel += swing * (2.2 + 2.2 * punch)
            bodies[0].vel += (-mainDir * 0.40 + perp * (swing * 0.24)) * punch
            bodies[0].vRad += 0.48 * punch
            bodies[1].vel += (mainDir * 0.60 - perp * (swing * 0.20)) * punch
            bodies[1].vRad += 0.44 * punch
            bodies[0].glow = min(1.38, bodies[0].glow + 0.80 * punch)
        }

        // Dezentes Schrei-Flimmern bei hoher Lautheit (lebendig, ohne nervöse Unruhe)
        if level > 0.76 && warn < 0.3 && think < 0.3 {
            let hot = (level - 0.76) / 0.24
            let vib = hot * (sin(simTime * 62.0) + 0.5 * sin(simTime * 97.0))
            bodies[0].vel += (perp * 0.34 + mainDir * 0.16) * vib * dt * 11
            bodies[0].vRad += 0.26 * hot * cos(simTime * 74.0) * dt * 9
        }

        // Richtungswinkel: schwingt bei Sprache flüssig ±34°, kehrt in Pausen sanft ins Schweben zurück, kreist beim Nachdenken
        if !speaking && reaction != .confused {
            swingTarget += (0 - swingTarget) * (1 - exp(-dt * 2.4))
        }
        if think > 0.02 {
            let orbit = thinkTime * 1.90
            let diff = atan2(sin(orbit - aimAngle), cos(orbit - aimAngle))
            aimVel += (34.0 * diff - 8.5 * aimVel) * dt
            aimAngle += aimVel * dt
        } else {
            let targetA = swingTarget + idleAngle * (1 - 0.45 * wakeNow)
            let wA = 7.0, zA = 0.54
            aimVel += (wA * wA * (targetA - aimAngle) - 2 * zA * wA * aimVel) * dt
            aimAngle = min(0.66, max(-0.66, aimAngle + aimVel * dt))
        }

        // Verlauf in den Ringpuffer schreiben (Basis für echten zeitversetzten Nachhall je Ring)
        head = (head + 1) % Self.bufCount
        buf[head] = Sample(pulse: voicePulse, phrase: phraseEnv, wake: wakeNow, angle: aimAngle, accent: accent)

        // Fächerweite: der Satz bestimmt die Grundöffnung, die Betonung schlägt darüber und darunter aus
        func spreadAt(_ smp: Sample) -> Double {
            let base = 0.16 * smp.wake + 0.68 * smp.phrase, swing = 0.11 * smp.wake + 0.19 * smp.phrase
            return max(0.17 * smp.wake, base + swing * smp.accent) * (1 - 0.78 * warn)
        }

        let s0 = spreadAt(buf[head])
        // Der Ausschlag läuft in 90 ms durch alle Ringe (kürzer als eine Silbe, sonst löschen sich die Ringe gegenseitig aus),
        // Richtung und Leuchten hallen bis 310 ms nach.
        let delays = [0.0, 0.070, 0.145, 0.225, 0.310], reachDelays = [0.0, 0.016, 0.036, 0.060, 0.088]
        let sDelayed = (1..<Self.count).map { spreadAt(sample(ago: reachDelays[$0])) }
        let sFan = (s0 + sDelayed.reduce(0, +)) / Double(Self.count)

        // Kern (Körper 0): Gegenrückstoß folgt dem tatsächlichen Fächer (springt am Satzanfang nicht allein nach links weg)
        let d0 = SIMD2(cos(aimAngle), sin(aimAngle))
        let recoilDist = (0.014 + 0.068 * sFan + 0.018 * voicePulse) * (1 - warn) * (1 - 0.82 * think)
        let p0T = -d0 * recoilDist + idleFloat
        let r0T = (0.088 + 0.022 * s0 + 0.018 * voicePulse) * (1 - think)
                + (0.098 + 0.008 * sin(thinkTime * 2.5)) * think
                + breathRad + 0.016 * warn
        let w0p = 20.5 * easeScale, z0p = restartEase > 0 ? 0.92 : 0.42
        let w0r = 22.5 * easeScale, z0r = restartEase > 0 ? 0.92 : 0.38
        bodies[0].vel += (w0p * w0p * (p0T - bodies[0].pos) - 2 * z0p * w0p * bodies[0].vel) * dt
        bodies[0].pos += bodies[0].vel * dt
        let maxCore = max(0.02, bodies[0].rad * 0.84)
        let cLen = simd_length(bodies[0].pos)
        if cLen > maxCore { bodies[0].pos *= maxCore / cLen; bodies[0].vel *= 0.65 }
        bodies[0].vRad += (w0r * w0r * (r0T - bodies[0].rad) - 2 * z0r * w0r * bodies[0].vRad) * dt
        bodies[0].rad = min(0.165, max(0.068, bodies[0].rad + bodies[0].vRad * dt))

        let g0T = min(1.25, 0.16 * wakeNow + 0.82 * voicePulse + 0.14 * phraseEnv + 0.32 * think) * (1 - 0.82 * warn)
        bodies[0].glow += (g0T - bodies[0].glow) * (1 - exp(-dt * (g0T > bodies[0].glow ? 30.0 : 9.0)))

        // 4 Farbringe: jeder Ring trägt seinen EIGENEN zeitversetzten Sprach- und Richtungs-Moment (70..310 ms);
        // ein sofortiger Öffnungs-Anteil verhindert am Satzanfang jede konzentrische Zielscheibe, während die volle
        // Silbenwelle sichtbar durch die Ringe läuft.
        let cumW    = [0.0, 1.00, 1.92, 2.76, 3.52]
        let omegasP = [0.0, 29.0, 25.5, 22.5, 19.5]
        let zetasP  = [0.0, 0.34, 0.32, 0.31, 0.30]
        let omegasR = [0.0, 30.0, 26.5, 23.0, 20.0]
        let zetasR  = [0.0, 0.34, 0.32, 0.31, 0.30]

        for i in 1..<Self.count {
            let fi = Double(i)
            let smp = sample(ago: delays[i])
            let si = sDelayed[i - 1]
            // Sofortiger asymmetrischer Vorlauf am Satzanfang: Ringe rücken sofort nach rechts aus, statt auf den Kern zu fallen
            let posSpread = max(si, s0 * (0.52 - 0.07 * fi))
            let radSpread = si * 0.82 + posSpread * 0.18

            let baseDist = (0.0108 + breathSep + 0.050 * posSpread) * (1 - 0.72 * warn)
            let thinkDist = 0.029 + 0.008 * sin(thinkTime * 2.4 - fi * 0.75)
            let offDist = (baseDist * (1 - think) + thinkDist * think) * cumW[i]
            let radRatio = (1.08 - 0.38 * radSpread) * (1 - think) + 0.96 * think

            // Eigener verzögerter Winkel -> bei Richtungswechsel schneiden die neuen inneren Ringe die alten äußeren!
            let ringAngle = think > 0.02 ? (aimAngle - fi * 0.40 * think) : smp.angle
            let rDir = SIMD2(cos(ringAngle), sin(ringAngle))

            // Bezugspunkt ist der sanfte Ruheschwerpunkt `p0T` + anteilige Mitnahme vom Nachbarn (kein Zielscheiben-Sog!)
            let anchorPos = p0T + rDir * offDist
            let anchorRad = (0.088 + 0.022 * radSpread) + offDist * radRatio
            let stepW = cumW[i] - cumW[i - 1]
            let chainPos = bodies[i - 1].pos + rDir * ((baseDist * (1 - think) + thinkDist * think) * stepW)
            let chainRad = bodies[i - 1].rad + ((baseDist * (1 - think) + thinkDist * think) * stepW) * radRatio
            let tPos = anchorPos * 0.74 + chainPos * 0.26
            let tRad = anchorRad * 0.74 + chainRad * 0.26

            let wp = omegasP[i] * easeScale, zp = restartEase > 0 ? 0.92 : zetasP[i]
            bodies[i].vel += (wp * wp * (tPos - bodies[i].pos) - 2 * zp * wp * bodies[i].vel) * dt
            bodies[i].pos += bodies[i].vel * dt

            let wr = omegasR[i] * easeScale, zr = restartEase > 0 ? 0.92 : zetasR[i]
            bodies[i].vRad += (wr * wr * (tRad - bodies[i].rad) - 2 * zr * wr * bodies[i].vRad) * dt
            bodies[i].rad = min(0.32, max(0.078, bodies[i].rad + bodies[i].vRad * dt))

            // Sicherheitsgrenze im weichen Panelfenster (204 pt = 0,464 Einheiten)
            let reach = simd_length(bodies[i].pos) + bodies[i].rad
            if reach > 0.432 {
                let over = reach - 0.432
                let len = simd_length(bodies[i].pos)
                if len > 1e-4 { bodies[i].pos -= (bodies[i].pos / len) * (over * 0.65) }
                bodies[i].rad = max(0.08, bodies[i].rad - over * 0.35)
            }

            // Zeitversetzte Silben-Lichtwelle + kinetischer Impulsglanz bei schneller Ringbewegung
            let kinetic = min(0.50, simd_length(bodies[i].vel) * 1.2 + abs(bodies[i].vRad) * 1.5)
            let gTarget = min(1.35, (0.14 * smp.wake + 0.88 * smp.pulse + 0.12 * smp.phrase + 0.30 * think + kinetic) * (1 - 0.8 * warn))
            let upRate = 24.0 - 2.2 * fi
            let dnRate = 10.5 - 0.9 * fi
            bodies[i].glow += (gTarget - bodies[i].glow) * (1 - exp(-dt * (gTarget > bodies[i].glow ? upRate : dnRate)))
        }
    }
}

// MARK: - Trefferfläche

/// Sichtbare Gestalt an einem Punkt, nachgerechnet aus denselben Uniforms, die der Shader bekommt. Nur die Formteile der beiden
/// Fragmentfunktionen, ohne Farbe. Wer dort Form oder Lage ändert, zieht es hier nach; `FlatStyleTest` vergleicht beide.
extension FlatUniforms {
    private typealias V2 = SIMD2<Float>
    private static func ss(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
    private static func soft(_ d: Float, _ blur: Float) -> Float { 1 / (1 + exp(min(24, max(-24, d / blur)))) }

    /// Gehört der Zielpixel (`x`, `y`, Ursprung oben links) zur sichtbaren Gestalt?
    func covers(_ style: FigureStyle, x: Double, y: Double) -> Bool {
        let d = (V2(Float(x), Float(y)) - V2(view.x, view.y)) / view.z
        guard simd_length(d) < 217 else { return false }              // weiches Panelfenster, dort halb ausgeblendet
        // Deckender Kern unter dem Warnkreuz, wie in flWarningCore.
        if view.w > 0.001 && view.w * (1 - Self.ss(64, 82, simd_length(d))) > 0.24 { return true }
        var q = d - V2(extra.x, extra.y) * (0.35 + 0.65 * Self.ss(0, 150, simd_length(d)))
        q /= max(state.y, 0.01)
        switch style {
        case .afterglow: return capsule(q)
        default: return rings(q)
        }
    }

    /// Dieselbe durchgehende Hülle wie in flat_nachlicht_fs.
    private func capsule(_ q: V2) -> Bool {
        let p = q - V2(echo.x, echo.y)
        let u = (p.x + past.0.z * p.y) / echo.w
        let v = max(0, p.y) / past.0.x
        let t = max(0, -p.y / past.0.y)
        let edge = (simd_length(V2(u, v)) - 1) * echo.w
        let mask = Self.soft(edge, 5 + 6 * t) * exp(-t * t * (1 + 0.55 * u * u + 0.40 * t * t))
        return mask > 0.24
    }

    private func rings(_ q: V2) -> Bool {
        let scale: Float = 440
        let p = V2(q.x, -q.y) / scale
        let drag = V2(extra.x, -extra.y) / scale
        let bodies = [echo, past.0, past.1, past.2, past.3]
        func gauss(_ x: Float) -> Float { exp(-x * x) }
        // Kern: sicher greifbar
        let c0 = V2(bodies[0].x, bodies[0].y), r0 = max(bodies[0].z, 0.01), g0 = bodies[0].w
        let d0 = simd_length(p - c0)
        var peak = 2.15 * gauss(d0 / (r0 * 1.02))
                 + 1.05 * gauss(d0 / (r0 * 0.62)) * (0.85 + 0.45 * g0)
                 + 1.25 * gauss((d0 - r0 * 0.96) / (0.017 + 0.005 * g0)) * (0.76 + 0.38 * g0)
                 + 0.78 * gauss((d0 - r0) / 0.075) * (0.78 + 0.26 * g0)
        // 4 Farbringe inkl. Linsen-Füllung exakt aus den gepackten Uniforms
        let fillW: [Float] = [0.36, 0.21, 0.14, 0.10]
        for i in 1..<5 {
            let n = Float(i)
            let ci = V2(bodies[i].x, bodies[i].y) - drag * (0.08 * n)
            let ri = max(bodies[i].z, 0.01), gi = bodies[i].w
            let s = simd_length(p - ci) - ri
            var w = 0.0095 + 0.0024 * n + 0.0010 * n * n
            w *= 0.72 + 1.40 * (1 - Self.ss(-0.044, 0.026, s))
            let rim = gauss(s / w), halo = gauss(s / (w * 2.5))
            let insideDisc = 1 - Self.ss(-0.018, 0.018, s)
            let innerGrad = exp(max(s, -0.24) * 4.8)
            let bodyFill = insideDisc * fillW[i - 1] * (0.32 + 0.68 * innerGrad)
            let e = (0.92 - 0.10 * n) * (0.68 + 0.70 * gi)
            peak += e * (1.12 * rim + 0.15 * halo + bodyFill)
        }
        let a = 1 - exp(-peak * 1.35)
        return a > 0.24
    }
}
