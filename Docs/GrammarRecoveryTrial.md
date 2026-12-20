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

| Broken source | Native LL cost | Reference cost | Strict candidate replay |
| --- | ---: | ---: | --- |
| `var x x := 1.` | 4 | 1 | Incomplete |
| `begin call p.` | 1 | 3 | Incomplete |
| `var x; x := (1 + 2.` | 1 | 1 | Complete |
| `var x; x := 1` | 0 | 1 | Incomplete |
| `var x; x := 1. .` | 1 | 1 | Complete |
| `const a = 1 var x; x := a.` | 2 | 1 | Complete, higher cost |
| Unicode/CRLF prefix, missing `)` before `end` | 1 | 1 | Complete |

The native candidate is **not ready for production adoption**. Missing declaration
separators, missing `end`, and missing final punctuation are explicit blockers.
A complete repaired program also need not preserve the author's intent: the
higher-cost declaration repair needs review before it can count as quality parity.

Tests retain valid-input CST/binding/compiler parity from the earlier trial and
exercise insertion/deletion source ownership and failure to certify an abandoned
expression. Timing printed by the campaign includes recovery, replay, source-map
construction and strict validation; these debug measurements are smoke evidence,
not a warm-edit benchmark or a production performance claim. No incremental reuse
is claimed by this API.

## Next focused gate

Improve LL recovery's grammar-owned continuation behavior on these fixtures, with
shared engine tests, before adopting a recovered CST projection. Do not implement
PL/0 token-scanning rescue logic. Recovered semantic/CST parity, native incremental
reuse and release-mode responsiveness still need independent evidence. Keep the
reference production path until those gates pass.

For development this trial requires the local LL-Parsing checkout containing
`LLRecoveryReplay` (`swift package edit LL-Parsing --path ../LL-Parsing`). A public
LL release and a corresponding minimum-version update are required before the
trial can build from published dependencies alone. No release is made here.
