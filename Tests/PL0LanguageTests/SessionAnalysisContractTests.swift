import Foundation
import IncrementalParsing
import PL0Execution
import Testing
@testable import PL0Language

@Suite("PL/0 completed analysis ownership")
struct SessionAnalysisContractTests {
    struct Fixture: Sendable {
        let source: String
        let availability: PL0SyntaxAvailability
        let erroneous: Bool
    }
    static let fixtures = [
        Fixture(source: "var x; x:=1.", availability: .complete, erroneous: false),
        Fixture(source: "var x begin x:=1 end.", availability: .complete, erroneous: true),
        Fixture(source: "var x; begin x:=; x:=2 end.", availability: .partial, erroneous: true),
        Fixture(source: "", availability: .diagnosticsOnly, erroneous: true),
        Fixture(source: "var x; x:=@.", availability: .diagnosticsOnly, erroneous: true),
        Fixture(source: "var x; begin x:= ", availability: .diagnosticsOnly, erroneous: true),
    ]

    @Test(arguments: ParserEngine.allCases, fixtures)
    func parseAnalysisFormattingAndExecutionShareTheCompletedValue(
        engine: ParserEngine, fixture: Fixture
    ) async throws {
        let snapshot = IncrementalParsing.SourceSnapshot(text: fixture.source, revision: .init(1))
        let session = PL0LanguageSession(engine: engine)
        let parsed = await session.parse(snapshot)
        let analysis = await session.analyze(snapshot)
        #expect(parsed == analysis.parse)
        #expect(parsed.root.id == analysis.parse.root.id)
        #expect(analysis.prepared.sourceSnapshot == snapshot)
        #expect(analysis.parse.syntaxAvailability == fixture.availability)
        #expect(analysis.parse.diagnostics.isEmpty == !fixture.erroneous)
        #expect(analysis.semantics.revision == snapshot.revision)
        let legacy = await session.analyze(PL0Language.SourceSnapshot(snapshot))
        #expect(legacy.parse.root.id == analysis.parse.root.id)
        #expect(legacy.semantics.toolingIndex == analysis.semantics.toolingIndex)

        let frontend = PL0Frontend(engine: engine)
        let prepared = frontend.prepare(snapshot)
        var state = PL0ParserState(engine: engine, languageKit: .bundled)
        let direct = frontend.analyze(prepared, state: &state)
        let projected = frontend.parse(prepared)
        #expect(direct.prepared.sourceSnapshot == snapshot)
        #expect(direct.parse.syntaxAvailability == fixture.availability)
        #expect(direct.parse.syntaxTree == projected.syntaxTree)
        #expect(direct.parse.diagnostics == projected.diagnostics)
        #expect(analysis.parse.syntaxTree == direct.parse.syntaxTree)
        #expect(analysis.parse.recovery == direct.parse.recovery)
        #expect(analysis.semantics.toolingIndex == direct.semantics.toolingIndex)
        #expect(analysis.semantics.diagnostics == direct.semantics.diagnostics)

        if fixture.erroneous {
            #expect(throws: PL0CompilationError.self) { try PL0Compiler().compile(analysis) }
            do {
                _ = try await session.format(snapshot)
                Issue.record("Erroneous completed syntax must not authorize formatting")
            } catch let error as PL0FormatterError {
                #expect(error == .invalidSource(analysis.parse.diagnostics))
            }
        } else {
            #expect(try await session.format(snapshot) == PL0Formatter().format(fixture.source))
            let artifacts = try await session.compileArtifacts(snapshot)
            #expect(artifacts.analysis.parse.root.id == analysis.parse.root.id)
            #expect(artifacts.analysis.semantics.toolingIndex == analysis.semantics.toolingIndex)
            let expectedProgram = try PL0Compiler().compile(analysis)
            #expect(artifacts.program == expectedProgram)
        }
        let repeated = await session.analyze(snapshot)
        // Identity is required for the same cached operation, not across edits.
        #expect(repeated.parse.root.id == analysis.parse.root.id)
        #expect(repeated.semantics.toolingIndex == analysis.semantics.toolingIndex)
        await session.reset()
        let reset = await session.analyze(snapshot)
        #expect(reset.parse.root.id != analysis.parse.root.id)
        #expect(reset.parse.syntaxTree == analysis.parse.syntaxTree)
        #expect(!reset.parse.metrics.incrementalLexing.incremental)
        #expect(!reset.parse.metrics.incrementalParsing.incremental)
    }

