# Syntax-directed PL/0 compilation

Compilation consumes the normalized parser CST and the semantic model already
produced by editing. It no longer recognizes PL/0 statements, declarations or
expressions from token order. No new compiler framework, AST hierarchy or parser
engine is introduced.

## Reading path and ownership

- `PL0Compiler.swift`: public entry points, coherent revision/grammar checks,
  syntax/semantic diagnostic gates and compilation artifacts.
- `PL0BytecodeLowerer.swift`: a small visitor that emits bytecode from syntax
  structure and existing bindings.
- `PL0CompilerSyntaxAdapter.swift`: projection into Compiler's public syntax
  boundary and its source-coordinate conversion.
- `PL0VirtualMachine.swift`: runtime values, instructions and the bounded VM.

All remain in the optional `PL0Execution` product. Editing-only clients and the
stdio server retain their existing dependency boundary.

## Structural facts

The parser adds `UnaryOperator`, `BinaryOperator` and `RelationOperator` nodes
with authored source ranges. Existing expression/term/parenthesis nesting
encodes precedence; sibling order encodes left associativity. The lowerer maps
those operator terminals to opcodes rather than recovering expression grammar
from their spelling. Authored numeric terminals supply literal values.

Declaration/reference roles from the previous increment remain authoritative.
Variables use semantic slots; reads, writes and calls use bound symbol IDs;
constants use semantic values. The compiler neither allocates names afresh nor
performs a second spelling-based scope lookup. Lookup dictionaries are built
once per compilation rather than repeatedly scanning symbol/reference arrays.

Block nesting supplies the current lexical level, checked against declaration
facts. Calls/loads/stores use its distance from the bound symbol's lexical level.
Procedure addresses are registered before lowering bodies, preserving recursion;
initial jumps skip nested procedure code until the enclosing body executes.
Branch targets are patched after their bodies are emitted. The VM and its
instruction/overflow/stack bounds are unchanged.

## Contracts and limits

`compile(analysis)` consumes the supplied analysis without re-lexing, reparsing
or rebuilding its semantic model. Snapshot, parse and semantic revisions must
match; all grammar identities must match the compiler's language kit. Existing
syntax and semantic errors still block compilation. Unsupported or inconsistent
executable node shapes fail explicitly, with no token-parsing fallback.

Generated SLR and Earley editing already publish the canonical parser-owned CST
alongside their native artifacts, so the same visitor serves all editing engines.
This is not a claim that their native forest/tree is a separate compiler input.

Operator/literal/name instructions use their syntax source ranges. Block and
control-flow instructions use the owning construct's span or end boundary;
these can differ from the former cursor's next-punctuation location. Added CST
operator children can change inspection/serialization shapes and fingerprints.
Grammar source and artifact identity are unchanged.

Compilation still emits a complete program per request. Parser and semantic
binding reuse are retained upstream; this does not claim incremental bytecode
or IR-node reuse. It does remove the compiler's parallel grammar interpretation.

## Regression coverage and publication

Existing VM tests cover globals, nested static links, recursion, loops, odd
conditions, arithmetic errors and instruction limits. New tests cover precedence,
left associativity and control flow through all three editing engines, exact
operator source ranges, stale semantic revisions and an unsupported syntax node
with unchanged valid tokens (which must not be reparsed into a program).

The full candidate passes 111 kit tests and the 419-test editor suite. Focused
checks are also run after organizing the implementation by concern. This is
automated evidence, not a manual UI test.

This is a local candidate for **0.17.2**. After publication, update ModEdit's
minimum, ecosystem snapshot and public lockfile, remove its temporary PL/0 edit,
and verify normal packaging and workbench checks. No public tag or remote is
changed by this increment.

After the final file-only organization, 25 compiler/runtime checks and all 30
PL/0-focused editor tests pass again. Compiler and lowerer contain no token
cursor, grammar expectation routine or spelling-based binding lookup.
