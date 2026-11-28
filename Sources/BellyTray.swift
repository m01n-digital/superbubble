import Cocoa
import ImageIO
import simd
import Metal

/// Mouse clicks follow the status button's existing menu tracking.
final class BellyStatusDropView: NSView {
    var receive: ((NSPasteboard) -> Bool)?
    var acceptsDrop: (() -> Bool)?
    override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { superview?.rightMouseDown(with: event) }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsDrop?() == true, BellyEdgeWake.accepts(sender.draggingPasteboard.types ?? []) else { return [] }
        return BellyEdgeWake.operation(for: sender.draggingSourceOperationMask)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !draggingEntered(sender).isEmpty }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !draggingEntered(sender).isEmpty && receive?(sender.draggingPasteboard) == true
    }
}

struct BellyItem {
    enum Source {
        case file(URL), ephemeralImage(URL)
        var url: URL {
            switch self { case .file(let url), .ephemeralImage(let url): return url }
        }
    }
    /// Resolved paths cover aliases. Device and inode also identify hard links and case variants.
    struct FileIdentity: Equatable {
        let device: dev_t, inode: ino_t
        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }
    let id = UUID()
    let source: Source
    let name: String
    let preview: CGImage
    var fileIdentity: FileIdentity?
    var position = SIMD2<Double>.zero
    var velocity = SIMD2<Double>.zero
    var angle = 0.0, vAngle = 0.0, scale = 1.0, pullStretch = 0.0
    var stretchAngle = 0.0
    var placed = false
    var lastAnchor = SIMD2<Double>.zero
}

extension BellyPhysics {
    static func halfSize(_ count: Int) -> Double {
        count == 1 ? 0.27 : (count <= 3 ? 0.18 : 0.145)
    }
}

