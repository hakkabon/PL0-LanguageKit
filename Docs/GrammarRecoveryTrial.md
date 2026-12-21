# Grammar-driven LL recovery trial

This experiment extends the valid-input [CST trial](GrammarCSTTrial.md). It does
not replace the production editing parser. Run:

```sh
swift test --skip-update --filter '(GrammarRecoveryTrialTests|RecoveredCSTParityTests)'
```

Use `PL0GrammarCSTTrial.parseRecovering(prepared)` with the same prepared lexical
snapshot as the reference frontend. The candidate invokes only LL-Parsing's
recovery policy. It returns native diagnostics/repairs, a Parser-owned source map,
and a strictly validated native tree when the complete repaired stream parses.
`result.parse` additionally supplies the complete canonical `PL0ParseResult` for
the existing semantic analyzer. It is nil when strict repair replay is incomplete;
`result.partialAnalysis` separately exposes supported incomplete assignment syntax
and semantic services without certifying whole-input acceptance;
an unsupported accepted grammar shape throws instead of inventing semantic roles.
The candidate never consults the reference parser or silently falls back to it.

## Why strict replay is necessary

LL panic recovery can abandon a nonterminal and append `.empty`. The same tree
case represents an inserted terminal or a legitimate epsilon production. The
recovery tree alone therefore cannot establish a complete derivation or tell a
semantic consumer which empty nodes are declarations. The experiment projects the
strictly validated derivation through the same CST-role mapping as valid input;
it never forces the partial panic tree through that mapping.

`LLRecoveryReplay` belongs to LL-Parsing because it interprets the LL cursor
contract: repair indices name original input tokens. Parser's generic
`ParseRecoverySourceMap` instead replays evolving-stream indices. The adapter
normalizes these once, preserving edit order, validating skipped/deleted kinds,
and retaining original source indices. Insertions receive zero-width anchors;
no synthesized source string or second lexer is involved. Strict parsing of the
replayed terminal stream distinguishes a sufficient repair from an abandoned
partial parse. `validatedTree == nil` is an explicit failure of that gate.

The source map's `originalTokenIndex == nil` marks an insertion. Consumers must
never give it an authored declaration identity. Deleted source remains available
in the original prepared snapshot; it does not appear as a surviving mapped token.
The resulting CST feeds the existing `PL0SemanticAnalyzer`; no second binding
implementation is introduced. Syntax diagnostics remain attached, and the
existing compiler rejects their presence instead of silently executing a repair.

## Initial comparison and adoption decision

Unit repair cost counts each inserted/deleted token once (including each token
in a panic skip). Costs measure policy differences; the cheapest repair is not
necessarily the intended repair. The permanent tests record both engines' costs
and candidate whole-input completion separately.

| Broken source | Initial → current LL cost | Reference cost | Strict candidate replay |
| --- | ---: | ---: | --- |
| `var x x := 1.` | 4 → 1 | 1 | Incomplete → complete |
| `begin call p.` | 1 → 1 | 3 | Incomplete → complete |
| `var x; x := (1 + 2.` | 1 | 1 | Complete |
| `var x; x := 1` | 0 → 1 | 1 | Incomplete → complete |
| `var x; x := 1. .` | 1 | 1 | Complete |
| `const a = 1 var x; x := a.` | 2 → 1 | 1 | Complete; now preserves the variable declaration |
| Unicode/CRLF prefix, missing `)` before `end` | 1 | 1 | Complete |

### Missing declaration separators

LL now examines the actual pending grammar continuation before panic-skipping a
nullable tail. Recovery selects a nullable production only when it is unique,
the next pending terminal belongs to its FOLLOW set, and inserting that terminal
would expose a continuation matching the next **two** input tokens without any
further repair. Normal terminal recovery then inserts the separator. There is no
PL/0-specific rule name, keyword, token-scanning fallback or additional parser in
this implementation.

The two-token check distinguishes an assignment from a malformed declaration
list starting with the same identifier category. Ambiguous nullable productions
or continuation predictions, mandatory tails, EOF, and a next token that already
matches the separator do not authorize this shortcut. Prediction is bounded by
`max(32, 2 * productionCount)` steps; when that evidence is unavailable the
existing recovery policy remains in effect. Strict parsing behavior is unchanged.

