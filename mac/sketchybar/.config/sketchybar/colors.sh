#!/bin/bash
# Shared palette + layout constants (sourced by sketchybarrc and plugins).
export WHITE=0xffcad3f5
export GREY=0x80a5adcb
export DARK=0xff1e1e2e
export ACCENT=0xff8aadf4
export RED=0xffed8796
export ORANGE=0xfff5a97f
export YELLOW=0xffeed49f
export GREEN=0xffa6da95
export BADGE_RED=0xffe5484d
export BADGE_QUIET=0xff494d64      # badge pills during a call (barsd callMode; packet 05 focus too)

export BAR_BG=0xff181926           # solid bar under the islands
export BAR_BORDER=0xff24273a
export ISLAND_BG=0xff24273a
export ISLAND_BORDER=0xff363a4f
export POPUP_BG=0xf5181926
export POPUP_BORDER=0xff363a4f
export HOVER=$ACCENT
export FOCUS_RING=$ACCENT         # focus block ring on the clock (barsd, packet 05)

export WS_FOCUSED_BG=$ACCENT       # focused workspace with windows
export WS_FOCUSED_EMPTY_BG=0x608aadf4
export WS_VISIBLE_BG=0x40ffffff
export WS_VISIBLE_EMPTY_BG=0x18ffffff

