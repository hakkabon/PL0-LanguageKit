> Follow-up: the [production switchover](GrammarLLProduction.md) supersedes the internal-only status below. The former selection now aliases the ordinary provider; this document records the preceding adoption trial.

# Provider-facing grammar LL adoption trial

The grammar-driven LL candidate can now drive the **existing PL/0 provider**
through a package-only selection. Public `PL0Provider`, its capabilities and its
three production engine choices are unchanged. ModEdit needs no changes or local
dependency overrides for this increment.

Inside this package, `makeGrammarLLProviderSession()` in PL0Experiments returns
an ordinary `PL0ProviderSession`. The package-only backend seam lives in
PL0Language, so dependency direction stays PL0Experiments → PL0Language. The
production provider does not import experiments, and no reference CST, parser
cache, or semantic result contributes to candidate analysis.

## Result and service contract

| Current outcome | Diagnostics / highlighting | Semantic commands | Repair suggestions / compilation |
|---|---|---|---|
| Complete derivation | Current syntax and semantic diagnostics; shared token projection | Existing commands use the current semantic index | Validated recovery events only; errors still block compilation |
| Supported partial derivation | Current diagnostics; authored syntax and lexical trivia | Existing commands use retained, source-proven facts | No invented values/names/operators; syntax errors block compilation |
| Diagnostics only | Current native or lexical diagnostics and lexical highlighting | Unavailable (`documentNotAnalyzed`); no preceding revision's bindings | No unvalidated panic edits exposed as fixes; no compiler input |

“Complete” describes a derivation, not an error-free program. A repaired complete
result remains erroneous. The existing compiler gate and recovery acceptance
corpus continue to enforce that distinction.

Lexical failures reset native/semantic state and return lexical diagnostics
instead of throwing away useful feedback. Unsupported recovery uses native LL
diagnostics even though the canonical projection abstains. Unexpected errors
(such as an unsupported newly accepted grammar shape) still throw, with provider
state cleared; they are not disguised as successful analysis.

Opening and pasting a document use the authoritative SourceSnapshot. Proven
SourceChange transitions use the existing incremental tokenizer and native LL
session. Unrelated snapshots reset syntax/semantic caches. Supported partials
retain their existing fresh semantic fallback; recovered parses still do not
seed the next native memo. Reset clears document commands and caches. A provider
generation ticket prevents an older suspended analysis from installing results
after a later analysis or reset.

Operation evidence remains separate: lexical failures publish only lexing work;
diagnostics-only syntax outcomes also publish parser work but no semantic pass.
Parser token evidence uses Parser's shared projection and never claims canonical
CST node reuse. LSP semantic-token encoding uses the same token projection as
provider analysis, with lexical-only output in diagnostics-only mode.

Formatting uses strict candidate recognition and the existing formatter writer.
The formatter's package-only validated-result entry point avoids a hidden reference
parse. A stateless validation leaves the document's incremental session intact.

## Maintenance boundary

This increment adds one package-only backend/outcome seam and one candidate actor.
There is no second implementation of definition, hover, references, completion,
rename, semantic-token encoding, formatting rules, lexing, recovery, or binding.
The lexical classification table is shared with semantic analysis so lexical-only
feedback does not require another keyword/operator table. No shared-package API
or release version changes are needed.

The experiment still adds code before adoption removes code. Its purpose is to
prove the actual provider contract; it does not yet reduce production size or
remove the reference recognizer. Candidate-specific outcomes remain package-only
rather than expanding the cross-language public interface prematurely.

## Validation and remaining decision

Validation: all **220 PL/0 release tests pass**, including the provider adoption
suite, existing provider/LSP tests, CST/semantic/compiler parity and mutation
campaigns. No recovery policy or production engine default was changed.

Run:

```sh
swift test -c release --filter '(GrammarProviderTrialTests|PL0LanguageProviderTests|PL0ProviderTokenProjectionTests)'
swift test -c release
```

The provider campaign checks valid opening and command parity, all 27 named
analyzable exceptional cases, all 11 explicit abstentions, break/repair/fresh
comparisons for all 38 exceptional sources, lexical errors, pasted/replaced
content, same-revision different text, reset, positive native/semantic reuse,
grammar changes that the reference recognizer does not honor, unexpected projection
failures, and older suspended results across a newer analysis or reset. A provider
semicolon repair is applied using its published UTF-16 range and the existing
replacement helper, then reanalyzed with navigation restored. Existing
CST/semantic/execution campaigns retain the independent reference oracle and
compiler-rejection checks.

This is an internal integration trial, not a production switch or an end-to-end
ModEdit latency measurement. Missing-keyword and uncertain-nesting abstentions
remain explicit limitations. This trial does not expand the host replacement
helper's limited literal vocabulary; UI adoption still needs source-aware quick-fix
checks for additional literal repairs such as inserted `end`.

After reviewing these service trade-offs, promotion
can move the candidate runtime into PL0Language, select it for canonical editing,
and retire the reference implementation to test/experiment infrastructure. That
separate change should demonstrate the net maintenance reduction.
