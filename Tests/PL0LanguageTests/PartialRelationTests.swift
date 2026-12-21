import Foundation
import IncrementalParsing
import PL0Experiments
import PL0Language
import Testing

struct PartialRelationTests {
    @Test(arguments: [
        "var x; begin x:=0; while x 4 do x:=x+1 end.",
        "var x,y; begin if x y then x:=y; y:=1 end.",
        "var x,y; begin while (x+1)*2 (y+2)/3 do begin x:=y; y:=1 end end.",
        "const n=4; var x; procedure p; var y; begin if x n then y:=x end; begin call p end.",
        "/*😀*/\r\nvar x; begin if x /*😀*/ 4 then x:=1 end.",
        "var x; begin if x 1 then x:=2; while x 4 do x:=x+1 end."
    ])
    func retainsOperandsAndBodyWithoutInventingAnOperator(_ source: String) throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(100)))
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(!evidence.complete && evidence.parse == nil && evidence.validatedTree == nil)
        let analysis = try #require(evidence.partialAnalysis)
        let comparisons = descendants(analysis.parse.root).filter { $0.kind == "Comparison" }
        #expect(!comparisons.isEmpty)
        for comparison in comparisons {
            #expect(comparison.children.count == 3)
            let hole = comparison.children[1]
            #expect(hole.kind == "MissingRelation" && hole.origin == .recovered && hole.range.length == 0 && hole.children.isEmpty)
            #expect(comparison.children[0].origin == .source && comparison.children[2].origin == .source)
            #expect(analysis.parse.diagnostics.contains { $0.range.location == hole.range.location && Set($0.expected) == Set([.equal, .notEqual, .less, .lessEqual, .greater, .greaterEqual]) })
        }
        let tokens = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        #expect(analysis.parse.tokens == prepared.lexed.tokens && analysis.parse.losslessTokens == prepared.lexed.losslessTokens)
        #expect(analysis.parse.syntaxTree.terminals.map(\.id) == tokens.map(\.id))
        #expect(analysis.parse.syntaxTree.terminals.allSatisfy { $0.disposition == .source })
        #expect(evidence.sourceMap.tokens.compactMap(\.originalTokenIndex) == Array(tokens.indices))
        #expect(analysis.parse.recoveryActions.isEmpty && analysis.semantics.diagnostics.isEmpty)
        #expect(!analysis.parse.metrics.incrementalParsing.incremental && !analysis.semantics.reuseMetrics.incremental)
        try assertPartialSemanticServices(prepared, analysis: analysis)
    }

    @Test(arguments: ["var x; begin if x+ then x:=1 end.", "var x; begin while 4* do x:=1 end.",
                     "var x; begin while x 4 x:=1 end.", "var x; begin while x 4 do x:=1 end",
                     "var x; begin while x (4+) do x:=1 end."])
    func unsupportedFramesAndOperandsDoNotGainPartialAdoption(_ source: String) throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source))
        #expect(try PL0GrammarCSTTrial().parseRecovering(prepared).partialAnalysis == nil)
    }

    @Test func unknownOperandStillReportsItsOwnDiagnostic() throws {
        let source = "var x; begin while missing 4 do x:=x+1 end."
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source))
        let analysis = try #require(PL0GrammarCSTTrial().parseRecovering(prepared).partialAnalysis)
        #expect(analysis.semantics.diagnostics.map(\.message) == ["Unknown identifier 'missing'"])
        #expect(analysis.semantics.diagnostics.first?.range.location == (source as NSString).range(of: "missing").location)
        try assertPartialSemanticServices(prepared, analysis: analysis)
    }

    @Test func typingOperatorRestoresCompleteCondition() throws {
        let trial = PL0GrammarCSTTrial()
        for operation in ["", "<", ""] {
            let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: "var x; begin while x \(operation) 4 do x:=x+1 end."))
            let evidence = try trial.parseRecovering(prepared)
            if operation.isEmpty {
                #expect(evidence.partialAnalysis != nil && evidence.parse == nil)
            } else {
                let parse = try #require(evidence.parse)
                #expect(evidence.complete && evidence.partialAnalysis == nil && parse.diagnostics.isEmpty)
                #expect(descendants(parse.root).contains { $0.kind == "RelationOperator" && $0.origin == .source })
            }
        }
    }

    private func descendants(_ node: SyntaxNode) -> [SyntaxNode] {
        [node] + node.children.flatMap(descendants)
    }
}
