#!/bin/bash
# media item: left click = mini-player popup (artwork, track + seek bar,
# prev/play/next, position), right click = play/pause. Scroll = output volume,
# handled in barsd. While the popup is open barsd ticks media.time/media.seek
# (`bar_notify media`); clicking the seek bar jumps there.
source "$HOME/.config/sketchybar/plugins/lib.sh"
[ "$SENDER" = mouse.clicked ] || exit 0
case "$NAME" in
  media)
    if [ "$BUTTON" = right ]; then media-control toggle-play-pause; exit 0; fi
    "$BAR_NOTIFY" media                  # position is current before the popup shows
    popup_toggle "$NAME"
    [ "$(popup_current)" = media ] && "$BAR_NOTIFY" media ;;   # now open: start the ticker
  media.seek)
    [ -f "$STATE_DIR/media" ] && [ -n "$PERCENTAGE" ] || exit 0
    IFS=$'\x1f' read -r _ _ _ _ _ _ duration _ < "$STATE_DIR/media"
    d=${duration%%.*} p=${PERCENTAGE%%.*}
    [ "${d:-0}" -gt 0 ] 2>/dev/null || exit 0
    pos=$(( d * p / 100 ))
    media-control seek "$pos"
    "$BAR_NOTIFY" media SEEK="$pos" ;;   # hold the new position until the stream reports it
esac
exit 0
