import Foundation
// Vorher-Dump: dieselben Szenen durch einen ALTEN BubbleSim-Stand (z. B. 7103c07), Uniforms als Textzeilen.
// Aufruf: dump <ausgabe.txt>   Zeile: <position> <szene> <float> <float> …
var lines: [String] = []
for p in [OverlayPosition.obenMitte, .untenMitte] {
    for sc in scenes(position: p) { lines.append("\(p.rawValue) \(sc.name) " + sc.u.map { String($0.bitPattern) }.joined(separator: " ")) }
}
try! lines.joined(separator: "\n").write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
