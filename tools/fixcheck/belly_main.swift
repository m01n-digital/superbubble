import Cocoa
import CryptoKit
import Metal
import simd

_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)
let resources = URL(fileURLWithPath: CommandLine.arguments[1])
let work = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
let fm = FileManager.default
let field = work.appendingPathComponent(UUID().uuidString, isDirectory: true)
try fm.createDirectory(at: field, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: field) }
L10n.resourcesRootOverride = resources

struct Failure: Error, CustomStringConvertible { let description: String }
func require(_ ok: Bool, _ message: String) throws {
    if !ok { throw Failure(description: message) }
}

func bitmap(_ width: Int, _ height: Int) -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width*4,
              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func png(_ image: CGImage) -> Data {
    NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
}

func motif() -> CGImage {
    let c = bitmap(224, 164)
    c.setFillColor(CGColor(srgbRed: 0.18, green: 0.62, blue: 0.84, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: 224, height: 164))
    c.setFillColor(CGColor(srgbRed: 1, green: 0.85, blue: 0.32, alpha: 1))
    c.fillEllipse(in: CGRect(x: 130, y: 93, width: 48, height: 48))
    for (x,h) in [(-60,95),(58,75)] {
        c.setFillColor(CGColor(srgbRed: 0.08, green: Double(h)/200, blue: 0.32, alpha: 1))
        c.move(to: CGPoint(x:x,y:0))
        c.addLine(to: CGPoint(x:x+96,y:h))
        c.addLine(to: CGPoint(x:x+215,y:0))
        c.fillPath()
    }
    return c.makeImage()!
}

func scene(_ p: OverlayPosition, size: FigureSize = .medium, drive: BubbleSim.Drive = .holding) -> BubbleSim {
    let sim = BubbleSim()
    sim.position = p
    sim.figureScale = size.scale
    let panel = p.panelSize(for: size)
    sim.layout(width: panel.width, height: panel.height)
    sim.notchWidthPoints = p == .obenMitte ? 186 : 0
    sim.setDrive(drive)
    for i in 0..<240 {
        sim.applyInput(level: drive == .holding ? 1 : 0, syllable: drive == .holding ? 1 : 0, pitchTilt: 1, mouse: nil, mouseDown: false, nowMs: Double(i)*1000/60)
        sim.advanceClock(by: 1/60)
        _ = sim.physics(1/60)
    }
    return sim
}

func exerciseModel(_ renderer: BubbleRenderer, files: [URL], image: Data) throws {
    let root = field.appendingPathComponent("images", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    let tray = BellyTray(restricted: false, tempRoot: root)
    let denied = BellyTray(restricted: true, tempRoot: root)
    try require(!denied.add(imageData: image) && !denied.add(file: files[0]), "restricted")
    var feedbackCount = 0
    denied.onPop = { feedbackCount += 1 }
    denied.onTension = { feedbackCount += 1 }
    denied.notifyTension()
    denied.notifyPop()
    try require(feedbackCount == 0, "restricted haptic callback")
    tray.onPop = { feedbackCount += 1 }
    let alias = field.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: files[0])
    let hardLink = field.appendingPathComponent("hard-link")
    try fm.linkItem(at: files[0], to: hardLink)
    let rootAlias = field.appendingPathComponent("linked-root")
    try fm.createSymbolicLink(at: rootAlias, withDestinationURL: root)
    try require(!BellyTray(restricted: false, tempRoot: rootAlias).add(imageData: image), "O_NOFOLLOW root")
    let hash = SHA256.hash(data: try Data(contentsOf: files[0]))
    let date = try files[0].resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    let folderDate = try files[1].resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    try require(tray.add(file: files[0]) && tray.add(file: alias) && tray.add(file: hardLink) && tray.count == 1, "canonical duplicate")
    for file in files.dropFirst().prefix(7) { try require(tray.add(file: file), "add fixture") }
    try require(tray.count == 8 && !tray.add(file: files[8]), "capacity")
    let sim = scene(.untenRechts)
    func transfer(_ i: Int, success: Bool) throws {
        tray.update(sim: sim, renderer: renderer, dt: 1/60)
        let start = tray.items[i].position
        try require(tray.beginPull(start, sim: sim), "hit item")
        let delta = simd_normalize(SIMD2(0.22,0.12)) * (2.14 * sim.r)
        try require(tray.pull(to: start + delta) == nil, "elastic before threshold")
        for _ in 0..<18 { tray.update(sim: sim, renderer: renderer, dt: 1/60) }
        try require(tray.items[i].pullStretch > 0.06 && simd_distance(tray.items[i].position, start) > 0.04, "elastic stretch")
        // Reconstruct all four displayed corners from the actual Metal uniforms.
        let bounds = renderer.bellyUniforms[1+2*i], rotation = renderer.bellyUniforms[2+2*i]
        let axis = SIMD2(cos(Double(rotation.w)), sin(Double(rotation.w)))
        var expected = CGRect.null
        for x in [-1.0, 1.0] {
            for y in [-1.0, 1.0] {
                var d = SIMD2(x * Double(rotation.x) - y * Double(rotation.y),
                              x * Double(rotation.y) + y * Double(rotation.x)) * Double(bounds.w)
                d += axis * simd_dot(d, axis) * Double(bounds.z / bounds.w - 1)
                let corner = sim.toClient(Double(bounds.x) + d.x, Double(bounds.y) + d.y)
                expected = expected.union(CGRect(x:corner.x,y:corner.y,width:0,height:0))
            }
        }
        let drag = tray.pull(to: start + SIMD2(2.151 * sim.r,0))
        try require(drag.map { abs(expected.width-$0.clientFrame.width) < 0.001 &&
            abs(expected.height-$0.clientFrame.height) < 0.001 } == true, "native preview vs Metal extents")
        let centre = sim.toClient(tray.items[i].position.x, tray.items[i].position.y)
        try require(drag.map { abs($0.clientFrame.midX - centre.x) < 1e-6 && abs($0.clientFrame.midY - centre.y) < 1e-6 &&
            $0.image.size == $0.clientFrame.size } == true, "preview centre/size")
        try require(drag?.url == tray.items[i].source.url && tray.draggingItemID == tray.items[i].id, "drag writer URL")
        tray.update(sim: sim, renderer: renderer, dt: 1/60)
        try require(Int(renderer.bellyUniforms.first?.x ?? 0) == tray.count-1, "hide source tile")
        tray.finishDrag(success: success)
    }
    try transfer(0, success: false)
    for _ in 0..<180 { tray.update(sim: sim, renderer: renderer, dt: 1/60) }
    try require(tray.count == 8 && simd_distance(tray.items[0].position, sim.bellyAnchor(index: 0, count: 8)) < 0.001 &&
                tray.items.allSatisfy { $0.angle.isFinite && $0.scale.isFinite }, "cancel settles")
    try transfer(0, success: true)
    try require(tray.count == 7, "successful release")
    tray.clear()
    try require(tray.add(imageData: image), "raw image add")
    let raw = tray.items[0].source.url, session = raw.deletingLastPathComponent()
    let permissions = try fm.attributesOfItem(atPath: session.path)[.posixPermissions] as? Int
    try require(permissions == 0o700 && (try Data(contentsOf: raw)).starts(with: [137,80,78,71]), "private PNG")
    try transfer(0, success: true)
    try require(tray.retiredTempURLs.contains(raw) && fm.fileExists(atPath: raw.path), "retirement grace")
    try require(tray.add(imageData: image), "second raw")
    let immediate = tray.items[0].source.url
    tray.clear()
    try require(!fm.fileExists(atPath: immediate.path), "explicit clear")
    tray.cleanup()
    try require(try fm.contentsOfDirectory(atPath: root.path).isEmpty, "session left debris")
    try require(try SHA256.hash(data: Data(contentsOf: files[0])) == hash &&
                files[0].resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == date &&
                files[1].resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == folderDate, "original changed")
    try require(OverlayMetalView.outgoingOperations == [.copy, .generic, .link], "source mask")
    try require(feedbackCount == 3, "one feedback per threshold")
    let silent = SoundEffects(restricted: false)
    silent.enabled = { false }
    try require(!silent.play(.pop) && !SoundEffects(restricted: true).play(.pop) &&
                SoundEffects.wav(.pop).count == 44 + 2640 * 2, "silent guards and 110 ms PCM")
    print("OK model: original SHA256 \(hash), file and folder mtimes unchanged, capacity 8, 0700, symlink refusal, deferred unlink and clean shutdown")
}

func bodyUniforms(_ sim: BubbleSim) -> [Float] {
    var u = [Float](repeating: 0, count: BubbleSim.uniformVec4Count * 4)
    sim.fillUniforms(&u, colorId: 0)
    return u
}

func nodeAlong(_ u: [Float], _ i: Int, _ direction: SIMD2<Double>) -> Double {
    let offset = (2 + i) * 4
    return simd_dot(SIMD2(Double(u[offset]), Double(u[offset + 1])), direction)
}

func pullDirection(_ p: OverlayPosition) -> SIMD2<Double> {
    simd_normalize(SIMD2(p.edgeX == 0 ? -0.45 : -Double(p.edgeX),
                         p.edgeY == 0 ? 0.45 : -Double(p.edgeY)))
}

