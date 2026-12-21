import Foundation
import IncrementalParsing
import PL0Conformance
import PL0Experiments
import PL0Execution
import Testing
@testable import PL0Language

struct GrammarCSTSessionTests {
    @Test func nativeRulesAndSemanticBindingsSurviveValidEdits() throws {
        var session = PL0GrammarCSTSession()
        var tokenizer = PL0IncrementalTokenizer()
        var snapshot = IncrementalParsing.SourceSnapshot(text: "const n=3; var x,y; procedure p; var x; begin x:=n; y:=x end; begin x:=0; call p; y:=x end.")
        _ = try verify(&session, prepare(snapshot, change: nil, tokenizer: &tokenizer))
        var nativeReuse = 0
        var semanticReuse = 0
        var invalidations = 0
        for (needle, replacement) in [("n=3", "n=4"), ("var x; begin", "var z; begin"),
                                      ("var z; begin", "var x; begin"), ("const", "/*😀*/\r\nconst"),
                                      ("x:=0", "x:=12"), ("procedure p", "procedure q"),
                                      ("procedure q", "procedure p")] {
            let change = try edit(snapshot, needle: needle, replacement: replacement)
            snapshot = change.after
            let result = try verify(&session, prepare(snapshot, change: change, tokenizer: &tokenizer))
            nativeReuse += result.evidence.nativeReuse?.reusedRules ?? 0
            semanticReuse += result.analysis?.semantics.reuseMetrics.reusedReferenceCount ?? 0
            invalidations += result.analysis?.semantics.reuseMetrics.dependencyInvalidationCount ?? 0
        }
        #expect(nativeReuse > 0 && semanticReuse > 0 && invalidations > 0)
        print("Native LL edit parity: \(nativeReuse) reused rules, \(semanticReuse) reused bindings, \(invalidations) dependency invalidations")
        session.reset()
        let reset = try verify(&session, prepare(snapshot, change: nil, tokenizer: &tokenizer))
        #expect(reset.evidence.nativeReuse?.reusedRules == 0)
    }

    @Test(arguments: RecoveryAcceptanceCorpus.exceptionalSources.sorted())
    func everyAcceptanceCaseMatchesFreshAcrossBreakAndRepair(_ text: String) throws {
        // Find the original corpus edit, not a guessed repair or parser result.
        let deletion = try #require(deletionProducing(text))
        var session = PL0GrammarCSTSession()
        var tokenizer = PL0IncrementalTokenizer()
        let initial = IncrementalParsing.SourceSnapshot(text: deletion.seed)
        _ = try verify(&session, prepare(initial, change: nil, tokenizer: &tokenizer))
        let broken = try IncrementalParsing.SourceEditBatch(baseRevision: initial.revision,
            resultRevision: .init(1), replacements: [.init(range: deletion.range, replacement: "")]).applying(to: initial)
        let result = try verify(&session, prepare(broken.after, change: broken, tokenizer: &tokenizer))
        #expect(!result.evidence.recovery.diagnostics.isEmpty)
        let removed = (initial.text as NSString).substring(with: NSRange(location: deletion.range.location, length: deletion.range.length))
        let repaired = try IncrementalParsing.SourceEditBatch(baseRevision: broken.after.revision,
            resultRevision: .init(2), replacements: [.init(range: .init(location: deletion.range.location, length: 0), replacement: removed)]).applying(to: broken.after)
        let restored = try verify(&session, prepare(repaired.after, change: repaired, tokenizer: &tokenizer))
        #expect(restored.evidence.complete)
        // Recovery-dependent completions never seed the next revision, even
        // when an independent accepted region was reused before the error.
        #expect(restored.evidence.nativeReuse?.reusedRules == 0)
    }

    @Test func lexicalFailuresResetNativeStateAndSameRevisionTextIsNotACacheKey() throws {
        var session = PL0GrammarCSTSession()
        let frontend = PL0Frontend()
        _ = try verify(&session, frontend.prepare(IncrementalParsing.SourceSnapshot(text: "var x; x:=1.")))
        let bad = frontend.prepare(IncrementalParsing.SourceSnapshot(text: "var x; x:=@."))
        #expect(throws: PL0GrammarCSTTrialError.lexicalFailure) { try session.analyze(bad) }
        let different = try verify(&session, frontend.prepare(IncrementalParsing.SourceSnapshot(text: "var y; y:=2.")))
        #expect(different.evidence.nativeReuse?.reusedRules == 0)
        #expect(different.analysis?.semantics.symbols.map(\.name) == ["y"])
    }

    @Test func changedGrammarRejectsMismatchedInputAndClearsOldState() throws {
        var session = PL0GrammarCSTSession()
        let frontend = PL0Frontend()
        let initial = frontend.prepare(IncrementalParsing.SourceSnapshot(text: "var x; x:=1."))
        _ = try session.analyze(initial)
        let changed = try PL0LanguageKit.compile(source: PL0LanguageKit.bundled.artifact.source.replacingOccurrences(of: "| CALL IDENTIFIER\n", with: ""), revision: 2)
        let other = PL0Frontend(languageKit: changed).prepare(IncrementalParsing.SourceSnapshot(text: "."))
        #expect(throws: PL0LanguageKitError.self) { try session.analyze(other) }
        let reset = try session.analyze(initial)
        #expect(reset.evidence.nativeReuse?.reusedRules == 0)
        var changedSession = PL0GrammarCSTSession(languageKit: changed)
        let result = try changedSession.analyze(other)
        #expect(result.evidence.complete && result.analysis?.parse.grammarArtifact.revision == 2)
    }

