import Foundation
import IncrementalParsing
import PL0Experiments
import PL0Execution
import PL0Language
import Testing

struct PartialConstantNameTests {
    @Test(arguments: [
        "const =3; var x; begin x:=n end.",
        "const =3, n=4; var x; begin x:=n end.",
        "const n=4, =3; var x; begin x:=n end.",
        "const =3, =4; var x; begin x:=1 end.",
        "const n=4; var x; procedure p; const =3; begin x:=n end; begin call p end.",
        "/*😀*/\r\nconst /*😀*/ =3, n=4; var x; begin x:=n end.",
        "const =3; var x; begin :=x+; x:=1 end."
    ])
    func missingNamePreservesValueAndSubsequentServices(_ source: String) throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(90)))
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(!evidence.complete && evidence.parse == nil && evidence.validatedTree == nil)
        let analysis = try #require(evidence.partialAnalysis)
        let definitions = descendants(analysis.parse.root).filter {
            $0.kind == "ConstDefinition" && $0.children.first?.kind == "MissingConstantName"
        }
        #expect(!definitions.isEmpty)
        let tokens = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        for definition in definitions {
            let hole = definition.children[0]
            #expect(hole.origin == .recovered && hole.range.length == 0 && hole.children.isEmpty)
            let equal = try #require(tokens.first { $0.range.location == hole.range.location })
            #expect(equal.kind == .equal)
            let number = try #require(definition.children.last)
            #expect(number.kind == "Number" && number.origin == .source)
            #expect(tokens.contains { $0.kind == .number && $0.range == number.range })
            #expect(analysis.parse.diagnostics.contains { $0.range == equal.range && $0.expected == [.identifier] })
            #expect(analysis.semantics.declaration(referencedAt: hole.range.location) == nil)
            #expect(!analysis.semantics.symbols.contains { $0.declarationRange == hole.range })
        }
        #expect(analysis.parse.tokens == prepared.lexed.tokens)
        #expect(analysis.parse.losslessTokens == prepared.lexed.losslessTokens)
        #expect(analysis.parse.syntaxTree.terminals.map(\.id) == tokens.map(\.id))
        #expect(analysis.parse.syntaxTree.terminals.allSatisfy { $0.disposition == .source })
        #expect(evidence.sourceMap.tokens.compactMap(\.originalTokenIndex) == Array(tokens.indices))
        #expect(analysis.parse.recoveryActions.isEmpty)
        #expect(!analysis.parse.metrics.incrementalParsing.incremental && !analysis.semantics.reuseMetrics.incremental)
        // The reference may discard the unnamed value, but authored declarations,
        // scopes, references and their navigation remain an independent oracle.
        try assertPartialSemanticServices(prepared, analysis: analysis)
    }

    @Test func absentNameDoesNotDeclareItsLaterUse() throws {
        let source = "const =3, m=4; var x; begin x:=n+m end."
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source))
        let analysis = try #require(PL0GrammarCSTTrial().parseRecovering(prepared).partialAnalysis)
        #expect(analysis.semantics.symbols.map(\.name) == ["m", "x"])
        #expect(analysis.semantics.diagnostics.map(\.message) == ["Unknown identifier 'n'"])
        let use = (source as NSString).range(of: "n+m").location
        #expect(analysis.semantics.declaration(referencedAt: use) == nil)
        #expect(analysis.semantics.declaration(referencedAt: use + 2)?.constantValue == 4)
        do {
            _ = try PL0Compiler().compile(analysis)
            Issue.record("Missing declaration name must block compilation")
        } catch PL0CompilationError.syntax { }
    }

    @Test(arguments: ["const =; var x; x:=1.", "const =n; var x; x:=1.",
                     "const =3 var x; x:=1.", "const =3; var x; x:=1", "const ="])
    func absentValueOrIndependentRepairsRemainUnsupported(_ source: String) throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source))
        #expect(try PL0GrammarCSTTrial().parseRecovering(prepared).partialAnalysis == nil)
    }

    @Test func authoringANameRestoresARealConstant() throws {
        let trial = PL0GrammarCSTTrial()
        for (index, source) in ["const =3; var x; x:=n.", "const n=3; var x; x:=n.", "const =4; var y; y:=m."].enumerated() {
            let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(UInt64(91 + index))))
            let evidence = try trial.parseRecovering(prepared)
            if index == 1 {
                let parse = try #require(evidence.parse)
                #expect(evidence.complete && evidence.partialAnalysis == nil && parse.diagnostics.isEmpty)
                let semantics = PL0SemanticAnalyzer().analyze(prepared, parse: parse)
                #expect(semantics.symbols.first?.name == "n" && semantics.symbols.first?.constantValue == 3)
            } else {
                let analysis = try #require(evidence.partialAnalysis)
                #expect(analysis.parse.revision == prepared.sourceSnapshot.revision)
                #expect(analysis.semantics.symbols.map(\.name) == (index == 0 ? ["x"] : ["y"]))
            }
        }
    }

    private func descendants(_ node: SyntaxNode) -> [SyntaxNode] {
        [node] + node.children.flatMap(descendants)
    }
}