// The attached sides deliberately meet the bezel. The other sides must remain transparent.
func checkPullFrame(_ sim: BubbleSim, size: FigureSize, renderer: BubbleRenderer, reference: BubbleRenderer, jelly: Bool = false) throws {
    try autoreleasepool {
        let p = sim.position, panel = p.panelSize(for: size)
        let w = Int((2 * panel.width).rounded()), h = Int((2 * panel.height).rounded())
        var optics = RenderOptics.standard
        optics.jellyEnabled = jelly
        guard let image = renderer.renderOffscreen(sim: sim, colorId: 0, width: w, height: h, optics: optics),
              let mask = reference.renderOffscreen(sim: sim, colorId: 0, width: w, height: h, optics: optics) else {
            throw Failure(description: "Retina pull frame")
        }
        let actual = [UInt8](image.dataProvider!.data! as Data)
        let shape = [UInt8](mask.dataProvider!.data! as Data)
        for k in stride(from: 0, to: actual.count, by: 4) {
            if shape[k+3] == 0 {
                try require(actual[k] | actual[k+1] | actual[k+2] | actual[k+3] == 0, "RGBA outside pulled silhouette")
            }
            if actual[k+3] != 0 {
                let x = k/4 % w, y = k/4 / w
                if y == 0 && p == .obenMitte && sim.notchWidthPoints > 0 {
                    try require(abs(Double(x) + 0.5 - Double(w)/2) <= sim.notchWidthPoints, "ink beyond Retina notch opening")
                }
                if (x == 0 && p.edgeX != -1) || (x == w-1 && p.edgeX != 1) ||
                   (y == 0 && p.edgeY != 1) || (y == h-1 && p.edgeY != -1) {
                    throw Failure(description: "free panel edge clipped at \(x),\(y), \(p) \(size)")
                }
            }
        }
    }
}

func exerciseTargeting(_ renderer: BubbleRenderer, reference: BubbleRenderer, files: [URL]) throws {
    let fallback = scene(.untenMitte)
    let tray = BellyTray(restricted: false, tempRoot: field)
    try require(tray.add(file: files[0]), "single hit fixture")
    tray.update(sim: fallback, renderer: renderer, dt: 1/60)
    let tile = tray.items[0], head = SIMD2(fallback.symbolAnchor.x, fallback.symbolAnchor.y)
    try require(tray.hit(tile.position + SIMD2(0.55 * fallback.r, 0)) == tile.id && tray.hit(head) == nil,
                "single generous belly, head clear")
    let pointScale = fallback.toClient(1, 0).x - fallback.toClient(0, 0).x
    let pixel = SIMD2(1.0 / pointScale, 0)
    try require(tray.beginPull(tile.position, sim: fallback), "first pixel grip")
    let distance = 2.15 * fallback.r * pointScale
    var lastFraction = 1.0
    for points in [1.0, 0.35 * distance, 0.70 * distance, 0.95 * distance] {
        let offset = pixel * points
        try require(tray.pull(to: tile.position + offset) == nil, "fast drag below threshold")
        fallback.advanceClock(by: 1/60); _ = fallback.physics(1/60)
        tray.update(sim: fallback, renderer: renderer, dt: 1/60)
        let travel = (tray.items[0].position.x - tile.position.x) * pointScale
        let fraction = travel / points
        try require(fraction < lastFraction && fraction > 0.57 && (points > 1 || fraction > 0.85) &&
                    (points < 0.95 * distance || fraction < 0.66) && tray.items[0].scale >= 1.14,
                    "fast drag \(points) pt -> \(travel) pt")
        lastFraction = fraction
    }
    _ = tray.pull(to: tile.position - pixel * (0.7 * distance))
    tray.update(sim: fallback, renderer: renderer, dt: 1/60)
    try require(tray.items[0].position.x < tile.position.x, "first frame after reversal")
    tray.endPull()
    for _ in 0..<150 {
        fallback.advanceClock(by: 1/60); _ = fallback.physics(1/60)
        tray.update(sim: fallback, renderer: renderer, dt: 1/60)
    }
    for n in 2...8 {
        try require(tray.add(file: files[n-1]), "multi hit fixture")
        for _ in 0..<100 { tray.update(sim: fallback, renderer: renderer, dt: 1/60) }
        let a = tray.items[0], b = tray.items[1]
        for t in [0.42, 0.58] {
            let point = a.position + (b.position - a.position) * t
            try require(tray.hit(point) == (t < 0.5 ? a.id : b.id), "nearest of \(n)")
        }
        try require(tray.hit(a.position - SIMD2(0.03, -0.31)) == a.id, "padded tile \(n)")
    }
    tray.clear()
    renderer.setBellyTiles([])
    for p in OverlayPosition.allCases {
        for size in FigureSize.allCases {
            for direction in [pullDirection(p), -pullDirection(p), SIMD2(1.0, 0), SIMD2(-1.0, 0)] {
                let sim = scene(p, size: size)
                sim.incomingDragPoint = SIMD2(sim.head.x, sim.head.y) + direction * (4 * sim.r)
                for i in 1...80 {
                    sim.advanceClock(by: 1/60); _ = sim.physics(1/60)
                    let uniforms = bodyUniforms(sim)
                    try require(uniforms.allSatisfy(\.isFinite) && sim.standby == 1, "invitation finite/standby")
                    if i == 18 || i == 80 {
                        let head = nodeAlong(uniforms, 0, direction) / sim.r, belly = nodeAlong(uniforms, 1, direction) / sim.r
                        try require(head > 0.34 && head <= 0.52 && belly > 0.30 && uniforms[14] > 0 && uniforms[15] > 0,
                                    "invitation displacement \(head), \(belly), q \(uniforms[14]), z \(uniforms[15])")
                        try checkPullFrame(sim, size: size, renderer: renderer, reference: reference)
                    }
                }
                sim.incomingDragPoint = nil
                for _ in 0..<420 { sim.advanceClock(by: 1/60); _ = sim.physics(1/60) }
                try require(abs(nodeAlong(bodyUniforms(sim), 0, direction)) < 0.003, "invitation failed to settle")
            }
        }
    }
    print("OK hit areas 1–8; 96 invitation scenes, 192 Retina edge masks, no nonfinite values")
}

func exerciseTremor() throws {
    for load in [0.72, 0.97] {
        let sim = scene(.untenMitte)
        sim.beginBellyGrip(index: 0, count: 1)
        sim.setBellyPull(SIMD2(0, sim.r * 2.15 * load))
        var samples = [[Double]](repeating: [], count: 2)
        for frame in 0..<180 {
            sim.advanceClock(by: 1/60); _ = sim.physics(1/60)
            if frame >= 120 {
                let u = bodyUniforms(sim)
                for i in 0..<2 { samples[i].append(Double(u[8 + 4*i]) / sim.r) }
            }
        }
        for series in samples {
            let mean = series.reduce(0,+) / Double(series.count)
            let swings = zip(series, series.dropFirst()).filter { $0 < mean && $1 >= mean }.count
            let span = series.max()! - series.min()!
            try require(load == 0.72 ? span < 0.001 : ((0.006...0.036).contains(span) && (11...13).contains(swings)),
                        "transverse vibration at \(load): span \(span) r, cycles \(swings)")
        }
    }
}

