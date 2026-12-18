# Editing, execution and experiments

PL/0 has one language definition and separate opt-in products. This is a package
boundary change, not a grammar, recovery, semantic or bytecode rewrite.

| Product | Owns | Does not own |
| --- | --- | --- |
| `PL0Language` | Grammar resource, typed tokens, incremental lexing/parsing, recovery, formatting, semantics and editing provider/session | Compiler, VM, all-engine comparison sessions and campaigns |
| `PL0Execution` | Compiler/lowering, Compiler syntax adaptation, bounded VM and execution-enabled provider | A second lexer or semantic analyzer |
| `PL0Experiments` | Full ecosystem comparisons, experiment envelopes and grammar hot-reload campaigns | Editor state or an independent lexical frontend |
| `PL0FrontendConformance` | Cross-client fixtures and product campaigns | Application UI |

The existing SLR and Earley **editing engines** remain in `PL0Language` alongside
the reference LL parser. Their selection, traces and native incremental behavior
are existing editing API. This increment removes Compiler, CYK, RNGLR and the
Earley table parser from the core target's dependency closure; it does not invent
an engine registration framework to move the selectable editing parsers too.
Pure experiment identity/reuse schema values remain in the existing public parse
contract. SwiftPM still resolves all package-level dependencies even when only
an editing product is selected; optional products change the build/link graph.

## Consumer examples

```swift
import PL0Language

let editing = PL0LanguageSession()
let snapshot = SourceSnapshot(version: 1, text: "var x; begin x := 7 end.")
let analysis = await editing.analyze(snapshot)
```

Execution is explicit and reuses the session's accepted analysis:

```swift
import PL0Execution

let artifacts = try await editing.compileArtifacts(snapshot)
let result = try PL0VirtualMachine().run(artifacts.program)
```

`PL0Provider` advertises editing services. A host that supplies compile/Run
commands uses `PL0ExecutableProvider`, which adds those capabilities while
forwarding document language sessions to the same editing provider. The stdio
server remains editing-only and does not link execution.

Comparisons retain their own native state:

```swift
import PL0Experiments

let comparisons = PL0ExperimentSession(editing: editing)
let report = try await comparisons.compare(snapshot)
```

For a custom grammar, pass the same `languageKit` to the editing and comparison
sessions. The comparison validates the prepared input's grammar fingerprint.
Keep the comparison session between requests to retain RNGLR native reuse.
The comparison consumes `editing.prepared(for:)`; it does not tokenize the
same snapshot through a separate frontend. That boundary and the language-kit
getter are deliberately small public composition points.

## Migration

Compiler/VM names move from `PL0Language` into `PL0Execution`. Session `compile`
and `compileArtifacts` are extensions supplied by that product. Import it and
add its product dependency wherever those APIs are used.

All-engine comparison and campaign names move into `PL0Experiments`. Replace
`editing.compare(snapshot)` with a retained `PL0ExperimentSession` as above.
`PL0FrontendConformance` imports that product itself, so the existing REPL and
Workbench experiment entry points do not require source changes.

ModEdit links both optional products explicitly. Its comparison session is lazy:
ordinary editing and compilation do not construct the comparison laboratory.
The grammar resource bundle name, artifact IDs and source fingerprints remain
unchanged. Historical `modedit` text in an artifact ID is not an application
module dependency and is retained for compatibility.

## Validation and release

Run `swift test` for the existing package suite and the new provider/analysis
boundary checks. A fresh scratch build of `pl0-language-server` verifies that
Compiler, CompilerBridge, PL0Execution, PL0Experiments, CYK, RNGLR and Earley
Table modules are absent from that build. The three frontend experiment reports
must continue to have identical observations.

This is a local candidate for **0.17.0**: moved public declarations require new
imports, so it is not a patch-only release. Publish the kit before updating
consumer minimums and public lockfiles. ModEdit currently uses a temporary local
edit; no public tag or remote is changed by the extraction. REPL and Workbench
can adopt the release by changing their package requirement without changing
their experiment entry-point source. The semantic and compiler token walkers
are intentionally unchanged; syntax-driven simplification is the next phase.

Validated: 100 existing package tests and two new product-boundary tests pass.
ModEdit's 419-test suite and five focused adapter checks pass. A clean server
build excludes all seven forbidden execution/comparison module names listed
above. Unchanged REPL/Workbench experiment entry-point sources compile/run in
an isolated harness; their 30 observations match ModEdit's report exactly.
This does not claim a full REPL or Workbench application build or manual UI test.
