# Grammar-driven LL production switchover

PL0Language now obtains canonical editing syntax from **Grammar + LL-Parsing**.
The frontend, document session, provider, formatter and compiler consume that
path. Selecting LR or Earley adds a native algorithm artifact; canonical syntax,
recovery and semantic bindings still come from the LL grammar. No reference
recognizer or reference region cache is linked by PL0Language itself.

## Where to find the implementation

| Concern | Owner / file |
|---|---|
| Source snapshots, tokenizer ownership, document result cache | PL0Parser.swift |
| One canonical session and optional inspector engine | PL0ParserState.swift |
| LL configuration, strict parsing, repair validation, result availability | PL0GrammarParser.swift |
| Native LL memo and dependency-checked semantic cache | PL0GrammarSession.swift |
| Grammar roles → existing PL/0 semantic/compiler CST roles | PL0SyntaxProjection.swift |
| Conservative eligibility for authored partial syntax | PL0PartialSyntax.swift |
| Native repairs/diagnostics → PL/0 source coordinates | PL0RecoveryProjection.swift |
| Independent reference parser and old region-cache characterization | PL0Experiments/PL0Reference*.swift |

Recognition and recovery algorithms remain shared. PL/0 owns its grammar roles,
semantic meaning and projection; it does not gain another scanner or recovery
algorithm. The public frontend's analysis result and the document session retain
one semantic index per analysis. Compiler analysis consumes that result instead
of binding its tree again. Partial analysis retains its established fresh semantic
fallback and clears the dependency cache.

The old experiment names (`PL0GrammarCSTTrial`, `PL0GrammarCSTSession`, etc.) are
compatibility aliases to the production runtime. They do not hold a duplicate
implementation. Reference comparisons explicitly import PL0Experiments and use
`PL0ReferenceFrontend`; differential tests must never silently compare production
with itself.

## Compatibility and service availability

`ParserEngine.grammarLL` is the canonical choice. The legacy source spelling
`.referenceLL` aliases it so current initializer calls still compile; it does not select the
oracle. Its raw display value is now `Grammar LL`. Exhaustive switches must use
`.grammarLL`, and persisted old raw values need migration. The reference recognizer
`ReferencePL0Parser` moved from PL0Language to PL0Experiments. Consumers importing
that oracle must update their module import. This is a minor-version migration
for the pre-1.0 kit, not a silent patch release.

The historical nonthrowing ParseResult/PL0Analysis APIs remain total. Their new
`syntaxAvailability` distinguishes:

- `complete`: a complete derivation, possibly repaired. Error diagnostics still
  prohibit compilation and formatting.
- `partial`: supported, source-proven holes. Navigation uses authored facts;
  syntax diagnostics and availability prohibit compilation and formatting.
- `diagnosticsOnly`: a source-retaining Program/UnavailableSyntax envelope, not
  a recognized derivation. It has current diagnostics and lexical tokens, no
  guessed declarations/scopes/references, and no unvalidated quick fixes.

The provider exposes diagnostics-only lexical highlighting through the same token
projection/semantic-token encoder. Semantic commands are unavailable instead of
using an older revision. Unexpected projection errors are converted to explicit
current-source diagnostics by the legacy nonthrowing boundary; the strict parser
API continues to throw. Errors never trigger a reference fallback.

All 11 named abstentions in the [acceptance corpus](RecoveryAcceptanceCorpus.md)
remain conservative. This is not complete malformed-language coverage: an
unfinished RHS at EOF without an authored closing boundary can also temporarily
withhold semantic services. Restoring authored syntax restores services. No
missing name, value, relational operator or scope is guessed to maintain an
appearance of uninterrupted navigation.

Quick-fix replacement spellings now come from the existing grammar's finite
lexical rules. Identifier/number classes remain non-insertable. The context-free
host hook conservatively surrounds inserted word literals with whitespace so
`end`, `then` and `do` cannot merge neighboring tokens. Repair replay and provider
round-trip tests still validate repairs independently.

## One provider analysis contract

`PL0ProviderBackend` returns `PL0Analysis` directly. `PL0ProviderSession` retains
one current analysis and derives source text, lexical input and availability from
it. The former `PL0ProviderOutcome` and duplicate availability enum are removed;
`analysis.parse.syntaxAvailability` is the authoritative service gate.