func exercisePull(_ renderer: BubbleRenderer, reference: BubbleRenderer, file: URL) throws {
    try require(BellyPhysics.pullOutThresholdInRadii == 2.15, "file release distance in radii")
    var scenes = 0
    reference.backdrop = renderer.backdrop
    var hdrFrames = 0
    var hdrFinite = true
    renderer.debugHDRReadback = { rgba, _, _ in
        hdrFrames += 1
        hdrFinite = hdrFinite && rgba.allSatisfy(\.isFinite)
    }
    defer { renderer.debugHDRReadback = nil }
    for p in OverlayPosition.allCases {
        for size in FigureSize.allCases {
            let sim = scene(p, size: size), tray = BellyTray(restricted: false)
            let direction = pullDirection(p), dt = 1.0 / 60
            let label = "\(p.rawValue) \(size.rawValue)"
            try require(tray.add(file: file), label)
            func step() {
                sim.advanceClock(by: dt)
                _ = sim.physics(dt)
                tray.update(sim: sim, renderer: renderer, dt: dt)
            }
            step()
            // Release below threshold, then try both native-session outcomes on the same item.
            var gentleRecoil = 0.0
            for attempt in 0..<3 {
                let origin = tray.items[0].position
                let start = origin + SIMD2(0.06, -0.04) // grab away from the tile centre
                let rest = bodyUniforms(sim)
                try require(tray.beginPull(start, sim: sim), "grab " + label)
                var feedback: [String] = []
                tray.onTension = { feedback.append("tension") }
                tray.onPop = { feedback.append("pop") }
                if attempt == 1 {
                    for load in [0.5799, 0.5801, 0.22, 0.59] {
                        _ = tray.pull(to: start + direction * (load * 2.15 * sim.r))
                        try require(feedback == (load == 0.5799 ? [] : ["tension"]), "tension latch " + label)
                    }
                    tray.endPull()
                    try require(tray.beginPull(start, sim: sim), "regrip after tension")
                    feedback.removeAll()
                }
                let heldRadii = attempt == 0 ? 1.075 : 2.149
                for i in 1...30 {
                    let delta = direction * (heldRadii * sim.r * Double(min(i,18)) / 18)
                    try require(tray.pull(to: start + delta) == nil, "early pop " + label)
                    step()
                }
                let held = bodyUniforms(sim)
                let head = nodeAlong(held, 0, direction), belly = nodeAlong(held, 1, direction)
                let travel = simd_dot(tray.items[0].position - origin, direction)
                let minExtension = attempt == 0 ? 0.66 : 1.04
                try require(head - nodeAlong(rest, 0, direction) > minExtension * sim.r &&
                            belly - nodeAlong(rest, 1, direction) > minExtension * sim.r &&
                            held[14] < (attempt == 0 ? -0.04 : -0.14) && held[15] < (attempt == 0 ? -0.08 : -0.15), "weak body/q/z pull " + label)
                let ratio = travel / (heldRadii * sim.r)
                try require(attempt == 0 ? (0.81...0.85).contains(ratio) : (0.61...0.63).contains(ratio),
                            "resisted tile fraction \(ratio) " + label)
                try require(attempt == 0 || (tray.items[0].scale > 1.27 && tray.items[0].pullStretch > 0.76),
                            "tile scale/stretch at release " + label)
                try require(feedback == (attempt == 0 ? [] : ["tension"]), "feedback before release")

                if attempt == 2 && p == .untenMitte {
                    let pts = p.panelSize(for: size).height / (2 * sim.halfHeight)
                    print(String(format: "Pull %@: threshold %.2f pt, head %.2f pt, belly %.2f pt, tile %.2f pt",
                                     size.rawValue, 2.15 * sim.r * pts, (head-nodeAlong(rest,0,direction))*pts,
                                     (belly-nodeAlong(rest,1,direction))*pts, travel*pts))
                }
                if attempt == 0 {
                    try checkPullFrame(sim, size: size, renderer: renderer, reference: reference, jelly: true)
                    tray.endPull()
                } else {
                    try require(tray.pull(to: start + direction * (2.149 * sim.r)) == nil, "below threshold " + label)
                    let drag = tray.pull(to: start + direction * (2.151 * sim.r))
                    try require(drag?.url == tray.items[0].source.url && tray.draggingItemID == tray.items[0].id,
                                "threshold follows moving belly " + label)
                }
                try require(feedback == (attempt == 0 ? [] : ["tension","pop"]), "feedback after release")
                try require(tray.pulledID == nil, "stale grip " + label)
                step()
                let released = bodyUniforms(sim)
                let ripple = (0..<BubbleSim.rippleSlots).contains {
                    let k = (2 + BubbleSim.spineCount + $0) * 4
                    let expected = 0.092 * (attempt == 0 ? 0.48 * 0.5 : 1.45)
                    return abs(Double(released[k + 3]) - expected) < 1e-6 && released[k + 2] < 0.03
                }
                try require(nodeAlong(released, 0, direction) < head - 0.01 &&
                            nodeAlong(released, 1, direction) < belly - 0.015 &&
                            released[15] > held[15] && released[14] > held[14] && ripple, "snap \(attempt): head \(head-nodeAlong(released,0,direction)) belly \(belly-nodeAlong(released,1,direction)) z \(released[15]-held[15]) q \(released[14]-held[14]) ripple \(ripple) " + label)
                let recoil = belly - nodeAlong(released, 1, direction)
                if attempt == 0 { gentleRecoil = recoil }
                else { try require(recoil > gentleRecoil * 2, "plop vs early release " + label) }
                for _ in 1..<6 { step() }
                try require(nodeAlong(bodyUniforms(sim), 1, direction) < belly - (attempt == 0 ? 0.15 : 1.0), "100ms recoil " + label)
                if attempt > 0 { tray.finishDrag(success: attempt == 2) }
                var minimum = Double.infinity
                var crossings = 0, sign = 1
                for _ in 0..<480 {
                    step()
                    let u = bodyUniforms(sim)
                    try require(u.allSatisfy(\.isFinite), "nonfinite " + label)
                    let displacement = nodeAlong(u, 1, direction)
                    if displacement * Double(sign) < -0.012 {
                        crossings += 1
                        sign = -sign
                    }
                    try require((0..<BubbleSim.spineCount).allSatisfy {
                        abs(u[8 + 4*$0]) <= Float(3.2 * sim.r) && abs(u[9 + 4*$0]) <= Float(3.2 * sim.r)
                    }, "SAFE_R " + label)
                    minimum = min(minimum, displacement)
                }
                try require(attempt == 0 || crossings >= 6, "fewer than three swings: \(crossings) " + label)
                let settled = bodyUniforms(sim)
                try require(minimum < -0.08 && settled[8..<56].allSatisfy { abs($0) < 0.004 },
                            "missing overshoot or residual spine motion " + label)
                try require(tray.draggingItemID == nil && tray.count == (attempt == 2 ? 0 : 1), "drag outcome " + label)
                if let item = tray.items.first {
                    try require(simd_distance(item.position,sim.bellyAnchor(index: 0, count: 1)) < 0.008 &&
                                item.pullStretch < 0.001, "tile failed to return " + label)
                } else { try require(renderer.bellyUniforms.isEmpty, "empty tiles " + label) }
            }
            for i in 0..<8 {
                let angle = Double(i) * .pi / 4
                let axis = SIMD2(cos(angle), sin(angle))
                try require(tray.add(file:file), "direction sweep fixture")
                step()
                let start = tray.items[0].position
                try require(tray.beginPull(start, sim:sim) && tray.pull(to:start+axis*(2.149*sim.r)) == nil, "direction sweep grip")
                for frame in 1...60 {
                    step()
                    try require(bodyUniforms(sim).allSatisfy(\.isFinite), "nonfinite directional hold")
                    if frame == 12 || frame == 60 {
                        try checkPullFrame(sim,size:size,renderer:renderer,reference:reference, jelly:true)
                    }
                }
                let drag = tray.pull(to: start + axis * (2.151 * sim.r))
                try require(drag != nil, "direction sweep release")
                for frame in 1...30 {
                    step()
                    if [1, 6, 14, 22].contains(frame) {
                        try checkPullFrame(sim,size:size,renderer:renderer,reference:reference, jelly:true)
                    }
                }
                tray.finishDrag(success: true)
                tray.clear()
                for _ in 0..<240 { step() }
            }
            scenes += 1
        }
    }
    try require(hdrFinite && hdrFrames == scenes * (1 + 8 * 6), "missing or nonfinite HDR frame")
    print("OK \(hdrFrames) Retina F3 masks and HDR readbacks across hold and recoil")
    print("OK physics: \(scenes) size/position combinations × early release, cancelled drop, successful drop")
}

func exerciseExpressionAndHover() throws {
    let untouched = scene(.untenMitte, drive:.speaking)
    let gentle = scene(.untenMitte, drive:.speaking), normal = scene(.untenMitte, drive:.speaking)
    let face = gentle.toClient(gentle.symbolAnchor.x,gentle.symbolAnchor.y)
    for i in 0..<5 {
        let mouse = (x: face.x + Double(i)*2, y: face.y)
        gentle.applyInput(level:0,syllable:0,pitchTilt:0,mouse:mouse,mouseDown:false,calmHover:true,nowMs:Double(i)*17)
        normal.applyInput(level:0,syllable:0,pitchTilt:0,mouse:mouse,mouseDown:false,nowMs:Double(i)*17)
        for sim in [untouched,gentle,normal] { sim.advanceClock(by:1/60); _ = sim.physics(1/60) }
    }
    let body = 8..<((2 + BubbleSim.spineCount + BubbleSim.rippleSlots)*4)
    try require(gentle.pointerOverBody && bodyUniforms(gentle)[body] == bodyUniforms(untouched)[body] &&
                bodyUniforms(normal)[body] != bodyUniforms(untouched)[body], "calm hover displaced body, or empty hover lost its kick")
    for reaction in [BubbleSim.Reaction.aha, .confused] {
        let sim = scene(.untenMitte, drive:.speaking)
        func step() { sim.advanceClock(by:1/60); _ = sim.physics(1/60) }
        sim.setDrive(.thinking)
        step()
        sim.startReaction(reaction)
        sim.setDrive(.holding)
        while sim.reaction != nil {
            try require(sim.standby == 0, "standby obscures \(reaction)")
            step()
        }
        try require(sim.standby > 0 && sim.standby < 1, "standby fade-in")
        for _ in 0..<40 { step() }
        try require(sim.standby == 1, "standby did not settle")
        sim.setDrive(.speaking)
        step()
        try require(sim.standby > 0 && sim.standby < 0.7, "slow return to dictation")
        for _ in 0..<15 { step() }
        try require(bodyUniforms(sim)[BubbleSim.edgeAOOffset+3] == 0, "standby leaked into dictation")
    }
    print("OK calm hover: unchanged spine and ripples through entry and motion; empty hover responds. Aha/confused finish before standby, dictation restores zero uniform.")

    let diving = scene(.untenMitte, drive: .holding)
    diving.setDrive(.none)
    func tick() { diving.advanceClock(by: 1/60); _ = diving.physics(1/60) }
    for _ in 0..<6 { tick() }
    try require(diving.showAmount > 0 && diving.showAmount < 0.9 && diving.standby == 1, "expected visible standby dive")
    diving.setDrive(.speaking)
    tick()
    let first = diving.standby
    try require(first > 0 && first < 0.7, "dictation did not start fading standby on the first frame")
    for _ in 0..<13 { tick() }
    try require(diving.standby == 0 && diving.showAmount > 0, "standby lingered after dictation interrupted the dive")
    print(String(format: "OK standby dive: speaking at 100 ms, first frame %.3f, zero by 233.4 ms after restart", first))
}

