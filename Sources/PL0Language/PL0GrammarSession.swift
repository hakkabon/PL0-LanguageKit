import LL_Parsing

/// Owns native LL reuse and semantic analysis for every syntax outcome. Lexical
/// input and source identity belong to the caller's prepared contract. Projection
/// builds canonical CST values; this makes no persistent-node-identity claim.
public struct PL0GrammarSession {
    private let parser: PL0GrammarParser
    private var parserSession = LLParseSession()
    private var semantics = PL0IncrementalSemanticAnalyzer()

    public init(languageKit: PL0LanguageKit = .bundled) {
        parser = PL0GrammarParser(languageKit: languageKit)
    }

    public mutating func reset() {
        parserSession.reset()
        semantics.reset()
    }

    /// The experiment API keeps throwing lexical/grammar/projection failures.
    /// Ordinary incomplete input has a total internal analysis, while the public
    /// optional view retains its historical complete-or-supported-partial meaning.
    public mutating func analyze(_ prepared: PL0PreparedFrontend) throws -> PL0GrammarSessionResult {
        let started = ContinuousClock.now
        do {
            let syntax = try parser.recoverySyntax(prepared, session: &parserSession)
            let analysis: PL0Analysis
            if let parsed = syntax.parse {
                analysis = PL0Analysis(prepared: prepared, parse: parsed,
                    semantics: semantics.analyze(prepared, parse: parsed))
            } else {
                // Holes and unavailable syntax must not seed dependency reuse.
                // Supported partial syntax still gets one fresh binding pass.
                semantics.reset()
                let parsed = syntax.partialParse ?? PL0GrammarParser.unavailable(
                    prepared, languageKit: parser.languageKit,
                    diagnostics: syntax.recovery.diagnostics.map {
                        PL0RecoveryProjection.diagnostic($0, source: prepared.sourceSnapshot.text)
                    }, nativeReuse: syntax.nativeReuse,
                    nanoseconds: pl0ParsingNanoseconds(since: started))
                analysis = Self.freshAnalysis(prepared, parse: parsed)
            }
            return .init(evidence: .init(syntax: syntax,
                partialAnalysis: syntax.partialParse == nil ? nil : analysis),
                completedAnalysis: analysis)
        } catch {
            reset() // Invalid lexical/grammar transitions cannot poison later revisions.
            throw error
        }
    }

    /// Nonthrowing production boundary. Error conversion and the empty semantic
    /// model live beside all other binding decisions, never in parser state.
    mutating func completedAnalysis(_ prepared: PL0PreparedFrontend) -> PL0Analysis {
        let started = ContinuousClock.now
        do { return try analyze(prepared).completedAnalysis }
        catch {
            // analyze already cleared native and binding state. Preserve current
            // lexical diagnostics instead of replacing them with a generic error.
            let diagnostics = prepared.lexed.diagnostics.isEmpty
                ? [ParseDiagnostic(severity: .error, message: String(describing: error), range: .zero)]
                : prepared.lexed.diagnostics
            let parsed = PL0GrammarParser.unavailable(prepared, languageKit: parser.languageKit,
                diagnostics: diagnostics, nanoseconds: pl0ParsingNanoseconds(since: started))
            return Self.freshAnalysis(prepared, parse: parsed)
        }
    }

    /// Public parser trials retain their partialAnalysis convenience without
    /// making syntax projection own a binder. Each adapter binds at most once;
    /// the document path bypasses this adapter and supplies its existing analysis.
    static func recoveryEvidence(_ syntax: PL0GrammarRecoverySyntax,
                                 prepared: PL0PreparedFrontend) -> PL0GrammarRecoveryResult {
        .init(syntax: syntax, partialAnalysis: syntax.partialParse.map {
            freshAnalysis(prepared, parse: $0)
        })
    }

    private static func freshAnalysis(_ prepared: PL0PreparedFrontend,
                                      parse: PL0ParseResult) -> PL0Analysis {
        PL0Analysis(prepared: prepared, parse: parse,
            semantics: PL0SemanticAnalyzer().analyze(prepared, parse: parse))
    }
}

public struct PL0GrammarSessionResult {
    public let evidence: PL0GrammarRecoveryResult
    /// Complete repaired or supported partial analysis; presence never permits
    /// compilation of erroneous input. Diagnostics-only remains nil for trials.
    public var analysis: PL0Analysis? {
        completedAnalysis.parse.syntaxAvailability == .diagnosticsOnly ? nil : completedAnalysis
    }
    let completedAnalysis: PL0Analysis
}
