import CoreAudio
import AudioToolbox

protocol MediaOutput {
    func defaultDevice() -> AudioDeviceID?
    func mute(_ device: AudioDeviceID) -> UInt32?
    func volume(_ device: AudioDeviceID) -> Float32?
    func setMute(_ value: UInt32, device: AudioDeviceID) -> Bool
    func setVolume(_ value: Float32, device: AudioDeviceID) -> Bool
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

    func defaultDevice() -> AudioDeviceID? {
        read(AudioDeviceID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
             initial: AudioDeviceID(0), scope: kAudioObjectPropertyScopeGlobal)
    }
    func mute(_ device: AudioDeviceID) -> UInt32? { read(device, kAudioDevicePropertyMute, initial: UInt32(0)) }
    func volume(_ device: AudioDeviceID) -> Float32? { read(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, initial: Float32(0)) }
    func setMute(_ value: UInt32, device: AudioDeviceID) -> Bool { write(value, device, kAudioDevicePropertyMute) }
    func setVolume(_ value: Float32, device: AudioDeviceID) -> Bool { write(value, device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume) }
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

    func begin() {
        guard !restricted, change == nil, let id = backend.defaultDevice(), id != kAudioObjectUnknown else { return }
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