func exercisePhase(_ renderer: BubbleRenderer, file: URL) throws {
    let sim = scene(.rechtsMitte)
    try require(sim.think == 0 && sim.debugSummary["talk"] as? Double == 0, "holding with synthetic loud input")
    let panel = OverlayController(renderer: renderer, colorId: 0)
    let tray = BellyTray(restricted: false, tempRoot: field)
    panel.belly = tray
    panel.scriptedPointer = { .init(x: -500, y: -500, down: false) }
    var recording = false, transcribing = false
    func apply() {
        switch LabPhase.resolve(recording: recording, transcribing: transcribing, holding: tray.count > 0 || panel.bellyDragWake) {
        case .hidden: panel.setDrive(.none)
        case .holding: panel.setDrive(.holding)
        case .recording: panel.setDrive(.speaking)
        case .transcribing: panel.setDrive(.thinking)
        }
    }
    tray.changed = apply
    panel.onBellyWakeChanged = apply
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    defer { tray.changed = nil; panel.onBellyWakeChanged = nil; panel.forceHide(); tray.cleanup() }
    let screen = NSScreen.main!
    let rect = BellyEdgeWake.hitRect(for: panel.position, screenFrame: screen.frame, notch: nil)
    let point = CGPoint(x: rect.midX, y: rect.midY)
    let outside = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
    func writeFileDrag(_ url: URL) throws {
        board.clearContents()
        try require(board.writeObjects([url as NSURL]), "write isolated drag board")
    }
    func finishDive(_ scenario: String, fullyShown: Bool = false, recoil: Bool = false) throws {
        try require(panel.presence == .diving, "\(scenario): no animated departure")
        let initial = panel.sim.showAmount, start = CACurrentMediaTime()
        let initialSpine = bodyUniforms(panel.sim)[8..<56]
        var movingRecoil = false
        var samples = 0, previous = initial
        while panel.presence != .hidden && CACurrentMediaTime() - start < 0.65 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.004))
            let current = panel.sim.showAmount
            if fullyShown && current > 0 {
                try require(panel.sim.standby == 1, "\(scenario): standby faded before hiding at showAmount=\(current)")
            }
            if current > 0 && current < previous {
                samples += 1
                if recoil {
                    let spine = bodyUniforms(panel.sim)[8..<56]
                    if spine != initialSpine && spine.contains(where: { abs($0) > 0.004 }) { movingRecoil = true }
                }
            }
            previous = current
        }
        let duration = CACurrentMediaTime() - start
        try require(panel.presence == .hidden && panel.sim.showAmount == 0 && panel.sim.standby == 0 &&
                    panel.diagnostics["viewPaused"] as? Bool == true && panel.diagnostics["windowVisible"] as? Bool == false &&
                    panel.diagnostics["renderTargetsAllocated"] as? Bool == false && panel.stats.drawCallbacksWhileHidden == 0,
                    "\(scenario): failed to reach zero idle")
        try require(!recoil || movingRecoil, "last-file recoil lost while diving")
        if fullyShown {
            try require(initial > 0.9 && samples >= 4 && duration >= 0.24 && duration < 0.42,
                        "\(scenario): \(initial), \(samples) descending frames, \(duration) s")
            print(String(format: "Dive %@: %.1f ms to zero idle, %d descending frames", scenario, duration*1000, samples))
        }
    }
    func checkTextSelection(_ scenario: String) throws {
        try require(panel.presence == .hidden && !panel.bellyDragWake, "\(scenario): expected hidden before selection")
        let change = board.changeCount
        panel.externalDragEvent(at: point, released: false)
        try require(board.changeCount == change && panel.presence == .hidden && !panel.bellyDragWake,
                    "\(scenario): stale file drag woke edge")
        panel.externalDragEvent(at: point, released: true)
    }

    try writeFileDrag(file)
    panel.dragPasteboard = board
    try checkTextSelection("A startup")
    board.clearContents()
    board.setString("plain", forType: .string)
    panel.externalDragEvent(at: point, released: false)
    try require(panel.presence == .hidden, "text wakes edge")
    panel.externalDragEvent(at: point, released: true)
    try writeFileDrag(file)
    panel.externalDragEvent(at: point, released: false)
    try require(panel.bellyDragWake && panel.sim.drive == .holding, "edge wake")
    RunLoop.main.run(until: Date().addingTimeInterval(0.70))
    try require(panel.diagnostics["windowIgnoresMouse"] as? Bool == false, "edge wake lost drag destination")
    panel.externalDragEvent(at: outside, released: false)
    RunLoop.main.run(until: Date().addingTimeInterval(0.09))
    try require(panel.presence == .diving && !panel.bellyDragWake, "exit wake")
    panel.externalDragEvent(at: point, released: false)
    try require(panel.presence == .visible && panel.bellyDragWake, "same drag during dive")
    panel.externalDragEvent(at: outside, released: false)
    panel.externalDragEvent(at: outside, released: false)
    try finishDive("edge exit")
    panel.externalDragEvent(at: point, released: false)
    try require(panel.presence == .visible && panel.bellyDragWake, "re-enter during same drag")
    panel.externalDragEvent(at: point, released: true)
    try finishDive("release")
    try checkTextSelection("release after re-entry")

    try writeFileDrag(file)
    panel.externalDragEvent(at: point, released: false)
    RunLoop.main.run(until: Date().addingTimeInterval(0.30))
    panel.externalDragEvent(at: outside, released: false)
    panel.externalDragEvent(at: outside, released: true)
    panel.externalDragEvent(at: point, released: false)
    try require(!panel.bellyDragWake && panel.presence == .diving, "released drag revived during dive")
    try finishDive("release during dive")
    try checkTextSelection("release during dive")

    try require(tray.add(file: file), "B add outgoing file")
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    tray.update(sim: panel.sim, renderer: renderer, dt: 1/60)
    let start = tray.items[0].position
    try require(tray.beginPull(start, sim: panel.sim), "B grab outgoing item: show \(panel.sim.showAmount), tile \(start), anchor \(panel.sim.bellyAnchor(index:0,count:1)), client \(panel.sim.toClient(start.x,start.y)), drive \(panel.sim.drive)")
    let direction = pullDirection(panel.position)
    try require(tray.pull(to: start + direction * (2.14 * panel.sim.r)) == nil, "B hold")
    let holdFrames = renderer.stats.renderedFrames, holdStart = nodeAlong(bodyUniforms(panel.sim), 1, direction)
    let holdDeadline = Date().addingTimeInterval(0.30)
    while Date() < holdDeadline { _ = RunLoop.main.run(mode: .eventTracking, before: holdDeadline) }
    let heldFrames = renderer.stats.renderedFrames - holdFrames
    try require(heldFrames >= 3 && nodeAlong(bodyUniforms(panel.sim), 1, direction) > holdStart + 0.4*panel.sim.r,
                "body pull froze in tracking mode")
    print("OK tracking: \(heldFrames) Metal frames in eventTracking during 300 ms belly pull")
    guard let outgoing = tray.pull(to: start + direction * (2.151 * panel.sim.r)) else {
        throw Failure(description: "B begin outgoing drag")
    }
    let before = renderer.stats.renderedFrames, steps = panel.stats.physicsSteps
    let released = bodyUniforms(panel.sim)
    let deadline = Date().addingTimeInterval(0.30)
    while Date() < deadline { _ = RunLoop.main.run(mode: .eventTracking, before: deadline) }
    let trackingFrames = renderer.stats.renderedFrames - before
    try require(trackingFrames >= 3 && panel.stats.physicsSteps - steps >= 3 &&
                nodeAlong(bodyUniforms(panel.sim), 1, direction) < nodeAlong(released, 1, direction) - 0.15 &&
                tray.draggingItemID != nil, "tracking mode froze the outgoing recoil: \(trackingFrames) frames")
    print("OK tracking: \(trackingFrames) Metal frames in eventTracking within 300 ms while outgoing drag pending")
    try writeFileDrag(outgoing.url)
    panel.externalDragEvent(at: outside, released: false)
    panel.finishBellyDrag(success: true)  // AppKit may consume the mouse-up.
    try require(tray.count == 0 && tray.draggingItemID == nil, "B outgoing session completed")
    try finishDive("last outgoing file", fullyShown: true, recoil: true)
    try checkTextSelection("B own drag")
    try require(bodyUniforms(panel.sim)[8..<56].allSatisfy { $0 == 0 }, "recoil froze in hidden spine")
    let stopped = renderer.stats.renderedFrames
    let idleDeadline = Date().addingTimeInterval(0.15)
    while Date() < idleDeadline { _ = RunLoop.main.run(mode: .eventTracking, before: idleDeadline) }
    try require(renderer.stats.renderedFrames == stopped && panel.diagnostics["viewPaused"] as? Bool == true,
                "hidden tracking loop still renders")

    func checkVisibleDrag(_ ending: String, finish: () throws -> Void) throws {
        try require(tray.add(file: file) && panel.presence == .visible, "C visible belly")
        try writeFileDrag(file)
        panel.externalDragEvent(at: outside, released: false)
        try finish()
        tray.clear()
        try finishDive(ending)
        try checkTextSelection("C \(ending)")
    }
    try checkVisibleDrag("mouse-up") { panel.externalDragEvent(at: outside, released: true) }
    try checkVisibleDrag("local drop") {
        try require(panel.receiveBelly(board), "C local drop")
    }
    try checkVisibleDrag("clear alone") {}
    print("OK B1: A startup, B outgoing without mouse-up, C mouse-up/local drop/clear alone, same-drag re-entry and release")

    try writeFileDrag(file)
    panel.externalDragEvent(at: point, released: false)
    for _ in 0..<120 { panel.sim.advanceClock(by: 1/60); _ = panel.sim.physics(1/60) }
    let head = panel.sim.toClient(panel.sim.symbolAnchor.x, panel.sim.symbolAnchor.y)
    let center = NSPoint(x: head.x, y: head.y)
    let beforeEntry = bodyUniforms(panel.sim)
    try require(panel.dropOperation(types: [.fileURL], mask: .copy, at: center) == .copy, "body accepts file")
    try require(beforeEntry == bodyUniforms(panel.sim), "destination pushed on arrival")
    panel.externalDragEvent(at: point, released: true)
    try require(panel.bellyDragWake && panel.presence == .visible, "source mouse-up before AppKit destination")
    try require(panel.receiveBelly(board) && panel.sim.drive == .holding, "file drop")
    RunLoop.main.run(until: Date().addingTimeInterval(0.30))
    try require(renderer.bellyFrames > 0 && panel.stats.physicsSteps > 0, "live holding renderer")
    recording = true; apply()
    try require(panel.sim.drive == .speaking && tray.count == 1, "dictation over holding")
    recording = false; transcribing = true; apply()
    try require(panel.sim.drive == .thinking, "transcription")
    panel.playReaction(.aha)
    transcribing = false; apply()
    try require(panel.sim.reaction == .aha && panel.sim.drive == .holding, "keep completion")
    for _ in 0..<180 { panel.sim.advanceClock(by: 1/60); _ = panel.sim.physics(1/60) }
    try require(panel.sim.reaction == nil && panel.presence == .visible, "reaction expiry")
    panel.forceHide()
    try require(panel.presence == .hidden && tray.count == 1, "sleep")
    apply()
    try require(panel.sim.drive == .holding, "wake with files")
    RunLoop.main.run(until: Date().addingTimeInterval(0.80))
    tray.clear()
    try finishDive("clear", fullyShown: true)
    let frames = renderer.bellyFrames
    RunLoop.main.run(until: Date().addingTimeInterval(0.12))
    try require(panel.presence == .hidden && panel.diagnostics["viewPaused"] as? Bool == true &&
                panel.stats.drawCallbacksWhileHidden == 0 && frames == renderer.bellyFrames, "zero idle")
    // The controller polls the button for ordinary and Option grips, including over a stored tile.
    try require(tray.add(file: file), "Option fixture")
    RunLoop.main.run(until: Date().addingTimeInterval(0.45))
    let tile = tray.items[0].position, pointer = panel.sim.toClient(tile.x, tile.y)
    try require(tray.hit(tile) == tray.items[0].id, "Option over file")
    var input = OverlayController.ScriptedPointer(x: pointer.x, y: pointer.y, down: true, optionDown: true)
    panel.scriptedPointer = { input }
    RunLoop.main.run(until: Date().addingTimeInterval(0.10))
    try require(panel.sim.pointerDown && tray.pulledID == nil, "Option grip over file")
    input.x -= 160
    RunLoop.main.run(until: Date().addingTimeInterval(0.12))
    try require(panel.sim.moving && tray.draggingItemID == nil && tray.count == 1, "Option move over file")
    panel.forceHide()
    tray.clear()
    print("OK Option move starting over stored file")

    // Exercise each source of calmHover through draw(in:), including an external drag over an empty dictating figure.
    recording = true; apply()
    func hover(_ reason: String, calm: Bool) throws {
        panel.scriptedPointer = { .init(x:-500, y:-500, down:false) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        for _ in 0..<180 { panel.sim.advanceClock(by:1/60); _ = panel.sim.physics(1/60) }
        let c = panel.sim.toClient(panel.sim.symbolAnchor.x,panel.sim.symbolAnchor.y)
        panel.scriptedPointer = { .init(x:c.x, y:c.y, down:false) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        let u = bodyUniforms(panel.sim), ripples = (2+BubbleSim.spineCount)*4
        let hasRipple = (0..<BubbleSim.rippleSlots).contains { u[ripples+$0*4+3] > 0 }
        try require(panel.sim.pointerOverBody && hasRipple == !calm, "panel hover: " + reason)
    }
    try hover("empty",calm:false)
    try writeFileDrag(file)
    panel.externalDragEvent(at:point,released:false)
    try hover("incoming file",calm:true)
    panel.externalDragEvent(at:point,released:true)
    try require(tray.add(file:file), "hover fixture")
    try hover("stored file",calm:true)
    print("OK panel hover: empty body reacts, external drag and stored file stay calm")

    print("OK lifecycle: isolated drag board, wake/exit/release, holding, dictation, reaction, sleep/wake, hidden. Hidden draws 0.")
}

// AppKit destination callbacks use window coordinates. Only the sender and its pasteboard are isolated.
private final class FileDragInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?
    var draggingLocation = NSPoint.zero
    var draggingSourceOperationMask: NSDragOperation = .copy
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none
    init(board: NSPasteboard, window: NSWindow?) {
        draggingPasteboard = board
        draggingDestinationWindow = window
    }
    func resetSpringLoading() {}
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

func exerciseIncoming(_ renderer: BubbleRenderer, file: URL) throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let panel = OverlayController(renderer: renderer, colorId: 3)
    let tray = BellyTray(restricted: false, tempRoot: field)
    panel.belly = tray
    panel.dragPasteboard = board
    panel.notchProvider = { .simulated(in: $0.frame) }
    var input = OverlayController.ScriptedPointer(x: -500, y: -500, down: false)
    panel.scriptedPointer = { input }
    defer { panel.forceHide(); tray.cleanup() }
    func tick(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    /// Runloop, bis die Simulation mindestens `minSim` s weiter ist und `ok()` gilt (höchstens `maxSim` s Simulationszeit,
    /// Notbremse 5 s Wandzeit). Gemessen (Etappe 3b): mit Durchklick steigt die Neigung zum Rand erst nach ≈ 0,30 s
    /// Simulationszeit über 0,30 r und bleibt stationär bei ≈ 0,31 r. Ein Messpunkt nach fester Wandzeit (0,32 s) lag damit
    /// genau auf der Schwellenkante und hing vom Frame-Takt ab. Geprüft wird jetzt der eingeschwungene Zustand.
    func settle(minSim: Double, maxSim: Double = 1.2, until ok: () -> Bool) {
        let c0 = panel.sim.clockTime, end = Date().addingTimeInterval(5)
        tick(0.01)
        while panel.sim.clockTime - c0 < minSim && Date() < end { tick(0.01) }
        while !ok() && panel.sim.clockTime - c0 < maxSim && Date() < end { tick(0.01) }
    }
    for p in [OverlayPosition.untenMitte, .untenRechts, .obenMitte] {
        for filled in [false, true] {
            panel.position = p
            panel.setDrive(filled ? .holding : .speaking)
            if filled { try require(tray.add(file: file), "occupied destination") }
            tick(0.68)
            let sim = panel.sim
            guard let view = NSApp.windows.compactMap({ $0.contentView?.subviews.compactMap { $0 as? OverlayMetalView }.first })
                .first(where: { $0.controller === panel }) else { throw Failure(description: "live destination view") }
            let sender = FileDragInfo(board: board, window: view.window)
            func locate(_ client: (x: Double, y: Double)) {
                let y = view.isFlipped ? client.y : view.bounds.height - client.y
                sender.draggingLocation = view.convert(NSPoint(x: client.x, y: y), to: nil)
            }
            board.clearContents()
            try require(board.writeObjects([file as NSURL]), "incoming file fixture")
            let f = panel.contentFrame, approach = NSPoint(x: f.minX - 80, y: f.midY)
            panel.externalDragEvent(at: approach, released: false)
            tick(0.05)
            try require(sim.incomingDragPoint != nil && !panel.bellyDragWake, "visible approach zone")
            panel.externalDragEvent(at: NSPoint(x: f.minX - 240, y: f.midY), released: false)
            tick(0.06)
            try require(sim.incomingDragPoint == nil, "approach zone exit")

            let direction = pullDirection(p), rest = SIMD2(sim.head.x, sim.head.y)
            let target = rest + direction * sim.r * 1.9
            let margin = sim.toClient(target.x, target.y)
            func moveDrag(_ client: (x: Double, y: Double)) {
                input = .init(x: client.x, y: client.y, down: true)
                locate(client)
                panel.externalDragEvent(at: NSPoint(x: f.minX + client.x, y: f.maxY - client.y), released: false)
            }
            for clickThrough in [false, true] {
                panel.clickThrough = clickThrough
                moveDrag(margin)
                // Jede Teilbedingung einzeln benannt (ein Fehlschlag nennt genau die verletzte samt Messwert).
                func marginParts() -> [(String, Bool)] {
                    let leanR = simd_dot(SIMD2(sim.symbolAnchor.x, sim.symbolAnchor.y) - rest, direction) / sim.r
                    return [
                        ("Rand im Panel", view.bounds.contains(NSPoint(x: margin.x, y: margin.y))),
                        ("Rand nicht auf dem Körper", !sim.hitsBody(clientX: margin.x, clientY: margin.y)),
                        ("sichtbar (\(panel.presence.rawValue))", panel.presence == .visible),
                        ("kein Bauch-Wecker", !panel.bellyDragWake),
                        ("Panel durchlässig (windowIgnoresMouse \(panel.diagnostics["windowIgnoresMouse"] as? Bool as Any))",
                         panel.diagnostics["windowIgnoresMouse"] as? Bool == true),
                        ("Drag-Punkt gesetzt", sim.incomingDragPoint != nil),
                        ("kein Griff", !sim.pointerDown),
                        (String(format: "Neigung %.3f r > 0,30 r", leanR), leanR > 0.30)
                    ]
                }
                settle(minSim: 0.32) { marginParts().allSatisfy(\.1) }
                let violated = marginParts().filter { !$0.1 }.map(\.0)
                try require(violated.isEmpty,
                            "transparent margin, lean and grip: \(p) filled=\(filled) clickThrough=\(clickThrough) – verletzt: \(violated)")
                moveDrag(sim.toClient(sim.symbolAnchor.x, sim.symbolAnchor.y))
                tick(0.04)
                try require(panel.diagnostics["windowIgnoresMouse"] as? Bool == false &&
                            !sim.pointerDown && view.draggingEntered(sender) == .copy, "body did not acquire drag")
                moveDrag(margin)
                try require(view.draggingUpdated(sender).isEmpty, "margin retained copy operation")
                tick(0.05)
                try require(panel.diagnostics["windowIgnoresMouse"] as? Bool == true &&
                            !sim.pointerDown, "margin did not release drag before draggingExited")
                view.draggingExited(sender)
                view.draggingEnded(sender)
                input.down = false
                tick(0.32)
                board.clearContents()
                try require(board.writeObjects([file as NSURL]), "next file drag")
            }
            panel.clickThrough = false
            let head = sim.toClient(sim.symbolAnchor.x, sim.symbolAnchor.y)
            input = .init(x: head.x, y: head.y, down: true)
            locate(sim.toClient(target.x, target.y))
            try require(view.draggingEntered(sender).isEmpty, "plus in empty margin")
            settle(minSim: 0.32) {
                !sim.pointerDown && simd_dot(SIMD2(sim.symbolAnchor.x, sim.symbolAnchor.y) - rest, direction) > 0.30 * sim.r
                    && sim.incomingDragPoint.map { simd_distance($0, target) < 1e-6 } == true
            }
            let moved = SIMD2(sim.symbolAnchor.x, sim.symbolAnchor.y) - rest
            try require(!sim.pointerDown && simd_dot(moved, direction) > 0.30 * sim.r &&
                        sim.incomingDragPoint.map { simd_distance($0, target) < 1e-6 } == true,
                        "destination entry/lean \(p) filled=\(filled) displacement=\(moved)")
            if filled { try require(sim.standby == 1, "standby during drag") }
            let onBody = sim.toClient(sim.symbolAnchor.x, sim.symbolAnchor.y)
            locate(onBody)
            try require(view.draggingUpdated(sender) == .copy, "missing plus on leaned body")
            tick(0.055)
            try require(!sim.pointerDown, "gripped during draggingUpdated")
            sender.draggingSourceOperationMask = .move
            try require(view.draggingUpdated(sender).isEmpty, "accepted forbidden operation")
            tick(0.045)
            try require(sim.incomingDragPoint == nil && !sim.pointerDown, "invalid destination or late grip")
            sender.draggingSourceOperationMask = .copy
            _ = view.draggingUpdated(sender)
            view.draggingExited(sender)
            tick(0.045)
            try require(sim.incomingDragPoint == nil, "destination exit")
            if filled {
                _ = view.draggingEntered(sender)
                try require(view.performDragOperation(sender), "perform drop")
            }
            view.draggingEnded(sender)
            tick(0.06)
            try require(sim.incomingDragPoint == nil && !sim.pointerDown, "destination completion")
            input = .init(x: -500, y: -500, down: false)
            tray.clear()
            panel.forceHide()
        }
    }
    panel.setDrive(.speaking)
    tick(0.7)
    input.down = true
    tick(0.065)
    let head = panel.sim.toClient(panel.sim.symbolAnchor.x, panel.sim.symbolAnchor.y)
    input.x = head.x; input.y = head.y
    tick(0.12)
    try require(!panel.sim.pointerDown, "outside down acquired a grip")
    input.down = false; tick(0.065)
    input.down = true; tick(0.065)
    try require(panel.sim.pointerDown, "direct down lost a grip")
    print("OK destination: 6 live panel cases, 12 margin/body/margin routing cases, exact AppKit coordinates, move mask, zone exit, drop/end; outside and direct presses")
}

func exerciseGeometry() throws {
    let screen = CGRect(x: -1880, y: 116, width: 1800, height: 1100)
    let notch = NotchGeometry.simulated(in: screen)
    for p in OverlayPosition.allCases {
        let rect = BellyEdgeWake.hitRect(for: p, screenFrame: screen, notch: notch)
        let anchor = OverlayController.anchorPoint(of: p, in: screen, notch: notch)
        try require(screen.contains(rect) && rect.insetBy(dx: -1, dy: -1).contains(anchor), "wake geometry \(p)")
        if p == .obenMitte {
            try require(rect.maxY == notch.bottomY && rect.minX >= notch.minX && rect.maxX <= notch.maxX, "notch exclusion")
        }
        for size in FigureSize.allCases {
            let sim = scene(p, size: size), panel = p.panelSize(for: size)
            let f = SIMD2(sim.symbolAnchor.x + sim.faceOff.x*sim.r, sim.symbolAnchor.y + sim.faceOff.y*sim.r)
            for count in 1...8 {
                for i in 0..<count {
                    let a = sim.bellyAnchor(index: i, count: count), c = sim.toClient(a.x, a.y)
                    try require(c.x >= 0 && c.y >= 0 && c.x < panel.width && c.y < panel.height &&
                                sim.hitsBody(clientX: c.x, clientY: c.y) &&
                                simd_distance(a,f) > 0.38*sim.r + BellyPhysics.halfSize(count), "anchor \(p) \(size) \(count):\(i) \(c)")
                }
            }
        }
    }
    try require(BellyEdgeWake.types.allSatisfy { BellyEdgeWake.accepts([$0]) } && !BellyEdgeWake.accepts([.string]), "drag types")
    print("OK 8 edge zones, notch clearance, 864 anchors (8 positions × 3 sizes × 36 slots)")
}

func exerciseMenus(_ files: [URL]) throws {
    let tray = BellyTray(restricted: false, tempRoot: field)
    for file in files.prefix(2) { try require(tray.add(file: file), "menu fixture") }
    let actions = MenuActions()
    for language in [AppLanguage.de, .en] {
        L10n.select(language)
        let clear = language == .de ? "Bauch leeren" : "Empty belly"
        let prefix = language == .de ? "Bauch-Ablage" : "Belly tray"
        var state = AppMenus.StatusState()
        for count in 0...2 {
            state.bellyCount = count
            state.statusText = count == 0 ? L10n.t("Bereit") : AppMenus.bellyStatus(count)
            let menu = AppMenus.statusMenu(state, actions: actions)
            let context = AppMenus.figureContextMenu(entries: [], restricted: false, actions: actions, belly: Array(tray.items.prefix(count)))
            try require((menu.item(withTitle: clear) != nil) == (count > 0) && (context.item(withTitle: clear) != nil) == (count > 0), "clear menu \(language)")
            if count > 0 {
                let noun = language == .de ? (count == 1 ? "Datei" : "Dateien") : (count == 1 ? "file" : "files")
                try require(menu.item(withTitle: "\(prefix): \(count) \(noun)") != nil &&
                            context.item(withTitle: "\(prefix) (\(count))") != nil &&
                            context.item(withTitle: tray.items[0].name)?.representedObject as? UUID == tray.items[0].id, "localized status/reveal")
            }
        }
    }
    print("OK DE/EN menus with 0/1/2 files")
}

func drawLabel(_ text: String, x: Int, y: Int, size: CGFloat, bold: Bool = false) {
    let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    (text as NSString).draw(at: CGPoint(x:x,y:y), withAttributes: [.font:font, .foregroundColor:NSColor.white])
}

func inkBounds(_ image: CGImage) -> CGRect {
    let data = image.dataProvider!.data!, bytes = CFDataGetBytePtr(data)!
    var x0 = image.width, x1 = -1, y0 = image.height, y1 = -1
    for y in 0..<image.height {
        for x in 0..<image.width where bytes[y * image.bytesPerRow + 4*x + 3] != 0 {
            x0 = min(x0,x); x1 = max(x1,x); y0 = min(y0,y); y1 = max(y1,y)
        }
    }
    return x1 < x0 ? .null : CGRect(x:x0, y:y0, width:x1-x0+1, height:y1-y0+1)
}

let evidence = work.deletingLastPathComponent().appendingPathComponent("belege", isDirectory: true)

// Locate the separate mouth below the eyes in opaque, dark face ink. An × has two arms on
// both its upper and lower scanlines and one connected stroke through its centre.
func checkMouth(_ image: CGImage, sim: BubbleSim, expectsCross: Bool) throws {
    let face = sim.toClient(sim.symbolAnchor.x + sim.faceOff.x*sim.r,sim.symbolAnchor.y + sim.faceOff.y*sim.r)
    let r = sim.r * Double(image.height) / (2*sim.halfHeight)
    let data = image.dataProvider!.data!, pixels = CFDataGetBytePtr(data)!
    var rows = [[Int]](), groups = [[[Int]]]()
    for y in Int(2*face.y-0.32*r)...Int(2*face.y+0.34*r) {
        var ink = [Int]()
        for x in Int(2*face.x-0.36*r)...Int(2*face.x+0.36*r) {
            guard x >= 0, y >= 0, x < image.width, y < image.height else { continue }
            let k = y*image.bytesPerRow + x*4
            if pixels[k+3] == 255 && max(pixels[k],pixels[k+1],pixels[k+2]) < 55 { ink.append(x) }
        }
        if !ink.isEmpty { rows.append(ink) }
        else if !rows.isEmpty { groups.append(rows); rows = [] }
    }
    if !rows.isEmpty { groups.append(rows) }
    guard groups.count == 2, let mouth = groups.last, mouth.count >= 4 else {
        throw Failure(description:"eyes/mouth separation at \(sim.position), groups \(groups.map(\.count))")
    }
    func strokes(_ f: Double) -> Int {
        let xs = mouth[Int((Double(mouth.count-1)*f).rounded())]
        return 1 + zip(xs,xs.dropFirst()).filter { $1 > $0+1 }.count
    }
    let cross = strokes(0.14) == 2 && strokes(0.5) == 1 && strokes(0.86) == 2
    try require(cross == expectsCross, "mouth ink mismatch at \(sim.position), \(sim.drive), rows \(mouth.count)")
}

func renderStandby(_ renderer: BubbleRenderer, file: URL) throws {
    let board = bitmap(2030, 2248)
    board.setFillColor(CGColor(srgbRed: 0.10, green: 0.12, blue: 0.15, alpha: 1))
    board.fill(CGRect(x:0, y:0, width:2030, height:2248))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: board, flipped: false)
    defer { NSGraphicsContext.restoreGraphicsState(); renderer.setBellyTiles([]) }
    drawLabel("Diktat und Standby", x:36, y:2168, size:48, bold:true)
    drawLabel("Lava  ·  Eine Datei im Bauch  ·  Gleicher Maßstab in allen Ganzfiguren", x:38, y:2126, size:26)
    for (i, title) in ["Klein", "Mittel", "Groß"].enumerated() {
        drawLabel(title, x:38+i*660, y:2058, size:32, bold:true)
        for (j, title) in ["Diktat an", "Standby"].enumerated() { drawLabel(title, x:38+i*660+j*320, y:2018, size:25) }
    }
    renderer.backdrop = RenderBackdrop.fromImage(motif(), queue: renderer.queue)
    try require(renderer.backdrop != nil && renderer.supportsJelly, "F3 preview background")
    for (pi, p) in [OverlayPosition.untenMitte, .untenRechts].enumerated() {
        for (mi, jelly) in [true, false].enumerated() {
            let row = 2*pi + mi, y = 1602-row*410
            let style = jelly ? "Götterspeise F3 · 0,85" : "Klassisches Gel"
            drawLabel("\(p.rawValue)   /   \(style)", x:38, y:y+367, size:22, bold:true)
            var optics = RenderOptics.standard
            optics.jellyEnabled = jelly
            for (si, size) in FigureSize.allCases.enumerated() {
                let panel = p.panelSize(for:size)
                for (di, drive) in [BubbleSim.Drive.speaking, .holding].enumerated() {
                    let sim = scene(p, size:size, drive:drive), tray = BellyTray(restricted:false)
                    try require(tray.add(file:file), "standby preview tile")
                    tray.update(sim:sim, renderer:renderer, dt:1/60)
                    let expected: Float = drive == .holding ? 1 : 0
                    try require(bodyUniforms(sim)[BubbleSim.edgeAOOffset+3] == expected, "standby uniform")
                    guard let image = renderer.renderOffscreen(sim:sim, colorId:3, width:Int((panel.width*2).rounded()),
                                                               height:Int((panel.height*2).rounded()), optics:optics),
                          let cut = image.cropping(to:inkBounds(image)) else { throw Failure(description:"standby frame") }
                    try checkMouth(image,sim:sim,expectsCross:drive == .holding)
                    let w = CGFloat(cut.width)*0.48, h = CGFloat(cut.height)*0.48
                    try require(w < 308 && h < 358, "standby board crop \(w) × \(h)")
                    let cx = 40 + si*660 + di*320
                    board.draw(cut, in:CGRect(x:CGFloat(cx)+(302-w)/2, y:CGFloat(y)+(354-h)/2, width:w, height:h))
                    if pi == 0 && size == .medium {
                        let face = sim.toClient(sim.symbolAnchor.x + sim.faceOff.x*sim.r,sim.symbolAnchor.y + sim.faceOff.y*sim.r)
                        let rect = CGRect(x:floor(face.x*2)-70, y:floor(face.y*2)-59, width:140, height:118)
                        guard let zoom = image.cropping(to:rect) else { throw Failure(description:"face detail") }
                        let zx = 40 + (mi*2+di)*488
                        drawLabel("\(jelly ? "F3" : "Gel")  ·  \(di == 0 ? "Diktat an" : "Standby")", x:zx, y:247, size:24)
                        board.interpolationQuality = .none
                        board.draw(zoom, in:CGRect(x:zx,y:9,width:280,height:236))
                        board.interpolationQuality = .high
                    }
                }
            }
        }
    }
    renderer.setBellyTiles([])
    for p in OverlayPosition.allCases where p != .untenMitte && p != .untenRechts {
        for size in FigureSize.allCases {
            let sim = scene(p,size:size), panel = p.panelSize(for:size)
            guard let image = renderer.renderOffscreen(sim:sim,colorId:3,width:Int((panel.width*2).rounded()),
                                                       height:Int((panel.height*2).rounded()),optics:.standard) else {
                throw Failure(description:"standby orientation")
            }
            try checkMouth(image,sim:sim,expectsCross:true)
        }
    }
    drawLabel("Gesicht im Detail   /   unten-mitte · Mittel", x:38, y:302, size:28, bold:true)
    let output = evidence.appendingPathComponent("standby-vergleich.png")
    try png(board.makeImage()!).write(to:output, options:.atomic)
    print("OK standby: 24 Retina frames, 4 face details. Sheet \(output.path)")
}

