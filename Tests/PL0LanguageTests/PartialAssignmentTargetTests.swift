import Foundation
import IncrementalParsing
import PL0Experiments
import PL0Execution
import PL0Language
import Testing

struct PartialAssignmentTargetTests {
    struct Example {
        let source: String
        let reads: [String]
    }
    // The first six fixtures are the six target deletions in the campaign.
    static let examples: [Example] = [
        .init(source: "const n = 3; var x; begin := n end.", reads: ["n"]),
        .init(source: "var x; begin :=0; while x<4 do x:=x+1 end.", reads: []),
        .init(source: "var x; begin x:=0; while x<4 do :=x+1 end.", reads: ["x"]),
        .init(source: "var x; procedure p; begin :=x+1 end; begin x:=0; call p end.", reads: ["x"]),
        .init(source: "var x; procedure p; begin x:=x+1 end; begin :=0; call p end.", reads: []),
        .init(source: "var x; begin if odd x then :=(x+1)*2 end.", reads: ["x"]),
        .init(source: "var x; begin :=x+1; :=(x+2); x:=3 end.", reads: ["x", "x"]),
        .init(source: "var x,y; procedure p; var x; begin :=x+y; y:=x end; begin call p end.", reads: ["x", "y"]),
        .init(source: "/*😀*/\r\nvar x; begin /*😀*/ :=(x+1)*2; x:=1 end.", reads: ["x"]),
        .init(source: "var x; begin if odd then :=x+; x:=1 end.", reads: ["x"]),
    ]

    @Test(arguments: examples)
    func targetHolePreservesRHSWithoutInventingAWrite(_ example: Example) throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: example.source, revision: .init(80)))
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(!evidence.complete && evidence.validatedTree == nil && evidence.parse == nil)
        let analysis = try #require(evidence.partialAnalysis)
        let nodes = descendants(analysis.parse.root)
        let assignments = nodes.filter { $0.kind == "Assignment" && $0.children.first?.kind == "MissingAssignmentTarget" }
        #expect(!assignments.isEmpty)
        let tokens = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        var reads: [String] = []
        for assignment in assignments {
            let target = assignment.children[0]
            #expect(target.origin == .recovered && target.range.length == 0 && target.children.isEmpty)
            let operation = try #require(tokens.first { $0.range.location == target.range.location })
            #expect(operation.kind == .assign)
            #expect(analysis.parse.diagnostics.contains { $0.range == operation.range && $0.expected == [.identifier] })
            #expect(analysis.semantics.declaration(referencedAt: target.range.location) == nil)
            for value in descendants(assignment.children[1]) where value.kind == "Identifier" {
                let token = try #require(tokens.first { $0.range == value.range })
                reads.append(token.lexeme)
                #expect(analysis.semantics.declaration(referencedAt: token.range.location)?.name == token.lexeme)
            }
        }
        #expect(reads == example.reads)
        #expect(analysis.semantics.diagnostics.isEmpty)
        #expect(analysis.parse.recoveryActions.isEmpty)
        #expect(analysis.parse.tokens == prepared.lexed.tokens && analysis.parse.losslessTokens == prepared.lexed.losslessTokens)
        #expect(analysis.parse.syntaxTree.terminals.map(\.id) == tokens.map(\.id))
        #expect(analysis.parse.syntaxTree.terminals.allSatisfy { $0.disposition == .source })
        #expect(evidence.sourceMap.tokens.compactMap(\.originalTokenIndex) == Array(tokens.indices))
        #expect(!analysis.parse.metrics.incrementalParsing.incremental && !analysis.semantics.reuseMetrics.incremental)
        // Source facts stay comparable; oracle write diagnostics are deliberately
        // separate. It can misclassify a constant RHS as the absent target.
        try assertPartialSemanticServices(prepared, analysis: analysis, compareReferenceDiagnostics: false)
    }

    @Test func constantValueIsReadWithoutAnAssignmentDiagnostic() throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: "const n=3; var x; begin :=n end.", revision: .init(81)))
        let analysis = try #require(PL0GrammarCSTTrial().parseRecovering(prepared).partialAnalysis)
        let reference = try #require(analysis.semantics.references.first)
        let constant = try #require(analysis.semantics.declaration(referencedAt: reference.range.location))
        #expect(constant.name == "n" && constant.kind == .constant && constant.constantValue == 3)
        #expect(analysis.semantics.references.count == 1 && analysis.semantics.diagnostics.isEmpty)
        #expect(analysis.semantics.symbols.map(\.name) == ["n", "x"])
    }

    @Test func unknownRHSStillReportsItsOwnSemanticError() throws {
        let source = "var x; begin :=missing; x:=1 end."
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(82)))
        let analysis = try #require(PL0GrammarCSTTrial().parseRecovering(prepared).partialAnalysis)
        #expect(analysis.semantics.diagnostics.map(\.message) == ["Unknown identifier 'missing'"])
        #expect(analysis.semantics.diagnostics.first?.range.location == (source as NSString).range(of: "missing").location)
        #expect(analysis.semantics.symbols.map(\.name) == ["x"])
        do {
            _ = try PL0Compiler().compile(analysis)
            Issue.record("Missing target must block compilation")
        } catch PL0CompilationError.syntax { }
    }

    @Test(arguments: ["var x; begin :=end.", "var x; begin :=; end.", "var x; begin :=x+1 end",
                     "var x; begin :=odd; x:=1 end.", "var x; begin =1 end."])
    func absentRHSOrIndependentRepairsRemainOutsidePartialAdoption(_ source: String) throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(83)))
        #expect(try PL0GrammarCSTTrial().parseRecovering(prepared).partialAnalysis == nil)
    }

    @Test func typingATargetRestoresOrdinarySyntaxAndWriteBinding() throws {
        let trial = PL0GrammarCSTTrial()
        for (index, source) in ["var x; begin :=x+1 end.", "var x; begin x:=x+1 end.", "var y; begin :=y+1 end."].enumerated() {
            let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(UInt64(84 + index))))
            let evidence = try trial.parseRecovering(prepared)
            if index == 1 {
                let parse = try #require(evidence.parse)
                #expect(evidence.complete && evidence.partialAnalysis == nil)
                #expect(descendants(parse.root).contains { $0.kind == "AssignmentTarget" && $0.origin == .source })
                #expect(parse.diagnostics.isEmpty)
            } else {
                let analysis = try #require(evidence.partialAnalysis)
                #expect(analysis.parse.revision == prepared.sourceSnapshot.revision)
                #expect(analysis.semantics.symbols.map(\.name) == (index == 0 ? ["x"] : ["y"]))
                #expect(analysis.semantics.references.count == 1)
            }
        }
    }
    private func descendants(_ node: SyntaxNode) -> [SyntaxNode] {
        [node] + node.children.flatMap(descendants)
    }
}