/// Holds the parent and session directory descriptors for all subsequent writes and unlinks.
private final class BellyImageStore {
    let parent: Int32, directory: Int32
    let root: URL
    init?(under tempRoot: URL) {
        let p = open(tempRoot.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard p >= 0 else { return nil }
        let name = "superbubble-" + UUID().uuidString
        guard mkdirat(p, name, 0o700) == 0 else { close(p); return nil }
        let fd = openat(p, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { unlinkat(p, name, AT_REMOVEDIR); close(p); return nil }
        parent = p
        directory = fd
        root = tempRoot.appendingPathComponent(name, isDirectory: true)
    }

    func write(_ png: Data) -> URL? {
        let name = UUID().uuidString, staged = name + ".part", final = name + ".png"
        let fd = openat(directory, staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { unlinkat(directory, staged, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try file.write(contentsOf: png); try file.close() } catch { return nil }
        guard renameatx_np(directory, staged, directory, final, UInt32(RENAME_EXCL)) == 0 else { return nil }
        return root.appendingPathComponent(final)
    }

    func discard(_ url: URL) { unlinkat(directory, url.lastPathComponent, 0) }
    deinit {
        unlinkat(parent, root.lastPathComponent, AT_REMOVEDIR)
        close(directory)
        close(parent)
    }
}

final class BellyTray: OverlayBelly {
    static let maxItems = 8
    let restricted: Bool
    private let tempRoot: URL
    private var store: BellyImageStore?
    private(set) var items = [BellyItem]()
    private(set) var retiredTempURLs = Set<URL>()
    private var expiry = [URL: DispatchWorkItem]()
    private(set) var draggingItemID: UUID?
    private(set) var pulledID: UUID?
    private var pullOffset = SIMD2<Double>.zero
    private var displayedResistedOffset = SIMD2<Double>.zero
    private weak var layoutSim: BubbleSim?
    private weak var pullSim: BubbleSim?
    private var tensionFired = false
    var onTension: (() -> Void)?
    var onPop: (() -> Void)?
    private var pointerStart = SIMD2<Double>.zero
    private var itemStart = SIMD2<Double>.zero
    private var pullDistance = 0.0
    private var atlasDirty = true
    var count: Int { items.count }
    var changed: (() -> Void)?

    init(restricted: Bool, tempRoot: URL = FileManager.default.temporaryDirectory) {
        self.restricted = restricted
        self.tempRoot = tempRoot
    }

    private static func tile(image: CGImage, card: Bool) -> CGImage? {
        guard let context = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let ratio = 116.0 / Double(max(image.width, image.height))
        let size = CGSize(width: Double(image.width) * ratio, height: Double(image.height) * ratio)
        let rect = CGRect(x: (128-size.width)/2, y: (128-size.height)/2, width: size.width, height: size.height)
        if card {
            let card = CGPath(roundedRect: rect.insetBy(dx: -2, dy: -2), cornerWidth: 8, cornerHeight: 8, transform: nil)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -2), blur: 3)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.addPath(card)
            context.fillPath()
            context.restoreGState()
            context.addPath(CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil))
            context.clip()
        }
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        return context.makeImage()
    }

    @discardableResult func add(file: URL) -> Bool {
        guard !restricted, file.isFileURL else { return false }
        let url = file.standardizedFileURL.resolvingSymlinksInPath()
        let identity = BellyItem.FileIdentity(url)
        if items.contains(where: { $0.source.url == url || (identity != nil && $0.fileIdentity == identity) }) { return true }
        guard count < Self.maxItems, let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]),
              values.isRegularFile == true || values.isDirectory == true else { return false }
        var thumbnail: CGImage?
        if values.isRegularFile == true, let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 128] as CFDictionary)
        }
        let icon = thumbnail ?? NSWorkspace.shared.icon(forFile: url.path).cgImage(forProposedRect: nil, context: nil, hints: nil)
        guard let icon, let preview = Self.tile(image: icon, card: thumbnail != nil) else { return false }
        append(BellyItem(source: .file(url), name: url.lastPathComponent, preview: preview, fileIdentity: identity))
        return true
    }

    @discardableResult func add(imageData: Data) -> Bool {
        guard !restricted, count < Self.maxItems, let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let preview = Self.tile(image: image, card: true),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        if store == nil { store = BellyImageStore(under: tempRoot) }
        guard let url = store?.write(png) else { return false }
        append(BellyItem(source: .ephemeralImage(url), name: L10n.t("Bild"), preview: preview))
        return true
    }

    private func append(_ item: BellyItem) {
        items.append(item)
        atlasDirty = true
        changed?()
    }

    func receive(_ board: NSPasteboard) -> Bool {
        guard !restricted else { return false }
        var accepted = false
        for item in board.pasteboardItems ?? [] {
            if let raw = item.string(forType: .fileURL), let url = URL(string: raw) {
                if add(file: url) { accepted = true }
            } else if let data = item.data(forType: .png) ?? item.data(forType: .tiff), add(imageData: data) {
                accepted = true
            }
        }
        return accepted
    }

    private func remove(_ id: UUID, retire: Bool) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items.remove(at: index)
        if case .ephemeralImage(let url) = item.source {
            if retire {
                retiredTempURLs.insert(url)
                let job = DispatchWorkItem { [weak self] in self?.expire(url) }
                expiry[url] = job
                DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: job)
            } else { store?.discard(url) }
        }
        atlasDirty = true
        changed?()
    }

    private func expire(_ url: URL) {
        expiry.removeValue(forKey: url)?.cancel()
        if retiredTempURLs.remove(url) != nil { store?.discard(url) }
    }

    func clear() {
        endPull()
        for item in items where item.id != draggingItemID { remove(item.id, retire: false) }
    }

    func cleanup() {
        changed = nil
        draggingItemID = nil
        clear()
        for url in retiredTempURLs { expire(url) }
        store = nil
    }

    func hit(_ point: SIMD2<Double>) -> UUID? {
        guard let sim = layoutSim, !items.isEmpty else { return nil }
        let client = sim.toClient(point.x, point.y)
        guard sim.hitsBody(clientX: client.x, clientY: client.y) else { return nil }
        if count == 1, let item = items.first, item.placed, item.id != draggingItemID {
            let along = simd_dot(point - item.position, SIMD2(sim.dir.x, sim.dir.y))
            return along >= -0.53 * sim.r ? item.id : nil
        }
        let radius = BellyPhysics.halfSize(count) + 0.29 * sim.r
        var nearest: UUID?
        var best = radius * radius
        for item in items where item.placed && item.id != draggingItemID {
            let distance = simd_distance_squared(point, item.position)
            if distance <= best { nearest = item.id; best = distance }
        }
        return nearest
    }

    func beginPull(_ point: SIMD2<Double>, sim: BubbleSim) -> Bool {
        guard pulledID == nil, draggingItemID == nil, let id = hit(point),
              let index = items.firstIndex(where: { $0.id == id }) else { return false }
        pulledID = id
        pointerStart = point
        itemStart = items[index].position
        pullDistance = BellyPhysics.pullOutThresholdInRadii * sim.r
        pullSim = sim
        sim.beginBellyGrip(index: index, count: count)
        pullOffset = .zero
        tensionFired = false
        displayedResistedOffset = .zero
        return true
    }

    func pull(to point: SIMD2<Double>) -> BellyDragPreview? {
        guard let sim = pullSim, let i = items.firstIndex(where: { $0.id == pulledID }) else { return nil }
        pullOffset = point - pointerStart
        sim.setBellyPull(pullOffset)
        let distance = simd_length(pullOffset)
        if !tensionFired && distance >= pullDistance * 0.58 {
            tensionFired = true
            notifyTension()
        }
        guard distance >= pullDistance else { return nil }
        let item = items[i]
        let preview = dragPreview(for: item, sim: sim)
        draggingItemID = item.id
        endPull()
        notifyPop()
        return preview
    }

    func notifyTension() {
        if !restricted { onTension?() }
    }

    func notifyPop() {
        if !restricted { onPop?() }
    }

    /// Use the same centre, rotation and directional stretch as the last Metal tile.
    private func dragPreview(for item: BellyItem, sim: BubbleSim) -> BellyDragPreview {
        let centre = sim.toClient(item.position.x, item.position.y)
        let half = BellyPhysics.halfSize(count) * item.scale * (sim.toClient(1, 0).x - sim.toClient(0, 0).x)
        let square = CGRect(x: -half, y: -half, width: half * 2, height: half * 2)
        let transform = CGAffineTransform(rotationAngle: item.stretchAngle)
            .scaledBy(x: 1 + item.pullStretch, y: 1)
            .rotated(by: item.angle - item.stretchAngle)
        let bounds = square.applying(transform)
        let image = NSImage(size: bounds.size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
            ctx.concatenate(transform)
            ctx.draw(item.preview, in: square)
            return true
        }
        return BellyDragPreview(url: item.source.url, image: image,
                                clientFrame: bounds.offsetBy(dx: centre.x, dy: centre.y))
    }

    func endPull() {
        if let item = items.first(where: { $0.id == pulledID }) {
            pullSim?.releaseBellyGrip(at: item.position, plopped: draggingItemID == item.id)
        }
        tensionFired = false
        pullSim = nil
        pulledID = nil
        pullOffset = .zero
    }

    func finishDrag(success: Bool) {
        guard let id = draggingItemID else { return }
        draggingItemID = nil
        if success { remove(id, retire: true) }
        else if let i = items.firstIndex(where: { $0.id == id }) { items[i].velocity.y += 0.8 }
    }

    func update(sim: BubbleSim, renderer: BubbleRenderer, dt: Double) {
        if atlasDirty {
            renderer.setBellyTiles(items.map(\.preview))
            atlasDirty = false
        }
        guard !items.isEmpty else { return }
        layoutSim = sim
        var uniforms = [SIMD4<Float>](repeating: .zero, count: 17)
        var visible = 0
        for i in items.indices {
            var item = items[i]
            let anchor = sim.bellyAnchor(index: i, count: count)
            let pulling = item.id == pulledID
            let distance = pulling ? simd_length(pullOffset) : 0
            let load = pulling ? min(1, distance / pullDistance) : 0
            let travel = 0.62 * pullDistance * tanh(1.35 * load) / tanh(1.35)
            let offset = distance > 0 ? (pullOffset / distance) * travel : .zero
            if pulling {
                // Apply most of the resisted motion immediately, including a pointer reversal.
                item.position += (offset - displayedResistedOffset) * 0.92
                displayedResistedOffset = offset
                item.scale = max(1.14, item.scale)
            }
            // Carry embedded tiles with their patch of gel, particularly during the fast recoil.
            if item.placed && !pulling { item.position += (anchor - item.lastAnchor) * 0.82 }
            item.lastAnchor = anchor
            if pulling && simd_length_squared(offset) > 0.0001 {
                item.stretchAngle = atan2(offset.y, offset.x)
            }
            let target = pulling ? itemStart + offset : anchor
            if !item.placed || simd_distance(target, item.position) > 1.6 {
                item.position = target
                item.velocity = .zero
                item.placed = true
            }
            let steps = max(1, Int(ceil(dt / 0.012)))
            let h = dt / Double(steps)
            for _ in 0..<steps {
                let stiffness = pulling ? 1400.0 : 95
                let damping = pulling ? 68.0 : 15
                item.velocity += ((target - item.position) * stiffness - item.velocity * damping) * h
                item.position += item.velocity * h
                let tilt = max(-0.3, min(0.3, -0.15 * item.velocity.x + 0.06 * sin(Double(i)*4 + sim.clockTime)))
                item.vAngle += ((tilt - item.angle)*68 - item.vAngle*10)*h
                item.angle += item.vAngle*h
                item.pullStretch += (0.78 * load - item.pullStretch) * min(1, h * 32)
                let targetScale = pulling ? 1.14 + 0.14 * load : 1
                item.scale += (targetScale - item.scale) * min(1, h * 32)
            }
            items[i] = item
            guard item.id != draggingItemID else { continue }
            let half = BellyPhysics.halfSize(count) * item.scale
            uniforms[1+visible*2] = SIMD4(Float(item.position.x), Float(item.position.y), Float(half*(1+item.pullStretch)), Float(half))
            uniforms[2+visible*2] = SIMD4(Float(cos(item.angle)), Float(sin(item.angle)), Float(i), Float(item.stretchAngle))
            visible += 1
        }
        uniforms[0].x = Float(visible)
        renderer.bellyUniforms = visible == 0 ? [] : uniforms
    }
}
