import Foundation
import IncrementalParsing
import LanguageTooling
import PL0Conformance
import PL0Experiments
import PL0Execution
import Testing
@testable import PL0Language

@Suite("Grammar LL provider adoption trial", .serialized)
struct GrammarProviderTrialTests {
    @Test func validOpeningUsesTheExistingCommandsAndProjection() async throws {
        let source = "const n=3; var x; procedure p; x:=n; begin x:=0; call p end."
        let snapshot = IncrementalParsing.SourceSnapshot(text: source, revision: .init(10))
        let candidate = makeGrammarLLProviderSession(documentURI: "file:///trial.pl0")
        let reference = makeReferenceProviderSession(documentURI: "file:///trial.pl0")
        let actual = try await candidate.analyze(snapshot, change: nil)
        let expected = try await reference.analyze(snapshot, change: nil)
        #expect(await candidate.analysisState == .complete)
        #expect(actual.tokens == expected.tokens && actual.diagnostics == expected.diagnostics)
        #expect(actual.recoveryEdits.isEmpty)
        let position = SourceLineMap(source).position(of: (source as NSString).range(of: "x:=0").location)
        #expect(try await candidate.definition(at: position) == reference.definition(at: position))
        #expect(try await candidate.hover(at: position) == reference.hover(at: position))
        #expect(try await candidate.references(at: position) == reference.references(at: position))
        #expect(try await candidate.completions(at: position) == reference.completions(at: position))
        #expect(try await candidate.prepareRename(at: position) == reference.prepareRename(at: position))
        #expect(try await candidate.rename(at: position, to: "value") == reference.rename(at: position, to: "value"))
        #expect(try await candidate.semanticTokens() == reference.semanticTokens())
        #expect(try await candidate.format(snapshot) == reference.format(snapshot))
    }

