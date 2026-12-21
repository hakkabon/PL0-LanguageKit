> Production follow-up: see [Grammar-driven LL production](GrammarLLProduction.md). The internal-only status below describes the earlier trial; its acceptance expectations remain in force.

# Native incremental LL CST and semantic parity

`PL0GrammarCSTSession` is an experimental per-document companion to
`PL0GrammarCSTTrial`. It consumes the same `PL0PreparedFrontend` lexical snapshot
as the other engines; no reference parser tree or binding result enters the
candidate. Production editing and ModEdit's parser selection are unchanged.

```swift
var session = PL0GrammarCSTSession()
let update = try session.analyze(prepared)
let nativeWork = update.evidence.nativeReuse
let analysis = update.analysis // nil for explicitly unsupported recovery
session.reset() // closing a document, or changing its language/grammar
```

The caller supplies authoritative SourceSnapshot/SourceChange transitions through
the existing lexical pipeline. Keep the session on one synchronous execution
context. A different grammar artifact needs a new session; mismatched prepared
input throws and clears old native/semantic state. Lexical errors also clear it.
A revision number alone is never a cache key for source content.

## What actually survives an edit

LL-Parsing's existing `LLParseSession` skips predictions and reductions for
completed accepted rules proved unchanged by terminal, exact spelling, trivia,
and following lookahead. It relocates those trees to current UTF-16 coordinates.
The new session `parseWithRecoverySyntax` maps each reused source tree to original
input ordinals so ordinary recovery capture can retain the same provenance as a
fresh run. Genuine epsilon nodes remain named nodes; recovered empty leaves can
never become annotated memo content. Conversion is iterative, validates token
counts, and commits to the capture stack only after successful conversion.

PL/0 then uses its existing source mapping and canonical CST role projection.
An accepted native run already proves the unchanged stream, so it is not parsed
again as a repair replay. Recovered edits still require strict repair replay;
partial syntax still requires the existing narrow source-proven eligibility gate.
No recognition, recovery policy, token scanner or binding algorithm was duplicated.

For complete results the session uses `PL0IncrementalSemanticAnalyzer`, retaining
one dependency-checked semantic model/index per revision. A syntactically reusable
region does not imply its bindings remain valid: constant values, declaration
changes, shadowing and renamed procedures are checked against the environment.
For supported partial results, the trial's existing fresh semantic result is
returned without running a second binding pass; the retained semantic cache is
cleared. Unsupported results expose no analysis and also clear that cache.

## Recovery and metrics

Only accepted native parses seed the next LL memo. A recovered revision may have
used independent accepted regions before reaching the error, but its diagnostics,
repairs and holes are produced by the current parser execution, never replayed.
The next revision starts with no native cache from that recovery. Partial
analysis never certifies acceptance, and all syntax diagnostics continue to block
compilation.

`evidence.nativeReuse` reports shared LL `reusedRules`, `rebuiltRules`,
`reusedTokens` and `recoveryFallback`. These describe native parser work, not
canonical node identity. The projected parse reports native reused-token spans
and whether recognition actually reused a rule, while `reusedNodeCount` remains
zero and `parsedNodeCount` counts all canonical nodes materialized. Stateless
calls still report no reuse. Semantic reuse has its own existing dependency and
binding counters. No persistent CST identity, sublinear source mapping, or latency
improvement is claimed by these counters alone.

Token comparison, UTF-16 relocation, capture conversion and CST projection remain
linear work. Source-buffer retention and nested memo expiration retain the shared
LL session's existing bounds. Release-mode editing-loop measurements remain a
separate adoption gate.

## Parity evidence

[GrammarCSTSessionTests](../Tests/PL0LanguageTests/GrammarCSTSessionTests.swift)
compares session updates against fresh grammar-driven CST/recovery and fresh
semantic analysis using the same prepared lexical input. It checks:

- Native status, diagnostics, repairs, original source-map ordinals and canonical
  CST equality, including ranges, origins, spelling and terminal dispositions.
- Symbols, references, scopes, semantic tokens, semantic diagnostics, definition
  queries and visible-symbol queries.
- Positive native reuse and positive semantic binding reuse under real edits,
  plus dependency invalidation when constant/declaration environments change.
- Shadowing changes, procedure renames, token-width changes, Unicode/CRLF trivia,
  reset, lexical failures, same-revision different text and grammar mismatch.
- Every one of the 38 named recovery acceptance inputs, starting from its valid
  seed, deleting a token, and restoring it with canonical SourceChange batches.
  Repaired revisions have zero native reuse immediately after the recovery.
- Independent reference CST/binding parity and compiler-program equality for valid
  source; erroneous recovered results remain compiler-blocked.

Shared `SessionSyntaxCaptureTests` additionally compare annotated warm/fresh
provenance through deterministic random edits, Unicode relocation, malformed
transitions, parser replacement, reset, classic/annotated API interoperability,
and malformed memo rejection. Existing native session and recovery boundary
campaigns remain in place. The named recovery acceptance corpus is unchanged.

Validation passes **125 LL tests and 207 PL/0 tests**. The seven-edit valid-source
campaign reports **347 reused native rules, 40 reused bindings and 17 dependency
invalidations**. These are observed work counters, not latency measurements or
fixed performance thresholds.

This establishes the stated correctness and reuse trial, not production adoption
or full malformed-language coverage. The [release responsiveness campaign](GrammarLLResponsiveness.md) now compares
these kernels, with explicit timing and recovery-policy limits. Actual editor-loop
responsiveness and a production integration decision remain separate gates.

The [provider-facing adoption trial](GrammarProviderAdoptionTrial.md) now exercises
this candidate through the existing language-service provider, including explicit
diagnostics-only outcomes. Production defaults remain unchanged.