Seven declaration fixtures now prove insertion-only recovery, original-token
retention, expected declaration names from native grammar nodes, zero-width
repair anchors, and strict whole-input replay. They include multiple names,
consecutive missing separators, a nested procedure body, a following procedure,
and Unicode/CRLF trivia. The same grammar-continuation rule repairs a missing
`end` in `begin call p.` without deleting its period. This is evidence for that
fixture, not a claim that all missing-block-delimiter cases are solved.

### Missing final punctuation at EOF

The trial opts in to `LLParser(grammar:eofCompletionTerminals:)`. Its vocabulary
is derived from the compiled grammar's significant `.literal` lexical rules,
projected into the same normalized terminal names used by the parser. There is
no duplicate PL/0 punctuation table. Identifiers and numbers remain lexical
classes and cannot be synthesized by this policy.

At true EOF, LL may finish a nullable tail only after proving that the entire
remaining stack reaches EOF through unique nullable productions and explicitly
permitted terminals. The proof is bounded by `max(32, 2 * productionCount)`; it
cannot choose a nonnullable production to invent an operand or declaration.
Normal terminal recovery then records the actual insertions. The opt-in
vocabulary guards all EOF terminal insertions before ordinary recovery or
boundary unwinding, and only exact, nonempty `.string` entries authorize them.
The default policy and strict parsing remain unchanged.

Seven EOF fixtures validate a final period, declaration semicolon plus period,
nested `)`/`end`/period, procedure punctuation and EOF after Unicode comments and
CRLF. They check the exact insertion order, original-token identity retention,
zero-width anchors at the authored document's UTF-16 end, native declaration
names and strict whole-input replay. Ten truncated semantic examples (including
`var`, `call`, `const a =`, and an unfinished expression) remain incomplete and
never receive invented identifier or number tokens. Empty input also remains
incomplete: legacy panic recovery may label its abandoned start rule `recovered`,
but the trial's strict replay does not certify it.

### One missing semicolon, `then` or `do` across expression tails

Four previously differing-policy cases now insert one structural token and
retain the following statement instead of deleting its authored tokens:

| Missing token | Source fragment | Previous native result | Current result |
| --- | --- | --- | --- |
| `;` | `x := 0 while x < 4 do ...` | Deleted the loop | One semicolon insertion |
| `;` | `x := 0 call p` | Deleted the call | One semicolon insertion |
| `do` | `while x < 4 x := x + 1` | Deleted body tokens before inserting `do` | One `do` insertion |
| `then` | `if odd x x := (x + 1) * 2` | Deleted body tokens and inserted `then` too late | One `then` insertion |

The experimental adapter supplies `continuationInsertionTerminals` from the same
compiled `.literal` lexical definitions as its EOF vocabulary. There is no
PL/0-specific structural-token table or recognizer. LL considers only permitted
fixed tokens in the failed nullable rule's FOLLOW set, proving each candidate
plus two real input tokens through the actual pending grammar. Multiple valid
spellings, required operands, invalid lookahead or an exhausted prediction budget
make this path abstain. A missing relational/arithmetic operator is not resolved
by arbitrarily choosing an operator.

The proven token acts as temporary lookahead across nullable expression tails
and recursive statement-list productions. It becomes one original-coordinate
repair only when LL reaches its exact terminal slot, without consuming source.
Memo hits are disabled while completing that recovery; the existing session
contract already excludes repaired revisions from later reuse. Active boundary
rules retain priority over this opt-in continuation path. Strict parsing and the
production reference frontend are unchanged.

The four permanent fixtures assert exact insertion kind/offset, original-token
retention, no skipped terminals, strict replay and exact recovered CST/semantic
parity. The deletion campaign moves from 39/25/13 to **43 matching repairs,
25 incomplete cases and 9 different policies**. The remaining categories are not
silently counted as parity successes.

## Recovered CST and semantic parity

