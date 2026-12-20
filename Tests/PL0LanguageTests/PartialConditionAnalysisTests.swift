import Foundation
import IncrementalParsing
import PL0Experiments
import PL0Language
import Testing

struct PartialConditionAnalysisTests {
    struct Example {
        let source: String
        let holes: [(kind: String, anchor: String)]
    }
    static let examples: [Example] = [
        .init(source: "var x; begin if odd then x := (x + 1) * 2 end.", holes: [("MissingExpression", "then")]),
        .init(source: "var x; begin x := 0; while x < do x := x + 1 end.", holes: [("MissingExpression", "do")]),
        .init(source: "var x; begin if odd x+ then x:=1 end.", holes: [("MissingTerm", "then")]),
        .init(source: "var x; begin while odd x* do x:=1 end.", holes: [("MissingFactor", "do")]),
        .init(source: "var x; begin while x < (x+) do x:=1 end.", holes: [("MissingTerm", ") do")]),
        .init(source: "var x; begin if x+ <4 then x:=1 end.", holes: [("MissingTerm", "<4")]),
        .init(source: "var x; begin while x* <4 do x:=1 end.", holes: [("MissingFactor", "<4")]),
        .init(source: "var x; begin x:=; if odd then x:=x+; while x< do x:=1 end.",
              holes: [("MissingExpression", "; if"), ("MissingExpression", "then"), ("MissingTerm", "; while"), ("MissingExpression", "do")]),
        .init(source: "var x; procedure p; var y; begin if odd y/ then x:=y; x:=x+1 end; begin call p end.", holes: [("MissingFactor", "then")]),
        .init(source: "/*😀*/\r\nvar x; begin if odd /*😀*/ then x:=x+1 end.", holes: [("MissingExpression", "then")]),
        .init(source: "var x; begin if odd then y:=x end.", holes: [("MissingExpression", "then")]),
        .init(source: "var x,y; begin while < y do x:=y end.", holes: [("MissingExpression", "< y")]),
        .init(source: "var x; procedure p; var y; begin if < y then x:=y end; begin call p end.", holes: [("MissingExpression", "< y")]),
        .init(source: "/*😀*/\r\nvar x; begin while /*😀*/ < 4 do x:=x+1 end.", holes: [("MissingExpression", "< 4")]),
        .init(source: "var x; begin while <4+ do x:=x+1 end.", holes: [("MissingExpression", "<4"), ("MissingTerm", "do")]),
    ]

    @Test(arguments: examples)
    func authoredConditionsRetainBodiesSourceAndSemanticServices(_ example: Example) throws {
        try check(example.source, holes: example.holes)
    }

    @Test(arguments: ["=", "#", "<", "<=", ">", ">="])
    func everyAuthoredRelationalOperatorSupportsAMissingRightValue(_ operation: String) throws {
        for (keyword, closing) in [("if", "then"), ("while", "do")] {
            try check("var x; begin \(keyword) x \(operation) \(closing) x:=x+1 end.",
                      holes: [("MissingExpression", closing)])
        }
    }

    @Test(arguments: ["=", "#", "<", "<=", ">", ">="])
    func missingLeftOperandRetainsComparisonRightValueAndBody(_ operation: String) throws {
        for (keyword, closing) in [("if", "then"), ("while", "do")] {
            let source = "var x; begin \(keyword) \(operation) 4 \(closing) x:=x+1 end."
            let analysis = try check(source, holes: [("MissingExpression", operation)])
            let comparison = try #require(descendants(analysis.parse.root).first { $0.kind == "Comparison" })
            #expect(comparison.children.map(\.kind) == ["MissingExpression", "RelationOperator", "Expression"])
            #expect(comparison.children[1].origin == .source)
            let marker = (source as NSString).range(of: operation)
            #expect(comparison.children[1].range == SourceRange(location: marker.location, length: marker.length))
            let values = descendants(comparison.children[2]).filter { $0.kind == "Number" }
            #expect(values.map(\.range.location) == [(source as NSString).range(of: "4").location])
            #expect(analysis.parse.syntaxTree.terminals.contains { $0.lexeme == operation && $0.disposition == .source })
            // No phantom reference is introduced for the absent left value.
            #expect(analysis.semantics.symbols.map(\.name) == ["x"])
            #expect(analysis.semantics.references.count == 2)
            let symbol = try #require(analysis.semantics.symbols.first)
            for reference in analysis.semantics.references {
                #expect(analysis.semantics.declaration(referencedAt: reference.range.location) == symbol)
            }
        }
    }

