import Cocoa

// Aufruf: iconcheck <ausgabe.png>. Rendert alle 6 Farben (hell/dunkel) plus Zustands-Badges (Lava) in 36x36 px je Icon, 4x vergrößert daneben.
let out = CommandLine.arguments[1]
let cell = 36, scale = 4
let badges: [(String, StatusIcon.Badge)] = [("idle", .none), ("start", .starting), ("rec", .recording), ("denk", .transcribing), ("demo", .demo), ("fehler", .error)]
func rep(_ w: Int, _ h: Int) -> NSBitmapImageRep {
    NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
}
let W = 6 * (cell * scale + 8) + 8 + 6 * (cell + 8), H = 4 * (cell * scale + 8) + 8
let r = rep(W, H)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
func bar(_ x: Int, _ y: Int, _ w: Int, _ h: Int, dark: Bool) {
    (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
    NSRect(x: x, y: y, width: w, height: h).fill()
}
func draw(_ img: NSImage, x: Int, y: Int, px: Int) {
    NSGraphicsContext.current?.imageInterpolation = .none
    img.draw(in: NSRect(x: x, y: y, width: px, height: px))
}
for row in 0..<4 {
    let dark = row % 2 == 1
    let y = H - (row + 1) * (cell * scale + 8)
    bar(0, y, W, cell * scale + 8, dark: dark)
    for i in 0..<6 {
        let img = row < 2 ? StatusIcon.image(colorId: i) : StatusIcon.image(colorId: 3, badge: badges[i].1)
        // 36x36 px Originalgröße (1:1) und 4x-Lupe
        let bx = 8 + i * (cell * scale + 8)
        draw(img, x: bx, y: y + 4, px: cell * scale)
        draw(img, x: 8 + 6 * (cell * scale + 8) + i * (cell + 8), y: y + 4, px: cell)
    }
}
NSGraphicsContext.restoreGraphicsState()
try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
