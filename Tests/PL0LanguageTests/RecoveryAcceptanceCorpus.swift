import Foundation
import IncrementalParsing
import PL0Conformance
import PL0Language

/// Reviewed expectations for the LL candidate's exceptional deletion cases.
/// These are source-based acceptance decisions, not snapshots generated from
/// the candidate or a requirement to imitate the reference's repair policy.
/// Keep experiment-specific outcomes out of the public language corpus.
enum RecoveryAcceptanceCorpus {
    enum Repair: Equatable {
        case insertEnd, deleteFirstEnd, deleteFirstNumber
    }
    enum Outcome: Equatable {
        case partial(holes: [String], at: String)
        case complete(Repair)
    }
    struct Analyzable: CustomStringConvertible {
        let id: String
        let source: String
        let outcome: Outcome
        let symbols: [String]
        let references: [String]
        let unresolved: [String]
        var description: String { id }

        init(_ id: String, _ source: String, _ outcome: Outcome,
             symbols: [String], references: [String], unresolved: [String] = []) {
            self.id = id; self.source = source; self.outcome = outcome
            self.symbols = symbols; self.references = references; self.unresolved = unresolved
        }
    }
    struct Abstention: CustomStringConvertible {
        let id: String
        let source: String
        let limitation: String
        var description: String { id }
    }

    // A partial outcome retains every token, has exactly these typed CST holes,
    // and must not certify acceptance. References list resolved authored uses in
    // source order; unresolved names have separate diagnostic expectations.
    static let partial: [Analyzable] = [
        .init("constant-name", "const  = 3; var x; begin x := n end.", .partial(holes: ["MissingConstantName"], at: "= 3"), symbols: ["x"], references: ["x"], unresolved: ["n"]),
        .init("constant-use-target", "const n = 3; var x; begin  := n end.", .partial(holes: ["MissingAssignmentTarget"], at: ":= n"), symbols: ["n", "x"], references: ["n"]),
        .init("constant-use-value", "const n = 3; var x; begin x :=  end.", .partial(holes: ["MissingExpression"], at: "end."), symbols: ["n", "x"], references: ["x"]),
        .init("loop-initial-target", "var x; begin  := 0; while x < 4 do x := x + 1 end.", .partial(holes: ["MissingAssignmentTarget"], at: ":= 0"), symbols: ["x"], references: ["x", "x", "x"]),
        .init("loop-initial-value", "var x; begin x := ; while x < 4 do x := x + 1 end.", .partial(holes: ["MissingExpression"], at: "; while"), symbols: ["x"], references: ["x", "x", "x", "x"]),
        .init("loop-left-operand", "var x; begin x := 0; while  < 4 do x := x + 1 end.", .partial(holes: ["MissingExpression"], at: "< 4"), symbols: ["x"], references: ["x", "x", "x"]),
        .init("loop-relation", "var x; begin x := 0; while x  4 do x := x + 1 end.", .partial(holes: ["MissingRelation"], at: "4 do"), symbols: ["x"], references: ["x", "x", "x", "x"]),
        .init("loop-right-operand", "var x; begin x := 0; while x <  do x := x + 1 end.", .partial(holes: ["MissingExpression"], at: "do x"), symbols: ["x"], references: ["x", "x", "x", "x"]),
        .init("loop-body-target", "var x; begin x := 0; while x < 4 do  := x + 1 end.", .partial(holes: ["MissingAssignmentTarget"], at: ":= x + 1"), symbols: ["x"], references: ["x", "x", "x"]),
        .init("loop-body-operand", "var x; begin x := 0; while x < 4 do x := x +  end.", .partial(holes: ["MissingTerm"], at: "end."), symbols: ["x"], references: ["x", "x", "x", "x"]),
        .init("procedure-body-target", "var x; procedure p; begin  := x + 1 end; begin x := 0; call p end.", .partial(holes: ["MissingAssignmentTarget"], at: ":= x + 1"), symbols: ["x", "p"], references: ["x", "x", "p"]),
        .init("procedure-body-operand", "var x; procedure p; begin x := x +  end; begin x := 0; call p end.", .partial(holes: ["MissingTerm"], at: "end; begin"), symbols: ["x", "p"], references: ["x", "x", "x", "p"]),
        .init("procedure-main-target", "var x; procedure p; begin x := x + 1 end; begin  := 0; call p end.", .partial(holes: ["MissingAssignmentTarget"], at: ":= 0"), symbols: ["x", "p"], references: ["x", "x", "p"]),
        .init("procedure-main-value", "var x; procedure p; begin x := x + 1 end; begin x := ; call p end.", .partial(holes: ["MissingExpression"], at: "; call"), symbols: ["x", "p"], references: ["x", "x", "x", "p"]),
        .init("condition-form", "var x; begin if  x then x := (x + 1) * 2 end.", .partial(holes: ["MissingConditionTail"], at: "then"), symbols: ["x"], references: ["x", "x", "x"]),
        .init("predicate-value", "var x; begin if odd  then x := (x + 1) * 2 end.", .partial(holes: ["MissingExpression"], at: "then"), symbols: ["x"], references: ["x", "x"]),
        .init("conditional-target", "var x; begin if odd x then  := (x + 1) * 2 end.", .partial(holes: ["MissingAssignmentTarget"], at: ":= ("), symbols: ["x"], references: ["x", "x"]),
        .init("parenthesized-operand", "var x; begin if odd x then x := (x + ) * 2 end.", .partial(holes: ["MissingTerm"], at: ") *"), symbols: ["x"], references: ["x", "x", "x"]),
        .init("multiplication-operand", "var x; begin if odd x then x := (x + 1) *  end.", .partial(holes: ["MissingFactor"], at: "end."), symbols: ["x"], references: ["x", "x", "x"]),
    ]

