#!/usr/bin/env bash
set -euo pipefail

# Separate processes keep the slowest scenarios bounded and export each pair
# directly to JSON; console buffering cannot truncate the measurement records.
root="$(cd "$(dirname "$0")/.." && pwd)"
# Preserve earlier campaigns; the default records the production-switchover follow-up.
output="${1:-$root/Release/LLResponsiveness/AfterProductionSwitch}"
mkdir -p "$output/records"
output="$(cd "$output" && pwd)"
cd "$root"
printf '[]\n' > "$output/failures.json"
PL0_LL_RESPONSIVENESS=0 swift test -c release --filter PL0LLResponsivenessBenchmarkTests
for size in 50 250 750; do
  for scenario in cold value-tail binding-change unicode-prefix missing-end missing-operand repair-after-error; do
    rm -f "$output/records/$size-$scenario-reference.json" "$output/records/$size-$scenario-grammar-ll.json"
    if PL0_LL_RESPONSIVENESS=1 PL0_LL_SIZES="$size" PL0_LL_SCENARIOS="$scenario" \
      PL0_LL_RECORD_DIR="$output/records" swift test -c release --skip-build \
      --filter PL0LLResponsivenessBenchmarkTests 2>&1 | tee "$output/$size-$scenario.log"; then
      :
    else
      status=$?
      # Nonfatal assertions may have emitted records before the test failed.
      # Invalid measurements must not survive as successful sample pairs.
      rm -f "$output/records/$size-$scenario-reference.json" "$output/records/$size-$scenario-grammar-ll.json"
      python3 "$root/scripts/summarize-ll-responsiveness.py" --record-failure \
        "$output" "$size" "$scenario" "$status"
    fi
  done
done
python3 "$root/scripts/summarize-ll-responsiveness.py" "$output/records" "$output"
