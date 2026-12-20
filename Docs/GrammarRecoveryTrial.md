# Grammar-driven LL recovery trial

This experiment extends the valid-input [CST trial](GrammarCSTTrial.md). It does
not replace the production editing parser. Run:

```sh
swift test --skip-update --filter GrammarRecoveryTrialTests
```

Use `PL0GrammarCSTTrial.parseRecovering(prepared)` with the same prepared lexical
snapshot as the reference frontend. The candidate invokes only LL-Parsing's
recovery policy. It returns native diagnostics/repairs, a Parser-owned source map,
and a strictly validated native tree when the complete repaired stream parses.
It never consults the reference parser or silently falls back to it.

## Why strict replay is necessary

LL panic recovery can abandon a nonterminal and append `.empty`. The same tree
case represents an inserted terminal or a legitimate epsilon production. The
recovery tree alone therefore cannot establish a complete derivation or tell a
semantic consumer which empty nodes are declarations. The experiment deliberately
does not force that partial tree through PL/0's legacy CST-role projection.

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
This trial does not publish recovered semantic bindings or executable bytecode.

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

The native candidate is **not ready for production adoption**. The original
seven comparison fixtures now have concrete complete repairs, but recovered
semantic/CST parity, broader recovery quality and native incremental reuse remain
independent gates. The production reference parser remains unchanged.

Tests retain valid-input CST/binding/compiler parity from the earlier trial and
exercise insertion/deletion source ownership and failure to certify an abandoned
expression. Timing printed by the campaign includes recovery, replay, source-map
construction and strict validation; these debug measurements are smoke evidence,
not a warm-edit benchmark or a production performance claim. No incremental reuse
is claimed by this API.

## Next focused gate

Establish recovered CST/semantic parity using the validated native derivation
and shared source map, without assigning authored identity to inserted tokens.
Keep broader quality campaigns, native incremental reuse and release-mode
responsiveness as independent gates before considering production adoption.
Do not implement PL/0 token-scanning rescue logic.

For development this trial requires the local LL-Parsing checkout containing
`LLRecoveryReplay` and the EOF completion policy
(`swift package edit LL-Parsing --path ../LL-Parsing`). A public
LL release and a corresponding minimum-version update are required before the
trial can build from published dependencies alone. No release is made here.
