# Iterative partial recovery and repeated release measurements

The experimental PL/0 LL path now validates partial syntax without recursive
eligibility calls. Its authored-operand check is iterative too. Each queued node
retains its own context, and children are pushed in reverse order so validation
still proceeds left to right. Existing assignment, declaration and condition-hole
rules are unchanged; no names, values, predicates or operators are inferred.

The exact 750-statement missing-operand case from the baseline report is a
permanent regression. It runs on the normal Swift Testing worker stack, preserves
all tokens and source-map ordinals, checks the missing-term range and retained
bindings, and requires compilation to remain blocked.

## Additional stack safety needed by the regression

After eligibility passed, debug execution exposed recursion in the existing
source mapper. Both strict-tree and annotated-tree entry points now share one
iterative reduction emitter. It retains the original token ordinal, source-range,
empty-production and hole checks, including the rule that a hole consumes no
input. This is a private projection change, not a second recognizer or a new
syntax framework. The LL engine, grammar, recovery policies, semantic analyzer and
production ModEdit path are unchanged.

The regression also exercises long parenthesized operands: fully authored values
remain eligible for a missing relation, while embedded missing operands do not.
Parentheses finish the arithmetic frame before the existing bounded continuation
proof; its depth budget has not been widened to make the test pass.

Large-input test and benchmark validation use compact guard failures rather than
asking Swift Testing to reflect an entire intermediate LL artifact. Debug testing
showed that its recursive pretty-printer could otherwise exhaust the worker stack
while formatting assertion context. This change is outside all measured intervals
and preserves the same parity assertions. It does not claim that every unrelated
printer or parser-ecosystem traversal is now stack-safe.

## Repeated release campaign

The original [failed baseline](../Release/LLResponsiveness/summary.md), raw samples
and crash evidence remain unchanged. New measurements use the same fixtures,
three warmups, 21 samples, alternating engine order, compiler configuration and
host. Every scenario/size runs in its own process and exports complete records
atomically. Timing scope and limits are described in the
[methodology](GrammarLLResponsiveness.md).

```sh
scripts/measure-ll-responsiveness.sh Release/LLResponsiveness/AfterIterativeTraversal
```

- [Repeated summary](../Release/LLResponsiveness/AfterIterativeTraversal/summary.md)
- [Repeated raw samples](../Release/LLResponsiveness/AfterIterativeTraversal/samples.json)
- [Repeated failure list](../Release/LLResponsiveness/AfterIterativeTraversal/failures.json)

The report includes exact SHA-256 hashes of both runtime files and the
benchmark harness, so an uncommitted fix is not confused with the recorded HEAD
commit. Changes to cold or already-successful scenarios must be interpreted with
normal host/run variability; the main acceptance criterion is that the previously
crashing case completes with unchanged correctness and source-retention gates.

## Validation

All **210 tests pass in both debug and release configurations**. The recovery
acceptance classifications remain 39 matching complete repairs, 30 incomplete
cases (19 with partial analysis), and 8 different repair policies; this fix does
not broaden grammar or partial-analysis eligibility.

The formerly crashing 750-statement missing-operand pair has completed all 21
measured samples per engine, including per-sample fresh-result parity checks.
Native LL median is **1,108.925 ms** (p95 **1,355.899 ms**); reference median is
**5,033.770 ms** (p95 **5,191.040 ms**). Unlike the baseline, this case now produces
a valid measurement rather than SIGBUS. Large recovery still has substantial
latency; completion and stack safety are not a claim of immediate UI response.


## Completed rerun

The complete repeat succeeded with **42 engine records, 882 retained samples and
zero failures**. The original baseline has 40 completed records, 840 samples and
one failed pair. Both data sets remain available; the new run did not replace the
historical crash evidence.

At 750 statements, median milliseconds in the new run are:

| Operation | Reference | Grammar LL |
|---|---:|---:|
| Cold analysis | 150.826 | 563.082 |
| Tail value edit | 4,765.142 | 142.938 |
| Missing final end | 5,056.088 | 1,127.167 |
| Missing operand, formerly crashed | 5,033.770 | 1,108.925 |
| Repair after error | 4,915.088 | 539.110 |

The fix establishes stack safety for the exercised paths, not a general latency
improvement. The broad tradeoff persists: native LL is substantially faster on
large tail edits, while cold analysis favors the reference. Both implementations
have expensive large recovery cases. Host/run variability also affected the
unchanged reference path, so small before/after timing changes are not attributed
to this fix. Further profiling remains necessary before production adoption.

The post-recovery native parser-rule reuse count remains zero, and native partial
semantic fallback still reports zero reused bindings. Original token retention,
CST and semantic parity checks passed throughout the measured campaign. The
normal debug/release suites also retained the existing compiler rejection gates.
