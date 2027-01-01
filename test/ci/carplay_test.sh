#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# scripts/ci/carplay.sh against a made-up car: a touch that is lost is made
# again, a picture that does not come is taken again, a screen that never opens
# is the machine's, and anything else the car shows or the app gets is a red of
# ours.
#
#   bash test/ci/carplay_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"

bin="$scratch/bin"
mkdir -p "$bin"
cat > "$bin/osascript" <<'SH'
#!/usr/bin/env bash
[[ "$*" == *'click menu item "CarPlay"'* ]] && echo x >> "$CAR_DIR/opens"
if [[ $FAULT == slow && "$*" == *AXRaise* && ! -e $CAR_DIR/there ]]; then touch "$CAR_DIR/there"; exit 1; fi
echo '100 200'
SH
printf '#!/usr/bin/env bash\n' > "$bin/open"
printf '#!/usr/bin/env bash\necho /Xcode\n' > "$bin/xcode-select"
cat > "$bin/xcrun" <<'SH'
#!/usr/bin/env bash
[[ "$*" == *'list runtimes'* ]] &&
  echo '{"runtimes":[{"isAvailable":true,"version":"26.5","platform":"iOS","identifier":"ios-26-5"}]}'
[[ "$*" == *' create '* ]] && echo udid
exit 0
SH
# The car: its state is a folder of files, FAULT what is wrong with it, in
# one word or more.
cat > "$scratch/screen" <<'SH'
#!/usr/bin/env bash
cd "$CAR_DIR"
get() { cat "$1" 2> /dev/null || echo "$2"; }
has() { [[ " $FAULT " == *" $1 "* ]]; }
open=$(get open 0) track=$(get track 1) playing=$(get playing 1)
if [[ $1 == read ]]; then
  [[ $FAULT == stuck && $track == 2 && ! -e stuck ]] && { touch stuck; /bin/sleep 4; exit; }
  [[ $FAULT == dark || ($FAULT == dim && $(grep -c . opens) == 1) ]] && { echo none; exit; }
  ((open)) || { echo 'blue | 1:20 | Messages | Calendar'; exit; }
  has gone && ((!playing)) && exit
  if has blank; then # every other picture
    if [[ -e blank ]]; then rm blank; else touch blank; exit; fi
  fi
  has slowly && (($(date +%s) < $(get open 0) + 5)) && { echo 'blue | 1:20'; exit; }
  ((playing)) && ! has frozen && echo $(($(get time 10) + 1)) > time
  ((!playing)) && has late && (($(get late 0) < 2)) && { echo $(($(get late 0) + 1)) > late; echo $(($(get time 10) + 1)) > time; }
  # The look that opens, and the one the texts are read from.
  has untimed && (($(get untimed 0) < 2)) && { echo $(($(get untimed 0) + 1)) > untimed; echo 'green | 1:20 | Morning mix | Artist 1 | Car test'; exit; }
  text=('' 'green | 1:20 | Morning mix | Artist 1' 'red | 1:20 | Road trip | Artist 2')
  has stale && track=1
  echo "${text[track]} | Car test | 0:$(get time 10) € | -9:$((60 - $(get time 10)))"
  exit
fi
echo x >> touches
n=$(grep -c . touches)
[[ $FAULT == numb && $(grep -c . opens) == 1 ]] && exit
[[ $FAULT == shut || ($FAULT == lost && $((n % 2)) == 1) ]] && exit
said() { echo "MediaSessionCommand.$1" >> commands.txt; }
case $2 in
  310) date +%s > open ;;
  459) [[ $FAULT == deaf ]] && exit
    [[ $FAULT == other ]] && { said stop; exit; }
    said next; echo 2 > track; echo 10 > time ;;
  351) if ((playing)); then said pause; has runs || echo 0 > playing; else said play; echo 1 > playing; fi ;;
  242) said previous; echo 1 > track ;;
esac
SH
printf '#!/usr/bin/env bash\ncp "%s" "${@: -1}"\n' "$scratch/screen" > "$bin/swiftc"
printf '#!/usr/bin/env bash\n:\n' > "$bin/sleep"
chmod +x "$bin"/* "$scratch/screen"

car() { # fault
  CAR_DIR="$(mktemp -d "$scratch/car.XXXX")" FAULT="$1" MAK_CAR_WAIT=3 PATH="$bin:$PATH" \
    bash "$repo_root/scripts/ci/carplay.sh" Runner.app 2>&1 | tail -1 | sed 's/ at .*//;s/: the car.*//'
}
i=0
while IFS='|' read -r name fault want; do
  i=$((i + 1))
  echo "$name|$want" > "$scratch/want.$i"
  car "$fault" > "$scratch/got.$i" &
done <<'CASES'
a car that does all it should||CarPlay: all as it should be
every other touch lost|lost|CarPlay: all as it should be
a screen that never opens is the machine's|shut|::error::the simulator of CarPlay did not open
a car that stays black is opened again|dim|CarPlay: all as it should be
a car that takes no touch is opened again|numb|CarPlay: all as it should be
a window that comes late is waited for|slow|CarPlay: all as it should be
a picture that takes all the time is one look|stuck|CarPlay: all as it should be
one that is always black is the machine's|dark|::error::the simulator of CarPlay did not open
a button that never reaches the app|deaf|::error title=CarPlay::next never reached the app, in three touches
another command reaches the app|other|::error title=CarPlay::next reached the app as MediaSessionCommand.stop 
the car keeps the track before|stale|::error title=CarPlay::next goes to the second track
a position that does not move|frozen|::error title=CarPlay::the position stays
a pause that stops nothing|runs|::error title=CarPlay::paused
every other picture empty|blank|CarPlay: all as it should be
every other picture empty, and a pause that stops nothing|blank runs|::error title=CarPlay::paused
every other picture empty, and the track before|blank stale|::error title=CarPlay::next goes to the second track
no picture any more|gone|::error title=CarPlay::no picture of the car came, in five tries
a Now Playing that fills late|slowly|CarPlay: all as it should be
a car that follows the pause late|late|CarPlay: all as it should be
a time that is not read once|untimed|CarPlay: all as it should be
a time that is not read once and does not move|untimed frozen|::error title=CarPlay::the position stays
CASES
wait
for n in $(seq "$i"); do
  IFS='|' read -r name want < "$scratch/want.$n"
  expect_eq "$name" "$want" "$(cat "$scratch/got.$n")"
done

finish
