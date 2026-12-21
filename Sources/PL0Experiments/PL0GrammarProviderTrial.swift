import Foundation
import IncrementalParsing
import PL0Language
import Parser

/// Internal adoption selection: every editor command still runs through the
/// production provider, while syntax and bindings come only from the LL trial.
/// No engine is added to the public descriptor or ModEdit's parser menu.
package func makeGrammarLLProviderSession(
    languageKit: PL0LanguageKit = .bundled,
    documentURI: String = "language-document://pl0"
) -> PL0ProviderSession {
    PL0ProviderSession(backend: GrammarLLProviderBackend(languageKit: languageKit),
                       languageKit: languageKit, documentURI: documentURI)
}

private actor GrammarLLProviderBackend: PL0ProviderBackend {
    private let languageKit: PL0LanguageKit
    private var tokenizer: PL0IncrementalTokenizer
    private var syntax: PL0GrammarCSTSession

    init(languageKit: PL0LanguageKit) {
        self.languageKit = languageKit
        tokenizer = PL0IncrementalTokenizer(languageKit: languageKit)
        syntax = PL0GrammarCSTSession(languageKit: languageKit)
    }

    func providerAnalyze(_ snapshot: IncrementalParsing.SourceSnapshot,
                         change: IncrementalParsing.SourceChange?) throws -> PL0ProviderOutcome {
        let start = ContinuousClock.now
        let tokenized = tokenizer.tokenize(snapshot, change: change)
        let prepared = PL0PreparedFrontend(sourceSnapshot: snapshot, change: change,
            lexed: tokenized.lexed, languageKit: languageKit,
            lexingNanoseconds: trialNanoseconds(since: start), lexMetrics: tokenized.metrics)
        // No retained accepted-rule or semantic cache can survive an unrelated
        // lexical input. The shared tokenizer proves authoritative transitions.
        if !tokenized.metrics.incremental { syntax.reset() }
        guard prepared.lexed.diagnostics.isEmpty else {
            syntax.reset()
            return .diagnosticsOnly(prepared, prepared.lexed.diagnostics, parsingEvidence: nil)
        }
        let result = try syntax.analyze(prepared)
        if let analysis = result.analysis {
            return result.evidence.complete ? .complete(analysis) : .partial(analysis)
        }
        // Native diagnostics are useful even when the conservative CST projection
        // abstains. Its unvalidated panic edits are not actionable quick fixes.
        let diagnostics = result.evidence.recovery.diagnostics.map {
            TrialRecoveryProjection.diagnostic($0, source: snapshot.text)
        }
        let work = result.evidence.nativeReuse
        let evidence = ParserReuseMetrics(reusedNodeCount: 0,
            reusedTokenCount: work?.reusedTokens ?? 0, parsedNodeCount: 0,
            incremental: (work?.reusedRules ?? 0) > 0)
            .incrementalEvidence(totalTokenCount: max(0, prepared.lexed.tokens.count - 1))
        return .diagnosticsOnly(prepared, diagnostics, parsingEvidence: evidence)
    }

    func providerFormat(_ snapshot: IncrementalParsing.SourceSnapshot) throws -> String {
        // Formatting uses strict candidate recognition, not a reference fallback.
        // A separate stateless parse leaves the document's incremental state alone.
        let prepared = PL0Frontend(languageKit: languageKit).prepare(snapshot)
        let parsed = try PL0GrammarCSTTrial(languageKit: languageKit).parse(prepared)
        return try PL0Formatter().format(validated: parsed)
    }

    func reset() {
        tokenizer.reset()
        syntax.reset()
    }
}
