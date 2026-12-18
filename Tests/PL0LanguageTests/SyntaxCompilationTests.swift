import Foundation
import PL0Execution
import Testing
@testable import PL0Language

@Suite struct SyntaxCompilationTests {
    private func analysis(_ source: String, engine: ParserEngine = .referenceLL, version: UInt64 = 1) -> PL0Analysis {
        let frontend = PL0Frontend(engine: engine)
        let prepared = frontend.prepare(.init(version: version, text: source))
        let parse = frontend.parse(prepared)
        return .init(prepared: prepared, parse: parse,
            semantics: PL0SemanticAnalyzer().analyze(prepared, parse: parse))
    }

    @Test(arguments: ParserEngine.allCases)
    func precedenceAssociativityAndControlFlow(engine: ParserEngine) throws {
        let source = "var x, y; begin x := -20 / 2 / 2 + 3 * (4 - 1); y := 0; while y < 3 do begin if odd y then x := x + 1; y := y + 1 end end."
        let program = try PL0Compiler().compile(analysis(source, engine: engine))
        let result = try PL0VirtualMachine().run(program)
        #expect(result.globals.first { $0.name == "x" }?.value == 5)
        #expect(result.globals.first { $0.name == "y" }?.value == 3)
    }

    @Test func unsupportedSyntaxCannotFallBackToParsingItsTokens() {
        let original = analysis("var x; x := 7.")
        func altered(_ node: SyntaxNode) -> SyntaxNode {
            .init(kind: node.kind == "Assignment" ? "UnknownStatement" : node.kind,
                  range: node.range, origin: node.origin, children: node.children.map(altered))
        }
        let p = original.parse
        let changed = PL0ParseResult(version: p.version, parser: p.parser,
            grammarArtifact: p.grammarArtifact, tokens: p.tokens, losslessTokens: p.losslessTokens,
            syntaxTree: .init(root: altered(p.root), terminals: p.syntaxTree.terminals),
            diagnostics: p.diagnostics, recovery: p.recovery, metrics: p.metrics)
        #expect(throws: PL0CompilationError.self) {
            _ = try PL0Compiler().compile(PL0Analysis(prepared: original.prepared, parse: changed, semantics: original.semantics))
        }
    }

    @Test func staleSemanticFactsAreRejected() {
        let first = analysis("var x; x := 1.")
        let next = analysis("var x; x := 2.", version: 2)
        #expect(throws: PL0CompilationError.self) {
            _ = try PL0Compiler().compile(PL0Analysis(prepared: next.prepared, parse: next.parse, semantics: first.semantics))
        }
    }

    @Test func operatorInstructionsKeepTheirAuthoredRanges() throws {
        let source = "var x; x := -(8 / 2) + 3."
        let program = try PL0Compiler().compile(analysis(source))
        for (opcode, spelling) in [(PL0Opcode.negate,"-"),(.divide,"/"),(.add,"+")] {
            let instruction = try #require(program.instructions.first { $0.opcode == opcode })
            #expect((source as NSString).substring(with: NSRange(location: instruction.range.location, length: instruction.range.length)) == spelling)
        }
    }
}
