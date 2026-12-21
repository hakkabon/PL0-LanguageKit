# Profile-guided LL recovery optimization

The largest measured recovery hotspot was **formatting disabled trace messages**
in shared LL-Parsing, rather than CST eligibility, semantic binding, or a missing
reuse algorithm. The fix is confined to the private LL trace wrapper; warning
behavior and all parsing/recovery policies remain unchanged.

## CPU evidence

A native-only release driver repeatedly parses the valid 750-statement fixture
and then its missing-final-end edit. Lexical preparation is outside the loop. The
accepted baseline seeds the existing native rule cache; recovery reports 11,989
reused rules. No reference parser or fresh-result oracle runs inside the profile
workload. Correctness and comparative latency are checked separately.

macOS `sample` collected call trees at 2 ms intervals with a requested 10-second
window. Counts below are disjoint inclusive trace subtrees under the recovery
call, not self time and not stopwatch durations:

| Profile | Main-thread samples | Recovery-root samples | Under trace rendering | Share of recovery samples |
|---|---:|---:|---:|---:|
| Before | 3,973 | 2,803 | 2,259 | 80.6% |
| After | 4,049 | 1,898 | 0 named trace subtrees | 0% observed |

Before the fix, the main path was repair replay → strict LL parsing/prediction →
`LLParserLog.trace` → terminal descriptions and Swift value descriptions. Terminal
formatting repeatedly entered Foundation string replacement. The logger wrapper
rendered its autoclosure before calling Logger, so Logger's own enablement check
came too late. Across the whole sampled loop, trace subtrees occupied 75% of the
main-thread samples.

After the fix those rendering stacks are absent. The inexpensive enablement check
can be inlined and still has a cost; absence of a named trace frame does not mean
zero logging-gate overhead. Source mapping, prediction, materialization and
semantic work remain. The profiles use different loop lengths to keep the faster
binary alive during sampling, so their counts are normalized per recovery root.
They are not used as latency measurements.

Compact evidence and the native-only driver are in
[LLRecoveryProfile](../Release/LLRecoveryProfile/). Full `before.sample.txt` and
`after.sample.txt` are retained locally but ignored by git; compact JSON summaries
are versioned. The summaries include logger hashes so the uncommitted fix is not
confused with its HEAD commit.

## Minimal shared fix

`LLParserLog.trace` now checks its category's debug enablement before evaluating
the message autoclosure. Enabled tracing renders exactly once and delivers the
same text with the same privacy setting. Enablement is checked dynamically; no
release-build logging switch or new public API was introduced. Warnings retain
the original path. Parser diagnostics remain in result objects independently of
optional logging.

A small internal lazy gate has deterministic tests for disabled and enabled
messages without depending on the host's logging settings. The shared LL suite
passes **127 tests**, and the full PL/0 release suite passes **210 tests**. Native
reuse, recovered source mapping, diagnostic/repair parity and compiler rejection
are covered by the existing suites. Strict repair replay is still required.

## Release measurements

The unprofiled repeat uses the existing protocol: three warmups, 21 samples per
engine/scenario, 50/250/750 statements, alternating engine order, and correctness
checks outside timing. No sampler or build process runs alongside measurements.
The previous all-successful stack-safety campaign remains the baseline.

```sh
scripts/measure-ll-responsiveness.sh Release/LLResponsiveness/AfterLazyTrace
```

- [New summary](../Release/LLResponsiveness/AfterLazyTrace/summary.md)
- [New raw samples](../Release/LLResponsiveness/AfterLazyTrace/samples.json)
- [Baseline summary](../Release/LLResponsiveness/AfterIterativeTraversal/summary.md)

The new report also hashes the shared logger file and records LL's working-tree
state. Timings cover lexical preparation and synchronous parser/CST/semantic
processing, not TextKit, actor scheduling, rendering, peak memory or UI frames.
Host/load variability and mixed batches in older baselines limit small regression
claims. Enabled tracing intentionally retains its formatting/output cost.

## Measured outcome

All **42 engine records / 882 measured samples** completed with no failures.
The table compares the grammar-driven engine with its previous stack-safe release
campaign, in milliseconds for 750 statements:

| Scenario | Before p50 | After p50 | Before p95 | After p95 | Median speedup |
|---|---:|---:|---:|---:|---:|
| Missing final `end` | 1,127.167 | 175.116 | 1,177.276 | 183.116 | 6.44× |
| Missing operand | 1,108.925 | 186.377 | 1,355.899 | 190.980 | 5.95× |
| Repair after error | 539.110 | 174.432 | 602.147 | 182.234 | 3.09× |

Both missing-end and missing-operand cases still report one diagnostic and reuse
11,989 rules / 5,250 tokens. Missing-end retains 2,248 reused bindings;
missing-operand retains its fresh semantic fallback and zero reused bindings.
The campaign's fresh-result and valid cross-engine checks all passed. Recorded
source hashes match the tested worktree, and the kit runtime and benchmark
harness hashes match the preceding campaign. The shared logger hash matches the
after-profile evidence.

This is a substantial recovery improvement, not a claim of constant-time editing.
The 750-statement recovery kernel still takes roughly 175–186 ms on this host,
and cold analysis takes 239 ms median. Warm edits without strict replay gain
less because they spent less time formatting traces. Host variability is visible
in the cold p95 and some smaller cases, so small timing changes are not attributed
to the patch. The remaining work includes source/CST materialization and semantic
processing; a separate profile should justify any next optimization.

## Reproduce the native-only profile

After `swift test -c release` has built the test object graph, on this x86_64 host:

```sh
python3 - <<'PY'
from pathlib import Path
p = Path('.build/x86_64-apple-macosx/release/PL0-LanguageKitPackageTests.product/Objects.LinkFileList')
Path('/tmp/pl0-profile-objects.txt').write_text('\n'.join(
    x for x in p.read_text().splitlines() if 'Tests.build/' not in x))
PY
swiftc -O -g Release/LLRecoveryProfile/driver.swift @/tmp/pl0-profile-objects.txt \
  -module-cache-path /tmp/pl0-profile-module-cache \
  -I .build/x86_64-apple-macosx/release/Modules \
  -I .build/checkouts/swift-numerics/Sources/_NumericsShims/include \
  -o /tmp/pl0-recovery-profile
/tmp/pl0-recovery-profile missing-end 160 >/tmp/pl0-native-profile.log &
profile_pid=$!
sample "$profile_pid" 10 2 -file /tmp/pl0-native.sample.txt
wait "$profile_pid"
```

This deliberately adds no package executable or profiling dependency. The
standalone driver uses public prepared-input/session APIs; its profiles isolate
the native workload and do not replace the canonical SourceChange benchmark.
