# Release responsiveness: grammar-driven LL versus reference

This page retains the pre-fix baseline. The [iterative traversal follow-up](IterativePartialRecovery.md)
contains the stack-safety changes and repeated release measurements.

This campaign measures the current experimental LL CST/semantic session against
the production reference kernel. It changes no parser behavior or ModEdit code.
Results are host-specific observations, not UI latency guarantees or automatic
production-adoption approval.

## Reproduce and inspect

```sh
scripts/measure-ll-responsiveness.sh
```

The command builds optimized SwiftPM tests, then runs one size/scenario per
process. Failed scenarios are recorded explicitly; independent cases continue,
and the command returns a failure status after generating the report if any
case failed or crashed. Each pair uses three warmups and 21 measured samples, alternating which
engine runs first. Complete JSON records are written atomically outside timing;
console logs are transient. The baseline below is retained in `Release/LLResponsiveness`. The current script
defaults to `Release/LLResponsiveness/AfterProductionSwitch` to preserve that
evidence; an optional first argument selects another directory.

- [Summary table](../Release/LLResponsiveness/summary.md)
- [Raw samples and environment](../Release/LLResponsiveness/samples.json)
- [Opt-in harness](../Tests/PL0LanguageTests/PL0LLResponsivenessBenchmarkTests.swift)

The raw data records source/toolchain commits, CPU/model, architecture, operating
system, protocol, timings, diagnostics, parser reuse and semantic binding work.
Failed measurements are retained in `failures.json`; no latency is assigned to a
case that did not finish.
Percentiles use nearest rank. These are `-O` release **test** builds with testing
access enabled, not measurements of a shipping application bundle.

## Timing scope and correctness

Both engines consume the same prepared lexical snapshot and canonical
SourceChange, including token identity. A shared lexical/preparation duration is
added to each engine's synchronous analysis interval. Cold totals additionally
include per-document parser-session setup, with the shared grammar artifact and
lexical configuration already loaded. Warm baselines are untimed.

The reference kernel uses the existing PL0ParserState and incremental semantic
analyzer directly, avoiding actor scheduling differences. Native LL uses the
PL0GrammarCSTSession facade. Correctness assertions, fresh oracles, printing,
JSON export, source construction and baseline parsing are outside the measured
intervals. Every sampled result is consumed and checked, so the benchmark does
not time an unused computation.

Each result must match its engine's fresh CST, diagnostics, repair actions,
symbols, references, scopes, semantic tokens and semantic diagnostics. Valid
inputs also require cross-engine CST and binding parity. Malformed cases retain
each engine's own repair policy; native partial syntax does not have to imitate
a guessed reference operand. The separate acceptance and incremental-parity
suites remain the broader source-retention and compiler-gate evidence.

`coreNS` for native LL includes token memo preparation, recognition/capture,
source mapping, canonical CST projection and strict repair replay when needed.
For partial syntax it also includes the existing fresh semantic fallback;
`semanticAndOverheadNS` is intentionally absent in that case. For complete
results, that residual includes semantic analysis plus facade overhead, rather
than pretending to be a separately instrumented semantic-only timer.

This is language-service processing, not the complete visual editing loop:
TextKit, actor transport, file IO, rendering, layout, export, peak memory and UI
frames are outside scope. Native rule reuse does not imply persistent canonical
CST identity or constant-time source-map/projection work.

## Cases

The fixtures contain 50, 250 and 750 flat arithmetic assignment statements with
a constant declaration. They stress statement-list reuse and relocation; they
are not a representative corpus of deeply nested procedures or arbitrary user
programs.

| Scenario | Transition |
|---|---|
| cold | First document analysis in a new parser/semantic session |
| value-tail | Replace the final numeric operand with another digit |
| binding-change | Change the declared constant value, invalidating dependent bindings |
| unicode-prefix | Insert an emoji comment and CRLF before the first keyword |
| missing-end | Delete final `end`, retaining the period |
| missing-operand | Delete the final arithmetic operand |
| repair-after-error | Analyze missing `end`, then restore it with a local insertion |

