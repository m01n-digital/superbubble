import Foundation
import Metal

// Build-Hilfe: kompiliert Resources/Shaders.metal mit dem Metal-Laufzeit-Compiler (kein Offline-`metal` nötig)
// und prüft, dass alle Einstiegsfunktionen vorhanden sind. Zeichnet nichts, öffnet kein Fenster.
guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write("Aufruf: shadercheck <Shaders.metal>\n".data(using: .utf8)!)
    exit(64)
}
let path = CommandLine.arguments[1]
guard let source = try? String(contentsOfFile: path, encoding: .utf8) else {
    FileHandle.standardError.write("Shader-Datei nicht lesbar: \(path)\n".data(using: .utf8)!)
    exit(66)
}
guard let device = MTLCreateSystemDefaultDevice() else {
    FileHandle.standardError.write("Kein Metal-Gerät – Shader-Prüfung nicht möglich\n".data(using: .utf8)!)
    exit(69)
}
do {
    let library = try device.makeLibrary(source: source, options: nil)
    let required = ["body_vs", "shadow_vs", "body_notch_vs", "shadow_notch_vs", "body_fs", "quad_vs", "final_fs", "symbol_vs", "symbol_fs", "body_jelly_vs", "body_jelly_notch_vs", "body_jelly_fs", "body_jelly_standard_fs", "final_optik_fs", "body_belly_fs", "body_jelly_standard_belly_fs", "body_jelly_belly_fs"]
    let missing = required.filter { library.makeFunction(name: $0) == nil }
    if !missing.isEmpty {
        FileHandle.standardError.write("Shader-Funktionen fehlen: \(missing.joined(separator: ", "))\n".data(using: .utf8)!)
        exit(1)
    }
    print("Shader OK (\(device.name)): \(required.joined(separator: ", "))")
} catch {
    FileHandle.standardError.write("Shader-Fehler:\n\(error)\n".data(using: .utf8)!)
    exit(1)
}
