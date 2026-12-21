# Failed measurement: 750-statement missing operand

Two optimized executions terminate with SIGBUS (signal 10) when the final
arithmetic operand is deleted from the 750-statement fixture. No complete sample
pair is available for this case, and no substitute timing is reported.

The macOS diagnostic reports identify EXC_BAD_ACCESS / KERN_PROTECTION_FAILURE
at a thread stack guard. The faulting thread has approximately 520 KiB of usable
stack. Its 4,086 recorded frames repeatedly contain:

```text
visit #1 (_:context:) in static TrialPartialSyntax.supports(_:tokens:)
closure #1 in visit #1 (_:context:) in static TrialPartialSyntax.supports(_:tokens:)
specialized Sequence.allSatisfy(_:)
```

The immediate cause is stack exhaustion in PL/0's recursive partial-syntax
eligibility visitor. This reproduces in an isolated process, not only after the
initial long batch. The smaller 50- and 250-statement cases complete. This is a
correctness/scaling blocker for the experimental path on this worker stack;
it is not a measured editor crash, since ModEdit still uses the reference path.

Reproduce after the optimized test build:

```sh
PL0_LL_RESPONSIVENESS=1 PL0_LL_SIZES=750 PL0_LL_SCENARIOS=missing-operand \
  swift test -c release --skip-build --filter PL0LLResponsivenessBenchmarkTests
```

Runtime code was not changed to mask this failure. A focused follow-up should
replace the recursive eligibility walk with an iterative traversal, retaining
the exact source-context and hole checks, then repeat this case and the complete
recovery acceptance corpus. Other recursive source mapping/projection paths
should be assessed separately; this report identifies only the observed fault.