Complete and partial results keep their established semantic services. A
diagnostics-only result keeps lexical highlighting while withholding semantic
commands, semantic diagnostics and unvalidated repairs, even if it happens to
carry semantic facts. Lexical failures publish no parser/binding work; syntax
abstentions retain canonical LL evidence separately from inspector artifacts.
No parser, binder or semantic index is rebuilt by this projection.

The small backend protocol remains for independent oracle comparisons and
deterministic actor-reentrancy tests. Generation tickets still reject superseded
results, reset clears the one retained value, and results for a different requested
snapshot are rejected before installing commands. This is a package-internal
simplification; public provider APIs and parser/recovery policies are unchanged.

The follow-up passes **229 release tests** and the optimized stdio workflow.
New regressions verify availability gating even with carried semantic facts and
repairs, canonical evidence under all three engine choices, and rejection of a
backend result for another snapshot. Existing recovery, stale-result, reset,
compiler, reuse and independent-oracle checks remain in place. Runtime sources
shrink by **42 lines net**, including the new guards and explanatory comments.
ModEdit is unchanged by this follow-up.

## Completed frontend and document results

`PL0ParserState.analyze` now returns a total `PL0Analysis`. The frontend and
session no longer recover analysis from an optional parser-state side effect or
run a fallback binding pass after a separate parse lookup. Canonical complete and
partial results retain their existing semantic index; the diagnostics-only
boundary creates its empty semantic model once. Inspector artifacts are attached
without changing canonical syntax, availability or binding ownership.

The document session retains one completed analysis. Its parse result and source
identity come from that value; the old separate parse/snapshot fields are gone.
Public `parse` overloads are compatibility projections of `analyze`. A cache hit
requires the complete SourceSnapshot (revision and content), and reset clears
both completed results and all native caches. "Completed" describes an operation,
not valid syntax: repaired, partial and diagnostics-only results remain cacheable
without authorizing compilation.

A separate one-entry preparation cache preserves repeated lexical preparation
before analysis, including token ownership and recorded work metrics. Preparation
of another snapshot cannot displace a completed result or change the baseline
used to validate legacy edit hints. Completing a new analysis retires the transient
preparation entry; looking up an existing completed result does not retire it.

Formatting the completed snapshot passes its parse directly to the existing
validated formatter writer, preserving syntax/error gates without another parse
or binding run. Formatting other text uses the preparation-only/stateless path
and leaves document parser/binding caches unchanged. No parser, lexer, recovery
policy, semantic algorithm or public API is replaced by this coordination change.

This consolidation passes **232 release tests** and the optimized PL/0 stdio
workflow (recovery, definitions, references, applied rename and shutdown). New
regressions cover every engine and syntax-availability state, completed-result
identity, independent preparation/formatting, reset, and legacy edits after
unrelated preparation. Runtime sources shrink by **33 lines net**. ModEdit and
public dependency pins remain unchanged.

## Grammar-session semantic ownership

The internal recovery path now returns `PL0GrammarRecoverySyntax`: complete or
supported partial parse products, native recovery evidence and source mapping.
It does not bind names. `PL0GrammarSession` owns the analysis decision:

- Complete syntax uses the existing dependency-checked semantic analyzer.
- Supported partial syntax clears the dependency cache and binds once, freshly.
- Unavailable syntax clears the dependency cache and produces one empty model.
- Lexical, grammar and projection failures reset native and semantic state. The
  production boundary returns current diagnostics-only analysis, while the
  public experiment session retains its throwing behavior.

`PL0ParserState` consumes that completed analysis and only decorates the parse
with optional LR/Earley inspection artifacts. It never runs a semantic analyzer
or creates a second semantic index.

Public `parseRecovering` overloads retain their `partialAnalysis` convenience
through a thin grammar-session adapter. Production execution bypasses that
adapter; its evidence and completed result share the same partial analysis.
Public session evidence still exposes `analysis == nil` for unavailable syntax,
while the internal completed result remains total. Unsupported syntax does not
become accepted or gain guessed declarations, repairs or executable code.

Recovery evidence timing now measures syntax/recovery projection, excluding
partial binding, just as complete binding is outside recovery timing. Aggregate
operation timings remain distinct; this ownership change makes no speedup claim.

