# PL/0 semantic queries

`PL0SemanticModel` builds one immutable `ToolingSemanticIndex` in its initializer.
Completion, definition, hover, references and rename reuse that value. Generic
scope traversal, shadowing and reference-range membership belong to
Language-Tooling; there is no mutable lazy cache or cross-revision cache to clear.

The native symbol table retains PL/0 compiler facts: lexical levels, slots and
constant values. Its ID lookup maps shared query results back to typed symbols.
`declaration(referencedAt:)` deliberately excludes declaration sites and delegates
to `reference(at:)`. Inclusive reference-end boundaries remain compatible.
The provider's `symbol(at:)` continues to recognize references and declarations.

Declaration extraction, binding decisions and invalidation metrics are unchanged.
Tests cover nested shadowing across all three editing engines, typed compiler
facts, query boundaries and immutable snapshots across subsequent analyses.
Existing recovery, rename/capture and compilation suites remain the contracts.

## Release handoff

The shared API requires the Language-Tooling 0.10.8 candidate before the next PL/0
patch. ModEdit uses local candidate edits for integration testing and retains its
public pins. No publication is performed in this increment.
