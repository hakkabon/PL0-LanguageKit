import Foundation
import IncrementalParsing
import PL0Experiments
import PL0Execution
import PL0Language
import Testing

struct PartialAssignmentAnalysisTests {
    static let sources = [
        "var x; begin x := ; while x < 4 do x := x + 1 end.",
        "var x; begin x := end.",
        "var x; procedure p; var y; begin y:=; x:=y end; begin x:=1; call p end.",
        "var x,y; begin x:=; y:=; x:=y end.",
        "var x; procedure p; begin x:=end; procedure q; x:=2; begin call p; call q end.",
        "/*😀*/\r\nvar x; begin x:= /*😀*/ ; while x < 4 do x:=x+1 end.",
    ]

    @Test(arguments: sources)
    func missingRHSRetainsSourceSyntaxAndExistingSemanticServices(_ source: String) throws {
        let frontend = PL0ReferenceFrontend()
        let prepared = frontend.prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(50)))
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(!evidence.complete && evidence.validatedTree == nil && evidence.parse == nil)
        let analysis = try #require(evidence.partialAnalysis)
        #expect(analysis.parse.revision == prepared.sourceSnapshot.revision)
        #expect(analysis.parse.tokens == prepared.lexed.tokens)
        #expect(analysis.parse.losslessTokens == prepared.lexed.losslessTokens)
        #expect(!analysis.parse.diagnostics.isEmpty)
        #expect(analysis.parse.recoveryActions.isEmpty)
        #expect(analysis.parse.syntaxTree.terminals.allSatisfy { $0.disposition == .source })
        #expect(evidence.elapsedNanoseconds >= analysis.parse.metrics.parsingNanoseconds)
        #expect(!analysis.parse.metrics.incrementalParsing.incremental)
        #expect(analysis.parse.metrics.incrementalParsing.reusedNodeCount == 0)
        #expect(!analysis.semantics.reuseMetrics.incremental)
        let holes = descendants(analysis.parse.root).filter { $0.kind == "MissingExpression" }
        #expect(!holes.isEmpty)
        let tokens = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        let boundaries = tokens.indices.filter { index in
            index > 0 && tokens[index - 1].kind == .assign && [.semicolon, .end].contains(tokens[index].kind)
        }.map { tokens[$0].range.location }
        #expect(holes.map(\.range.location) == boundaries)
        #expect(holes.allSatisfy { $0.origin == .recovered && $0.range.length == 0 && $0.children.isEmpty })
        for hole in holes {
            #expect(analysis.parse.diagnostics.contains { $0.range.location == hole.range.location
                && $0.expected.contains(.identifier) && $0.expected.contains(.number) })
        }
        try assertPartialSemanticServices(prepared, analysis: analysis)
    }

    struct OperandCase {
        let source: String
        let holes: [(kind: String, anchor: String)]
    }
    static let operands: [OperandCase] = [
        .init(source: "var x; begin x := 0; while x < 4 do x := x +  end.", holes: [("MissingTerm", "end.")]),
        .init(source: "var x; procedure p; begin x := x +  end; begin x := 0; call p end.", holes: [("MissingTerm", "end; begin")]),
        .init(source: "var x; begin if odd x then x := (x + ) * 2 end.", holes: [("MissingTerm", ") *")]),
        .init(source: "var x; begin if odd x then x := (x + 1) *  end.", holes: [("MissingFactor", "end.")]),
        .init(source: "var x; begin x:=x+; x:=1 end.", holes: [("MissingTerm", "; x:=1")]),
        .init(source: "var x; begin x:=x+; y:=x end.", holes: [("MissingTerm", "; y:=x")]),
        .init(source: "var x; begin x:=-; x:=1 end.", holes: [("MissingTerm", "; x:=1")]),
        .init(source: "var x; begin x:=x/; x:=1 end.", holes: [("MissingFactor", "; x:=1")]),
        .init(source: "var x; begin x:=(); x:=x+1 end.", holes: [("MissingExpression", ");")]),
        .init(source: "var x; begin x:=(x+)*; x:=x+1 end.", holes: [("MissingTerm", ")*"), ("MissingFactor", "; x:=")]),
        .init(source: "/*😀*/\r\nvar x; begin x:=(x+ /*😀*/ )*2; x:=x+1 end.", holes: [("MissingTerm", ")*2")]),
        .init(source: "var x; procedure p; var y; begin y:=y*; x:=y end; begin x:=1; call p end.", holes: [("MissingFactor", "; x:=y")]),
    ]

    @Test(arguments: operands)
    func missingOperandsRetainAuthoredExpressionAndFollowingServices(_ example: OperandCase) throws {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: example.source, revision: .init(60)))
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(!evidence.complete && evidence.parse == nil && evidence.validatedTree == nil)
        let analysis = try #require(evidence.partialAnalysis)
        let holes = descendants(analysis.parse.root).filter { $0.origin == .recovered }
        #expect(holes.map(\.kind) == example.holes.map(\.kind))
        #expect(holes.map(\.range.location) == example.holes.map { (example.source as NSString).range(of: $0.anchor).location })
        #expect(holes.allSatisfy { $0.range.length == 0 && $0.children.isEmpty })
        #expect(analysis.parse.recoveryActions.isEmpty)
        #expect(!analysis.parse.diagnostics.isEmpty)
        let tokens = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        #expect(analysis.parse.tokens == prepared.lexed.tokens)
        #expect(analysis.parse.losslessTokens == prepared.lexed.losslessTokens)
        #expect(analysis.parse.syntaxTree.terminals.map(\.id) == tokens.map(\.id))
        #expect(analysis.parse.syntaxTree.terminals.allSatisfy { $0.disposition == .source })
        #expect(evidence.sourceMap.tokens.compactMap(\.originalTokenIndex) == Array(tokens.indices))
        for hole in holes {
            #expect(analysis.parse.diagnostics.contains { $0.range.location == hole.range.location
                && $0.expected.contains(.identifier) && $0.expected.contains(.number) })
        }
        #expect(!analysis.parse.metrics.incrementalParsing.incremental && !analysis.semantics.reuseMetrics.incremental)
        try assertPartialSemanticServices(prepared, analysis: analysis)
    }

    @Test func loopReferencesStillResolveToTheAuthoredDeclaration() throws {
        let source = Self.sources[0]
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(51)))
        let analysis = try #require(PL0GrammarCSTTrial().parseRecovering(prepared).partialAnalysis)
        #expect(analysis.semantics.symbols.map(\.name) == ["x"])
        #expect(analysis.semantics.references.count == 4)
        let symbol = try #require(analysis.semantics.symbols.first)
        for reference in analysis.semantics.references {
            #expect(analysis.semantics.declaration(referencedAt: reference.range.location) == symbol)
        }
        #expect(analysis.semantics.diagnostics.isEmpty)
    }

    @Test(arguments: ["", "var", "call", "var x; x:=", "var x; begin x:=1+",
                     "var x; begin if then x:=1 end.", "var x; begin :=end.",
                     "var x; begin x:=odd; x:=1 end.", "var x; begin x:=; x:=1 end",
                     "var x; begin if x* then x:=1 end.",
                     "var x; begin while < do x:=1 end.",
                     "var x; begin x:=x**2 end.", "var x; begin x:=x 1 end."])
    func unsupportedHolesAndIndependentRepairsRemainOutsidePartialAdoption(_ source: String) throws {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(52)))
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(evidence.partialAnalysis == nil)
    }

    @Test func ordinaryValidAndRepairedInputsKeepTheirCompleteContract() throws {
        for source in ["var x; x:=1.", "var x; x:=1", "var x x:=1."] {
            let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(53)))
            let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
            #expect(evidence.complete && evidence.parse != nil && evidence.validatedTree != nil)
            #expect(evidence.partialAnalysis == nil)
        }
    }

    @Test func repeatedEditsDoNotCarryPartialBindingsIntoTheNextRevision() throws {
        let trial = PL0GrammarCSTTrial()
        for (index, source) in [Self.sources[0], Self.sources[0].replacingOccurrences(of: ":= ;", with: ":= 0;"), Self.sources[0]].enumerated() {
            let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(UInt64(54 + index))))
            let evidence = try trial.parseRecovering(prepared)
            if index == 1 {
                #expect(evidence.complete && evidence.partialAnalysis == nil)
            } else {
                let analysis = try #require(evidence.partialAnalysis)
                #expect(analysis.parse.revision == prepared.sourceSnapshot.revision)
                #expect(analysis.semantics.references.count == 4)
            }
        }
    }

    private func descendants(_ node: SyntaxNode) -> [SyntaxNode] {
        [node] + node.children.flatMap(descendants)
    }
}