func renderComparison(_ renderer: BubbleRenderer, reference: BubbleRenderer, clean: BubbleRenderer, files: [URL]) throws {
    let board = bitmap(2180, 2886)
    board.setFillColor(CGColor(srgbRed: 0.10, green: 0.12, blue: 0.15, alpha: 1))
    board.fill(CGRect(x:0,y:0,width:2180,height:2886))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: board, flipped: false)
    defer { NSGraphicsContext.restoreGraphicsState() }
    drawLabel("Bauch-Ablage", x:32,y:2800,size:52,bold:true)
    drawLabel("Retina · gleicher Maßstab und Bildausschnitt je Reihe · rechts bei 0,979 Kopfradien Zug", x:34,y:2760,size:27)
    for (i,label) in ["Leer","1 Bild","3 gemischte Dateien","5 Dateien","Rauszieh-Dehnung"].enumerated() {
        drawLabel(label,x:32+i*428,y:2701,size:28,bold:true)
    }
    let background = RenderBackdrop.fromImage(motif(), queue: renderer.queue)!
    renderer.backdrop = background
    reference.backdrop = background
    clean.backdrop = background
    var hdrInvalid = 0, exterior = 0, faceCores = 0, matched = 0
    renderer.debugHDRReadback = { pixels, _, _ in hdrInvalid += pixels.reduce(0) { $0 + ($1.isFinite ? 0 : 1) } }
    defer { renderer.debugHDRReadback = nil; renderer.setBellyTiles([]) }
    for (pi,p) in [OverlayPosition.untenMitte,.untenRechts,.rechtsMitte,.obenMitte].enumerated() {
        let panel = p.panelSize
        let width = Int(panel.width)*2, height = Int(panel.height)*2
        for material in 0..<2 {
            var sim = scene(p, drive:.speaking)
            var optics = RenderOptics.standard
            optics.jellyEnabled = material == 1
            renderer.setBellyTiles([])
            func render(_ r: BubbleRenderer) throws -> CGImage {
                guard let frame = r.renderOffscreen(sim: sim, colorId: 0, width: width, height: height, optics: optics) else { throw Failure(description:"offscreen") }
                return frame
            }
            let empty = try render(renderer), ref = try render(reference)
            let bytes = [UInt8](empty.dataProvider!.data! as Data)
            try require(Data(bytes) == ref.dataProvider!.data! as Data, "empty vs 67941cd \(p) \(material)")
            matched += bytes.count
            func faceCoresInPose(_ pixels: [UInt8]) throws -> [Int] {
                let f = sim.toClient(sim.symbolAnchor.x+sim.faceOff.x*sim.r,sim.symbolAnchor.y+sim.faceOff.y*sim.r)
                var cores = [Int]()
                for y in Int(f.y*2)-70...Int(f.y*2)+70 {
                    for x in Int(f.x*2)-70...Int(f.x*2)+70 where x>=0 && y>=0 && x<width && y<height {
                        let k = (y*width+x)*4
                        if pixels[k+3]==255 && max(pixels[k],pixels[k+1],pixels[k+2]) < 45 { cores.append(k) }
                    }
                }
                try require(cores.count > 20,"face ink reference \(p) \(material)")
                return cores
            }
            let row = pi*2 + material, y = 2378 - row*333
            drawLabel("\(p.rawValue)\(p == .obenMitte ? " · MacBook-Notch" : "")   /   \(material == 1 ? "Götterspeise F3" : "Klassisches Gel")",x:34,y:y+279,size:22)
            let tray = BellyTray(restricted: false, tempRoot: field)
            var rowImages = [CGImage]()
            for (column,count) in [0,1,3,5,5].enumerated() {
                if column == 1 { sim = scene(p) }
                while tray.count < count { try require(tray.add(file: files[tray.count]), "scene file") }
                tray.update(sim: sim, renderer: renderer, dt: 1/60)
                for _ in 0..<90 { tray.update(sim:sim,renderer:renderer,dt:1/60) }
                if column == 4 {
                    let start = tray.items[0].position
                    try require(tray.beginPull(start, sim: sim),"pull cell")
                    let direction = pullDirection(p)
                    _ = tray.pull(to: start + direction * (0.979 * sim.r))
                    for _ in 0..<22 {
                        sim.advanceClock(by: 1/60)
                        _ = sim.physics(1/60)
                        tray.update(sim:sim,renderer:renderer,dt:1/60)
                    }
                    try require(nodeAlong(bodyUniforms(sim), 1, direction) > 0.4 * sim.r, "sheet body stretch")
                    try require(tray.items[0].pullStretch > 0.2,"sheet stretch")
                }
                let image = count == 0 ? empty : try render(renderer)
                if count > 0 {
                    let actual = [UInt8](image.dataProvider!.data! as Data)
                    // Compare the moving outline and face against precisely the same deformed pose.
                    let mask = [UInt8](try render(clean).dataProvider!.data! as Data)
                    let cores = try faceCoresInPose(mask)
                    var changed = 0
                    for k in stride(from:0,to:actual.count,by:4) {
                        if mask[k+3] == 0 && (actual[k] | actual[k+1] | actual[k+2] | actual[k+3]) != 0 { exterior += 1 }
                        if actual[k+3] == 255 && abs(Int(actual[k+1])-Int(mask[k+1])) > 12 { changed += 1 }
                    }
                    for k in cores { try require(max(actual[k],actual[k+1],actual[k+2]) < 58,"face ink \(p)") }
                    faceCores += cores.count
                    try require(changed > 90*count,"belly pixels \(p) \(material) \(count): \(changed)")
                    for item in tray.items {
                        let pt = sim.toClient(item.position.x,item.position.y)
                        var local = 0
                        for y in max(0,Int(pt.y*2)-22)..<min(height,Int(pt.y*2)+22) {
                            for x in max(0,Int(pt.x*2)-22)..<min(width,Int(pt.x*2)+22) {
                                let k = (y*width+x)*4
                                let difference = (0..<3).map { abs(Int(actual[k+$0])-Int(mask[k+$0])) }.max()!
                                if difference > 12 { local += 1 }
                            }
                        }
                        try require(local > 30,"missing tile \(item.name) \(p) \(material), changed \(local) at \(pt)")
                    }
                    print("pixels \(p.rawValue) \(material == 1 ? "F3" : "classic") \(count) \(column == 4 ? "pull" : "rest") = \(changed)")
                }
                rowImages.append(image)
            }
            let crop = rowImages.reduce(CGRect.null) { $0.union(inkBounds($1)) }
            let factor = min(410/crop.width, 268/crop.height)
            let cellWidth = crop.width * factor, cellHeight = crop.height * factor
            for (column,image) in rowImages.enumerated() {
                let cell = CGRect(x: CGFloat(32+column*428)+(424-cellWidth)/2, y: CGFloat(y)+(278-cellHeight)/2,
                                  width: cellWidth, height: cellHeight)
                board.interpolationQuality = .high
                board.draw(image.cropping(to:crop)!, in: cell)
            }
        }
    }
    try require(exterior == 0 && hdrInvalid == 0,"outside \(exterior), nonfinite \(hdrInvalid)")
    let output = evidence.appendingPathComponent("belly-vergleich.png")
    try png(board.makeImage()!).write(to: output, options:.atomic)
    print("OK 67941cd: \(matched) matching bytes, outside RGBA violations \(exterior), HDR NaN/Inf \(hdrInvalid), \(faceCores) dark face samples. Sheet \(output.path)")
}

