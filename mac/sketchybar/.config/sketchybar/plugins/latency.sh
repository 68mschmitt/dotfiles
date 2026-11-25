#!/bin/bash
# Latency badge (hidden item network.lat, right of the network rate). Pings the gateway of the
# current default route (decision D2: nothing leaves the LAN; a tunnel default falls back to the
# physical one) every 30 s on AC / 120 s on battery; off in Low Power Mode (providers.sh `lat`).
# Shows after 2 bad samples in a row (avg > 150 ms or any loss), hides after 2 good ones; while
# shown the network icon is orange (network.sh reads the same state on network_iface).
# State: $STATE_DIR/latency = "bad good target" (counts reset when the target changes).
# Test: LAT_TARGET=<ip> overrides the target.
source "$HOME/.config/sketchybar/plugins/lib.sh"
case "$SENDER" in routine|forced|network_iface) ;; *) exit 0 ;; esac
F="$STATE_DIR/latency"
p=ac; [ -f "$STATE_DIR/power" ] && read -r p < "$STATE_DIR/power"
[ "$p" = lowpower ] && exit 0          # providers.sh hid the badge and cleared the state

read -r iface gw <<< "$(route -n get default 2>/dev/null | awk '/interface:/ {i=$2} /gateway:/ {g=$2} END {print i, g}')"
case "$iface" in utun*|ipsec*|ppp*)
  gw="$(netstat -rn -f inet 2>/dev/null | awk '$1=="default" && $NF !~ /^(utun|ipsec|ppp)/ {print $2; exit}')" ;;
esac
[[ $gw =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || gw=""
target="${LAT_TARGET:-$gw}"

b=0 g=0 last=""
[ -f "$F" ] && read -r b g last < "$F"
[[ $b =~ ^[0-9]+$ && $g =~ ^[0-9]+$ ]] || { b=0; g=0; }
shown=$(( b >= 2 ))
hide() { # restore the icon unless network.sh shows offline (no default route: red)
  { [ "$shown" = 1 ] || [ "$SENDER" = forced ]; } || return 0   # already hidden
  sketchybar --set network.lat drawing=off ${iface:+--set network icon.color=$WHITE}
}
if [ -z "$target" ]; then rm -f "$F"; hide; exit 0; fi

out="$(ping -c 3 -i 0.2 -t 3 "$target" 2>/dev/null)"
[[ $out =~ ([0-9.]+)%\ packet\ loss ]] || exit 0    # no statistics: no sample
loss="${BASH_REMATCH[1]%.*}"
avg=0; [[ $out =~ =\ [0-9.]+/([0-9.]+)/ ]] && avg="${BASH_REMATCH[1]%.*}"

[ "$last" = "$target" ] || { b=0; g=0; }
if [ "$loss" -gt 0 ] || [ "$avg" -gt 150 ]; then
  b=$(( b < 2 ? b + 1 : 2 )); g=0
elif [ "$b" -ge 2 ]; then
  g=$(( g + 1 )); [ "$g" -ge 2 ] && { b=0; g=0; }
else b=0; g=0; fi

echo "$b $g $target" > "$F"
[ "$b" -lt 2 ] && { hide; exit 0; }
if [ "$g" -gt 0 ]; then props=()    # first good sample while shown: keep the last bad reading
elif [ "$loss" -gt 0 ]; then props=(label="loss $loss%" background.color=$RED)
else props=(label="$avg ms" background.color=$ORANGE); fi
sketchybar $(anim) --set network.lat drawing=on "${props[@]}" --set network icon.color=$ORANGE
