> Production follow-up: see [Grammar-driven LL production](GrammarLLProduction.md). The internal-only status below describes the earlier trial; its acceptance expectations remain in force.

# PL/0 recovery acceptance corpus

The experimental grammar-driven LL parser now has named acceptance expectations
for all **38 exceptional single-token deletions**: 19 partial-analysis cases,
8 complete repairs that differ from the reference, and 11 explicit abstentions.
The other 39 deletion cases retain their existing exact repaired-CST and semantic
comparison. This is an experimental adoption gate; production editing is unchanged.

Read the inputs and expected services in
[RecoveryAcceptanceCorpus.swift](../Tests/PL0LanguageTests/RecoveryAcceptanceCorpus.swift)
and the assertions in
[RecoveryAcceptanceTests.swift](../Tests/PL0LanguageTests/RecoveryAcceptanceTests.swift).
The corpus is test-only because its outcomes belong to this candidate, not to
the accepted PL/0 language or every parser engine. No public API or parser policy
was added by this consolidation.

## Partial services: preserve every authored token

Each case specifies its exact typed CST hole and a readable source anchor for
its zero-width range. Expectations also specify declaration names, resolved uses
in source order, and unresolved-name diagnostics. No terminal or recovery edit
may be invented; complete acceptance stays unavailable and compilation is blocked.

| Case | Permitted hole |
|---|---|
| constant-name | MissingConstantName |
| constant-use-target | MissingAssignmentTarget |
| constant-use-value | MissingExpression |
| loop-initial-target | MissingAssignmentTarget |
| loop-initial-value | MissingExpression |
| loop-left-operand | MissingExpression |
| loop-relation | MissingRelation |
| loop-right-operand | MissingExpression |
| loop-body-target | MissingAssignmentTarget |
| loop-body-operand | MissingTerm |
| procedure-body-target | MissingAssignmentTarget |
| procedure-body-operand | MissingTerm |
| procedure-main-target | MissingAssignmentTarget |
| procedure-main-value | MissingExpression |
| condition-form | MissingConditionTail |
| predicate-value | MissingExpression |
| conditional-target | MissingAssignmentTarget |
| parenthesized-operand | MissingTerm |
| multiplication-operand | MissingFactor |

These requirements protect later statement bodies and navigation, not merely the
presence of some partial tree. The constant-name case explicitly leaves `n`
unresolved. A missing assignment target must not turn a constant RHS into a write.
An incomplete condition must not acquire an invented predicate or operator.

## Reviewed complete repair alternatives

These cases have a strictly validated repaired derivation, but still contain
error diagnostics and cannot compile. Expectations are source-based; reference
inequality identifies the comparison category and does not define correctness.

| Case | Accepted repair |
|---|---|
| constant-block-opening | Delete only the unmatched first `end` |
| constant-block-closing | Insert `end` before the authored final period |
| loop-block-closing | Insert `end` before the authored final period |
| procedure-block-opening | Delete only the unmatched first `end` |
| procedure-main-closing | Insert `end` before the authored final period |
| conditional-block-opening | Delete only the unmatched first `end` |
| ambiguous-arithmetic-operator | Delete only the first number; guess no operator |
| conditional-block-closing | Insert `end` before the authored final period |

Assertions require the exact permitted repair, preservation of every other token
and source-map ordinal, and the expected declarations and references. An inserted
`end` has no authored identity. A deleted token remains visible as skipped source
in the CST. The arithmetic alternative is a bounded accepted repair, not a claim
that deleting the number was the author's intended correction.

## Explicit limitations

These cases must retain native diagnostics and expose neither a complete result
nor partial analysis. They therefore provide no compiler input. Their present
destructive recovery histories are deliberately **not** golden expectations.

| Case | Known limitation |
|---|---|
| empty-input | No complete start derivation after deletion of the sole period |
| constant-introducer | Missing `const`; later declarations unavailable |
| constant-variable-introducer | Missing `var`; declaration intent uncertain |
| loop-variable-introducer | Missing `var`; later loop services unavailable |
| loop-introducer | Missing `while`; enclosing loop not established |
| procedure-variable-introducer | Missing `var`; procedure and main services unavailable |
| procedure-introducer | Missing `procedure`; scope cannot be inferred safely |
| procedure-body-closing | Missing inner `end`; nesting and later block ownership uncertain |
| call-introducer | Missing `call`; invocation cannot be guessed from an identifier |
| conditional-variable-introducer | Missing `var`; conditional services unavailable |
| conditional-introducer | Missing `if`; enclosing conditional not established |

## Updating the corpus

1. Make a source-based decision about the changed case: its available services,
   permitted holes or repair, and required retained syntax/bindings.
2. Update or move its named fixture. For a newly supported case, replace the
   limitation with positive retention and semantic expectations. Do not copy a
   parser dump into a golden file or approve destructive behavior to pass a test.
3. Update the reviewed category counts. The deletion campaign checks exact set
   equality against the exceptional corpus, so new, missing, or newly matching
   cases require an explicit decision rather than disappearing into totals.
4. Run the focused suite, then the full PL/0 suite:

```sh
swift test --filter '(RecoveryAcceptanceTests|RecoveredCSTParityTests)'
swift test
```

Validation: all **207 PL/0 tests pass**, including the focused acceptance suite
and the full mutation campaigns.

Tests also verify unique names and sources, declaration kinds and source ranges,
constant values, scope counts, all authored reference ranges, Go to Definition,
visibility, semantic-token provenance, error ranges, and compiler rejection.
They do not freeze native parser diagnostic wording or timings. The existing
Unicode, shadowing, multi-hole and warm/fresh suites remain complementary checks.
The separate [native incremental CST/semantic trial](GrammarIncrementalCSTTrial.md)
now exercises these same exceptional cases across break-and-repair transitions.
This corpus itself remains stateless and source-based. Release-mode responsiveness
and production adoption remain separate gates.
