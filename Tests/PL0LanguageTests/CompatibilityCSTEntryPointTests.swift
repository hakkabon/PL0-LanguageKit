import Foundation
import IncrementalParsing
import Testing
@testable import PL0Language

@Suite("PL/0 compatibility CST entry points")
struct CompatibilityCSTEntryPointTests {
    // ASCII spaces make legacy source reconstruction equal to the authored
    // text; source-aware Unicode and trivia are checked separately below.
    static let sources = [
        "var x; begin x:=1; x:=x+1 end.", "var x; if x<1 x:=2.",
        "var x; begin x:=1", "var x; begin x:=; x:=2 end.",
        "var x; begin :=x+1; x:=2 end.", "var x; begin x:=", "var x; x:=@.", "",
    ]

    @Test(arguments: sources, [true, false])
    func protocolOutputsMatchCanonicalSyntaxAndEvidence(source: String, includesSource: Bool) {
        let frontend = PL0Frontend()
        let prepared = frontend.prepare(IncrementalParsing.SourceSnapshot(text: source))
        let expected = frontend.parse(prepared)
        let input = ParserInput(tokens: prepared.lexed.tokens,
            lexicalDiagnostics: prepared.lexed.diagnostics, source: includesSource ? source : nil)
        let parsers: [any PL0ParserProtocol] = [LRPL0Parser(), EarleyPL0Parser()]
        for parser in parsers {
            let output = parser.parse(input)
            #expect(output.syntaxTree == expected.syntaxTree)
            #expect(output.diagnostics == expected.diagnostics)
            #expect(output.recovery == expected.recovery)
            #expect(output.reuseMetrics == expected.metrics.incrementalParsing)
            #expect(output.syntaxTree.terminals.filter { $0.disposition == .source }.allSatisfy {
                terminal in input.tokens.contains { $0.id == terminal.id }
            })
        }
    }

    @Test(arguments: [true, false])
    func customGrammarKeepsNativeArtifactsSeparateFromEditingOutput(repaired: Bool) throws {
        let grammar = PL0LanguageKit.bundled.artifact.source.replacingOccurrences(
            of: #"keyword CALL = "call";"#, with: #"keyword CALL = "invoke";"#)
        let kit = try PL0LanguageKit.compile(source: grammar, revision: 2)
        let source = "/*😀*/\r\nprocedure p; begin end; begin invoke p" + (repaired ? "." : " end.")
        let frontend = PL0Frontend(languageKit: kit)
        let prepared = frontend.prepare(IncrementalParsing.SourceSnapshot(text: source))
        let expected = frontend.parse(prepared)
        #expect(expected.syntaxAvailability == .complete)
        #expect(expected.diagnostics.isEmpty == !repaired)
        let lr = LRPL0Parser(languageKit: kit)
        let earley = EarleyPL0Parser(languageKit: kit)
        let parsers: [any PL0ParserProtocol] = [lr, earley]
        for parser in parsers {
            let output = parser.parse(prepared.input)
            #expect(output.syntaxTree == expected.syntaxTree)
            #expect(output.diagnostics == expected.diagnostics)
            #expect(output.recovery == expected.recovery)
            #expect(output.reuseMetrics == expected.metrics.incrementalParsing)
        }
        // Editing recovery must not turn strict native rejection into native
        // acceptance. Detailed APIs still return independent traces and forests.
        let lrArtifact = lr.parseDetailed(prepared.input)
        let earleyArtifact = earley.parseDetailed(prepared.input)
        #expect(lrArtifact.recognition.accepted == !repaired)
        #expect(earleyArtifact.recognition.accepted == !repaired)
        #expect(lr.recognize(prepared.input) == lrArtifact.recognition)
        #expect(earley.recognize(prepared.input) == earleyArtifact.recognition)
        #expect(!lrArtifact.trace.isEmpty)
        if !repaired {
            #expect(lrArtifact.root != nil)
            #expect(earleyArtifact.forest != nil)
        }
    }
}
