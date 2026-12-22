> Canonical PL/0 editing now uses the [grammar-driven LL production path](Docs/GrammarLLProduction.md). The reference recognizer is experiment-only.

# PL0-LanguageKit

A standalone PL/0 language package and conformance fixture for parser,
incrementality, recovery, compiler, and tooling experiments.

The package was extracted from ModEdit so no parser or language functionality
depends on an editor application. ModEdit is now one client alongside grammar
and parser workbenches.

Grammar, lexical rules, trivia, and comment forms are compiled from the same
BNF resource through `Grammar.compile(source:)` (GrammarParser and shared EBNF
lowering). Full and incremental tokenization share Lexer's
`GrammarLanguageTokenizer`: `PL0Lexer` requests a fresh tokenizer for a full
scan, while language sessions retain it for restart-and-converge reuse.
PL/0 retains only a typed projection for its
public token API; it owns no grammar parser, scanner rules, or
restart/convergence conformances. Completion keyword spellings are derived directly
from the compiled lexical specification; the kit keeps no keyword/operator
recognition tables.

Phase 33 moves the remaining language-kit substrate to its owning packages:
source coordinates and incremental input envelopes live in
Incremental-Parsing; syntax nodes, concrete terminals, diagnostics, recovery,
parser descriptors and reuse metrics live in Parser; typed grammar-token
projection lives in Lexer; and generic LL relocation conformances live in
LL-Parsing. Every implementation filename in `PL0Language` now begins with
`PL0`, and a package test enforces that ownership boundary.

Declarations, scopes and references are projected from parser-owned syntax,
not a parallel semantic token parser. See [syntax and semantic ownership](Docs/SyntaxSemantics.md).
The [grammar-driven CST parity campaign](Docs/GrammarCSTTrial.md) compares the
production LL runtime's CSTs, bindings, bytecode and execution with the optional
independent reference oracle.
Shared CST and recovery projection mechanics belong to Parser; see
[recovery projection ownership](Docs/RecoveryProjection.md).
Earley artifacts retain Parser’s native graph; see
[native forest ownership and migration](Docs/NativeEarleyForest.md).

The experiment-only reference oracle uses LL-Parsing's `LLRegionMemoizer` for
region reuse and recovery replay. Production uses the native LL rule memo.

Editor-neutral coordinates, completion values, semantic graph queries,
semantic-token encoding, formatting mechanics, and tooling conformance checks
are supplied by `Language-Tooling`. Provider analysis and LSP semantic tokens
share one lossless-token projection with semantic overrides. Comments remain
visible, and the shared encoder splits multiline comments into UTF-16 LSP ranges;
the provider's existing `symbol.*` names are normalized only at the LSP boundary.
PL/0 retains its binding rules, semantic
classification policy and formatting decisions, while its
native semantic model projects into the shared tooling graph.

