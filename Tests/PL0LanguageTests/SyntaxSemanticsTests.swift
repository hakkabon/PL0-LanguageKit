import Foundation
import PL0Language
import Testing

@Suite struct SyntaxSemanticsTests {
    private func analyze(_ source: String, engine: ParserEngine = .referenceLL) -> PL0Analysis {
        let frontend = PL0Frontend(engine: engine)
        let prepared = frontend.prepare(.init(version: 1, text: source))
        let parse = frontend.parse(prepared)
        return .init(prepared: prepared, parse: parse,
                     semantics: PL0SemanticAnalyzer().analyze(prepared, parse: parse))
    }

    @Test func declarationOwnershipComesFromSyntaxNotTokenSpelling() {
        let original = analyze("var x; x := 1.")
        func withoutDeclarations(_ node: SyntaxNode) -> SyntaxNode {
            .init(kind: node.kind, range: node.range, origin: node.origin,
                  children: node.children.filter { $0.kind != "VarDeclaration" }.map(withoutDeclarations))
        }
        // Preserve every lexer token and CST terminal, but remove the declaration
        // role. An independent token parser would incorrectly recreate x here.
        let parse = original.parse
        let projected = PL0ParseResult(version: parse.version, parser: parse.parser,
            grammarArtifact: parse.grammarArtifact, tokens: parse.tokens,
            losslessTokens: parse.losslessTokens,
            syntaxTree: .init(root: withoutDeclarations(parse.root), terminals: parse.syntaxTree.terminals),
            diagnostics: parse.diagnostics, recovery: parse.recovery, metrics: parse.metrics)
        let model = PL0SemanticAnalyzer().analyze(original.prepared, parse: projected)
        #expect(model.symbols.isEmpty)
        #expect(model.references.isEmpty)
        #expect(model.diagnostics.contains { $0.message == "Unknown identifier 'x'" })
    }

    @Test func missingNamesNeverCreateDeclarations() {
        let result = analyze("var ; begin missing := 1 end.")
        #expect(result.parse.syntaxTree.terminals.contains { $0.kind == .identifier && $0.disposition == .missing })
        #expect(result.semantics.symbols.isEmpty)
        #expect(result.semantics.references.isEmpty)
        #expect(result.semantics.diagnostics.contains { $0.message == "Unknown identifier 'missing'" })
    }

    @Test func recoveredStatementsDoNotTruncateBindingsOrValidateSkippedNumbers() {
        let source = "var x; begin 999999999999999999999999999999; x := 2 end."
        let result = analyze(source)
        #expect(!result.parse.diagnostics.isEmpty)
        #expect(result.parse.syntaxTree.terminals.contains { $0.disposition == .skipped })
        #expect(result.semantics.diagnostics.isEmpty)
        #expect(result.semantics.references.count == 1)
        let offset = (source as NSString).range(of: "x :=").location
        #expect(result.semantics.declaration(referencedAt: offset)?.name == "x")
    }

    @Test(arguments: ParserEngine.allCases)
    func nestedScopesAndShadowingUseTheCanonicalTree(engine: ParserEngine) {
        let source = "var x; procedure p; var x; procedure q; begin x := x + 1; call p end; begin call q end; begin x := 0; call p end."
        let result = analyze(source, engine: engine)
        #expect(result.parse.diagnostics.isEmpty)
        #expect(result.semantics.diagnostics.isEmpty)
        #expect(result.semantics.scopes.count == 3)
        let inner = result.semantics.symbols.first { $0.name == "x" && $0.lexicalLevel == 1 }
        let outer = result.semantics.symbols.first { $0.name == "x" && $0.lexicalLevel == 0 }
        #expect(inner?.slot == 0)
        #expect(outer?.slot == 0)
        let write = (source as NSString).range(of: "x := x").location
        #expect(result.semantics.declaration(referencedAt: write)?.id == inner?.id)
        #expect(result.semantics.declaration(referencedAt: write + 5)?.id == inner?.id)
        let rootWrite = (source as NSString).range(of: "x := 0").location
        #expect(result.semantics.declaration(referencedAt: rootWrite)?.id == outer?.id)
    }

    @Test func triviaBeforeAnAuthoredBoundaryRemainsInsideThePartialScope() {
        let source = "var x; begin x :=   end."
        let result = analyze(source)
        #expect(result.parse.syntaxAvailability == .partial)
        #expect(result.semantics.visibleSymbols(at: (source as NSString).range(of: "end").location).contains { $0.name == "x" })
    }
}
