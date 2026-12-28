import Foundation
import AVFoundation
import Accelerate
import CoreAudio
import AudioToolbox
import IOKit

/// Lesend abgefragte Eigenschaften eines Eingabegeräts. Grundlage der Prüfung vor dem Aufnahmestart (`MicrophoneDevice.preflight`).
struct InputDeviceFacts: Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    /// Eingangs-Kanäle (`kAudioDevicePropertyStreamConfiguration`, Eingangs-Scope).
    let inputChannels: Int
    /// `kAudioDevicePropertyDeviceIsAlive`.
    let alive: Bool
    /// Stummschaltung des Eingangs (`kAudioDevicePropertyMute`, Eingangs-Scope); nil = das Gerät hat die Eigenschaft nicht.
    let inputMuted: Bool?
    /// Eingebautes Gerät (`kAudioDevicePropertyTransportType == kAudioDeviceTransportTypeBuiltIn`).
    let builtIn: Bool
}

/// Warum gerade kein Diktat möglich ist oder eine Aufnahme beendet wurde.
enum MicrophoneProblem: Equatable {
    /// Kein nutzbares Eingabegerät.
    case noDevice
    /// MacBook zugeklappt: macOS schaltet das eingebaute Mikrofon ab, ein anderes gibt es nicht.
    case lidClosed
    /// Das Zielgerät (Name) ist stumm geschaltet.
    case muted(String)
    /// Das Mikrofon liefert nur digitale Stille.
    case noSignal
    /// Das Mikrofon ist mitten in der Aufnahme weggefallen.
    case lost

    /// Kurzer Einzeiler für das Label neben der Bubble.
    var shortLabel: String {
        switch self {
        case .noDevice: return L10n.t("Kein Mikrofon angeschlossen")
        case .lidClosed: return L10n.t("Kein Mikrofon · MacBook zugeklappt")
        case .muted: return L10n.t("Mikrofon stumm")
        case .noSignal: return L10n.t("Kein Signal vom Mikrofon")
        case .lost: return L10n.t("Mikrofon getrennt")
        }
    }

    /// Ausführlicher Text für Menü und Status. `savedSpeech`: bereits Gesprochenes wird noch transkribiert und eingefügt.
    func menuMessage(savedSpeech: Bool = false) -> String {
        switch self {
        case .noDevice: return L10n.t("Kein Mikrofon gefunden. Bitte ein Mikrofon anschließen.")
        case .lidClosed:
            return L10n.t("Das MacBook ist zugeklappt, das eingebaute Mikrofon ist aus. Bitte ein externes Mikrofon anschließen oder das MacBook aufklappen.")
        case .muted(let name): return L10n.f("„%@“ ist stumm geschaltet.", name)
        case .noSignal: return L10n.t("Das Mikrofon liefert kein Signal. Bitte das Mikrofon prüfen oder in den Einstellungen ein anderes wählen.")
        case .lost:
            return savedSpeech ? L10n.t("Mikrofon getrennt. Bereits Gesprochenes wird eingefügt.") : L10n.t("Mikrofon getrennt. Die Aufnahme wurde beendet.")
        }
    }
}

/// Ergebnis der Prüfung vor dem Aufnahmestart. `ok(fallbackFrom:)`: es kann aufgenommen werden; ist `fallbackFrom` gesetzt,
/// nimmt der Systemstandard statt des gewählten Mikrofons (dieser Name) auf.
enum MicrophonePreflight: Equatable {
    case ok(fallbackFrom: String?)
    case blocked(MicrophoneProblem)
}

struct MicrophoneDevice: Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String

    static func inputs() -> [Self] {
        inputEntries().map { Self(id: $0.id, uid: $0.uid, name: $0.name) }
    }

    /// Alle Geräte mit Eingangs-Streams (ID, UID, Name), nach Namen sortiert. Fragt nur Eigenschaften ab, öffnet kein Gerät.
    private static func inputEntries() -> [(id: AudioDeviceID, uid: String, name: String)] {
        var devices = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &devices, 0, nil, &bytes) == noErr, bytes > 0 else { return [] }
        var ids = Array(repeating: AudioDeviceID(0), count: Int(bytes) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &devices, 0, nil, &bytes, &ids) == noErr else { return [] }
        func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var value: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout.size(ofValue: value))
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
            return value?.takeRetainedValue() as String?
        }
        return ids.compactMap { id -> (id: AudioDeviceID, uid: String, name: String)? in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
            return (id, uid, name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Prüfung vor dem Aufnahmestart

    /// Dieselben Geräte wie `inputs()`, dazu Kanalzahl, Lebenszeichen, Stummschaltung und Bauart. Rein lesend.
    static func probeInputs() -> [InputDeviceFacts] {
        func uint32(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> UInt32? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectHasProperty(id, &address) else { return nil }
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
            return value
        }
        func inputChannels(_ id: AudioDeviceID) -> Int {
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<UInt32>.size) else { return 0 }
            let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { raw.deallocate() }
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
            let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
            return list.reduce(0) { $0 + Int($1.mNumberChannels) }
        }
        return inputEntries().map { entry in
            InputDeviceFacts(id: entry.id, uid: entry.uid, name: entry.name, inputChannels: inputChannels(entry.id),
                             // Fehlt das Lebenszeichen als Eigenschaft, gilt das Gerät als vorhanden (es steht in der Geräteliste).
                             alive: uint32(entry.id, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal).map { $0 != 0 } ?? true,
                             inputMuted: uint32(entry.id, kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput).map { $0 != 0 },
                             builtIn: uint32(entry.id, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal) == kAudioDeviceTransportTypeBuiltIn)
        }
    }

    /// Standard-Eingang des Systems; nil, wenn es keinen gibt.
    static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// Deckel-Zustand des MacBooks (`IOPMrootDomain` -> `AppleClamshellState`); nil auf Macs ohne Deckel. Rein lesend.
    static func isClamshellClosed() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        guard let value = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
        return value as? Bool
    }

    /// Prüfung vor dem Aufnahmestart am echten System: Geräteliste, Standard-Eingang und Deckel. Öffnet kein Gerät.
    /// `selectedName`: gemerkter Name des gewählten Mikrofons für den Ersatz-Hinweis, falls es gerade nicht angeschlossen ist.
    static func livePreflight(selectedUID: String, selectedName: String = "") -> MicrophonePreflight {
        preflight(selectedUID: selectedUID, devices: probeInputs(), defaultInputID: defaultInputDeviceID(), lidClosed: isClamshellClosed(),
                  selectedName: selectedName)
    }

    /// Bezeichnung im Ersatz-Hinweis, wenn weder die Geräteliste noch ein gemerkter Name das gewählte Mikrofon benennt
    /// (wie in den Einstellungen: „Mikrofon (nicht angeschlossen · Systemstandard)“).
    static var unknownSelectionName: String { L10n.t("Mikrofon") }

    /// Entscheidet ohne Gerätezugriff, ob eine Aufnahme sinnvoll starten kann.
    /// 1. Nutzbar ist ein Gerät mit Eingangs-Kanälen, das lebt.
    /// 2. Ziel ist das gewählte Gerät, falls nutzbar, sonst der nutzbare Standard-Eingang (dann `fallbackFrom`).
    /// 3. Ohne Ziel: `lidClosed` bei geschlossenem Deckel, sonst `noDevice`.
    /// 4. Eingebautes Ziel bei geschlossenem Deckel: `lidClosed`. Ausnahme: das eingebaute Mikrofon war fest gewählt und
    ///    der Standard-Eingang ist ein anderes nutzbares Gerät, dann nimmt dieses auf (`fallbackFrom`).
    /// 5. Stumm geschaltetes Ziel: `muted`.
    /// 6. Sonst `ok`.
    /// `fallbackFrom` nennt das gewählte Mikrofon: Name aus der Geräteliste, sonst `selectedName`, sonst `unknownSelectionName`.
    static func preflight(selectedUID: String, devices: [InputDeviceFacts], defaultInputID: AudioDeviceID?, lidClosed: Bool?,
                          selectedName: String = "") -> MicrophonePreflight {
        func usable(_ device: InputDeviceFacts) -> Bool { device.inputChannels > 0 && device.alive }
        let closed = lidClosed == true
        let selected = selectedUID.isEmpty ? nil : devices.first { $0.uid == selectedUID }
        let standard = defaultInputID.flatMap { id in devices.first { $0.id == id && usable($0) } }
        var target: InputDeviceFacts
        var fallbackFrom: String?
        if let selected, usable(selected) {
            target = selected
        } else if let standard {
            target = standard
            if !selectedUID.isEmpty { fallbackFrom = selected?.name ?? (selectedName.isEmpty ? unknownSelectionName : selectedName) }
        } else {
            return .blocked(closed ? .lidClosed : .noDevice)
        }
        if target.builtIn && closed {
            guard let selected, selected.id == target.id, let standard, standard.id != target.id, !standard.builtIn else { return .blocked(.lidClosed) }
            fallbackFrom = selected.name
            target = standard
        }
        if target.inputMuted == true { return .blocked(.muted(target.name)) }
        return .ok(fallbackFrom: fallbackFrom)
    }

    enum Route { case system, selected, missing, bindingFailed }

    /// `preferSystemDefault`: die Prüfung vor dem Start hat entschieden, dass der Systemstandard statt des gewählten Geräts
    /// aufnimmt (gewähltes Gerät vorhanden, aber nicht nutzbar). Dann wird nichts aufgelistet und nichts gebunden.
    static func route(uid: String, preferSystemDefault: Bool = false, devices: () -> [Self], bind: (Self) -> Bool) -> Route {
        guard !uid.isEmpty else { return .system }
        guard !preferSystemDefault else { return .missing }
        guard let device = devices().first(where: { $0.uid == uid }) else { return .missing }
        return bind(device) ? .selected : .bindingFailed
    }
}

/// Meldet Änderungen von CoreAudio-Eigenschaften auf dem Main-Thread, bis `removeAll()` läuft.
///
/// Bewusst nicht über `AudioObjectAddPropertyListenerBlock`: Swift reicht bei An- und Abmeldung verschiedene Blockinstanzen
/// weiter. Die Abmeldung meldet dann Erfolg, CoreAudio behält den Block aber für immer. Eine C-Funktion ist beide Male
/// dieselbe. CoreAudio kennt dazu nur eine nie wiederverwendete Nummer statt einer Adresse, eine verspätete Meldung findet
/// nach der Abmeldung also nichts mehr und kann auf nichts Freigegebenes zugreifen.
final class AudioPropertyObserver {
    private static let lock = NSLock()
    private static var handlers: [Int: () -> Void] = [:]
    private static var lastNumber = 0

    private static let listener: AudioObjectPropertyListenerProc = { _, _, _, context in
        let number = Int(bitPattern: context)
        DispatchQueue.main.async { AudioPropertyObserver.handler(number)?() }
        return noErr
    }

    /// Zahl der angemeldeten Beobachter (für Prüfwerkzeuge).
    static var activeCount: Int { lock.lock(); defer { lock.unlock() }; return handlers.count }

    private let number: Int
    private var observed: [(object: AudioObjectID, address: AudioObjectPropertyAddress)] = []

    init(_ handler: @escaping () -> Void) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        Self.lastNumber += 1
        number = Self.lastNumber
        Self.handlers[number] = handler
    }

    deinit { removeAll() }

    private static func handler(_ number: Int) -> (() -> Void)? {
        lock.lock(); defer { lock.unlock() }
        return handlers[number]
    }

    @discardableResult
    func observe(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectAddPropertyListener(object, &address, Self.listener, UnsafeMutableRawPointer(bitPattern: number)) == noErr else { return false }
        observed.append((object, address))
        return true
    }

    /// Erst bei CoreAudio abmelden, dann den Empfänger lösen. Danach wird nichts mehr zugestellt.
    func removeAll() {
        for var entry in observed {
            AudioObjectRemovePropertyListener(entry.object, &entry.address, Self.listener, UnsafeMutableRawPointer(bitPattern: number))
        }
        observed.removeAll()
        // Der Empfänger wird erst nach der Sperre freigegeben, sein Abbau darf hier wieder hereinrufen.
        Self.lock.lock()
        let released = Self.handlers.removeValue(forKey: number)
        Self.lock.unlock()
        withExtendedLifetime(released) {}
    }
}

/// Reiner Mikrofon-Eingang über eine eigene AUHAL-Unit: Eingang an, Ausgang aus, genau ein Gerät.
///
/// Warum keine AVAudioEngine: Schon ihr `inputNode` fasst Standard-Eingang und Standard-Ausgang zu einem gemeinsamen
/// Aggregat zusammen, auch wenn nur aufgenommen wird. Jede Aufnahme startet und stoppt dann die Lautsprecher mit; bei
/// Bluetooth reißt das den A2DP-Strom genau am Aufnahmeende ab (hörbares Knacken). Ein nachträglich gesetztes Gerät ändert
/// daran nichts und lässt die Engine bei abweichender Ausgangsrate ohne Samples neu starten.
///
/// Der IO-Thread kopiert nur in einen Ringpuffer. Die Auswertung läuft auf einer eigenen Queue in Paketen fester Länge.
final class MicrophoneInput {
    enum Failure: Error, CustomStringConvertible {
        case noInput
        case status(String, OSStatus)
        var description: String {
            switch self {
            case .noInput: return "kein Eingangskanal"
            case .status(let step, let code): return "\(step) (\(code))"
            }
        }
    }

    let device: AudioDeviceID
    let sampleRate: Double
    /// Gerät weg, Abtastrate geändert oder (nur beim Systemstandard) anderer Standard-Eingang. Kommt auf dem Main-Thread.
    var onConfigurationChange: (() -> Void)?

    private static let maxFrames: UInt32 = 4096
    private let unit: AudioUnit
    private let followsDefault: Bool
    private let nominalRate: Double?
    private var stopped = false
    private var observer: AudioPropertyObserver?

    // IO-Thread: vorab angelegter Zielpuffer.
    private let scratch: UnsafeMutablePointer<Float>
    private let bufferList: UnsafeMutablePointer<AudioBufferList>
    // Ringpuffer (2 s), nur unter `ringLock`. Gehalten wird die Sperre jeweils nur für eine Kopie.
    private let ringLock: UnsafeMutablePointer<os_unfair_lock>
    private let ring: UnsafeMutablePointer<Float>
    private let ringSize: Int
    private var ringStart = 0, ringCount = 0
    // Auswertung (nur auf `queue`).
    private let queue = DispatchQueue(label: "com.m01n.superbubble.mikrofon", qos: .userInteractive)
    private let wake: DispatchSourceUserDataAdd
    private let packet: AVAudioPCMBuffer
    private let packetFrames: Int
    private var handler: ((AVAudioPCMBuffer) -> Void)?

