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
    // Eigene Farbe (Farb-ID 6): eigene Kompilationseinheit wie im Renderer (SUPERBUBBLE_EMPTY_PASS + SUPERBUBBLE_CUSTOM_PASS).
    let options = MTLCompileOptions()
    options.preprocessorMacros = ["SUPERBUBBLE_EMPTY_PASS": NSNumber(value: 1), "SUPERBUBBLE_CUSTOM_PASS": NSNumber(value: 1)]
    let custom = try device.makeLibrary(source: source, options: options)
    let requiredCustom = ["body_custom_fs", "body_custom_belly_fs", "body_jelly_custom_fs", "body_jelly_custom_belly_fs", "symbol_custom_fs"]
    let missingCustom = requiredCustom.filter { custom.makeFunction(name: $0) == nil }
    if !missingCustom.isEmpty {
        FileHandle.standardError.write("Shader-Funktionen (eigene Farbe) fehlen: \(missingCustom.joined(separator: ", "))\n".data(using: .utf8)!)
        exit(1)
    }
    // Freie 3D-Stile: eigene Kompilationseinheit wie im Renderer (SUPERBUBBLE_EMPTY_PASS + SUPERBUBBLE_FREE_PASS).
    let freeOptions = MTLCompileOptions()
    freeOptions.preprocessorMacros = ["SUPERBUBBLE_EMPTY_PASS": NSNumber(value: 1), "SUPERBUBBLE_FREE_PASS": NSNumber(value: 1)]
    let free = try device.makeLibrary(source: source, options: freeOptions)
    let requiredFree = ["free_quad_vs", "free_scene_fs", "free_bloom_down_fs", "free_bloom_up_fs", "free_final_fs"]
    let missingFree = requiredFree.filter { free.makeFunction(name: $0) == nil }
    if !missingFree.isEmpty {
        FileHandle.standardError.write("Shader-Funktionen (freie Stile) fehlen: \(missingFree.joined(separator: ", "))\n".data(using: .utf8)!)
        exit(1)
    }
    // Die freien Einstiege dürfen weder im normalen Pfad noch in der Einheit der eigenen Farbe auftauchen (getrennte Arithmetik).
    let leaked = requiredFree.filter { library.makeFunction(name: $0) != nil || custom.makeFunction(name: $0) != nil }
    if !leaked.isEmpty {
        FileHandle.standardError.write("Freie Einstiege außerhalb von SUPERBUBBLE_FREE_PASS: \(leaked.joined(separator: ", "))\n".data(using: .utf8)!)
        exit(1)
    }
    // Flache 2D-Stile: eigene Kompilationseinheit (SUPERBUBBLE_EMPTY_PASS + SUPERBUBBLE_FLAT_PASS), getrennt von allen anderen.
    let flatOptions = MTLCompileOptions()
    flatOptions.preprocessorMacros = ["SUPERBUBBLE_EMPTY_PASS": NSNumber(value: 1), "SUPERBUBBLE_FLAT_PASS": NSNumber(value: 1)]
    let flat = try device.makeLibrary(source: source, options: flatOptions)
    let requiredFlat = ["flat_quad_vs", "flat_nachlicht_fs", "flat_nachhall_fs"]
    let missingFlat = requiredFlat.filter { flat.makeFunction(name: $0) == nil }
    if !missingFlat.isEmpty {
        FileHandle.standardError.write("Shader-Funktionen (flache Stile) fehlen: \(missingFlat.joined(separator: ", "))\n".data(using: .utf8)!)
        exit(1)
    }
    let flatLeaked = requiredFlat.filter { name in [library, custom, free].contains { $0.makeFunction(name: name) != nil } }
    if !flatLeaked.isEmpty {
        FileHandle.standardError.write("Flache Einstiege außerhalb von SUPERBUBBLE_FLAT_PASS: \(flatLeaked.joined(separator: ", "))\n".data(using: .utf8)!)
        exit(1)
    }
    print("Shader OK (\(device.name)): \(required.joined(separator: ", ")); eigene Farbe: \(requiredCustom.joined(separator: ", ")); flache Stile: \(requiredFlat.joined(separator: ", ")); freie Stile: \(requiredFree.joined(separator: ", "))")
} catch {
    FileHandle.standardError.write("Shader-Fehler:\n\(error)\n".data(using: .utf8)!)
    exit(1)
}