func renderInteractionSheets(_ renderer: BubbleRenderer, files: [URL]) throws {
    let backdrop = RenderBackdrop.fromImage(motif(), queue: renderer.queue)
    try require(backdrop != nil && renderer.supportsJelly, "native F3 backdrop")
    renderer.backdrop = backdrop
    defer { renderer.setBellyTiles([]) }
    for pulling in [false, true] {
        let rows = pulling ? 6 : 4, columns = pulling ? 5 : 2, cellW = 520, cellH = 382
        let width = 52 + columns * cellW, height = 184 + rows * cellH
        let board = bitmap(width, height)
        board.setFillColor(CGColor(srgbRed: 0.075, green: 0.087, blue: 0.11, alpha: 1))
        board.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: board, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        drawLabel(pulling ? "Eine Datei herausziehen · Zielkreuz am Mauszeiger" : "Einer Datei entgegenkommen", x: 26, y: height-69, size: 42, bold: true)
        let headings = pulling ? ["0 % · Griff", "35 % · Zug", "70 % · zäher Widerstand", "95 % · kurz vor Plopp", "90 ms nach dem Plopp"] :
                                 ["Ruhepose", "Datei am Zielkreuz"]
        for (col, title) in headings.enumerated() { drawLabel(title, x: 28+col*cellW, y: height-128, size: 25) }
        for row in 0..<rows {
            let position: OverlayPosition = pulling ? (row >= 4 ? .obenMitte : .untenMitte) : [.untenMitte, .untenMitte, .untenRechts, .obenMitte][row]
            let size: FigureSize = pulling && (2...3).contains(row) ? .large : .medium
            let count = pulling && row % 2 == 1 ? 3 : 1
            var optics = RenderOptics.standard
            optics.jellyEnabled = pulling || row != 1
            let sim = scene(position, size: size)
            let panel = position.panelSize(for: size), direction = pullDirection(position)
            let tray = BellyTray(restricted: false, tempRoot: field)
            for file in files.prefix(count) { try require(tray.add(file: file), "sheet file") }
            func tick(_ frames: Int) {
                for _ in 0..<frames {
                    sim.advanceClock(by: 1/60)
                    _ = sim.physics(1/60)
                    tray.update(sim: sim, renderer: renderer, dt: 1/60)
                }
            }
            tick(1)
            let start = tray.items[0].position
            let target = SIMD2(sim.head.x, sim.head.y) + direction * (1.83 * sim.r)
            let targetClient = sim.toClient(target.x, target.y)
            let targetPixel = CGPoint(x: targetClient.x*2, y: targetClient.y*2)
            var frames = [CGImage]()
            var pointers = [CGPoint?]()
            if pulling { try require(tray.beginPull(start, sim: sim), "sheet grip") }
            for stage in 0..<columns {
                if pulling {
                    let fraction = [0.0, 0.35, 0.70, 0.95, 1.001][stage]
                    let mouse = start + direction * (fraction * BellyPhysics.pullOutThresholdInRadii * sim.r)
                    let drag = tray.pull(to: mouse)
                    try require((drag != nil) == (stage == 4), "sheet threshold")
                    let client = sim.toClient(mouse.x, mouse.y)
                    pointers.append(stage < 4 ? CGPoint(x: client.x*2, y: client.y*2) : nil)
                    tick([1, 9, 10, 10, 5][stage])
                    if stage == 4 {
                        let remainder = 0.090 - 5.0/60
                        sim.advanceClock(by: remainder)
                        _ = sim.physics(remainder)
                        tray.update(sim: sim, renderer: renderer, dt: remainder)
                    }
                } else if stage == 1 {
                    sim.incomingDragPoint = target
                    tick(23)
                }
                guard let image = renderer.renderOffscreen(sim: sim, colorId: 3, width: Int((panel.width*2).rounded()),
                                                          height: Int((panel.height*2).rounded()), optics: optics) else { throw Failure(description: "sheet Metal frame") }
                frames.append(image)
            }
            var crop = frames.reduce(CGRect.null) { $0.union(inkBounds($1)) }
            if !pulling { pointers = [nil, targetPixel] }
            for point in pointers.compactMap({ $0 }) {
                crop = crop.union(CGRect(x: point.x-12, y: point.y-12, width: 24, height: 24))
            }
            crop = crop.insetBy(dx: -12, dy: -10).integral.intersection(CGRect(x: 0, y: 0, width: frames[0].width, height: frames[0].height))
            let factor = min(1.0, CGFloat(cellW-32)/crop.width, CGFloat(cellH-71)/crop.height)
            let y = height - 151 - (row+1)*cellH
            let title = "\(position.rawValue)  ·  \(size.label)  ·  " + (optics.jellyEnabled ? "Lava / F3" : "Lava / Klassisch") +
                (pulling ? "  ·  \(count) " + (count == 1 ? "Datei" : "Dateien") : "") + (position == .obenMitte ? "  ·  MacBook-Notch" : "")
            drawLabel(title, x: 28, y: y+cellH-32, size: 22, bold: true)
            for (col, image) in frames.enumerated() {
                let dest = CGRect(x: CGFloat(26+col*cellW) + (CGFloat(cellW)-crop.width*factor)/2,
                                  y: CGFloat(y+12), width: crop.width*factor, height: crop.height*factor)
                board.draw(image.cropping(to: crop)!, in: dest)
                if position == .obenMitte {
                    let x = dest.minX + (CGFloat(image.width)/2 - 186 - crop.minX)*factor
                    board.setFillColor(CGColor(gray: 0.018, alpha: 1))
                    board.fill(CGRect(x: x, y: dest.maxY, width: 372*factor, height: 12))
                }
                if let point = pointers[col] {
                    let x = dest.minX+(point.x-crop.minX)*factor, y = dest.maxY-(point.y-crop.minY)*factor
                    board.setStrokeColor(CGColor(srgbRed: 0.45, green: 0.95, blue: 0.96, alpha: 1))
                    board.setLineWidth(2)
                    board.strokeEllipse(in: CGRect(x:x-7, y:y-7, width:14, height:14))
                    board.move(to: CGPoint(x:x-12,y:y)); board.addLine(to: CGPoint(x:x+12,y:y))
                    board.move(to: CGPoint(x:x,y:y-12)); board.addLine(to: CGPoint(x:x,y:y+12)); board.strokePath()
                }
            }
        }
        let name = pulling ? "rausziehen-widerstand.png" : "entgegenkommen-vergleich.png"
        try png(board.makeImage()!).write(to: evidence.appendingPathComponent(name), options: .atomic)
        print("OK \(name): \(columns * rows) Metal renders at 2x")
    }
}

