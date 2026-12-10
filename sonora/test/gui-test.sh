#!/bin/sh
# gui-test.sh MODE [VALUE]: run one of Sonora's built-in GUI tests on the quad, in its GUI
# session (run it through tools/gui-run). The app drives itself (SNAppController's
# SonoraTest* modes), logs "TEST ..." lines and takes its own screenshots.
#
#   MODE      what it does                                        VALUE (default)
#   Album     playback smoke test: play, next, seek, pause        album ratingKey
#   Nav       walk-through: every Settings page, downloads, DJs   artist ratingKey
#   Saver     a real screen saver: window off screen, art after   1
#   Mix       Home's first mix: shuffled, Recently Played         1
#   NP        Now Playing layout, two sizes, with/without queue   1
#   Level     Leveling preamp heard mid-song                      1
#   Player    Player settings, speed, skip, limiter, Side by Side 1
#   Look      Theme, font size, Home Screen editor, previews      1
#   Quality   server conversion (Opus), radio degrees, autoplay   1
#   Menus     40 in-window menus opened and closed                1
#   Jump      Up Next double-click updates Now Playing            1
#   Gallery   README screenshots (bigger window)                  artist,album ratingKeys
#
# Output: the TEST lines on stdout; log in /tmp/sonora-<mode>.log, screenshots in
# /tmp/sonora-<mode>/ (crop the window: sips -c H W --cropOffset 22 120). Signs in with
# plexcli's files in ~/.config/ppc/sonora (the dev-only SonoraDevSecretsDir setting; no
# secret on any command line). The ratingKeys are from the developer's own library.
set -u
MODE=${1:?usage: gui-test.sh MODE [VALUE]}
case $MODE in
  Album) VAL=${2:-216993} ;; Nav) VAL=${2:-216979} ;; Gallery) VAL=${2:-216979,216993} ;; *) VAL=${2:-1} ;;
esac
S=io.github.cmstuberg.Sonora
APP=${SONORA_APP:-$HOME/ppc-wip/sonora/Star/build/Sonora.app}
D=$HOME/.config/ppc/sonora
lower=$(echo $MODE | tr A-Z a-z)
LOG=/tmp/sonora-$lower.log
SHOTS=/tmp/sonora-$lower
rm -rf "$SHOTS" "$LOG"; mkdir -p "$SHOTS"
defaults write $S CacheBytes 150000000            # small: the cache trims itself during the test
defaults write $S SonoraDevSecretsDir "$D"
defaults write $S PlexClientIdentifier "$(cat $D/client-id)"
defaults write $S PlexServerURL "$(cat $D/server)"
defaults write $S PlexServerName "Home Server"
defaults write $S SonoraTest$MODE "$VAL"
defaults write $S SonoraTestShots "$SHOTS"
defaults delete $S ShowTitleBar 2>/dev/null
if [ $MODE = Gallery ]; then
  defaults write $S "NSWindow Frame SonoraMainBare" "120 118 1180 760 0 0 1440 878 "
else
  defaults write $S "NSWindow Frame SonoraMainBare" "120 820 1000 640 0 0 1440 878 "   # above the screen: must come back on
fi
osascript -e 'tell application "Finder" to close every window' -e 'tell application "iCal" to quit' \
          -e 'tell application "System Preferences" to quit' >/dev/null 2>&1
was=$(osascript -e "output muted of (get volume settings)")
osascript -e "set volume with output muted"
SONORA_NO_LOGFILE=1 "$APP/Contents/MacOS/Sonora" > "$LOG" 2>&1 &
pid=$!
i=0
while kill -0 $pid 2>/dev/null && [ $i -lt 170 ]; do sleep 1; i=$((i+1)); done
kill $pid 2>/dev/null && echo "(killed after ${i}s)"
[ "$was" = "false" ] && osascript -e "set volume without output muted"
defaults delete $S SonoraTest$MODE
defaults delete $S SonoraTestShots
grep -E "TEST|Sonora:|xception" "$LOG" | sed -E 's/^[0-9-]+ [0-9:.]+ Sonora\[[0-9:a-f]+\] //'
