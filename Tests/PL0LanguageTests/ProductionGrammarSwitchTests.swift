import Foundation
import IncrementalParsing
import LanguageTooling
import PL0Conformance
import PL0Experiments
import PL0Execution
import Testing
@testable import PL0Language

@Suite("Production grammar LL switchover")
struct ProductionGrammarSwitchTests {
    @Test(arguments: PL0ConformanceCorpus.accepted + PL0ConformanceCorpus.mutationSeeds)
    func ordinaryFrontendUsesGrammarOwnedSyntax(_ source: String) throws {
        let frontend = PL0Frontend()
        let prepared = frontend.prepare(IncrementalParsing.SourceSnapshot(text: source))
        let production = frontend.analyze(prepared)
        let oracle = PL0ReferenceFrontend().parse(prepared)
        #expect(frontend.engine == .grammarLL && ParserEngine.referenceLL == .grammarLL)
        #expect(production.parse.parser.id == "grammar-ll")
        #expect(production.parse.syntaxAvailability == .complete)
        #expect(production.parse.diagnostics.isEmpty)
        #expect(production.parse.syntaxTree == oracle.syntaxTree)
        let reference = PL0Analysis(prepared: prepared, parse: oracle,
            semantics: PL0SemanticAnalyzer().analyze(prepared, parse: oracle))
        #expect(production.semantics.diagnostics == reference.semantics.diagnostics)
        if reference.semantics.diagnostics.isEmpty {
            #expect(try PL0Compiler().compile(production) == PL0Compiler().compile(reference))
        } else {
            #expect(throws: PL0CompilationError.self) { try PL0Compiler().compile(production) }
        }
    }

    @Test(arguments: RecoveryAcceptanceCorpus.abstentions)
    func totalSessionEnvelopeNeverFabricatesSemanticServices(_ example: RecoveryAcceptanceCorpus.Abstention) async throws {
        let session = PL0LanguageSession()
        _ = await session.analyze(IncrementalParsing.SourceSnapshot(text: "var previous; previous:=1."))
        let snapshot = IncrementalParsing.SourceSnapshot(text: example.source, revision: .init(1))
        let result = await session.analyze(snapshot)
        #expect(result.parse.syntaxAvailability == .diagnosticsOnly)
        #expect(!result.parse.diagnostics.isEmpty && result.parse.recoveryActions.isEmpty)
        #expect(result.parse.losslessTokens.map(\.lexeme).joined() == snapshot.text)
        #expect(result.parse.root.outline().contains("UnavailableSyntax"))
        #expect(result.semantics.symbols.isEmpty && result.semantics.references.isEmpty)
        #expect(result.semantics.scopes.isEmpty && result.semantics.toolingIndex.visibleSymbols(at: 0).isEmpty)
        #expect(throws: PL0CompilationError.self) { try PL0Compiler().compile(result) }
        #expect(throws: PL0FormatterError.self) { try PL0Formatter().format(snapshot.text) }
        let restored = await session.analyze(IncrementalParsing.SourceSnapshot(text: "var fresh; fresh:=2.", revision: .init(2)))
        #expect(restored.parse.syntaxAvailability == .complete && restored.parse.diagnostics.isEmpty)
        #expect(restored.semantics.symbols.map(\.name) == ["fresh"])
    }

    @Test(arguments: ParserEngine.allCases)
    func supplementaryEnginesShareCanonicalPartialSyntax(_ engine: ParserEngine) async throws {
        let source = IncrementalParsing.SourceSnapshot(text: "var x; begin x:=; x:=2 end.")
        let result = await PL0LanguageSession(engine: engine).analyze(source)
        let grammar = PL0Frontend().analyze(PL0Frontend().prepare(source))
        #expect(result.parse.syntaxAvailability == .partial)
        #expect(result.parse.syntaxTree == grammar.parse.syntaxTree)
        #expect(result.semantics.symbols == grammar.semantics.symbols)
        #expect(result.semantics.references == grammar.semantics.references)
        #expect(throws: PL0CompilationError.self) { try PL0Compiler().compile(result) }
    }