Validation: **235 release tests** pass, including the existing acceptance,
warm/fresh parity, compilation gates and engine campaigns. New regressions
check every availability, both public recovery adapters, shared partial-result
identity, and binding/native-cache reset after partial, lexical-failure and
unfinished-EOF revisions. The optimized stdio recovery/navigation/rename workflow
also passes. This change consolidates responsibility; compatibility adapters and
explanatory comments add **41 runtime source lines net**, with no new shared
abstraction, dependency or ModEdit changes.

## Highlighting from finalized bindings

After visiting parser-owned syntax, the semantic analyzer projects declaration
classifications from its finalized symbols and use classifications from resolved
references. Declaration, reused-reference and newly resolved-reference branches
no longer maintain a parallel mutable highlighting array. This follows Pascal's
fact-first projection without introducing another shared abstraction.

The public `semanticTokens` array still includes its existing lexical keyword,
number and operator classifications and is sorted by source offset. Duplicate
rejected declarations and unresolved uses gain no invented binding; wrong-kind
uses retain the actual resolved symbol kind and existing diagnostic. Supported
holes retain their proven bindings, while diagnostics-only models stay empty.
Provider/LSP aliases, declaration modifiers, compiler facts, binding dependency
checks and reuse counters are unchanged. The result is constructed once with the
existing semantic model; queries do not rebuild it.

Validation: **238 release tests** pass, including explicit highlighting
expectations for duplicates, unresolved and wrong-kind uses, shadowing, holes,
lexical classes and declaration modifiers. Warm/fresh checks cover reused
unresolved bindings, a resolved replacement and a variable-to-constant change
that invalidates dependencies. Existing provider/LSP, recovery, compiler and
independent-oracle campaigns remain green, as does the optimized stdio workflow.
One mutable analyzer field and three branch-specific emission sites are removed;
the runtime file grows three lines net, including four explanatory comment lines.
There are no public API, dependency, shared-package or ModEdit changes.

## Identity validated at compilation

`PL0LanguageKit.compile` creates the shared `GrammarArtifactIdentity` once, after
validating the grammar's typed bindings. The immutable artifact stores that
identity; its existing `artifactID`, `revision` and `fingerprint` properties are
read-only views of it. Identity lookup no longer hashes grammar source or uses
`try!`, and compilation no longer calculates a second fingerprint independently.

The identity format is unchanged: language `pl0`, notation `Workbench`, normal
form `BNF`, the shared source fingerprint algorithm and empty provenance. Source
spelling remains significant, including whitespace. Valid custom IDs and the
full UInt64 revision range keep their existing values. Empty/whitespace-only IDs
now throw the shared `ExperimentContractError.emptyField("grammar.artifactID")`
during compilation. Existing grammar-error precedence and mismatch guards remain
unchanged; this adds no parser, recovery, binding, cache or dependency policy.

Validation: **241 release tests** pass, including exact shared-identity
compatibility, custom IDs, revision boundaries, invalid-ID rejection and
ID/revision/source mismatch guards. All three engine choices publish the stored
identity, and existing hot-reload isolation, recovery, semantic reuse and compiler
campaigns remain green. The optimized stdio workflow also passes. Runtime source
line count is unchanged; no shared packages, dependencies or ModEdit files change.

## Concrete provider recovery edits

Native recovery actions remain parser-owned. At the provider boundary,
`PL0RecoveryProjection.providerEdits` resolves finite literal spellings from the
session's active grammar and emits zero-width `.replace` insertions. Source
neighbors determine word separation; co-located word insertions are padded
conservatively so missing nested ENDs cannot merge after whitespace. Event order,
cost, expected terminals and diagnostic links are retained. Deletions keep their
original source ranges. Invalid UTF-16 boundaries and nonliteral categories
such as identifiers/numbers produce no actionable replacement.

The existing `PL0Provider.recoveryReplacement` API passes concrete replacement
text through for editor and LSP consumers; terminal-only legacy insertions keep
their bundled-grammar behavior. Custom grammar repairs no longer use that legacy
lookup. ModEdit already understands zero-width replacements in Problems and ghost
annotations, and the existing LSP code-action path uses the same callback. No
shared contract, dependency, parser policy or ModEdit source changes are needed.