    @Test(arguments: RecoveryAcceptanceCorpus.partial + RecoveryAcceptanceCorpus.differing)
    func namedRecoveryServicesReachProvider(_ example: RecoveryAcceptanceCorpus.Analyzable) async throws {
        let provider = makeGrammarLLProviderSession()
        let snapshot = IncrementalParsing.SourceSnapshot(text: example.source, revision: .init(1))
        let published = try await provider.analyze(snapshot, change: nil)
        let prepared = PL0Frontend().prepare(snapshot)
        let expected = try PL0GrammarCSTTrial().parseRecovering(prepared)
        let analysis = try #require(expected.parse.map {
            PL0Analysis(prepared: prepared, parse: $0,
                        semantics: PL0SemanticAnalyzer().analyze(prepared, parse: $0))
        } ?? expected.partialAnalysis)
        #expect(await provider.analysisState == (expected.complete ? .complete : .partial))
        #expect(!published.diagnostics.isEmpty)
        #expect(published.diagnostics.allSatisfy { $0.range.upperBound <= snapshot.utf16Count })
        #expect(published.operations.map(\.operation) == ["lexing", "parsing", "semantics"])
        #expect(published.recoveryEdits.count == analysis.parse.recovery.events.count)
        for reference in analysis.semantics.references {
            let symbol = try #require(analysis.semantics.symbols.first { $0.id == reference.symbolID })
            let position = SourceLineMap(snapshot.text).position(of: reference.range.location)
            #expect(try await provider.definition(at: position)?.range == SourceLineMap(snapshot.text).toolingRange(symbol.declarationRange))
        }
        #expect(try await !provider.semanticTokens().data.isEmpty)
        await #expect(throws: (any Error).self) { try await provider.format(snapshot) }
        #expect(throws: PL0CompilationError.self) { try PL0Compiler().compile(analysis) }
    }

    @Test(arguments: RecoveryAcceptanceCorpus.abstentions)
    func unsupportedRecoveryClearsEverySemanticCommand(_ example: RecoveryAcceptanceCorpus.Abstention) async throws {
        let provider = makeGrammarLLProviderSession()
        _ = try await provider.analyze(.init(text: "var stale; stale:=1."), change: nil)
        let snapshot = IncrementalParsing.SourceSnapshot(text: example.source, revision: .init(1))
        let result = try await provider.analyze(snapshot, change: nil)
        #expect(await provider.analysisState == .diagnosticsOnly)
        #expect(!result.diagnostics.isEmpty)
        #expect(result.diagnostics.allSatisfy { $0.range.upperBound <= snapshot.utf16Count })
        #expect(result.recoveryEdits.isEmpty) // Unvalidated panic edits are not fixes.
        #expect(result.operations.map(\.operation) == ["lexing", "parsing"])
        #expect(!result.tokens.contains { $0.classification.hasPrefix("symbol.") })
        let lexical = try await provider.semanticTokens()
        #expect(lexical.resultID.hasPrefix("pl0:1:"))
        try await expectUnavailable(provider)
        await #expect(throws: (any Error).self) { try await provider.format(snapshot) }
    }

    @Test(arguments: RecoveryAcceptanceCorpus.exceptionalSources.sorted())
    func breakRepairAndFreshProviderAgree(_ source: String) async throws {
        let deletion = try #require(RecoveryAcceptanceCorpus.deletionProducing(source))
        let original = IncrementalParsing.SourceSnapshot(text: deletion.seed)
        let provider = makeGrammarLLProviderSession()
        _ = try await provider.analyze(original, change: nil)
        let broken = try IncrementalParsing.SourceEditBatch(baseRevision: original.revision,
            resultRevision: .init(1), replacements: [.init(range: deletion.range, replacement: "")]).applying(to: original)
        let warm = try await provider.analyze(broken.after, change: broken)
        let freshProvider = makeGrammarLLProviderSession()
        let fresh = try await freshProvider.analyze(broken.after, change: nil)
        #expect(warm.tokens == fresh.tokens)
        #expect(warm.diagnostics == fresh.diagnostics && warm.recoveryEdits == fresh.recoveryEdits)
        #expect(await provider.analysisState == freshProvider.analysisState)
        let removed = (original.text as NSString).substring(with: NSRange(location: deletion.range.location, length: deletion.range.length))
        let restored = try IncrementalParsing.SourceEditBatch(baseRevision: broken.after.revision,
            resultRevision: .init(2), replacements: [.init(range: .init(location: deletion.range.location, length: 0), replacement: removed)]).applying(to: broken.after)
        let result = try await provider.analyze(restored.after, change: restored)
        #expect(await provider.analysisState == .complete)
        #expect(result.diagnostics.isEmpty)
        #expect(result.evidence(for: "parsing")?.strategy == .full)
        let firstName = PL0Frontend().prepare(restored.after).lexed.tokens.first { $0.kind == .identifier }
        let completions = try await provider.completions(at: SourceLineMap(restored.after.text).position(of: firstName?.range.location ?? 0))
        #expect(completions.contains { $0.label == (firstName?.lexeme ?? "begin") })
    }

    @Test func lexicalFailureResetAndPasteCannotKeepStaleBindings() async throws {
        let provider = makeGrammarLLProviderSession()
        _ = try await provider.analyze(.init(text: "var stale; stale:=1."), change: nil)
        let broken = try await provider.analyze(.init(text: "var other; other:=@.", revision: .init(1)), change: nil)
        #expect(await provider.analysisState == .diagnosticsOnly)
        #expect(!broken.diagnostics.isEmpty && broken.recoveryEdits.isEmpty)
        #expect(broken.operations.map(\.operation) == ["lexing"])
        #expect(broken.tokens.contains { $0.classification == "keyword" })
        try await expectUnavailable(provider)
        // Same revision, different content: no revision-only cache identity.
        let pasted = IncrementalParsing.SourceSnapshot(text: "var fresh; fresh:=2.", revision: .init(1))
        let result = try await provider.analyze(pasted, change: nil)
        #expect(result.diagnostics.isEmpty)
        let items = try await provider.completions(at: .init(line: 0, character: 15))
        #expect(items.contains { $0.label == "fresh" } && !items.contains { $0.label == "stale" })
        await provider.reset()
        #expect(await provider.analysisState == nil)
        try await expectUnavailable(provider)
        await #expect(throws: LanguageToolingError.documentNotAnalyzed) { try await provider.semanticTokens() }
        let reopened = try await provider.analyze(pasted, change: nil)
        #expect(reopened.diagnostics.isEmpty)
        #expect(reopened.evidence(for: "parsing")?.strategy == .full)
    }

    @Test func validEditsRetainNativeAndSemanticReuse() async throws {
        let provider = makeGrammarLLProviderSession()
        let original = IncrementalParsing.SourceSnapshot(text: "const n=3; var x; begin x:=n; x:=x+1; x:=x+2 end.")
        _ = try await provider.analyze(original, change: nil)
        let offset = (original.text as NSString).range(of: "+2").location + 1
        let change = try IncrementalParsing.SourceEdit(baseRevision: original.revision,
            range: .init(location: offset, length: 1), replacement: "4").applying(to: original)
        let result = try await provider.analyze(change.after, change: change)
        #expect(result.diagnostics.isEmpty)
        #expect(result.evidence(for: "lexing")?.strategy == .incremental)
        #expect(result.evidence(for: "parsing")?.strategy == .incremental)
        #expect(result.evidence(for: "semantics")?.strategy == .incremental)
    }

    @Test func providerRepairCanBeAppliedAndReanalyzed() async throws {
        let provider = makeGrammarLLProviderSession()
        let snapshot = IncrementalParsing.SourceSnapshot(text: "var x begin x:=1 end.")
        let diagnosed = try await provider.analyze(snapshot, change: nil)
        let repair = try #require(diagnosed.recoveryEdits.first)
        #expect(diagnosed.recoveryEdits.count == 1 && !diagnosed.diagnostics.isEmpty)
        #expect(repair.action == .replace(terminal: "'semicolon'", range: .init(location: 6, length: 0), with: ";"))
        let replacement = try #require(PL0Provider.recoveryReplacement(for: repair.action))
        let change = try IncrementalParsing.SourceEdit(baseRevision: snapshot.revision,
            range: repair.range, replacement: replacement).applying(to: snapshot)
        let repaired = try await provider.analyze(change.after, change: change)
        #expect(repaired.diagnostics.isEmpty && repaired.recoveryEdits.isEmpty)
        #expect(await provider.analysisState == .complete)
        let position = SourceLineMap(change.after.text).position(of: (change.after.text as NSString).range(of: "x:=1").location)
        #expect(try await provider.definition(at: position)?.range.start.character == 4)
    }

    @Test func changedGrammarHasNoReferenceFallback() async throws {
        let kit = try PL0LanguageKit.compile(source: PL0LanguageKit.bundled.artifact.source.replacingOccurrences(of: "| CALL IDENTIFIER\n", with: ""), revision: 2)
        let provider = makeGrammarLLProviderSession(languageKit: kit)
        let source = IncrementalParsing.SourceSnapshot(text: "procedure p; ; call p.")
        #expect(PL0ReferenceFrontend().parse(source).diagnostics.isEmpty)
        let actual = try await provider.analyze(source, change: nil)
        #expect(!actual.diagnostics.isEmpty)
        #expect(actual.artifact == kit.artifact.incrementalIdentity)
    }

    @Test func projectionFailureClearsCommandsInsteadOfKeepingTheOldDocument() async throws {
        let grammar = PL0LanguageKit.bundled.artifact.source.replacingOccurrences(
            of: "| CALL IDENTIFIER\n", with: "| CALL IDENTIFIER LPAREN RPAREN\n")
        let provider = makeGrammarLLProviderSession(languageKit: try PL0LanguageKit.compile(source: grammar))
        _ = try await provider.analyze(.init(text: "var old; old:=1."), change: nil)
        let failed = try await provider.analyze(.init(text: "call p().", revision: .init(1)), change: nil)
        #expect(!failed.diagnostics.isEmpty && failed.recoveryEdits.isEmpty)
        #expect(await provider.analysisState == .diagnosticsOnly)
        try await expectUnavailable(provider)
        #expect(try await !provider.semanticTokens().data.isEmpty)
    }

    @Test(arguments: [false, true])
    func suspendedOldAnalysisCannotReplaceNewState(reset: Bool) async throws {
        let backend = DeferredProviderBackend()
        let provider = PL0ProviderSession(backend: backend)
        let old = Task { try await provider.analyze(.init(text: "var old; old:=1."), change: nil) }
        await backend.waitUntilSuspended()
        if reset {
            await provider.reset()
        } else {
            _ = try await provider.analyze(.init(text: "var fresh; fresh:=2.", revision: .init(1)), change: nil)
            await backend.release()
        }
        await #expect(throws: CancellationError.self) { try await old.value }
        if reset {
            #expect(await provider.analysisState == nil)
            try await expectUnavailable(provider)
        } else {
            let items = try await provider.completions(at: .init(line: 0, character: 15))
            #expect(items.contains { $0.label == "fresh" } && !items.contains { $0.label == "old" })
        }
    }

    @Test(arguments: ParserEngine.allCases)
    func availabilityGuardsCarriedFactsAndPreservesCanonicalEvidence(_ engine: ParserEngine) async throws {
        let snapshot = IncrementalParsing.SourceSnapshot(text: "var value; value:=unknown.", revision: .init(8))
        let frontend = PL0Frontend(engine: engine)
        let original = frontend.analyze(frontend.prepare(snapshot))
        #expect(!original.semantics.symbols.isEmpty && !original.semantics.diagnostics.isEmpty)
        let diagnostic = PL0Language.ParseDiagnostic(severity: .error,
            message: "Syntax unavailable", range: .zero)
        let parse = original.parse
        // Deliberately retain semantic facts and a repair in an unavailable
        // result. The provider must honor availability independently of whether
        // those fields are empty; wrapper removal must not leak stale services.
        let unavailable = PL0Analysis(prepared: original.prepared,
            parse: PL0ParseResult(version: parse.version, parser: parse.parser,
                grammarArtifact: parse.grammarArtifact, tokens: parse.tokens,
                losslessTokens: parse.losslessTokens, syntaxTree: parse.syntaxTree,
                diagnostics: [diagnostic], recovery: .init(
                    actions: [.insert(kind: .semicolon, at: 0)], expectations: [], diagnostics: [diagnostic]),
                metrics: parse.metrics, algorithmArtifact: parse.algorithmArtifact,
                syntaxAvailability: .diagnosticsOnly), semantics: original.semantics)
        let provider = PL0ProviderSession(backend: FixedAnalysisBackend(unavailable))
        let published = try await provider.analyze(snapshot, change: nil)
        #expect(await provider.analysisState == .diagnosticsOnly)
        #expect(published.revision == snapshot.revision)
        #expect(published.diagnostics.map(\.message) == ["Syntax unavailable"])
        #expect(published.recoveryEdits.isEmpty)
        #expect(published.operations.map(\.operation) == ["lexing", "parsing"])
        #expect(published.evidence(for: "parsing") == parse.metrics.incrementalParsing.incrementalEvidence(
            totalTokenCount: max(0, parse.tokens.count - 1)))
        #expect(published.tokens.contains { $0.classification == "keyword" })
        #expect(!published.tokens.contains { $0.classification.hasPrefix("symbol.") })
        #expect(published.tokens.allSatisfy { $0.modifiers.isEmpty })
        let encoded = try await provider.semanticTokens()
        #expect(encoded.data == SemanticTokenEncoder.encode(published.tokens, source: snapshot.text, resultID: encoded.resultID).data)
        try await expectUnavailable(provider)
        await provider.reset()
        #expect(await provider.analysisState == nil)
        await #expect(throws: LanguageToolingError.documentNotAnalyzed) { try await provider.semanticTokens() }
    }

    @Test func backendResultForAnotherSnapshotCannotInstallCommands() async throws {
        let frontend = PL0Frontend()
        let first = IncrementalParsing.SourceSnapshot(text: "var old; old:=1.", revision: .init(1))
        let analysis = frontend.analyze(frontend.prepare(first))
        let provider = PL0ProviderSession(backend: FixedAnalysisBackend(analysis))
        _ = try await provider.analyze(first, change: nil)
        let other = IncrementalParsing.SourceSnapshot(text: "var fresh; fresh:=2.", revision: first.revision)
        await #expect(throws: LanguageProviderError.inconsistentChange) {
            try await provider.analyze(other, change: nil)
        }
        #expect(await provider.analysisState == nil)
        try await expectUnavailable(provider)
        await #expect(throws: LanguageToolingError.documentNotAnalyzed) { try await provider.semanticTokens() }
    }

    private func expectUnavailable(_ provider: PL0ProviderSession) async throws {
        let position = ToolingPosition(line: 0, character: 0)
        await #expect(throws: LanguageToolingError.documentNotAnalyzed) { try await provider.completions(at: position) }
        await #expect(throws: LanguageToolingError.documentNotAnalyzed) { try await provider.definition(at: position) }
        await #expect(throws: LanguageToolingError.documentNotAnalyzed) { try await provider.hover(at: position) }
        await #expect(throws: LanguageToolingError.documentNotAnalyzed) { try await provider.references(at: position) }
        await #expect(throws: LanguageToolingError.documentNotAnalyzed) { try await provider.prepareRename(at: position) }
        await #expect(throws: LanguageToolingError.documentNotAnalyzed) { try await provider.rename(at: position, to: "newName") }
    }

}

