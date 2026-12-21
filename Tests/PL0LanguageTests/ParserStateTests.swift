import Foundation
import Testing
@testable import PL0Language

@Suite("PL/0 parser-state ownership")
struct ParserStateTests {
    @Test func grammarSessionsHaveNoSupplementaryRuntime() {
        let state = PL0ParserState(engine: .referenceLL, languageKit: .bundled)
        guard case .none = state.supplementary else { Issue.record("Unexpected supplementary engine"); return }
        #expect(state.analysis == nil)
    }

    @Test(arguments: ParserEngine.allCases)
    func canonicalRecoveryAndResetSurviveEveryEngine(engine: ParserEngine) throws {
        var tokenizer = PL0IncrementalTokenizer()
        let frontend = PL0Frontend(engine: engine)
        var state = PL0ParserState(engine: engine, languageKit: .bundled)
        let old = "var x; begin x := (1; x := 2 end."
        let next = old.replacingOccurrences(of: "2", with: "3")
        func prepared(_ source: String, version: UInt64, edit: SourceEdit? = nil) -> PL0PreparedFrontend {
            let snapshot = SourceSnapshot(version: version, text: source, edit: edit)
            let lexed = tokenizer.tokenize(snapshot)
            return PL0PreparedFrontend(snapshot: snapshot, lexed: lexed.lexed, languageKit: .bundled,
                lexingNanoseconds: 0, lexMetrics: lexed.metrics)
        }
        _ = frontend.parse(prepared(old, version: 1), state: &state)
        let offset = (old as NSString).range(of: "2").location
        let input = prepared(next, version: 2, edit: .init(baseVersion: 1,
            replacedRange: .init(location: offset, length: 1), replacementLength: 1))
        let warm = frontend.parse(input, state: &state)
        let fresh = frontend.parse(input)
        #expect(warm.syntaxTree == fresh.syntaxTree)
        #expect(warm.diagnostics == fresh.diagnostics)
        #expect(warm.recovery == fresh.recovery)
        #expect(warm.metrics.incrementalParsing.reusedNodeCount == 0)
        #expect(!warm.metrics.incrementalParsing.incremental) // Recovered input did not seed a native memo.
        #expect(!warm.diagnostics.isEmpty)
        switch (engine, state.supplementary) {
        case (.referenceLL, .none), (.generatedLR, .lr), (.earley, .earley): break
        default: Issue.record("Wrong supplementary engine")
        }
        state.reset()
        #expect(state.analysis == nil)
        let reset = frontend.parse(input, state: &state)
        #expect(reset.syntaxTree == fresh.syntaxTree)
        #expect(reset.metrics.incrementalParsing.reusedNodeCount == 0)
        // A rejected Earley input legitimately reports fallback. Establish a
        // successful native baseline before testing that reset removes reuse.
        let valid = frontend.prepare(.init(version: 3, text: "var x; begin x := 1 end."))
        _ = frontend.parse(valid, state: &state)
        state.reset()
        let nativeReset = frontend.parse(valid, state: &state)
        switch nativeReset.algorithmArtifact {
        case .lr(let artifact):
            #expect(artifact.reusedTokenCount == 0)
            #expect(artifact.incrementalEvidence.strategy == .full)
        case .earley(let artifact):
            #expect(artifact.reusedChartColumnCount == 0)
            #expect(artifact.incrementalEvidence.strategy == .full)
        case nil: #expect(engine == .referenceLL)
        }
    }
    @Test(arguments: ParserEngine.allCases)
    func changedGrammarStartsWithIndependentState(engine: ParserEngine) throws {
        let changed = try PL0LanguageKit.compile(
            source: PL0LanguageKit.bundled.artifact.source + "\n", revision: 2)
        let frontend = PL0Frontend(engine: engine, languageKit: changed)
        var state = PL0ParserState(engine: engine, languageKit: changed)
        #expect(state.analysis == nil)
        let input = frontend.prepare(.init(version: 1, text: "var x; x := 1."))
        let parsed = frontend.parse(input, state: &state)
        #expect(parsed.grammarArtifact == changed.artifact.grammarIdentity)
        #expect(parsed.metrics.incrementalParsing.reusedNodeCount == 0)
        #expect(parsed.syntaxTree == frontend.parse(input).syntaxTree)
    }

}
