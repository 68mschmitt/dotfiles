// Audio.swift: default-output volume and mute, input devices and input mute,
// through CoreAudio, shared by bar_volume (the CLI for scripts) and barsd (scroll,
// volume_change and the mic mute, in-process, so a wheel tick never forks).
// Shared functions only, no top-level code.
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

private let inputMuteAddress = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput)
private let systemObject = AudioObjectID(kAudioObjectSystemObject)
let defaultInputAddress = address(kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal)
let defaultOutputAddress = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)

func defaultOutputDevice() -> AudioObjectID? { defaultDevice(defaultOutputAddress) }
func defaultInputDevice() -> AudioObjectID? { defaultDevice(defaultInputAddress) }
private func defaultDevice(_ addr: AudioObjectPropertyAddress) -> AudioObjectID? {
    var a = addr
    var id = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(systemObject, &a, 0, nil, &size, &id) == noErr,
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

// Devices in HAL order (same order and names as SwitchAudioSource -a -t output|input).
struct AudioDevice { var id: AudioObjectID, name: String, uid: String, isDefault: Bool }
private func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var p = address(selector, kAudioObjectPropertyScopeGlobal)
    var str: Unmanaged<CFString>?
    var len = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &p, 0, nil, &len, &str) == noErr, let cf = str?.takeRetainedValue() else { return nil }
    return cf as String
}
func deviceName(_ id: AudioObjectID) -> String? { string(id, kAudioObjectPropertyName) }
private func hasStreams(_ id: AudioObjectID, input: Bool) -> Bool {
    var s = address(kAudioDevicePropertyStreams, input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput), n: UInt32 = 0
    return AudioObjectGetPropertyDataSize(id, &s, 0, nil, &n) == noErr && n > 0
}
private func allDevices() -> [AudioObjectID] {
    var a = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(systemObject, &a, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(systemObject, &a, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
}
func audioDevices(input: Bool) -> [AudioDevice] {
    let def = input ? defaultInputDevice() : defaultOutputDevice()
    return allDevices().compactMap { id in
        guard hasStreams(id, input: input), let name = deviceName(id) else { return nil }
        return AudioDevice(id: id, name: name, uid: string(id, kAudioDevicePropertyDeviceUID) ?? "", isDefault: id == def)
    }
}
func outputDevices() -> [(name: String, isDefault: Bool)] { audioDevices(input: false).map { ($0.name, $0.isDefault) } }

// Input mute (the main element, which SwitchAudioSource -t input -m sets).
// nil: the device has no mute control (virtual devices such as Teams' or Zoom's).
func inputMuted(_ dev: AudioObjectID) -> Bool? {
    var a = inputMuteAddress, m: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectHasProperty(dev, &a), AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &m) == noErr else { return nil }
    return m != 0
}
@discardableResult func setInputMute(_ dev: AudioObjectID, _ on: Bool) -> Bool {
    guard settable(dev, inputMuteAddress) else { return false }
    var a = inputMuteAddress, m: UInt32 = on ? 1 : 0
    return AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m) == noErr
}
// Some app is recording from some input (sketchybar-events' MIC=on rule).
func inputInUse() -> Bool {
    allDevices().contains { id in
        var a = address(kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal)
        var v: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return hasStreams(id, input: true) && AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr && v != 0
    }
}

// Listeners (C procs, so removal matches by proc + client data).
func watch(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ proc: AudioObjectPropertyListenerProc, on: Bool = true) {
    var a = addr
    if on { AudioObjectAddPropertyListener(id, &a, proc, nil) } else { AudioObjectRemovePropertyListener(id, &a, proc, nil) }
}
func watchSystem(_ addr: AudioObjectPropertyAddress, _ proc: AudioObjectPropertyListenerProc) { watch(systemObject, addr, proc) }
func watchInputMute(_ dev: AudioObjectID, _ proc: AudioObjectPropertyListenerProc, on: Bool) { watch(dev, inputMuteAddress, proc, on: on) }
