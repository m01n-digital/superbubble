// Prüft, ob Metal-Quelltexte mit einer festen, älteren Metal-Sprachversion kompilieren.
// Aufruf: check-msl-compat <3.0|3.1|3.2> <"" | MAKRO=1,MAKRO2=1> <datei.metal>...
// Hinweis: Der Compiler dieses Rechners ist neuer als der eines macOS-14-Systems; ein Erfolg hier
// belegt Sprachkompatibilität, ersetzt aber keinen Lauf auf macOS 14.
import Foundation
import Metal

let args = CommandLine.arguments
guard args.count >= 4, let device = MTLCreateSystemDefaultDevice() else {
    print("Aufruf: check-msl-compat <3.0|3.1|3.2> <makros> <dateien…>"); exit(2)
}
let versions: [String: MTLLanguageVersion] = ["3.0": .version3_0, "3.1": .version3_1, "3.2": .version3_2]
guard let lang = versions[args[1]] else { print("unbekannte Version \(args[1])"); exit(2) }
var macros: [String: NSObject] = [:]
for pair in args[2].split(separator: ",") {
    let kv = pair.split(separator: "=", maxSplits: 1)
    macros[String(kv[0])] = (kv.count > 1 ? String(kv[1]) : "1") as NSString
}
var failed = 0
for path in args[3...] {
    let src = try String(contentsOfFile: path, encoding: .utf8)
    let opts = MTLCompileOptions()
    opts.languageVersion = lang
    opts.preprocessorMacros = macros
    do {
        _ = try device.makeLibrary(source: src, options: opts)
        print("OK   MSL \(args[1]) [\(args[2])] \((path as NSString).lastPathComponent)")
    } catch {
        failed += 1
        print("FAIL MSL \(args[1]) [\(args[2])] \((path as NSString).lastPathComponent): \(String(describing: error).prefix(400))")
    }
}
exit(failed == 0 ? 0 : 1)
