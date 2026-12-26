import CoreAudio
import AudioToolbox
import Foundation

protocol MediaOutput {
    func defaultDevice() -> AudioDeviceID?
    func mute(_ device: AudioDeviceID) -> UInt32?
    func volume(_ device: AudioDeviceID) -> Float32?
    func setMute(_ value: UInt32, device: AudioDeviceID) -> Bool
    func setVolume(_ value: Float32, device: AudioDeviceID) -> Bool
    /// Gibt gerade irgendein Prozess über dieses Gerät Ton aus?
    func isRunningSomewhere(_ device: AudioDeviceID) -> Bool
    /// Dieselbe Frage für das aktuelle Standard-Ausgabegerät.
    func isDefaultRunning() -> Bool
    func transportType(_ device: AudioDeviceID) -> UInt32?
    /// Zeit von der Übergabe an CoreAudio bis zum hörbaren Ton, wie das Gerät sie meldet.
    func outputLatencySeconds(_ device: AudioDeviceID) -> TimeInterval
}

/// Ohne eigene Auskunft gilt das Gerät als aktiv und latenzfrei.
extension MediaOutput {
    func isRunningSomewhere(_ device: AudioDeviceID) -> Bool { true }
    func isDefaultRunning() -> Bool { true }
    func transportType(_ device: AudioDeviceID) -> UInt32? { nil }
    func outputLatencySeconds(_ device: AudioDeviceID) -> TimeInterval { 0 }
}

struct CoreAudioOutput: MediaOutput {
    private func read<T>(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector, initial: T,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { bytes in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, bytes.baseAddress!)
        }
        return status == noErr && size == MemoryLayout<T>.size ? value : nil
    }

    private func write<T>(_ value: T, _ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var writable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(device, &address, &writable) == noErr, writable.boolValue else { return false }
        return withUnsafeBytes(of: value) { bytes in
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(bytes.count), bytes.baseAddress!) == noErr
        }
    }

    private func systemDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        read(AudioDeviceID(kAudioObjectSystemObject), selector, initial: AudioDeviceID(0), scope: kAudioObjectPropertyScopeGlobal)
    }

    func defaultDevice() -> AudioDeviceID? { systemDevice(kAudioHardwarePropertyDefaultOutputDevice) }
    /// Ausgabegerät für Systemtöne (Systemeinstellungen → Ton → „Toneffekte abspielen über“).
    func defaultSystemOutputDevice() -> AudioDeviceID? {
        systemDevice(kAudioHardwarePropertyDefaultSystemOutputDevice).flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }
    func mute(_ device: AudioDeviceID) -> UInt32? { read(device, kAudioDevicePropertyMute, initial: UInt32(0)) }
    func volume(_ device: AudioDeviceID) -> Float32? { read(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, initial: Float32(0)) }
    func setMute(_ value: UInt32, device: AudioDeviceID) -> Bool { write(value, device, kAudioDevicePropertyMute) }
    func setVolume(_ value: Float32, device: AudioDeviceID) -> Bool { write(value, device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume) }

    // Nicht lesbar -> aktiv: dann bleibt es beim Stummschalten.
    func isRunningSomewhere(_ device: AudioDeviceID) -> Bool {
        read(device, kAudioDevicePropertyDeviceIsRunningSomewhere, initial: UInt32(0), scope: kAudioObjectPropertyScopeGlobal) != 0
    }
    func isDefaultRunning() -> Bool {
        guard let id = defaultDevice(), id != kAudioObjectUnknown else { return false }
        return isRunningSomewhere(id)
    }
    func transportType(_ device: AudioDeviceID) -> UInt32? {
        read(device, kAudioDevicePropertyTransportType, initial: UInt32(0), scope: kAudioObjectPropertyScopeGlobal)
    }
    func isAlive(_ device: AudioDeviceID) -> Bool {
        read(device, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0), scope: kAudioObjectPropertyScopeGlobal).map { $0 != 0 } ?? false
    }
    func deviceUID(_ device: AudioDeviceID) -> String? {
        let value: Unmanaged<CFString>?? = read(device, kAudioDevicePropertyDeviceUID, initial: nil, scope: kAudioObjectPropertyScopeGlobal)
        return value.flatMap { $0?.takeRetainedValue() as String? }
    }
    static func isBluetoothTransport(_ transport: UInt32?) -> Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    func outputLatencySeconds(_ device: AudioDeviceID) -> TimeInterval {
        let frames = [kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyBufferFrameSize]
            .map { read(device, $0, initial: UInt32(0)) ?? 0 }
        let rate = read(device, kAudioDevicePropertyNominalSampleRate, initial: Float64(0), scope: kAudioObjectPropertyScopeGlobal) ?? 0
        return Self.latencySeconds(frames: frames + [maxStreamLatency(device)], sampleRate: rate)
    }

    /// Ungültige Raten (0, negativ, nicht endlich) ergeben 0 statt einer unendlichen Wartezeit.
    static func latencySeconds(frames: [UInt32], sampleRate: Double) -> TimeInterval {
        guard sampleRate.isFinite, sampleRate > 0 else { return 0 }
        let seconds = frames.reduce(0.0) { $0 + Double($1) } / sampleRate
        return seconds.isFinite ? seconds : 0
    }

    private func maxStreamLatency(_ device: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr else { return 0 }
        return streams.compactMap { read($0, kAudioStreamPropertyLatency, initial: UInt32(0), scope: kAudioObjectPropertyScopeGlobal) }.max() ?? 0
    }
}

final class MediaDucking {
    private enum Change { case muted(AudioDeviceID), volume(AudioDeviceID, Float32) }
    private var change: Change?
    private let backend: MediaOutput
    private let restricted: Bool

    init(restricted: Bool, backend: MediaOutput = CoreAudioOutput()) {
        self.restricted = restricted
        self.backend = backend
    }

    /// Läuft über das Standard-Ausgabegerät gerade Ton? Im Testlauf nie, ohne das Gerät zu fragen.
    func isDefaultOutputRunning() -> Bool { !restricted && backend.isDefaultRunning() }

    func defaultOutputID() -> AudioDeviceID? {
        guard !restricted, let id = backend.defaultDevice(), id != kAudioObjectUnknown else { return nil }
        return id
    }

    func defaultOutputLatencySeconds() -> TimeInterval { defaultOutputID().map(backend.outputLatencySeconds) ?? 0 }

    func begin() {
        // Im Leerlauf gibt es nichts stummzuschalten. Das Gerät bleibt dann unberührt, auch beim Aufnahmeende.
        guard change == nil, let id = defaultOutputID(), backend.isRunningSomewhere(id) else { return }
        if let mute = backend.mute(id) {
            guard mute == 0 else { return }
            if backend.setMute(1, device: id) {
                change = .muted(id)
                return
            }
        }
        if let old = backend.volume(id), old > 0, backend.setVolume(0, device: id) {
            change = .volume(id, old)
        }
    }

    func restore() {
        switch change {
        case .muted(let id):
            if let mute = backend.mute(id), mute != 0, !backend.setMute(0, device: id) { return }
        case .volume(let id, let old):
            if let volume = backend.volume(id), volume == 0, !backend.setVolume(old, device: id) { return }
        case nil: return
        }
        change = nil
    }

    deinit { restore() }
}
