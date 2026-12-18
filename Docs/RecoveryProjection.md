# Recovery projection

PL/0 owns the repair policy and parser tree. Parser now owns the mechanics that
publish repairs as concrete terminals and recovery events. See
`Parser/Docs/LanguageRecoveryProjection.md` in the ecosystem workspace.

The delegates in `PL0ParseProducts.swift` retain existing public convenience
initializers, synthetic identity spelling, unit costs and presentation labels.
The shared projection accepts explicit identity, cost and position closures,
so other kits do not inherit PL/0 token kinds or naming conventions.

Source tokens are not rewritten: deletions remain skipped terminals, insertions
are zero-width missing terminals, and EOF is excluded. At one source boundary,
insertions follow repair order before authored tokens. Expectations and matching
diagnostic IDs are attached to each event in Parser. LL-Parsing still owns
region caching and recovery replay.

This is an ownership extraction, not a change to repair selection. In particular,
the existing token-based insertion-position approximation remains unchanged;
exact positions inside trivia require a caller-provided source map.

The shared API is a Parser 0.12.4 candidate. Publish Parser before the next PL/0
patch; local SwiftPM edits are needed until then. ModEdit is an unchanged consumer
apart from its local test overrides and handoff documentation.