    private func verify(_ session: inout PL0GrammarCSTSession, _ prepared: PL0PreparedFrontend) throws -> PL0GrammarCSTSessionResult {
        let warm = try session.analyze(prepared)
        let fresh = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(warm.evidence.complete == fresh.complete)
        #expect(warm.evidence.recovery.status == fresh.recovery.status)
        #expect(warm.evidence.recovery.diagnostics.map(\.description) == fresh.recovery.diagnostics.map(\.description))
        #expect(warm.evidence.recovery.recoveryEdits.map(\.description) == fresh.recovery.recoveryEdits.map(\.description))
        #expect(warm.evidence.sourceMap.tokens.compactMap(\.originalTokenIndex) == fresh.sourceMap.tokens.compactMap(\.originalTokenIndex))
        let expected = fresh.parse ?? fresh.partialAnalysis?.parse
        #expect(warm.analysis?.parse.syntaxTree == expected?.syntaxTree)
        #expect(warm.analysis?.parse.diagnostics == expected?.diagnostics)
        #expect(warm.analysis?.parse.recoveryActions == expected?.recoveryActions)
        if let analysis = warm.analysis {
            let expected = try #require(expected)
            let semantics = PL0SemanticAnalyzer().analyze(prepared, parse: expected)
            #expect(analysis.semantics.symbols == semantics.symbols)
            #expect(analysis.semantics.references == semantics.references)
            #expect(analysis.semantics.scopes == semantics.scopes)
            #expect(analysis.semantics.semanticTokens == semantics.semanticTokens)
            #expect(analysis.semantics.diagnostics == semantics.diagnostics)
            #expect(analysis.parse.metrics.incrementalParsing.reusedNodeCount == 0)
            #expect(analysis.parse.metrics.incrementalParsing.reusedTokenCount == warm.evidence.nativeReuse?.reusedTokens)
            for token in prepared.lexed.tokens where token.kind == .identifier {
                #expect(analysis.semantics.declaration(referencedAt: token.range.location) == semantics.declaration(referencedAt: token.range.location))
                #expect(analysis.semantics.visibleSymbols(at: token.range.location) == semantics.visibleSymbols(at: token.range.location))
            }
            if expected.diagnostics.isEmpty {
                let reference = PL0Frontend().parse(prepared)
                #expect(analysis.parse.syntaxTree == reference.syntaxTree)
                let oracle = PL0SemanticAnalyzer().analyze(prepared, parse: reference)
                #expect(analysis.semantics.symbols == oracle.symbols && analysis.semantics.references == oracle.references)
                #expect(analysis.semantics.diagnostics == oracle.diagnostics)
                if oracle.diagnostics.isEmpty {
                    let compiler = PL0Compiler()
                    let program = try compiler.compile(analysis)
                    let expectedProgram = try compiler.compile(PL0Analysis(prepared: prepared, parse: reference, semantics: oracle))
                    #expect(program == expectedProgram)
                }
            } else {
                do {
                    _ = try PL0Compiler().compile(analysis)
                    Issue.record("Recovered incremental syntax must block compilation")
                } catch PL0CompilationError.syntax { }
            }
        } else { #expect(expected == nil) }
        return warm
    }

    private func prepare(_ snapshot: IncrementalParsing.SourceSnapshot, change: IncrementalParsing.SourceChange?,
        tokenizer: inout PL0IncrementalTokenizer) -> PL0PreparedFrontend {
        let lexical = tokenizer.tokenize(snapshot, change: change)
        return PL0PreparedFrontend(sourceSnapshot: snapshot, change: change, lexed: lexical.lexed,
            languageKit: .bundled, lexingNanoseconds: 0, lexMetrics: lexical.metrics)
    }

    private func edit(_ before: IncrementalParsing.SourceSnapshot, needle: String, replacement: String) throws -> IncrementalParsing.SourceChange {
        let range = (before.text as NSString).range(of: needle)
        #expect(range.location != NSNotFound)
        return try IncrementalParsing.SourceEditBatch(baseRevision: before.revision,
            resultRevision: .init(before.revision.rawValue + 1),
            replacements: [.init(range: .init(location: range.location, length: range.length), replacement: replacement)]).applying(to: before)
    }

    private func deletionProducing(_ source: String) -> (seed: String, range: IncrementalParsing.SourceRange)? {
        for seed in PL0ConformanceCorpus.mutationSeeds {
            for token in PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: seed)).lexed.tokens where token.kind != .endOfFile {
                if (seed as NSString).replacingCharacters(in: NSRange(location: token.range.location, length: token.range.length), with: "") == source {
                    return (seed, token.range)
                }
            }
        }
        return nil
    }
}