Validation: **245 release tests** pass. New regressions apply native insertion
and deletion scripts and require clean fresh parsing; cover renamed THEN/END
spellings through provider and versioned LSP code actions; reject category
invention and invalid/split-surrogate ranges; and protect co-located EOF words
and underscore/digit neighbors. Existing recovery acceptance, provider parity,
compiler and reuse campaigns stay green. The rebuilt optimized stdio workflow
passes recovery, definitions, references, applied rename and shutdown.

The provider's inline mapping is replaced by one source-aware projection in the
existing recovery file. Runtime sources grow **49 lines net** for spelling,
spacing and strict range validation; no new production file or shared framework
is introduced. ModEdit's working-tree diff is unchanged.

## Compatibility CST entry points

`LRPL0Parser.parse` and `EarleyPL0Parser.parse` delegate directly to the canonical
frontend. They no longer run a native parser solely to discard its artifact
before building the editing CST. The unused artifact-accepting helpers are gone.

`recognize` and `parseDetailed` still execute the independent native engines and
report native acceptance, traces and forests. A repaired canonical CST does not
certify native acceptance. Document sessions still run their selected supplementary
inspection engine separately; that intentional work is unaffected.

The existing protocol API, descriptors, custom grammar handling and legacy
source reconstruction are preserved. Canonical CSTs, diagnostics, recovery and
parser reuse output retain their existing meaning. No cache, recovery, lexical
or semantic algorithm changes, and no new dependency or abstraction is introduced.

Validation: **247 release tests** pass, including protocol dispatch with valid,
repaired, partial, diagnostics-only and lexical-failure inputs, both with and
without source text. Custom grammar/Unicode/CRLF checks preserve CST, diagnostics,
recovery and reuse output while confirming native strict rejection and artifact
APIs remain independent. The optimized stdio workflow also passes. No ModEdit
source or dependency changes are needed.

## Engine-owned LR inspection

PL/0 consumes `LRRuntimeInspection` from LR-Parsing for frame classification,
checkpoint-reuse markers and recognition statistics. Its `LRTraceAction` and
`LRTraceEvent` names are compatibility aliases to the shared display types.
Event IDs, action raw values, cursor indices, state, detail and stack depth keep
their existing values. The reuse marker stays outside native frame counts, and
native reuse evidence is forwarded without changing dimensions or units.

PL/0 retains typed terminal names, source/CST projection, its combined
LR/Earley `GrammarRecognition` value and the invalid-source fallback/reset path.
The shared view constructs no parser and owns no cache. Canonical editing syntax
and the independent Earley implementation are unchanged.

The public manifest requires LR-Parsing **0.8.4** for this additive API. Until
that release is published, validation uses this workspace's existing ignored
SwiftPM edit pointing to the local LR-Parsing checkout. No path dependency is
committed to the manifest, and ModEdit's public pins remain untouched.

Validation: **249 release tests** and the optimized stdio workflow pass with
this LR candidate. Cross-runtime checks cover public aliases, cold/warm traces,
rejection, changed token widths and Unicode trivia, unchanged native evidence,
and invalid-source fallback/reset. Existing independent generated-parser, budget,
CST, compiler, recovery and provider campaigns remain green. PL/0 runtime source
shrinks **22 lines net**; native frame normalization lives in LR-Parsing once.

## Engine-owned Earley forest inspection

PL/0 consumes `EarleyForestInspection` from Earley-Parser for cold and incremental
native results. `EarleyTraceAction` and `EarleyTraceEvent` remain compatibility
aliases. Forest-node ordering, action raw values, IDs, labels, extents, dots and
reuse markers retain their existing display conventions. These are structural
forest rows, not a chronological chart execution log. The acceptance row now
uses the active grammar's start symbol, fixing the previous hard-coded `Program`
label for custom grammars.

The shared view exports the portable forest once; it neither parses again nor
owns a session or source mapping. Native BSR-entry, forest-node and display-event
counts stay separate. PL/0 retains its legacy `max(BSR entries, display events)`
configuration count only at the artifact compatibility boundary. Native
incremental evidence is forwarded unchanged, and canonical LL editing, semantic
analysis and recovery remain independent of this inspection path.

The public manifest requires Earley-Parser **0.10.10** for the additive API.
Candidate validation uses an ignored SwiftPM edit pointing at the local Earley
checkout; no path dependency is added to the manifest. ModEdit is untouched.
PL/0 runtime source shrinks **34 lines net**. Permanent tests compare cold/warm
forests, rows, legacy counts and native evidence through accepted, edited and
rejected inputs, include Unicode trivia and reset, and verify a custom `Block`
start symbol. Shared engine tests independently pin row order, label fallbacks,
nullable and ambiguous forests, and nil versus empty snapshot behavior.

