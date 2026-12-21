import Foundation
import IncrementalParsing
import PL0Experiments
import PL0Language
import Testing

struct IncompleteConditionTests {
    @Test(arguments: [
        "var x; begin if x then x:=(x+1)*2 end.",
        "var x; begin while x do x:=x+1 end.",
        "var x,y; begin if (x+1)*y then begin x:=y; y:=1 end; x:=2 end.",
        "const n=3; var x; procedure p; var y; begin while x+n do y:=x end; begin call p end.",
        "/*😀*/\r\nvar x; begin if x /*😀*/ then x:=1 end.",
        "var x; begin if x then x:=1; while x do x:=2 end.",
        "var x; begin if x then x:=; x:=1 end."
    ])
    func retainsAuthoredExpressionAndStatementBody(_ source: String) throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(110)))
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(!evidence.complete && evidence.parse == nil && evidence.validatedTree == nil)
        let analysis = try #require(evidence.partialAnalysis)
        let conditions = descendants(analysis.parse.root).filter { $0.kind == "IncompleteCondition" }
        #expect(!conditions.isEmpty)
        let tokens = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        for condition in conditions {
            #expect(condition.children.count == 2)
            #expect(condition.children[0].kind == "Expression" && condition.children[0].origin == .source)
            let tail = condition.children[1]
            #expect(tail.kind == "MissingConditionTail" && tail.origin == .recovered && tail.range.length == 0 && tail.children.isEmpty)
            let delimiter = try #require(tokens.first { $0.range.location == tail.range.location })
            #expect(delimiter.kind == .then || delimiter.kind == .doKeyword)
            #expect(analysis.parse.diagnostics.contains { $0.range == delimiter.range && Set($0.expected) == Set([.equal, .notEqual, .less, .lessEqual, .greater, .greaterEqual]) })
            // No synthetic predicate, comparison or value is presented as source.
            #expect(!descendants(condition).contains { ["RelationOperator", "MissingRelation", "MissingExpression", "OddCondition"].contains($0.kind) })
        }
        #expect(analysis.parse.tokens == prepared.lexed.tokens && analysis.parse.losslessTokens == prepared.lexed.losslessTokens)
        #expect(analysis.parse.syntaxTree.terminals.map(\.id) == tokens.map(\.id))
        #expect(analysis.parse.syntaxTree.terminals.allSatisfy { $0.disposition == .source })
        #expect(evidence.sourceMap.tokens.compactMap(\.originalTokenIndex) == Array(tokens.indices))
        #expect(analysis.parse.recoveryActions.isEmpty && analysis.semantics.diagnostics.isEmpty)
        #expect(!analysis.parse.metrics.incrementalParsing.incremental && !analysis.semantics.reuseMetrics.incremental)
        try assertPartialSemanticServices(prepared, analysis: analysis)
    }

    @Test func unknownExpressionNamesKeepTheirOwnDiagnostics() throws {
        let source = "var x; begin if missing then x:=1 end."
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source))
        let analysis = try #require(PL0GrammarCSTTrial().parseRecovering(prepared).partialAnalysis)
        #expect(analysis.semantics.diagnostics.map(\.message) == ["Unknown identifier 'missing'"])
        #expect(analysis.semantics.diagnostics.first?.range.location == (source as NSString).range(of: "missing").location)
        try assertPartialSemanticServices(prepared, analysis: analysis)
    }

    @Test(arguments: ["var x; begin if then x:=1 end.", "var x; begin if x x:=1 end.",
                     "var x; begin while x then x:=1 end.", "var x; begin if x+ then x:=1 end.",
                     "var x; begin if x then x:=1 end", "var x; begin x then x:=1 end."])
    func absentFramesOrIncompleteLeftOperandRemainUnsupported(_ source: String) throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source))
        #expect(try PL0GrammarCSTTrial().parseRecovering(prepared).partialAnalysis == nil)
    }

    @Test func editingPredicateRestoresOrdinaryConditionWithoutStaleFacts() throws {
        let trial = PL0GrammarCSTTrial()
        for (index, condition) in ["x", "odd x", "x<4", "x"].enumerated() {
            let source = "var x; begin if \(condition) then x:=1 end."
            let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(UInt64(111 + index))))
            let evidence = try trial.parseRecovering(prepared)
            if condition == "x" {
                let analysis = try #require(evidence.partialAnalysis)
                #expect(analysis.parse.revision == prepared.sourceSnapshot.revision)
                #expect(analysis.semantics.references.count == 2)
            } else {
                let parse = try #require(evidence.parse)
                #expect(evidence.complete && evidence.partialAnalysis == nil && parse.diagnostics.isEmpty)
                #expect(!descendants(parse.root).contains { $0.kind == "IncompleteCondition" })
            }
        }
    }

    private func descendants(_ node: SyntaxNode) -> [SyntaxNode] {
        [node] + node.children.flatMap(descendants)
    }
}