    @Test(arguments: ParserEngine.allCases)
    func preparationAndFormattingAnotherSourceLeaveTheCompletedResultIntact(_ engine: ParserEngine) async throws {
        let session = PL0LanguageSession(engine: engine)
        let first = IncrementalParsing.SourceSnapshot(text: "/*😀*/\r\nvar x; begin x:=1; x:=2 end.", revision: .init(1))
        let initial = await session.prepared(for: first)
        let initialAgain = await session.prepared(for: first)
        #expect(initialAgain.lexed.tokens == initial.lexed.tokens)
        #expect(initialAgain.lexingNanoseconds == initial.lexingNanoseconds)
        let completed = await session.analyze(first)
        #expect(!completed.parse.metrics.incrementalLexing.incremental)
        #expect(!completed.parse.metrics.incrementalParsing.incremental)

        // Same revision, different text: the preparation key includes content.
        let other = IncrementalParsing.SourceSnapshot(text: "var y; y:=9.", revision: first.revision)
        let unparsed = await session.prepared(for: other)
        let unparsedAgain = await session.prepared(for: other)
        #expect(unparsed.sourceSnapshot == other)
        #expect(unparsedAgain.lexed.tokens == unparsed.lexed.tokens)
        #expect(unparsedAgain.lexingNanoseconds == unparsed.lexingNanoseconds)
        #expect(try await session.format(other) == PL0Formatter().format(other.text))
        let completedInput = await session.prepared(for: first)
        #expect(completedInput.lexed.tokens == completed.prepared.lexed.tokens)
        #expect(completedInput.lexingNanoseconds == completed.prepared.lexingNanoseconds)
        let projected = await session.parse(first)
        let repeated = await session.analyze(first)
        #expect(projected.root.id == completed.parse.root.id)
        #expect(repeated.parse.root.id == completed.parse.root.id)
        #expect(repeated.semantics.toolingIndex == completed.semantics.toolingIndex)
        let stillUnparsed = await session.prepared(for: other)
        #expect(stillUnparsed.lexingNanoseconds == unparsed.lexingNanoseconds)
    }

    @Test(arguments: ParserEngine.allCases)
    func legacyEditsUseTheCompletedBaselineAfterUnrelatedPreparation(_ engine: ParserEngine) async throws {
        let session = PL0LanguageSession(engine: engine)
        let before = IncrementalParsing.SourceSnapshot(
            text: "/*😀*/ const n=3; var x; begin x:=n; x:=x+1; x:=x+2 end.", revision: .init(1))
        _ = await session.analyze(before)
        let other = IncrementalParsing.SourceSnapshot(text: "var y; y:=9.", revision: .init(99))
        _ = await session.prepared(for: other)
        _ = try await session.format(other)
        let offset = (before.text as NSString).range(of: "+2").location + 1
        let change = try IncrementalParsing.SourceEdit(baseRevision: before.revision,
            range: .init(location: offset, length: 1), replacement: "20").applying(to: before)
        let warm = await session.analyze(PL0Language.SourceSnapshot(change))
        #expect(warm.prepared.change == change)
        #expect(warm.prepared.sourceSnapshot == change.after)
        #expect(warm.parse.metrics.incrementalLexing.incremental)
        #expect(warm.parse.metrics.incrementalParsing.incremental)
        #expect(warm.parse.metrics.incrementalParsing.reusedTokenCount > 0)
        #expect(warm.parse.metrics.incrementalParsing.reusedNodeCount == 0)
        #expect(warm.semantics.reuseMetrics.reusedReferenceCount > 0)
        let frontend = PL0Frontend(engine: engine)
        // Share lexical ownership: a cold re-lex has new revision-local token
        // IDs, while the warm snapshot intentionally retains unchanged IDs.
        let fresh = frontend.analyze(warm.prepared)
        #expect(warm.parse.syntaxTree == fresh.parse.syntaxTree)
        #expect(warm.parse.diagnostics == fresh.parse.diagnostics)
        #expect(warm.semantics.toolingIndex == fresh.semantics.toolingIndex)
        #expect(try PL0Compiler().compile(warm) == PL0Compiler().compile(fresh))
    }

    @Test func legacyHintSplittingSurrogatePairFallsBackToFreshAnalysis() async {
        let session = PL0LanguageSession()
        let before = IncrementalParsing.SourceSnapshot(
            text: "/*a*/ var x; begin x:=1 end.", revision: .init(1))
        _ = await session.analyze(before)
        let after = PL0Language.SourceSnapshot(
            version: 2, text: "/*😀*/ var x; begin x:=1 end.",
            edit: .init(baseVersion: 1, replacedRange: .init(location: 2, length: 1),
                        replacementLength: 1))
        let fallback = await session.analyze(after)
        let fresh = await PL0LanguageSession().analyze(after.canonical)
        #expect(fallback.prepared.change == nil)
        #expect(!fallback.prepared.lexMetrics.incremental)
        #expect(!fallback.semantics.reuseMetrics.incremental)
        #expect(fallback.parse.diagnostics == fresh.parse.diagnostics)
        #expect(fallback.parse.syntaxTree == fresh.parse.syntaxTree)
        #expect(fallback.semantics.toolingIndex == fresh.semantics.toolingIndex)
    }

}
