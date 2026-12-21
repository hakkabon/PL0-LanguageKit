> Production follow-up: see [Grammar-driven LL production](GrammarLLProduction.md). The internal-only status below describes the earlier trial; its acceptance expectations remain in force.

# Grammar-driven PL/0 CST parity trial

`PL0GrammarCSTTrial` is an optional `PL0Experiments` API. It proves the first
adoption gate: valid-source syntax can come from the compiled grammar through
LL-Parsing and still satisfy the existing PL/0 semantic and compiler contracts.
The production editing parser and its three engine selections are unchanged.

## Run the campaign

From this repository:

```sh
swift test --skip-update --filter GrammarCSTTrialTests
swift test --skip-update
```

The focused campaign contains seven test groups, including parameterized cases:

| Evidence | Scope |
| --- | --- |
| CST and bindings | 21 fixture entries: accepted corpus, mutation seeds and 10 targeted examples |
| Compilation and execution | Seven programs; exact bytecode equality and independent golden global values |
| Recognition rejection | Four malformed corpus examples and trailing input |
| Grammar-only change | Remove `CALL IDENTIFIER`; native recognition rejects it while the hand-written oracle still accepts it |
| Projection guard | A grammar accepting `call p()` reaches the explicit unsupported-shape error |
| Lexical guard | Invalid source is rejected before native recognition |
| Experiment interchange | Bundle round trip, native provenance, equal syntax fingerprints, no fallback or parsing-reuse claims |

Fixtures cover empty statements (including semicolon slots), constants, variables,
multiple/nested procedures, shadowing and static links, all six comparisons,
odd conditions, unary signs, arithmetic precedence and left associativity,
nested parentheses, loops, comments, CRLF and non-BMP comment text. Syntactically
valid examples with binding errors compare semantic diagnostics as well.

Node identity is excluded by the existing shared CST equality contract.
Structure, ranges, origins, terminal spelling, position and disposition are
compared. Both analyses share one immutable lexical input, so source token
identities and semantic binding IDs can also be compared directly.

## Data flow and ownership

1. `PL0Frontend.prepare` supplies the existing lexical snapshot; it does not parse.
2. `LLParser.parse(stream:)` consumes `pl0EcosystemGrammar(artifact)` and the
   existing shared typed-token adapter. Recognition is strict and whole-input.
3. A small leaf-binding pass verifies every parser-owned leaf span against its
   original source token. Parser's `ParseRecoverySourceMap` computes nonterminal
   ranges and empty-production anchors. The ordinal in this pass is coordinate
   mapping, not production prediction or token-based recognition.
4. The role projection maps the native derivation into the legacy CST contract.
   Grammar lists flatten into source order; expression/term chains preserve the
   existing compiler's left-fold semantics. No semantic facts come from the oracle.
5. The existing `PL0SemanticAnalyzer`, `PL0Compiler` and `PL0VirtualMachine` consume
   the candidate result unchanged. Tests independently analyze and compile the
   reference result for comparison. Execution stays in its optional product;
   `PL0Experiments` gains no execution dependency.

The trial distinguishes lexical failure, native recognition rejection, source
leaf mismatch and unsupported projection shape. Unsupported accepted grammar
shapes never produce a guessed CST. Recognition failures never return a repaired
or reference CST. Configuration fingerprint mismatches retain the existing kit
error. Parsing metrics report full work, zero reused nodes and the actual
projected node count; parsing duration includes recognition and projection.

## Use the API

```swift
import IncrementalParsing
import PL0Language
import PL0Experiments

let kit = PL0LanguageKit.bundled
let prepared = PL0Frontend(languageKit: kit).prepare(
    IncrementalParsing.SourceSnapshot(text: "var x; x := 1.", revision: .init(1)))
let candidate = try PL0GrammarCSTTrial(languageKit: kit).parse(prepared)
let semantics = PL0SemanticAnalyzer().analyze(prepared, parse: candidate)
let analysis = PL0Analysis(prepared: prepared, parse: candidate, semantics: semantics)
```

`candidate.experimentRun(...)` uses the existing experiment envelope. Its engine
ID is `grammar-ll-cst-trial`, and its implementation explicitly names
`LL-Parsing.LLParser + PL0-LanguageKit.PL0Experiments`. It does not impersonate
reference LL or a production engine. Bundles can hold reference and candidate
runs together; timing values should not be treated as deterministic equality data.

## Maintenance assessment and adoption gates

The initial valid-only trial was one implementation file, approximately 250 lines including public
API, error handling, source mapping, comments and role projection. It uses shared
parser/CST/source-map values rather than introducing another tree framework.
Its shape rules account for the current 20 grammar nonterminals. These are
compatibility mappings to roles such as `DeclarationName`, `AssignmentTarget`
and `ProcedureReference`, not lexical rules or a second input recognizer.

This compatibility layer is a real maintenance cost. An accepted new grammar
shape may need a new role mapping; changing the grammar does not automatically
define semantics. Compare that cost with the roughly 370-line private reference
parser, which also implements recovery and region reuse absent from this trial.
The counts are not feature-equivalent, and this increment adds experimental code
without deleting production code. A net production reduction is not established
until all adoption gates pass and the duplicate production path can retire.

Remaining gates:

- Recovery quality and responsiveness: diagnostics, repairs and source mapping
  on the malformed/edit corpus, including unfinished declarations and delimiters.
- Native LL incremental state reuse: warm versus fresh CST/binding/compiler parity,
  with truthful independent evidence and stable source-token ownership.
- Profiles and maintenance review: projection allocations, rule-specific mapping
  growth and any compatibility burden on semantic/compiler consumers.
- Controlled production adoption after those results justify it; retain the
  reference oracle in test/experiment infrastructure as appropriate.

Pascal is the architectural comparison: it consumes grammar-owned syntax directly.
If preserving PL/0's legacy CST makes the compatibility layer grow substantially,
review migration of consumers toward native grammar roles before adding another
recognizer or a generic semantic-mapping DSL.

The [recovery-parity trial](GrammarRecoveryTrial.md) now shares this projection and verifies exact recovered CST/semantic parity on targeted fixtures and matching-repair deletion cases. Different repairs and incomplete cases remain explicit; the production-adoption gate has not passed.
