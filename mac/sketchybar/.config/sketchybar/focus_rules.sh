# Focus break-through rules (packet 05, decision D2), loaded by lib.sh `focus_rules`.
# During a focus block every toast is held for the digest, except:
#   - a toast whose title starts with a FOCUS_PASS_TITLE_PREFIXES entry (gh.sh's CI failures);
#   - a direct message from a FOCUS_VIP name in a FOCUS_VIP_APPS app.
# The Join card isn't a toast, so it always shows (packet 01). In a call, call mode wins: a
# break-through is held too and shows only the call pill. The focus menu's "still gets through"
# rows are built from these lists. A new class needs the user's OK (D2).

# People whose DMs break through: names exactly as the apps show them, e.g. ("Dana Reyes").
# Yours to fill; empty = no DM gets through.
FOCUS_VIP=()

# Apps whose DMs count (bundle ids, notifications.tsv column 1) and, in the same order, the title
# of a DM there (%s = the sender's name; a match must be the whole title). From real rows
# (2026-11-30): Slack DMs read "New message from <name>", channels and group DMs "New message in
# <channel or names>". Teams group chats and channels show the chat's name with a "<sender>: "
# body; a 1:1 chat's title is the sender's name (none seen yet).
FOCUS_VIP_APPS=(com.microsoft.teams2 com.tinyspeck.slackmacgap)
FOCUS_VIP_TITLES=("%s" "New message from %s")

# Toast title prefixes that break through, and in the same order their menu row ("<icon> <label>").
FOCUS_PASS_TITLE_PREFIXES=("CI failed · ")
FOCUS_PASS_LABELS=("󰅖 CI failures on your pull requests")

# While you were away (D6): the wake/unlock card after at least this many seconds of system sleep
# or screen lock. barsd reads this line at start and on reload (a plain number).
AWAY_MIN=900
