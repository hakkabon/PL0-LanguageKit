import IncrementalParsing

/// One grammar-owned CST/binding session and only the selected supplementary
/// runtime. This value is confined to a document actor or synchronous frontend
/// call: non-Sendable LL session values never cross an isolation boundary.
struct PL0ParserState {
    enum Supplementary: Sendable {
        case none
        case lr(IncrementalLRPL0Parser)
        case earley(IncrementalEarleyPL0Parser)
    }
    let engine: ParserEngine
    let languageKit: PL0LanguageKit
    private var canonical: PL0GrammarSession
    private(set) var supplementary: Supplementary

    init(engine: ParserEngine, languageKit: PL0LanguageKit) {
        self.engine = engine
        self.languageKit = languageKit
        canonical = PL0GrammarSession(languageKit: languageKit)
        switch engine {
        case .grammarLL: supplementary = .none
        case .generatedLR: supplementary = .lr(IncrementalLRPL0Parser(languageKit: languageKit))
        case .earley: supplementary = .earley(IncrementalEarleyPL0Parser(languageKit: languageKit))
        }
    }

    mutating func reset() {
        canonical.reset()
        switch supplementary {
        case .none: break
        case .lr(var parser): parser.reset(); supplementary = .lr(parser)
        case .earley(var parser): parser.reset(); supplementary = .earley(parser)
        }
    }

    mutating func analyze(_ prepared: PL0PreparedFrontend) -> PL0Analysis {
        let analysis = canonical.completedAnalysis(prepared)
        let parsed = analysis.parse
        let descriptor: ParserDescriptor
        let artifact: ParserAlgorithmArtifact?
        switch supplementary {
        case .none: descriptor = parsed.parser; artifact = nil
        case .lr(var parser):
            artifact = .lr(parser.parse(prepared.input)); supplementary = .lr(parser)
            descriptor = LRPL0Parser(languageKit: languageKit).descriptor
        case .earley(var parser):
            artifact = .earley(parser.parse(prepared.input)); supplementary = .earley(parser)
            descriptor = EarleyPL0Parser(languageKit: languageKit).descriptor
        }
        let result = ParseResult(version: parsed.version, parser: descriptor,
            grammarArtifact: parsed.grammarArtifact, tokens: parsed.tokens,
            losslessTokens: parsed.losslessTokens, syntaxTree: parsed.syntaxTree,
            diagnostics: parsed.diagnostics, recovery: parsed.recovery, metrics: parsed.metrics,
            algorithmArtifact: artifact, syntaxAvailability: parsed.syntaxAvailability)
        // Supplementary inspection decorates the canonical parse, preserving
        // the grammar session's existing semantic index for every availability.
        return PL0Analysis(prepared: analysis.prepared, parse: result,
            semantics: analysis.semantics)
    }
}
