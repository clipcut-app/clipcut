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
beside="$stop|$still|$any"
one close-missed $filmed
one centred $sized
for _ in 1 2 3; do LIMIT=25 one "" "$beside|$filmed"; grep -A60 "Sample of" out.log | head -0; done
awk '/::group::Sample/,/::endgroup::/' out.log | head -500 > sample.txt
for _ in 1 2 3; do LIMIT=25 one "" "$beside|oldFilmed"; done
for _ in 1 2; do one "" $filmed; done
echo "TRIAL sample"; cat sample.txt
one "" ClipCutCaptureTests
cores=$(sysctl -n hw.ncpu)
echo "TRIAL busy: $((cores * 6)) spinning processes on $cores cores"
pids=()
for _ in $(seq $((cores * 6))); do yes > /dev/null & pids+=($!); done
for _ in 1 2 3 4; do LIMIT=300 one "" ClipCutCaptureTests; done
kill "${pids[@]}"
