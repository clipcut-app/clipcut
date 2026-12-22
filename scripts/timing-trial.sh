# Temporary, for #277.
one() {  # bug, test
  TRIAL_BUG=$1 python3 scripts/run-tests.py --limit ${LIMIT:-100} -- swift test --skip-build --filter "$2" > out.log 2>&1
  echo "TRIAL bug=${1:-none} test=$2 exit=$?"
  grep -E "recorded an issue|QA window|Test run with|NOTE|started\\.|passed after" out.log | cut -c1-330
}
stop=stopWakesAConsumerWaitingForTheNextFrame
read=readingWhereAWindowIsIsCheapAndThrottled
still=aListenerPlacesTheStillPointerAndStops
any=listenersStoppedAtAnyMomentEndCleanly
filmed=aWindowIsFilmedUntilItCloses
owner=aWindowNumberOwnedByAnotherProcessIsNotFilmed
sized=aResizedWindowIsScaledToFitFromTheTopLeft
new="$stop|$read|$still|$any|$filmed|$owner|$sized"
posted=postedClicksAndScrollsAreHeard
touch started
one "" $posted
one no-monitors $posted
one heard-twice $posted
one timer-kept $any
cores=$(sysctl -n hw.ncpu)
echo "TRIAL busy: $((cores * 6)) spinning processes on $cores cores"
pids=()
for _ in $(seq $((cores * 6))); do yes > /dev/null & pids+=($!); done
for _ in 1 2 3 4 5 6 7; do
  LIMIT=300 one "" ClipCutCaptureTests
  grep -q "Test run with" out.log || { echo "TRIAL cut short"; grep -v "◇\|✔" out.log | tail -40; }
done
kill "${pids[@]}"
python3 scripts/show-crash-reports.py started crash-reports