    /// Bereitet das Gerät vor, ohne es zu starten. `followsDefault`: bei einem Wechsel des Standard-Eingangs melden.
    init(device: AudioDeviceID, followsDefault: Bool) throws {
        let nominal = Self.nominalSampleRate(device)
        let opened = try Self.openUnit(device)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: opened.sampleRate, channels: 1, interleaved: false),
              let packet = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AudioCapture.tapBufferSize(for: opened.sampleRate)) else {
            AudioComponentInstanceDispose(opened.unit)
            throw Failure.noInput
        }
        self.device = device
        self.followsDefault = followsDefault
        nominalRate = nominal
        unit = opened.unit
        sampleRate = opened.sampleRate
        self.packet = packet
        packetFrames = Int(packet.frameCapacity)
        ringSize = max(Int(opened.sampleRate * 2), Int(Self.maxFrames) * 4)
        ring = .allocate(capacity: ringSize)
        scratch = .allocate(capacity: Int(Self.maxFrames))
        bufferList = .allocate(capacity: 1)
        bufferList.initialize(to: AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil)))
        ringLock = .allocate(capacity: 1)
        ringLock.initialize(to: os_unfair_lock())
        wake = DispatchSource.makeUserDataAddSource(queue: queue)
        wake.setEventHandler { [weak self] in self?.deliver(all: false) }
        wake.resume()

        // Ab hier räumt `deinit` bei einem Fehler auf.
        var callback = AURenderCallbackStruct(inputProc: { context, flags, time, _, frames, _ in
            Unmanaged<MicrophoneInput>.fromOpaque(context).takeUnretainedValue().receive(flags, time, frames)
        }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        try Self.check("Eingangs-Callback", AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                                                                &callback, UInt32(MemoryLayout.size(ofValue: callback))))
        try Self.check("Initialisierung", AudioUnitInitialize(unit))
    }

    deinit {
        shutDownUnit()
        wake.cancel()
        ring.deallocate(); scratch.deallocate(); bufferList.deallocate(); ringLock.deallocate()
    }

    /// Startet die Aufnahme. `handler` bekommt auf einer eigenen Queue Pakete von `AudioCapture.tapBufferSize` Frames
    /// (das letzte beim Stopp darf kürzer sein). Der Puffer gilt nur während des Aufrufs.
    func start(_ handler: @escaping (AVAudioPCMBuffer) -> Void) throws {
        queue.sync { self.handler = handler }
        observeDevice()
        try Self.check("Start", AudioOutputUnitStart(unit))
    }

    /// Hält das Gerät an und übergibt alles bis dahin Aufgenommene noch an `handler`. Danach kommt nichts mehr.
    func stop() {
        shutDownUnit()
        queue.sync {
            deliver(all: true)
            handler = nil
        }
    }

    /// Reihenfolge ist Pflicht: erst stoppen, dann Callback und Unit abbauen. Andersherum läuft der CoreAudio-IO-Thread
    /// noch in einen bereits gelöschten Callback (Absturz in AUHAL::AUIOProc).
    private func shutDownUnit() {
        guard !stopped else { return }
        stopped = true
        observer?.removeAll()
        observer = nil
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    // MARK: Aufbau

    private static func check(_ step: String, _ status: OSStatus) throws {
        guard status == noErr else { throw Failure.status(step, status) }
    }

    private static func openUnit(_ device: AudioDeviceID) throws -> (unit: AudioUnit, sampleRate: Double) {
        var description = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                                    componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        var instance: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &description) else { throw Failure.status("AUHAL", kAudioUnitErr_NoConnection) }
        try check("AUHAL", AudioComponentInstanceNew(component, &instance))
        guard let unit = instance else { throw Failure.status("AUHAL", kAudioUnitErr_NoConnection) }
        do {
            func set<T>(_ step: String, _ property: AudioUnitPropertyID, _ scope: AudioUnitScope, _ element: AudioUnitElement, _ value: T) throws {
                try check(step, withUnsafeBytes(of: value) {
                    AudioUnitSetProperty(unit, property, scope, element, $0.baseAddress, UInt32($0.count))
                })
            }
            // Element 1 ist der Eingang, Element 0 der Ausgang. Ein- und ausschalten geht nur vor der Gerätewahl.
            try set("Eingang an", kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1))
            try set("Ausgang aus", kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0))
            try set("Eingabegerät", kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device)
            var hardware = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check("Geräteformat", AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware, &size))
            guard hardware.mChannelsPerFrame > 0, hardware.mSampleRate > 0 else { throw Failure.noInput }
            // Ausgewertet wird der erste Kanal, in der Rate des Geräts (AUHAL wandelt Eingangsraten nicht um).
            try set("Aufnahmeformat", kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, AudioStreamBasicDescription(
                mSampleRate: hardware.mSampleRate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0))
            if hardware.mChannelsPerFrame > 1 {
                try set("Kanalwahl", kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 1, Int32(0))
            }
            try set("Puffergröße", kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, maxFrames)
            return (unit, hardware.mSampleRate)
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
    }

    // MARK: IO-Thread

    /// Läuft im Echtzeit-Kontext: nur rendern, kopieren, wecken.
    private func receive(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ time: UnsafePointer<AudioTimeStamp>, _ frames: UInt32) -> OSStatus {
        guard frames <= Self.maxFrames else { return kAudioUnitErr_TooManyFramesToProcess }
        bufferList.pointee.mBuffers.mData = UnsafeMutableRawPointer(scratch)
        bufferList.pointee.mBuffers.mDataByteSize = frames * 4
        let status = AudioUnitRender(unit, flags, time, 1, frames, bufferList)
        guard status == noErr else { return status }
        os_unfair_lock_lock(ringLock)
        // Läuft der Ring voll (Auswertung hängt 2 s), entfällt der Überschuss statt ungelesener Samples.
        let count = min(Int(frames), ringSize - ringCount)
        let end = (ringStart + ringCount) % ringSize, head = min(count, ringSize - end)
        ring.advanced(by: end).update(from: scratch, count: head)
        ring.update(from: scratch.advanced(by: head), count: count - head)
        ringCount += count
        os_unfair_lock_unlock(ringLock)
        wake.add(data: 1)
        return noErr
    }

    // MARK: Auswertung

    /// Übergibt volle Pakete, mit `all` auch den angebrochenen Rest. Nur auf `queue`.
    private func deliver(all: Bool) {
        guard let handler, let target = packet.floatChannelData?[0] else { return }
        while true {
            os_unfair_lock_lock(ringLock)
            let count = min(ringCount, packetFrames)
            guard count == packetFrames || (all && count > 0) else { os_unfair_lock_unlock(ringLock); return }
            let head = min(count, ringSize - ringStart)
            target.update(from: ring.advanced(by: ringStart), count: head)
            target.advanced(by: head).update(from: ring, count: count - head)
            ringStart = (ringStart + count) % ringSize
            ringCount -= count
            os_unfair_lock_unlock(ringLock)
            packet.frameLength = AVAudioFrameCount(count)
            handler(packet)
        }
    }

    // MARK: Geräteänderungen

    private func observeDevice() {
        let observer = AudioPropertyObserver { [weak self] in self?.deviceChanged() }
        observer.observe(device, kAudioDevicePropertyDeviceIsAlive)
        observer.observe(device, kAudioDevicePropertyNominalSampleRate)
        if followsDefault { observer.observe(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice) }
        self.observer = observer
    }

    /// CoreAudio meldet auch Änderungen ohne neuen Wert. Weitergegeben wird nur, was die laufende Aufnahme betrifft.
    private func deviceChanged() {
        guard !stopped else { return }
        let otherDefault = followsDefault && MicrophoneDevice.defaultInputDeviceID().map { $0 != device } ?? false
        if otherDefault || !Self.isAlive(device) || Self.nominalSampleRate(device) != nominalRate { onConfigurationChange?() }
    }

    private static func isAlive(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &alive) == noErr && alive != 0
    }

    private static func nominalSampleRate(_ device: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr ? rate : nil
    }
}

/// Mikrofon-Aufnahme für das Lab. Port des CoreAudio-Taps aus dem Original (`startAudioTap`), aber:
/// der `MicrophoneInput` existiert und läuft NUR zwischen `start()` und `stop()` – nicht den ganzen Tag.
/// Gerätewechsel-/Aussetzer-Recovery gibt es nur während einer laufenden Aufnahme und nur begrenzt oft.
final class AudioCapture {
    struct Result {
        let samples16k: [Int16]
        let maxRMS: Float
        /// Zeit vom Start-Wunsch bis zum ersten gelieferten Audiopuffer. Alles davor wurde NICHT aufgenommen.
        let startLatencyMs: Double?
        let restarts: Int
        /// Schrei-Fenster (Sekunden auf der Zeitachse von `samples16k`) aus `ShoutTracker`: Einstieg über die Wut-Hüllkurve
        /// der Figur (`shoutTimelineLevel`), Halten mit Hysterese bis zu normaler Rede. Grundlage der abschnittsweisen Großschreibung.
        var shoutIntervals: [ClosedRange<Double>] = []
    }

    enum CaptureError: Error, CustomStringConvertible {
        case noInputDevice
        case engineStart(String)
        var description: String {
            switch self {
            case .noInputDevice: return L10n.t("Kein Mikrofon-Eingang verfügbar")
            case .engineStart(let m): return L10n.f("Audio-Engine startet nicht: %@", m)
            }
        }
    }

    final class Resampler {
        private let inputFormat: AVAudioFormat
        private let outputFormat: AVAudioFormat
        private let converter: AVAudioConverter

