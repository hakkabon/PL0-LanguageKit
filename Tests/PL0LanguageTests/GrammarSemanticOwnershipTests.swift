import Foundation
import IncrementalParsing
import LL_Parsing
import Testing
@testable import PL0Language

@Suite("PL/0 grammar-session semantic ownership")
struct GrammarSemanticOwnershipTests {
    @Test(arguments: SessionAnalysisContractTests.fixtures)
    func grammarSessionCompletesEveryAvailability(
        _ fixture: SessionAnalysisContractTests.Fixture
    ) throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(
            text: fixture.source, revision: .init(7)))
        var session = PL0GrammarSession()
        let analysis = session.completedAnalysis(prepared)
        #expect(analysis.prepared.sourceSnapshot == prepared.sourceSnapshot)
        #expect(analysis.parse.syntaxAvailability == fixture.availability)
        #expect(analysis.semantics.revision == prepared.sourceSnapshot.revision)
        let fresh = PL0SemanticAnalyzer().analyze(prepared, parse: analysis.parse)
        #expect(analysis.semantics.toolingIndex == fresh.toolingIndex)
        #expect(analysis.semantics.diagnostics == fresh.diagnostics)

        // The production boundary is total; the existing experiment boundary
        // still throws lexical errors and exposes nil for unsupported syntax.
        var experiment = PL0GrammarSession()
        if !prepared.lexed.diagnostics.isEmpty {
            #expect(throws: PL0GrammarParserError.lexicalFailure) {
                try experiment.analyze(prepared)
            }
            #expect(analysis.parse.diagnostics == prepared.lexed.diagnostics)
        } else {
            let result = try experiment.analyze(prepared)
            #expect(result.completedAnalysis.parse.syntaxTree == analysis.parse.syntaxTree)
            #expect(result.completedAnalysis.parse.diagnostics == analysis.parse.diagnostics)
            #expect(result.completedAnalysis.semantics.toolingIndex == analysis.semantics.toolingIndex)
            #expect((result.analysis == nil) == (fixture.availability == .diagnosticsOnly))
            if fixture.availability == .partial {
                let partial = try #require(result.evidence.partialAnalysis)
                // Same operation, not a node-identity promise across edits.
                #expect(partial.parse.root.id == result.completedAnalysis.parse.root.id)
                #expect(partial.semantics.toolingIndex == result.completedAnalysis.semantics.toolingIndex)
            } else {
                #expect(result.evidence.partialAnalysis == nil)
            }
        }
        if fixture.availability == .diagnosticsOnly {
            #expect(analysis.semantics.symbols.isEmpty)
            #expect(analysis.semantics.references.isEmpty)
            #expect(analysis.semantics.scopes.isEmpty)
            #expect(analysis.semantics.semanticTokens.isEmpty)
        }
    }

    @Test func publicRecoveryAdaptersRetainPartialSyntaxAndBindings() throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(
            text: "/*😀*/\r\nvar x; begin x:=; x:=x+1 end.", revision: .init(8)))
        let parser = PL0GrammarParser()
        let syntax = try parser.recoverySyntax(prepared)
        let partial = try #require(syntax.partialParse)
        #expect(syntax.parse == nil && syntax.validatedTree == nil)
        let adapter = PL0GrammarSession.recoveryEvidence(syntax, prepared: prepared)
        let adapted = try #require(adapter.partialAnalysis)
        #expect(adapted.parse.root.id == partial.root.id)

        var native = LLParseSession()
        for evidence in [try parser.parseRecovering(prepared),
                         try parser.parseRecovering(prepared, session: &native)] {
            let analysis = try #require(evidence.partialAnalysis)
            #expect(!evidence.complete && evidence.parse == nil)
            #expect(analysis.parse.syntaxAvailability == .partial)
            #expect(analysis.parse.syntaxTree == partial.syntaxTree)
            #expect(analysis.parse.recovery == partial.recovery)
            #expect(analysis.semantics.toolingIndex == adapted.semantics.toolingIndex)
            #expect(analysis.semantics.diagnostics == adapted.semantics.diagnostics)
            #expect(!analysis.semantics.reuseMetrics.incremental)
            #expect(evidence.sourceMap == syntax.sourceMap)
        }
    }

    struct BrokenRevision: Sendable {
        let needle: String
        let replacement: String
        let availability: PL0SyntaxAvailability
    }
    static let brokenRevisions = [
        BrokenRevision(needle: "1", replacement: "", availability: .partial),
        BrokenRevision(needle: "1", replacement: "@", availability: .diagnosticsOnly),
        BrokenRevision(needle: "1; x:=x+2 end.", replacement: "", availability: .diagnosticsOnly),
    ]

    @Test(arguments: brokenRevisions)
    func incompleteAndFailedRevisionsCannotSeedBindingReuse(_ fixture: BrokenRevision) throws {
        let source = "var x; begin x:=1; x:=x+2 end."
        var snapshot = IncrementalParsing.SourceSnapshot(text: source)
        var tokenizer = PL0IncrementalTokenizer()
        var session = PL0GrammarSession()
        func prepare(_ snapshot: IncrementalParsing.SourceSnapshot,
                     change: SourceChange?) -> PL0PreparedFrontend {
            let lexical = tokenizer.tokenize(snapshot, change: change)
            return PL0PreparedFrontend(sourceSnapshot: snapshot, change: change,
                lexed: lexical.lexed, languageKit: .bundled,
                lexingNanoseconds: 0, lexMetrics: lexical.metrics)
        }
        _ = session.completedAnalysis(prepare(snapshot, change: nil))
        let range = (source as NSString).range(of: fixture.needle)
        let broken = try SourceEditBatch(baseRevision: snapshot.revision,
            resultRevision: .init(1), replacements: [.init(
                range: .init(location: range.location, length: range.length),
                replacement: fixture.replacement)]).applying(to: snapshot)
        snapshot = broken.after
        let brokenAnalysis = session.completedAnalysis(prepare(snapshot, change: broken))
        #expect(brokenAnalysis.parse.syntaxAvailability == fixture.availability)
        #expect(!brokenAnalysis.parse.diagnostics.isEmpty)
        #expect(!brokenAnalysis.semantics.reuseMetrics.incremental)
        let restored = try SourceEditBatch(baseRevision: snapshot.revision,
            resultRevision: .init(2), replacements: [.init(
                range: .init(location: range.location, length: fixture.replacement.utf16.count),
                replacement: fixture.needle)]).applying(to: snapshot)
        let prepared = prepare(restored.after, change: restored)
        #expect(prepared.lexMetrics.incremental)
        let analysis = session.completedAnalysis(prepared)
        #expect(analysis.parse.syntaxAvailability == .complete)
        #expect(analysis.parse.diagnostics.isEmpty)
        #expect(!analysis.semantics.reuseMetrics.incremental)
        #expect(analysis.semantics.reuseMetrics.reusedReferenceCount == 0)
        #expect(analysis.parse.metrics.incrementalParsing.reusedTokenCount == 0)
        let fresh = PL0Frontend().analyze(prepared)
        #expect(analysis.parse.syntaxTree == fresh.parse.syntaxTree)
        #expect(analysis.semantics.toolingIndex == fresh.semantics.toolingIndex)
        #expect(analysis.semantics.diagnostics == fresh.semantics.diagnostics)
    }
}
