import Foundation
import ServiceManagement

/// Autostart beim Anmelden über `SMAppService.mainApp` (macOS 13+, die App selbst als Anmeldeobjekt).
/// Wird nie von selbst eingeschaltet – nur auf ausdrücklichen Klick. Gesperrte Instanzen (Grafiktest, Testläufe) fassen
/// `SMAppService` überhaupt nicht an: Status `.notRegistered`, Schalten wirft `LaunchAtLogin.Failure.restricted`.
///
/// macOS 27.2.1 (Diagnose 24.11.2026): vor der ersten Registrierung meldet `backgroundtaskmanagementd` für die korrekt
/// installierte App `.notFound` („record not found“) statt `.notRegistered`. `.notFound` heißt deshalb nur „noch kein
/// Anmeldeobjekt“: ausgeschaltet und bedienbar, ein Klick registriert. Unbekannte künftige Zustände bleiben gesperrt.
final class LaunchAtLogin {
    enum Status: String, Equatable, CaseIterable {
        case enabled, requiresApproval, notRegistered, notFound, unknown

        /// Kurzbeschreibung für Menü und Einstellungen.
        var label: String {
            switch self {
            case .enabled: return L10n.t("Startet automatisch beim Anmelden")
            case .requiresApproval:
                return L10n.t("Wartet auf Freigabe: Systemeinstellungen → Allgemein → Anmeldeobjekte → „Superbubble“ erlauben")
            case .notRegistered: return L10n.t("Startet nicht automatisch")
            case .notFound: return L10n.t("Noch nicht als Anmeldeobjekt registriert.")
            case .unknown: return L10n.t("macOS meldet einen unbekannten Autostart-Zustand. Bitte unter Systemeinstellungen → Allgemein → Anmeldeobjekte prüfen.")
            }
        }

        /// Gilt als eingeschaltet (registriert, ggf. noch nicht vom Nutzer freigegeben).
        var isOn: Bool { self == .enabled || self == .requiresApproval }
        /// Noch kein Anmeldeobjekt: ein ausdrücklicher Klick darf genau einmal registrieren.
        var canRegister: Bool { self == .notRegistered || self == .notFound }
    }

    /// Darf der Schalter bedient werden? Gemeinsam für Einstellungsfenster und Prüfungen.
    /// Gesperrt bei Testlauf (`locked`), gesperrter Instanz (`restricted`) und unbekanntem Systemzustand.
    static func canToggle(status: Status, locked: Bool, restricted: Bool) -> Bool {
        guard !locked, !restricted else { return false }
        switch status {
        case .notRegistered, .notFound, .enabled, .requiresApproval: return true
        case .unknown: return false
        }
    }

    enum Failure: Error, CustomStringConvertible, Equatable {
        case restricted
        /// Systemfehler von `register()`/`unregister()`: Fehlerdomäne, Code und Text bleiben für die Anzeige erhalten.
        case system(domain: String, code: Int, message: String)

        var description: String {
            switch self {
            case .restricted: return L10n.t("Autostart ist in dieser Test-Instanz gesperrt")
            case .system(let domain, let code, let message):
                return L10n.f("Autostart konnte nicht geändert werden: %@", message) + " (\(domain) \(code))"
            }
        }
    }

    /// Abstraktion über `SMAppService`, damit die Logik ohne echte Anmeldeobjekte prüfbar ist.
    protocol Backend: AnyObject {
        var status: Status { get }
        func register() throws
        func unregister() throws
    }

    /// Echte Anbindung an `SMAppService.mainApp`.
    final class SystemBackend: Backend {
        var status: Status { LaunchAtLogin.map(SMAppService.mainApp.status) }
        func register() throws { try SMAppService.mainApp.register() }
        func unregister() throws { try SMAppService.mainApp.unregister() }
    }

    static func map(_ s: SMAppService.Status) -> Status {
        switch s {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .notRegistered
        case .notFound: return .notFound
        @unknown default: return .unknown
        }
    }

    let restricted: Bool
    private let makeBackend: () -> Backend
    private var backendInstance: Backend?
    /// Zähler, wie oft das Backend überhaupt angefasst wurde (Prüfung: gesperrt = 0).
    private(set) var backendAccesses = 0
    /// Nach dem letzten Schaltversuch (Erfolg oder Fehler) neu gelesener echter Zustand.
    private(set) var statusAfterLastChange: Status?

    /// - Parameters:
    ///   - restricted: Grafiktest/Testlauf – dann wird `SMAppService` nie erzeugt oder abgefragt.
    ///   - backend: nur für Prüfungen; Standard ist `SMAppService.mainApp` (erst beim ersten Zugriff angelegt).
    init(restricted: Bool, backend: (() -> Backend)? = nil) {
        self.restricted = restricted
        makeBackend = backend ?? { SystemBackend() }
    }

    private var backend: Backend {
        backendAccesses += 1
        if let b = backendInstance { return b }
        let b = makeBackend()
        backendInstance = b
        return b
    }

    var status: Status { restricted ? .notRegistered : backend.status }
    var isEnabled: Bool { status.isOn }
    /// Text zu genau diesem (einmal gelesenen) Zustand – Wert und Text stammen so aus derselben Abfrage.
    func statusText(for status: Status) -> String {
        restricted ? L10n.t("Autostart in dieser Test-Instanz gesperrt") : status.label
    }
    var statusText: String { statusText(for: status) }

    /// Schaltet den Autostart, nur auf ausdrücklichen Klick.
    /// Ein: aus `.notRegistered`/`.notFound` genau ein `register()`; `.enabled`/`.requiresApproval` bleiben unverändert.
    /// Aus: nur bei `.enabled`/`.requiresApproval` ein `unregister()`. `.unknown` wird nie geschaltet.
    /// Danach (auch nach einem Fehler) wird der echte Zustand neu gelesen (`statusAfterLastChange`).
    func setEnabled(_ on: Bool) throws {
        guard !restricted else { throw Failure.restricted }
        let current = backend.status
        let needed = on ? current.canRegister : current.isOn
        guard needed else { return }
        defer { statusAfterLastChange = backend.status }
        do {
            if on { try backend.register() } else { try backend.unregister() }
        } catch let f as Failure {
            throw f
        } catch {
            let ns = error as NSError
            throw Failure.system(domain: ns.domain, code: ns.code, message: ns.localizedDescription)
        }
    }
}