        init?(inputSampleRate: Double) {
            guard inputSampleRate > 0,
                  let inFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputSampleRate, channels: 1, interleaved: false),
                  let outFmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000.0, channels: 1, interleaved: true),
                  let conv = AVAudioConverter(from: inFmt, to: outFmt) else {
                return nil
            }
            conv.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            inputFormat = inFmt
            outputFormat = outFmt
            converter = conv
        }

        func process(samples: UnsafePointer<Float>, frameCount: Int) -> [Int16]? {
            guard frameCount > 0 else { return [] }
            guard let inBuf = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frameCount)),
                  let inData = inBuf.floatChannelData?[0] else { return nil }
            inBuf.frameLength = AVAudioFrameCount(frameCount)
            inData.update(from: samples, count: frameCount)

            let outCap = AVAudioFrameCount(ceil(Double(frameCount) * 16000.0 / inputFormat.sampleRate)) + 64
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outCap) else { return nil }

            var error: NSError?
            var provided = false
            let status = converter.convert(to: outBuf, error: &error) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return inBuf
            }
            guard error == nil, (status == .haveData || status == .inputRanDry) else { return nil }
            let count = Int(outBuf.frameLength)
            guard count > 0, let outPtr = outBuf.int16ChannelData?[0] else { return [] }
            return Array(UnsafeBufferPointer(start: outPtr, count: count))
        }

        /// Erst am Ende des Streams darf der Filter seine gepufferten Samples ausgeben.
        func flush() -> [Int16] {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 4096) else { return [] }
            var tail: [Int16] = []
            // Auch bei unerwartet fortlaufender Ausgabe die Sperre nur begrenzt halten.
            for _ in 0..<8 {
                buffer.frameLength = 0
                var error: NSError?
                let status = converter.convert(to: buffer, error: &error) { _, inputStatus in
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                guard error == nil, status != .error, buffer.frameLength > 0,
                      let data = buffer.int16ChannelData?[0] else { break }
                tail.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
                if status == .endOfStream { break }
            }
            return tail
        }
    }

    static let maxRestarts = 3
    /// Totes Signal: ein Puffer mit RMS bis zu diesem Wert (−120 dBFS) gilt als digitale Stille. Ein echtes Mikrofon rauscht
    /// auch im stillen Raum um Größenordnungen darüber (Grundrauschen ab etwa 1e-4).
    static let deadSignalRMSThreshold: Float = 1e-6
    /// So lange muss die digitale Stille am Stück anhalten (Sekunden Audio), bevor `onSilentInput` meldet.
    static let deadSignalHoldSeconds: Double = 1.5
    /// Nur für Prüfwerkzeuge: Zahl der Stillemeldungen, die verworfen wurden, weil vor der Zustellung wieder Signal kam.
    private(set) var staleSilentReports = 0

    private var input: MicrophoneInput?
    private var watchdog: DispatchSourceTimer?
    private var restarts = 0
    private var startRequested: CFTimeInterval = 0

    // Von der Auswertungs-Queue geschrieben, vom Main-Thread gelesen -> immer unter `lock`.
    private let lock = NSLock()
    private var samples: [Int16] = []
    private var fastEnv: Float = 0, slowEnv: Float = 0, pitchTilt: Float = 0
    // Ausdruck (neu): ungeklemmte Lautheit für Wut/Schreien, Leise-Anteil für Flüstern. Alles sanft geglättet.
    private var loudEnv: Float = 0, loudHold: Float = 0, angerEnv: Float = 0
    private var softHold: Float = 0, whisperEnv: Float = 0
    private var maxRMS: Float = 0
    private var resampleAccum = 0.0
    private var resampler: Resampler?
    private var lastBufferTime: CFTimeInterval = 0
    private var firstBufferLatencyMs: Double?
    // Totes Signal (unter `lock`): digitale Stille am Stück in Sekunden Audio und die Nummer der Aufnahme (start()/stop()
    // zählen weiter, damit eine verspätete Meldung nie die nächste Aufnahme trifft). Jede Stillephase wird höchstens
    // einmal gemeldet: `deadSignalReported` gilt für die laufende Phase, `silentEpisode` zählt mit jedem Signal weiter, das
    // eine gemeldete Phase beendet (eine Meldung, die noch auf den Main-Thread wartet, ist damit veraltet), und
    // `silentReportDelivered` sagt, ob die Meldung der laufenden Phase zugestellt wurde (nur dann folgt die Entwarnung).
    private var deadSignalSeconds = 0.0
    private var deadSignalReported = false
    private var silentEpisode = 0
    private var silentReportDelivered = false
    private var captureSession = 0
    // Schrei-Zeitachse (unter `lock`, Sekunden auf der 16-kHz-Achse).
    private var shoutTracker = ShoutTracker()
    // Freie 3D-Stile: eigener, additiver Stimm-Kanal (unter `lock`, siehe `FreeVoiceChannel`). Berührt keine bestehende Kennlinie.
    // Eine Instanz je Aufnahme-Objekt: FFT-Setups und Arbeitspuffer entstehen einmal, `reset()` leert sie bei start()/stop().
    private let freeVoice = FreeVoiceChannel()
    // Gleichmäßiges Grundrauschen (Lüfter), nur für die Figur (unter `lock`, siehe `NoiseFloorTracker`).
    private var noiseFloor = NoiseFloorTracker()

    /// Ab diesem Wert der Wut-Hüllkurve beginnt ein Schrei-Fenster (die Figur zeigt dort schon Schrei-Mund und Wut-Symbol);
    /// wie lange es offen bleibt, entscheidet `ShoutTracker`.
    static let shoutTimelineLevel: Float = 0.45

    /// Wird auf dem Main-Thread aufgerufen, wenn die Aufnahme nicht mehr zu retten ist.
    var onFailure: ((String) -> Void)?
    /// Wird einmal pro Aufnahme auf dem Main-Thread aufgerufen, sobald das Mikrofon wirklich Daten liefert.
    /// Erst dann signalisiert die App "bereit" – alles ab diesem Moment ist aufgenommen.
    var onFirstBuffer: (() -> Void)?
    /// Wird je Stillephase höchstens einmal auf dem Main-Thread aufgerufen, sobald das Mikrofon `deadSignalHoldSeconds` am
    /// Stück nur digitale Stille geliefert hat. Der Wert sagt, ob es davor in dieser Aufnahme schon ein Signal gab. Kam vor
    /// der Zustellung wieder ein Signal, entfällt der Aufruf. Die Aufnahme läuft dabei unverändert weiter.
    var onSilentInput: ((Bool) -> Void)?
    /// Wird einmal auf dem Main-Thread aufgerufen, sobald nach einer zugestellten Stillemeldung wieder ein Signal kommt.
    /// Danach kann eine neue Stillephase erneut gemeldet werden.
    var onSignalRecovered: (() -> Void)?
    /// Nur für Prüfwerkzeuge: ersetzt in `start()` das Öffnen der Audio-Engine (kein Gerät, kein Wächter). Im Betrieb nil.
    var startOverrideForTest: (() throws -> Void)?
    /// Beobachtet im gerätelosen Test den abgeschlossenen Stopp.
    var onStopForTest: (() -> Void)?
    /// Für die nächste Aufnahme den Systemstandard statt des gewählten Mikrofons nehmen. Setzt der Diktier-Ablauf vor
    /// jedem `start()` aus dem Ergebnis der Prüfung (`MicrophonePreflight.ok(fallbackFrom:)`).
    var preferSystemDefault = false

    var isRunning: Bool { input != nil }
    var watchdogActive: Bool { watchdog != nil }

    /// Pegel für die Figur: level, syllable, tilt (Formeln wie im Original-UI-Timer) plus die Ausdruckswerte
    /// `anger` (0 bei normalem Sprechen, bis 1 bei lautem, zornigem Sprechen/Schreien) und `whisper` (anhaltend sehr leise).
    func levels() -> (level: Double, syllable: Double, tilt: Double, anger: Double, whisper: Double) {
        lock.lock(); defer { lock.unlock() }
        let syl = min(1.0, max(0.0, (fastEnv - slowEnv * 0.5) * 2.0 + fastEnv * 0.65))
        return (Double(fastEnv), Double(syl), Double(pitchTilt), Double(angerEnv), Double(whisperEnv))
    }

    /// Freie 3D-Stile: ungeklemmte Lautheit, Klangfarbe (6 Sprachbänder, Schwerpunkt, Flachheit, Flux, Stimmhöhe, Vokal-Form),
    /// flinkes Flüstern, Silbe/Phrase (additiver Kanal, `levels()` bleibt unverändert).
    /// `anger` ist die bestehende Wut-Hüllkurve (nur gelesen). Allokationsfrei, unter `lock`.
    func freeVoiceSignals() -> FreeVoiceSignals {
        lock.lock(); defer { lock.unlock() }
        var s = freeVoice.signals
        s.anger = angerEnv.isFinite ? Double(min(1, max(0, angerEnv))) : 0
        return s
    }

    // MARK: Ausdrucks-Kennwerte (Wut / Flüstern)

    /// RMS-Schwellen (Rohpegel 0…1, ungeklemmt). Normales Sprechen liegt am eingebauten Mikrofon deutlich unter `shoutLow`;
    /// erst lautes, anhaltendes Sprechen bzw. Schreien erreicht `shoutHigh`.
    static let shoutLow: Float = 0.11, shoutHigh: Float = 0.27, shoutHoldLevel: Float = 0.10
    /// Zuschlag auf den Pegel bei leisem Sprechen (siehe analyze): RMS 0,007 -> 0,19 + 0,16 statt 0,19.
    static let quietBoost: Float = 0.16
    /// Flüstern: Sprache knapp über dem Noise-Gate (0,003), aber ohne laute Spitzen.
    static let whisperLow: Float = 0.0042, whisperHigh: Float = 0.022, whisperBreak: Float = 0.032

    @inline(__always) private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// Ein Audiopuffer (Dauer `dt` s): aktualisiert `angerEnv` (aus dem Rohpegel `rms`) und `whisperEnv` (aus `voice`, dem vom
    /// Grundrauschen bereinigten Pegel). Nur unter `lock` aufrufen.
    private func updateExpression(rms: Float, voice: Float, hfRatio: Float, dt: Float) {
        guard rms.isFinite, voice.isFinite, hfRatio.isFinite, dt.isFinite, dt > 0 else { return }
        // Lautheit: schneller Anstieg, langsames Abklingen (ungeklemmt, damit Schreien nicht in der Sättigung verschwindet).
        let atk = 1 - expf(-dt / 0.035), rel = 1 - expf(-dt / 0.22)
        loudEnv += (rms - loudEnv) * (rms > loudEnv ? atk : rel)
        // Anhaltende Lautstärke: ~0,3 s laut füllt, ~0,9 s Ruhe leert.
        if rms > AudioCapture.shoutHoldLevel { loudHold = min(1, loudHold + dt / 0.30) } else { loudHold = max(0, loudHold - dt / 0.90) }
        // Schärfe/Höhenanteil: gepresste, zornige Stimme hat mehr Obertöne -> senkt die Schwelle etwas und verstärkt.
        let sharp = AudioCapture.smooth(0.22, 0.62, hfRatio)
        let loud = AudioCapture.smooth(AudioCapture.shoutLow - 0.02 * sharp, AudioCapture.shoutHigh - 0.04 * sharp, loudEnv)
        let angerRaw = min(1, loud * (0.40 + 0.60 * loudHold) * (0.90 + 0.30 * sharp))
        let aAtk = 1 - expf(-dt / 0.07), aRel = 1 - expf(-dt / 0.35)
        angerEnv += (angerRaw - angerEnv) * (angerRaw > angerEnv ? aAtk : aRel)
        if angerEnv < 0.002 { angerEnv = 0 }

        // Flüstern: leise Aktivität füllt langsam, laute Spitzen leeren schnell, Pausen halten den Wert (Wortlücken).
        if voice >= AudioCapture.whisperBreak {
            softHold = max(0, softHold - dt / 0.12)
        } else if voice >= AudioCapture.whisperLow && voice <= AudioCapture.whisperHigh {
            softHold = min(1, softHold + dt / 0.70 * (0.75 + 0.25 * sharp))
        } else if voice > AudioCapture.whisperHigh {
            softHold = max(0, softHold - dt / 0.45)
        } else {
            softHold = max(0, softHold - dt / 4.0)
        }
        let wTarget = AudioCapture.smooth(0.35, 0.85, softHold)
        whisperEnv += (wTarget - whisperEnv) * (1 - expf(-dt / 0.25))
        if whisperEnv < 0.002 { whisperEnv = 0 }
        if !(loudEnv.isFinite && loudHold.isFinite && angerEnv.isFinite && softHold.isFinite && whisperEnv.isFinite) {
            loudEnv = 0; loudHold = 0; angerEnv = 0; softHold = 0; whisperEnv = 0
        }
    }

    func start() throws {
        precondition(Thread.isMainThread)
        stopEngine()
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        fastEnv = 0; slowEnv = 0; pitchTilt = 0; maxRMS = 0
        loudEnv = 0; loudHold = 0; angerEnv = 0; softHold = 0; whisperEnv = 0
        shoutTracker = ShoutTracker()
        freeVoice.reset()
        noiseFloor = NoiseFloorTracker()
        resampleAccum = 0
        lastBufferTime = 0
        firstBufferLatencyMs = nil
        resetDeadSignal()
        lock.unlock()
        restarts = 0
        startRequested = CACurrentMediaTime()
        if let startOverride = startOverrideForTest {
            try startOverride()
            return
        }
        try startEngine()

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.watchdogTick() }
        timer.resume()
        watchdog = timer
    }

    /// Beendet die Aufnahme, gibt Engine/Tap/Beobachter frei und liefert die 16-kHz-Samples.
    func stop() -> Result {
        precondition(Thread.isMainThread)
        stopEngine()
        watchdog?.cancel()
        watchdog = nil
        lock.lock()
        var result = Result(samples16k: samples, maxRMS: maxRMS, startLatencyMs: firstBufferLatencyMs, restarts: restarts)
        result.shoutIntervals = currentShoutIntervals()
        samples.removeAll()
        shoutTracker = ShoutTracker()
        fastEnv = 0; slowEnv = 0; pitchTilt = 0
        loudEnv = 0; loudHold = 0; angerEnv = 0; softHold = 0; whisperEnv = 0
        freeVoice.reset()
        noiseFloor = NoiseFloorTracker()
        resetDeadSignal()
        lock.unlock()
        onStopForTest?()
        return result
    }

    /// Stille-Überwachung für eine neue bzw. beendete Aufnahme zurücksetzen. Nur unter `lock` aufrufen.
    private func resetDeadSignal() {
        deadSignalSeconds = 0; deadSignalReported = false; silentReportDelivered = false
        silentEpisode += 1; captureSession += 1
    }

    var microphoneUID: () -> String = { "" }
    /// Gemerkter Name des gewählten Mikrofons (leer = unbekannt). Nur für den Ersatz-Hinweis, wenn das Gerät fehlt.
    var microphoneName: () -> String = { "" }
    private(set) var microphoneRoute = MicrophoneDevice.Route.system

    var fallbackNotice: String? {
        switch microphoneRoute {
        case .missing: return L10n.t("Mikrofon nicht angeschlossen. Systemstandard wird verwendet.")
        case .bindingFailed: return L10n.t("Mikrofon konnte nicht aktiviert werden. Systemstandard wird verwendet.")
        default: return nil
        }
    }

    private func startEngine() throws {
        var selected: MicrophoneInput?
        microphoneRoute = MicrophoneDevice.route(uid: microphoneUID(), preferSystemDefault: preferSystemDefault, devices: MicrophoneDevice.inputs) { device in
            selected = try? MicrophoneInput(device: device.id, followsDefault: false)
            return selected != nil
        }
        let input: MicrophoneInput
        if let selected {
            input = selected
        } else {
            // Systemstandard: ebenfalls gezielt nur das Eingabegerät, nie zusammen mit dem Standard-Ausgang.
            guard let standard = MicrophoneDevice.defaultInputDeviceID() else { throw CaptureError.noInputDevice }
            do {
                input = try MicrophoneInput(device: standard, followsDefault: true)
            } catch MicrophoneInput.Failure.noInput {
                throw CaptureError.noInputDevice
            } catch {
                throw CaptureError.engineStart("\(error)")
            }
        }
        let inSampleRate = input.sampleRate
        lock.lock()
        resampler = Resampler(inputSampleRate: inSampleRate)
        lock.unlock()
        input.onConfigurationChange = { [weak self] in
            self?.restart(reason: L10n.t("Audio-Konfiguration geändert (Mikrofonwechsel)"))
        }
        do {
            try input.start { [weak self] buffer in self?.process(buffer: buffer, inSampleRate: inSampleRate) }
        } catch {
            input.stop()
            lock.lock()
            resampler = nil
            lock.unlock()
            throw CaptureError.engineStart("\(error)")
        }
        self.input = input
    }

    private func stopEngine() {
        // Übergibt vor der Rückkehr noch alles Aufgenommene an `process`, erst danach darf der Filterrest folgen.
        input?.stop()
        input = nil
        lock.lock()
        if let tail = resampler?.flush() { samples.append(contentsOf: tail) }
        resampler = nil
        lock.unlock()
    }

    private func restart(reason: String) {
        guard input != nil else { return }   // nur bei laufender Aufnahme
        restarts += 1
        if restarts > AudioCapture.maxRestarts {
            onFailure?(L10n.f("Mikrofon nach %d Neustarts weiter ohne Signal (%@)", AudioCapture.maxRestarts, reason))
            return
        }
        stopEngine()
        lock.lock()
        resampleAccum = 0
        lastBufferTime = CACurrentMediaTime()   // Schonfrist für den Watchdog
        lock.unlock()
        do {
            try startEngine()
        } catch {
            onFailure?("\(error)")
        }
    }

    private func watchdogTick() {
        guard input != nil else { return }
        let now = CACurrentMediaTime()
        lock.lock()
        let last = lastBufferTime
        lock.unlock()
        let reference = last > 0 ? last : startRequested
        if now - reference > 1.8 {
            restart(reason: L10n.t("seit 1,8 s keine Audiodaten"))
        }
    }

    // Auswertungs-Queue von `MicrophoneInput`
    private func process(buffer: AVAudioPCMBuffer, inSampleRate: Double) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let frameLength = Int(buffer.frameLength)
        if frameLength == 0 { return }
        // Ungültige Samples (NaN/Inf, z. B. bei Treiber-Aussetzern) würden RMS und alle fortgeschriebenen Hüllkurven
        // dauerhaft vergiften. Dann wird nur dieser Puffer bereinigt (ungültig -> 0); gültige Puffer bleiben unkopiert.
        var bad = false
        for i in 0..<frameLength where !channelData[i].isFinite { bad = true; break }
        if bad {
            let cleaned = (0..<frameLength).map { channelData[$0].isFinite ? channelData[$0] : 0 }
            cleaned.withUnsafeBufferPointer { analyze($0.baseAddress!, frameLength: frameLength, inSampleRate: inSampleRate) }
        } else {
            analyze(UnsafePointer(channelData), frameLength: frameLength, inSampleRate: inSampleRate)
        }
    }

    private func analyze(_ channelData: UnsafePointer<Float>, frameLength: Int, inSampleRate: Double) {
        let now = CACurrentMediaTime()

        var rms: Float = 0.0
        vDSP_rmsqv(channelData, 1, &rms, vDSP_Length(frameLength))

        var diffSum: Float = 0.0
        if frameLength > 1 {
            for i in 1..<frameLength {
                diffSum += abs(channelData[i] - channelData[i - 1])
            }
        }
        let hfRatio = diffSum / (Float(frameLength) * max(rms, 0.0001))
        let tilt = min(1.0, max(-1.0, (hfRatio - 0.35) * 1.8))

        // Tiefpassgefiltertes Resampling auf 16 kHz mono Int16 via AVAudioConverter (Fallback: nächster Nachbar).
        let ratio = inSampleRate / 16000.0
        var outChunk: [Int16] = []

        lock.lock()
        let isFirst = firstBufferLatencyMs == nil
        if isFirst { firstBufferLatencyMs = (now - startRequested) * 1000 }
        lastBufferTime = now
        // Pegel für die Figur: ohne gleichmäßiges Lüfterrauschen. Im ruhigen Raum exakt `rms`. Aufnahme, Schrei-Erkennung und
        // Stille-Überwachung arbeiten weiter mit dem Rohsignal.
        let voice = noiseFloor.process(channelData, frameLength: frameLength, sampleRate: inSampleRate, rms: rms,
                                       voiced: Float(freeVoice.signals.voiced))
        // Der bisherige Leise-Anteil war Rauschen, kein Flüstern. Leiseres Grundrauschen kann ihn nicht aufgebaut haben:
        // dann stammt er von der Stimme und bleibt über die Wortpause stehen.
        if noiseFloor.justLocked && noiseFloor.level >= AudioCapture.whisperLow { softHold = 0 }
        let gated = max(0.0, voice - 0.003)
        // LAB: leises Sprechen knapp über dem Noise-Gate sichtbar machen. Zur Original-Kennlinie kommt ein weicher Zuschlag,
        // der erst ab RMS 0,0035 einsetzt (bis 0,006 voll), ab 0,022 wieder ausläuft und ab 0,040 null ist. Stille und
        // Grundrauschen bis 0,0035 bleiben exakt wie bisher (bis 0,003 strikt 0), normales und lautes Sprechen unverändert.
        let quietBoost = AudioCapture.quietBoost * AudioCapture.smooth(0.0035, 0.006, voice) * (1 - AudioCapture.smooth(0.022, 0.040, voice))
        let norm = min(1.0, powf(gated * 24.0, 0.70) + quietBoost)
        fastEnv = fastEnv * 0.45 + norm * 0.55
        slowEnv = slowEnv * 0.82 + norm * 0.18
        pitchTilt = pitchTilt * 0.7 + tilt * 0.3
        updateExpression(rms: rms, voice: voice, hfRatio: hfRatio, dt: Float(Double(frameLength) / inSampleRate))
        // Letzte Sicherung: ein nicht endlicher Zustand darf nie stehen bleiben.
        if !(fastEnv.isFinite && slowEnv.isFinite && pitchTilt.isFinite) { fastEnv = 0; slowEnv = 0; pitchTilt = 0 }
        // Totes Signal: digitale Stille am Stück über die Audio-Dauer zählen, jedes echte Signal setzt zurück und beendet
        // die Stillephase (eine noch nicht zugestellte Meldung wird damit ungültig, eine zugestellte bekommt die Entwarnung).
        var silentReport: Bool?
        var signalRecovered = false
        if rms <= AudioCapture.deadSignalRMSThreshold {
            deadSignalSeconds += Double(frameLength) / inSampleRate
            if !deadSignalReported, deadSignalSeconds >= AudioCapture.deadSignalHoldSeconds - 1e-9 {
                deadSignalReported = true
                silentReport = maxRMS > AudioCapture.deadSignalRMSThreshold
            }
        } else {
            deadSignalSeconds = 0
            if deadSignalReported {
                deadSignalReported = false
                silentEpisode += 1
                signalRecovered = silentReportDelivered
                silentReportDelivered = false
            }
        }
        let session = captureSession, episode = silentEpisode
        if rms > maxRMS { maxRMS = rms }
        if let converted = resampler?.process(samples: channelData, frameCount: frameLength) {
            outChunk = converted
        } else {
            outChunk.reserveCapacity(Int(Double(frameLength) / ratio) + 4)
            var pos = resampleAccum
            while Int(pos) < frameLength {
                let clamped = max(-1.0, min(1.0, channelData[Int(pos)]))
                outChunk.append(Int16(clamped * 32767.0))
                pos += ratio
            }
            resampleAccum = pos - Double(frameLength)
        }
        samples.append(contentsOf: outChunk)
        // Schrei-Zeitachse: Zustand nach diesem Puffer gilt für sein Ende auf der 16-kHz-Achse.
        shoutTracker.feed(rms: rms, anger: angerEnv, end: Double(samples.count) / 16000.0, duration: Double(frameLength) / inSampleRate)
        // Freie 3D-Stile (additiv, nach allen bestehenden Hüllkurven; liest nur den Figur-Pegel und die Samples).
        freeVoice.process(channelData, frameLength: frameLength, sampleRate: inSampleRate, rms: voice)
        lock.unlock()
        if isFirst {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.input != nil else { return }
                self.onFirstBuffer?()
            }
        }
        if let hadSignalBefore = silentReport {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                let current = self.captureSession == session   // sonst: Aufnahme inzwischen beendet oder neu gestartet
                let stillSilent = current && self.silentEpisode == episode && self.deadSignalReported
                if stillSilent { self.silentReportDelivered = true } else if current { self.staleSilentReports += 1 }
                self.lock.unlock()
                guard stillSilent else { return }   // veraltet: vor der Zustellung kam wieder ein Signal
                self.onSilentInput?(hadSignalBefore)
            }
        }
        if signalRecovered {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                let current = self.captureSession == session
                self.lock.unlock()
                guard current else { return }
                self.onSignalRecovered?()
            }
        }
    }

    /// Schrei-Fenster bis jetzt (ein offenes Fenster endet wie bei langer Stille, siehe `ShoutTracker`). Nur unter `lock` aufrufen.
    private func currentShoutIntervals() -> [ClosedRange<Double>] {
        shoutTracker.intervals(until: Double(samples.count) / 16000.0)
    }

    /// Pufferlänge des Datei-Wegs: gleiche Dauer wie ein Mikrofon-Tap-Puffer (1024 Frames bei 48 kHz ≈ 21 ms), damit
    /// Ein- und Ausstieg der Schrei-Fenster live und aus der Datei auf dieselbe Zeitauflösung fallen.
    static let fileChunk16k = 341

    /// Angeforderte Tap-Puffergröße: bei jeder Abtastrate dieselbe Dauer wie 1024 Frames bei 48 kHz (≈ 21,3 ms), statt fest
    /// 1024 Frames (bei 16 kHz wären das 64 ms Wartezeit bis zum nächsten Snapshot). 48 kHz -> 1024, 44,1 kHz -> 941,
    /// 16 kHz -> 341 (= `fileChunk16k`); begrenzt auf 256…2048. Ungültige Raten -> 1024.
    static func tapBufferSize(for sampleRate: Double) -> AVAudioFrameCount {
        guard sampleRate.isFinite, sampleRate > 0 else { return 1024 }
        return AVAudioFrameCount(max(256, min(2048, Int((sampleRate * (1024.0 / 48000.0)).rounded()))))
    }

    /// Schrei-Fenster einer vorhandenen 16-kHz-Aufnahme: läuft in Puffern von Mikrofon-Tap-Dauer (`fileChunk16k`) durch
    /// dieselbe Verarbeitung wie das Mikrofon (ohne Engine, ohne Gerät). Für `--transkribiere` und Prüfwerkzeuge.
    static func shoutIntervals(samples16k: [Int16]) -> [ClosedRange<Double>] {
        let cap = AudioCapture()
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false) else { return [] }
        var i = 0
        while i < samples16k.count {
            let n = min(fileChunk16k, samples16k.count - i)
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)), let ch = buf.floatChannelData?[0] else { return [] }
            buf.frameLength = AVAudioFrameCount(n)
            for k in 0..<n { ch[k] = Float(samples16k[i + k]) / 32767.0 }
            cap.processForTest(buf)
            i += n
        }
        cap.lock.lock(); defer { cap.lock.unlock() }
        return cap.currentShoutIntervals()
    }

    /// 16-bit-PCM-Mono-WAV lesen (Datenblock suchen; nur für `--transkribiere` und Prüfwerkzeuge).
    static func readWAV16(_ url: URL) -> [Int16]? {
        guard let d = try? Data(contentsOf: url), d.count > 44 else { return nil }
        var pos = 12
        while pos + 8 <= d.count {
            let id = String(data: d[pos..<pos + 4], encoding: .ascii) ?? ""
            let size = Int(d[pos + 4]) | Int(d[pos + 5]) << 8 | Int(d[pos + 6]) << 16 | Int(d[pos + 7]) << 24
            if id == "data" {
                let end = min(d.count, pos + 8 + size)
                return stride(from: pos + 8, to: end - 1, by: 2).map { Int16(bitPattern: UInt16(d[$0]) | UInt16(d[$0 + 1]) << 8) }
            }
            pos += 8 + size + (size & 1)
        }
        return nil
    }

    /// Nur für Prüfwerkzeuge (`tools/ausdruckcheck`): einen Puffer so verarbeiten, als käme er vom Mikrofon.
    /// Startet keine Engine und fasst kein Gerät an.
    func processForTest(_ buffer: AVAudioPCMBuffer) {
        process(buffer: buffer, inSampleRate: buffer.format.sampleRate)
    }

    /// Nur für Prüfwerkzeuge: den produktiven `AVAudioConverter`-Resampler für eine Eingangsrate einsetzen (wie `startEngine`),
    /// ohne Engine oder Gerät. Ohne diesen Aufruf nutzt `processForTest` den Nächster-Nachbar-Rückfall. false = nicht verfügbar.
    @discardableResult
    func prepareResamplerForTest(inputSampleRate: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        resampler = Resampler(inputSampleRate: inputSampleRate)
        return resampler != nil
    }

    // MARK: WAV

    /// 16-bit-PCM-WAV (mono) schreiben – wie `writeWAV` im Original.
    static func writeWAV(samples: [Int16], sampleRate: UInt32, to url: URL) -> Bool {
        do {
            try wavData(samples: samples, sampleRate: sampleRate).write(to: url)
            return true
        } catch {
            NSLog("Superbubble: WAV schreiben fehlgeschlagen: \(error)")
            return false
        }
    }

    static func wavData(samples: [Int16], sampleRate: UInt32) -> Data {
        let dataSize = UInt32(samples.count) * 2
        var header = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value) { header.append(contentsOf: $0) } }
        header.append("RIFF".data(using: .ascii)!)
        append((36 + dataSize).littleEndian)
        header.append("WAVE".data(using: .ascii)!)
        header.append("fmt ".data(using: .ascii)!)
        append(UInt32(16).littleEndian)
        append(UInt16(1).littleEndian)
        append(UInt16(1).littleEndian)
        append(sampleRate.littleEndian)
        append((sampleRate * 2).littleEndian)
        append(UInt16(2).littleEndian)
        append(UInt16(16).littleEndian)
        header.append("data".data(using: .ascii)!)
        append(dataSize.littleEndian)
        var fileData = header
        samples.withUnsafeBufferPointer { ptr in
            fileData.append(UnsafeBufferPointer(start: UnsafeRawPointer(ptr.baseAddress)?.assumingMemoryBound(to: UInt8.self), count: Int(dataSize)))
        }
        return fileData
    }
}

