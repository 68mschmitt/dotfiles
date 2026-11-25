// Audio.swift: default-output volume and mute through CoreAudio, shared by
// bar_volume (the CLI for scripts) and barsd (scroll + volume_change, in-process,
// so a wheel tick never forks). Shared functions only, no top-level code.
// Volume is the virtual main volume (what the menu bar and osascript show).
import AudioToolbox   // kAudioHardwareServiceDeviceProperty_VirtualMainVolume
import CoreAudio

struct VolumeState: Equatable {
    var volume: Int    // 0-100
    var muted: Bool
    var line: String { "\(volume) \(muted ? 1 : 0)" }
}

private func address(_ selector: AudioObjectPropertySelector,
                     _ scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
private let volumeAddress = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
private let muteAddress = address(kAudioDevicePropertyMute)

func defaultOutputDevice() -> AudioObjectID? {
    var a = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
    var id = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr,
          id != kAudioObjectUnknown else { return nil }
    return id
}

// The HAL synthesises the virtual main volume from the channel volumes on
// devices without a main control, so plain AudioObject calls work for both.
private func settable(_ dev: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> Bool {
    var a = addr, s: DarwinBoolean = false
    return AudioObjectHasProperty(dev, &a) && AudioObjectIsPropertySettable(dev, &a, &s) == noErr && s.boolValue
}

private func state(_ dev: AudioObjectID) -> VolumeState? {
    var a = volumeAddress, v: Float32 = 0, size = UInt32(MemoryLayout<Float32>.size)
    guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr else { return nil }
    var m = muteAddress, muted: UInt32 = 0
    size = UInt32(MemoryLayout<UInt32>.size)
    if !AudioObjectHasProperty(dev, &m) || AudioObjectGetPropertyData(dev, &m, 0, nil, &size, &muted) != noErr { muted = 0 }
    return VolumeState(volume: Int((v * 100).rounded()), muted: muted != 0)
}
private func setVolume(_ dev: AudioObjectID, _ volume: Int) {
    var a = volumeAddress, v = Float32(min(max(volume, 0), 100)) / 100
    _ = AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
}
private func setMute(_ dev: AudioObjectID, _ on: Bool) {
    guard settable(dev, muteAddress) else { return }
    var a = muteAddress, m: UInt32 = on ? 1 : 0
    _ = AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
}

// All of these act on the default output (`device` is for tests) and return nil
// when it has no settable volume (some docks and HDMI outputs); callers then
// leave the label alone.
private func output(_ device: AudioObjectID?) -> AudioObjectID? {
    guard let dev = device ?? defaultOutputDevice(), settable(dev, volumeAddress) else { return nil }
    return dev
}
func readVolume(device: AudioObjectID? = nil) -> VolumeState? {
    guard let dev = output(device) else { return nil }
    return state(dev)
}
func setOutputVolume(_ volume: Int, device: AudioObjectID? = nil) -> VolumeState? {
    guard let dev = output(device) else { return nil }
    setVolume(dev, volume)
    return state(dev)
}
// Relative and clamped; a positive step while muted also unmutes. Devices snap
// to their own steps (the BlackShark headset: 65 reads back as 66), so a small
// step keeps going until the level moves or hits 0/100.
func stepOutputVolume(_ delta: Int, device: AudioObjectID? = nil) -> VolumeState? {
    guard let dev = output(device), let cur = state(dev) else { return nil }
    var target = cur.volume
    for _ in 0..<10 where delta != 0 {
        target = min(max(target + delta, 0), 100)
        setVolume(dev, target)
        if state(dev)?.volume != cur.volume || target == 0 || target == 100 { break }
    }
    if delta > 0 && cur.muted { setMute(dev, false) }
    return state(dev)
}
// on: nil toggles.
func setOutputMute(_ on: Bool?, device: AudioObjectID? = nil) -> VolumeState? {
    guard let dev = output(device), let cur = state(dev) else { return nil }
    setMute(dev, on ?? !cur.muted)
    return state(dev)
}

// Output devices in HAL order (same order and names as SwitchAudioSource -a -t output).
func outputDevices() -> [(name: String, isDefault: Bool)] {
    var a = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal), size: UInt32 = 0
    let sys = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return [] }
    let def = defaultOutputDevice()
    return ids.compactMap { id in
        var s = address(kAudioDevicePropertyStreams), n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &s, 0, nil, &n) == noErr, n > 0 else { return nil }
        var p = address(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal)
        var name: Unmanaged<CFString>?
        var len = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &p, 0, nil, &len, &name) == noErr, let cf = name?.takeRetainedValue() else { return nil }
        var buf = [CChar](repeating: 0, count: 512)
        guard CFStringGetCString(cf, &buf, buf.count, CFStringBuiltInEncodings.UTF8.rawValue) else { return nil }
        return (String(cString: buf), id == def)
    }
}
