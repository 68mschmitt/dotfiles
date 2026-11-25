// bar_wifi: print the Wi-Fi signal as "<rssi> <noise>" (dBm) from CoreWLAN.
// rssiValue()/noiseMeasurement() need no permission (ssid() would need Location
// Services, which never prompts for a CLI tool, so the name comes from ipconfig).
// Exit 2 when Wi-Fi is off or not associated (no interface, or rssi 0).
//   make -C ~/.config/sketchybar/helpers   ->  bin/bar_wifi
import CoreWLAN
import Foundation

guard let wifi = CWWiFiClient.shared().interface(), wifi.rssiValue() != 0 else { exit(2) }
print("\(wifi.rssiValue()) \(wifi.noiseMeasurement())")
