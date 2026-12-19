# One native execution per LR artifact

`LRPL0Parser.parseDetailed` and `IncrementalLRPL0Parser.parse` now use the same
native checkpoint runtime. There is no second fresh LR parse to populate a tree,
trace or recognition result. The standalone generated parser remains useful as
an independent test/experiment oracle.

LR-Parsing owns token extents, typed frame kinds, replay and source projection.
PL/0 supplies terminal display kinds and the current original-token source map.
Cold and warm trees therefore use the same reduction structure and current
UTF-16 positions, including empty productions and changes in trivia/lexeme width.
No source spans are inferred from trace text or searched token spelling.

`LRParseArtifact.outcome` exposes the exact native status. Budget exhaustion is
`.looping`, with a limit trace row, rather than an invented syntax repair. The
adapter uses LR-Parsing's size-aware bounded budget by default; callers of the
incremental adapter can supply an explicit step limit for controlled experiments.
Invalid source-map input resets resident state and produces an explicit bridge
failure instead of fabricating coordinates.

The editing CST, diagnostics, recovery, semantics and compiler still consume the
reference parser path. They are not changed by this adoption. Native LR recovery
is disabled in this adapter.

## Measurement changes

`configurationCount` now counts native frames, including replayed prefix history;
`maximumFrontierSize` counts native state-stack entries. The old configuration
metric counted events from a different full parser, including inspection events.
Historical configuration counts are not directly comparable. Reused/rebuilt work
comes from the native evidence, not the logical full-history frame count. The
reuse marker reports the actual resumed checkpoint's state.

Regression tests compare acceptance with the independent generated parser,
artifacts with native results, long inputs beyond 1,000 steps, explicit cutoff,
UTF-16 source changes, invalid suffixes, insertions/deletions and reset. Existing
reference recovery, mutation, semantics and compilation tests remain contracts.

## Release handoff

Publish LR-Parsing 0.8.3, then the next PL/0 patch (candidate 0.18.2). Parser 0.12.4
is already public and needs no change. Until publication, ModEdit uses temporary
LR-Parsing and PL0-LanguageKit edits; its public pins remain unchanged. ModEdit is
not committed or pushed as part of this increment.
