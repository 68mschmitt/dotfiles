#!/bin/bash
# front_app popup (03 · 23): actions on the front window. Float/tile it, send it
# to a workspace on this display (⌥-click = stay), move it to another display,
# hide or quit its app (Quit acts only on ⌥-click, D5). It acts on the focused
# window of the focused workspace, i.e. what the label names at click time.
# Sends, Hide and Quit go through barsd: the window id is explicit, the stay
# cursor hold and the workspace flash run in-process, and NSRunningApplication
# needs no Automation prompt. The gather is two parallel rift-cli queries
# (~15 ms), so one fill_popup pass.
source "$HOME/.config/sketchybar/plugins/lib.sh"
[ "$SENDER" = mouse.clicked ] || exit 0
RIFT="${BARSD_RIFT_CLI:-/opt/homebrew/bin/rift-cli}"   # tests: barsd's fake rift-cli is inherited (LEARNINGS)
jq -nr --slurpfile ws <("$RIFT" query workspaces 2>/dev/null) --slurpfile ds <("$RIFT" query displays 2>/dev/null) \
  --slurpfile fa <(sketchybar --query front_app 2>/dev/null) --argjson max 14 \
  --arg rift "$RIFT" --arg bn "$BAR_NOTIFY" --arg popup "$HOME/.config/sketchybar/plugins/popup.sh" '
  def row(i; l; c; s): [i, l, c, s] | join("\t");
  def one: gsub("[\t\n\r]"; " ");
  def apps: reduce (.windows[]?.app_name | strings) as $a ([]; if index($a) != null then . else . + [$a] end);
  ($ws[0] // []) as $ws | ($ds[0] // []) as $ds | (($fa[0] // {}).label.value // "" | one) as $front
  | (($ws | map(select(.is_focused)) | first) // ($ws | map(select(.is_active)) | first)) as $f
  | if $f == null then row("󰖯"; "\($front) · Rift is not answering"; ""; "h") else
    ($f.index + 1) as $n | ($f.windows // []) as $wins | ($f.display_uuid // "" | ascii_upcase) as $here
    | (($wins | map(select(.is_focused)) | first) // ($wins | map(select(.app_name == $front)) | first) // $wins[0]) as $w
    | if $w == null then row("󰖯"; "\($front) · workspace \($n)"; ""; "h"), row(""; "No window on this workspace"; ""; "m") else
      ($w.app_name // $front | one) as $app | ($w.title // "" | one) as $t
      | ($w.id.idx | tostring) as $idx | ($w.id.pid | tostring) as $pid
      | [$ds[] | select((.uuid // "" | ascii_upcase) != $here)] as $others
      # other drawn workspaces on this display (windows, or on screen), plus the first empty one
      | [$ws[] | select((.display_uuid // "" | ascii_upcase) == $here and .index != $f.index)] as $mine
      | ([$mine[] | select(.window_count > 0 or .is_active)] + ([$mine[] | select(.window_count == 0 and (.is_active | not))] | .[0:1])
         | sort_by(.index) | .[0:($max - 6 - ($others | length))]) as $to
      | [ row("󰖯"; "\($app)\(if $t == "" then "" elif ($t | length) > 40 then " — " + $t[0:39] + "…" else " — " + $t end) · workspace \($n)"; ""; "h"),
          (if $w.is_floating then row("󰕮"; "Tile window"; "\($rift | @sh) execute window toggle-float"; "a")
           else row("󰖲"; "Float window"; "\($rift | @sh) execute window toggle-float"; "a") end),
          (if ($to | length) > 0 then row(""; "SEND TO WORKSPACE"; ""; "s") else empty end),
          ($to[] | row("󰁔"; "Workspace \(.index + 1) · \(apps | if length > 0 then join(", ") else "empty" end | one)";
                       "\($bn | @sh) send WS=\(.index + 1) WIN=\($idx) MODIFIER=\"$MODIFIER\""; "r")),
          ($others[] | row("󰍺"; "Move to \(.name // .uuid | one)";
                           "\($rift | @sh) execute display move-window --uuid \(.uuid) --window-id \($idx)"; "r")),
          row(""; "APP"; ""; "s"),
          row("󰈉"; "Hide \($app)"; "\($bn | @sh) app ACTION=hide PID=\($pid)"; "r") ]
      | . + [row("󰅖"; "Quit \($app) (⌥-click)";
                 "+[ \"$MODIFIER\" = alt ] && { \($bn | @sh) app ACTION=quit PID=\($pid); \($popup | @sh) close front_app; } || sketchybar --set front_app.row.\(length + 1) label=\"Hold ⌥ and click to quit\""; "x")]
      | .[]
    end
  end' | fill_popup "$NAME" 14 toggle