/// Schrei-Zeitachse für die abschnittsweise Großschreibung: eine deterministische Zustandsmaschine, die das Live-Mikrofon
/// (`AudioCapture.analyze`) und der Datei-/Prüfweg (`AudioCapture.shoutIntervals(samples16k:)`) identisch durchlaufen.
/// Je Puffer: Rohpegel (RMS), die unveränderte Wut-Hüllkurve der Figur und die Lage auf der 16-kHz-Achse.
///
/// - **Einstieg (streng):** Wut-Hüllkurve ≥ `AudioCapture.shoutTimelineLevel` und zusätzlich `onsetLoud` s laute Stimme
///   (Rohpegel ≥ `AudioCapture.shoutLow`, leckend gezählt, bei `onsetLoudCap` gekappt und beim Öffnen/Schließen auf 0 gesetzt:
///   nur der aktuelle Einstieg zählt) – ein kurzer Knall öffnet nichts, auch nicht nach einem langen Schrei. Das Fenster beginnt dort, wo die
///   erhöhte Stimme anfing, die in den Schrei führte (Lücken bis `elevGap`), höchstens `onsetLookback` vor der Bestätigung.
/// - **Halten (Hysterese):** Solange die Stimme erhöht ist (geglätteter Pegel ≥ `holdLevel`, weit unter dem Einstieg),
///   bleibt das Fenster offen. Unbetonte Dellen, Konsonanten und kurze normal laute Stücke sammeln nur Ruhe-Zeit, die jede
///   neue erhöhte Stelle wieder auf 0 setzt.
/// - **Atempausen:** Stille (Rohpegel < `voiceFloor`) ist kein normales Sprechen; sie wird bis `maxPause` überbrückt.
/// - **Ausstieg bei normaler Rede:** erst nach `calmExit` s aktiver normaler Sprechzeit ohne neue erhöhte Stelle. Das Fenster
///   endet dann rückwirkend an der Grenze zur ruhigen Rede: nahtlos am Beginn der ruhigen Rede, nach einer echten Pause
///   (`phraseGap`) am Ende der Stimme vor der Pause (abflauendes letztes Wort eingeschlossen, höchstens `tailHold` hinter der
///   letzten lauten Stelle) – nie in die Pause hinein, in die Whisper den Anfang des ruhigen Satzes legen kann.
/// - **Grenze vor ruhiger Rede = Textgrenze:** Folgt ruhige Rede, wird das Fensterende um `textTailPad` (= `ShoutText.tailPad`)
///   vorgezogen. `ShoutText.padded` hängt diesen Nachlauf wieder an; das Textfenster endet so genau an der Grenze, und auch ein
///   kurzes erstes ruhiges Wort („Ja,“, „und“, „So,“) bleibt normal.
/// - **Ende durch lange Stille oder Aufnahmeende ohne ruhige Rede danach:** Auslauf bis zum Ende der direkt anschließenden
///   Stimme (abflauendes letztes Wort), höchstens `tailHold` hinter der letzten lauten Stelle.
struct ShoutTracker {
    /// Erhöhte Stimme (geglätteter RMS), die ein offenes Fenster hält. Normales Sprechen ~0,02–0,06, betont ~0,08.
    static let holdLevel: Float = 0.09
    /// Darunter gilt ein Puffer als Stille/Atempause (Rauschen ≤ 0,005, leisestes normales Sprechen ~0,02).
    static let voiceFloor: Float = 0.010
    /// Laute Stimme (Sekunden), die der Einstieg zusätzlich zur Wut-Hüllkurve verlangt, und die Kappung des Zählers: laute
    /// Stimme kurz vor dem Einstieg (ansteigendes Brüllen) zählt mit, ein Guthaben über `onsetLoudCap` hinaus nicht. Beim
    /// Öffnen und Schließen eines Fensters beginnt der Zähler bei 0 (kein Altguthaben aus einem früheren Schrei).
    static let onsetLoud = 0.25, onsetLoudCap = 0.50
    /// Rückblick beim Einstieg: Lücke in der erhöhten Stimme, die noch zusammenhängt, und maximale Reichweite.
    static let elevGap = 0.30, onsetLookback = 1.5
    /// Aktive normale Sprechzeit (ohne Pausen), nach der „er redet wieder ganz normal“ gilt (~1 s inklusive Wortlücken).
    static let calmExit = 0.70
    /// Längste überbrückte Stille im offenen Fenster.
    static let maxPause = 1.40
    /// Auslauf hinter der letzten lauten Stelle (abflauendes letztes Wort).
    static let tailHold = 0.45
    /// Pause, ab der ruhige Rede ein neuer Satz ist (und kein abflauendes Satzende).
    static let phraseGap = 0.30
    /// Glättung des Halte-Pegels (Sekunden): schneller Anstieg, kurzes Abklingen über Silbendellen.
    static let holdAttack = 0.04, holdRelease = 0.10
    /// Stille, nach der eine neue Stimmstrecke beginnt.
    static let voiceGap = 0.12
    /// Spiegel von `ShoutText.tailPad` (AudioCapture wird auch ohne ShoutText gebaut; `schreitextcheck` prüft die Gleichheit).
    static let textTailPad = 0.10

