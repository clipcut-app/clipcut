#!/usr/bin/env bash
# Feeds made-up files to the code that opens projects and events files, and fails if any
# of them crashes it, takes it too long or makes it use too much memory. Needs Linux: the
# Swift toolchain for macOS has no libFuzzer.
#
#   scripts/fuzz.sh 60               a minute for each target
#   scripts/fuzz.sh 0                only the starting files, to see that the targets work
#   scripts/fuzz.sh 600 12345        with the seed of another run, to find the same again
#   scripts/fuzz.sh project <file>   one input again, with the reason it fails
#
# CI logs are public and an input that fails can be a way to attack ClipCut, so this prints
# only which target failed, how, and the seed. The input is kept in .build/fuzz/found and
# libFuzzer's own output, which can hold it too, in .build/fuzz/<target>.log.
set -euo pipefail
cd "$(dirname "$0")/.."

out=.build/fuzz
# Swift's own crash report reads the stack in a way AddressSanitizer stops, and then hides
# where the crash was.
export SWIFT_BACKTRACE=enable=no
# Swift otherwise hashes in another order in each run, which changes what an input reaches,
# and then a seed doesn't lead to the same inputs again.
export SWIFT_DETERMINISTIC_HASHING=1
mkdir -p "$out/found"

build() { # target, optimisation
  # Built with Core in one module, so all of it reports which code an input reached.
  swiftc "$2" -g -swift-version 6 -parse-as-library -sanitize=fuzzer,address -use-ld=lld \
    -module-name "Fuzz_$1" Sources/ClipCutCore/*.swift "Fuzz/$1.swift" -o "$out/$1"
}

fuzz() { # target seconds seed files
  # -runs=0 stops after the files, where a time of 0 would mean no limit.
  local limit="-max_total_time=$2"
  if [ "$2" = 0 ]; then limit="-runs=0"; fi
  # Emptied, because a seed gives the same inputs only from the same start.
  rm -rf "$out/corpus-$1" "$out/found/$1"
  mkdir -p "$out/corpus-$1" "$out/found/$1"
  echo "Fuzzing $1 with seed $3"
  local status=0
  # Without use_cmp: the values it takes from comparisons differ between runs too.
  "$out/$1" "$limit" -seed="$3" -use_cmp=0 -dict=Fuzz/json.dict -max_len=16384 -timeout=10 -rss_limit_mb=2048 \
    -print_final_stats=1 -artifact_prefix="$out/found/$1/" "$out/corpus-$1" "$4" \
    > "$out/$1.log" 2>&1 || status=$?
  if [ "$status" = 0 ]; then
    grep -a -E '^stat::(number_of_executed_units|peak_rss_mb):' "$out/$1.log"
    return 0
  fi
  # libFuzzer names the file after what went wrong: crash, timeout, oom or leak.
  local kind
  kind=$(find "$out/found/$1" -type f -name '*-*' -printf '%f\n' | head -n 1 | cut -d - -f 1)
  echo "FAILED: $1, ${kind:-no input kept}, exit status $status, seed $3"
  return 1
}

case "${1:-}" in
  project | events)
    # Not optimised, so the report names the right line and the reason.
    build "$1" -Onone
    "$out/$1" -timeout=10 -rss_limit_mb=2048 "${2:?name a file}"
    ;;
  "" | *[!0-9]*)
    echo "usage: scripts/fuzz.sh <seconds> [seed] | project <file> | events <file>" >&2
    exit 2
    ;;
  *)
    # Not 0, which would let libFuzzer pick one that is not shown.
    seed="${2:-$((RANDOM * 32768 + RANDOM + 1))}"
    build project -O
    build events -O
    status=0
    # Both run, also when the first finds something.
    fuzz project "$1" "$seed" Tests/ClipCutCoreTests/Fixtures || status=1
    fuzz events "$1" "$seed" Fuzz/Seeds/events || status=1
    if [ "$status" != 0 ]; then
      echo "To find it again on Linux: scripts/fuzz.sh $1 $seed (more seconds on a slower machine)"
      echo "Then see why it fails: scripts/fuzz.sh project|events <file in $out/found>"
    fi
    exit "$status"
    ;;
esac
