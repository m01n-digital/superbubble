import Foundation
import Metal
import IOKit

/// LAB: Ehrliche Leistungseinschätzung dieses Macs für den Götterspeise-Effekt (Live-Hintergrund per Bildschirmaufnahme
/// plus Lichtbrechung). Die Einstufung ist rein rechnerisch (`evaluate`) und deterministisch prüfbar; `current` liest nur
/// Gerätedaten (Metal-Gerätename, Unified Memory, Arbeitsspeicher, Stromsparmodus, GPU-Kerne aus der IORegistry).
/// Die Retina-Livebrechung ist auf Apple Silicon ab 16 GiB verfügbar.
struct MacCapability: Equatable {
    enum Tier: String { case recommended, capable, limited }

    struct Assessment: Equatable {
        let tier: Tier
        let recommendedCaptureFPS: Int
        let chipName: String
        let gpuCores: Int?
        let memoryBytes: UInt64
        let hasUnifiedMemory: Bool
        let lowPowerMode: Bool

        var memoryGiB: Int { Int((Double(memoryBytes) / 1_073_741_824).rounded()) }

        var supportsJellyGlass: Bool { tier != .limited }

        /// Kurzer Titel neben dem Status-Punkt.
        var title: String {
            switch tier {
            case .recommended: return L10n.t("Starker Mac: Götterspeise läuft scharf und flüssig")
            case .capable: return L10n.t("Standard-Mac: Götterspeise verfügbar (empfohlen: Pro, Max, Ultra oder ab 14 GPU-Kernen)")
            case .limited: return L10n.t("Knapper Mac: Götterspeise nicht verfügbar")
            }
        }

        /// Erkannte Hardware in einer Zeile (Chip · GPU-Kerne · Arbeitsspeicher).
        var hardwareLine: String {
            var parts = [chipName.isEmpty ? L10n.t("Unbekannter Chip") : chipName]
            if let c = gpuCores { parts.append(L10n.f("%d GPU-Kerne", c)) }
            parts.append(L10n.f("%d GB Arbeitsspeicher", memoryGiB))
            if !hasUnifiedMemory { parts.append(L10n.t("ohne gemeinsamen Speicher")) }
            return parts.joined(separator: " · ")
        }

        /// Ehrlicher Hinweis zu Auflösung, Bildrate und Energie bzw. warum der Effekt gesperrt ist.
        var detail: String {
            var t: String
            switch tier {
            case .limited:
                return L10n.t("Der 3D-Götterspeise-Effekt mit Live-Hintergrundbrechung braucht einen Apple-Silicon-Mac mit mindestens 16 GB Arbeitsspeicher (empfohlen: Pro, Max oder Ultra bzw. ab 14 GPU-Kernen). Auf diesem Mac bleibt das klassische Gel aktiv.")
            case .capable:
                t = L10n.f("Der Hintergrund wird in voller Retina-Auflösung mit bis zu %d Bildern pro Sekunde mitgelesen (für 60 Bilder pro Sekunde empfohlen: Pro, Max oder Ultra bzw. ab 14 GPU-Kernen).", recommendedCaptureFPS)
            case .recommended:
                t = L10n.f("Der Hintergrund wird in voller Retina-Auflösung mit bis zu %d Bildern pro Sekunde mitgelesen. Der Mac hat dafür ausreichend Leistungsreserven.", recommendedCaptureFPS)
            }
            if lowPowerMode { t += " " + L10n.t("Stromsparmodus ist aktiv: die Bildrate ist gedrosselt.") }
            return t
        }
    }

    /// Reine Einstufung (deterministisch, ohne Gerätezugriff).
    /// - Starker Mac: Unified Memory, ≥ 16 GiB und (≥ 14 GPU-Kerne oder Pro/Max/Ultra im Chipnamen) -> 60 Hz (Stromsparmodus 20 Hz)
    /// - Standard-Mac: Unified Memory und ≥ 16 GiB -> 30 Hz (Stromsparmodus 20 Hz)
    /// - Knapper Mac: alles andere (weniger als 16 GiB oder kein Unified Memory) -> 20 Hz
    static func evaluate(chipName: String, gpuCores: Int?, memoryBytes: UInt64, hasUnifiedMemory: Bool, lowPowerMode: Bool) -> Assessment {
        let gib: UInt64 = 1 << 30
        let name = chipName.lowercased()
        let bigChip = ["pro", "max", "ultra"].contains { name.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }
        let tier: Tier
        if hasUnifiedMemory && memoryBytes >= 16 * gib && ((gpuCores ?? 0) >= 14 || bigChip) {
            tier = .recommended
        } else if hasUnifiedMemory && memoryBytes >= 16 * gib {
            tier = .capable
        } else {
            tier = .limited
        }
        let fps: Int
        switch tier {
        case .recommended: fps = lowPowerMode ? 20 : 60
        case .capable: fps = lowPowerMode ? 20 : 30
        case .limited: fps = 20
        }
        return Assessment(tier: tier, recommendedCaptureFPS: fps, chipName: chipName, gpuCores: gpuCores, memoryBytes: memoryBytes,
                          hasUnifiedMemory: hasUnifiedMemory, lowPowerMode: lowPowerMode)
    }

    /// GPU-Kerne aus der IORegistry (`AGXAccelerator` → `gpu-core-count`), nil wenn nicht vorhanden.
    static func gpuCoreCount() -> Int? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let v = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        if let n = v as? NSNumber, n.intValue > 0 { return n.intValue }
        return nil
    }

    /// Feste Hardware (Chip, GPU-Kerne, Arbeitsspeicher, Unified Memory): ändert sich im laufenden Prozess nicht, einmal gelesen.
    struct Hardware: Equatable { let chipName: String; let gpuCores: Int?; let memoryBytes: UInt64; let hasUnifiedMemory: Bool }
    private static let hardwareLock = NSLock()
    private static var cachedHardware: Hardware?
    static func hardware(device: MTLDevice? = nil) -> Hardware {
        hardwareLock.lock(); defer { hardwareLock.unlock() }
        if let h = cachedHardware { return h }
        let d = device ?? MTLCreateSystemDefaultDevice()
        let h = Hardware(chipName: d?.name ?? "", gpuCores: gpuCoreCount(), memoryBytes: ProcessInfo.processInfo.physicalMemory,
                         hasUnifiedMemory: d?.hasUnifiedMemory ?? false)
        cachedHardware = h
        return h
    }

    /// Einschätzung für genau diesen Mac (liest nur Gerätedaten, keine Abfrage, kein Dialog). Der Stromsparmodus wird bei
    /// JEDEM Abruf frisch gelesen (live), die Hardware einmal je Prozess.
    static func current(device: MTLDevice? = nil, lowPowerMode: () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }) -> Assessment {
        let h = hardware(device: device)
        return evaluate(chipName: h.chipName, gpuCores: h.gpuCores, memoryBytes: h.memoryBytes, hasUnifiedMemory: h.hasUnifiedMemory,
                        lowPowerMode: lowPowerMode())
    }
}
