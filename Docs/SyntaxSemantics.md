# Parser-owned PL/0 semantic structure

The editing parser is the sole source of declaration, scope and reference
structure. `PL0SemanticAnalyzer` and its incremental counterpart consume the
normalized `ParseResult.root` and the shared Parser CST terminal dispositions.
They no longer recognize statements, expressions or declarations from token
order. No second AST hierarchy or generic semantic framework is introduced.

## Parser roles

The existing reference/recovery parser now emits these small structural facts:

| Syntax role | Semantic interpretation |
| --- | --- |
| `Block` | Enter/leave a lexical scope using the parser's nesting. |
| `ConstDefinition` with `DeclarationName` and `Number` children | Declare a constant and obtain its authored value. |
| `VarDeclaration` with `DeclarationName` children | Declare variables in source order and assign slots. |
| `ProcedureDeclaration` with name and `Block` children | Declare the procedure in the enclosing scope, then visit its body. |
| `AssignmentTarget` | Resolve a variable write. |
| `ProcedureReference` | Resolve a procedure call. |
| `Identifier` / `Number` expression leaves | Resolve a value read / validate a literal. |

The SLR and Earley editing paths already publish this normalized parser-owned
recovery CST, alongside their engine-owned trees/forests and traces. The visitor
uses that existing common contract; it neither reparses their input nor invents
a token-scanning fallback. Grammar recognition and recovery remain parser work.

A range-to-token lookup retains only authored terminals marked `.source` by the
CST. Missing repairs and skipped source cannot become declarations or bindings.
Keyword/operator/number coloring still uses lexical classifications; coloring a
skipped number does not validate it as an expression literal.

CST spans end at consumed tokens. A precomputed coordinate-only lookup extends
scope coverage through following trivia to the next token/EOF, preserving caret
completion in an unfinished statement. That lookup does not recognize syntax or
reconstruct nesting, and avoids changing parser cache span dependencies.

## Rules and reuse that remain local

PL/0 still owns lexical levels, variable slots, sequential sibling visibility,
recursion, case-insensitive lookup, duplicate checks and value/call/write rules.
Procedure declarations are visited before their bodies, and later sibling
procedures are not made visible early. Scope keys continue to use procedure
name token IDs; symbol IDs continue to come from the retained lexer identities.

The visitor rebuilds the output scopes and walks the syntax each analysis; this
is not a claim of semantic subtree reuse. The existing declaration-signature
and binding-dependency caches remain intact.
An edit must still preserve the applicable declaration chain, kind, slot, level
and constant value before a binding is reused. The shared tooling semantic index
and provider API are unchanged. Source/parse revision and grammar checks remain.

This increment does not rewrite bytecode lowering. The optional compiler still
has its existing token-directed lowerer, consuming the same semantic facts.
Replacing that remaining syntax interpretation is a separate next step.

## Observable changes and tests

Declaration containers and assignment/call nodes have additional role children.
Consumers must query node kinds structurally; outline substring counts can
mistake `AssignmentTarget` for `Assignment`. Grammar text and artifact identity
are unchanged, but serialized tree shapes/fingerprints can change.

Regression coverage checks a tree with declaration ownership removed while
keeping its tokens (semantics must not recreate the declaration), missing names,
skipped overflowing numbers followed by valid statements, nested shadowing for
all three editing engines, and caret visibility in trailing trivia. Existing
incremental/fresh equivalence, dependency invalidation, diagnostics, compiler,
VM, rename and LSP tests continue to exercise the retained rules and caches.

This is a local candidate for 0.17.1. Publish the kit before updating consumer
pins; ModEdit currently tests the candidate through a temporary PL/0 edit.
No public tag or remote is changed by this increment.

Validation: all 107 package tests pass, including incremental/fresh semantic
comparisons and the parser mutation campaigns. The editor's full 419-test suite
passes; after the final scope-boundary adjustment, all 30 PL/0-focused editor
checks pass again. The initial outline-substring assertion was replaced with
an exact structural node-kind count. No manual UI validation is claimed.