The strict and recovered paths now share their result builder, native-to-source
mapping and CST-role projection. The recovery adapter translates native LL edits
and diagnostics into the existing shared language products. Parser's
`ConcreteSyntaxTree` initializer owns missing/skipped/source terminal projection,
and `ParseRecoverySourceMap` owns repaired-to-original token coordinates.

Inserted terminals retain recovered origin and zero-width anchors. Missing
semantic terminals do not create authored declaration/reference roles. The
existing semantic analyzer also restricts bindings to retained source terminals.
Node spans follow the canonical consumed-source convention: an inserted closing
punctuation anchor beyond trivia does not extend the consumed source envelope.
The whole-input Program envelope still includes skipped trailing source. Genuine
empty productions keep their lookahead anchors.

A native Statement panic diagnostic plus its skip coordinates preserves the
canonical `ErrorStatement`/`RecoveredStatement` source-error roles. This uses
parser-owned rule context and repair provenance, not token-based recognition or
reference-parser output. Repairing a source error does not erase its syntax
history from the inspector.

Permanent `RecoveredCSTParityTests` establish:

- Exact CST equality for 23 targeted malformed examples: structure, roles,
  source ranges, origins and terminal dispositions. Repair actions also match.
- Exact symbols, references, scopes, semantic tokens and semantic diagnostics,
  plus Go to Definition and visible-symbol queries at authored identifiers.
- The same projection in recovery mode on the 21 valid-source corpus entries.
- A deletion campaign over all five shared mutation seeds: **39 matching-repair
  cases** have exact CST and semantic parity, **30** remain incomplete with no
  complete analysis input (19 now provide separate partial analysis), and
  **8** complete using different repair policies.
  The last category is reported separately; equality is never manufactured by
  changing either result or dropping semantic evidence.
- No authored identity for inserted semantic tokens; no complete-result input
  from an abandoned partial tree; and continued compiler rejection of repaired
  source. Supported typed holes have a separate partial-analysis path below.
- Shared experiment-bundle round trips retain native LL provenance, recovered
  status, repair evidence, matching syntax fingerprints and zero parser reuse.

Diagnostic wording and grouping remain engine-owned. LL can diagnose a panic
skip once with FIRST/FOLLOW expectations while the reference reports individual
deletions. This is not diagnostic-text parity; the original source ranges and
native expectations remain visible rather than being replaced by oracle text.

The explicit different-policy fixture `var x; begin x:=1.` illustrates the
boundary: LL inserts `end` before the period; the reference deletes that period
and inserts `end` and a new period at EOF. Bindings agree, but concrete terminal
history and scope/source envelopes need not. This is evidence of a real policy
difference, not exact recovered-CST parity.

## Partial arithmetic value analysis

For `x := ;`, `x := x + ;` or `x := x * end`, LL already reaches a grammar FOLLOW token and resumes
the surrounding production. The new opt-in `parseWithRecoverySyntax` result
retains that abandoned nonterminal as a typed hole rather than erasing its
identity into a bare `.empty`. It uses Parser's generic tree and original input
ordinals for source, inserted and hole leaves. Genuine epsilon nodes are distinct.
No recognition policy, token spelling or semantic value is invented by capture.

The PL/0 trial exposes `partialAnalysis` only when:

- LL finishes the enclosing Program recovery path, with diagnostics and no
  independent repair edits.
- Every hole is an Expression, Term or Factor in an authored assignment RHS or
  a condition with an authored `odd` predicate or relational operator, or an
  AssignmentTarget immediately before an authored `:=` and a supported RHS, or
  a ConstantName before an authored `=` and numeric value, or a Relation between
  two fully authored expressions in an authored clause frame, or an unfinished
  Relation/Expression suffix after one fully authored expression at that frame's
  authored `then`/`do` boundary.
- A condition also requires the enclosing authored `if`/`then` or `while`/`do`
  frame. A missing whole condition does not establish a value frame. An absent
  operator requires the explicit authored-operand or incomplete-tail proof above.
