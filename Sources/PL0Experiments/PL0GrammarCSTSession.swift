import LL_Parsing
import PL0Language

/// Experimental per-document session. Lexing remains owned by the caller's
/// prepared source contract; no reference parser contributes syntax or bindings.
/// The shared LL session owns native reuse, and the existing semantic analyzer
/// owns dependency-checked binding reuse. Projection still builds canonical CST
/// values; this makes no persistent-node-identity or constant-time edit claim.
public struct PL0GrammarCSTSession {
    private let trial: PL0GrammarCSTTrial
    private var parserSession = LLParseSession()
    private var semantics = PL0IncrementalSemanticAnalyzer()

    public init(languageKit: PL0LanguageKit = .bundled) {
        trial = PL0GrammarCSTTrial(languageKit: languageKit)
    }

    public mutating func reset() {
        parserSession.reset()
        semantics.reset()
    }

    public mutating func analyze(_ prepared: PL0PreparedFrontend) throws -> PL0GrammarCSTSessionResult {
        do {
            let evidence = try trial.parseRecovering(prepared, session: &parserSession)
            guard let parsed = evidence.parse else {
                // The trial already builds fresh semantics for supported partial
                // syntax. Reuse that result, avoid a second binding pass, and
                // conservatively clear the semantic cache at this boundary.
                semantics.reset()
                return .init(evidence: evidence, analysis: evidence.partialAnalysis)
            }
            let model = semantics.analyze(prepared, parse: parsed)
            return .init(evidence: evidence,
                analysis: PL0Analysis(prepared: prepared, parse: parsed, semantics: model))
        } catch {
            reset() // Invalid lexical/grammar transitions cannot poison later revisions.
            throw error
        }
    }
}

public struct PL0GrammarCSTSessionResult {
    public let evidence: PL0GrammarRecoveryTrialResult
    /// Complete repaired or supported partial analysis, always retaining syntax
    /// diagnostics. Its presence never authorizes compilation of erroneous input.
    public let analysis: PL0Analysis?
}