    private(set) var closed: [ClosedRange<Double>] = []
    private var openSince: Double?
    /// Wut-Hüllkurve über der Schwelle, Bestätigung durch anhaltende Lautstärke steht noch aus.
    private var pendingSince: Double?
    /// Erst nach einem Abfall unter die Schwelle darf ein neues Fenster beginnen.
    private var armed = true
    private var holdEnv: Float = 0
    private var loudTime = 0.0
    private var elevSince: Double?
    private var lastElev = -Double.infinity
    private var lastLoud = 0.0
    private var lastVoice = 0.0
    /// Ende der Stimme vor dem aktuellen Puffer (nach einer Pause: Ende der Stimme vor der Pause).
    private var prevVoice = 0.0
    /// Ende der Stimme vor dem Beginn der ruhigen Rede (`calmStart`).
    private var calmPrevEnd = 0.0
    private var voiceOnset = 0.0
    private var silence = 0.0
    private var calmStart: Double?
    private var calmVoiced = 0.0

    /// Ein Puffer, der auf der 16-kHz-Achse bei `end` endet und `duration` s lang ist. Nicht endliche Werte: Pegel 0
    /// bzw. Puffer ignoriert; der Zustand bleibt immer endlich.
    mutating func feed(rms: Float, anger: Float, end tEnd: Double, duration dt: Double) {
        guard tEnd.isFinite, dt.isFinite, dt > 0 else { return }
        let r = rms.isFinite ? max(0, rms) : 0, a = anger.isFinite ? anger : 0
        let tStart = max(0, tEnd - dt)
        let tau = r > holdEnv ? ShoutTracker.holdAttack : ShoutTracker.holdRelease
        holdEnv += (r - holdEnv) * Float(1 - exp(-dt / tau))
        if !holdEnv.isFinite { holdEnv = 0 }
        let voiced = r >= ShoutTracker.voiceFloor, rawLoud = r >= ShoutTracker.holdLevel, elevated = holdEnv >= ShoutTracker.holdLevel

        if voiced {
            prevVoice = lastVoice
            if silence >= ShoutTracker.voiceGap { voiceOnset = tStart }
            // Ruhige Stimme direkt hinter der lauten Stelle, dann eine echte Pause: das war das abflauende Satzende. Die
            // Ruhe-Zählung beginnt mit dem neuen Satz nach der Pause neu (sonst würde das letzte Wort klein).
            if silence >= ShoutTracker.phraseGap, let c = calmStart, c - lastLoud < ShoutTracker.phraseGap {
                calmStart = tStart; calmVoiced = 0; calmPrevEnd = prevVoice
            }
            silence = 0; lastVoice = tEnd
        } else {
            silence += dt
        }
        if elevated {
            if elevSince == nil || tStart - lastElev > ShoutTracker.elevGap { elevSince = tStart }
            lastElev = tEnd
        }
        // Laute Zeit für den Einstieg: gekappt, damit kein Guthaben aus einem früheren Schrei einen Knall qualifiziert.
        loudTime = r >= AudioCapture.shoutLow ? min(ShoutTracker.onsetLoudCap, loudTime + dt) : max(0, loudTime - dt * 0.5)

        guard let since = openSince else {
            if a < AudioCapture.shoutTimelineLevel { armed = true; pendingSince = nil; return }
            guard armed else { return }
            if pendingSince == nil { pendingSince = tEnd }
            if loudTime >= ShoutTracker.onsetLoud - 1e-9, let p = pendingSince {
                var start = p
                if let e = elevSince, tEnd - lastElev <= ShoutTracker.elevGap { start = min(p, e) }
                // Rückblick streng relativ zur Bestätigung (jetzt), nie relativ zu einem lange stehenden Schwellendurchtritt.
                openSince = max(start, tEnd - ShoutTracker.onsetLookback, closed.last?.upperBound ?? 0)
                pendingSince = nil; armed = false; loudTime = 0
                lastLoud = tEnd; calmStart = nil; calmVoiced = 0
            }
            return
        }
        if elevated {
            calmStart = nil; calmVoiced = 0
            if rawLoud { lastLoud = tEnd }
        } else if voiced {
            if calmStart == nil { calmStart = max(lastLoud, voiceOnset); calmPrevEnd = prevVoice }
            calmVoiced += dt
            if calmVoiced >= ShoutTracker.calmExit, let b = boundaryBeforeCalm() {
                close(since, at: b - ShoutTracker.textTailPad, anger: a)
            }
        } else if silence >= ShoutTracker.maxPause {
            close(since, at: endAfterVoice(), anger: a)
        }
    }

    /// Grenze zur folgenden ruhigen Rede (Rohzeit, vor Abzug von `textTailPad`); nil = keine ruhige Rede in Sicht.
    /// Nahtlos: Beginn der ruhigen Rede. Nach echter Pause: Ende der Stimme vor der Pause, höchstens `tailHold` hinter der
    /// letzten lauten Stelle.
    private func boundaryBeforeCalm() -> Double? {
        guard let c = calmStart else { return nil }
        if c - lastLoud >= ShoutTracker.phraseGap { return min(calmPrevEnd, lastLoud + ShoutTracker.tailHold) }
        return c
    }

    /// Ende ohne bestätigten Ausstieg (lange Stille, Aufnahmeende). Ruhiger Satz nach echter Pause: Grenze davor (Textgrenze).
    /// Sonst Auslauf über die direkt anschließende Stimme (abflauendes Satzende) bis `tailHold`.
    private func endAfterVoice() -> Double {
        if let c = calmStart, c - lastLoud >= ShoutTracker.phraseGap, let b = boundaryBeforeCalm() { return b - ShoutTracker.textTailPad }
        return min(lastVoice, lastLoud + ShoutTracker.tailHold)
    }

    private mutating func close(_ since: Double, at end: Double, anger: Float) {
        closed.append(since...max(since, end))
        openSince = nil; calmStart = nil; calmVoiced = 0; loudTime = 0
        armed = anger < AudioCapture.shoutTimelineLevel
    }

    /// Alle Fenster bis `now` (Aufnahmeende); ein offenes Fenster endet wie bei langer Stille.
    func intervals(until now: Double) -> [ClosedRange<Double>] {
        guard let since = openSince else { return closed }
        let end = endAfterVoice()
        return closed + [since...max(since, now.isFinite ? min(end, now) : end)]
    }
}

// MARK: - Grundrauschen (Lüfter) für den Figur-Pegel

/// Zieht gleichmäßiges Grundrauschen vom Pegel der Figur ab (nie von der Aufnahme). Zwei unabhängige Stufen:
///
/// 1. Rumpeln: das Lüfterrauschen am eingebauten Mikrofon liegt fast ganz unter 100 Hz und schwankt je Puffer um den Faktor
///    3 bis 6, ist also am Pegelverlauf nicht von Silben zu unterscheiden. Sprache hat unter 60 Hz praktisch keine Energie:
///    liegt dort dauerhaft Pegel, zählt für die Figur nur noch der Anteil oberhalb von 110 Hz. Greift nach ~0,1 s.
/// 2. Breitbandiges Rauschen: bleibt der Pegel über 8 Blöcke (~0,34 s) nahezu konstant und ohne Stimmton, gilt er als
///    Grundrauschen. Sprechen und Flüstern schwanken im Silbentakt deutlich stärker, gehaltene Vokale sind stimmhaft. Der Wert
///    fällt schnell, sobald es leiser wird.
///
/// Bis `quietLevel` (ruhiger Raum) greift keine Stufe, das Ergebnis ist dann exakt `rms`.
/// Nur skalare Werte und ein SIMD-Register, keine Speicheranforderung.
struct NoiseFloorTracker {
    /// Grundrauschen bis zu diesem Pegel bleibt ohne Wirkung; ab `fullLevel` wird es ganz abgezogen.
    static let quietLevel: Float = 0.0025, fullLevel: Float = 0.0040
    /// Gleichmäßiger Pegel oberhalb davon gilt nie als Grundrauschen (gehaltene Laute, laute Umgebung).
    static let maxFloor: Float = 0.035
    /// Größtes Verhältnis von lautestem zu leisestem Block, das noch als gleichmäßig gilt.
    static let steadyRatio: Float = 1.25
    /// Mittlere Stimmhaftigkeit (0…1), ab der ein gleichmäßiger Pegel als gehaltener Laut gilt.
    static let voicedLimit: Float = 0.4
    /// Abzug = Grundrauschen × Reserve (Schwankung des Rauschens von Puffer zu Puffer).
    static let margin: Float = 1.35
    static let blockSeconds: Float = 0.040
    static let rumbleCut = 60.0, voiceCut = 110.0
    /// Ausläufer tiefer Stimmen unterhalb von 60 Hz (Anteil an der Gesamtenergie), der nicht als Rumpeln zählt.
    static let voiceLeak: Float = 0.02
    /// Anteil des Rumpel-Pegels, der oberhalb von 110 Hz noch übrig bleibt.
    static let rumbleRest: Float = 0.35

    /// Erkanntes breitbandiges Grundrauschen (RMS), 0 = keines.
    private(set) var level: Float = 0
    /// Mit dem letzten Puffer wurde ein neues, deutlich höheres Grundrauschen erkannt.
    private(set) var justLocked = false
    private var rumblePower: Float = 0, voicedMean: Float = 0
    private var blocks = SIMD8<Float>(repeating: 0)   // Energie (RMS²) der letzten Blöcke
    private var blockIndex = 0, blockCount = 0
    private var blockEnergy: Float = 0, blockTime: Float = 0
    private var rate = 0.0
    private var low1 = Biquad(), low2 = Biquad(), high1 = Biquad(), high2 = Biquad()

    /// Filter zweiter Ordnung (transponierte Direktform II).
    private struct Biquad {
        var b0: Float = 0, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0, z1: Float = 0, z2: Float = 0

        init() {}
        init(cut: Double, q: Double, highPass: Bool, rate: Double) {
            let w = 2 * Double.pi * cut / rate, c = cos(w), alpha = sin(w) / (2 * q), a0 = 1 + alpha
            let k = highPass ? 1 + c : 1 - c
            b0 = Float(k / 2 / a0); b1 = Float((highPass ? -k : k) / a0); b2 = b0
            a1 = Float(-2 * c / a0); a2 = Float((1 - alpha) / a0)
        }
        @inline(__always) mutating func run(_ x: Float) -> Float {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
        mutating func flush() {   // keine Subnormalen im Audio-Thread
            if abs(z1) < 1e-15 { z1 = 0 }
            if abs(z2) < 1e-15 { z2 = 0 }
        }
        var isFinite: Bool { z1.isFinite && z2.isFinite }
    }

    @inline(__always) private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// Ein Puffer; liefert den vom Grundrauschen bereinigten Pegel (0…`rms`). `voiced`: Stimmhaftigkeit bis zum vorigen Puffer.
    mutating func process(_ x: UnsafePointer<Float>, frameLength n: Int, sampleRate: Double, rms: Float, voiced: Float) -> Float {
        justLocked = false
        guard rms.isFinite, n > 0, sampleRate.isFinite, sampleRate > 4000 else { return rms }
        if sampleRate != rate {
            self = NoiseFloorTracker()
            rate = sampleRate
            // Butterworth 4. Ordnung aus zwei Stufen
            low1 = Biquad(cut: Self.rumbleCut, q: 0.5412, highPass: false, rate: rate)
            low2 = Biquad(cut: Self.rumbleCut, q: 1.3066, highPass: false, rate: rate)
            high1 = Biquad(cut: Self.voiceCut, q: 0.5412, highPass: true, rate: rate)
            high2 = Biquad(cut: Self.voiceCut, q: 1.3066, highPass: true, rate: rate)
        }
        var lowSum: Float = 0, highSum: Float = 0
        for i in 0..<n {
            let l = low2.run(low1.run(x[i])), h = high2.run(high1.run(x[i]))
            lowSum += l * l; highSum += h * h
        }
        low1.flush(); low2.flush(); high1.flush(); high2.flush()
        let dt = Float(Double(n) / sampleRate), lowPower = lowSum / Float(n), highRMS = min(rms, (highSum / Float(n)).squareRoot())

        // Stufe 1: Rumpeln unter 60 Hz. Der wahre Wert liegt zwischen `lowPower - leak` und `lowPower` (Ausläufer der Stimme);
        // die Schätzung bewegt sich nur, wenn sie außerhalb liegt, und bleibt so über laute Silben hinweg stehen.
        let leak = Self.voiceLeak * rms * rms, target = min(max(rumblePower, max(0, lowPower - leak)), lowPower)
        rumblePower += (target - rumblePower) * (1 - expf(-dt / (target > rumblePower ? 0.10 : 0.20)))
        // Nur abziehen, wo das Rumpeln den Pegel überhaupt mitbestimmt: laute Sprache behält exakt ihren Pegel.
        let rumble = rumblePower.squareRoot()
        let rw = Self.smooth(Self.quietLevel, Self.fullLevel, rumble)
            * Self.smooth(0.02 * rms * rms, 0.10 * rms * rms, max(rumblePower, lowPower))
        let clean = rw > 0 ? rms + (highRMS - rms) * rw : rms

        voicedMean += ((voiced.isFinite ? voiced : 0) - voicedMean) * (1 - expf(-dt / 0.15))

        // Stufe 2: gleichmäßiger Pegel über 8 Blöcke. Digitale Stille (Anlauf des Mikrofons) zählt nicht.
        if rms <= 1e-5 {
            blockCount = 0; blockEnergy = 0; blockTime = 0
        } else {
            blockEnergy += clean * clean * dt; blockTime += dt
            if blockTime >= Self.blockSeconds {
                closeBlock(blockEnergy / blockTime, blockTime)
                blockEnergy = 0; blockTime = 0
            }
        }
        guard level.isFinite, rumblePower.isFinite, blockEnergy.isFinite, clean.isFinite,
              low1.isFinite, low2.isFinite, high1.isFinite, high2.isFinite else {
            self = NoiseFloorTracker()
            return rms
        }

        let steady = Self.margin * level * Self.smooth(Self.quietLevel, Self.fullLevel, level), rest = Self.rumbleRest * rumble * rw
        let cut = steady * steady + rest * rest
        return cut > 0 ? max(0, clean * clean - cut).squareRoot() : clean
    }

