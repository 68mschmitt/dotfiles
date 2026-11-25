// bar_volume: default output volume and mute for scripts, through CoreAudio
// (helpers/audio/Audio.swift; barsd does the same in-process for scroll).
//   bar_volume get                 -> "74 0"   (<volume 0-100> <muted 0|1>)
//   bar_volume set <0-100>         -> sets, prints the new state
//   bar_volume step <±N>           -> relative, clamped; N>0 while muted also unmutes
//   bar_volume mute on|off|toggle  -> prints the new state
//   bar_volume devices             -> "<1 = default|0>\t<name>" per output device
//   bar_volume inputs              -> "<1 = default|0>\t<muted 1|0|->\t<uid>\t<name>" per input
//                                     device (- = no mute control)
// Exit 0 ok, 1 usage, 2 the default output has no settable volume (some docks/HDMI).
//   make -C ~/.config/sketchybar/helpers   ->  bin/bar_volume
import Darwin

let args = Array(CommandLine.arguments.dropFirst())
func usage() -> Never {
    fputs("usage: bar_volume get | set <0-100> | step <±N> | mute on|off|toggle | devices | inputs\n", stderr)
    exit(1)
}
func arg(_ i: Int) -> String? { i < args.count ? args[i] : nil }

var result: VolumeState?
switch (arg(0), arg(1)) {
case ("get", nil):
    result = readVolume()
case ("set", let v?):
    guard let n = Int(v), (0...100).contains(n) else { usage() }
    result = setOutputVolume(n)
case ("step", let v?):
    guard let n = Int(v) else { usage() }   // accepts "+5"
    result = stepOutputVolume(n)
case ("mute", "on"): result = setOutputMute(true)
case ("mute", "off"): result = setOutputMute(false)
case ("mute", "toggle"): result = setOutputMute(nil)
case ("devices", nil):
    for d in outputDevices() { print("\(d.isDefault ? 1 : 0)\t\(d.name)") }
    exit(0)
case ("inputs", nil):
    for d in audioDevices(input: true) {
        let m = inputMuted(d.id).map { $0 ? "1" : "0" } ?? "-"
        print("\(d.isDefault ? 1 : 0)\t\(m)\t\(d.uid)\t\(d.name)")
    }
    exit(0)
default:
    usage()
}
guard let s = result else {
    fputs("bar_volume: the default output has no settable volume\n", stderr)
    exit(2)
}
print(s.line)