- Value provenance propagates only through existing arithmetic grammar roles,
  including operator tails and parentheses. Assignment values may end at `;`,
  `end` or `)`. Condition values may end at the corresponding authored relational
  operator, `then`/`do` or `)`, according to their exact grammar slot. Body
  statements and declarations do not inherit the condition's value context.
- All original source tokens survive in order and the existing CST-role
  projection accepts the remaining grammar derivation.

The partial CST contains zero-width recovered `MissingExpression`, `MissingTerm`
or `MissingFactor` nodes (plus `MissingAssignmentTarget` or `MissingConstantName` for absent names, and
`MissingRelation` for an absent comparison operator, or `MissingConditionTail`
inside an explicitly incomplete condition),
and no synthetic identifier or number terminals. The existing `PL0SemanticAnalyzer`
builds declarations, scopes, references and navigation from retained source just
as before. Authored operands, operators and following statements remain source
syntax; no default numeric value is substituted. Unsupported contexts, missing
clause delimiters, condition forms outside the supported incomplete-tail case,
operators outside the supported Relation slot, a missing target together with an
absent whole RHS, ambiguous operator runs, EOF
truncation and independent repairs continue
to abstain from partial adoption. These are deliberate limits, not whole-language
coverage.

```swift
let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
if let analysis = evidence.partialAnalysis {
    let definition = analysis.semantics.declaration(referencedAt: caretOffset)
    let visible = analysis.semantics.visibleSymbols(at: caretOffset)
    // Present analysis.parse diagnostics and the read-only partial CST.
}
```

For these outcomes `complete` is false, `validatedTree` and the complete `parse`
remain nil, and the existing compiler rejects the attached syntax diagnostics.
Partial analysis must not be relabeled as a complete repaired program or used to
execute synthesized source. Valid and completely repaired inputs keep their
existing complete-result contract and have no partial analysis.

`PartialAssignmentAnalysisTests` covers the requested loop, a hole before `end`,
nested local scopes, later procedures/calls, multiple RHS/operand holes and
Unicode/CRLF trivia. Operand cases include unary minus, division, parenthesized
arithmetic and a following independent semantic error. Semantic facts and navigation agree with the independent reference parser
for unaffected syntax. Missing-RHS typing cycles do not carry bindings across
revisions, and compiler rejection is tested. The shared LL tests compare classic
and annotated recovery runs, source ordinals after skips, inserted terminals,
genuine epsilon and boundary unwinding. Parsing metrics stop before semantic
construction; total trial elapsed time includes partial semantic construction.

### Operand-hole increment

The existing LL capture already identifies required `Term` and `Factor` holes.
This increment extends only PL/0's eligibility and role projection; no LL/Parser
API or semantic binding implementation changes are needed.

The four formerly unsupported numeric-deletion cases gained partial analysis:
missing terms after `+` in loop/procedure bodies and before `)`, and a missing
factor after `*`. That increment raised partial coverage from 3 to 7 of the 25
incomplete campaign cases; the authored-condition increment below raises it to 9.
Neither step changes whole-input acceptance.

Regression tests compare the resulting semantic facts, scopes, diagnostics,
Go to Definition and visible-symbol queries against the independent reference
analyzer. They verify exact hole kinds/UTF-16 anchors, preservation of authored
terminal identities and lossless source, and continued compiler rejection.
Required operands are never replaced by invented literals or names. Existing
whole-RHS and valid/fully repaired outcomes retain their contracts.

### Authored-condition increment

Condition operands now reuse the existing arithmetic holes and semantic
analyzer. Eligibility requires source-owned `odd`, or a source-owned Relation
node containing one relational operator, together with the enclosing source-owned
`if`/`then` or `while`/`do`. No predicate, operator, value or clause delimiter is
inferred. A separate container context must establish the condition before its
Expression/Term/Factor children become eligible arithmetic values.

The campaign cases `if odd then ...` and `while x < do ...` now retain bodies,
source identities and navigation through `partialAnalysis`. That increment raised coverage from 7 to 9 of the 25 incomplete cases. The
leading-operand increment below raises current coverage to 10. Complete
classifications remain **43 matching repairs, 25 incomplete and 9 differing
policies**. Supported partial outcomes still have `complete == false`, no
validated complete tree, no complete `parse` and compiler-blocking diagnostics.

