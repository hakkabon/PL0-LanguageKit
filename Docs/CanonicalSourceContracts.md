# Canonical source contracts

PL/0 prepared input stores `IncrementalParsing.SourceSnapshot` and the exact
optional `SourceChange`. Session cache identity compares the whole snapshot:
text and `SourceRevision`, not just a revision number or a legacy edit hint.
Parse results, semantic models and the private semantic cache store typed
revisions. Public `version` getters preserve their UInt64 compatibility API.

`PL0PreparedFrontend.sourceSnapshot` is authoritative. Its existing `snapshot`
property is a computed legacy view. Batch transitions remain in `change` even
though the compatibility view cannot represent a batch as one edit. Lexer sees
the exact modern transition; its own safety policy decides incremental reuse.
A repeated snapshot returns its cached result and retains the transition that
produced that result, without claiming another parse or scan occurred.

The canonical frontend/lexer path serves parsing, analysis, formatting, rename
verification and compilation. Older entry points remain adapters. Formatting
and execution also accept canonical snapshots directly. Preparation remains a
lexical operation and cannot replace the cached identity of a different parse.

Legacy hints lack replacement text. The session derives a proposed replacement
from the complete target text, validates its base and UTF-16 bounds, and applies
it through the platform's `SourceEditBatch`. Only an exact resulting snapshot
is accepted as a transition. Stale, inconsistent, out-of-document or
surrogate-splitting hints use a full scan. No change is fabricated when the base
snapshot is unavailable. Explicit validated revision jumps remain supported.

Grammar artifact revisions and serialized experiment versions retain their
existing contracts. Legacy experiment serialization APIs may request a
compatibility view; that view is never the editing cache's source of truth.

Tests cover batch edits across all three engines, Unicode/CRLF, same-revision
text changes, stale/malformed legacy hints, revision jumps, repeated analysis,
preparation isolation and canonical compilation. Existing recovery, binding,
rename, conformance and bytecode campaigns remain behavioral contracts.

## Release handoff

Only the next PL0-LanguageKit patch is needed (candidate 0.18.4). No shared package
API changes are required. ModEdit uses a temporary PL/0 edit for validation and
retains its public pins. Nothing is committed or published by this increment.