    private mutating func closeBlock(_ power: Float, _ dt: Float) {
        blocks[blockIndex] = power
        blockIndex = (blockIndex + 1) % 8
        blockCount = min(8, blockCount + 1)
        let mean = (blocks.sum() / 8).squareRoot()
        if blockCount == 8, mean <= Self.maxFloor, voicedMean < Self.voicedLimit,
           blocks.max() <= blocks.min() * Self.steadyRatio * Self.steadyRatio {
            justLocked = mean > Self.quietLevel && mean > level * 1.5
            level = mean
        } else {
            let now = power.squareRoot()
            // Deutlich leiser (Lüfter aus): zügig nachgeben. Kleine Unterschreitung (Schwankung in Sprechlücken): langsam.
            if now < level { level += (now - level) * (1 - expf(-dt / (now < 0.6 * level ? 0.12 : 0.8))) }
        }
    }
}

// MARK: - Freie 3D-Stile: additiver Stimm-Kanal

/// Stimm-Signale für die frei schwebenden 3D-Stile. Unabhängig von `AudioCapture.levels()` (dessen Pegel schon bei ruhigem
/// Zimmer-Sprechen bei 1 deckelt): hier liegt zwischen Flüstern, normalem, lautem Sprechen und Schreien noch Spielraum.
/// Seit 0.4.2 zusätzlich echte Klangfarbe aus einer Echtzeit-FFT (`FreeVoiceChannel`): alle Klangfarben-Kanäle sind relativ
/// zur gerade aktiven Stimmenergie (lautstärkeunabhängig) und über ein weiches Stimm-Tor gewichtet (Stille = 0).
struct FreeVoiceSignals: Equatable {
    /// Ungeklemmte logarithmische Lautheit 0…1 (dB-Kennlinie über die volle Stimm-Bandbreite, siehe `loudness(rms:)`).
    var loudness = 0.0
    /// Abwärtskompatible 3 Bänder 0…1 (Bass < 280 Hz, Mitte 280–2400 Hz, Höhen > 2400 Hz), je Band dB-normiert und geglättet
    /// (Band-Pegel = Rohpegel × Energie-Anteil des Bandes im FFT-Spektrum).
    var bass = 0.0, mid = 0.0, high = 0.0
    /// Flinke Flüster-Erkennung 0…1 (leise, wenig Stimmton, viel Rauschen; bricht bei normaler Stimme sofort ab).
    var whisper = 0.0
    /// Silben-Akzent 0…1 (Anstieg über dem Phrasen-Mittel) und Phrase 0…1 (trägt ~170 ms durch Wortfugen).
    var syllable = 0.0, phrase = 0.0
    /// Geglätteter Rohpegel (RMS).
    var rms = 0.0
    /// Bestehende Wut-Hüllkurve (`angerEnv`, nur gelesen): Schreien.
    var anger = 0.0

    // Klangfarbe (0.4.2), alle 0…1 außer `pitch` (−1…+1) und `pitchHz`.
    /// 6 Sprachbänder als Anteil an der aktiven Stimmenergie (Klangfarbe, nicht Lautstärke): Brustton 80–300 Hz (M, N, tiefes U/O),
    /// F1 dunkler Vokale 300–750 Hz (U, O), offener Vokal-Kern 750–1500 Hz (A, Ä, Ö), F2 heller Vokale 1500–3000 Hz (I, E, Ü),
    /// Präsenz 3000–5200 Hz (Sch, Ch, K/T-Kante), Zischen 5200–10500 Hz (bei 16 kHz 5200–7800 Hz: S, Z, F, ß).
    var chest = 0.0, lowMid = 0.0, openMid = 0.0, upperMid = 0.0, presence = 0.0, sibilance = 0.0
    /// Log-skalierter spektraler Schwerpunkt nach +6-dB/Oktave-Vorverzerrung (350 Hz -> 0 dunkel/dumpf, 5000 Hz -> 1 hell/zischend;
    /// gleicher Pegel: U ≈ 0,1 · A ≈ 0,35 · I ≈ 0,45–0,6 · Sch ≈ 0,95 · S = 1).
    var centroid = 0.0
    /// Spektrale Flachheit / Rauschigkeit (0 = tonaler Vokal, 1 = stimmloses Rauschen S/Sch/F/Flüstern).
    var flatness = 0.0
    /// Positiver Spektral-Flux (Plosiv- und Silben-Anschlag, Anstieg < 15 ms) und der Anteil des linearen Energiezuwachses
    /// oberhalb 1,5 kHz (0 = dumpfer Anschlag B/D/P, 1 = scharfer Anschlag T/K).
    var flux = 0.0, fluxHigh = 0.0
    /// Relative Stimmhöhe gegen den laufenden eigenen Mittelwert (+1 = steigende Frage-Melodie, −1 = fallendes Satzende),
    /// zuletzt erkannte Grundfrequenz (Hz, nur Diagnose) und Stimmhaftigkeit (Klarheit der Periodizität).
    var pitch = 0.0, pitchHz = 0.0, voiced = 0.0
    /// Vokal-Form aus der stärksten Formant-Spitze: Offenheit (F1 250–1000 Hz: 300 Hz U/I -> 0, 700 Hz A -> 1) und Helligkeit
    /// (F2 900–2800 Hz: 1000 Hz U/O -> 0, 2100 Hz I/E -> 1); stimmlose Laute -> 0.
    var vowelOpen = 0.0, vowelBright = 0.0
    /// Echte Klangfarbe verfügbar (FFT-Setup für die aktuelle Abtastrate vorhanden). false = sicherer Rückfall auf den reinen
    /// Pegel-Pfad (Lautheit, Flüstern, Silbe, Phrase, grobe Bänder aus Zeitbereichs-Filtern; alle Klangfarben-Werte 0).
    var hasTimbre = true

    static let silent = FreeVoiceSignals()

    /// Alle Werte endlich (Prüfungen).
    var allFinite: Bool {
        [loudness, bass, mid, high, whisper, syllable, phrase, rms, anger, chest, lowMid, openMid, upperMid, presence, sibilance,
         centroid, flatness, flux, fluxHigh, pitch, pitchHz, voiced, vowelOpen, vowelBright].allSatisfy { $0.isFinite }
    }

    /// dB-Kennlinie (stückweise linear in dB, monoton, allokationsfrei):
    /// Stille RMS ≤ 0,003 -> 0 · Flüstern 0,005–0,018 -> 0,08–0,25 · normal 0,025–0,070 -> 0,35–0,62 ·
    /// laut 0,080–0,160 -> 0,66–0,86 · Schreien 0,180 -> 0,88 bis 0,30 -> 1.
    static func loudness(rms raw: Double) -> Double {
        guard raw.isFinite, raw > 0.003 else { return 0 }
        let db = 20 * log10(raw)
        @inline(__always) func seg(_ r0: Double, _ v0: Double, _ r1: Double, _ v1: Double) -> Double {
            let d0 = 20 * log10(r0), d1 = 20 * log10(r1)
            return v0 + (v1 - v0) * min(1, max(0, (db - d0) / (d1 - d0)))
        }
        if raw < 0.005 { return seg(0.003, 0.00, 0.005, 0.08) }
        if raw < 0.018 { return seg(0.005, 0.08, 0.018, 0.25) }
        if raw < 0.025 { return seg(0.018, 0.25, 0.025, 0.35) }
        if raw < 0.070 { return seg(0.025, 0.35, 0.070, 0.62) }
        if raw < 0.080 { return seg(0.070, 0.62, 0.080, 0.66) }
        if raw < 0.160 { return seg(0.080, 0.66, 0.160, 0.86) }
        if raw < 0.180 { return seg(0.160, 0.86, 0.180, 0.88) }
        return seg(0.180, 0.88, 0.300, 1.00)
    }
}

/// Freier Stimm-Kanal im Audio-Thread (unter dem `lock` von `AudioCapture`): Echtzeit-Klangfarbe über eine reelle FFT
/// (`vDSP_DFT_zrop`, Accelerate) plus die bisherigen Hüllkurven für Lautheit, Flüstern, Silbe und Phrase.
///
/// - Fenster ≈ 21 ms (2er-Potenz: 512 bei 16/22 kHz, 1024 bei 44,1/48 kHz, 2048 ab 88,2 kHz), Hann, Sprung = ¼ Fenster
///   (48 kHz: 256 Samples = 5,3 ms; 16 kHz: 128 = 8 ms). Breitband-Spektrum: Formanten statt einzelner Obertöne, kein
///   Flackern im Takt der Stimmlippen-Pulse.
/// - Stimmhöhe: eigener Zweig, 1-kHz-Tiefpass, Dezimierung auf ~8 kHz, normierte Autokorrelation (NSDF, McLeod) über 64 ms,
///   75–420 Hz, gegen den laufenden eigenen Mittelwert (2 s).
/// - Alle FFT-Setups und Arbeitspuffer entstehen in `init` und werden in `deinit` freigegeben; `process` legt nichts auf dem
///   Heap an. `reset()` leert den Zustand für die nächste Aufnahme (statt Neuanlage). Nicht endliche Werte setzen zurück.
/// - Die drei Setups sind unabhängig (kein geteiltes `Previous`) und optional: liefert `vDSP_DFT_zrop_CreateSetup` `nil`
///   (Speichermangel), läuft der Kanal für die betroffene Rate ohne Klangfarbe weiter (`hasTimbre = false`, Lautheit, Flüstern,
///   Silbe, Phrase und grobe Bänder aus Zeitbereichs-Filtern) – kein Absturz, das Diktat bleibt unberührt. Die vier
///   FFT-Ein-/Ausgabepuffer sind explizit 64-Byte-ausgerichtet (Apples Vorgabe für `vDSP_DFT_Execute`).
final class FreeVoiceChannel {
    /// Abwärtskompatible Bandgrenzen der 3 groben Bänder.
    static let bassCut = 280.0, highCut = 2400.0
    /// Grenzen der 6 Sprachbänder (Hz); die obere Zisch-Grenze wird bei kleinen Abtastraten auf 0,4875 × Rate gesenkt (16 kHz: 7800 Hz).
    static let bandEdges: [Double] = [80, 300, 750, 1500, 3000, 5200, 10500]
    /// Spektrale Gewichte je Band (gleichen das natürliche Gefälle der Sprache von ~−6 dB/Oktave aus, damit jedes Band bei
    /// seinem eigenen Laut den Hauptanteil trägt).
    static let bandWeights: (Float, Float, Float, Float, Float, Float) = (1.0, 1.0, 1.5, 4.0, 12.0, 22.0)
    /// Flux über 20 logarithmisch verteilte Teilbänder (200 Hz … Zisch-Obergrenze, je ~⅓ Oktave): robust gegen wandernde
    /// Obertöne (Vibrato, Tonhöhe), empfindlich für echte Anschläge. Unter 200 Hz liegen bei 48 kHz nur ~3 Perioden im Fenster,
    /// dort würde die Spiegelfrequenz die Energie im Sprung-Takt schwanken lassen (Schein-Flux bei gehaltenen tiefen Tönen).
    static let fluxBands = 20, fluxLow = 200.0
    static let maxFFT = 2048
    static let pitchLen = 512
    /// Stimm-Tor (Rohpegel): darunter gilt alles als Stille (wie das bestehende Noise-Gate 0,003), voll offen ab 0,007.
    static let gateLow: Float = 0.0032, gateHigh: Float = 0.007

    // FFT
    private let setup512: vDSP_DFT_Setup?, setup1024: vDSP_DFT_Setup?, setup2048: vDSP_DFT_Setup?
    private let ring, frame, window, power: UnsafeMutablePointer<Float>
    private let inRe, inIm, outRe, outIm: UnsafeMutablePointer<Float>   // 64-Byte-ausgerichtet (roh angelegt)
    /// FFT-Setup für die aktuelle Fenstergröße vorhanden -> echte Klangfarbe; sonst reiner Pegel-Pfad.
    private var timbreOK = true
    // Rückfall ohne FFT: grobe Bänder aus zwei einpoligen Filtern (Bass < 280 Hz, Höhen > 2,4 kHz)
    private var fbLow: Float = 0, fbHighLP: Float = 0, fbAB: Float = 0.1, fbAH: Float = 0.5
    private let bandLo, bandHi: UnsafeMutablePointer<Int>       // 6 Sprachbänder + [6] = bass-Grenze, [7] = high-Grenze (nur bandLo)
    private let fbEdge: UnsafeMutablePointer<Int>               // Flux-Teilbänder: Bin-Grenzen (fluxBands + 1)
    private let fbPrev: UnsafeMutablePointer<Float>             // Flux-Teilbänder: log-Energie der letzten 3 Sprünge (3 × fluxBands)
    private var fbSplit = 12                                    // erstes Flux-Teilband ab 1,5 kHz
    private var n = 1024, hop = 256, ringPos = 0, filled = 0, sinceHop = 0
    private var binHz: Float = 46.875, powNorm: Float = 1, floorPow: Float = 1e-9
    private var rate = 0.0
    private var havePrev = false

    // Stimmhöhe
    private let pRing, pLin, nsdf: UnsafeMutablePointer<Float>
    private var pPos = 0, pFilled = 0, decim = 6, decimCount = 0
    private var lp1: Float = 0, lp2: Float = 0, lpA: Float = 0.1
    private var pitchMean: Float = 0, pitchMeanSet = false

    // Spektral-Kennwerte des letzten Sprungs (roh)
    private var rawBand = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
    private var rawCentroid: Float = 0, rawFlat: Float = 0, rawOpen: Float = 0, rawBright: Float = 0
    private var shareBass: Float = 0, shareMid: Float = 0, shareHigh: Float = 0

    // Hüllkurven (Klangfarbe)
    private var gate: Float = 0
    private var eChest: Float = 0, eLow: Float = 0, eOpenMid: Float = 0, eUpper: Float = 0, ePres: Float = 0, eSib: Float = 0
    private var eCentroid: Float = 0, eFlat: Float = 0, eFlux: Float = 0, eFluxHigh: Float = 0, eOpen: Float = 0, eBright: Float = 0
    /// Anschlag-Halten: Flux-Spitze des laufenden Puffers (der Snapshot am Pufferende zeigt sie, auch wenn der Anschlag schon
    /// im ersten Sprung eines Mehr-Sprung-Puffers lag) und Roh-Flux des Anschlags, dessen Höhenanteil gerade gilt (klingt mit
    /// 40 ms ab; nur ein mindestens so starker Anschlag darf `fluxHigh` vorher überschreiben). `fluxHold`: Restzeit (s), in der
    /// ein heller Plosiv-Anschlag (Höhenanteil ≥ 0,5) seinen Höhenanteil gegen den direkt folgenden dumpferen Vokal-Wiedereinsatz hält.
    private var fluxPeakBuf: Float = 0, fluxLatch: Float = 0, fluxHold: Float = 0
    /// Spektrale Grenzen (Bins) über alle nicht leeren Sprachbänder (Schwerpunkt).
    private var specLo = 1, specHi = 0
    private var ePitch: Float = 0, eVoiced: Float = 0, lastF0: Float = 0
    // Hüllkurven (Lautheit, Bänder, Flüstern, Silbe, Phrase; unverändert seit 0.4.1)
    private var loud: Float = 0, fast: Float = 0, slow: Float = 0
    private var bass: Float = 0, mid: Float = 0, high: Float = 0
    private var whisper: Float = 0, phrase: Float = 0, phraseHold: Float = 0, rmsS: Float = 0
    private(set) var signals = FreeVoiceSignals.silent