The reference parser and native LL have different recovery availability and
repairs. Counters are preserved alongside timing, including zero native rule
reuse immediately after recovery and zero binding reuse for native partial
semantic fallback. No timing thresholds are embedded in correctness tests.

## Interpretation and limits

The measured host is an Intel i5-7500 (3.40 GHz) iMac18,3, macOS 15.8.3,
using Apple Swift 6.1.2, x86_64. The report retains **840 samples across 40
engine/scenario records**, plus one explicitly failed scenario pair. At 750
statements (7,523 UTF-16 code units and 6,006 tokens), median milliseconds are:

| Operation | Reference | Grammar LL |
|---|---:|---:|
| Cold document analysis | 146.018 | 540.132 |
| Tail value edit | 4,197.080 | 128.010 |
| Constant binding change | 78.480 | 101.552 |
| Unicode prefix relocation | 98.370 | 104.338 |
| Missing final end | 4,205.921 | 1,018.031 |
| Missing arithmetic operand | Pair not completed | SIGBUS / stack exhaustion |
| Restore end after recovery | 4,167.505 | 495.993 |

Native LL is about **33 times faster on the largest tail edit**, but about
**3.7 times slower on cold analysis**. Binding changes favor the reference;
Unicode-prefix relocation is close. At 50 statements, native recovery is slower
(roughly 77 ms versus 25–28 ms), so the large-document wins must not be generalized
to every document size. Full medians, p95s and work counters are in the linked
summary and raw data.

For the largest tail edit, native LL reuses 11,989 grammar rules and 5,250 token
positions but still projects all canonical nodes. The reference reports 8,235
reused canonical nodes and 5,240 tokens despite its long delay. This directly
shows why reuse counts alone are insufficient evidence of responsiveness.
Native partial semantics remain fresh (zero reused bindings); the first repaired
revision has zero native parser-rule reuse, as required by the recovery gate.

The reference's large tail-edit delay is primarily in its parser/CST core, not
lexing or semantic binding. Its warm tail-edit latency also grows much faster
than its cold-parse latency. This deserves a focused profile of that cache path;
it is not evidence that incremental parsing must intrinsically be slower.
Native cold/recovery core cost is a separate profiling target. These aggregate
stage timers do not identify the exact allocation, lookup or projection hotspot.

The initial serialized batch crashed when it reached the largest missing-operand
case, leaving a buffered console record truncated. The isolated rerun reproduces
SIGBUS at a stack guard with thousands of recursive TrialPartialSyntax.supports
frames. The 750-statement partial-eligibility traversal exhausts the worker
thread's roughly 520 KiB stack. This is an observed correctness/scaling blocker,
not merely noisy timing. See the [sanitized crash evidence](../Release/LLResponsiveness/partial-recovery-crash.md).

Only complete pairs were retained from that batch. The largest missing-end pair
was measured again, the missing-operand crash was reproduced, and post-recovery
repair was measured independently, all with unchanged timing and correctness
rules. Atomic file export avoids console buffering as a further source of data
loss. Shared host/load/thermal conditions and mixed execution batches limit strict
before/after regression use.

Do not replace the production parser solely on these results. Preserve the
current correctness/acceptance gates, fix the observed stack-exhaustion blocker,
profile the expensive paths, then repeat
on a matched host and eventually measure the actual editor loop. No runtime
optimization, dependency update or production adoption is part of this increment.

The normal release correctness suite passes **208 tests** with opt-in benchmarks
disabled. Passing that suite does not override the large partial-recovery crash.
The responsiveness reproduction command intentionally exits nonzero when any
scenario crashes, even though it still writes the completed summary and raw data.

The latest [profile-guided recovery follow-up](LLRecoveryProfiling.md) removes disabled
trace rendering in shared LL-Parsing and retains both earlier campaigns unchanged.