    // Accepted repair alternatives are judged directly: retain every authored
    // token except the one explicitly discarded, never guess a value/operator.
    static let differing: [Analyzable] = [
        .init("constant-block-opening", "const n = 3; var x;  x := n end.", .complete(.deleteFirstEnd), symbols: ["n", "x"], references: ["x", "n"]),
        .init("constant-block-closing", "const n = 3; var x; begin x := n .", .complete(.insertEnd), symbols: ["n", "x"], references: ["x", "n"]),
        .init("loop-block-closing", "var x; begin x := 0; while x < 4 do x := x + 1 .", .complete(.insertEnd), symbols: ["x"], references: ["x", "x", "x", "x"]),
        .init("procedure-block-opening", "var x; procedure p;  x := x + 1 end; begin x := 0; call p end.", .complete(.deleteFirstEnd), symbols: ["x", "p"], references: ["x", "x", "x", "p"]),
        .init("procedure-main-closing", "var x; procedure p; begin x := x + 1 end; begin x := 0; call p .", .complete(.insertEnd), symbols: ["x", "p"], references: ["x", "x", "x", "p"]),
        .init("conditional-block-opening", "var x;  if odd x then x := (x + 1) * 2 end.", .complete(.deleteFirstEnd), symbols: ["x"], references: ["x", "x", "x"]),
        .init("ambiguous-arithmetic-operator", "var x; begin if odd x then x := (x  1) * 2 end.", .complete(.deleteFirstNumber), symbols: ["x"], references: ["x", "x", "x"]),
        .init("conditional-block-closing", "var x; begin if odd x then x := (x + 1) * 2 .", .complete(.insertEnd), symbols: ["x"], references: ["x", "x", "x"]),
    ]

    // These record unavailable services, not approval of destructive recovery.
    // Improvements require a reviewed expectation change; do not freeze their
    // current edit histories or diagnostic wording as desired behavior.
    static let abstentions: [Abstention] = [
        .init(id: "empty-input", source: "", limitation: "No complete start derivation after deleting the sole period."),
        .init(id: "constant-introducer", source: " n = 3; var x; begin x := n end.", limitation: "Missing declaration introducer; subsequent declarations are not retained as analysis input."),
        .init(id: "constant-variable-introducer", source: "const n = 3;  x; begin x := n end.", limitation: "Missing var; declaration versus statement intent is not established."),
        .init(id: "loop-variable-introducer", source: " x; begin x := 0; while x < 4 do x := x + 1 end.", limitation: "Missing var; recovery loses later statement structure."),
        .init(id: "loop-introducer", source: "var x; begin x := 0;  x < 4 do x := x + 1 end.", limitation: "Missing while; do alone does not establish an enclosing loop."),
        .init(id: "procedure-variable-introducer", source: " x; procedure p; begin x := x + 1 end; begin x := 0; call p end.", limitation: "Missing var; later procedure and main-body services are unavailable."),
        .init(id: "procedure-introducer", source: "var x;  p; begin x := x + 1 end; begin x := 0; call p end.", limitation: "Missing procedure; no declaration or scope may be inferred for p."),
        .init(id: "procedure-body-closing", source: "var x; procedure p; begin x := x + 1 ; begin x := 0; call p end.", limitation: "Uncertain nesting consumes the later block; no complete analysis input."),
        .init(id: "call-introducer", source: "var x; procedure p; begin x := x + 1 end; begin x := 0;  p end.", limitation: "Missing call; a procedure invocation must not be guessed from p."),
        .init(id: "conditional-variable-introducer", source: " x; begin if odd x then x := (x + 1) * 2 end.", limitation: "Missing var; later conditional services are unavailable."),
        .init(id: "conditional-introducer", source: "var x; begin  odd x then x := (x + 1) * 2 end.", limitation: "Missing if; then alone does not establish a conditional frame."),
    ]

    static var exceptionalSources: Set<String> {
        Set((partial + differing).map(\.source) + abstentions.map(\.source))
    }

    // Shared source-owned deletion provenance for native and provider trials.
    static func deletionProducing(_ source: String) -> (seed: String, range: IncrementalParsing.SourceRange)? {
        for seed in PL0ConformanceCorpus.mutationSeeds {
            for token in PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: seed)).lexed.tokens where token.kind != .endOfFile {
                if (seed as NSString).replacingCharacters(in: NSRange(location: token.range.location, length: token.range.length), with: "") == source {
                    return (seed, token.range)
                }
            }
        }
        return nil
    }
}