    @Test func ordinarySessionRetainsNativeWorkWithoutClaimingNodeIdentity() async throws {
        let original = IncrementalParsing.SourceSnapshot(text: "var x; begin x:=1; x:=2; x:=3 end.")
        let session = PL0LanguageSession()
        _ = await session.analyze(original)
        let offset = (original.text as NSString).range(of: "2").location
        let change = try IncrementalParsing.SourceEdit(baseRevision: original.revision,
            range: .init(location: offset, length: 1), replacement: "20").applying(to: original)
        let warm = await session.analyze(change.after, change: change)
        let fresh = PL0Frontend().analyze(PL0Frontend().prepare(change.after))
        #expect(warm.parse.syntaxTree == fresh.parse.syntaxTree)
        #expect(warm.parse.metrics.incrementalParsing.incremental)
        #expect(warm.parse.metrics.incrementalParsing.reusedTokenCount > 0)
        #expect(warm.parse.metrics.incrementalParsing.reusedNodeCount == 0)
        #expect(warm.parse.metrics.incrementalParsing.parsedNodeCount == warm.parse.root.nodeCount)
        #expect(warm.semantics.reuseMetrics.reusedReferenceCount > 0)
        #expect(warm.semantics.references.map(\.range) == fresh.semantics.references.map(\.range))
    }

    @Test(arguments: ["var x;begin x:=1.", "var x; if x<1 x:=2.",
                       "var x; while x<1 x:=2.", "var x;x:=(1+2.", "var x;x:=1",
                       "/*😀*/\r\nvar x;begin x:=1."])
    func finiteRepairsAreUsableWithoutNeighborTokenMerging(_ source: String) async throws {
        let provider = PL0ProviderSession()
        let snapshot = IncrementalParsing.SourceSnapshot(text: source)
        let broken = try await provider.analyze(snapshot, change: nil)
        let repair = try #require(broken.recoveryEdits.first)
        #expect(broken.recoveryEdits.count == 1)
        let replacement = try #require(PL0Provider.recoveryReplacement(for: repair.action))
        let change = try IncrementalParsing.SourceEdit(baseRevision: snapshot.revision,
            range: repair.range, replacement: replacement).applying(to: snapshot)
        let fixed = try await provider.analyze(change.after, change: change)
        #expect(fixed.diagnostics.isEmpty && fixed.recoveryEdits.isEmpty)
        #expect(PL0Provider.recoveryReplacement(for: .insert(terminal: "identifier", atUTF16Offset: 0)) == nil)
        #expect(PL0Provider.recoveryReplacement(for: .insert(terminal: "'number'", atUTF16Offset: 0)) == nil)
    }

    @Test func missingValueAtEOFIsExplicitUntilAuthoredSyntaxRestoresServices() async throws {
        let session = PL0LanguageSession()
        let broken = await session.analyze(IncrementalParsing.SourceSnapshot(text: "var x; begin x:=   "))
        #expect(broken.parse.syntaxAvailability == .diagnosticsOnly)
        #expect(!broken.parse.diagnostics.isEmpty && broken.semantics.symbols.isEmpty)
        #expect(throws: PL0CompilationError.self) { try PL0Compiler().compile(broken) }
        let fixed = await session.analyze(IncrementalParsing.SourceSnapshot(text: "var x; begin x:=1 end.", revision: .init(1)))
        #expect(fixed.parse.diagnostics.isEmpty && fixed.semantics.symbols.map(\.name) == ["x"])
    }

    @Test func grammarChangesControlTheDefaultFrontend() throws {
        let source = PL0LanguageKit.bundled.artifact.source.replacingOccurrences(of: "| CALL IDENTIFIER\n", with: "")
        let kit = try PL0LanguageKit.compile(source: source, revision: 2)
        let prepared = PL0Frontend(languageKit: kit).prepare(IncrementalParsing.SourceSnapshot(text: "procedure p;; call p."))
        #expect(PL0ReferenceFrontend(languageKit: kit).parse(prepared).diagnostics.isEmpty)
        let result = PL0Frontend(languageKit: kit).analyze(prepared)
        #expect(!result.parse.diagnostics.isEmpty)
        #expect(result.parse.grammarArtifact == kit.artifact.grammarIdentity)
        #expect(throws: PL0CompilationError.self) { try PL0Compiler(frontend: .init(languageKit: kit)).compile(result) }
    }
}
