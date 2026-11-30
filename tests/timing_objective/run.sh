#!/usr/bin/env bash
set -euo pipefail
# Checks for target_time and the timing_objective option. Objective tests
# need bin/vroom built with libglpk; without it the option is ignored with a
# warning and those tests are SKIPPED.

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
VROOM="$REPO/bin/vroom"
PY="${PYTHON:-python3}"
CHECK_CAPS="$REPO/tests/max_transit_time/check_caps.py"

if [[ ! -x "$VROOM" ]]; then
  echo "ERROR: $VROOM not found or not executable" >&2
  exit 1
fi

pass=0
fail=0
skip=0

# Detect plan-mode (libglpk) availability.
HAS_GLPK=true
if ! "$VROOM" -t 1 -c -i "$DIR/o2_04_baseline.json" >/dev/null 2>&1; then
  HAS_GLPK=false
  echo "NOTE: libglpk not available — timing objective tests will be SKIPPED"
fi

check() {
  local name="$1"; shift
  if "$@" 2>/dev/null; then
    echo "PASS  $name"
    (( pass++ )) || true
  else
    echo "FAIL  $name"
    (( fail++ )) || true
  fi
}

check_glpk() {
  local name="$1"; shift
  if [[ $HAS_GLPK == false ]]; then
    echo "SKIP  $name (no libglpk)"
    (( skip++ )) || true
    return
  fi
  check "$name" "$@"
}

expect_exit() {
  local want="$1"; shift
  local actual
  "$@" >/dev/null 2>&1; actual=$?
  [[ $actual == $want ]]
}

OUT_FILE=""
vroom_to_tmp() {
  local fixture="$1"; shift
  OUT_FILE="$(mktemp /tmp/vroom_test_XXXXXX.json)"
  "$VROOM" -t 1 "$@" -i "$fixture" > "$OUT_FILE" 2>/dev/null
  return 0
}

cleanup() { [[ -n "${OUT_FILE:-}" ]] && rm -f "$OUT_FILE"; OUT_FILE=""; }

# Service start (arrival + waiting) of the step with given type and id.
start_of() {
  jq --arg t "$2" --argjson id "$3" \
    '[.routes[].steps[] | select(.type == $t and .id == $id)
      | .arrival + .waiting_time][0]' "$1"
}

# Field value of the step with given type and id, or null.
field_of() {
  jq --arg t "$2" --argjson id "$3" --arg f "$4" \
    '[.routes[].steps[] | select(.type == $t and .id == $id) | .[$f]][0]' "$1"
}

# ─── O1: input plumbing ────────────────────────────────────────────────────────

check "O1-01 target_time on job parses OK" \
  expect_exit 0 "$VROOM" -t 1 -i "$DIR/o1_01_job_target.json"

check "O1-02 target_time on pickup and delivery parses OK" \
  expect_exit 0 "$VROOM" -t 1 -i "$DIR/o1_02_shipment_target.json"

check "O1-03 negative target_time → exit 2" \
  expect_exit 2 "$VROOM" -t 1 -i "$DIR/o1_03_target_negative.json"

check "O1-04 string target_time → exit 2" \
  expect_exit 2 "$VROOM" -t 1 -i "$DIR/o1_04_target_string.json"

o1_05() {
  local err
  err=$("$VROOM" -t 1 -i "$DIR/o1_05_target_outside_tw.json" 2>&1 >/dev/null) || return 1
  [[ $err == *"outside all time windows"* ]]
}
check "O1-05 target_time outside windows: served with warning" o1_05

check "O1-06 unknown mode → exit 2" \
  expect_exit 2 "$VROOM" -t 1 -i "$DIR/o1_06_bad_mode.json"

check "O1-07 unknown objective name → exit 2" \
  expect_exit 2 "$VROOM" -t 1 -i "$DIR/o1_07_unknown_objective.json"

check "O1-08 duplicate objective → exit 2" \
  expect_exit 2 "$VROOM" -t 1 -i "$DIR/o1_08_duplicate_objective.json"

check "O1-09 empty objectives → exit 2" \
  expect_exit 2 "$VROOM" -t 1 -i "$DIR/o1_09_empty_objectives.json"

check "O1-10 negative weight → exit 2" \
  expect_exit 2 "$VROOM" -t 1 -i "$DIR/o1_10_negative_weight.json"

check "O1-11 weighted with no positive weight → exit 2" \
  expect_exit 2 "$VROOM" -t 1 -i "$DIR/o1_11_zero_weights.json"

check "O1-12 weights in hierarchical mode → exit 2" \
  expect_exit 2 "$VROOM" -t 1 -i "$DIR/o1_12_weights_in_hierarchical.json"

check "O1-13 objectives in weighted mode → exit 2" \
  expect_exit 2 "$VROOM" -t 1 -i "$DIR/o1_13_objectives_in_weighted.json"

check "O1-14 timing_objective not an object → exit 2" \
  expect_exit 2 "$VROOM" -t 1 -i "$DIR/o1_14_not_object.json"

# ─── O2: objectives ────────────────────────────────────────────────────────────

o2_01() {
  vroom_to_tmp "$DIR/o2_01_target_hit.json"
  local r="$OUT_FILE" s lead delay
  s=$(start_of "$r" job 1)
  lead=$(field_of "$r" job 1 target_lead)
  delay=$(field_of "$r" job 1 target_delay)
  cleanup; [[ $s == 500 && $lead == null && $delay == null ]]
}
check_glpk "O2-01 reachable target met exactly, no deviation reported" o2_01

