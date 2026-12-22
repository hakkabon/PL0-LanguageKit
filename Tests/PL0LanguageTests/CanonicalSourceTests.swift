import Foundation
import PL0Execution
import IncrementalParsing
import Testing
@testable import PL0Language

@Suite("Canonical PL/0 source contracts")
struct CanonicalSourceTests {
    @Test(arguments: ParserEngine.allCases)
    func batchesRetainTheirExactTransition(engine: ParserEngine) async throws {
        let before = IncrementalParsing.SourceSnapshot(text: "/*😀*/\r\nvar x; begin x := 1; x := 2 end.", revision: .init(1))
        let text = before.text as NSString
        let change = try SourceEditBatch(baseRevision: before.revision, replacements: [
            .init(range: .init(location: text.range(of: "1").location, length: 1), replacement: "3"),
            .init(range: .init(location: text.range(of: "2").location, length: 1), replacement: "4")
        ]).applying(to: before)
        let session = PL0LanguageSession(engine: engine)
        _ = await session.analyze(before)
        let warm = await session.analyze(change.after, change: change)
        let fresh = tryFresh(change.after, engine: engine)
        #expect(warm.prepared.sourceSnapshot == change.after)
        #expect(warm.prepared.change == change)
        #expect(warm.prepared.snapshot.edit == nil)
        #expect(warm.parse.revision == change.after.revision)
        #expect(warm.semantics.revision == change.after.revision)
        #expect(warm.parse.syntaxTree == fresh.parse.syntaxTree)
        #expect(warm.parse.diagnostics == fresh.parse.diagnostics)
        #expect(warm.parse.recovery == fresh.parse.recovery)
        let repeated = await session.analyze(change.after)
        #expect(repeated.parse.root.id == warm.parse.root.id)
    }

    @Test func sameRevisionDifferentTextCannotHitTheCache() async {
        let session = PL0LanguageSession()
        _ = await session.analyze(IncrementalParsing.SourceSnapshot(text: "var x; x := 1.", revision: .init(4)))
        let next = IncrementalParsing.SourceSnapshot(text: "var y; y := 2.", revision: .init(4))
        let changed = await session.analyze(next)
        #expect(changed.prepared.sourceSnapshot == next)
        #expect(changed.semantics.symbols.map(\.name) == ["y"])
        #expect(!changed.parse.metrics.incrementalLexing.incremental)
    }

    @Test func staleLegacyHintsFallBackWithoutLosingSource() async {
        let session = PL0LanguageSession()
        _ = await session.analyze(PL0Language.SourceSnapshot(version: 1, text: "var x; x := 1."))
        let snapshot = PL0Language.SourceSnapshot(version: 3, text: "var x; x := 2.",
            edit: .init(baseVersion: 0, replacedRange: .init(location: 12, length: 1), replacementLength: 1))
        let analysis = await session.analyze(snapshot)
        #expect(analysis.prepared.sourceSnapshot == snapshot.canonical)
        #expect(analysis.prepared.change == nil)
        #expect(!analysis.parse.metrics.incrementalLexing.incremental)
        #expect(analysis.parse.syntaxTree == tryFresh(snapshot.canonical).parse.syntaxTree)
    }

    @Test func legacyAndModernChangesUseTheSameCanonicalPath() async throws {
        let source = "var x; x := 1."
        let before = IncrementalParsing.SourceSnapshot(text: source, revision: .init(1))
        let offset = (source as NSString).range(of: "1").location
        let change = try IncrementalParsing.SourceEdit(baseRevision: before.revision,
            range: .init(location: offset, length: 1), replacement: "20").applying(to: before)
        let legacy = PL0LanguageSession()
        let modern = PL0LanguageSession()
        _ = await legacy.parse(PL0Language.SourceSnapshot(before))
        _ = await modern.parse(before)
        let oldAPI = await legacy.analyze(PL0Language.SourceSnapshot(change))
        let newAPI = await modern.analyze(change.after, change: change)
        #expect(oldAPI.prepared.change == change)
        #expect(oldAPI.parse.syntaxTree == newAPI.parse.syntaxTree)
        #expect(oldAPI.parse.metrics.incrementalLexing.incremental == newAPI.parse.metrics.incrementalLexing.incremental)
        let formatted = try await modern.format(change.after)
        #expect(!formatted.isEmpty)
    }

    @Test func preparationCannotPoisonCachedAnalysis() async {
        let session = PL0LanguageSession()
        let first = IncrementalParsing.SourceSnapshot(text: "var x; x := 1.", revision: .init(1))
        let other = IncrementalParsing.SourceSnapshot(text: "var y; y := 2.", revision: .init(2))
        let completed = await session.analyze(first)
        _ = await session.prepared(for: other)
        let again = await session.analyze(first)
        #expect(again.prepared.sourceSnapshot == first)
        // Same completed request, not a node-identity guarantee across edits.
        #expect(again.parse.root.id == completed.parse.root.id)
        #expect(again.semantics.symbols.map(\.name) == ["x"])
    }

    @Test func malformedLegacyRangesUseFullSnapshots() async {
        for offset in [3, 10_000] {
            let session = PL0LanguageSession()
            _ = await session.parse(PL0Language.SourceSnapshot(version: 1, text: "/*😀*/ var x; x := 1."))
            let next = PL0Language.SourceSnapshot(version: 2, text: "/*😀*/ var x; x := 2.",
                edit: .init(baseVersion: 1, replacedRange: .init(location: offset, length: 1), replacementLength: 1))
            let result = await session.analyze(next)
            #expect(result.prepared.sourceSnapshot == next.canonical)
            #expect(result.prepared.change == nil)
            #expect(!result.parse.metrics.incrementalLexing.incremental)
            #expect(result.parse.syntaxTree == tryFresh(next.canonical).parse.syntaxTree)
        }
    }

    @Test func executionAcceptsCanonicalSnapshots() async throws {
        let snapshot = IncrementalParsing.SourceSnapshot(text: "var x; x := 1.", revision: .init(9))
        _ = try PL0Compiler().compile(snapshot)
        let artifacts = try await PL0LanguageSession().compileArtifacts(snapshot)
        #expect(artifacts.analysis.prepared.sourceSnapshot == snapshot)
        #expect(artifacts.analysis.semantics.revision == snapshot.revision)
    }

    @Test func explicitRevisionJumpsPreserveValidatedChanges() async throws {
        let before = IncrementalParsing.SourceSnapshot(text: "var x; x := 1.", revision: .init(1))
        let offset = (before.text as NSString).range(of: "1").location
        let change = try SourceEditBatch(baseRevision: before.revision, resultRevision: .init(9),
            replacements: [.init(range: .init(location: offset, length: 1), replacement: "2")]).applying(to: before)
        let session = PL0LanguageSession()
        _ = await session.analyze(before)
        let result = await session.analyze(change.after, change: change)
        #expect(result.prepared.change == change)
        #expect(result.parse.revision == SourceRevision(9))
        #expect(result.parse.syntaxTree == tryFresh(change.after).parse.syntaxTree)
    }

    private func tryFresh(_ snapshot: IncrementalParsing.SourceSnapshot,
                          engine: ParserEngine = .referenceLL) -> PL0Analysis {
        let frontend = PL0Frontend(engine: engine)
        let prepared = frontend.prepare(snapshot)
        let parse = frontend.parse(prepared)
        return .init(prepared: prepared, parse: parse,
            semantics: PL0SemanticAnalyzer().analyze(prepared, parse: parse))
    }
}
