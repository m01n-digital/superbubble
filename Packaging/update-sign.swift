import Foundation
import CryptoKit

// Ed25519-Werkzeug für `Packaging/publish-update.sh` (nur CryptoKit, keine Fremdbibliotheken).
// Der private Schlüssel kommt AUSSCHLIESSLICH über stdin (Pipe aus dem Schlüsselbund oder `--key-file` in Tests) und wird nie
// ausgegeben, geloggt oder in eine Datei geschrieben.
//
//   update-sign sign   <datei> <ausgabe.sig>    signiert die exakten Rohbytes von <datei>, schreibt Base64 + Zeilenumbruch
//   update-sign pubkey                          leitet den öffentlichen Schlüssel aus dem privaten ab (Base64, eine Zeile)
//   update-sign verify <datei> <datei.sig> <öffentlicher-Schlüssel-Base64>   prüft wie die App (Exit 0 = gültig)
//   update-sign keygen-ephemeral <priv-datei>   nur Tests: neues Paar, privater Schlüssel als Base64 in <priv-datei> (0600)

func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(("update-sign: " + message + "\n").data(using: .utf8)!)
    exit(code)
}

func readPrivateKeyFromStdin() -> Curve25519.Signing.PrivateKey {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard data.count <= 1024, let text = String(data: data, encoding: .utf8) else { fail("privater Schlüssel unlesbar") }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw = Data(base64Encoded: trimmed), raw.count == 32,
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("privater Schlüssel ist kein Ed25519-Schlüssel (Base64, 32 Byte)") }
    return key
}

func readFile(_ path: String, max: Int) -> Data {
    guard let data = FileManager.default.contents(atPath: path) else { fail("Datei fehlt: \(path)") }
    guard data.count <= max else { fail("Datei zu groß: \(path)") }
    return data
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "sign" where args.count == 4:
    let key = readPrivateKeyFromStdin()
    let data = readFile(args[2], max: 64 * 1024)
    guard let sig = try? key.signature(for: data), sig.count == 64 else { fail("Signieren fehlgeschlagen") }
    guard key.publicKey.isValidSignature(sig, for: data) else { fail("Selbstprüfung der Signatur fehlgeschlagen") }
    // Nur neu anlegen: nie eine vorhandene Datei oder einen Link überschreiben.
    let fd = open(args[3], O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
    guard fd >= 0 else { fail("Signaturdatei existiert schon oder ist nicht anlegbar: \(args[3])") }
    let b = Array((sig.base64EncodedString() + "\n").utf8)
    guard write(fd, b, b.count) == b.count else { close(fd); fail("Signatur nicht schreibbar") }
    close(fd)
case "pubkey" where args.count == 2:
    print(readPrivateKeyFromStdin().publicKey.rawRepresentation.base64EncodedString())
case "verify" where args.count == 5:
    let data = readFile(args[2], max: 64 * 1024)
    let sigText = String(data: readFile(args[3], max: 1024), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard let sig = Data(base64Encoded: sigText), sig.count == 64 else { fail("Signatur ist kein Base64 mit 64 Byte", 2) }
    guard let pubRaw = Data(base64Encoded: args[4]), let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: pubRaw) else { fail("öffentlicher Schlüssel ungültig", 2) }
    guard pub.isValidSignature(sig, for: data) else { fail("Signatur UNGÜLTIG", 3) }
    print("Signatur gültig")
case "keygen-ephemeral" where args.count == 3:
    let key = Curve25519.Signing.PrivateKey()
    let fd = open(args[2], O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { fail("Schlüsseldatei nicht anlegbar (existiert schon?)") }
    let b = Array((key.rawRepresentation.base64EncodedString() + "\n").utf8)
    guard write(fd, b, b.count) == b.count else { close(fd); fail("Schlüsseldatei nicht schreibbar") }
    close(fd)
    print(key.publicKey.rawRepresentation.base64EncodedString())
default:
    fail("Aufruf: update-sign sign <datei> <ausgabe.sig> | pubkey | verify <datei> <sig> <pubkey> | keygen-ephemeral <datei>", 64)
}