    /// `unavailableFFTSizes` nur für Prüfläufe: simuliert ein fehlgeschlagenes Setup (`nil`) für diese Fenstergrößen.
    init(unavailableFFTSizes: Set<Int> = []) {
        // Drei unabhängige Setups (kein geteiltes `Previous`): jedes ist für sich gültig oder `nil`, nichts hängt vom anderen ab.
        func make(_ n: Int) -> vDSP_DFT_Setup? {
            unavailableFFTSizes.contains(n) ? nil : vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(n), .FORWARD)
        }
        setup512 = make(512); setup1024 = make(1024); setup2048 = make(2048)
        timbreOK = setup512 != nil && setup1024 != nil && setup2048 != nil
        func buf(_ c: Int) -> UnsafeMutablePointer<Float> {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: c)
            p.initialize(repeating: 0, count: c)
            return p
        }
        func aligned(_ c: Int) -> UnsafeMutablePointer<Float> {
            let raw = UnsafeMutableRawPointer.allocate(byteCount: c * MemoryLayout<Float>.stride, alignment: FreeVoiceChannel.fftAlignment)
            let p = raw.bindMemory(to: Float.self, capacity: c)
            p.initialize(repeating: 0, count: c)
            return p
        }
        let m = FreeVoiceChannel.maxFFT, h = m / 2
        ring = buf(m); frame = buf(m); window = buf(m)
        inRe = aligned(h); inIm = aligned(h); outRe = aligned(h); outIm = aligned(h); power = buf(h)
        pRing = buf(FreeVoiceChannel.pitchLen); pLin = buf(FreeVoiceChannel.pitchLen); nsdf = buf(FreeVoiceChannel.pitchLen)
        bandLo = UnsafeMutablePointer<Int>.allocate(capacity: 8); bandLo.initialize(repeating: 1, count: 8)
        bandHi = UnsafeMutablePointer<Int>.allocate(capacity: 8); bandHi.initialize(repeating: 0, count: 8)
        fbEdge = UnsafeMutablePointer<Int>.allocate(capacity: FreeVoiceChannel.fluxBands + 1)
        fbEdge.initialize(repeating: 1, count: FreeVoiceChannel.fluxBands + 1)
        fbPrev = buf(3 * FreeVoiceChannel.fluxBands)
        signals.hasTimbre = timbreOK
    }

    deinit {
        // Nur tatsächlich erzeugte Setups freigeben (auch nach einem Teilerfolg).
        if let s = setup2048 { vDSP_DFT_DestroySetup(s) }
        if let s = setup1024 { vDSP_DFT_DestroySetup(s) }
        if let s = setup512 { vDSP_DFT_DestroySetup(s) }
        for p in [inRe, inIm, outRe, outIm] { p.deinitialize(count: FreeVoiceChannel.maxFFT / 2); UnsafeMutableRawPointer(p).deallocate() }
        for p in [ring, frame, window, power, pRing, pLin, nsdf, fbPrev] { p.deallocate() }
        bandLo.deallocate(); bandHi.deallocate(); fbEdge.deallocate()
    }

    /// Ausrichtung der vier FFT-Ein-/Ausgabepuffer (Byte).
    static let fftAlignment = 64
    /// Nur für Prüfläufe: Adressen der vier FFT-Ein-/Ausgabepuffer (`inRe`, `inIm`, `outRe`, `outIm`).
    var fftBufferAddresses: [Int] { [inRe, inIm, outRe, outIm].map { Int(bitPattern: $0) } }
    /// Welche Setups vorhanden sind (512, 1024, 2048) – Prüfläufe.
    var availableFFTSizes: [Int] { [(512, setup512 != nil), (1024, setup1024 != nil), (2048, setup2048 != nil)].filter(\.1).map(\.0) }
    /// Nur für Prüfläufe: aktuelle Grenzen (Bins) eines der 6 Sprachbänder (leer: `lo > hi`) und die Bin-Breite in Hz.
    func bandBins(_ b: Int) -> (lo: Int, hi: Int, binHz: Double) { (bandLo[b], bandHi[b], Double(binHz)) }

    /// Leert den gesamten Zustand (nächste Aufnahme, Fehlerpfad). Keine Speicheranforderung; Puffer und Setups bleiben.
    func reset() {
        rate = 0
        ring.update(repeating: 0, count: FreeVoiceChannel.maxFFT)
        fbPrev.update(repeating: 0, count: 3 * FreeVoiceChannel.fluxBands)
        pRing.update(repeating: 0, count: FreeVoiceChannel.pitchLen)
        ringPos = 0; filled = 0; sinceHop = 0; havePrev = false
        pPos = 0; pFilled = 0; decimCount = 0; lp1 = 0; lp2 = 0; pitchMean = 0; pitchMeanSet = false
        rawBand = (0, 0, 0, 0, 0, 0); rawCentroid = 0; rawFlat = 0; rawOpen = 0; rawBright = 0
        shareBass = 0; shareMid = 0; shareHigh = 0
        gate = 0
        eChest = 0; eLow = 0; eOpenMid = 0; eUpper = 0; ePres = 0; eSib = 0
        eCentroid = 0; eFlat = 0; eFlux = 0; eFluxHigh = 0; eOpen = 0; eBright = 0
        fluxPeakBuf = 0; fluxLatch = 0; fluxHold = 0
        ePitch = 0; eVoiced = 0; lastF0 = 0
        loud = 0; fast = 0; slow = 0; bass = 0; mid = 0; high = 0
        whisper = 0; phrase = 0; phraseHold = 0; rmsS = 0
        fbLow = 0; fbHighLP = 0
        signals = .silent
        signals.hasTimbre = timbreOK
    }

    @inline(__always) private static func ease(_ v: inout Float, _ x: Float, _ dt: Float, _ atk: Float, _ rel: Float) {
        v += (x - v) * (1 - expf(-dt / (x > v ? atk : rel)))
        if abs(v) < 1e-12 { v = 0 }   // keine Subnormalen im Audio-Thread (abklingende Hüllkurven)
    }
    @inline(__always) private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// Fenstergröße, Sprung, Hann-Fenster, Bin-Grenzen und Dezimierung für eine Abtastrate (ohne Speicheranforderung).
    private func configure(_ sampleRate: Double) {
        reset()
        rate = sampleRate
        let target = sampleRate * 0.0213
        n = target < 700 ? 512 : target < 1400 ? 1024 : 2048
        hop = n / 4
        timbreOK = setup(for: n) != nil
        signals.hasTimbre = timbreOK
        // Rückfall-Bänder (nur ohne FFT genutzt): einpolige Tiefpässe bei 280 Hz und 2,4 kHz
        fbAB = 1 - expf(-2 * .pi * Float(FreeVoiceChannel.bassCut) / Float(sampleRate))
        fbAH = 1 - expf(-2 * .pi * Float(FreeVoiceChannel.highCut) / Float(sampleRate))
        var wsq: Float = 0
        for i in 0..<n {
            let w = 0.5 - 0.5 * cosf(2 * .pi * Float(i) / Float(n))
            window[i] = w; wsq += w * w
        }
        // zrop liefert das doppelte DFT-Spektrum: Leistung eines Bins bei weißem Rauschen σ² = 4 · Σw² · σ².
        powNorm = 4 * wsq
        floorPow = powNorm * 0.0016 * 0.0016
        binHz = Float(sampleRate) / Float(n)
        let half = n / 2
        let top = min(FreeVoiceChannel.bandEdges[6], sampleRate * 0.4875)
        // Bänder nur über ihren real messbaren Teil (< Nyquist, Bins 1…half−1). Liegt ein Band ganz darüber oder ergibt sein
        // Schnitt mit dem Spektrum keinen Bin, bleibt es leer (lo > hi, Summe exakt 0) – nie beide Grenzen auf den letzten Bin
        // klemmen (8 kHz: Zischband 5200 Hz liegt über 4000 Hz -> sibilance 0 statt Geister-Zischen).
        specLo = Int.max; specHi = 0
        for b in 0..<6 {
            let lo = FreeVoiceChannel.bandEdges[b], hi = b == 5 ? top : FreeVoiceChannel.bandEdges[b + 1]
            let kLo = max(1, Int((lo / Double(binHz)).rounded(.up)))
            let kHi = min(half - 1, Int((hi / Double(binHz)).rounded(.up)) - 1)
            if lo >= sampleRate * 0.5 || hi <= lo || kLo > half - 1 || kLo > kHi {
                bandLo[b] = 1; bandHi[b] = 0
            } else {
                bandLo[b] = kLo; bandHi[b] = kHi
                specLo = min(specLo, kLo); specHi = max(specHi, kHi)
            }
        }
        if specLo > specHi { specLo = 1; specHi = 0 }
        bandLo[6] = max(1, Int((FreeVoiceChannel.bassCut / Double(binHz)).rounded(.up)))
        bandLo[7] = max(bandLo[6], Int((FreeVoiceChannel.highCut / Double(binHz)).rounded(.up)))
        let nb = FreeVoiceChannel.fluxBands, f0 = FreeVoiceChannel.fluxLow
        fbSplit = nb / 2
        for j in 0...nb {
            let f = f0 * pow(top / f0, Double(j) / Double(nb))
            fbEdge[j] = max(1, min(half, Int((f / Double(binHz)).rounded())))
            if j > 0 { fbEdge[j] = max(fbEdge[j], fbEdge[j - 1] + 1) }
            if j < nb && f0 * pow(top / f0, Double(j) / Double(nb)) < 1500 { fbSplit = j + 1 }
        }
        fbEdge[nb] = min(fbEdge[nb], half)
        decim = max(1, Int((sampleRate / 8000).rounded()))
        lpA = 1 - expf(-2 * .pi * 1000 / Float(sampleRate))
    }

    /// Ein Puffer (gleiche Samples wie die bestehende Analyse, `rms` von dort übernommen).
    func process(_ x: UnsafePointer<Float>, frameLength cnt: Int, sampleRate: Double, rms rawRMS: Float) {
        guard cnt > 0, sampleRate.isFinite, sampleRate > 4000 else { return }
        if sampleRate != rate { configure(sampleRate) }
        let rms = rawRMS.isFinite ? max(0, rawRMS) : 0
        let gateT = FreeVoiceChannel.smooth(FreeVoiceChannel.gateLow, FreeVoiceChannel.gateHigh, rms)
        fluxPeakBuf = eFlux
        var fbEB: Float = 0, fbEH: Float = 0, fbET: Float = 0
        for i in 0..<cnt {
            let s = x[i].isFinite ? max(-4, min(4, x[i])) : 0
            if !timbreOK {   // Rückfall ohne FFT: grobe Bänder im Zeitbereich (keine Speicheranforderung)
                fbLow += (s - fbLow) * fbAB; fbHighLP += (s - fbHighLP) * fbAH
                let hp = s - fbHighLP
                fbEB += fbLow * fbLow; fbEH += hp * hp; fbET += s * s
                continue
            }
            ring[ringPos] = s
            ringPos += 1; if ringPos == n { ringPos = 0 }
            if filled < n { filled += 1 }
            // Stimmhöhen-Zweig: 2 × einpoliger Tiefpass (1 kHz), Dezimierung auf ~8 kHz
            lp1 += (s - lp1) * lpA; lp2 += (lp1 - lp2) * lpA
            decimCount += 1
            if decimCount >= decim {
                decimCount = 0
                pRing[pPos] = lp2
                pPos += 1; if pPos == FreeVoiceChannel.pitchLen { pPos = 0 }
                if pFilled < FreeVoiceChannel.pitchLen { pFilled += 1 }
            }
            sinceHop += 1
            if sinceHop >= hop && filled == n {
                sinceHop = 0
                analyzeHop(gateT: gateT)
                fluxPeakBuf = max(fluxPeakBuf, eFlux)
            }
        }
        if !timbreOK {
            let ok = fbET > 1e-12 && fbEB.isFinite && fbEH.isFinite && fbET.isFinite
            shareBass = ok ? min(1, (fbEB / fbET).squareRoot()) : 0
            shareHigh = ok ? min(1, (fbEH / fbET).squareRoot()) : 0
            shareMid = ok ? (max(0, 1 - shareBass * shareBass - shareHigh * shareHigh)).squareRoot() : 0
            if abs(fbLow) < 1e-12 { fbLow = 0 }
            if abs(fbHighLP) < 1e-12 { fbHighLP = 0 }
        }
        let dt = Float(Double(cnt) / sampleRate)

        // Lautheit: dB-Kennlinie, schneller Anstieg (25 ms), kurzes Abklingen (110 ms) – Dynamik bleibt lebendig.
        let li = Float(FreeVoiceSignals.loudness(rms: Double(rms)))
        FreeVoiceChannel.ease(&loud, li, dt, 0.025, 0.11)
        // Grobe Bänder (abwärtskompatibel): Rohpegel × Energie-Anteil, gleiche Kennlinie, Höhen ~12 dB angehoben.
        let bassRMS = rms * shareBass, midRMS = rms * shareMid, highRMS = rms * shareHigh
        FreeVoiceChannel.ease(&bass, Float(FreeVoiceSignals.loudness(rms: Double(bassRMS) * 1.25)), dt, 0.02, 0.09)
        FreeVoiceChannel.ease(&mid, Float(FreeVoiceSignals.loudness(rms: Double(midRMS) * 1.5)), dt, 0.02, 0.09)
        FreeVoiceChannel.ease(&high, Float(FreeVoiceSignals.loudness(rms: Double(highRMS) * 4.0)), dt, 0.015, 0.07)
        // Silbe: schnelle über langsamer Lautheit (Anstieg 12 ms, Abklingen 60 ms).
        FreeVoiceChannel.ease(&fast, li, dt, 0.012, 0.06)
        FreeVoiceChannel.ease(&slow, li, dt, 0.30, 0.30)
        let syl = min(1, max(0, (fast - slow) * 2.6 + fast * 0.35))
        // Phrase: Stimme hält 1, Wortfugen bis ~170 ms tragen durch, danach weiches Abklingen.
        if rms >= 0.006 {
            phraseHold = 0.17
            phrase += (1 - phrase) * (1 - expf(-dt / 0.04))
        } else if phraseHold > 0 {
            phraseHold -= dt
        } else {
            phrase *= expf(-dt / 0.30)
            if phrase < 1e-12 { phrase = 0 }
        }
        FreeVoiceChannel.ease(&rmsS, rms, dt, 0.02, 0.08)
        // Flüstern (flink): leise über dem Noise-Gate, wenig Stimmton (Bass-Anteil), eher Rauschen in den Höhen.
        if rms >= 0.030 {
            whisper += (0 - whisper) * (1 - expf(-dt / 0.04))          // normale/laute Stimme: sofort aus
        } else if rms >= 0.0042 && rms <= 0.024 {
            let score = (1 - FreeVoiceChannel.smooth(0.30, 0.58, shareBass)) * (0.6 + 0.4 * FreeVoiceChannel.smooth(0.12, 0.40, shareHigh))
            FreeVoiceChannel.ease(&whisper, score, dt, 0.12, 0.20)
        } else if rms < 0.0042 {
            whisper *= expf(-dt / 0.80)                                 // Pausen halten den Wert
            if whisper < 1e-12 { whisper = 0 }
        } else {
            whisper += (0 - whisper) * (1 - expf(-dt / 0.12))
        }
        let ok = loud.isFinite && bass.isFinite && mid.isFinite && high.isFinite && fast.isFinite && slow.isFinite && whisper.isFinite
            && phrase.isFinite && phraseHold.isFinite && rmsS.isFinite && lp1.isFinite && lp2.isFinite && gate.isFinite
            && eChest.isFinite && eLow.isFinite && eOpenMid.isFinite && eUpper.isFinite && ePres.isFinite && eSib.isFinite
            && eCentroid.isFinite && eFlat.isFinite && eFlux.isFinite && eFluxHigh.isFinite && eOpen.isFinite && eBright.isFinite
            && ePitch.isFinite && eVoiced.isFinite && lastF0.isFinite && pitchMean.isFinite
            && fluxPeakBuf.isFinite && fluxLatch.isFinite && fluxHold.isFinite && fbLow.isFinite && fbHighLP.isFinite
        if !ok {
            configure(sampleRate)   // setzt alles zurück (ohne Speicheranforderung)
            return
        }
        // Snapshot am Pufferende: die Flux-Spitze dieses Puffers (Anschlag im 1. Sprung bleibt bis zum Snapshot sichtbar)
        signals = FreeVoiceSignals(loudness: Double(loud), bass: Double(bass), mid: Double(mid), high: Double(high), whisper: Double(whisper),
                                   syllable: Double(syl), phrase: Double(phrase), rms: Double(rmsS), anger: 0,
                                   chest: Double(eChest), lowMid: Double(eLow), openMid: Double(eOpenMid), upperMid: Double(eUpper),
                                   presence: Double(ePres), sibilance: Double(eSib), centroid: Double(eCentroid), flatness: Double(eFlat),
                                   flux: Double(max(eFlux, fluxPeakBuf)), fluxHigh: Double(eFluxHigh), pitch: Double(ePitch), pitchHz: Double(lastF0),
                                   voiced: Double(eVoiced), vowelOpen: Double(eOpen), vowelBright: Double(eBright), hasTimbre: timbreOK)
    }

    @inline(__always) private func setup(for size: Int) -> vDSP_DFT_Setup? {
        size == 512 ? setup512 : size == 1024 ? setup1024 : size == 2048 ? setup2048 : nil
    }

    /// Ein FFT-Sprung: Spektrum, Klangfarben-Kennwerte, Flux, Stimmhöhe, Hüllkurven (dt = Sprungdauer).
    private func analyzeHop(gateT: Float) {
        let half = n / 2
        // Fenster ab dem ältesten Sample (Ring), Hann, gerade/ungerade Samples für die reelle DFT
        for i in 0..<n {
            var j = ringPos + i; if j >= n { j -= n }
            frame[i] = ring[j] * window[i]
        }
        for i in 0..<half { inRe[i] = frame[2 * i]; inIm[i] = frame[2 * i + 1] }
        guard let setup = setup(for: n) else { return }   // (process ruft nur mit vorhandenem Setup auf)
        vDSP_DFT_Execute(setup, inRe, inIm, outRe, outIm)
        outRe[0] = 0; outIm[0] = 0   // Gleichanteil und Nyquist (zrop packt beide in Bin 0) bleiben außen vor
        var split = DSPSplitComplex(realp: outRe, imagp: outIm)
        vDSP_zvmags(&split, 1, power, 1, vDSP_Length(half))

        // Bänder
        var e: (Float, Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0, 0)
        func bandSum(_ b: Int) -> Float {
            var s: Float = 0
            let lo = bandLo[b], hi = bandHi[b]
            if hi >= lo { vDSP_sve(power + lo, 1, &s, vDSP_Length(hi - lo + 1)) }
            return s
        }
        e.0 = bandSum(0); e.1 = bandSum(1); e.2 = bandSum(2); e.3 = bandSum(3); e.4 = bandSum(4); e.5 = bandSum(5)
        let w = FreeVoiceChannel.bandWeights
        let wb = (e.0 * w.0, e.1 * w.1, e.2 * w.2, e.3 * w.3, e.4 * w.4, e.5 * w.5)
        let wSum = wb.0 + wb.1 + wb.2 + wb.3 + wb.4 + wb.5
        var full: Float = 0
        vDSP_sve(power + 1, 1, &full, vDSP_Length(half - 1))
        var eb: Float = 0, eh: Float = 0
        let bl = bandLo[6], hl = bandLo[7]
        if bl > 1 { vDSP_sve(power + 1, 1, &eb, vDSP_Length(bl - 1)) }
        if hl < half { vDSP_sve(power + hl, 1, &eh, vDSP_Length(half - hl)) }
        let fullOK = full > floorPow * 4
        shareBass = fullOK ? (eb / full).squareRoot() : 0
        shareHigh = fullOK ? (eh / full).squareRoot() : 0
        shareMid = fullOK ? (max(0, full - eb - eh) / full).squareRoot() : 0

        let active = wSum > floorPow * 8
        if active {
            let inv = 1 / wSum
            rawBand = (wb.0 * inv, wb.1 * inv, wb.2 * inv, wb.3 * inv, wb.4 * inv, wb.5 * inv)
        } else {
            rawBand = (0, 0, 0, 0, 0, 0)
        }
        // Schwerpunkt mit Vorverzerrung +6 dB/Oktave (Leistung × f², gleicht das natürliche Sprach-Gefälle aus; log-skaliert
        // 350 Hz -> 0 … 5000 Hz -> 1)
        let k0 = specLo, k1 = specHi
        var num: Float = 0, den: Float = 0
        if k1 >= k0 {
            for k in k0...k1 {
                let f = Float(k) * binHz
                let q = min(3, max(0.25, f / 1000)), pw = power[k] * q * q
                num += f * pw; den += pw
            }
        }
        // Vokal-Form: stärkste Formant-Spitze (3 Bins geglättet) im F1-Bereich 250–1000 Hz (300 Hz U/I -> 0, 700 Hz A -> 1) und im
        // F2-Bereich 900–2800 Hz (1000 Hz U/O -> 0, 2100 Hz I/E -> 1)
        @inline(__always) func peakHz(_ lo: Float, _ hi: Float) -> Float {
            let a = max(k0 + 1, Int(lo / binHz)), b = min(half - 2, Int(hi / binHz))
            guard b > a else { return lo }
            var best: Float = -1, bk = a
            for k in a...b {
                let v = power[k - 1] + 2 * power[k] + power[k + 1]
                if v > best { best = v; bk = k }
            }
            return Float(bk) * binHz
        }
        if active && den > 0 {
            rawCentroid = FreeVoiceChannel.smooth(0, 1, logf(max(num / den, 1) / 350) / logf(5000 / 350))
            rawOpen = FreeVoiceChannel.smooth(0, 1, (peakHz(250, 1000) - 300) / (700 - 300))
            rawBright = FreeVoiceChannel.smooth(0, 1, (peakHz(900, 2800) - 1000) / (2100 - 1000))
        }

        // Flux: halbwellen-gleichgerichteter Anstieg der log-komprimierten Teilband-Energie (ln(1 + E/Boden)) gegen das Maximum der
        // letzten 3 Sprünge (SuperFlux-Prinzip: Schwankungen im Sprung-Takt zählen nicht, echte Anschläge sofort), getrennt unter/über 1,5 kHz
        var fLow: Float = 0, fHigh: Float = 0, linLow: Float = 0, linHigh: Float = 0
        let nb = FreeVoiceChannel.fluxBands
        for j in 0..<nb {
            let lo = fbEdge[j], hi = fbEdge[j + 1]
            var e: Float = 0
            if hi > lo { vDSP_sve(power + lo, 1, &e, vDSP_Length(hi - lo)) }
            let l = logf(1 + e / (floorPow * Float(max(1, hi - lo))))
            let h0 = fbPrev[j], h1 = fbPrev[nb + j], h2 = fbPrev[2 * nb + j]
            let hm = max(h0, max(h1, h2))
            let d = havePrev ? l - hm : 0
            if d > 0 {
                // Höhenanteil aus dem linearen Energiezuwachs: wo die Energie des Anschlags wirklich landet (T/K hell, P/B dumpf) –
                // die log-Kompression allein würde nach einer Verschlusspause jeden Vokal-Wiedereinsatz in allen Bändern gleich zählen
                let lin = max(0, e - (expf(hm) - 1) * floorPow * Float(max(1, hi - lo)))
                if j < fbSplit { fLow += d; linLow += lin } else { fHigh += d; linHigh += lin }
            }
            fbPrev[2 * nb + j] = h1; fbPrev[nb + j] = h0; fbPrev[j] = l
        }
        havePrev = true
        fLow /= Float(max(1, fbSplit)); fHigh /= Float(max(1, nb - fbSplit))
        let fluxRaw = 0.5 * (fLow + fHigh)

        // Stimmhöhe und Periodizität (64 ms bei ~8 kHz) -> Rauschigkeit: wenig Periodizität oder Energie überwiegend über 3 kHz
        let clarity = analyzePitch(gate: gate, dt: Float(hop) / Float(rate))
        let harm = FreeVoiceChannel.smooth(0.55, 0.90, clarity)
        if active {
            let hiShare = rawBand.4 + rawBand.5
            rawFlat = max(1 - harm, FreeVoiceChannel.smooth(0.35, 0.75, hiShare) * (1 - 0.6 * harm))
            rawOpen *= harm; rawBright *= harm
        }

        let dt = Float(hop) / Float(rate)
        gate += (gateT - gate) * (1 - expf(-dt / (gateT > gate ? 0.008 : 0.040)))
        let g = gate
        // Bänder: Anstieg 10 ms, Abklingen 45 ms
        // Anteile (Summe 1) weich verdichtet: kleine Anteile bleiben sichtbar, ein dominantes Band erreicht ~1 ohne Dauersättigung
        @inline(__always) func comp(_ x: Float) -> Float { min(1, powf(max(0, x) * 1.25, 0.8)) }
        FreeVoiceChannel.ease(&eChest, g * comp(rawBand.0), dt, 0.010, 0.045)
        FreeVoiceChannel.ease(&eLow, g * comp(rawBand.1), dt, 0.010, 0.045)
        FreeVoiceChannel.ease(&eOpenMid, g * comp(rawBand.2 * 1.3), dt, 0.010, 0.045)
        FreeVoiceChannel.ease(&eUpper, g * comp(rawBand.3 * 1.3), dt, 0.010, 0.045)
        FreeVoiceChannel.ease(&ePres, g * comp(rawBand.4), dt, 0.010, 0.045)
        FreeVoiceChannel.ease(&eSib, g * comp(rawBand.5), dt, 0.010, 0.045)
        FreeVoiceChannel.ease(&eCentroid, g * rawCentroid, dt, 0.020, 0.030)
        FreeVoiceChannel.ease(&eFlat, g * rawFlat, dt, 0.010, 0.040)
        FreeVoiceChannel.ease(&eOpen, g * rawOpen, dt, 0.020, 0.030)
        FreeVoiceChannel.ease(&eBright, g * rawBright, dt, 0.020, 0.030)
        let fluxT = g * (1 - expf(-max(0, fluxRaw - 0.04) / 0.30))
        // Verschlusspause (Puffer praktisch still): Anschlag-Reste des vorigen Lauts klingen schnell ab, damit ein frischer Plosiv
        // nie auf dem ausklingenden Flux/Höhenanteil des Vorlauts aufsetzt (Anschlag-Klick beim Abbruch des Vokals inklusive)
        let pause = gateT < 0.10
        FreeVoiceChannel.ease(&eFlux, fluxT, dt, 0.004, pause ? 0.012 : 0.055)
        // Höhenanteil des Anschlags: gilt, bis ein mindestens so starker Anschlag kommt (Halten klingt mit 40 ms ab). So
        // überschreiben leise Folge-Sprünge den hellen Anteil nicht, egal wo im Puffer der Anschlag lag. Ein frischer Anschlag
        // setzt den Höhenanteil sofort (kein Nachschleifen des alten Lauts). Direkt nach einem hellen Plosiv (T/K/S-Burst) hält
        // der Höhenanteil 75 ms gegen den stärkeren, aber dumpferen Vokal-Wiedereinsatz; eine Pause beendet das Halten.
        fluxHold = pause ? 0 : max(0, fluxHold - dt)
        fluxLatch *= expf(-dt / (pause ? 0.008 : 0.040))
        if pause { eFluxHigh *= expf(-dt / 0.025) }
        if fluxLatch < 1e-6 { fluxLatch = 0 }
        if abs(eFluxHigh) < 1e-12 { eFluxHigh = 0 }
        if fluxRaw > 0.06 && g > 0.3 && fluxRaw >= fluxLatch {
            fluxLatch = fluxRaw
            let share = linHigh / max(1e-12, linLow + linHigh)
            if !(fluxHold > 0 && share < eFluxHigh) { eFluxHigh = share }
            if share >= 0.5 { fluxHold = 0.075 }
        }
    }

    /// Normierte Autokorrelation (NSDF) über die letzten 512 dezimierten Samples, Lags 75–420 Hz, erster Gipfel ≥ 85 % des Maximums.
    /// Liefert die Klarheit der Periodizität (0 = Rauschen/Stille, 1 = streng periodisch).
    private func analyzePitch(gate g: Float, dt: Float) -> Float {
        let L = FreeVoiceChannel.pitchLen
        guard pFilled == L else { return 0 }
        for i in 0..<L {
            var j = pPos + i; if j >= L { j -= L }
            pLin[i] = pRing[j]
        }
        let fs = Float(rate) / Float(decim)
        let lagMin = max(2, Int(fs / 420)), lagMax = min(L / 2, Int((fs / 75).rounded(.up)))
        let W = L - lagMax
        var e0: Float = 0
        vDSP_svesq(pLin, 1, &e0, vDSP_Length(W))
        var best: Float = 0
        if e0 > 1e-9 {
            for tau in lagMin...lagMax {
                var r: Float = 0, e1: Float = 0
                vDSP_dotpr(pLin, 1, pLin + tau, 1, &r, vDSP_Length(W))
                vDSP_svesq(pLin + tau, 1, &e1, vDSP_Length(W))
                let v = 2 * r / max(e0 + e1, 1e-12)
                nsdf[tau] = v
                best = max(best, v)
            }
        }
        var f0: Float = 0, clarity: Float = 0
        if best > 0.5 {
            let thr = 0.85 * best
            var tau = lagMin + 1
            while tau < lagMax {
                if nsdf[tau] >= thr && nsdf[tau] >= nsdf[tau - 1] && nsdf[tau] >= nsdf[tau + 1] {
                    let a = nsdf[tau - 1], b = nsdf[tau], c = nsdf[tau + 1]
                    let den = a - 2 * b + c
                    let off = abs(den) > 1e-9 ? max(-0.5, min(0.5, 0.5 * (a - c) / den)) : 0
                    f0 = fs / (Float(tau) + off)
                    clarity = b
                    break
                }
                tau += 1
            }
        }
        let voicedNow = f0 >= 70 && f0 <= 440 && clarity > 0.62 && g > 0.5
        FreeVoiceChannel.ease(&eVoiced, voicedNow ? g * FreeVoiceChannel.smooth(0.62, 0.92, clarity) : 0, dt, 0.015, 0.06)
        if voicedNow {
            let st = 12 * log2f(f0 / 100)
            if !pitchMeanSet { pitchMean = st; pitchMeanSet = true } else { pitchMean += (st - pitchMean) * (1 - expf(-dt / 2.0)) }
            lastF0 = f0
            FreeVoiceChannel.ease(&ePitch, max(-1, min(1, (st - pitchMean) / 5)), dt, 0.035, 0.035)
        } else {
            ePitch *= expf(-dt / 0.30)
            if abs(ePitch) < 1e-12 { ePitch = 0 }
        }
        return best > 0.5 ? max(clarity, best * 0.9) : max(0, best)
    }
}