`PartialConditionAnalysisTests` covers all six relational operators in both
`if` and `while`, authored odd predicates, arithmetic holes on either side of an
authored relation, parentheses, mixed assignment/condition holes, local scopes,
independent semantic errors after a hole, Unicode/CRLF and typing/document
changes. Semantic facts, diagnostic data, scopes and navigation are checked by
the same test helper as assignment partials against the independent reference
analyzer. Missing whole conditions, operators, introducers, clause markers,
assignment targets and independent repairs retain their conservative outcome.

No LL/Parser API, CST node kind, recovery strategy or semantic implementation
changes are required for this increment; only kit eligibility and tests grow.

### Missing left comparison operand

The authored-operator condition support now also preserves partial analysis for
`while < 4 do ...` and equivalent `if` forms. LL previously could not select the
comparison production without its first Expression and skipped the operator.
It now selects a production only when omitting exactly one required leading
nonterminal gives a unique bounded match for the fixed authored marker and the
next real token. No nullable prefix or terminal is omitted. Existing FOLLOW
resumption, explicit vocabulary authorization and boundary-policy priority remain.

The missing child occupies its grammar slot as an LL hole at the original
operator ordinal; it consumes no source and creates no token or recovery edit.
The existing PL/0 condition projection maps it to a zero-width recovered
`MissingExpression`. The authored relation and right expression keep their
original positions. The existing semantic analyzer retains body bindings and
navigation; it creates no reference for the absent operand. Parser memo hits are
disabled after this recovery decision, with no reuse claimed for the hole.

At that increment, partial coverage was **10 of 25 incomplete cases**, leaving **15** outside
partial adoption. The complete campaign categories remain **43 matching repairs,
25 incomplete and 9 differing policies**. The new case remains incomplete and
compiler-blocked. Neither the reference oracle nor its repair history is changed
to manufacture exact recovered-CST parity for differing policies.

Shared LL regressions cover source retention, unique and ambiguous productions,
nonterminal/nullable-prefix limits, lexical failures, missing right values,
existing FOLLOW holes, default/boundary policies and warm/fresh execution.
PL/0 tests check all six operators in both clause forms, the exact left hole and
source-owned relation, right numeric/value syntax, body definition queries,
local scopes, Unicode/CRLF and mixed missing operands. No PL/0 implementation
change, new public parser API, hole type or semantic binding implementation is
needed for this increment.

## Missing assignment targets

The grammar now names `AssignmentTarget ::= IDENTIFIER` and uses it in
`Statement ::= AssignmentTarget ASSIGN Expression`. This changes the grammar
artifact identity, but not its accepted language. Canonical valid-source CSTs
still contain the existing AssignmentTarget leaf, without an extra wrapper.
The existing LL leading-nonterminal recovery can therefore retain a missing
target as a typed hole before an authored `:=`, while parsing the RHS normally.
No shared parser API, token scanner or semantic implementation was added.

The projection emits a zero-width recovered `MissingAssignmentTarget` at `:=`.
It owns no authored identifier and creates no write reference. All original
source tokens survive, including RHS identifiers, operators and following
statements. For example, `const n=3; var x; begin :=n end.` retains a read of
constant `n`, without inventing a target or reporting that `n` is not writable.
An unknown RHS identifier still receives its own semantic diagnostic.

Current campaign results are **39 matching complete repairs, 30 incomplete
cases (16 with partial analysis), and 8 differing repair policies**. Five
previous complete outcomes used destructive target recovery; they now remain
honestly incomplete with source-preserving partial services. All six
missing-target deletion cases provide partial analysis. Fourteen incomplete
cases remain outside adoption. Compilation remains blocked, and production
editing continues to use the reference parser.

Permanent target tests cover scopes, shadowing, procedure and clause bodies,
multiple holes, constants, unknown RHS names, Unicode/CRLF, original token
identity, navigation, and typing a real target to restore complete analysis.
Missing target plus absent whole RHS and independent repairs still abstain.
The full suite passes **188 tests**. Valid-source CST, semantic and compiler
parity remain covered. Partial target comparisons retain declaration, reference,
scope, semantic-token and query checks against the independent reference;
diagnostic expectations use source-based goldens because the reference can
mistake an RHS constant for an assignment target. Its behavior is not rewritten
to manufacture parity.