    @discardableResult
    private func check(_ source: String, holes expected: [(kind: String, anchor: String)]) throws -> PL0Analysis {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(70)))
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(!evidence.complete && evidence.parse == nil && evidence.validatedTree == nil)
        let analysis = try #require(evidence.partialAnalysis)
        let holes = descendants(analysis.parse.root).filter { $0.origin == .recovered }
        #expect(holes.map(\.kind) == expected.map(\.kind))
        #expect(holes.map(\.range.location) == expected.map { (source as NSString).range(of: $0.anchor).location })
        #expect(holes.allSatisfy { $0.range.length == 0 && $0.children.isEmpty })
        let tokens = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        #expect(analysis.parse.tokens == prepared.lexed.tokens)
        #expect(analysis.parse.losslessTokens == prepared.lexed.losslessTokens)
        #expect(analysis.parse.syntaxTree.terminals.map(\.id) == tokens.map(\.id))
        #expect(analysis.parse.syntaxTree.terminals.allSatisfy { $0.disposition == .source })
        #expect(evidence.sourceMap.tokens.compactMap(\.originalTokenIndex) == Array(tokens.indices))
        #expect(analysis.parse.recoveryActions.isEmpty)
        #expect(!analysis.parse.diagnostics.isEmpty)
        for hole in holes {
            #expect(analysis.parse.diagnostics.contains { $0.range.location == hole.range.location
                && $0.expected.contains(.identifier) && $0.expected.contains(.number) })
        }
        #expect(!analysis.parse.metrics.incrementalParsing.incremental && !analysis.semantics.reuseMetrics.incremental)
        try assertPartialSemanticServices(prepared, analysis: analysis)
        return analysis
    }

    @Test(arguments: [
        "var x; begin if then x:=1 end.",
        "var x; begin if x then x:=1 end.",
        "var x; begin while < do x:=1 end.",
        "var x; begin if x 4 then x:=1 end.",
        "var x; begin odd then x:=1 end.",
        "var x; begin if odd x+ x:=1 end.",
        "var x; begin if odd then :=1 end.",
        "var x; begin if odd then x:=1 end",
        "var x; begin if odd x**2 then x:=1 end.",
    ])
    func absentOperatorsOrIntroducersAndIndependentRepairsStayUnsupported(_ source: String) throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(71)))
        #expect(try PL0GrammarCSTTrial().parseRecovering(prepared).partialAnalysis == nil)
    }

    @Test func typingAndDocumentChangesDoNotRetainOldPartialBindings() throws {
        let trial = PL0GrammarCSTTrial()
        let revisions = [
            "var x; begin if odd then x:=1 end.",
            "var x; begin if odd x then x:=1 end.",
            "var y; begin while y< do y:=1 end.",
        ]
        for (index, source) in revisions.enumerated() {
            let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(UInt64(72 + index))))
            let evidence = try trial.parseRecovering(prepared)
            if index == 1 {
                #expect(evidence.complete && evidence.partialAnalysis == nil)
            } else {
                let analysis = try #require(evidence.partialAnalysis)
                #expect(analysis.parse.revision == prepared.sourceSnapshot.revision)
                #expect(analysis.semantics.symbols.map(\.name) == (index == 0 ? ["x"] : ["y"]))
                try assertPartialSemanticServices(prepared, analysis: analysis)
            }
        }
    }

    private func descendants(_ node: SyntaxNode) -> [SyntaxNode] {
        [node] + node.children.flatMap(descendants)
    }
}
