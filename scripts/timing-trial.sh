# Temporary, for #277.
one() {  # bug, test
  TRIAL_BUG=$1 python3 scripts/run-tests.py --limit 100 -- swift test --skip-build --filter "$2" > out.log 2>&1
  echo "TRIAL bug=${1:-none} test=$2 exit=$?"
  grep -E "recorded an issue|QA window|Test run with" out.log | cut -c1-330
}
stop=stopWakesAConsumerWaitingForTheNextFrame
read=readingWhereAWindowIsIsCheapAndThrottled
still=aListenerPlacesTheStillPointerAndStops
any=listenersStoppedAtAnyMomentEndCleanly
filmed=aWindowIsFilmedUntilItCloses
owner=aWindowNumberOwnedByAnotherProcessIsNotFilmed
sized=aResizedWindowIsScaledToFitFromTheTopLeft
new="$stop|$read|$still|$any|$filmed|$owner|$sized"
one "" "$new"
one long-sleep $stop
one stop-not-checked $stop
one whole-list $read
one slow-read $read
one no-throttle $read
one long-throttle $read
one reads-on $still
one timer-kept $any
one close-is-an-error $filmed
one any-owner $owner
one stretched $sized
cores=$(sysctl -n hw.ncpu)
echo "TRIAL busy: $((cores * 6)) spinning processes on $cores cores"
pids=()
for _ in $(seq $((cores * 6))); do yes > /dev/null & pids+=($!); done
for _ in 1 2 3 4 5 6; do one "" "$new"; one "" OldTimingTests; done
kill "${pids[@]}"
