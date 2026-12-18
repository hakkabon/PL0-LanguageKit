# Native Earley forest

`EarleyParseArtifact.forest` now holds Parser's `ParseForestSnapshot` directly.
PL/0 no longer defines `EarleyParseForest`, `EarleyForestNode` or
`EarleyPackedAlternative`, or converts native edges into synthetic child groups.

The snapshot retains every native root, node kind, production identity, pivot,
edge and ambiguity marker. Its extents are half-open token indices, not source
positions. For source presentation, use Parser's `ParseRecoverySourceMap` and
`ParseSyntaxInspection` with the original significant-token ranges. EOF is not
an authored forest terminal. Empty productions may have zero-width extents.
No token extents are silently clamped during projection because that projection
has been removed.

## Consumer migration

- `nodes` is the native node array; use IDs to associate nodes with `roots` and
  `edges`. The artifact no longer selects a single `Program` root for consumers.
- Native token classification is `.token`; PL/0 token kinds remain in the input
  token stream rather than being copied into a second forest model.
- The `packedAlternatives` experiment measurement and ModEdit summary now count
  nodes whose native kind is `.packed`. Previously they counted projected
  nonempty child groups across all node kinds. Historical values are therefore
  not directly comparable. The measurement name and unit remain unchanged.
- Trace rows remain the existing visualization derived from the native graph;
  they are not a chronological log of engine execution.

This change leaves the reference editing CST, repair selection, semantics and
compiler untouched. Existing incremental/fresh forest comparisons now compare
complete native snapshots instead of lossy projections.

This removes public PL/0 forest types and changes the public artifact property
type. Consumers must migrate together; a pre-1.0 minor release is appropriate.
Parser needs no new API or release. Until the PL/0 release is published, ModEdit
uses a temporary SwiftPM edit of PL0-LanguageKit; its public pins remain unchanged.