o2_02() {
  vroom_to_tmp "$DIR/o2_02_target_unreachable.json"
  local r="$OUT_FILE" s delay
  s=$(start_of "$r" job 1)
  delay=$(field_of "$r" job 1 target_delay)
  cleanup; [[ $s == 100 && $delay == 50 ]]
}
check_glpk "O2-02 unreachable target: closest start, target_delay=50" o2_02

o2_03() {
  local mode s delay
  for mode in "" -c; do
    vroom_to_tmp "$DIR/o2_03_default_makespan_first.json" $mode
    s=$(start_of "$OUT_FILE" pickup 1)
    delay=$(field_of "$OUT_FILE" pickup 1 target_delay)
    cleanup
    [[ $s == 200 && $delay == 150 ]] || return 1
  done
}
check_glpk "O2-03 no timing_objective: makespan before target (solve+plan)" o2_03

o2_04() {
  local mode base span
  for mode in "" -c; do
    vroom_to_tmp "$DIR/o2_04_baseline.json" $mode
    base=$(start_of "$OUT_FILE" pickup 2); cleanup
    vroom_to_tmp "$DIR/o2_05_shipment_span.json" $mode
    span=$(start_of "$OUT_FILE" pickup 2); cleanup
    [[ $base == 300 && $span == 4900 ]] || return 1
  done
}
check_glpk "O2-04 shipment_span boards p2 at 4900 instead of 300 (solve+plan)" o2_04

o2_05() {
  local mode a b
  for mode in "" -c; do
    a=$("$VROOM" -t 1 $mode -i "$DIR/o2_04_baseline.json" | jq -S 'del(.summary.computing_times)')
    b=$("$VROOM" -t 1 $mode -i "$DIR/o2_06_default_equivalent.json" | jq -S 'del(.summary.computing_times)')
    [[ "$a" == "$b" ]] || return 1
  done
}
check "O2-05 objectives [makespan] identical to no option (solve+plan)" o2_05

o2_06() {
  local mode tt ss delay
  for mode in "" -c; do
    vroom_to_tmp "$DIR/o2_07_hier_target_first.json" $mode
    tt=$(start_of "$OUT_FILE" pickup 2); cleanup
    vroom_to_tmp "$DIR/o2_08_hier_span_first.json" $mode
    ss=$(start_of "$OUT_FILE" pickup 2)
    delay=$(field_of "$OUT_FILE" pickup 2 target_delay); cleanup
    [[ $tt == 300 && $ss == 4900 && $delay == 4600 ]] || return 1
  done
}
check_glpk "O2-06 hierarchical order decides target vs span (solve+plan)" o2_06

o2_07() {
  local mode tt ss
  for mode in "" -c; do
    vroom_to_tmp "$DIR/o2_09_weighted_target_heavy.json" $mode
    tt=$(start_of "$OUT_FILE" pickup 2); cleanup
    vroom_to_tmp "$DIR/o2_10_weighted_span_heavy.json" $mode
    ss=$(start_of "$OUT_FILE" pickup 2); cleanup
    [[ $tt == 300 && $ss == 4900 ]] || return 1
  done
}
check_glpk "O2-07 weights decide target vs span (solve+plan)" o2_07

o2_08() {
  local f n
  for f in "$DIR"/o2_0[3-9]_*.json "$DIR"/o2_10_*.json; do
    vroom_to_tmp "$f" -c
    n=$(jq '[.routes[].violations[]] | length' "$OUT_FILE"); cleanup
    [[ $n == 0 ]] || return 1
  done
}
check_glpk "O2-08 objectives never trade time windows (plan, all O2 fixtures)" o2_08

# ─── O3: interaction with ride-time caps ───────────────────────────────────────

o3_01() {
  vroom_to_tmp "$DIR/o3_01_cap_target.json"
  local r="$OUT_FILE" n
  n=$(jq '.unassigned | length' "$r")
  if [[ $n != 0 ]]; then cleanup; return 1; fi
  "$PY" "$CHECK_CAPS" "$DIR/o3_01_cap_target.json" "$r" -q; local rc=$?
  cleanup; return $rc
}
check_glpk "O3-01 solve: target pulling pickup early never breaks the cap" o3_01

o3_02() {
  local a b
  a=$("$VROOM" -t 1 -c -i "$DIR/o3_02_plan_excess_base.json" | jq -c '.routes[].violations')
  b=$("$VROOM" -t 1 -c -i "$DIR/o3_03_plan_excess_objective.json" | jq -c '.routes[].violations')
  [[ "$a" == "$b" && "$a" == *'"max_transit_time"'* ]]
}
check_glpk "O3-02 plan: adding an objective leaves transit excess unchanged" o3_02

o3_03() {
  vroom_to_tmp "$DIR/o3_04_service_within_target.json" -c
  local r="$OUT_FILE" s
  s=$(start_of "$r" pickup 2)
  if [[ $s != 4800 ]]; then cleanup; return 1; fi
  "$PY" "$CHECK_CAPS" "$DIR/o3_04_service_within_target.json" "$r" -q; local rc=$?
  cleanup; return $rc
}
check_glpk "O3-03 plan: hard service_within beats target_time" o3_03

# ─── Summary ───────────────────────────────────────────────────────────────────

total=$(( pass + fail + skip ))
echo ""
echo "Results: $pass passed, $fail failed, $skip skipped (of $total)"
if [[ $fail -gt 0 ]]; then
  echo "FAILED: $fail test(s)"
  exit 1
fi
echo "All tests passed."
