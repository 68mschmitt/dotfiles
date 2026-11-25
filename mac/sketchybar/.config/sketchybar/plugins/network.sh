#!/bin/bash
# Network item: rate label/graph are set directly by helpers/bin/network_load;
# this script sets the interface icon (network_iface from providers.sh).
# Popup: download graph, interface/IP/gateway/DNS/VPN, copy IP, Wi-Fi toggle.
source "$HOME/.config/sketchybar/plugins/lib.sh"
handle_hover && exit 0
wifi_dev() { networksetup -listallhardwareports | awk '/Wi-Fi/ {getline; print $2}'; }
wifi_signal() { # bars from bar_wifi's RSSI (CoreWLAN, no permission); empty when off / not associated
  local s; s="$("$HOME/.config/sketchybar/helpers/bin/bar_wifi" 2>/dev/null)" || return 0
  s="${s%% *}"
  if [ "$s" -ge -60 ]; then echo "▂▄▆█ strong"; elif [ "$s" -ge -67 ]; then echo "▂▄▆ good"
  elif [ "$s" -ge -75 ]; then echo "▂▄ fair"; else echo "▂ weak"; fi
}
wifi_name() { # SSID, or "Wi-Fi" while macOS redacts it (decision D1: un-redacted after the user's
  # one-time `sudo ipconfig setverbose 1`); the anchor skips the BSSID line, sub() keeps " : " in names
  local n; n="$(ipconfig getsummary "$1" 2>/dev/null | awk '/^ *SSID : / {sub(/^ *SSID : /, ""); print; exit}')"
  case "$n" in ''|'<redacted>') echo Wi-Fi ;; *) printf '%s\n' "$n" ;; esac
}
case "$SENDER" in
  network_iface|forced)
    iface="${IFACE:-$(route -n get default 2>/dev/null | awk '/interface:/ {print $2}')}"
    if [ -z "$iface" ]; then icon=󰖪; col=$RED
    elif [ "$iface" = "$(wifi_dev)" ]; then icon=󰖩; col=$WHITE
    else icon=󰈀; col=$WHITE; fi
    # latency badge shown (latency.sh state "bad good target", bad >= 2): icon stays orange
    if [ -n "$iface" ] && [ -f "$STATE_DIR/latency" ] && read -r lb _ < "$STATE_DIR/latency" \
       && [ "${lb:-0}" -ge 2 ] 2>/dev/null; then col=$ORANGE; fi
    [ -z "$iface" ] && sketchybar --set "$NAME" label="offline"
    sketchybar --set "$NAME" icon="$icon" icon.color="$col" ;;
  mouse.clicked)
    # header first (~150 ms of lookups below, ~200 on Wi-Fi): one route call + the item's own
    # icon (set by network_iface) and rate; the keep pass adds the Wi-Fi name and signal
    settings="open 'x-apple.systempreferences:com.apple.Network-Settings.extension'"
    read -r iface gw <<< "$(route -n get default 2>/dev/null | awk '/interface:/ {i=$2} /gateway:/ {g=$2} END {print i, g}')"
    IFS=$'\t' read -r kicon rate <<< "$(sketchybar --query network | jq -r '[.icon.value, .label.value] | @tsv')"
    case "$kicon" in 󰖩) kind=Wi-Fi ;; *) kind=Ethernet; kicon=󰈀 ;; esac   # same rule as the full header
    popup_header "$NAME" 7 "$kicon"$'\t'"$kind · ${iface:-offline} · $rate"$'\t'"$settings"$'\th' || exit 0
    wdev="$(wifi_dev)"
    if [ "$iface" = "$wdev" ]; then kind="$(wifi_name "$wdev")"; kicon=󰖩; sig="$(wifi_signal)"
    else kind=Ethernet; kicon=󰈀; sig=""; fi
    ip="$(ipconfig getifaddr "$iface" 2>/dev/null)"
    dns="$(scutil --dns 2>/dev/null | awk '/nameserver\[0\]/ {print $3; exit}')"
    vpn="off"; vs=m
    netstat -rn -f inet 2>/dev/null | awk '$1=="default" && $NF ~ /^utun/ {f=1} END {exit !f}' && { vpn="on (tunnel)"; vs=g; }
    scutil --nc list 2>/dev/null | grep -q "(Connected)" && { vpn="on"; vs=g; }
    wpower="$(networksetup -getairportpower "$wdev" 2>/dev/null | awk '{print $NF}')"
    if [ "$wpower" = On ]; then wnext=off; wlabel="Turn Wi-Fi off"; else wnext=on; wlabel="Turn Wi-Fi on"; fi
    { printf '%s\t%s · %s · %s\t%s\th\n' "$kicon" "$kind${sig:+ · $sig}" "${iface:-offline}" "$rate" "$settings"
      # copy feedback: `+` keeps the popup open; row 2 (after the header) flips to "Copied", then closes
      [ -n "$ip" ] && printf '󰩟\tIP %s   (click to copy)\t+printf %%s %s | pbcopy; sketchybar --set %s.row.2 icon=󰄬 icon.color=%s label="Copied %s"; sleep 1.2; %s/popup.sh close %s\tr\n' \
        "$ip" "'$ip'" "$NAME" "$GREEN" "$ip" "$HOME/.config/sketchybar/plugins" "$NAME" \
        || printf '󰩟\tIP –\t\tm\n'
      printf '󰑩\tGateway %s · DNS %s\t\tm\n' "${gw:-–}" "${dns:-–}"
      printf '󰖂\tVPN %s\t\t%s\n' "$vpn" "$vs"
      [ -n "$wdev" ] && printf '󰖩\t%s\t+networksetup -setairportpower %s %s; sleep 1; $HOME/.config/sketchybar/plugins/popup.sh close %s\ta\n' "$wlabel" "$wdev" "$wnext" "$NAME"
      printf '\tNetwork settings\t%s\ta\n' "$settings"
    } | fill_popup "$NAME" 7 keep ;;
esac