func normalTrace() -> String {
    var hash = SHA256()
    for position in OverlayPosition.allCases {
        let sim = BubbleSim()
        sim.position = position
        let panel = position.panelSize
        sim.layout(width: panel.width, height: panel.height)
        sim.setDrive(.speaking)
        var pointer = (x: -500.0, y: -500.0)
        for frame in 0..<360 {
            if frame == 120 { pointer = sim.toClient(sim.symbolAnchor.x, sim.symbolAnchor.y) }
            if (125..<150).contains(frame) { pointer.x -= 1.25; pointer.y += 0.75 }
            sim.applyInput(level: 0, syllable: 0, pitchTilt: 0, mouse: pointer,
                           mouseDown: (120..<155).contains(frame), nowMs: Double(frame)*1000/60)
            sim.advanceClock(by: 1/60)
            _ = sim.physics(1/60)
            var uniforms = [Float](repeating: 0, count: BubbleSim.uniformVec4Count * 4)
            sim.fillUniforms(&uniforms, colorId: 3)
            uniforms.withUnsafeBytes { hash.update(bufferPointer: $0) }
        }
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

func run() throws {
    let trace = normalTrace()
    try require(trace == "8f5214b646eec8fa0e3214497c03a0905e9cb243671e066cd944eda05fe68385", "67941cd normal physics/grip trace: \(trace)")
    print("OK 67941cd normal physics/grip: 2880 complete uniform frames, SHA256 \(trace)")
    guard let device = MTLCreateSystemDefaultDevice() else { throw Failure(description:"Metal device") }
    let renderer = try BubbleRenderer(device: device, shaderSource: String(contentsOf: resources.appendingPathComponent("Shaders.metal")))
    let reference = try BubbleRenderer(device: device, shaderSource: String(contentsOfFile: CommandLine.arguments[2]))
    let files = ["Landschaft.png","Ordner","Notiz.txt","Motiv.png","Tabelle.csv","A.txt","B.txt","C.txt","D.txt"].map { field.appendingPathComponent($0) }
    let image = png(motif())
    for (i,url) in files.enumerated() {
        if i == 1 { try fm.createDirectory(at:url,withIntermediateDirectories:false) }
        else { try (url.pathExtension == "png" ? image : Data("D3 fixture".utf8)).write(to:url) }
    }
    try fm.createDirectory(at:evidence,withIntermediateDirectories:true)
    try renderInteractionSheets(renderer,files:files)
    try exerciseModel(renderer,files:files,image:image)
    try exerciseTremor()
    try exercisePull(renderer, reference:reference, file:files[0])
    try exerciseTargeting(renderer,reference:reference,files:files)
    try exerciseIncoming(renderer,file:files[0])
    try exerciseGeometry()
    try exerciseExpressionAndHover()
    try exercisePhase(renderer,file:files[0])
    try exerciseMenus(files)
    try renderStandby(renderer,file:files[0])
    let clean = try BubbleRenderer(device: device, shaderSource: String(contentsOf: resources.appendingPathComponent("Shaders.metal")))
    try renderComparison(renderer,reference:reference,clean:clean,files:files)
}
do { try run() } catch {
    try? fm.removeItem(at:field)
    print("FEHLER \(error)")
    exit(1)
}
