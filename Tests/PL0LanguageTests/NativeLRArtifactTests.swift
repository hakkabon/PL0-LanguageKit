import PL0Experiments
import Foundation
import Grammar
import IncrementalParsing
import LR_Parsing
import Parser
import PL0Conformance
import Testing
@testable import PL0Language

@Suite("Single-execution PL/0 LR artifacts")
struct NativeLRArtifactTests {
    @Test(arguments: PL0ConformanceCorpus.accepted + PL0ConformanceCorpus.rejected)
    func acceptanceMatchesTheIndependentGeneratedParser(source: String) throws {
        let input = makeInput(source)
        let stream = try PL0EcosystemTokenStream(input)
        let grammar = pl0EcosystemGrammar(PL0LanguageKit.bundled.artifact)
        let oracle = try LR_Parsing.LRParser(grammar: grammar, algorithm: .slr)
            .parseOutcome(stream: stream, recovery: .none, tracing: true)
        let artifact = LRPL0Parser().parseDetailed(input)
        #expect(artifact.recognition.accepted == (oracle.status == .accepted))
        #expect(artifact.recognition.accepted == (artifact.outcome == .accepted))
        if artifact.recognition.accepted {
            #expect(artifact.recognition.consumedTokenCount == stream.count)
            let native = LRTableRuntime.parse(stream.tokens.map { $0.kind.grammarName },
                table: LR_Parsing.LRParser(grammar: grammar, algorithm: .slr).incrementalRuntimeTable())
            let map = try ParseRecoverySourceMap(originalTokenRanges: stream.tokens.map(\.range),
                                                endOfInputOffset: stream.source.utf16.count)
            let tree = try #require(native.tree)
            let expected = try tree.syntaxTree(sourceMap: map) {
                PL0TokenKind(grammarName: $0)?.rawValue ?? $0
            }
            #expect(artifact.root == expected)
            #expect(artifact.trace.map(\.detail) == native.frames.map(\.action))
            #expect(artifact.trace.map(\.tokenIndex) == native.frames.compactMap(\.tokenIndex))
            #expect(artifact.recognition.configurationCount == native.frames.count)
            #expect(artifact.recognition.maximumFrontierSize == native.frames.map(\.stateStackDepth).max())
        }
    }

    @Test func longValidProgramUsesAScaledBudgetAndLimitIsNotASyntaxRepair() {
        let source = "var x; begin " + Array(repeating: "x := x + 1", count: 100).joined(separator: "; ") + " end."
        let input = makeInput(source)
        let artifact = LRPL0Parser().parseDetailed(input)
        #expect(artifact.outcome == .accepted)
        #expect(artifact.recognition.configurationCount > 1_000)
        var limited = IncrementalLRPL0Parser(stepLimit: 1)
        let cutoff = limited.parse(input)
        #expect(cutoff.outcome == .looping)
        #expect(!cutoff.recognition.accepted)
        #expect(cutoff.root == nil)
        #expect(cutoff.trace.last?.action == .error)
        #expect(cutoff.trace.last?.detail.contains("limit") == true)
        // Operational limits on the inspector engine do not manufacture editor repairs.
        let editing = ReferencePL0Parser().parse(input)
        #expect(editing.diagnostics.isEmpty)
        #expect(editing.recovery.isClean)
    }

    @Test func warmTreeUsesCurrentUTF16PositionsAndMatchesFreshExecution() {
        var parser = IncrementalLRPL0Parser()
        _ = parser.parse(makeInput("var x; begin x := 1 end."))
        // Same grammar terminals, changed lexeme widths and non-BMP trivia.
        let source = "/*😀*/\r\nvar longer; begin longer := 100 end.  "
        let input = makeInput(source)
        let warm = parser.parse(input)
        let cold = LRPL0Parser().parseDetailed(input)
        #expect(warm.reusedTokenCount > 0)
        #expect(warm.root == cold.root)
        #expect(warm.outcome == cold.outcome)
        #expect(warm.recognition == cold.recognition)
        #expect(warm.trace.filter { $0.action != .reuse } == cold.trace)
        #expect(warm.root?.range.location == (source as NSString).range(of: "var").location)
    }

    @Test func suffixEditsInvalidationAndResetKeepOneTruth() {
        var parser = IncrementalLRPL0Parser()
        for source in ["var x; begin x := 1; x := 2 end.",
                       "var x; begin x := 1; x := end.",
                       "var x; begin x := 1; x := 3 end.",
                       "var x; begin x := 1; x := 3; x := 4 end.",
                       "var x; begin x := 1 end.", "var x; begin x := 1 end", "."] {
            let input = makeInput(source)
            let warm = parser.parse(input)
            let cold = LRPL0Parser().parseDetailed(input)
            #expect(warm.outcome == cold.outcome)
            #expect(warm.root == cold.root)
            #expect(warm.recognition == cold.recognition)
            #expect(warm.trace.filter { $0.action != .reuse } == cold.trace)
        }
        parser.reset()
        let reset = parser.parse(makeInput("."))
        #expect(reset.reusedTokenCount == 0)
        #expect(reset.incrementalEvidence.strategy == .full)
    }

    private func makeInput(_ source: String) -> ParserInput {
        let lexed = PL0Lexer().tokenize(PL0Language.SourceSnapshot(version: 1, text: source))
        return ParserInput(tokens: lexed.tokens, lexicalDiagnostics: lexed.diagnostics, source: source)
    }
}