## Missing constant names

`ConstDefinition ::= ConstantName EQUAL NUMBER` now names its required identifier
role with `ConstantName ::= IDENTIFIER`. The accepted language is unchanged;
valid canonical CSTs still use the existing DeclarationName leaf. The native
grammar artifact now has 20 nonterminals and 45 productions.

For `const =3; var x; begin x:=n end.`, existing shared LL recovery preserves
ConstantName as a hole and parses the authored equality, numeric value, and
subsequent syntax normally. Projection produces a zero-width recovered
`MissingConstantName` at `=`. It is not a DeclarationName, so the existing
semantic visitor registers no symbol for it. The Number remains source syntax;
`x` remains navigable and `n` remains an unresolved reference. No value or
identifier is synthesized. Compilation remains blocked.

Eligibility requires both the authored equality and numeric value. Missing
values, declaration keywords, or independent repair edits do not become
supported by this increment. Other already-supported holes may coexist. Tests
cover first/later/multiple unnamed constants, valid neighboring constants,
procedure scopes, Unicode/CRLF, exact original token identity, diagnostics,
navigation, and restoring a real name in a later revision. The independent
reference semantic facts and queries remain compared. The full suite passes
**192 tests**, including valid-source CST/semantic parity, execution and mutation
campaigns.

The deletion campaign now has **39 matching complete repairs, 30 incomplete
cases (17 with partial analysis), and 8 differing policies**. Thirteen incomplete
cases remain outside partial adoption. No LL-Parsing, Parser, semantic analyzer,
or production-editor changes were required: this is a grammar role plus a small
projection and eligibility extension.

## Missing relational operators

The PL/0 trial opts `Relation` into LL's `continuationHoleNonterminals` policy.
For `while x 4 do x:=x+1`, the parser may finish unique nullable arithmetic tails,
omit the one required Relation slot, and parse the right expression and body
normally. Each configured Relation alternative is one finite authorized token;
the bounded proof must match two real continuation tokens with no other repair.
It never chooses `<`, `=`, or another operator spelling. Default LL recovery and
strict parsing are unchanged, and active boundary policies retain priority.

Projection emits `Comparison(left, MissingRelation, right)`. MissingRelation is
zero-width and recovered, with no terminal or authored identity. The kit requires
both operands to be fully source-owned Expression derivations and the enclosing
authored `if`/`then` or `while`/`do` frame. A missing predicate/right value such as
`if x then`, an incomplete operand, or independent repair edits do not gain
partial adoption. Unknown authored names still receive semantic diagnostics.
Compilation remains blocked and no incremental reuse is claimed.

The deletion campaign now has **39 matching complete repairs, 30 incomplete
cases (18 with partial analysis), and 8 differing policies**. Twelve incomplete
cases remain outside adoption. The reference oracle remains independent;
original tokens, declarations, scopes, references, semantic tokens, diagnostics
and navigation queries are compared. Tests also cover arithmetic/parenthesized
operands, multiple conditions, nested bodies, procedure scopes, Unicode/CRLF,
unknown operands, missing frames/values, and typing the operator back in.

The grammar, semantic analyzer and production editing path are unchanged. The
shared parser owns the bounded continuation and hole capture; PL/0 owns only
its role configuration, CST projection and source-proven eligibility checks.
Validation passes **115 LL tests and 196 PL/0 tests**, including valid CST,
semantic/execution parity and mutation campaigns.

Development requires the local LL checkout with this opt-in API; no dependency
versions or ModEdit pins were changed by this increment.

## Incomplete conditions at authored clause boundaries