/// A deterministic suspension point tests actor reentrancy without sleeps or
/// timing assumptions. Recognition here is only a test fixture, not a fallback.
private actor DeferredProviderBackend: PL0ProviderBackend {
    private var pending: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?

    func providerAnalyze(_ snapshot: IncrementalParsing.SourceSnapshot,
                         change: IncrementalParsing.SourceChange?) async throws -> PL0Analysis {
        if snapshot.revision.rawValue == 0 {
            await withCheckedContinuation { continuation in
                pending = continuation
                started?.resume()
                started = nil
            }
        }
        let frontend = PL0Frontend()
        return frontend.analyze(frontend.prepare(snapshot))
    }
    func waitUntilSuspended() async {
        if pending != nil { return }
        await withCheckedContinuation { started = $0 }
    }
    func release() {
        pending?.resume()
        pending = nil
    }
    func reset() { release() }
    func providerFormat(_ snapshot: IncrementalParsing.SourceSnapshot) throws -> String {
        throw LanguageToolingError.documentNotAnalyzed
    }
}

/// Inject one existing analysis to verify projection policy without another
/// parser or binder invocation in the backend or provider command methods.
private actor FixedAnalysisBackend: PL0ProviderBackend {
    private let analysis: PL0Analysis
    init(_ analysis: PL0Analysis) { self.analysis = analysis }
    func providerAnalyze(_ snapshot: IncrementalParsing.SourceSnapshot,
                         change: IncrementalParsing.SourceChange?) -> PL0Analysis { analysis }
    func providerFormat(_ snapshot: IncrementalParsing.SourceSnapshot) throws -> String {
        throw LanguageToolingError.documentNotAnalyzed
    }
    func reset() {}
}