Phase 32 removed the legacy PL/0-specific LSP session. Consumers now use
`PL0ProviderSession`, the same `LanguageToolingSession` boundary used by Pascal
and product hosts. Semantic diagnostics are included directly in provider
analysis, so deleting the parallel adapter does not discard diagnostics.
The provider now retains one `PL0Analysis`; source and service availability derive
from it, without provider-specific outcome wrappers. See the
[single analysis contract](Docs/GrammarLLProduction.md#one-provider-analysis-contract).
Frontend and document-session execution now return the same completed analysis
directly; parsing APIs project its syntax, and matching formatting requests reuse
that validated result. A separate lexical-preparation cache remains independent.
See [completed results](Docs/GrammarLLProduction.md#completed-frontend-and-document-results).
The grammar session owns complete, partial and diagnostics-only semantic analysis;
recovery projection supplies syntax and evidence. See
[semantic ownership](Docs/GrammarLLProduction.md#grammar-session-semantic-ownership).

Generated LR analysis consumes LR-Parsing's native resumable stack checkpoints
and publishes engine-owned parser-state evidence. Earley consumes the native
live chart session, retains safe prefix columns and BSR contributions, and
publishes dependency-indexed chart-fact evidence.

`PL0GrammarHotReloadCampaign` now exercises production-only, lexical,
simultaneous grammar/source, and rejected grammar revisions. It preserves the
retained document atomically, validates every activated artifact against clean
ecosystem execution, and publishes Lexer's native grammar-transition evidence.

## Products

- `PL0Language` — grammar-backed lexer, editing parsers, recovery, formatting,
  semantics and the editing-only `PL0Provider`.
- `PL0Execution` — compiler, bounded VM and `PL0ExecutableProvider`.
- `PL0Experiments` — all-engine comparisons, experiment projection and grammar
  hot-reload campaigns.
- `PL0Conformance` — accepted, rejected, and mutation corpora shared by
  independent front ends.
- `PL0FrontendConformance` — cross-product conformance plus the versioned
  `PL0ProductCampaign` measurement, grammar hot-reload campaign, and release
  gate.

Transport-neutral experiment and reuse evidence now belongs to
Language-Tooling's `LanguageExperimentProtocol` product. Product-specific
Grammar-Workbench process and hot-reload transport code is no longer part of
this language kit.

Compilation now consumes parser-owned syntax and existing semantic facts.
See [syntax-directed compilation](Docs/SyntaxCompilation.md) for the reading
path, runtime invariants and release handoff.

## Human-scale reading path

For a quick understanding of the language, read only:

1. `Resources/PL0.grammar`;
2. `PL0LanguageKit.swift` and `PL0Tokens.swift`;
3. `PL0Parser.swift` and `PL0ParseProducts.swift`;
4. `PL0Semantics.swift`;
5. `PL0LanguageProvider.swift`.

Compilation/execution is in `Sources/PL0Execution`; comparison/campaign code is
in `Sources/PL0Experiments`. See [product boundaries and migration](Docs/ProductBoundaries.md).

The remaining engine and campaign files are integration evidence, not a second
definition of the PL/0 language.

The canonical grammar is bundled at
`Sources/PL0Language/Resources/PL0.grammar`. Every supported parser engine is
validated against the same grammar identity and conformance corpus.

## Development

```sh
swift build
swift test
```

Swift 6.1 and macOS 13 or newer are required.

The detailed design notes live in [`Docs/`](Docs/), and the opt-in optimized
parser benchmark is available through `scripts/benchmark-pl0.sh`.

Semantic models retain their shared navigation index; see
[semantic query ownership](Docs/SemanticQueries.md).

LR artifacts now come from one native execution; see
[native LR ownership, measurements and migration](Docs/NativeLRArtifacts.md).

See [parser session state](Docs/ParserState.md) for canonical CST caching,
selected-engine ownership and reset behavior.

Prepared input and analysis use the platform source contracts; see
[canonical source contracts and legacy adapters](Docs/CanonicalSourceContracts.md).

Lexical reuse evidence is projected by Lexer's
`RestartAndConvergeMetrics.incrementalEvidence`. Prefix/suffix counts, generated
tokens and full/incremental strategy labels therefore have one shared owner.
The kit retains its existing public evidence accessors.

Typed parser input delegates to Lexer's `TypedTokenStream`. The kit retains
its EOF and invalid-token policies and terminal naming; Lexer validates UTF-16
spans and projects parser source ranges. No language-specific parser recognizes
source text inside this adapter.

Generic parser reuse evidence comes from Parser's
`LanguageParserReuseMetrics.incrementalEvidence(totalTokenCount:)`, available
through the existing `ParserReuseMetrics` alias. PL/0 supplies the token total;
Parser owns the token/node projection. Native LR and Earley evidence retains
its engine-specific dimensions.

### Grammar-driven recovery trial

See [the profile-guided recovery optimization](Docs/LLRecoveryProfiling.md) for the shared disabled-trace hotspot and measured follow-up.

See [the iterative partial-recovery fix and repeated measurements](Docs/IterativePartialRecovery.md) for the follow-up to the large-input stack failure.

See [the release responsiveness comparison](Docs/GrammarLLResponsiveness.md) for the measured LL/reference tradeoffs and reproduction command.

See [the native incremental CST and semantic trial](Docs/GrammarIncrementalCSTTrial.md) for session reuse evidence and its limits.

See [the explicit recovery acceptance corpus](Docs/RecoveryAcceptanceCorpus.md) for the named exceptional-case contracts.

See [the recovery-parity report](Docs/GrammarRecoveryTrial.md) for native LL repair/source-mapping evidence, recovered CST and semantic parity, partial assignment analysis, and the remaining production-adoption blockers.

The [provider-facing grammar LL adoption trial](Docs/GrammarProviderAdoptionTrial.md)
exercises existing language-service commands with complete, partial and diagnostics-only
results through a package-only candidate selection; production defaults are unchanged.