`if x then ...` and `while x do ...` now preserve the authored expression and
body without inferring `odd`, a relational spelling, or another operand. The
candidate grammar has already recognized an Expression prefix; it does not
establish the author's intended condition form. Projection therefore emits
`IncompleteCondition(Expression, MissingConditionTail)`, not Comparison or
OddCondition. The tail is a zero-width recovered node at the authored delimiter.
Native LL provenance separately retains the missing Relation and Expression
slots; neither is turned into a source token or semantic value.

The shared opt-in `requiredSuffixBoundaries` policy begins only at an authorized
hole role. Remaining direct production siblings must be required nonterminals;
the proof stops at their immediate parent reduction and requires the exact
configured enclosing delimiter next. That delimiter and the following real token
must match the normal continuation. It never crosses a required terminal,
nullable sibling or another reduction. Lexical errors and active boundary
policies retain priority. Default recovery and strict parsing are unchanged.

PL/0 authorizes THEN/DO boundaries and additionally requires a fully authored
left expression and matching authored `if`/`then` or `while`/`do` frame. An absent
whole expression, incomplete left arithmetic, a missing/mismatched frame, or
independent repair edits still abstain. Existing supported body holes may
coexist. Source operands and body bindings use the unchanged semantic analyzer;
unknown names retain their own diagnostics and compilation remains blocked.

The deletion campaign now has **39 matching complete repairs, 30 incomplete
cases (19 with partial analysis), and 8 differing policies**. Eleven incomplete
cases remain outside adoption. Tests cover arithmetic prefixes, nested bodies,
procedure scopes, constants, Unicode/CRLF, unknown names, multiple conditions,
body holes, rejected frames/operands, and typing either a predicate or relation
back in. Source identity, original terminal order, native diagnostics, independent
reference semantic facts and navigation, and compiler rejection remain checked.
No source scanner, semantic implementation or grammar rule was added.
Validation passes **121 LL tests and 200 PL/0 tests**, including valid-source CST,
semantic/execution parity and mutation campaigns.

Development uses the local LL checkout containing this opt-in API. ModEdit and
its public dependency pins are unchanged; production parser adoption remains a
separate gate.

The partial-analysis work uses optional provenance capture and a narrow kit
projection/eligibility check. It adds no new tree framework, binding implementation, source scanner or
Parser-package API. Production editing remains unchanged.

The native candidate is **not ready for production adoption**. Parity is now
established for the stated matching-repair cases, not for all malformed PL/0.
The differing-policy and incomplete campaign cases, native incremental reuse,
and release-mode responsiveness remain independent gates. Production editing
still uses the reference parser.

The recovery increment adds one translation helper and extends the existing
projection; it adds no new semantic index, syntax framework, token recognizer or
shared-package API. Experimental code has increased: no production code-volume
reduction is claimed until adoption can retire the duplicate reference path.

Timing printed by the campaign includes recovery, strict replay, source mapping
and canonical CST projection. Debug timings are smoke evidence, not a warm-edit
benchmark or a production performance claim.

## Explicit acceptance gate and next work

[The recovery acceptance corpus](RecoveryAcceptanceCorpus.md) now names every
exceptional deletion case and asserts its reviewed outcome: 19 partial service
contracts, 8 independently judged complete repair alternatives, and 11 explicit
limitations. The campaign checks the exact exceptional source set and reviewed
39/30/8 totals, including 19 partial analyses. Changes require a named acceptance
decision; a decline in coverage cannot silently pass a nonzero-count check.

The corpus protects original-token retention, allowed holes and repairs,
declarations, references, navigation, diagnostics and compilation gates. It does
not freeze destructive abstention edits as desirable behavior or normalize away
reference differences. Production editing and recovery policy are unchanged.
The [native incremental CST/semantic trial](GrammarIncrementalCSTTrial.md) now
checks these cases across valid, broken and restored revisions. Native reuse and
semantic parity have an explicit session path; release-mode responsiveness and
production adoption remain independent gates.

For development this trial requires the local LL-Parsing checkout containing
`LLRecoveryReplay`, EOF completion, finite continuation/prefix recovery and annotated recovery syntax
(`swift package edit LL-Parsing --path ../LL-Parsing`). A public
LL release and a corresponding minimum-version update are required before the
trial can build from published dependencies alone. No release is made here.
