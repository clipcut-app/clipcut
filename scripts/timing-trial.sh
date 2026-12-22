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
one no-monitors $posted
one heard-twice $posted
one "" $posted
