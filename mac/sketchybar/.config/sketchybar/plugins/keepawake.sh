#!/bin/bash
# Keep awake: `keepawake.sh start <secs>` runs caffeinate -di for that long (the
# battery popup rows), `keepawake.sh stop` (or a click on the keepawake item)
# ends it. State: ~/.cache/sketchybar/keepawake = "<pid>\t<end_epoch>". barsd
# shows the countdown on the keepawake item each minute and cleans up the file
# once caffeinate is gone; caffeinate is reparented, so it survives a reload.
source "$HOME/.config/sketchybar/plugins/lib.sh"
handle_hover && exit 0
F="$STATE_DIR/keepawake"

stop_session() {
  local pid end
  [ -f "$F" ] && IFS=$'\t' read -r pid end < "$F"
  # only kill the pid if it is still our caffeinate (pids get reused)
  [[ $pid =~ ^[0-9]+$ ]] && [ "$(ps -o comm= -p "$pid" 2>/dev/null)" = /usr/bin/caffeinate ] && kill "$pid" 2>/dev/null
  rm -f "$F"
}

case "$1" in
  start)
    secs="$2"
    [[ $secs =~ ^[0-9]+$ ]] && [ "$secs" -gt 0 ] || exit 1
    stop_session
    mkdir -p "$STATE_DIR"
    nohup /usr/bin/caffeinate -di -t "$secs" >/dev/null 2>&1 &
    printf '%s\t%s\n' $! $(( $(date +%s) + secs )) > "$F.tmp" && mv -f "$F.tmp" "$F"   # atomic for barsd
    ;;
  stop) stop_session ;;
  *) [ "$SENDER" = mouse.clicked ] || exit 0   # a click on the keepawake item stops it;
     stop_session ;;                          # other events ("forced" on reload) do nothing
esac
"$BAR_NOTIFY" keepawake
