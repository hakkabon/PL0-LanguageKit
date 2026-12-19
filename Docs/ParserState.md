# Parser session state

`PL0ParserState` is an internal owner of the canonical reference-region cache
and an enum containing only the selected supplementary runtime. Reference-only
sessions never construct an LR table or an Earley session. A fresh frontend call
uses a temporary state; an actor session retains the same state across edits.

Every mode executes the reference CST/recovery path once before its optional
native artifact. LR and Earley selection no longer discards the canonical cache.
Its recovered regions replay diagnostics, expectations and repairs using the
existing LL-Parsing contracts. Engine recognition, tree/forest, trace and native
reuse evidence remain independent of canonical CST reuse measurements.

State is tied to the selected engine and immutable language kit. The frontend
checks engine/artifact identity and prepared-input fingerprint before use.
Grammar changes use a new frontend/state rather than borrowing old cache entries.
Reset clears the canonical cache and resets the selected native runtime without
regenerating its table. Full lexical restarts retain the existing reset policy.

Declaration extraction, semantics, compilation, formatting and recovery rules
are unchanged. Native inspection parsing remains supplementary; canonical CST
reuse does not claim native LR/Earley work was reused.

Regression coverage checks engine ownership, repaired CST equality against fresh
parses, canonical reuse across all modes, repair replay and reset. Existing
mutation, native-engine, semantic, compiler and editor tests remain contracts.

The next PL/0 patch is the only required release. Shared packages need no change.
Until publication, ModEdit uses a temporary PL0-LanguageKit edit with unchanged
public pins. No commit, tag or push is performed by this increment.