func assertPartialSemanticServices(_ prepared: PL0PreparedFrontend, analysis: PL0Analysis,
                                  compareReferenceDiagnostics: Bool = true) throws {
    let tokens = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
    // The semantic implementation is unchanged. Scope/binding facts and
    // navigation after the hole must agree with independent reference syntax.
    let reference = PL0SemanticAnalyzer().analyze(prepared, parse: PL0ReferenceFrontend().parse(prepared))
    #expect(analysis.semantics.symbols == reference.symbols)
    #expect(analysis.semantics.references == reference.references)
    #expect(analysis.semantics.scopes == reference.scopes)
    #expect(analysis.semantics.semanticTokens == reference.semanticTokens)
    if compareReferenceDiagnostics { #expect(analysis.semantics.diagnostics == reference.diagnostics) }
    for token in tokens where token.kind == .identifier {
        #expect(analysis.semantics.declaration(referencedAt: token.range.location) == reference.declaration(referencedAt: token.range.location))
        #expect(analysis.semantics.visibleSymbols(at: token.range.location) == reference.visibleSymbols(at: token.range.location))
    }
    do {
        _ = try PL0Compiler().compile(analysis)
        Issue.record("Partial analysis must never authorize execution")
    } catch PL0CompilationError.syntax { /* Native syntax diagnostic still blocks compilation. */ }
}