Validation: **251 PL/0 release tests**, **93 Earley release tests**, and the
optimized PL/0 stdio recovery/navigation/rename workflow pass.

## Shared token-name grammar configuration

Grammar now owns `tokenNameGrammar()` and `TokenNameGrammar.runtimeGrammar()`.
PL/0 stores that immutable configuration once. LL, LR, Earley and experiment
adapters all use the same conversion; they do not rebuild runtime rules from
PL/0's typed compatibility productions. The public `productions` property is a
computed typed view, materialized only when requested. Compilation validates all
significant token bindings before that view can be read.

The existing production order, `p<ordinal>:<goal>` IDs, nullable rules and start
symbol remain unchanged. Grammar resolves lexical aliases by priority and source
order and reports unknown symbols; PL/0 translates failures into its existing
kit error. Typed terminal/nonterminal coverage, source identity, recovery policy,
CST roles and semantic rules remain owned by PL/0. Pascal uses the same shared
configuration, retaining its separate unused-token validation.

The public manifest requires Grammar **0.9.3**. Candidate validation uses the
existing ignored local Grammar edit until publication; no path dependency is
committed. ModEdit remains untouched.

## Reuse and experiment evidence

LL-Parsing reuses accepted grammar rules; PL/0 still materializes canonical role
nodes. `reusedNodeCount` is zero, while native token reuse and semantic dependency
reuse remain separately measurable. Recovered revisions never seed the next
native memo. Old node-identity/recovered-region replay tests remain on the
experiment-only oracle, and production tests require native reuse after known
accepted edits. Random malformed streams still require warm/fresh equality;
they cannot be required to hit an accepted native cache they never establish.

The product campaign protocol is now v3: its canonical LL gate requires native
**token** reuse instead of claiming projected syntax-node identity reuse. Fresh
correctness, fallback and other engine gates remain enforced. Experiment metadata
identifies the actual grammar implementation; diagnostics-only runs export
rejection with no syntax fingerprint rather than fingerprinting an envelope as
recognized syntax. Historical benchmark data remains unchanged; the measurement
script's new default is AfterProductionSwitch and hashes the promoted runtime
and relocated oracle.

## Verification and release boundary

Original switchover validation passed: **227 PL/0 release tests**, **419 ModEdit tests** in an
isolated checkout using the candidate packages, and the optimized PL/0 stdio
workflow (recovery, definitions, references, applied rename and shutdown).
ModEdit compiled its app and experiment CLI against the new kit. The consumer
fixture changes retain all missing/skipped-marker assertions using lexically
valid syntax errors; lexical failures no longer imply actionable parser repairs.


```sh
swift test -c release
python3 scripts/lsp-smoke.py .build/release/pl0-language-server
```

The service acceptance corpus, independent valid/recovered CST and semantic
comparisons, bytecode comparisons, mutation campaigns, provider commands and
finite-repair round trips remain permanent regressions. An isolated ModEdit copy
can test the candidate through temporary path dependencies without modifying the
working checkout's pins.

Release order: publish LL-Parsing **0.5.5** with the current native-recovery APIs
and trace fix, then PL0-LanguageKit **0.19.0**, then update ModEdit's public pin.
The kit now requires LL >= 0.5.5 to reject older packages lacking the production
API. Until that tag exists, development uses the existing LL checkout override;
this is not a claim that public-only resolution already succeeds. This increment
publishes no package, creates no public tag and changes no ModEdit dependency pin.
The small ModEdit inspector-label update stays uncommitted and unpushed.

This removes duplicate **production recognition**, not all PL/0 compatibility
projection. Role projection and conservative partial-service checks remain real
maintenance costs. Moving tested code between products is not a claim of a large
net source reduction; the benefit is one production grammar/recovery path and an
independent optional oracle.

Source accounting for the original production switchover, against its checkpoint: all kit `Sources/**/*.swift`
files grew from **5,713 to 5,856 lines** (including comments), a net 143 lines.
Production receives the tested grammar projection/partial-service code, while
experiments lose those implementations and retain a smaller oracle harness.
This is a semantic ownership simplification, not a net line-count reduction.
