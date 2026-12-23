import Earley_Parser
import Foundation
import IncrementalParsing
import Parser
import PL0Experiments
import Testing
@testable import PL0Language

@Suite("Native PL/0 Earley forest")
struct NativeEarleyForestTests {
    // Compare the whole graph, including roots, ambiguity markers, production
    // identities and packed pivots. A second projection could silently lose
    // these while still reporting the same acceptance and node count.
    @Test func artifactRetainsTheNativeGraph() throws {
        let input = makeInput("var x; begin x := 10 - 3 - 2 end.")
        let artifact = EarleyPL0Parser().parseDetailed(input)
        let expected = try nativeForest(input)
        #expect(artifact.recognition.accepted)
        #expect(artifact.forest == expected)
        #expect(expected.nodes.contains { $0.kind == .packed && $0.productionID != nil })
    }

    @Test func ambiguousGrammarRetainsSeparatePackedChoices() throws {
        // The added BEGIN form overlaps the ordinary form when MoreStatements
        // is empty. Lexical rules and the set of typed nonterminals are unchanged.
        let source = PL0LanguageKit.bundled.artifact.source.replacingOccurrences(
            of: "Statement ::= AssignmentTarget ASSIGN Expression",
            with: "Statement ::= BEGIN Statement END | AssignmentTarget ASSIGN Expression")
        let kit = try PL0LanguageKit.compile(source: source)
        let input = makeInput("begin end.")
        let forest = try #require(EarleyPL0Parser(languageKit: kit).parseDetailed(input).forest)
        let expected = try nativeForest(input, languageKit: kit)
        #expect(forest == expected)
        #expect(forest.isAmbiguous)
        let byID = Dictionary(uniqueKeysWithValues: forest.nodes.map { ($0.id, $0) })
        #expect(forest.ambiguityNodes.contains { parent in
            forest.edges.filter { $0.parent == parent && byID[$0.child]?.kind == .packed }.count > 1
        })
    }

    @Test func sharedInspectionKeepsAuthoredOrderAndUTF16Coordinates() throws {
        let input = makeInput("/*😀*/\r\nvar x; begin x := 10 - 3 - 2 end.  ")
        let stream = try PL0EcosystemTokenStream(input)
        let forest = try #require(EarleyPL0Parser().parseDetailed(input).forest)
        let map = try ParseRecoverySourceMap(originalTokenRanges: stream.tokens.map(\.range),
                                             endOfInputOffset: stream.source.utf16.count)
        let inspection = ParseSyntaxInspection(forest: forest, sourceMap: map,
            revision: .init(1), coverage: .complete,
            tokenText: { stream.tokens[$0].lexeme })
        let terminals = inspection.rows.filter { $0.kind == .terminal }
        #expect(!inspection.truncated)
        #expect(terminals.map(\.range) == stream.tokens.map(\.range))
        #expect(terminals.compactMap(\.lexeme) == stream.tokens.map(\.lexeme))
    }

    @Test func emptyProductionsRetainZeroWidthExtentsAndExcludeEOF() throws {
        let input = makeInput(".  ")
        let forest = try #require(EarleyPL0Parser().parseDetailed(input).forest)
        let expected = try nativeForest(input)
        #expect(forest == expected)
        #expect(forest.nodes.contains { $0.kind == .symbol && $0.label == "Statement"
            && $0.leftExtent == 0 && $0.rightExtent == 0 })
        #expect(forest.nodes.allSatisfy { $0.leftExtent >= 0 && $0.rightExtent <= 1 })
        #expect(forest.nodes.filter { $0.kind == .token && $0.rightExtent > $0.leftExtent }.count == 1)
    }

    @Test func experimentCountsNativePackedNodes() throws {
        let snapshot = PL0Language.SourceSnapshot(version: 1, text: "begin end.")
        let result = PL0Frontend(engine: .earley).parse(snapshot)
        guard case let .earley(artifact) = result.algorithmArtifact else {
            Issue.record("Expected Earley artifact"); return
        }
        let forest = try #require(artifact.forest)
        let run = try result.experimentRun(snapshot: snapshot, documentURI: "file:///native.pl0")
        let count = try #require(run.measurements.first { $0.name == "packedAlternatives" })
        #expect(count.value == UInt64(forest.nodes.filter { $0.kind == .packed }.count))
        #expect(count.unit == "alternatives")
    }

    @Test func engineOwnedRowsPreserveColdWarmAndRejectedArtifacts() throws {
        var parser = IncrementalEarleyPL0Parser()
        let native = EarleyIncrementalSession(grammar: pl0EcosystemGrammar(PL0LanguageKit.bundled.artifact))
        for source in ["/*😀*/ var x; begin x := 1 end.",
                       "/*😀*/ var x; begin x := 2 end.", "begin end.", "begin"] {
            let input = makeInput(source)
            let stream = try PL0EcosystemTokenStream(input)
            let execution = try native.parse(stream: stream,
                tokenIdentities: stream.tokens.map { EarleyTokenIdentity($0.id) })
            let expected = try EarleyForestInspection(execution,
                tokenCount: stream.count, startSymbol: "Program")
            let actual = parser.parse(input)
            // The aliases remain source-compatible, without another row model.
            let rows: [EarleyTraceEvent] = expected.trace
            #expect(actual.trace == rows)
            #expect(actual.forest == expected.forest)
            #expect(actual.recognition.accepted == expected.accepted)
            #expect(actual.recognition.consumedTokenCount == expected.acceptedTokenCount)
            #expect(actual.recognition.configurationCount == max(expected.bsrEntryCount, expected.displayEventCount))
            #expect(actual.recognition.maximumFrontierSize == expected.forestNodeCount)
            #expect(actual.reusedChartColumnCount == execution.reusedChartColumnCount)
            #expect(actual.incrementalEvidence == execution.evidence)
            let cold = EarleyPL0Parser().parseDetailed(input)
            #expect(cold.recognition.accepted == actual.recognition.accepted)
            #expect(cold.forest == actual.forest)
            #expect(cold.trace == actual.trace.filter { $0.action != .reuse })
        }
        parser.reset()
        #expect(parser.parse(makeInput("begin end.")).reusedChartColumnCount == 0)
    }

    @Test func acceptanceRowUsesTheActiveGrammarStartSymbol() throws {
        let source = PL0LanguageKit.bundled.artifact.source.replacingOccurrences(
            of: "> Program", with: "> Block")
        let kit = try PL0LanguageKit.compile(source: source)
        #expect(kit.artifact.startSymbol == "Block")
        let input = makeInput("begin end")
        let cold = EarleyPL0Parser(languageKit: kit).parseDetailed(input)
        var parser = IncrementalEarleyPL0Parser(languageKit: kit)
        let warm = parser.parse(input)
        #expect(cold.recognition.accepted)
        #expect(cold.trace.last?.production == "Block")
        #expect(cold.trace.last?.action == .accept)
        #expect(warm.trace == cold.trace)
        #expect(parser.parse(input).trace.last?.production == "Block")
    }

    private func makeInput(_ source: String) -> ParserInput {
        let lexed = PL0Lexer().tokenize(PL0Language.SourceSnapshot(version: 1, text: source))
        return ParserInput(tokens: lexed.tokens, lexicalDiagnostics: lexed.diagnostics, source: source)
    }

    private func nativeForest(_ input: ParserInput,
                              languageKit: PL0LanguageKit = .bundled) throws -> ParseForestSnapshot {
        let result = try Earley_Parser.EarleyParser(grammar: pl0EcosystemGrammar(languageKit.artifact))
            .parse(stream: PL0EcosystemTokenStream(input))
        let snapshot = try result.sppfGraph?.portableSnapshot()
        return try #require(snapshot)
    }
}
