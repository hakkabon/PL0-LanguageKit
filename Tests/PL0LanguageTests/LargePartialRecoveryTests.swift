import Foundation
import IncrementalParsing
import PL0Execution
import PL0Language
import Testing
import PL0Experiments

/// This runs on the normal Swift Testing worker stack. Increasing the stack or
/// reducing the fixture would hide the release benchmark's original failure.
struct LargePartialRecoveryTests {
    @Test func missingOperandAfter750StatementsRetainsSourceAndBindings() throws {
        let statements: [String] = (0..<750).map { index in
            if index == 0 { return "x:=0" }
            if index == 749 { return "x:=x+n+" }
            return "x:=x+n+\(index % 10)"
        }
        let source = "const n=3; var x; begin " + statements.joined(separator: "; ") + " end."
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source))
        var session = PL0GrammarCSTSession()
        let result = try session.analyze(prepared)
        // Do not ask Swift Testing to reflect the wrapper's deep native tree.
        // A failed contract needs a compact message, not recursive tree printing.
        let complete = result.evidence.complete
        let hasCompleteParse = result.evidence.parse != nil
        #expect(!complete && !hasCompleteParse)
        guard let analysis = result.analysis else {
            Issue.record("Expected partial analysis for the 750-statement fixture")
            return
        }
        var pending = [analysis.parse.root]
        var holes: [SyntaxNode] = []
        while let node = pending.popLast() {
            if node.kind.hasPrefix("Missing") { holes.append(node) }
            pending.append(contentsOf: node.children.reversed())
        }
        #expect(holes.map(\.kind) == ["MissingTerm"])
        #expect(holes.first?.range == .init(location: (source as NSString).range(of: "end.").location, length: 0))
        let tokens = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        #expect(analysis.parse.syntaxTree.terminals.map(\.id) == tokens.map(\.id))
        #expect(analysis.parse.syntaxTree.terminals.allSatisfy { $0.disposition == .source })
        let mappedOrdinals = result.evidence.sourceMap.tokens.compactMap(\.originalTokenIndex)
        #expect(mappedOrdinals == Array(tokens.indices))
        #expect(analysis.parse.recoveryActions.isEmpty && !analysis.parse.diagnostics.isEmpty)
        #expect(analysis.semantics.symbols.map(\.name) == ["n", "x"])
        #expect(analysis.semantics.references.count == 1 + 749 * 3)
        #expect(analysis.semantics.diagnostics.isEmpty)
        for reference in analysis.semantics.references {
            #expect(analysis.semantics.declaration(referencedAt: reference.range.location) != nil)
        }
        let fresh = PL0SemanticAnalyzer().analyze(prepared, parse: analysis.parse)
        #expect(analysis.semantics.references == fresh.references && analysis.semantics.scopes == fresh.scopes)
        do {
            _ = try PL0Compiler().compile(analysis)
            Issue.record("Large partial syntax must remain compiler-blocked")
        } catch PL0CompilationError.syntax { }
    }

    @Test func deepAuthoredOperandsKeepTheirExistingEligibilityRules() throws {
        // The separate authored-subtree check used to recurse too. Exercise it
        // with a long expression and ensure an embedded value hole still fails
        // the missing-relation proof instead of broadening partial adoption.
        let expression = Array(repeating: "x", count: 256).joined(separator: "+")
        let trial = PL0GrammarCSTTrial()
        for incomplete in [false, true] {
            // Close the arithmetic frame before the relation slot, so the
            // existing bounded continuation proof stays independent of depth.
            let condition = incomplete ? "(" + expression + "+) 4" : "(" + expression + ") 4"
            let source = "var x; begin if " + condition + " then x:=1 end."
            let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source))
            let evidence = try trial.parseRecovering(prepared)
            let complete = evidence.complete
            let hasPartialAnalysis = evidence.partialAnalysis != nil
            #expect(!complete)
            if incomplete {
                #expect(!hasPartialAnalysis)
            } else {
                guard let analysis = evidence.partialAnalysis else {
                    Issue.record("Expected missing-relation analysis for an authored deep operand")
                    return
                }
                #expect(analysis.semantics.references.count == 257)
                #expect(analysis.semantics.diagnostics.isEmpty)
                #expect(analysis.parse.syntaxTree.terminals.allSatisfy { $0.disposition == .source })
                #expect(analysis.parse.recoveryActions.isEmpty)
            }
        }
    }

}
